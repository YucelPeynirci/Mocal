#!/usr/bin/env python3
"""Headless supervised self-test and self-improvement loop for Mocal.

No UI automation is used. Mocal's own ZeroStack (ACP) and microMLX engine inspect
the repository, decide what to test and improve according to project goals
(AGENTS.md, README.md, TODO.md), apply edits, and run tests inside an isolated
git worktree.

The supervisor never polls continuously:
  1. `init`      creates an isolated worktree + state file and configures the
                 round budget (--max-rounds) and session policy.
  2. `run-round` runs exactly ONE autonomous Mocal round, collects git diff and
                 verification results, stops the agent, and exits so the
                 supervisor is woken up once to review.
  3. `approve`   commits approved edits, optionally rebuilds Mocal/ZeroStack,
                 restarts the engine if requested, and advances to the next
                 round (continuing the same ACP session or starting fresh).
  4. `reject`    records supervisor feedback (optionally reverting edits) so
                 the next round can correct course.
  5. `stop`      terminates any engine started by the loop (and optionally
                 removes the worktree).

All runtime state, logs, caches, and worktrees live under --work-dir (outside
the Git working tree).
"""
from __future__ import annotations

import argparse
import json
import os
import queue
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path
from typing import Any


DEFAULT_PORT = 18181
DEFAULT_CONTEXT_WINDOW = 1_048_576
DEFAULT_TIMEOUT_SECS = 1200


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def default_app_bundle() -> Path:
    return Path.home() / "Applications" / "Mocal.app"


def default_model_dir() -> Path:
    base = Path.home() / "Library" / "Application Support" / "Mocal" / "models"
    if base.is_dir():
        for child in sorted(base.iterdir()):
            if child.is_dir() and (child / "config.json").is_file():
                return child
    return base / "Qwen4-35B-A3B-oQ3e-mtp"


def run_cmd(
    args: list[str],
    cwd: Path | None = None,
    check: bool = True,
    timeout: int | None = None,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        args,
        cwd=str(cwd) if cwd else None,
        check=check,
        text=True,
        capture_output=True,
        timeout=timeout,
        env=env,
    )


def state_path(work_dir: Path) -> Path:
    return work_dir / "state.json"


def load_state(work_dir: Path) -> dict[str, Any]:
    p = state_path(work_dir)
    if not p.is_file():
        raise SystemExit(f"Loop state not found: {p} (run `init` first)")
    return json.loads(p.read_text(encoding="utf-8"))


def save_state(work_dir: Path, state: dict[str, Any]) -> None:
    p = state_path(work_dir)
    tmp = p.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    tmp.replace(p)


def pid_alive(pid: int | None) -> bool:
    if not pid or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def engine_healthy(port: int, timeout: float = 2.0) -> bool:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/health", timeout=timeout) as resp:
            return resp.status == 200
    except Exception:
        return False


def start_engine(state: dict[str, Any], work_dir: Path) -> int:
    port = int(state["port"])
    if state.get("external_engine"):
        if not engine_healthy(port):
            raise SystemExit(f"External engine on port {port} is not healthy")
        return 0

    existing = state.get("engine_pid")
    if pid_alive(existing) and engine_healthy(port):
        return int(existing)

    stop_engine(state)
    engine_bin = state["micromlx_bin"]
    model_dir = state["model_dir"]
    cache_dir = work_dir / "kv-cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    log_file = work_dir / "engine.log"

    cmd = [
        engine_bin,
        "--model-dir", model_dir,
        "--host", "127.0.0.1",
        "--port", str(port),
        "--ssd-cache-dir", str(cache_dir),
        "--ssd-max-gb", str(state.get("ssd_max_gb", 20)),
        "--vision", "off",
        "--idle-unload-secs", "0",
    ]
    with open(log_file, "ab") as lf:
        proc = subprocess.Popen(
            cmd,
            stdout=lf,
            stderr=lf,
            start_new_session=True,
        )
    state["engine_pid"] = proc.pid
    save_state(work_dir, state)

    deadline = time.time() + 180
    while time.time() < deadline:
        if not pid_alive(proc.pid):
            tail = log_file.read_text(encoding="utf-8", errors="replace")[-1500:]
            raise SystemExit(f"micromlx exited early (pid {proc.pid}):\n{tail}")
        if engine_healthy(port):
            return proc.pid
        time.sleep(1.5)

    stop_engine(state)
    raise SystemExit(f"micromlx did not become healthy on port {port} within 180s")


