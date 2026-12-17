# ZeroStack integration

Pinned to upstream commit `d6bae22e97f6d95f36d2f5263bc04c8be0a187f0` (v1.8.7, GPL-3.0-only), built with `--no-default-features --features acp` by `scripts/build-zerostack.sh`. Patches live in `patches/zerostack/` and are intended for upstream submission.

## Patches

1. **Project scope for allowed paths.** Upstream only applied the "outside the project" check in Standard mode when no rule matched. Guarded and read-only modes, and an explicit `read: allow` rule, allowed reads of `/etc/hosts` or of a symlink pointing out of the project with no prompt. Path tools now fall back to `external_directory` rules, then Ask, for any path (symlinks resolved) outside the working directory. Yolo is unchanged. Two unit tests added; the 1042-test upstream suite passes.
2. **ACP session persistence.** ACP sessions were memory-only. After each completed turn the plain-text transcript is saved to the standard sessions directory, so `session/list` and `session/load` work after a restart. Tool calls are not stored, so resume never replays side effects.

## Verified (ACP over stdio, scripted OpenAI-compatible stub, isolated HOME)

- Restrictive mode asks for every tool call. Deny and a cancelled permission request both block the tool and nothing is executed.
- `session/cancel` during a running `bash` command ends the turn as `cancelled` and leaves no orphan process.
- With the patch, guarded mode asks for an external read, an in-project symlink to an outside file, and an external write; in-project reads are allowed silently.
- Two sessions with different working directories are listed separately by `session/list` with a `cwd` filter; both survive a process restart and `session/load` replays the transcript; a resumed session accepts a new prompt.

- The Swift tab test completed a permitted write, changed the output externally, reopened the stored session and confirmed the changed file survived the transcript replay.

## Known limits

- `bash` subprocesses are not confined: upstream's sandbox is Linux-only (bwrap). Safety on macOS relies on asking before every shell command (Guarded or Restrictive mode). A macOS `sandbox-exec` profile is a possible follow-up.
- Tools run in the agent process's launch directory, not the `cwd` given to `session/new` (verified: a session created for project B wrote into project A's folder). SimpleMacAI therefore starts one agent process per project tab, launched inside that project folder; the tabs share only the inference endpoint.

## Verified with the real Qwen4 engine (isolated Oxil, 64 expert slots, checkpoint read in place)

- Two agent processes (two project folders) ran at the same time through ACP `--guarded`. Each model reply made a real `write` tool call, guarded mode asked for permission once per tab, and after approval each file appeared only in its own folder with the requested content. Both turns ended `end_turn` in about 16 s while sharing the one engine.
- The engine was killed (by PID) during a streaming turn: the turn ended with a clean `refusal` stop reason within seconds, the agent process stayed alive and did not hang or replay anything.
- With Oxil patch 0004, stopping the engine mid-turn again returned `refusal` and surfaced the transport failure. A separate loopback fault sent a partial chunk followed by the overload error and retry hint, and ACP returned `refusal` with the provider error. After restarting the real engine on the same endpoint, the same live ACP session completed a new prompt and recalled a code from before the failure.
