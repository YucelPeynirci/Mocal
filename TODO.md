# TODO

## MVP

- [x] Select GPL-3.0-only and upstream ZeroStack with ACP/stdio.
- [ ] Pin and test a minimal ZeroStack build (ACP only where supported); verify local Qwen4 tool calling, permissions, cancellation, resume and project isolation. _Status: built and pinned; ACP, restrictive/guarded permissions, cancel, resume and project isolation verified with a stub provider (docs/ZEROSTACK.md); two upstream patches. Open: tool calling with real Qwen4.__
- [ ] Benchmark Oxil first. Inspect existing memory, expert and KV cache mechanisms before writing code. Compare compatible alternatives only if required; ship one backend. _Status: built from the pinned commit, existing mechanisms inspected (docs/OXIL.md). Open: no benchmark run, because the 29 GB checkpoint cannot be loaded next to the other workload on this 32 GB Mac without disturbing it.__
- [x] Replace model selection with the single pinned Qwen4-35B-A3B-oQ3e-mtp checkpoint; remove automatic quantization/model switching and user-facing model options. Retain only engine-required auxiliary assets with verified licenses. _Done: manifest has one model, the Q2.5 and drafter entries and `choose` are gone; verified by unit tests, manifest regenerated twice byte-identically from Hugging Face._
- [ ] First launch: ask for model-download consent, show actual transfer size and disk requirements, start immediately after consent on any supported Apple Silicon Mac regardless of RAM/headroom, provide resumable progress/cancel/retry and checksum verification. After download, start the engine automatically without technical setup. Skip download/confirmation on subsequent launches if verified assets exist. If inference is temporarily unsafe, explain and offer retry; do not change the model. Test fresh install, declined consent, interrupted/resumed download, insufficient disk, low headroom and first chat. _Status: flow implemented (consent, real size/disk, pause/resume, verify, auto-start, Try Again); resume, cancel and corruption rejection tested against a local range server; manifest reproducible. Open: a real 28.7 GiB download, engine start and first chat, and UI click-through._
- [ ] Share model weights across all tabs; reuse backend scheduling and session mechanisms. Queue fairly when concurrent inference would exceed safe headroom. _Status: one shared engine process and one agent process per tab are implemented; fair queuing is Oxil's existing slot mechanism and is untested with real concurrent tabs.__
- [ ] Adapt model residency, KV cache and active slots to live memory pressure and usable headroom. Patch the inference backend only where its existing mechanisms are insufficient. _Status: live-headroom patch for Oxil implemented and unit-tested; reclaim between turns only. Open: adaptation during a single generation, and tests under real model load.__
- [ ] For compatible MoE models, progressively offload experts while pressure persists; restore useful experts on demand as headroom returns. Prefer reading immutable weights over creating new disk copies; prevent rapid eviction/reload oscillation. _Status: not implemented: needs a loader change and a real model (docs/OXIL.md). Open.__
- [ ] Simplify the existing SwiftUI window to folder tabs, recent paths, local per-path chat history, chat, tool activity and stop/resume. Remove project registration, project records and management UI; opening a folder must be sufficient. Test a first-time nontechnical user opening a path and starting chat immediately after model setup. _Status: simplified (no project records or management UI; canonical-path tabs, recent folders, per-folder stored conversations via ZeroStack, closing deletes nothing); end-to-end tab test with the real agent passes. Open: interactive UI test._
- [ ] Reuse ZeroStack persistence outside the repository; recover from backend failure without losing sessions or blindly replaying side-effecting tools. _Status: ACP sessions are now persisted by a patch and reloaded after restart; tool calls are never replayed. Open: engine-failure recovery test.__
- [ ] Validate project-scoped tool permissions, including paths, symlinks and subprocesses; request explicit authorization for access outside allowed scope. _Status: paths, symlinks, per-project process isolation verified and fixed; bash subprocesses are only gated by prompts (no macOS sandbox).__
- [ ] Run real CPU/GPU and memory contention tests, including changing external application workloads and concurrent tabs. Verify recovery, idle overhead, throughput, responsiveness and swap/SSD writes. _Status: open: only a 3 GiB allocation sampler test was run; no model, no GPU contention (docs/OXIL.md).__
- [ ] Package a prebuilt, signed and notarized native arm64 app with bundled runtime dependencies and automatic model setup; publish a single-command user-space installer using standard macOS utilities only, with release integrity verification. _Status: packaging script and installer work locally (docs/RELEASE.md). Open: Developer ID signing, notarization, hosting.__
- [ ] Release gate: install and launch from a clean supported Mac using a standard non-admin account, without sudo, Homebrew, developer tools, package managers or separately installed runtimes. Test repeat installation and ensure no system-wide changes or security bypasses. _Status: open: needs a clean non-admin Mac or VM.__
- [ ] Audit dependencies, model licenses, source distribution obligations and repository privacy before release. _Status: open: docs/THIRD_PARTY.md started; crate license inventory pending.__

## Resource policy

- Treat available and reclaimable headroom, macOS memory pressure and swap growth as runtime signals. Installed memory is a physical bound, not a policy tier; raw free memory alone is not a reliable signal.
- Under normal pressure, maximize useful residency and throughput. Under sustained pressure, repeat bounded release steps until pressure recovers or the minimum working set is reached.
- Avoid new swap writes when swap usage exceeds approximately 1 GiB; use this as an initial secondary policy, not a fixed RAM cap or an excuse to ignore critical pressure below it.
- Restore resources gradually on demand. Never switch the fixed model based on memory. Avoid forced reloads and disk churn. If the minimum working set cannot fit safely, defer or stop inference and explain the limitation.
- Compare different physical RAM capacities at equivalent usable headroom, and the same Mac under changing external loads. Test both pressure onset and recovery during inference; publish measured limitations rather than claiming universal support.

## Guardrails

- Design for first-time local AI users: one fixed model, explicit first-download consent, automatic readiness, folder picker and chat. No project registry or technical setup.

- Single-command installation without admin rights, Homebrew or external prerequisites is mandatory; reject dependencies that cannot be bundled or used in unprivileged user space.

- Prefer Rust and Swift; reuse upstream code instead of duplicating working infrastructure.
- No custom agent loop, persistence layer, gateway, resource daemon, supervisor or ML-based resource controller.
- Disable optional features unless needed; avoid unnecessary processes, dependencies, polling, telemetry and notifications.
- Keep runtime data and credentials outside Git; never hardcode personal paths.
- Add features only for measurable usability, throughput, reliability or resource efficiency.
