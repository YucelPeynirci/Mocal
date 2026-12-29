"""Check ZeroStack ACP live context publication and restoration on cancel."""
import json
import os
from pathlib import Path
from queue import Queue
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def check(binary, cancel, compact=False, auto=False):
    next_call = threading.Event()
    release = threading.Event()
    calls = Queue()

    class Stub(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers["content-length"])))
            messages = request["messages"]
            tools = [m for m in messages if m["role"] == "tool"]
            summary = any(
                "conversation summarizer" in str(m.get("content", ""))
                for m in messages
            )
            continued = bool(tools)
            tool_id = tools[-1]["tool_call_id"] if tools else None
            resumed = any("Resume the saved work." in str(m.get("content", "")) for m in messages)
            finished = resumed or (continued and (not compact or tool_id == "recent"))
            calls.put((summary, tool_id, messages))
            if finished:
                next_call.set()
                release.wait(10)
            delta = {"role": "assistant"}
            if summary:
                delta["content"] = "Verified older file; continue the requested comparison."
            elif finished:
                delta["content"] = "Finished once"
            else:
                path = "recent.txt" if continued else "fixture.txt"
                delta["tool_calls"] = [{
                    "index": 0, "id": "recent" if continued else "fixture", "type": "function",
                    "function": {"name": "read", "arguments": json.dumps({"path": path})},
                }]
            prompt_tokens = (12_000 if compact else 82_000) if finished else 81_000
            if auto and not finished and not summary:
                # The same prompt size is read again, six times slower and longer than a
                # compaction would take, well below 80%.
                prompt_tokens = 12_000
                release.wait(6 if continued else 1)
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            if auto and not finished and not summary:
                frame = {"id": "fixture", "object": "chat.completion.chunk", "model": "stub",
                         "choices": [{"index": 0, "delta": {"role": "assistant", "content": "Looking."},
                                      "finish_reason": None}]}
                self.wfile.write(("data: " + json.dumps(frame) + "\n\n").encode())
                release.wait(1.2)
            for payload, stop in ((delta, None), ({}, "stop" if finished or summary else "tool_calls")):
                frame = {"id": "fixture", "object": "chat.completion.chunk", "model": "stub",
                         "choices": [{"index": 0, "delta": payload, "finish_reason": stop}]}
                if stop:
                    frame["usage"] = {"prompt_tokens": prompt_tokens, "completion_tokens": 1_200 if auto else 12,
                                      "total_tokens": prompt_tokens + 12}
                    if auto:
                        frame["usage"]["prompt_tokens_details"] = {"cached_tokens": 7000}
                try:
                    self.wfile.write(("data: " + json.dumps(frame) + "\n\n").encode())
                except (BrokenPipeError, ConnectionResetError):
                    return
            try:
                self.wfile.write(b"data: [DONE]\n\n")
            except (BrokenPipeError, ConnectionResetError):
                return

    with ThreadingHTTPServer(("127.0.0.1", 0), Stub) as server, tempfile.TemporaryDirectory() as tmp:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        root = Path(tmp)
        for name in ("project", "config", "data"):
            (root / name).mkdir()
        (root / "project/fixture.txt").write_text("OLDER_FILE_EVIDENCE " * (1500 if auto else 300 if compact else 1))
        (root / "project/recent.txt").write_text("RECENT_FILE_EVIDENCE " * 100)
        live_config = "mid_turn_compact_threshold = 0.8\nkeep_recent_tokens = 128" if compact else ""
        (root / "config/config.toml").write_text(
            f"""provider = "local"
model = "stub"
context_window = 98304
reserve_tokens = 20304
compact_enabled = true
compact_on_slowdown = {str(auto).lower()}
{live_config}
enable-exa-mcp = false
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{server.server_port}/v1"
api_style = "completions"
"""
        )
        env = dict(os.environ, ZS_CONFIG_DIR=str(root / "config"), ZS_DATA_DIR=str(root / "data"))
        with subprocess.Popen([binary, "--acp", "--guarded"], cwd=root / "project", env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:
            replies, live = Queue(), threading.Event()
            usage = []
            phases = []

            def send(**msg):
                process.stdin.write(json.dumps(dict(msg, jsonrpc="2.0")) + "\n")
                process.stdin.flush()

            def read():
                for line in process.stdout:
                    msg = json.loads(line)
                    if msg.get("method") == "session/update":
                        update = msg["params"]["update"]
                        if update["sessionUpdate"] == "usage_update":
                            usage.append(update["used"])
                            phases.append(update["_meta"]["phase"])
                            live.set()
                    elif msg.get("method") == "session/request_permission":
                        allow = next(o for o in msg["params"]["options"] if o["kind"] == "allow_once")
                        send(id=msg["id"], result={"outcome": {"outcome": "selected", "optionId": allow["optionId"]}})
                    elif "id" in msg:
                        replies.put(msg)

            threading.Thread(target=read, daemon=True).start()
            try:
                send(id=1, method="initialize", params={"protocolVersion": 1, "clientCapabilities": {}})
                assert "result" in replies.get(timeout=8)
                send(id=2, method="session/new", params={"cwd": str(root / "project"), "mcpServers": []})
                sid = replies.get(timeout=8)["result"]["sessionId"]
                send(id=3, method="session/prompt", params={
                    "sessionId": sid, "prompt": [{"type": "text", "text": "Read the fixture."}],
                })
                assert next_call.wait(45 if auto else 8), "next provider request never started"
                assert live.wait(2)
                if compact:
                    sequence = [calls.get(timeout=2) for _ in range(4)]
                    assert [(summary, tool) for summary, tool, _ in sequence] == [
                        (False, None), (False, "fixture"), (True, None), (False, "recent")
                    ], [(summary, tool) for summary, tool, _ in sequence]
                    assert "OLDER_FILE_EVIDENCE" in json.dumps(sequence[2][2])
                    continued = json.dumps(sequence[3][2])
                    assert "Verified older file" in continued and "RECENT_FILE_EVIDENCE" in continued
                    assert "OLDER_FILE_EVIDENCE" not in continued
                    assert continued.count("Read the fixture.") == 1
                else:
                    assert usage == [81_000], usage
                if cancel:
                    send(method="session/cancel", params={"sessionId": sid})
                else:
                    release.set()
                stop = replies.get(timeout=8)["result"]["stopReason"]
                assert stop == ("cancelled" if cancel else "end_turn"), stop
                if compact:
                    assert phases.count("compacting") == 1 and phases.count("estimated") == 1 + cancel, phases
                    # Stop must not drop the system prompt and tools from the counter.
                    assert (81_000 <= usage[-1] < 83_000) if cancel else usage[-1] == 12_000, usage
                else:
                    assert (usage[0] == 81_000 and len(usage) == 2 and 81_000 <= usage[1] < 83_000) if cancel else usage == [81_000, 82_000], usage
                print(stop, usage)
                if cancel:
                    # The next request must still carry what the stopped turn read.
                    while not calls.empty():
                        calls.get()
                    release.set()
                    send(id=7, method="session/prompt", params={
                        "sessionId": sid, "prompt": [{"type": "text", "text": "Continue."}],
                    })
                    assert replies.get(timeout=8)["result"]["stopReason"] == "end_turn"
                    after = calls.get(timeout=2)[2]
                    evidence = "RECENT_FILE_EVIDENCE" if compact else "OLDER_FILE_EVIDENCE"
                    assert any(m["role"] == "tool" and evidence in str(m["content"]) for m in after), after
                    assert "Read the fixture." in json.dumps(after)
                    print("stopped turn evidence kept")
            finally:
                release.set()
                process.terminate()
                process.wait(timeout=5)

        if compact:
            with subprocess.Popen(
                [binary, "--acp", "--guarded"], cwd=root / "project", env=env,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
            ) as process:
                try:
                    threading.Thread(target=read, daemon=True).start()
                    send(id=4, method="initialize", params={"protocolVersion": 1, "clientCapabilities": {}})
                    assert "result" in replies.get(timeout=8)
                    send(id=5, method="session/load", params={
                        "sessionId": sid, "cwd": str(root / "project"), "mcpServers": [],
                    })
                    assert "result" in replies.get(timeout=8)
                    send(id=6, method="session/prompt", params={
                        "sessionId": sid, "prompt": [{"type": "text", "text": "Resume the saved work."}],
                    })
                    assert replies.get(timeout=8)["result"]["stopReason"] == "end_turn"
                    request = json.dumps(calls.get(timeout=2)[2])
                    assert "Verified older file" in request and "Read the fixture." in request
                    assert "RECENT_FILE_EVIDENCE" in request
                    assert "OLDER_FILE_EVIDENCE" not in request
                    print("reloaded compacted history with original request")
                finally:
                    process.terminate()


if __name__ == "__main__":
    for cancel_prompt in (False, True):
        check(str(Path(sys.argv[1]).resolve()), cancel_prompt)
        check(str(Path(sys.argv[1]).resolve()), cancel_prompt, compact=True)

    if "--auto" in sys.argv:
        check(str(Path(sys.argv[1]).resolve()), False, compact=True, auto=True)
