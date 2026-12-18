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


def check(binary, cancel):
    next_call = threading.Event()
    release = threading.Event()

    class Stub(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def do_POST(self):
            request = json.loads(self.rfile.read(int(self.headers["content-length"])))
            continued = any(m["role"] == "tool" for m in request["messages"])
            if continued:
                next_call.set()
                release.wait(10)
            delta = {"role": "assistant"}
            if continued:
                delta["content"] = "Finished once"
            else:
                delta["tool_calls"] = [{
                    "index": 0, "id": "fixture", "type": "function",
                    "function": {"name": "read", "arguments": '{"path":"fixture.txt"}'},
                }]
            prompt_tokens = 82_000 if continued else 81_000
            self.send_response(200)
            self.send_header("content-type", "text/event-stream")
            self.end_headers()
            for payload, stop in ((delta, None), ({}, "stop" if continued else "tool_calls")):
                frame = {"id": "fixture", "object": "chat.completion.chunk", "model": "stub",
                         "choices": [{"index": 0, "delta": payload, "finish_reason": stop}]}
                if stop:
                    frame["usage"] = {"prompt_tokens": prompt_tokens, "completion_tokens": 12,
                                      "total_tokens": prompt_tokens + 12}
                try:
                    self.wfile.write(("data: " + json.dumps(frame) + "\n\n").encode())
                except (BrokenPipeError, ConnectionResetError):
                    return
            self.wfile.write(b"data: [DONE]\n\n")

    with ThreadingHTTPServer(("127.0.0.1", 0), Stub) as server, tempfile.TemporaryDirectory() as tmp:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        root = Path(tmp)
        for name in ("project", "config", "data"):
            (root / name).mkdir()
        (root / "project/fixture.txt").write_text("fixture")
        (root / "config/config.toml").write_text(
            f"""provider = "local"
model = "stub"
context_window = 98304
reserve_tokens = 20304
compact_enabled = true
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
                assert next_call.wait(8), "next provider request never started"
                assert live.wait(2) and usage == [81_000], usage
                if cancel:
                    send(method="session/cancel", params={"sessionId": sid})
                else:
                    release.set()
                stop = replies.get(timeout=8)["result"]["stopReason"]
                assert stop == ("cancelled" if cancel else "end_turn"), stop
                assert usage == ([81_000, 0] if cancel else [81_000, 82_000]), usage
                print(stop, usage)
            finally:
                release.set()
                process.terminate()
                server.shutdown()


if __name__ == "__main__":
    for cancel_prompt in (False, True):
        check(str(Path(sys.argv[1]).resolve()), cancel_prompt)
