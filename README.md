# SimpleMacAI

A minimal, native AI agent for Apple Silicon Macs. Open a project folder, chat with Qwen4, and let it work on your files and run commands locally.

**Status:** Early development. The features below describe the intended MVP, not a released application.

## Goals

- A single native macOS window with browser-style project tabs.
- Local Qwen4 inference, with automatic model and quantization selection for the available hardware.
- One shared inference engine, separate conversation state per project, and adaptive concurrency.
- Maximum practical throughput without sustained memory pressure, excessive swap writes, or unnecessary SSD activity.
- A small, maintainable codebase using Swift/SwiftUI for the interface and Rust for the agent and resource management, reusing ZeroStack.

## Design

Keep the interface limited to opening a folder, chatting, viewing tool activity, and stopping or resuming a task. The agent can read and edit project files and run terminal commands with appropriate permissions. Conversation state stays local, outside the source repository.

Choose the inference backend based on measured Apple Silicon performance and supported Qwen4 variants. Reuse proven open-source components when they outperform a custom implementation. For compatible MoE models, adapt expert residency to actual memory pressure and swap activity; avoid fixed RAM occupancy targets and unnecessary disk writes.

No cloud account, external LLM, background agent hierarchy, or telemetry service is required. Prefer event-driven resource management and one shared model over per-tab model instances.

## Components

| Component | Choice |
| --- | --- |
| UI | Swift / SwiftUI |
| Agent | [ZeroStack](https://github.com/gi-dellav/zerostack) (GPL-3.0-only) |
| UI-to-agent transport | ACP over stdio |
| Model | [Qwen4](https://github.com/QwenLM/Qwen4); verify each checkpoint license and hardware fit |
| Inference | Benchmark [Oxil](https://github.com/zach0028/oxil) (Rust/Metal, Apache-2.0) first; compare compatible alternatives such as llama.cpp |
| Resource control | Minimal Rust code using macOS memory-pressure and swap signals |

Use an upstream ZeroStack build, with default features disabled and ACP enabled as the initial build candidate. Reuse its session, tool and permission mechanisms. Do not add a second agent framework or duplicate its persistence layer. Connect it only to a local inference endpoint; no external provider is required. Verify ACP session isolation, cancellation and tool permissions before committing to the integration.

Keep inference backend selection provisional until real benchmarks pass. If a compatible Qwen4 checkpoint cannot run on a given Mac without sustained pressure, report that limitation rather than forcing it.

## Development

The application is not yet available to build or install. See [TODO.md](TODO.md) for the implementation plan.

## Privacy and licensing

Do not commit personal paths, credentials, machine-specific configuration, conversations, model weights, or generated artifacts. SimpleMacAI is licensed under [GPL-3.0-only](LICENSE). Third-party code and model weights retain their own licenses. Preserve required notices and provide corresponding source for covered components when distributing binaries.
