# Upstream verification log

Checked 2026-12-17 against upstream default branches. Sources were built and run in a throwaway directory outside this repository. Nothing here is a performance claim.

## ZeroStack (v1.8.7, GPL-3.0-only)

- ACP is behind the `acp` Cargo feature. `cargo build --release --no-default-features --features acp` succeeds on the pinned toolchain (1.97.1) in about 1.5 minutes and produces a 13 MB arm64 binary.
- `zerostack --acp` speaks ACP over stdio. Verified against a local OpenAI-compatible stub: `initialize`, `session/new`, `session/prompt` (streamed tool call, tool result, final message, `end_turn`) and `session/list`.
- Custom OpenAI-compatible endpoints are supported through `custom_providers` in `config.toml`. On macOS the config and data live under `~/Library/Application Support/zerostack` and `XDG_DATA_HOME` is ignored. Use `HOME` to isolate tests.
- **Gap:** ACP sessions are held in memory only. They are not written to the sessions directory, and a restart loses them. The "session resume" and "recover from backend failure without losing sessions" TODO items therefore need either an upstream change or the TUI persistence path.
- **Open:** in the default permission mode a `bash` tool call ran without any `session/request_permission` request. Permission behaviour, cancellation and project isolation are not yet verified and need a dedicated test.

## Oxil (v0.1.7, Apache-2.0)

- Targets `Qwen4-35B-A3B` only (MoE, 256 experts), served over an OpenAI-compatible HTTP API with a 4-slot hot session pool. This is a single-architecture engine.
- **Gap (resource policy):** the memory guard compares the process's own footprint against a static ceiling derived from installed memory. It does not read macOS memory pressure, reclaimable memory or swap growth, and it does not release experts under pressure. The PLE mmap offload is chosen at startup, not adapted at run time. The live-headroom and expert-offload TODO items need backend work.
- **Gap (installation):** the build links `libmlx` found via Homebrew or `MLX_DIR`, and the README install path uses Homebrew. A bundled `libmlx` is required for the unprivileged-install requirement.

## Model licenses

`Qwen/Qwen4-35B-A3B` and the quantized derivatives listed by Oxil (`ukisai/Swift-Qwen4-35B-A3B-MLX-4bit`, `mlx-community/Qwen4-35B-A3B-oQ3e-mtp`, `-oQ2.5e-mtp`) declare Apache-2.0 on their Hugging Face cards. Only the oQ3e checkpoint is shipped; the DFlash2 drafter and other quantizations are not used. The FITQ format notices still need review.

## Licensing consequence

Mocal itself is MIT. ZeroStack (GPL-3.0-only), Oxil (Apache-2.0) and MLX (MIT) are separate executables or libraries it launches or bundles, not linked into the Mocal binary; ZeroStack is driven over ACP/stdio. Distributing them together is compatible. Bundled binaries must carry both notices and offer corresponding source.