def stop_engine(state: dict[str, Any]) -> None:
    if state.get("external_engine"):
        return
    pid = state.get("engine_pid")
    if not pid_alive(pid):
        state["engine_pid"] = None
        return
    try:
        os.kill(int(pid), signal.SIGTERM)
    except OSError:
        state["engine_pid"] = None
        return
    deadline = time.time() + 30
    while time.time() < deadline and pid_alive(pid):
        time.sleep(0.5)
    if pid_alive(pid):
        try:
            os.kill(int(pid), signal.SIGKILL)
        except OSError:
            pass
    state["engine_pid"] = None


def write_zerostack_config(state: dict[str, Any], work_dir: Path) -> Path:
    cfg_dir = work_dir / "zs-config"
    cfg_dir.mkdir(parents=True, exist_ok=True)
    port = int(state["port"])
    reasoning = state.get("reasoning", "low")
    context_mode = state.get("context_mode", "auto")
    context_window = int(state.get("context_window", DEFAULT_CONTEXT_WINDOW))
    compact_on_slowdown = "true" if context_mode == "auto" else "false"
    cfg_text = (
        'provider = "local"\n'
        'model = "qwen4"\n'
        f'reasoning = "{reasoning}"\n'
        "enable-exa-mcp = false\n"
        "enable-context7-mcp = false\n"
        "enable-grepapp-mcp = false\n"
        "deny_repeated_reads = true\n"
        "compact_enabled = true\n"
        f"compact_on_slowdown = {compact_on_slowdown}\n"
        f"context_window = {context_window}\n"
        "reserve_tokens = 4096\n"
        "keep_recent_tokens = 12000\n"
        "\n"
        "[custom_providers.local]\n"
        'provider_type = "openai"\n'
        f'base_url = "http://127.0.0.1:{port}/v1"\n'
        'api_style = "completions"\n'
    )
    (cfg_dir / "config.toml").write_text(cfg_text, encoding="utf-8")
    return cfg_dir


DENY_PATTERNS = [
    re.compile(r"\bgit\s+push\b", re.IGNORECASE),
    re.compile(r"\bgit\s+reset\s+--hard\b", re.IGNORECASE),
    re.compile(r"\brm\s+-rf\s+(/|~|\.\.|\.(?:\s|$)|\.git\b)", re.IGNORECASE),
    re.compile(r"\bgh\s+release\b", re.IGNORECASE),
    re.compile(r"\bsudo\b", re.IGNORECASE),
    re.compile(r"\bsed\s+-n\b", re.IGNORECASE),
    re.compile(r">\s*/tmp/", re.IGNORECASE),
]


def should_allow_permission(title: str, allow_mutations: bool = True) -> tuple[bool, str]:
    if not allow_mutations:
        return False, "Phase 1 is read-only; finish your plan reply without running bash or editing files"
    for pat in DENY_PATTERNS:
        if pat.search(title):
            return False, f"blocked by safety rule: {pat.pattern}"
    return True, "allowed inside isolated worktree"


