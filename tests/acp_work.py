"""Exercise durable planning with the patched ACP executable and a scripted local provider."""
import json
import os
from pathlib import Path
from queue import Queue
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Provider(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["content-length"])))
        messages = req["messages"]
        summary = "conversation summarizer" in str(messages[0])
        if "The same call returned the same result" in str(messages):
            guidance.set()
        delta = {"role": "assistant"}
        stop = "stop"
        if not summary and messages[-1]["role"] == "user" and "Resume" in str(messages[-1]):
            resumed.extend(messages)
        if not summary and truncated.is_set():
            recovery[:] = messages
        if summary:
            summaries.append((req.get("max_tokens"), req.get("max_completion_tokens")))
            if truncated.is_set():
                stop = "length"
                delta["content"] = "INVALID_RECAP"
            else:
                delta["content"] = "Recovered work. Use session_recall."
        else:
            if messages[-1]["role"] == "tool":
                results.append(str(messages[-1]["content"]))
            if actions:
                name, args = actions.pop(0)
                stop = "tool_calls"
                delta["tool_calls"] = [{"index": 0, "id": f"call-{len(results)}", "type": "function",
                                        "function": {"name": name, "arguments": json.dumps(args)}}]
            elif fail.is_set():
                self.send_error(400, "Provider failure after checkpoint")
                return
            elif crash.is_set():
                checkpoint.set()
                release.wait(10)
                return
            else:
                delta["content"] = "Done."
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for payload, reason in [(delta, None), ({}, stop)]:
            frame = {"id": "work", "object": "chat.completion.chunk", "model": "stub",
                     "choices": [{"index": 0, "delta": payload, "finish_reason": reason}]}
            if reason:
                tokens = 82000 if stop == "tool_calls" else 500
                frame["usage"] = {"prompt_tokens": tokens, "completion_tokens": 10, "total_tokens": tokens + 10}
            self.wfile.write(("data: " + json.dumps(frame) + "\n\n").encode())
        self.wfile.write(b"data: [DONE]\n\n")


class Agent:
    def __init__(self, cwd):
        self.cwd = cwd
        self.p = subprocess.Popen([binary, "--acp", "--guarded", "--no-project-config"], cwd=cwd,
                                  env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.replies = Queue()
        self.counter = 0
        threading.Thread(target=self.read, daemon=True).start()
        self.call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})

    def read(self):
        for line in self.p.stdout:
            msg = json.loads(line)
            if msg.get("method") == "session/request_permission":
                assert "session_note" in str(msg["params"]), msg
                pick = next(o for o in msg["params"]["options"] if o["kind"] == "allow_once")
                outcome = {"outcome": "selected", "optionId": pick["optionId"]}
                self.p.stdin.write(json.dumps(dict(jsonrpc="2.0", id=msg["id"], result={"outcome": outcome})) + "\n")
                self.p.stdin.flush()
            elif "id" in msg:
                self.replies.put(msg)

    def call(self, method, params, wait=True, error=False):
        self.counter += 1
        self.p.stdin.write(json.dumps(dict(jsonrpc="2.0", id=self.counter, method=method, params=params)) + "\n")
        self.p.stdin.flush()
        if wait:
            msg = self.replies.get(timeout=240)
            assert msg["id"] == self.counter and ("error" in msg) == error, msg
            return msg.get("result")

    def session(self, sid=None, error=False):
        params = {"cwd": str(self.cwd), "mcpServers": []}
        if sid:
            self.call("session/load", dict(params, sessionId=sid), error=error)
            return sid
        return self.call("session/new", dict(params, cwd=str(self.cwd) + "/"))["sessionId"]

    def prompt(self, sid, text, steps, expected="end_turn"):
        actions[:] = steps
        results.clear()
        result = self.call("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]},
                           wait=not crash.is_set())
        if not crash.is_set():
            assert result["stopReason"] == expected and not actions, (result, len(actions))
            assert len(results) == len(steps), (len(results), len(steps))
        return list(results)

    def close(self):
        self.p.kill()
        self.p.wait(timeout=5)


