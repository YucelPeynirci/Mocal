"""Check that SSE keepalives carry a request through a long silent prefill.

Rig gives up on a stream without events after 300 s and ignores comments, so
the default silence is longer. Usage: acp_keepalive.py <zerostack> [seconds]
"""
import json
import os
from pathlib import Path
from queue import Queue
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

silence = float(sys.argv[2]) if len(sys.argv) > 2 else 315
requests = []


class Stub(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers["content-length"]))
        requests.append(time.monotonic())
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()
        try:
            end = time.monotonic() + silence
            while time.monotonic() < end:
                self.wfile.write(b":\n\n")
                time.sleep(min(15, max(0, end - time.monotonic())))
            for delta, stop in (({"role": "assistant", "content": "Ready."}, None), ({}, "stop")):
                frame = {"id": "x", "object": "chat.completion.chunk", "model": "stub",
                         "choices": [{"index": 0, "delta": delta, "finish_reason": stop}]}
                self.wfile.write(("data: " + json.dumps(frame) + "\n\n").encode())
            self.wfile.write(b"data: [DONE]\n\n")
        except (BrokenPipeError, ConnectionResetError):
            pass


with ThreadingHTTPServer(("127.0.0.1", 0), Stub) as server, tempfile.TemporaryDirectory() as tmp:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    root = Path(tmp)
    for name in ("project", "config", "data"):
        (root / name).mkdir()
    (root / "config/config.toml").write_text(f"""provider = "local"
model = "stub"
enable-exa-mcp = false
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{server.server_port}/v1"
api_style = "completions"
""")
    env = dict(os.environ, ZS_CONFIG_DIR=str(root / "config"), ZS_DATA_DIR=str(root / "data"))
    with subprocess.Popen([str(Path(sys.argv[1]).resolve()), "--acp", "--guarded"], cwd=root / "project",
                          env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:
        replies = Queue()

        def read():
            for line in process.stdout:
                msg = json.loads(line)
                if "id" in msg and "method" not in msg:
                    replies.put(msg)

        def rpc(i, method, params, timeout=10):
            process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\n")
            process.stdin.flush()
            return replies.get(timeout=timeout)["result"]

        threading.Thread(target=read, daemon=True).start()
        try:
            rpc(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {}})
            sid = rpc(2, "session/new", {"cwd": str(root / "project"), "mcpServers": []})["sessionId"]
            started = time.monotonic()
            stop = rpc(3, "session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": "Hi"}]},
                       silence + 30)["stopReason"]
            print(stop, "after", round(time.monotonic() - started), "s, requests:", len(requests))
            assert stop == "end_turn" and len(requests) == 1
        finally:
            process.terminate()
            process.wait(timeout=5)
