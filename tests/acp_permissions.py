"""Check, through the real agent process, how far "allow always" reaches and that sandboxed
commands cannot change files that make Git run code. Usage: acp_permissions.py <zerostack>"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def write(path):
    return "write", {"path": path, "content": "x\n"}


def bash(command, **extra):
    return "bash", {"command": command, **extra}


def main(binary):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        project = root / "project"
        for folder in (project, root / "config", root / "data"):
            folder.mkdir()
        subprocess.run(["git", "init", "-q", str(project)], check=True)
        module = project / ".git/modules/sub"
        (module / "hooks").mkdir(parents=True)
        (module / "config").write_text("[core]\n")
        (project / "link").symlink_to(root)
        leave = dict(outside_sandbox=True, reason="The test needs it.")
        # (tool call, whether the user is asked, the label of the lasting answer)
        steps = [
            (write("README.md"), True, "Allow new files in this project this session"),
            (write("src/new.txt"), False, None),
            (write("../escape-1"), True, "Allow this exact path this session"),
            (write(str(root / "escape-2")), True, "Allow this exact path this session"),
            (write("link/escape-3"), True, "Allow this exact path this session"),
            (write(".git/hooks/pre-commit"), True, "Allow this exact path this session"),
            (bash("touch inside.txt; echo x > tracked.txt"), True, "Allow all commands this session"),
            (bash(f"touch {root}/left-1", **leave), True, "Allow this exact command this session"),
            (bash(f"touch {root}/left-2"), False, None),
            (bash(f"touch {root}/left-1", **leave), False, None),
            (bash(f"touch {root}/left-3", **leave), True, "Allow this exact command this session"),
            (bash("mv .git g"), False, None),
            (bash("mv .git/modules m"), False, None),
            (bash("mv .git/modules/sub m"), False, None),
            (bash("echo x >> .git/modules/sub/config"), False, None),
            (bash("echo x > .git/modules/sub/hooks/pre-commit"), False, None),
            (bash("echo ../evil > .git/commondir"), False, None),
            (bash("git add tracked.txt && git -c user.name=t -c user.email=t@localhost commit -qm t"
                  " && git branch a/b && git branch -d a/b && echo committed > done.txt"), False, None),
            # The temporary folder cannot be swapped for a link that widens the next command's sandbox.
            (bash(f'rm -rf "$TMPDIR"; mv "$TMPDIR" gone; ln -s {root} "$TMPDIR"; true'), False, None),
            (bash('touch "$TMPDIR/left-4"; mktemp && echo ok > temp.txt'), False, None),
        ]
        lasting = {0, 6, 7}   # answered with "allow always"; every other question is refused
        asked, step = {}, [0]

        class Stub(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_POST(self):
                messages = json.loads(self.rfile.read(int(self.headers["content-length"])))["messages"]
                step[0] = index = sum(m["role"] == "tool" for m in messages)
                delta = {"role": "assistant", "content": "Done."}
                if index < len(steps):
                    name, arguments = steps[index][0]
                    delta = {"role": "assistant", "tool_calls": [{
                        "index": 0, "id": f"c{index}", "type": "function",
                        "function": {"name": name, "arguments": json.dumps(arguments)}}]}
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.end_headers()
                for payload, stop in ((delta, None), ({}, "tool_calls" if index < len(steps) else "stop")):
                    frame = {"id": "x", "object": "chat.completion.chunk", "model": "stub",
                             "choices": [{"index": 0, "delta": payload, "finish_reason": stop}]}
                    if stop:
                        frame["usage"] = {"prompt_tokens": 100, "completion_tokens": 5, "total_tokens": 105}
                    self.wfile.write(f"data: {json.dumps(frame)}\n\n".encode())
                self.wfile.write(b"data: [DONE]\n\n")

        with ThreadingHTTPServer(("127.0.0.1", 0), Stub) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            (root / "config/config.toml").write_text(f"""provider = "local"
model = "stub"
enable-exa-mcp = false
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{server.server_port}/v1"
api_style = "completions"
""")
            env = dict(os.environ, ZS_CONFIG_DIR=str(root / "config"), ZS_DATA_DIR=str(root / "data"))
            with subprocess.Popen(
                    [binary, "--acp", "--guarded", "--sandbox-required", "--sandbox-backend", "macos"],
                    cwd=project, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as agent:
                watchdog = threading.Timer(90, agent.kill)
                watchdog.start()

                def send(**message):
                    agent.stdin.write(json.dumps(dict(message, jsonrpc="2.0")) + "\n")
                    agent.stdin.flush()

                def reply(wanted):
                    for line in agent.stdout:
                        message = json.loads(line)
                        if message.get("method") == "session/request_permission":
                            options = {o["kind"]: o for o in message["params"]["options"]}
                            asked[step[0]] = options["allow_always"]["name"]
                            kind = "allow_always" if step[0] in lasting else "reject_once"
                            send(id=message["id"], result={"outcome": {
                                "outcome": "selected", "optionId": options[kind]["optionId"]}})
                        elif message.get("id") == wanted and "method" not in message:
                            return message["result"]
                    raise SystemExit("the agent ended early")

                try:
                    send(id=1, method="initialize", params={"protocolVersion": 1, "clientCapabilities": {}})
                    reply(1)
                    send(id=2, method="session/new", params={"cwd": str(project), "mcpServers": []})
                    session = reply(2)["sessionId"]
                    send(id=3, method="session/prompt", params={
                        "sessionId": session, "prompt": [{"type": "text", "text": "Go."}]})
                    reply(3)
                finally:
                    watchdog.cancel()
                    agent.kill()

        for index, (call, asks, label) in enumerate(steps):
            assert (index in asked) == asks, (call, "asked" if index in asked else "not asked")
            assert asked.get(index) == label, (call, asked.get(index))
        for path in ("README.md", "src/new.txt", "inside.txt", "done.txt", "temp.txt"):
            assert (project / path).exists(), path
        assert sorted(p.name for p in root.iterdir()) == ["config", "data", "left-1", "project"]
        assert (module / "config").read_text() == "[core]\n"
        assert not (project / ".git/commondir").exists()
        assert not (module / "hooks/pre-commit").exists()
        print(f"{len(steps)} steps: lasting answers stay in scope, Git control files are unchanged")


if __name__ == "__main__":
    main(sys.argv[1])
