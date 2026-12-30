"""Auto compacts a long history when macOS reports memory pressure, and only then.
usage: acp_memory_pressure.py <zerostack>
A small library preloaded into the agent reports the pressure level, so the Mac is not loaded."""
import json, os, queue, subprocess, sys, tempfile, threading
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

binary = os.path.abspath(sys.argv[1])
tmp = tempfile.TemporaryDirectory()
base = Path(tmp.name)
(base / "level.c").write_text('''#include <string.h>
#include <stdlib.h>
#include <sys/sysctl.h>
static int fake(const char *n, void *o, size_t *l, void *w, size_t z) {
    if (o && !strcmp(n, "kern.memorystatus_vm_pressure_level")) { *(int *)o = atoi(getenv("TEST_LEVEL")); return 0; }
    return sysctlbyname(n, o, l, w, z);
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *a, *b; } i = { fake, sysctlbyname };
''')
subprocess.run(["cc", "-dynamiclib", "-o", base / "level.dylib", base / "level.c"], check=True)


def run(name, level, auto, reads, turns):
    """Returns the context at each summary request. The stub counts tokens like a real server."""
    summaries, used = [], [0]

    class Stub(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["content-length"])))
            messages = body["messages"]
            text = json.dumps(messages)
            tokens = 2000 + len(text) // 4
            summary = "conversation summarizer" in text
            done = sum(m["role"] == "tool" for m in messages)
            if summary:
                summaries.append((used[0], text.split(" words or less")[0].rsplit(" ", 1)[1]))
                delta, stop = {"content": "Summary: files compared. " * 100}, "stop"
            else:
                used[0] = tokens
                with lock:
                    count[0] += 1
                    step = count[0]
                if step % (reads + 1) and reads:
                    delta = {"tool_calls": [{"index": 0, "id": f"c{step}", "type": "function", "function": {
                        "name": "read", "arguments": json.dumps({"path": f"f{step}.txt"})}}]}
                    stop = "tool_calls"
                else:
                    delta, stop = {"content": "Done."}, "stop"
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            for d, s, u in ((delta, None, None), ({}, stop, {"prompt_tokens": tokens, "completion_tokens": 9,
                             "total_tokens": tokens + 9, "prompt_tokens_details": {"cached_tokens": tokens - 100}})):
                frame = {"id": "x", "object": "chat.completion.chunk", "model": "stub",
                         "choices": [{"index": 0, "delta": d, "finish_reason": s}]}
                if u:
                    frame["usage"] = u
                self.wfile.write(f"data: {json.dumps(frame)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")

    lock, count = threading.Lock(), [0]
    server = ThreadingHTTPServer(("127.0.0.1", 0), Stub)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    root = base / name
    for d in ("project", "config", "data"):
        (root / d).mkdir(parents=True)
    for i in range(1, reads + 2):
        (root / f"project/f{i}.txt").write_text(f"evidence {i} line\n" * 1000)
    (root / "config/config.toml").write_text(f'''provider = "local"
model = "stub"
max_agent_turns = 0
context_window = 1048576
compact_enabled = true
compact_on_slowdown = {str(auto).lower()}
mid_turn_compact_threshold = 0.80
enable-exa-mcp = false
enable-context7-mcp = false
enable-grepapp-mcp = false
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{server.server_port}/v1"
api_style = "completions"
''')
    env = dict(os.environ, ZS_CONFIG_DIR=str(root / "config"), ZS_DATA_DIR=str(root / "data"),
               DYLD_INSERT_LIBRARIES=str(base / "level.dylib"), TEST_LEVEL=str(level))
    p = subprocess.Popen([binary, "--acp", "--guarded", "--no-project-config"], cwd=root / "project", env=env,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    replies = queue.Queue()

    def reader():
        for line in p.stdout:
            message = json.loads(line)
            if "id" in message and "method" not in message:
                replies.put(message)

    threading.Thread(target=reader, daemon=True).start()

    def call(i, method, params):
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\n")
        p.stdin.flush()
        reply = replies.get(timeout=50)
        assert "result" in reply, reply
        return reply["result"]

    try:
        call(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {}})
        sid = call(2, "session/new", {"cwd": str(root / "project"), "mcpServers": []})["sessionId"]
        for t in range(turns):
            text = "Compare the files." if reads else f"note {t} " + "some plain words here " * 1000
            result = call(3 + t, "session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]})
            assert result["stopReason"] == "end_turn", result
    finally:
        p.kill()
        server.shutdown()
    return summaries, used[0]


cases = {
    "work_pressure": (2, True, 12, 1), "work_normal": (1, True, 12, 1), "work_fixed_size": (2, False, 12, 1),
    "work_short": (2, True, 2, 1), "chat_pressure": (4, True, 0, 9), "chat_normal": (1, True, 0, 9),
}
with ThreadPoolExecutor(3) as pool:
    results = dict(zip(cases, pool.map(lambda n: run(n, *cases[n]), cases)))
for name, (summaries, last) in results.items():
    print(name, "summaries (context, words asked)", summaries, "last context", last)
for name in ("work_pressure", "chat_pressure"):
    summaries, last = results[name]
    assert 1 <= len(summaries) <= 5, name
    assert all(context >= 24_000 for context, _ in summaries), name
    assert all(int(words) <= 1500 for _, words in summaries), name  # sized by the context, not the 1M window
    assert last < 45_000, name
for name in ("work_normal", "work_fixed_size", "work_short", "chat_normal"):
    assert not results[name][0], name
print("PASS")
