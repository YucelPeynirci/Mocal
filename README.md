# SimpleMacAI

A minimal native AI agent for Apple Silicon Macs. Open a project folder, chat with Qwen4 and let it work on local files and run commands.

**Status:** Early development; the design below is not a released application.

## Core principle

Maximize useful local inference throughput within the memory currently available to the application, without sustained system memory pressure or unnecessary swap and SSD writes.

A Mac with little physical memory and a larger Mac with most of its memory occupied by other applications present the same resource-management problem when their usable headroom is equivalent. Optimize for changing headroom, not installed RAM tiers. Use macOS memory pressure and reclaimable memory rather than raw free memory or a fixed RAM utilization percentage. Total physical memory is a compatibility bound, not a runtime allocation target.

Keep useful model data resident when resources permit; progressively release reclaimable model resources while pressure persists and restore them on demand when headroom returns. Do not compete aggressively with other applications or promise acceptable inference when the minimum working set cannot fit.

## Components

| Component | Choice |
| --- | --- |
| Interface | Swift / SwiftUI |
| Agent | [ZeroStack](https://github.com/gi-dellav/zerostack), GPL-3.0-only |
| UI-to-agent transport | ACP over stdio |
| Model | Qwen4; verify checkpoint compatibility and license |
| Inference | [Oxil](https://github.com/zach0028/oxil) is the first benchmark candidate; select one backend based on results |
| Resource control | Existing inference-backend mechanisms, with minimal Rust changes only where needed |

One native window, browser-style project tabs, folder selection, chat, tool activity, cancellation and session resume. Reuse ZeroStack's agent loop, tools, permissions, context handling and persistence. Give each project an independent context while sharing one inference engine and model instance.

Use a local-only inference endpoint and start only necessary processes. No separate gateway, resource-control daemon, supervisor, custom session database, mandatory cloud service or telemetry service. Prefer upstream dependencies without forks.

## Installation requirement

A supported Apple Silicon Mac must be able to install and launch SimpleMacAI with one documented terminal command, using only standard macOS utilities and a normal user account. No administrator privileges, sudo, Homebrew, Xcode, Command Line Tools, Git, Rust, Python or other separately installed runtime or build tools may be required by end users.

Distribute a prebuilt, signed and notarized native app with its required runtime dependencies bundled. Install entirely in user-owned locations (such as ~/Applications and ~/Library/Application Support), with automatic model setup. Verify downloaded release artifacts before installing. Do not disable Gatekeeper, modify system settings or require privileged services. Normal macOS user-consent prompts remain applicable.

## Development

See [TODO.md](TODO.md) for status. Developer notes: [upstream verification](docs/UPSTREAM.md), [ZeroStack](docs/ZEROSTACK.md), [Oxil](docs/OXIL.md), [packaging](docs/RELEASE.md). `scripts/` builds the pinned, patched upstreams and the app bundle; `install.sh` is the end-user installer once a release exists. No signed release has been published.

## Privacy and licensing

SimpleMacAI is licensed under [GPL-3.0-only](LICENSE). Third-party code and model weights retain their own licenses. Preserve required notices and provide corresponding source for covered components when distributing binaries.

Never commit personal paths, credentials, machine-specific configuration, conversations, model weights or generated artifacts.
