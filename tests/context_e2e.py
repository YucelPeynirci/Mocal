"""ZeroStack ACP context-usage check against tests/support/stub_openai.py (port 18999).
usage: context_e2e.py <zerostack-binary>
Checks: no usage without a configured window; measured usage after a turn;
`compacting` then `estimated` around a real compaction; neutral engine prompt."""
import json, os, subprocess, sys, tempfile, time, threading, queue

exe = sys.argv[1]
here = os.path.dirname(os.path.abspath(__file__))
os.environ["STUB_SLOW_US_PER_TOKEN"] = "650"    # simulated cold prefill, 0.65 ms/token (~1538 tok/s)
stub = subprocess.Popen([sys.executable, "-I", os.path.join(here, "support", "stub_openai.py")],
                        stderr=open(os.environ.get("STUBLOG", os.devnull), "w"))
time.sleep(1)

def run(window, keep=200, adaptive=True):
    root = tempfile.mkdtemp()
    cfg = os.path.join(root, "cfg"); data = os.path.join(root, "data"); proj = os.path.join(root, "proj")
    for d in (cfg, data, proj): os.makedirs(d)
    extra = f"compact_enabled = true\ncompact_on_slowdown = {str(adaptive).lower()}\ncontext_window = {window}\nreserve_tokens = 100\nkeep_recent_tokens = {keep}\n" if window else ""
    open(os.path.join(cfg, "config.toml"), "w").write(f'''provider = "local"
model = "stub"
reasoning = "off"
enable-exa-mcp = false
{extra}[custom_providers.local]
provider_type = "openai"
base_url = "http://127.0.0.1:18999/v1"
api_style = "completions"
''')
    env = dict(os.environ, ZS_DATA_DIR=data, ZS_CONFIG_DIR=cfg)
    p = subprocess.Popen([exe, "--acp", "--guarded"], cwd=proj, env=env, stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    events, replies, q = [], {}, queue.Queue()
    def reader():
        for line in p.stdout:
            m = json.loads(line)
            if os.environ.get("DBG"): print("<<", line[:200].strip(), file=sys.stderr)
            if "id" in m and "method" not in m: q.put(m)
            elif m.get("method") == "session/update":
                u = m["params"]["update"]; events.append(u)
    threading.Thread(target=reader, daemon=True).start()
    n = [0]
    def call(method, params):
        n[0] += 1
        p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n[0], "method": method, "params": params}) + "\n"); p.stdin.flush()
        while True:
            r = q.get(timeout=300)
            if r["id"] == n[0]: return r
    call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})
    sid = call("session/new", {"cwd": proj, "mcpServers": []})["result"]["sessionId"]
    def say(text):
        before = len(events)
        call("session/prompt", {"sessionId": sid, "prompt": [{"type": "text", "text": text}]})
        time.sleep(0.3)
        return events[before:]
    return p, say

def usage(evs): return [(e["used"], e["size"], (e.get("_meta") or {}).get("phase")) for e in evs if e["sessionUpdate"] == "usage_update"]
def text(evs): return "".join(e["content"]["text"] for e in evs if e["sessionUpdate"] == "agent_message_chunk")

ok = True
def check(name, cond, detail=""):
    global ok; ok &= bool(cond); print(("PASS " if cond else "FAIL ") + name, detail)

try:
    p, say = run(None)
    evs = say("lang?")
    check("neutral engine prompt", "english_default=False" in text(evs), text(evs))
    check("no usage event without a known window", usage(evs) == [], usage(evs))
    p.kill()

    p, say = run(1600)
    u = usage(say("count?"))
    check("measured usage after a turn", len(u) == 1 and u[0][2] == "measured" and u[0][0] > 0 and u[0][1] == 1600, u)
    seen = []
    for i in range(8):
        seen += usage(say("count? " + "filler " * 200))
    phases = [x[2] for x in seen]
    check("compacting precedes estimated", "compacting" in phases and "estimated" in phases
          and phases.index("compacting") < phases.index("estimated"), phases)
    est = [x for x in seen if x[2] == "estimated"]
    comp = [x for x in seen if x[2] == "compacting"]
    check("estimated count is below the pre-compaction count", est and comp and est[0][0] < comp[0][0], (comp[:1], est[:1]))
    check("compaction ended in a measured/estimated state", phases[-1] != "compacting", phases[-3:])
    p.kill()

    # Early compaction on a measured, context-caused slowdown (1M window: never near the limit).
    big = "x " * 50000                      # ~25K stub tokens per message
    def phases_of(prefix, turns, keep=2000):
        p, say = run(1_048_576, keep)
        out = []
        for i in range(turns):
            out += [x[2] for x in usage(say("count? " + prefix + big))]
        p.kill(); return out
    # A: large prompt, fast first token (warm KV reuse): never compacts.
    ph = phases_of("WARM ", 5)
    check("large but fast context is not compacted", "compacting" not in ph, ph)
    # B: short prompt, slow first token (load/expert reload): never compacts.
    p, say = run(1_048_576, 200)
    ph = []
    for i in range(6): ph += [x[2] for x in usage(say("count? short " + "filler " * 20))]
    p.kill()
    check("slow but short context is not compacted", "compacting" not in ph, ph)
    # B2: large prompt, mostly cached, but a slow first token (load): not a context problem.
    ph = phases_of("HOT ", 4)
    check("slow first token with a cached prefix is not compacted", "compacting" not in ph, ph)
    # C: large prompt and cold first token on consecutive turns: compacts once, then cools down.
    ph = phases_of("", 4)
    check("measured slow large context compacts early, once", ph.count("compacting") == 1 and "estimated" in ph, ph)
    # E: the same large cold prefills, but 2x slower than this machine has been (other apps): not the context.
    p, say = run(1_048_576, 2000)
    ph = []
    ph += [x[2] for x in usage(say("count? BASE " + "x " * 12000))]   # normal speed seen first
    for i in range(2): ph += [x[2] for x in usage(say("count? LOADED " + str(i) + big))]
    p.kill()
    check("slow because of machine load is not compacted early", "compacting" not in ph, ph)
    # F: cold reloads separated by warm turns still add up, at normal speed.
    p, say = run(1_048_576, 2000)
    ph = []
    ph += [x[2] for x in usage(say("count? BASE " + "x " * 12000))]
    ph += [x[2] for x in usage(say("count? COLD1 " + big))]
    for i in range(2): ph += [x[2] for x in usage(say("count? WARM " + big))]
    for i in range(2): ph += [x[2] for x in usage(say("count? COLD2 " + str(i) + big))]
    p.kill()
    check("cold reloads split by warm turns still compact", ph.count("compacting") == 1, ph)
    # D: same slow large context, but without the Auto flag: only the real limit compacts.
    p, say = run(1_048_576, 2000, adaptive=False)
    ph = []
    for i in range(4): ph += [x[2] for x in usage(say("count? " + big))]
    p.kill()
    check("without Auto a slow large context is not compacted early", "compacting" not in ph, ph)
finally:
    stub.kill()
sys.exit(0 if ok else 1)
