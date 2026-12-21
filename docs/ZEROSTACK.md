# ZeroStack integration

**Benchmark conditions.** The project owner confirmed that the historical in-house benchmarks reported here ran with macOS Low Power Mode enabled.

Pinned to upstream commit `d6bae22e97f6d95f36d2f5263bc04c8be0a187f0` (v1.8.7, GPL-3.0-only), built with `--no-default-features --features acp,mcp` by `scripts/build-zerostack.sh`. Patches live in `patches/zerostack/` (0001-0010) and are intended for upstream submission.

## Patches

1. **Project scope for allowed paths.** Upstream only applied the "outside the project" check in Standard mode when no rule matched. Guarded and read-only modes, and an explicit `read: allow` rule, allowed reads of `/etc/hosts` or of a symlink pointing out of the project with no prompt. Path tools now fall back to `external_directory` rules, then Ask, for any path (symlinks resolved) outside the working directory. Yolo is unchanged. Two unit tests added; the 1042-test upstream suite passes.
2. **ACP session persistence.** ACP sessions were memory-only. After each completed turn the plain-text transcript is saved to the standard sessions directory, so `session/list` and `session/load` work after a restart. Tool calls are not stored, so resume never replays side effects.

3. **macOS shell isolation.** Mocal requires the native macOS shell backend. The project path is passed literally to a deny-by-default profile. The terminal receives a clean environment and a stock PATH. Commands and subprocesses can read and write the project, read specific macOS runtime paths and use standard shell tools. Network access and workspace symlink escapes stay blocked even when a command is approved.

4. **Native compaction in ACP sessions (0004).** The ACP agent now uses ZeroStack's own compaction (`compress_messages`) when `compact_enabled` is set: after a turn, if the provider-calibrated token count passes `context_window - reserve_tokens`, older messages are summarized and the recent ones stay verbatim (cut aligned to a user turn, with a hysteresis floor). Mocal enables it only with the engine's reported limit (below).
5. **Context usage (0005).** After each turn the agent sends the native ACP `usage_update` (`used` = provider prompt tokens plus newer messages, `size` = the configured window, `_meta.phase` = `measured`). Compaction sends `phase: compacting` before the summary request, then `estimated` (messages re-counted plus the measured prompt overhead; the next turn replaces it with a measured figure) or `measured` again if compaction fails or is skipped. No window configured or no provider usage means no event, so the app shows "unknown".
6. **Early compaction on a measured slow prefill (0006).** Besides the real-limit trigger, a session compacts early only when the last two model calls each had to prefill at least 24,576 uncached prompt tokens (`prompt_tokens - cached_tokens`, which Oxil reports) and each first token took at least 15 s and more than 0.75 s per 1,000 uncached tokens (cold prefill measured 1.5 s per 1,000). It also needs three turns since the last compaction (cooldown), the existing hysteresis floor, and an expected cut of at least 40% of the context. A warm prefix reuse, a slow first token with little to prefill (load, expert reload) and a short context never qualify; general RAM or swap state is not an input. The first-token time is measured in the ACP loop with `Instant`, with no polling.
7. **Break repeated tool-call loops (0007).** In long investigations the model sometimes issues the same tool call over and over (observed: 130 to 400 identical `read`/`grep`/`bash` calls) until the 200-turn limit; the whole turn is then rolled back, so its findings and the later recall of them are lost. The ACP loop now watches the calls: four identical calls (same tool and arguments) among the last eight, with `edit`/`write` resetting the window, stop that run and continue once or twice (never more) with the same prompt plus a note listing what was already examined (at most 40 call descriptions), in a fresh context without the loop. The client sees a short thought line and the abandoned calls are marked failed. Mocal also turns on upstream's existing `deny_repeated_reads`.
8. **Shell temp files outside the project (0008).** The macOS shell sandbox set `TMPDIR` to the project folder, so tools such as the Xcode `git`/`python3` shims left files (`xcrun_db`) in the user's project. `TMPDIR` is now a private per-workspace folder (mode 0700) under the client's ZeroStack data directory, which the sandbox profile may read and write in addition to the project; nothing else is opened.