resumed, recovery = [], []
fail = threading.Event()
truncated = threading.Event()
guidance = threading.Event()
binary = str(Path(sys.argv[1]).resolve())
count = int(sys.argv[2]) if len(sys.argv) > 2 else 12
actions, results, summaries = [], [], []
crash, checkpoint, release = threading.Event(), threading.Event(), threading.Event()
with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Provider) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    root = Path(tmp)
    folder = root / "work"
    for d in [folder, root / "other", root / "config", root / "data"]:
        d.mkdir()
    (folder / "sample").write_text("REPEATED_CONTENT " * 60)
    (root / "config/config.toml").write_text(f"""provider = "local"
model = "stub"
context_window = 98304
compact_enabled = true
keep_recent_tokens = 128
mid_turn_compact_threshold = 0.8
max_agent_turns = 0
deny_repeated_reads = false
enable-exa-mcp = false
enable-context7-mcp = false
enable-grepapp-mcp = false
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{server.server_port}/v1"
api_style = "completions"
""")
    env = dict(os.environ, ZS_CONFIG_DIR=str(root / "config"), ZS_DATA_DIR=str(root / "data"))
    plan = ("todo_write", {"todos": [{"content": "PHASE-CHECK", "priority": "high", "status": "in_progress"}]})
    note = ("session_note", {"key": "build", "text": "VERIFIED-TEST-42"})
    recall = ("session_recall", {})
    agent = Agent(folder)
    try:
        sid = agent.session()
        agent.prompt(sid, "Inspect", [("read", {"path": "sample"})])
        crash.set()
        agent.prompt(sid, "ORIGINAL-GOAL", [plan, note])
        assert checkpoint.wait(12), results
        assert "Saved 1" in results[0] and "updated" in results[1], results
    finally:
        agent.close()
        crash.clear()
        release.set()
    agent = Agent(folder)
    try:
        agent.session(sid)
        out = agent.prompt(sid, "Resume", [recall, ("session_recall", {"query": "build"})])
        assert "PHASE-CHECK" in out[0] and "VERIFIED-TEST-42" in out[1], out
        assert any(m.get("tool_calls") for m in resumed), "missing tool call after crash"
        assert any(m["role"] == "tool" and "REPEATED_CONTENT" in str(m) for m in resumed)
        other = agent.session()
        assert "0 matches" in agent.prompt(other, "New conversation", [recall])[0]
        truncated.set()
        before = len(summaries)
        agent.prompt(other, "Check summary failure", [("read", {"path": "sample"})] * 3)
        assert len(summaries) > before and "INVALID_RECAP" not in str(recovery)
        assert len([m for m in recovery if m["role"] == "tool" and "REPEATED_CONTENT" in str(m)]) == 3
        truncated.clear()
        fail.set()
        agent.prompt(other, "Interrupted task", [note] + [("read", {"path": "sample"})] * 20, "refusal")
        fail.clear()
        resumed.clear()
        agent.prompt(other, "Resume after provider failure", [])
        assert "Recovered work" in str(resumed) and "REPEATED_CONTENT" in str(resumed)
        assert "failed with an error" in str(resumed)
        guidance.clear()
        out = agent.prompt(sid, "Recheck", [("read", {"path": "sample"})] * count + [recall])
        assert all("REPEATED_CONTENT" in result for result in out[:-1]), out[:2]
        assert "PHASE-CHECK" in out[-1], out[-1]
        assert count < 2 or guidance.is_set(), "missing non-blocking repeat feedback"
        assert summaries and all(a is None and b is None for a, b in summaries), summaries[:3]
    finally:
        agent.close()
    agent = Agent(root / "other")
    try:
        agent.session(sid, error=True)
    finally:
        agent.close()
    agent = Agent(folder)
    try:
        agent.session(sid)
        out = agent.prompt(sid, "Check history", [recall, ("session_recall", {"query": "ORIGINAL-GOAL"})])
        assert "PHASE-CHECK" in out[0] and "ORIGINAL-GOAL" in out[1], out
        out = agent.prompt(sid, "Clean up", [("session_note", {"key": "build", "text": ""}),
                                            ("todo_write", {"todos": []}), recall])
        assert "0 matches" in out[-1], out
        agent.call("session/delete", {"sessionId": sid})
        assert not list((root / "data/sessions").glob(sid + ".*"))
    finally:
        agent.close()
        server.shutdown()
    print("Passed crash recovery, folder and session isolation, recall, clearing,", count,
          "repeated reads and", len(summaries), "summary calls")
