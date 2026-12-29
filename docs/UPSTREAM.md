# Upstream verification log

Checked 2026-12-17 against upstream default branches. Sources were built and run in a throwaway directory outside this repository. Nothing here is a performance claim.

## ZeroStack (v1.8.7, GPL-3.0-only)

- ACP is behind the `acp` Cargo feature. `cargo build --release --no-default-features --features acp` succeeds on the pinned toolchain (1.97.1) in about 1.5 minutes and produces a 13 MB arm64 binary.
- `zerostack --acp` speaks ACP over stdio. Verified against a local OpenAI-compatible stub: `initialize`, `session/new`, `session/prompt` (streamed tool call, tool result, final message, `end_turn`) and `session/list`.
- Custom OpenAI-compatible endpoints are supported through `custom_providers` in `config.toml`. On macOS the config and data live under `~/Library/Application Support/zerostack` and `XDG_DATA_HOME` is ignored. Use `HOME` to isolate tests.
- **Gap:** ACP sessions are held in memory only. They are not written to the sessions directory, and a restart loses them. The "session resume" and "recover from backend failure without losing sessions" TODO items therefore need either an upstream change or the TUI persistence path.
- **Open:** in the default permission mode a `bash` tool call ran without any `session/request_permission` request. Permission behaviour, cancellation and project isolation are not yet verified and need a dedicated test.

## microMLX (MIT)

- Replaced the external Oxil server with the standalone Rust crate [microMLX](https://github.com/YucelPeynirci/microMLX) (MIT), pinned in `scripts/build-micromlx.sh` and built directly against the bundled macOS 14.0 `libmlx.dylib` (`scripts/build-mlx.sh` + `scripts/build-micromlx.sh`).
- Implements the `mlx-lm` `qwen4_moe` architecture (HyperConnections, PLE n-gram lookups from the mapped file, GatedDeltaNet via `mx::fast::gated_delta_update`, FullAttention + QSA, SwitchMLP with routed experts read in place from the memory-mapped model file), live macOS memory pressure & swap-growth relief, RAM + bounded SSD prefix caching, and per-turn flushed `telemetry.jsonl` for ZeroStack Auto context compaction. See [microMLX architecture](MICROMLX.md).

## Model licenses

`Qwen/Qwen4-35B-A3B` and `mlx-community/Qwen4-35B-A3B-oQ3e-mtp` declare Apache-2.0 on their Hugging Face cards. Only the oQ3e checkpoint is pinned as the default; the DFlash2 drafter and other quantizations are not used.

## Licensing consequence

Mocal and microMLX are MIT. ZeroStack (GPL-3.0-only) and MLX (MIT) are separate executables or libraries it launches or bundles, not linked into the Mocal binary; ZeroStack is driven over ACP/stdio. Distributing them together is compatible. Bundled binaries must carry required notices and offer corresponding source for ZeroStack.