class ACPAgent:
    def __init__(
        self,
        zerostack_bin: str,
        worktree: Path,
        cfg_dir: Path,
        data_dir: Path,
        use_sandbox: bool,
        stderr_log: Path,
        events_log: Path,
    ) -> None:
        args = [zerostack_bin, "--acp", "--guarded", "--no-project-config"]
        if use_sandbox:
            args.extend(["--sandbox-required", "--sandbox-backend", "macos"])
        env = {k: v for k, v in os.environ.items() if not k.startswith("ZS_")}
        env["ZS_CONFIG_DIR"] = str(cfg_dir)
        env["ZS_DATA_DIR"] = str(data_dir)
        self._stderr = open(stderr_log, "wb")
        self._events_log = open(events_log, "w", encoding="utf-8")
        self.proc = subprocess.Popen(
            args,
            cwd=str(worktree),
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=self._stderr,
            text=True,
        )
        self._lock = threading.Lock()
        self._responses: queue.Queue[dict[str, Any]] = queue.Queue()
        self._next_id = 0
        self.allow_mutations = True
        self._active_sid: str | None = None
        self._tool_budget: int | None = None
        self._tool_count = 0
        self._coaching_streak = 0
        self._cancelled_by_budget = False
        self.events: list[dict[str, Any]] = []
        self.permissions: list[dict[str, Any]] = []
        self._reader = threading.Thread(target=self._read_loop, daemon=True)
        self._reader.start()
        self.call("initialize", {"protocolVersion": 1, "clientCapabilities": {}})

    def _send(self, payload: dict[str, Any]) -> None:
        assert self.proc.stdin is not None
        with self._lock:
            self.proc.stdin.write(json.dumps(payload) + "\n")
            self.proc.stdin.flush()

    def _read_loop(self) -> None:
        assert self.proc.stdout is not None
        for raw in self.proc.stdout:
            raw = raw.strip()
            if not raw:
                continue
            try:
                msg = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if "id" in msg and "method" not in msg:
                self._responses.put(msg)
            elif msg.get("method") == "session/update":
                upd = msg.get("params", {}).get("update")
                if isinstance(upd, dict):
                    self.events.append(upd)
                    kind = upd.get("sessionUpdate")
                    if kind in ("tool_call", "tool_call_update", "usage_update"):
                        self._log_event({"type": kind, "update": upd})
                    if kind == "tool_call":
                        self._tool_count += 1
                        if (
                            self._tool_budget is not None
                            and self._tool_count >= self._tool_budget
                            and not self._cancelled_by_budget
                            and self._active_sid
                        ):
                            self._cancelled_by_budget = True
                            self.cancel(self._active_sid)
                    elif kind == "tool_call_update":
                        txt = str(upd.get("content", ""))
                        if "Coaching:" in txt:
                            self._coaching_streak += 1
                            if self._coaching_streak >= 3 and not self._cancelled_by_budget and self._active_sid:
                                self._cancelled_by_budget = True
                                self.cancel(self._active_sid)
                        else:
                            self._coaching_streak = 0
            elif msg.get("method") == "session/request_permission":
                self._handle_permission(msg)

    def _log_event(self, entry: dict[str, Any]) -> None:
        try:
            entry["t"] = round(time.time(), 2)
            self._events_log.write(json.dumps(entry) + "\n")
            self._events_log.flush()
        except Exception:
            pass

    def _handle_permission(self, msg: dict[str, Any]) -> None:
        params = msg.get("params", {})
        tool_call = params.get("toolCall") or {}
        title = str(tool_call.get("title") or params.get("title") or "")
        options = params.get("options") or []
        allow, reason = should_allow_permission(title, allow_mutations=self.allow_mutations)
        if allow:
            pick = next(
                (o for o in options if o.get("kind") in ("allow_once", "allow_always")),
                options[0] if options else None,
            )
        else:
            pick = next(
                (o for o in options if o.get("kind") in ("reject_once", "reject_always")),
                options[-1] if options else None,
            )
        self.permissions.append({"title": title, "allowed": allow, "reason": reason})
        self._log_event({"type": "permission", "title": title, "allowed": allow, "reason": reason})
        if pick:
            self._send(
                {
                    "jsonrpc": "2.0",
                    "id": msg["id"],
                    "result": {"outcome": {"outcome": "selected", "optionId": pick["optionId"]}},
                }
            )
        else:
            self._send(
                {
                    "jsonrpc": "2.0",
                    "id": msg["id"],
                    "result": {"outcome": {"outcome": "cancelled"}},
                }
            )

    def call(self, method: str, params: dict[str, Any], timeout: int = DEFAULT_TIMEOUT_SECS) -> dict[str, Any]:
        self._next_id += 1
        req_id = self._next_id
        self._send({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params})
        deadline = time.time() + timeout
        while True:
            remaining = max(0.1, deadline - time.time())
            try:
                resp = self._responses.get(timeout=remaining)
            except queue.Empty:
                raise TimeoutError(f"ACP {method} timed out after {timeout}s")
            if resp.get("id") == req_id:
                if "error" in resp:
                    raise RuntimeError(f"ACP {method} error: {resp['error']}")
                return resp.get("result") or {}

    def cancel(self, session_id: str) -> None:
        self._send({"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": session_id}})

    def prompt(self, session_id: str, text: str, timeout: int, tool_budget: int | None = None) -> dict[str, Any]:
        self._active_sid = session_id
        self._tool_budget = tool_budget
        self._tool_count = 0
        self._coaching_streak = 0
        self._cancelled_by_budget = False
        try:
            return self.call(
                "session/prompt",
                {"sessionId": session_id, "prompt": [{"type": "text", "text": text}]},
                timeout=timeout,
            )
        finally:
            self._tool_budget = None
            self._active_sid = None

    def close(self) -> None:
        try:
            if self.proc.poll() is None:
                self.proc.terminate()
                try:
                    self.proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
        finally:
            self._stderr.close()
            self._events_log.close()


