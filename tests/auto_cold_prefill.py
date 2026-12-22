"""Auto context check on a real engine: repeated cold prefills of a large context.
usage: auto_cold_prefill.py <zerostack> <oxil-server> <model-dir> <port> <adaptive:0|1> [min-context]
Builds a context of >= min-context (default 32000) tokens, then runs turns that each start on a freshly
started engine with an empty cache (what a reload after memory pressure or a restart looks like), so every
turn must prefill the whole context again. Prints seconds, usage and compaction phases per turn."""
import json, os, random, signal, subprocess, sys, tempfile, time, threading, queue, urllib.request

exe, oxil, model, port, adaptive = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5] == "1"
min_ctx = int(sys.argv[6]) if len(sys.argv) > 6 else 32000
root = tempfile.mkdtemp()
cfg, data, proj = (os.path.join(root, d) for d in ("cfg", "data", "proj"))
for d in (cfg, data, proj): os.makedirs(d)
open(os.path.join(cfg, "config.toml"), "w").write(f'''provider = "local"
model = "qwen4"
reasoning = "off"
enable-exa-mcp = false
enable-context7-mcp = false
enable-grepapp-mcp = false
compact_enabled = true
compact_on_slowdown = {str(adaptive).lower()}
context_window = 1048576
keep_recent_tokens = 6000
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{port}/v1"
api_style = "completions"
''')
engine = None
def start_engine():
    global engine
    cache = tempfile.mkdtemp(dir=root)           # empty cache: nothing to reuse
    engine = subprocess.Popen([oxil, "--model-dir", model, "--host", "127.0.0.1", "--port", port, "--ssd-cache-dir", cache,
                               "--vision", "off", "--idle-unload-secs", "0"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(120):
        try: urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2); return
        except Exception: time.sleep(2)
    raise SystemExit("engine did not start")
def stop_engine():
    engine.send_signal(signal.SIGTERM); engine.wait(60)
start_engine()
p = subprocess.Popen([exe, "--acp", "--guarded", "--no-project-config"], cwd=proj,
    env=dict(os.environ, ZS_DATA_DIR=data, ZS_CONFIG_DIR=cfg), stdin=subprocess.PIPE,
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
        r = q.get(timeout=1800)
        if r["id"] == n[0]: return r
call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})
sid = call("session/new", {"cwd": proj, "mcpServers": []})["result"]["sessionId"]
used = [0]
def turn(label, text):
    before = len(events); t = time.time()
    call("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]})
    time.sleep(0.3); evs = events[before:]; s = time.time() - t
    ph = [(e["used"], (e.get("_meta") or {}).get("phase")) for e in evs if e["sessionUpdate"] == "usage_update"]
    if ph: used[0] = ph[-1][0]
    print(f"[{label}] {s:6.1f}s usage={ph}", flush=True); return s, ph
rnd = random.Random(int(time.time()))
words = "river stone lantern copper orbit meadow signal harvest ember glacier timber velvet anchor quartz willow canyon marble thistle compass saffron".split()
i = 0
while used[0] < min_ctx:
    i += 1; turn(f"note{i}", f"Archive note {i} (do not analyse). Text: {' '.join(rnd.choice(words) for _ in range(1500))}\nReply with just OK.")
print(f"--- context {used[0]} tokens; every following turn starts on a freshly started engine ---", flush=True)
topics = ["how tides form", "how a B-tree stays balanced", "why bread rises", "how DNS resolution works", "how glaciers move"]
secs, phases = [], []
for k in range(5):
    stop_engine(); start_engine()
    s, ph = turn(f"cold{k+1}", f"In about 100 words, explain {topics[k]}.")
    secs.append(s); phases += [x[1] for x in ph]
print(f"SUMMARY adaptive={adaptive} compactions={phases.count('compacting')} cold_turn_seconds={[round(x) for x in secs]} final_context={used[0]}")
p.kill(); stop_engine()
