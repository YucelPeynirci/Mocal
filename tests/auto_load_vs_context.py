"""Real-engine verification of Auto compaction: context bloat vs external GPU load.
usage: auto_load_vs_context.py <zerostack> <micromlx> <model-dir> <port> <mode:context|gpu_load> [metal_stress]
Modes:
  context  - Idle Mac: cold reload 1, warm turn, cold reload 2 -> Auto compacts; cold reload 3 is faster and recalls early facts.
  gpu_load - External GPU load (metal_stress) during 2 cold reloads -> prefill rate drops below baseline -> Auto does NOT compact.
"""
import json, os, random, signal, subprocess, sys, tempfile, time, threading, queue, urllib.request

exe, engine_bin, model, port, mode = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
metal_bin = sys.argv[6] if len(sys.argv) > 6 else None
min_ctx = 32000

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
compact_on_slowdown = true
mid_turn_compact_threshold = 0.80
context_window = 1048576
[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:{port}/v1"
api_style = "completions"
''')

engine = None
stress = None
p = None

def start_engine():
    global engine
    cache = tempfile.mkdtemp(dir=root)
    engine = subprocess.Popen(
        [engine_bin, "--model-dir", model, "--host", "127.0.0.1", "--port", port,
         "--ssd-cache-dir", cache, "--vision", "off"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    for _ in range(120):
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=2)
            return
        except Exception:
            time.sleep(2)
    raise SystemExit("engine did not start")

def stop_engine():
    global engine
    if engine and engine.poll() is None:
        engine.send_signal(signal.SIGTERM)
        try: engine.wait(60)
        except Exception: engine.kill()
    engine = None

try:
    start_engine()
    p = subprocess.Popen(
        [exe, "--acp", "--guarded", "--no-project-config"], cwd=proj,
        env=dict(os.environ, ZS_DATA_DIR=data, ZS_CONFIG_DIR=cfg),
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    )
    events, q, n = [], queue.Queue(), [0]
    def reader():
        for line in p.stdout:
            m = json.loads(line)
            if "id" in m and "method" not in m: q.put(m)
            elif m.get("method") == "session/request_permission":  # no notes: facts must survive in the context itself
                pick = next(o for o in m["params"]["options"] if o["kind"] == "reject_once")
                print("permission rejected:", str(m["params"].get("toolCall", {}).get("title"))[:60], flush=True)
                p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {"outcome": {"outcome": "selected", "optionId": pick["optionId"]}}}) + "\n")
                p.stdin.flush()
            elif m.get("method") == "session/update": events.append(m["params"]["update"])
    threading.Thread(target=reader, daemon=True).start()

    def call(method, params):
        n[0] += 1
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params}) + "\n")
        p.stdin.flush()
        while True:
            r = q.get(timeout=600)
            if r["id"] == n[0]: return r

    call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})
    sid = call("session/new", {"cwd": proj, "mcpServers": []})["result"]["sessionId"]
    used = [0]

    def turn(label, text):
        before = len(events); t = time.time()
        call("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]})
        time.sleep(0.3); evs = events[before:]; s = time.time() - t
        ph = [(e["used"], (e.get("_meta") or {}).get("phase")) for e in evs if e["sessionUpdate"] == "usage_update"]
        reply = "".join(e["content"]["text"] for e in evs if e["sessionUpdate"] == "agent_message_chunk").strip()
        if ph: used[0] = ph[-1][0]
        print(f"[{label}] {s:6.1f}s usage={ph} reply={reply[:80]!r}", flush=True)
        return s, ph, reply

    turn("seed", "Remember these project facts: codename is AMBER-4917 and service port is 7342. Reply OK.")
    rnd = random.Random(42)
    words = "river stone lantern copper orbit meadow signal harvest ember glacier timber velvet anchor quartz willow canyon marble thistle compass saffron".split()
    i = 0
    while used[0] < min_ctx:
        i += 1
        turn(f"note{i}", f"Archive note {i} (do not analyse). Text: {' '.join(rnd.choice(words) for _ in range(1500))}\nReply with just OK.")
    print(f"--- context built: {used[0]} tokens (mode={mode}) ---", flush=True)

    if mode == "context":
        # Cold reload 1, then a warm turn in between, then cold reload 2 -> must still compact.
        stop_engine(); start_engine()
        s1, ph1, _ = turn("cold1", "In 40 words, explain how tides form.")
        sw, phw, _ = turn("warm1", "What is 2 + 2? Reply with just the number.")
        stop_engine(); start_engine()
        s2, ph2, _ = turn("cold2", "In 40 words, explain how DNS resolution works.")
        stop_engine(); start_engine()
        s3, ph3, r3 = turn("cold3_recall", "Without using tools, what were the project codename and service port from my first message?")
        all_ph = [x[1] for x in ph1 + phw + ph2 + ph3]
        recalled = ("AMBER-4917" in r3) and ("7342" in r3)
        print(f"SUMMARY mode=context compactions={all_ph.count('compacting')} cold_s={[round(s1,1), round(s2,1), round(s3,1)]} warm_s={round(sw,1)} final_ctx={used[0]} recalled={recalled}", flush=True)
        sys.exit(0 if (all_ph.count("compacting") == 1 and s3 < s1 * 0.65 and recalled) else 1)

    elif mode == "gpu_load":
        if not metal_bin:
            raise SystemExit("metal_stress binary path required for gpu_load mode")
        stress = subprocess.Popen([metal_bin], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        line = stress.stdout.readline().strip()
        print(f"STRESS started: {line}", flush=True)
        time.sleep(1.0)
        stop_engine(); start_engine()
        s1, ph1, _ = turn("loaded_cold1", "In 20 words, explain how tides form.")
        stop_engine(); start_engine()
        s2, ph2, _ = turn("loaded_cold2", "In 20 words, explain how DNS works.")
        all_ph = [x[1] for x in ph1 + ph2]
        print(f"SUMMARY mode=gpu_load compactions={all_ph.count('compacting')} loaded_cold_s={[round(s1,1), round(s2,1)]} final_ctx={used[0]}", flush=True)
        sys.exit(0 if all_ph.count("compacting") == 0 else 1)
    else:
        raise SystemExit(f"unknown mode: {mode}")
finally:
    if stress and stress.poll() is None:
        stress.terminate()
        try: stress.wait(5)
        except Exception: stress.kill()
    if p and p.poll() is None:
        p.kill()
    stop_engine()
