# TODO

## MVP

- [x] Select GPL-3.0-only and upstream ZeroStack with ACP/stdio.
- [ ] Pin and test a minimal ZeroStack build (partial: build and ACP prompt/tool flow verified, see docs/UPSTREAM.md; permissions, cancel, resume and isolation open) (ACP only where supported); verify local Qwen4 tool calling, permissions, cancellation, resume and project isolation.
- [ ] Benchmark Oxil first. Inspect existing memory, expert and KV cache mechanisms before writing code. Compare compatible alternatives only if required; ship one backend.
- [ ] Implement automatic model setup using supported checkpoints, quantization, storage and current usable memory. Avoid installed-RAM-based runtime presets.
- [ ] Share model weights across all tabs; reuse backend scheduling and session mechanisms. Queue fairly when concurrent inference would exceed safe headroom.
- [ ] Adapt model residency, KV cache and active slots to live memory pressure and usable headroom. Patch the inference backend only where its existing mechanisms are insufficient.
- [ ] For compatible MoE models, progressively offload experts while pressure persists; restore useful experts on demand as headroom returns. Prefer reading immutable weights over creating new disk copies; prevent rapid eviction/reload oscillation.
- [ ] Build one SwiftUI window with project tabs, folder selection, chat, tool activity, stop/resume and minimal local performance indicators.
- [ ] Reuse ZeroStack persistence outside the repository; recover from backend failure without losing sessions or blindly replaying side-effecting tools.
- [ ] Validate project-scoped tool permissions, including paths, symlinks and subprocesses; request explicit authorization for access outside allowed scope.
- [ ] Run real CPU/GPU and memory contention tests, including changing external application workloads and concurrent tabs. Verify recovery, idle overhead, throughput, responsiveness and swap/SSD writes.
- [ ] Package a prebuilt, signed and notarized native arm64 app with bundled runtime dependencies and automatic model setup; publish a single-command user-space installer using standard macOS utilities only, with release integrity verification.
- [ ] Release gate: install and launch from a clean supported Mac using a standard non-admin account, without sudo, Homebrew, developer tools, package managers or separately installed runtimes. Test repeat installation and ensure no system-wide changes or security bypasses.
- [ ] Audit dependencies, model licenses, source distribution obligations and repository privacy before release.

## Resource policy

- Treat available and reclaimable headroom, macOS memory pressure and swap growth as runtime signals. Installed memory is a physical bound, not a policy tier; raw free memory alone is not a reliable signal.
- Under normal pressure, maximize useful residency and throughput. Under sustained pressure, repeat bounded release steps until pressure recovers or the minimum working set is reached.
- Avoid new swap writes when swap usage exceeds approximately 1 GiB; use this as an initial secondary policy, not a fixed RAM cap or an excuse to ignore critical pressure below it.
- Restore resources gradually on demand. Avoid forced reloads, model switching and disk churn. If the minimum working set cannot fit safely, defer or stop inference and explain the limitation.
- Compare different physical RAM capacities at equivalent usable headroom, and the same Mac under changing external loads. Test both pressure onset and recovery during inference; publish measured limitations rather than claiming universal support.

## Guardrails

- Single-command installation without admin rights, Homebrew or external prerequisites is mandatory; reject dependencies that cannot be bundled or used in unprivileged user space.

- Prefer Rust and Swift; reuse upstream code instead of duplicating working infrastructure.
- No custom agent loop, persistence layer, gateway, resource daemon, supervisor or ML-based resource controller.
- Disable optional features unless needed; avoid unnecessary processes, dependencies, polling, telemetry and notifications.
- Keep runtime data and credentials outside Git; never hardcode personal paths.
- Add features only for measurable usability, throughput, reliability or resource efficiency.
