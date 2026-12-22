"""Restart check on a real engine: build a large (compacted) conversation, kill the agent AND the engine
(like quitting the app), start both again, `session/load` the same session and check what it remembers.
usage: reload_recall.py <zerostack-binary> <oxil-server> <model-dir> <port> <window> [notes]"""
import json, os, random, signal, subprocess, sys, tempfile, time, threading, queue, urllib.request

exe, oxil, model, port, window = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])
notes = int(sys.argv[6]) if len(sys.argv) > 6 else 12
root = tempfile.mkdtemp()
cfg, data, proj, cache = (os.path.join(root, d) for d in ("cfg", "data", "proj", "cache"))
for d in (cfg, data, proj, cache): os.makedirs(d)
open(os.path.join(proj, "notes.txt"), "w").write("The deploy ticket number is TKT-48213.\n")
open(os.path.join(cfg, "config.toml"), "w").write(f'''provider = "local"
model = "qwen4"
reasoning = "off"
enable-exa-mcp = false
enable-context7-mcp = false
enable-grepapp-mcp = false
deny_repeated_reads = true
compact_enabled = true
context_window = {window}
reserve_tokens = 1500
keep_recent_tokens = 6000
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{port}/v1"
api_style = "completions"
''')
engine = None
def start_engine():
    global engine
    engine = subprocess.Popen([oxil, "--model-dir", model, "--host", "127.0.0.1", "--port", port, "--ssd-cache-dir", cache,
                               "--vision", "off", "--idle-unload-secs", "0"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(120):
        try: urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2); return
        except Exception: time.sleep(2)
    raise SystemExit("engine did not start")
def stop_engine():
    engine.send_signal(signal.SIGTERM); engine.wait(60)
class Agent:
    def __init__(self):
        self.p = subprocess.Popen([exe, "--acp", "--guarded", "--no-project-config"], cwd=proj,
            env=dict(os.environ, ZS_DATA_DIR=data, ZS_CONFIG_DIR=cfg), stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.events, self.q, self.n = [], queue.Queue(), 0
        threading.Thread(target=self.read, daemon=True).start()
        self.call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})
    def read(self):
        for line in self.p.stdout:
            m = json.loads(line)
            if "id" in m and "method" not in m: self.q.put(m)
            elif m.get("method") == "session/update": self.events.append(m["params"]["update"])
            elif m.get("method") == "session/request_permission":      # approve inside the throwaway project
                opts = m["params"]["options"]
                pick = next((o for o in opts if o["kind"] == "allow_once"), opts[0])
                self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"outcome": {"outcome": "selected", "optionId": pick["optionId"]}}}) + "\n"); self.p.stdin.flush()
    def call(self, method, params):
        self.n += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params}) + "\n"); self.p.stdin.flush()
        while True:
            r = self.q.get(timeout=1500)
            if r["id"] == self.n: return r
    def say(self, text):
        before = len(self.events); t = time.time()
        self.call("session/prompt", {"sessionId": self.sid, "prompt": [{"type": "text", "text": text}]})
        time.sleep(0.3); evs = self.events[before:]
        ph = [(e["used"], (e.get("_meta") or {}).get("phase")) for e in evs if e["sessionUpdate"] == "usage_update"]
        tools = sum(1 for e in evs if e["sessionUpdate"] == "tool_call")
        return "".join(e["content"]["text"] for e in evs if e["sessionUpdate"] == "agent_message_chunk"), time.time() - t, ph, tools
rnd = random.Random(7)
words = "river stone lantern copper orbit meadow signal harvest ember glacier timber velvet anchor quartz willow canyon marble thistle compass saffron".split()
def filler(i, n=1500):
    return " ".join(rnd.choice(words) for _ in range(n))
start_engine()
a = Agent()
a.sid = a.call("session/new", {"cwd": proj, "mcpServers": []})["result"]["sessionId"]
def turn(label, text):
    out, s, ph, tools = a.say(text)
    print(f"[{label}] {s:6.1f}s tools={tools} usage={ph}", flush=True); return out
turn("fact1", "Remember: the project code word is TANGERINE-77. Reply with just OK.")
turn("tool", "Read notes.txt and tell me the ticket number in one short sentence.")
turn("edit", "Create a file named result.txt in this folder containing exactly the line: status=green")
for i in range(notes):
    turn(f"note{i+1}", f"Archive note {i+1} (do not analyse, the reference code of this note is NOTE-{i+1}-{i*7+11}). Text: {filler(i)}\nReply with just OK.")
turn("fact2", "Also remember: the release owner is Dr. Okafor. Reply with just OK.")
checks = [("code word", "Without using any tool, what is the project code word?", "tangerine-77"),
          ("ticket (tool result)", "Without using any tool, what ticket number did you read from notes.txt?", "tkt-48213"),
          ("file created", "Without using any tool, which file did you create and what did it contain?", "status=green"),
          ("release owner", "Without using any tool, who is the release owner?", "okafor")]
def ask(agent, tag):
    res = {}
    for name, q_, want in checks:
        out, s, ph, tools = agent.say(q_)
        res[name] = want in out.lower()
        print(f"{tag} {name}: {'PASS' if res[name] else 'FAIL'} tools={tools} {s:.1f}s :: {out.strip()[:120]!r}", flush=True)
    return res
before = ask(a, "BEFORE")
a.p.kill(); stop_engine()                       # quit the app
print("--- restarted agent and engine ---", flush=True)
start_engine(); b = Agent(); b.sid = a.sid
t = time.time(); r = b.call("session/load", {"sessionId": a.sid, "cwd": proj, "mcpServers": []})
print(f"session/load {time.time()-t:.1f}s ok={'error' not in r}", flush=True)
first = b.say("Without using any tool, what is the project code word?")
print(f"AFTER first turn (cold engine) {first[1]:.1f}s usage={first[2]} :: {first[0].strip()[:100]!r}", flush=True)
after = ask(b, "AFTER")
out = b.say("Now append a second line to result.txt: owner=okafor")
print(f"AFTER continue-work tools={out[3]} {out[1]:.1f}s", flush=True)
print("result.txt:", repr(open(os.path.join(proj, "result.txt")).read()))
print(f"SUMMARY window={window} before={sum(before.values())}/{len(checks)} after={sum(after.values())}/{len(checks)}")
b.p.kill(); stop_engine()