9. **Client policy (0009).** ACP uses the named prompt when a client explicitly passes `--load-prompt`. Mocal supplies its own language and response guidance this way and ignores workspace configuration overrides with `--no-project-config`. The shared sandbox and loop messages describe the active mechanism. Mocal disables the built-in MCP services and supplies an empty server list.

10. **Live ACP context (0010).** ACP reports the provider prompt count after each model completion when a context window is configured. It avoids repeating the same terminal count and restores the saved context count if a streamed prompt is cancelled or rejected. The compaction phases are unchanged. Run `python3 tests/acp_live_context.py <zerostack-binary>` for the tool-chain and cancellation checks.

11. **Interrupted turns stay in history (0012).** Upstream rolls back a cancelled turn completely, so the next prompt did not know what the user had just asked. The cancelled turn now keeps the prompt and the partial answer streamed so far, followed by an explicit `[Interrupted by the user.]` marker (or a note that no reply had started). Verified with a loopback provider: after Stop, the next request contained the earlier prompt, the partial reply and the new question; the unpatched binary sent only the new question. Tool calls of the cancelled turn are not recorded.

## Context policy (v0.0.5, early trigger v0.0.6)

Mocal asks the engine once for `max_context_tokens` (`/health`; 1,048,576 for the shipped model) and gives the agent that window with compaction on. Nothing else is configured: no fixed small window, no RAM percentage, no swap threshold. A 16K/32K window with compaction on was measured and rejected: 40 scripted turns took 183 s with the default policy and 211 s with it, and 143 s versus 262 s with a 13 GiB incompressible competing allocation, with the same swap (406 MiB) and no recall difference. The bar therefore shows the engine's real limit. Memory pressure from long contexts stays with Oxil's own relief and its retryable memory error; KV size and cache reuse are not reported per turn by the engine, so no KV-based compaction trigger was added.

Measured on the real engine (cold, distinct prompts, 32 GiB Mac, no competing load): prefill took 12 s for 8,062 tokens, 42 s for 26,930, 101 s for 66,979 and 201 s for 134,356, a constant ~660 tokens/s with no growth per token; GPU memory rose from 15.2 GiB at 27K tokens to 16.8 GiB at 67K and 17.2 GiB at 134K (KV is small). The earlier 40-turn runs kept a 0.4 s first token while the context grew, so a long context is cheap while the prefix is reused and only costs when the engine has to prefill it again. With a 13 GiB competing allocation the same cold 8K prompt took 72 s and the 27K one 76 s, i.e. the load, not the context, dominated; this is why the early trigger counts only repeated large *uncached* prefills and never reacts to RAM, swap or slow short prompts.

Real Qwen4 check (isolated engine, test-only window of 2,800 tokens, reserve 100): five compactions over ten turns, each `measured -> compacting -> estimated -> measured`, and the code word given in the first message was recalled after them. `tests/context_e2e.py` covers the same events against the stub.

## Verified (ACP over stdio, scripted OpenAI-compatible stub, isolated HOME)

- Restrictive mode asks for every tool call. Deny and a cancelled permission request both block the tool and nothing is executed.
- `session/cancel` during a running `bash` command ends the turn as `cancelled` and leaves no orphan process.
- With the patch, guarded mode asks for an external read, an in-project symlink to an outside file, and an external write; in-project reads are allowed silently.
- Two sessions with different working directories are listed separately by `session/list` with a `cwd` filter; both survive a process restart and `session/load` replays the transcript; a resumed session accepts a new prompt.

- The Swift tab fixture completed an approved write, stopped a command awaiting permission, and drove a partial stream followed by an overload through the real ACP client. The tab marked the reply interrupted, accepted a new prompt in the same session, and preserved the externally edited tool output through recovery and transcript replay.

