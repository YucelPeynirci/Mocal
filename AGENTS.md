# SimpleMacAI

- Keep the codebase small, readable and maintainable. Prefer Rust and Swift/SwiftUI.
- Follow README.md and TODO.md; avoid unrelated features and unnecessary dependencies.
- Reuse upstream ZeroStack via ACP; avoid duplicate agent loops, persistence and optional features. Pin reviewed dependencies and comply with GPL-3.0-only and third-party licenses.
- Use one shared inference engine with independent project contexts.
- Measure real resource usage; avoid sustained memory pressure, unnecessary swap and disk writes.
- Keep all runtime state, credentials, machine-specific paths, personal data, model weights and generated artifacts out of Git.
- Use portable paths and platform APIs rather than machine-specific assumptions.
- Test changes and document measured limitations; do not claim unverified performance.