def build_decide_prompt(state: dict[str, Any], round_num: int, resumed: bool) -> str:
    max_rounds = state["max_rounds"]
    feedback = state.get("pending_feedback")
    history = state.get("rounds", [])
    prior_summary = ""
    if history:
        lines = []
        for r in history[-5:]:
            lines.append(
                f"- Round {r['round']}: decision={r.get('decision', 'pending')} "
                f"files={r.get('changed_files', [])} summary={r.get('agent_summary', '')[:160]}"
            )
        prior_summary = "Previous rounds:\n" + "\n".join(lines) + "\n\n"

    feedback_block = ""
    if feedback:
        feedback_block = f"Supervisor feedback from the last round:\n{feedback}\n\n"

    if not resumed:
        intro = (
            f"You are running headless self-improvement Round {round_num} of {max_rounds} "
            "on Mocal in an isolated git worktree.\n"
        )
    else:
        intro = (
            f"You were restarted after supervisor review and resumed in the same session for "
            f"Round {round_num} of {max_rounds}.\n"
        )

    worktree = Path(state["worktree"])
    sources = sorted(p.name for p in (worktree / "app/Sources/Mocal").glob("*.swift")) if (worktree / "app/Sources/Mocal").is_dir() else []
    tests = sorted(p.name for p in (worktree / "app/Tests/MocalTests").glob("*.swift")) if (worktree / "app/Tests/MocalTests").is_dir() else []
    inventory = (
        f"Available Swift files:\n"
        f"- app/Sources/Mocal/: {', '.join(sources)}\n"
        f"- app/Tests/MocalTests/: {', '.join(tests)}\n\n"
    ) if sources else ""

    return (
        intro
        + prior_summary
        + feedback_block
        + inventory
        + "Phase 1 (Decide only — do NOT edit files or run bash yet):\n"
        "1. Read AGENTS.md and TODO.md (skip if already in this session), then pick and read ONLY 2-3 Swift files from the list above "
        "(stop reading as soon as you find one clear issue; do NOT read all files).\n"
        "2. Based on Mocal's project goals, choose ONE concrete, high-value bug, missing unit test, or reliability/performance improvement.\n"
        "3. Reply concisely (under 15 lines) with:\n"
        "   - Target file(s)\n"
        "   - Exact bug or improvement and why it matters\n"
        "   - Verification test you will run\n"
    )


def build_implement_prompt() -> str:
    return (
        "Phase 2 (Implement & Verify):\n"
        "Now implement ONLY the single focused fix/improvement you just chose in Phase 1.\n"
        "1. Apply the minimal edit directly with `edit`/`write` (add or update a unit test if appropriate).\n"
        "2. Run `cd app && swift test` (and any other targeted test you chose) via `bash` and confirm it passes.\n"
        "3. Do not commit or push; the supervisor will review your diff.\n"
        "4. End your reply with these exact marker lines:\n"
        "SUMMARY: <one concise sentence describing what you tested and changed>\n"
        "NEXT_SESSION: <same or fresh — your recommendation for the next round after restart>\n"
        "NEXT_IDEA: <short idea for the next round, or 'none' if no clear follow-up>\n"
    )


def extract_marker(text: str, key: str, default: str = "") -> str:
    m = re.search(rf"^{re.escape(key)}:\s*(.+)$", text, re.MULTILINE)
    return m.group(1).strip() if m else default


def run_verification(worktree: Path) -> dict[str, Any]:
    app_dir = worktree / "app"
    if not app_dir.is_dir():
        return {"ran": False, "passed": True, "summary": "no app/ directory"}
    t0 = time.time()
    proc = run_cmd(["swift", "test"], cwd=app_dir, check=False, timeout=300)
    elapsed = round(time.time() - t0, 1)
    combined = (proc.stdout + "\n" + proc.stderr).strip()
    tail_lines = combined.splitlines()[-15:]
    return {
        "ran": True,
        "passed": proc.returncode == 0,
        "returncode": proc.returncode,
        "elapsed_secs": elapsed,
        "tail": "\n".join(tail_lines),
    }