- A native fixture verified a writable project and subprocess execution, denied external reads, prevented writes through a symlink, blocked a subprocess from reading the external file, blocked external deletion and refused a loopback TCP connection.

## Known limits

- Tool permission prompts still apply, including deletion within the selected folder. Direct file tools can take a separately approved external path under the existing Guarded rules. Shell commands cannot use that approval to expand their scope. The shell runs stock macOS tools, project executables (a `.venv` or `node_modules/.bin` in the folder comes first on `PATH`), and read-only, run-only installed toolchains: the active Xcode or Command Line Tools (resolved once by the host with `xcode-select -p` and passed as `DEVELOPER_DIR`, because the `/usr/bin` shims for python3, git and cc cannot ask the system from inside the sandbox) and Homebrew (`/opt/homebrew`, `/usr/local`). `HOME` is `/var/empty`. Interpreters in other places (for example version managers under the home folder) stay blocked. A command refused for sandbox reasons gets an explanatory note appended to its error output, so the agent does not report a broken machine or ask for developer tools to be installed. Reproduced root cause of the earlier "xcode-select: No developer tools were found": the profile denied the Xcode lookup the `/usr/bin` shims perform, while the same command works outside the sandbox. No network, home folder or credential access was added. Apple deprecates `sandbox-exec`; availability and compatibility must be verified on each supported macOS release. Missing or rejected profiles fail closed.
- Tools run in the agent process's launch directory, not the `cwd` given to `session/new` (verified: a session created for project B wrote into project A's folder). Mocal therefore starts one agent process per project tab, launched inside that project folder; the tabs share only the inference endpoint.

## Verified with the real Qwen4 engine (isolated Oxil, 64 expert slots, checkpoint read in place)

- Two agent processes (two project folders) ran at the same time through ACP `--guarded`. Each model reply made a real `write` tool call, guarded mode asked for permission once per tab, and after approval each file appeared only in its own folder with the requested content. Both turns ended `end_turn` in about 16 s while sharing the one engine.
- The engine was killed (by PID) during a streaming turn: the turn ended with a clean `refusal` stop reason within seconds, the agent process stayed alive and did not hang or replay anything.
- With Oxil patch 0004, stopping the engine mid-turn again returned `refusal` and surfaced the transport failure. A separate loopback fault sent a partial chunk followed by the overload error and retry hint, and ACP returned `refusal` with the provider error. After restarting the real engine on the same endpoint, the same live ACP session completed a new prompt and recalled a code from before the failure.

## Real coding and terminal acceptance

A scripted ACP client used two synthetic folders and scored files and command exits after the model finished. The same isolated Oxil instance served both tabs.

| Check | Independent acceptance | Elapsed |
| --- | --- | ---: |
| Bug fix and test | `double.sh` doubled four supplied inputs, including a negative and zero. The new regression script exited successfully. | 54.37 s |
| Multi-file edit | The formatter and CLI both changed. External checks verified an empty name, two forms of a multi-word name, a single name and exact output. | 49.29 s |
| Declined shell permission | No requested file appeared. | 1.74 s |
| Same-tab follow-up | A newly approved shell tool wrote the expected result from the previous bug fix. | 2.10 s |

The first run exposed a missing read allowance for the system `/bin/sh` selector. The model reported failure on the follow-up even though the expected file existed. The profile now allows the exact `/private/var/select/sh` path. Two fresh tabs then ran POSIX scripts under controlled CPU and Metal competition (21.18 and 25.49 s), and a new prompt in the first tab ran another POSIX script after releasing load (2.21 s). All three outputs matched the expected files and the model reported the correct result. Concurrency here was driven over ACP. The separate Swift fixture drives the app's tab model and its permission UI state.

ACP honors the existing opt-in `mid_turn_compact_threshold` before the next model request. Rig has already committed the preceding tool batch at this boundary. The request carries a recap and recent complete tool exchanges, while ACP keeps the original session ID and replay transcript. Successful recaps are saved in the existing session file and reused on `session/load`. The live context fixture also covers cancellation and reload.
