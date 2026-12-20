# Mocal

- Mandatory release requirement: one-command installation on a supported Apple Silicon Mac as a non-admin user. Bundle runtime dependencies; require no sudo, Homebrew, developer tools, package managers or separately installed runtimes. Use user-owned paths and preserve macOS security controls.
- Design for users with no local AI experience. Use the pinned Qwen4-35B-A3B-oQ3e-mtp as the default model. Ask for first-download consent, download independently of RAM/headroom, and initialize automatically after verification. Offer explicit experiments with compatible models through Model Source. Never silently switch quantization or require model/engine settings.
- No project records, registration or management UI. Folder paths are the workspace identity; only recent paths and local per-path conversation history may persist.
- Follow README.md and TODO.md. Keep the codebase small; prefer Swift/SwiftUI and Rust.
- Reuse upstream ZeroStack via ACP and one shared inference engine. Do not duplicate agent loops, session storage, scheduling or working backend mechanisms.
- Optimize for live usable memory and system pressure, not installed RAM tiers or raw free memory. Treat equivalent headroom equivalently; adapt to competing applications during inference.
- Use bounded, repeatable resource release under sustained pressure and demand-driven recovery. Avoid unnecessary swap writes, SSD activity and eviction/reload oscillation.
- Prefer minimal backend patches over separate resource services. Test real CPU/GPU contention and recovery; do not claim unverified performance or compatibility.
- For each benchmark, record the Mac model/chip and RAM, macOS version, power source and Low Power Mode state (check `pmset -g custom` and `pmset -g ps`), workload and competing load/concurrency, and the expert-slot setting and observed residency when applicable. Record missing conditions as unknown.
- Keep personal data, credentials, machine-specific paths, runtime state, model weights and generated artifacts out of Git.
- Pin reviewed dependencies and comply with GPL-3.0-only and third-party licensing.
