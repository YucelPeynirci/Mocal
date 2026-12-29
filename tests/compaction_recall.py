"""Recall after compaction on a real engine (not part of the stub checks).
usage: compaction_recall.py <zerostack-binary> <engine-port> <window> [turns]
Plants four facts (two in chat, one read from a file by a tool, one late), runs filler turns so the
window compacts, then asks for the facts back. Prints phases, per-turn seconds and recall results."""
import json, os, subprocess, sys, tempfile, time, threading, queue

exe, port, window = sys.argv[1], sys.argv[2], int(sys.argv[3])
turns = int(sys.argv[4]) if len(sys.argv) > 4 else 14
root = tempfile.mkdtemp()
cfg, data, proj = (os.path.join(root, d) for d in ("cfg", "data", "proj"))
for d in (cfg, data, proj): os.makedirs(d)
open(os.path.join(proj, "notes.txt"), "w").write("The deploy ticket number is TKT-48213.\n")
open(os.path.join(cfg, "config.toml"), "w").write(f'''provider = "local"
model = "qwen4"
reasoning = "off"
enable-exa-mcp = false
enable-context7-mcp = false
enable-grepapp-mcp = false
deny_repeated_reads = false
compact_enabled = true
context_window = {window}
reserve_tokens = 600
keep_recent_tokens = 1500
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{port}/v1"
api_style = "completions"
''')
env = dict(os.environ, ZS_DATA_DIR=data, ZS_CONFIG_DIR=cfg)
p = subprocess.Popen([exe, "--acp", "--guarded", "--no-project-config"], cwd=proj, env=env, stdin=subprocess.PIPE,
                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
events, q, n = [], queue.Queue(), [0]
def reader():
    for line in p.stdout:
        m = json.loads(line)
        if "id" in m and "method" not in m: q.put(m)
        elif m.get("method") == "session/update": events.append(m["params"]["update"])
threading.Thread(target=reader, daemon=True).start()
def call(method, params):
    n[0] += 1
    p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params}) + "\n"); p.stdin.flush()
    while True:
        r = q.get(timeout=900)
        if r["id"] == n[0]: return r
call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})
sid = call("session/new", {"cwd": proj, "mcpServers": []})["result"]["sessionId"]
def say(text):
    before = len(events); t = time.time()
    call("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]})
    time.sleep(0.3); evs = events[before:]
    ph = [(e["used"], (e.get("_meta") or {}).get("phase")) for e in evs if e["sessionUpdate"] == "usage_update"]
    tools = sum(1 for e in evs if e["sessionUpdate"] == "tool_call")
    return "".join(e["content"]["text"] for e in evs if e["sessionUpdate"] == "agent_message_chunk"), time.time() - t, ph, tools
topics = ["how a hash map handles collisions", "the history of the metric system", "how TCP congestion control works",
          "why bread rises", "how a B-tree stays balanced", "the water cycle", "how public-key encryption works",
          "how tides form", "what a garbage collector does", "how vaccines train immunity", "how a compiler optimizes loops",
          "how glaciers move", "how DNS resolution works", "why the sky is blue", "how an SSD wears out"]
log = []
def turn(label, text):
    out, s, ph, tools = say(text)
    print(f"[{label}] {s:6.1f}s tools={tools} usage={ph}", flush=True)
    log.append((label, s, ph)); return out
turn("fact1", "Remember this: my project code word is TANGERINE-77. Reply with just OK.")
turn("fact2", "Also remember: the staging server is called harbor-nine and its port is 5409. Reply with just OK.")
turn("tool", "Read notes.txt and tell me the ticket number in one short sentence.")
for i in range(turns):
    turn(f"fill{i+1}", f"In about 250 words, explain {topics[i % len(topics)]}.")
turn("fact4", "One more thing to remember: the release owner is Dr. Okafor. Reply with just OK.")
for i in range(2): turn(f"fill-late{i+1}", f"In about 250 words, explain {topics[(turns + i) % len(topics)]}.")
checks = [("code word", "Without using any tool, what is my project code word?", "tangerine-77"),
          ("server+port", "Without using any tool, what is the staging server called and which port does it use?", "harbor-nine"),
          ("port", "Without using any tool, what port did I say the staging server uses?", "5409"),
          ("ticket (tool result)", "Without using any tool, what was the deploy ticket number you read from notes.txt?", "tkt-48213"),
          ("late fact", "Without using any tool, who is the release owner?", "okafor")]
score = 0
for name, q_, want in checks:
    out, s, ph, tools = say(q_)
    ok = want in out.lower() and tools == 0 if name != "ticket (tool result)" else want in out.lower()
    score += ok
    print(f"RECALL {name}: {'PASS' if ok else 'FAIL'} tools={tools} {s:.1f}s :: {out.strip()[:140]!r}", flush=True)
phases = [x[1] for _, _, ph in log for x in ph]
print(f"SUMMARY window={window} compactions={phases.count('compacting')} recall={score}/{len(checks)} total_s={sum(s for _, s, _ in log):.0f}")
p.kill()