def git_snapshot(worktree: Path) -> dict[str, Any]:
    st = run_cmd(["git", "status", "--porcelain"], cwd=worktree).stdout
    changed = [line[3:].strip() for line in st.splitlines() if line.strip()]
    diff_stat = run_cmd(["git", "diff", "--stat"], cwd=worktree).stdout.strip()
    diff_full = run_cmd(["git", "diff"], cwd=worktree).stdout
    return {
        "changed_files": changed,
        "diff_stat": diff_stat,
        "diff_bytes": len(diff_full.encode("utf-8")),
        "diff": diff_full,
    }


# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------


def cmd_init(args: argparse.Namespace) -> None:
    root = repo_root()
    work_dir = Path(args.work_dir).resolve()
    if state_path(work_dir).exists() and not args.force:
        raise SystemExit(f"Work dir already initialized: {work_dir} (use --force or a new dir)")

    work_dir.mkdir(parents=True, exist_ok=True)
    app_bundle = Path(args.app_bundle).expanduser().resolve()
    micromlx_bin = Path(args.micromlx_bin).expanduser().resolve() if args.micromlx_bin else (app_bundle / "Contents/Helpers/micromlx")
    zs_bin = Path(args.zerostack_bin).expanduser().resolve() if args.zerostack_bin else (app_bundle / "Contents/Helpers/zerostack")
    model_dir = Path(args.model_dir).expanduser().resolve() if args.model_dir else default_model_dir()

    if not zs_bin.is_file():
        raise SystemExit(f"zerostack binary not found: {zs_bin}")
    if not args.external_engine:
        if not micromlx_bin.is_file():
            raise SystemExit(f"micromlx binary not found: {micromlx_bin}")
        if not model_dir.is_dir():
            raise SystemExit(f"model directory not found: {model_dir}")

    run_id = time.strftime("%Y%m%d-%H%M%S")
    branch = args.branch or f"self-dev/{run_id}"
    worktree = work_dir / "worktree"
    if worktree.exists():
        raise SystemExit(f"Worktree path already exists: {worktree}")

    base_ref = args.base_ref or "HEAD"
    run_cmd(["git", "worktree", "add", "-b", branch, str(worktree), base_ref], cwd=root)

    state: dict[str, Any] = {
        "run_id": run_id,
        "repo_root": str(root),
        "work_dir": str(work_dir),
        "worktree": str(worktree),
        "branch": branch,
        "base_commit": run_cmd(["git", "rev-parse", "HEAD"], cwd=worktree).stdout.strip(),
        "micromlx_bin": str(micromlx_bin),
        "zerostack_bin": str(zs_bin),
        "model_dir": str(model_dir),
        "port": args.port,
        "external_engine": bool(args.external_engine),
        "engine_pid": None,
        "ssd_max_gb": args.ssd_max_gb,
        "reasoning": args.reasoning,
        "context_mode": args.context_mode,
        "context_window": args.context_window,
        "use_sandbox": bool(args.sandbox),
        "max_rounds": args.max_rounds,
        "session_policy": args.session_policy,
        "next_session_mode": "fresh",
        "current_session_id": None,
        "pending_feedback": None,
        "awaiting_review": False,
        "rounds": [],
    }
    save_state(work_dir, state)
    print(json.dumps({
        "status": "initialized",
        "work_dir": str(work_dir),
        "worktree": str(worktree),
        "branch": branch,
        "max_rounds": args.max_rounds,
        "session_policy": args.session_policy,
        "context_mode": args.context_mode,
    }, indent=2))


