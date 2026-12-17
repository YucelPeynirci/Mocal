# TODO

## MVP

- [ ] Benchmark candidate Metal-capable inference backends with available Qwen4 variants; verify model availability and licensing.
- [ ] Detect Apple Silicon, unified memory and available storage; choose a compatible model and quantization automatically.
- [ ] Implement model download and one shared inference engine, with separate per-tab contexts.
- [ ] Implement a minimal Rust agent loop with file access, terminal execution, streaming, cancellation and safe project-scoped permissions.
- [ ] Build one SwiftUI window with browser-style project tabs, folder picker, chat and tool activity.
- [ ] Persist project sessions locally outside the repository; allow reopening and resuming.
- [ ] Add a lightweight memory controller driven by macOS memory pressure and swap growth.
- [ ] For supported MoE models, progressively offload experts under sustained pressure and restore them on demand; avoid oscillation.
- [ ] Adapt active slots and KV cache residency to actual resource constraints; avoid duplicate model weights.
- [ ] Add minimal local status indicators for generation speed and memory pressure.
- [ ] Test idle overhead, inference speed, concurrent tabs, memory pressure, recovery and swap/SSD writes under real CPU/GPU load.
- [ ] Validate on multiple Apple Silicon memory tiers; publish measured compatibility and limitations.
- [ ] Package a native macOS app with a simple first-run experience.
- [ ] Select an open-source license, audit dependency/model licenses and review repository content and history before publication.

## Guardrails

- Prefer Rust and Swift; use another language only where a proven inference component warrants it.
- No supervisor hierarchy, ML-based resource controller, mandatory cloud services or unnecessary background processes.
- Keep dependencies, telemetry, disk writes and configuration minimal.
- Avoid fixed RAM occupancy limits; respond to real memory pressure with bounded, repeatable actions.
- Treat approximately 1 GiB of swap as a starting policy threshold, not a universal guarantee; validate it across hardware.
- Do not add features without measurable benefit to usability, throughput or resource efficiency.
