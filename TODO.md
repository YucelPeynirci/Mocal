# TODO

## MVP

- [x] Select GPL-3.0-only for SimpleMacAI.
- [x] Select upstream ZeroStack as the agent foundation, with ACP/stdio as the intended UI transport.
- [ ] Pin a reviewed ZeroStack revision and build with `--no-default-features --features acp`; verify required capabilities before enabling any extra features.
- [ ] Connect ZeroStack to a local Qwen4 inference endpoint; test tool calling, permissions, cancellation, session resume and concurrent project isolation.

- [ ] Benchmark Oxil first, then other compatible Metal-capable inference backends with available Qwen4 variants; verify model availability and licensing.
- [ ] Detect Apple Silicon, unified memory and available storage; choose a compatible model and quantization automatically.
- [ ] Implement model download and one shared inference engine, with separate per-tab contexts.
- [ ] Implement only the thin Rust/Swift integration needed for ZeroStack tools, streaming and project-scoped permissions; reuse its agent loop.
- [ ] Build one SwiftUI window with browser-style project tabs, folder picker, chat and tool activity.
- [ ] Reuse ZeroStack session persistence outside the repository; allow reopening and resuming without a duplicate database.
- [ ] Add a lightweight memory controller driven by macOS memory pressure and swap growth.
- [ ] For supported MoE models, progressively offload experts under sustained pressure and restore them on demand; avoid oscillation.
- [ ] Adapt active slots and KV cache residency to actual resource constraints; avoid duplicate model weights.
- [ ] Add minimal local status indicators for generation speed and memory pressure.
- [ ] Test idle overhead, inference speed, concurrent tabs, memory pressure, recovery and swap/SSD writes under real CPU/GPU load.
- [ ] Validate on multiple Apple Silicon memory tiers; publish measured compatibility and limitations.
- [ ] Package a native macOS app with a simple first-run experience.
- [ ] Audit dependency/model licenses, retain notices and satisfy corresponding-source obligations; review repository content and history before publication.

## Guardrails

- Prefer upstream ZeroStack without a fork; do not enable subagents, advisors, MCP or other optional features unless needed and approved.
- Prefer Rust and Swift; use another language only where a proven inference component warrants it.
- No supervisor hierarchy, ML-based resource controller, mandatory cloud services or unnecessary background processes.
- Keep dependencies, telemetry, disk writes and configuration minimal.
- Avoid fixed RAM occupancy limits; respond to real memory pressure with bounded, repeatable actions.
- Treat approximately 1 GiB of swap as a starting policy threshold, not a universal guarantee; validate it across hardware.
- Do not add features without measurable benefit to usability, throughput or resource efficiency.