def cmd_run_round(args: argparse.Namespace) -> None:
    work_dir = Path(args.work_dir).resolve()
    state = load_state(work_dir)
    if state.get("awaiting_review"):
        raise SystemExit("Previous round is awaiting supervisor review (`approve` or `reject` first).")

    completed_rounds = len(state["rounds"])
    if completed_rounds >= int(state["max_rounds"]):
        raise SystemExit(f"Reached max_rounds ({state['max_rounds']}). Use `stop` or increase max_rounds.")

    round_num = completed_rounds + 1
    worktree = Path(state["worktree"])
    cfg_dir = write_zerostack_config(state, work_dir)
    data_dir = work_dir / "zs-data"
    data_dir.mkdir(parents=True, exist_ok=True)

    start_engine(state, work_dir)

    stderr_log = work_dir / f"round-{round_num}-agent.stderr.log"
    events_log = work_dir / f"round-{round_num}-events.jsonl"
    agent = ACPAgent(
        zerostack_bin=state["zerostack_bin"],
        worktree=worktree,
        cfg_dir=cfg_dir,
        data_dir=data_dir,
        use_sandbox=bool(state.get("use_sandbox")),
        stderr_log=stderr_log,
        events_log=events_log,
    )

    session_mode = args.session or state.get("next_session_mode", "fresh")
    prev_sid = state.get("current_session_id")
    resumed = False
    try:
        if session_mode == "same" and prev_sid:
            agent.call("session/load", {"sessionId": prev_sid, "cwd": str(worktree), "mcpServers": []})
            sid = prev_sid
            resumed = True
        else:
            res = agent.call("session/new", {"cwd": str(worktree), "mcpServers": []})
            sid = res["sessionId"]
            resumed = False

        before_events = len(agent.events)
        t0 = time.time()
        if args.prompt:
            prompt_res = agent.prompt(sid, args.prompt, timeout=args.timeout, tool_budget=40)
        else:
            decide_timeout = max(240, args.timeout // 2)
            agent.allow_mutations = False
            agent.prompt(
                sid,
                build_decide_prompt(state, round_num, resumed=resumed),
                timeout=decide_timeout,
                tool_budget=10,
            )
            if agent._cancelled_by_budget:
                agent.prompt(
                    sid,
                    "Stop calling tools now. Based on what you already read, reply immediately with your concise Phase 1 plan "
                    "(target file, exact bug/improvement, verification test).",
                    timeout=120,
                    tool_budget=1,
                )
            agent.allow_mutations = True
            prompt_res = agent.prompt(
                sid,
                build_implement_prompt(),
                timeout=args.timeout,
                tool_budget=25,
            )
        elapsed = round(time.time() - t0, 1)
        time.sleep(0.2)
        evs = agent.events[before_events:]
    finally:
        agent.close()

    reply = "".join(
        (e.get("content") or {}).get("text", "")
        for e in evs
        if e.get("sessionUpdate") == "agent_message_chunk"
    ).strip()
    tool_calls = sum(1 for e in evs if e.get("sessionUpdate") == "tool_call")
    usage = [
        {"used": e.get("used"), "size": e.get("size"), "phase": (e.get("_meta") or {}).get("phase")}
        for e in evs
        if e.get("sessionUpdate") == "usage_update"
    ]

    snap = git_snapshot(worktree)
    verify = run_verification(worktree) if not args.skip_verify else {"ran": False, "passed": None}

    agent_summary = extract_marker(reply, "SUMMARY", reply.splitlines()[-1] if reply else "")
    rec_session = extract_marker(reply, "NEXT_SESSION", "same").lower()
    if rec_session not in ("same", "fresh"):
        rec_session = "same"
    next_idea = extract_marker(reply, "NEXT_IDEA", "")

    diff_file = work_dir / f"round-{round_num}.diff"
    diff_file.write_text(snap["diff"], encoding="utf-8")
    reply_file = work_dir / f"round-{round_num}-reply.md"
    reply_file.write_text(reply + "\n", encoding="utf-8")

    record = {
        "round": round_num,
        "session_id": sid,
        "resumed": resumed,
        "stop_reason": prompt_res.get("stopReason", "unknown"),
        "elapsed_secs": elapsed,
        "tool_calls": tool_calls,
        "permissions": agent.permissions,
        "usage": usage[-3:],
        "changed_files": snap["changed_files"],
        "diff_stat": snap["diff_stat"],
        "diff_file": str(diff_file),
        "reply_file": str(reply_file),
        "verification": verify,
        "agent_summary": agent_summary,
        "recommended_next_session": rec_session,
        "next_idea": next_idea,
        "decision": "pending",
    }
    state["rounds"].append(record)
    state["current_session_id"] = sid
    state["pending_feedback"] = None
    state["awaiting_review"] = True
    save_state(work_dir, state)

    print(json.dumps({
        "status": "awaiting_supervisor_review",
        "round": round_num,
        "max_rounds": state["max_rounds"],
        "resumed_session": resumed,
        "session_id": sid,
        "elapsed_secs": elapsed,
        "tool_calls": tool_calls,
        "usage_tail": usage[-2:],
        "changed_files": snap["changed_files"],
        "diff_stat": snap["diff_stat"],
        "diff_file": str(diff_file),
        "reply_file": str(reply_file),
        "verification_passed": verify.get("passed"),
        "agent_summary": agent_summary,
        "recommended_next_session": rec_session,
        "next_idea": next_idea,
    }, indent=2))


def cmd_approve(args: argparse.Namespace) -> None:
    work_dir = Path(args.work_dir).resolve()
    state = load_state(work_dir)
    if not state.get("awaiting_review") or not state["rounds"]:
        raise SystemExit("No round is currently awaiting review.")

    rec = state["rounds"][-1]
    worktree = Path(state["worktree"])
    snap = git_snapshot(worktree)
    commit_sha = None

    if snap["changed_files"] and not args.no_commit:
        run_cmd(["git", "add", "-A"], cwd=worktree)
        msg = args.message or f"Self-dev round {rec['round']}: {rec.get('agent_summary') or 'approved changes'}"
        run_cmd(["git", "commit", "-m", msg], cwd=worktree)
        commit_sha = run_cmd(["git", "rev-parse", "--short", "HEAD"], cwd=worktree).stdout.strip()

    rebuilt = False
    if args.rebuild_app:
        run_cmd(["swift", "build", "-c", "release"], cwd=worktree / "app", timeout=300)
        rebuilt = True

    engine_restarted = False
    if args.restart_engine and not state.get("external_engine"):
        stop_engine(state)
        start_engine(state, work_dir)
        engine_restarted = True

    policy = state.get("session_policy", "auto")
    if args.next_session:
        next_mode = args.next_session
    elif policy in ("same", "fresh"):
        next_mode = policy
    else:
        next_mode = rec.get("recommended_next_session", "same")

    rec["decision"] = "approved"
    rec["commit"] = commit_sha
    rec["rebuilt_app"] = rebuilt
    rec["engine_restarted"] = engine_restarted
    rec["supervisor_note"] = args.feedback or ""
    state["next_session_mode"] = next_mode
    state["pending_feedback"] = args.feedback
    state["awaiting_review"] = False
    save_state(work_dir, state)

    print(json.dumps({
        "status": "approved",
        "round": rec["round"],
        "commit": commit_sha,
        "rebuilt_app": rebuilt,
        "engine_restarted": engine_restarted,
        "next_session_mode": next_mode,
        "rounds_remaining": max(0, int(state["max_rounds"]) - len(state["rounds"])),
    }, indent=2))


def cmd_reject(args: argparse.Namespace) -> None:
    work_dir = Path(args.work_dir).resolve()
    state = load_state(work_dir)
    if not state.get("awaiting_review") or not state["rounds"]:
        raise SystemExit("No round is currently awaiting review.")

    rec = state["rounds"][-1]
    worktree = Path(state["worktree"])
    reverted = False
    if args.revert:
        run_cmd(["git", "checkout", "--", "."], cwd=worktree)
        run_cmd(["git", "clean", "-fd"], cwd=worktree)
        reverted = True

    next_mode = args.next_session or ("same" if state.get("session_policy") != "fresh" else "fresh")
    rec["decision"] = "rejected"
    rec["reverted"] = reverted
    rec["supervisor_note"] = args.feedback
    state["next_session_mode"] = next_mode
    state["pending_feedback"] = args.feedback
    state["awaiting_review"] = False
    save_state(work_dir, state)

    print(json.dumps({
        "status": "rejected",
        "round": rec["round"],
        "reverted": reverted,
        "next_session_mode": next_mode,
        "rounds_remaining": max(0, int(state["max_rounds"]) - len(state["rounds"])),
    }, indent=2))


def cmd_status(args: argparse.Namespace) -> None:
    work_dir = Path(args.work_dir).resolve()
    state = load_state(work_dir)
    print(json.dumps({
        "run_id": state["run_id"],
        "branch": state["branch"],
        "worktree": state["worktree"],
        "max_rounds": state["max_rounds"],
        "rounds_completed": len(state["rounds"]),
        "awaiting_review": state["awaiting_review"],
        "next_session_mode": state["next_session_mode"],
        "engine_alive": pid_alive(state.get("engine_pid")),
        "rounds": [
            {
                "round": r["round"],
                "decision": r.get("decision"),
                "commit": r.get("commit"),
                "resumed": r.get("resumed"),
                "changed_files": r.get("changed_files"),
                "verification_passed": (r.get("verification") or {}).get("passed"),
                "agent_summary": r.get("agent_summary"),
            }
            for r in state["rounds"]
        ],
    }, indent=2))


def cmd_stop(args: argparse.Namespace) -> None:
    work_dir = Path(args.work_dir).resolve()
    state = load_state(work_dir)
    stop_engine(state)
    save_state(work_dir, state)
    removed_worktree = False
    if args.cleanup_worktree:
        root = Path(state["repo_root"])
        wt = Path(state["worktree"])
        if wt.exists():
            run_cmd(["git", "worktree", "remove", "--force", str(wt)], cwd=root, check=False)
            removed_worktree = True
    print(json.dumps({
        "status": "stopped",
        "branch": state["branch"],
        "worktree_removed": removed_worktree,
    }, indent=2))


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Headless supervised self-test and self-dev loop for Mocal.")
    sub = p.add_subparsers(dest="cmd", required=True)

    p_init = sub.add_parser("init", help="Create isolated worktree and initialize loop state.")
    p_init.add_argument("--work-dir", required=True, help="Directory outside the repo for state, worktree, logs.")
    p_init.add_argument("--max-rounds", type=int, default=3, help="Maximum edit/restart rounds (supervisor decides).")
    p_init.add_argument("--session-policy", choices=("auto", "same", "fresh"), default="auto",
                        help="Session continuation policy across restarts.")
    p_init.add_argument("--context-mode", choices=("auto", "max"), default="auto")
    p_init.add_argument("--context-window", type=int, default=DEFAULT_CONTEXT_WINDOW)
    p_init.add_argument("--reasoning", choices=("off", "low", "high", "xhigh"), default="off")
    p_init.add_argument("--port", type=int, default=DEFAULT_PORT)
    p_init.add_argument("--ssd-max-gb", type=int, default=20)
    p_init.add_argument("--app-bundle", default=str(default_app_bundle()))
    p_init.add_argument("--micromlx-bin", default=None)
    p_init.add_argument("--zerostack-bin", default=None)
    p_init.add_argument("--model-dir", default=None)
    p_init.add_argument("--external-engine", action="store_true", help="Connect to an already-running engine on --port.")
    p_init.add_argument("--sandbox", action="store_true", help="Enable ZeroStack macOS sandbox-exec.")
    p_init.add_argument("--branch", default=None)
    p_init.add_argument("--base-ref", default="HEAD")
    p_init.add_argument("--force", action="store_true")
    p_init.set_defaults(func=cmd_init)

    p_run = sub.add_parser("run-round", help="Execute one autonomous Mocal round and pause for supervisor review.")
    p_run.add_argument("--work-dir", required=True)
    p_run.add_argument("--session", choices=("same", "fresh"), default=None, help="Override session mode for this round.")
    p_run.add_argument("--prompt", default=None, help="Optional custom prompt for this round.")
    p_run.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT_SECS)
    p_run.add_argument("--skip-verify", action="store_true")
    p_run.set_defaults(func=cmd_run_round)

    p_app = sub.add_parser("approve", help="Approve round edits, commit, optionally rebuild/restart, and unlock next round.")
    p_app.add_argument("--work-dir", required=True)
    p_app.add_argument("--message", default=None, help="Commit message for the worktree commit.")
    p_app.add_argument("--feedback", default=None, help="Optional supervisor note for the next round.")
    p_app.add_argument("--next-session", choices=("same", "fresh"), default=None)
    p_app.add_argument("--rebuild-app", action="store_true", help="Run `swift build -c release` in the worktree.")
    p_app.add_argument("--restart-engine", action="store_true", help="Restart micromlx before the next round.")
    p_app.add_argument("--no-commit", action="store_true")
    p_app.set_defaults(func=cmd_approve)

    p_rej = sub.add_parser("reject", help="Reject round edits with feedback and unlock next round.")
    p_rej.add_argument("--work-dir", required=True)
    p_rej.add_argument("--feedback", required=True, help="Why the round was rejected and what to fix.")
    p_rej.add_argument("--revert", action="store_true", help="Discard uncommitted edits in the worktree.")
    p_rej.add_argument("--next-session", choices=("same", "fresh"), default=None)
    p_rej.set_defaults(func=cmd_reject)

    p_st = sub.add_parser("status", help="Show loop status and round summaries.")
    p_st.add_argument("--work-dir", required=True)
    p_st.set_defaults(func=cmd_status)

    p_stop = sub.add_parser("stop", help="Stop the loop engine and optionally remove the worktree.")
    p_stop.add_argument("--work-dir", required=True)
    p_stop.add_argument("--cleanup-worktree", action="store_true")
    p_stop.set_defaults(func=cmd_stop)

    return p


def main() -> None:
    parser = build_parser()
    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
