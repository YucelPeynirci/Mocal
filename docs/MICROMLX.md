# microMLX

Mocal reserves a kernel-selected loopback listener for the lifetime of its engine controller. Patch 0001 accepts the inherited socket on standard input when Mocal sets `MOCAL_INHERIT_LISTENER`. It checks the address before serving. This keeps the same endpoint reserved between model changes without trusting an existing HTTP responder. Standalone launches retain normal TCP binding.

`microMLX` (MIT, https://github.com/YucelPeynirci/microMLX) is Mocal's lean Rust inference engine built directly on top of the bundled macOS 14.0 `libmlx.dylib` (v0.33.0). It implements the `mlx-lm` `qwen4_moe` architecture without Python, Homebrew, or external runtime dependencies, and is pinned by commit in `scripts/build-micromlx.sh`.

Patch 0002 adds aggregate `thinking_tokens` and `longest_decode_step_ms` fields to local inference telemetry. The latter measures wall time between generated tokens including scheduling, backpressure and initial sampling. It cannot identify the cause of a pause by itself. No prompt or response text is recorded by these counters.

Patch 0003 adds `expert_slots`, the per-layer expert residency when the request ended (0 for models without offload), so a slowdown can be compared with residency changes.

The pinned engine switches thinking on or off. Low, High and Extra high additionally receive distinct effort guidance in the app prompt. The levels do not impose token budgets or guarantee a duration.

## Architecture

- **MLX FFI bridge (`csrc/mlx_bridge.{h,cpp}`, `src/mlx.rs`):** Thin C ABI wrapping `mlx::core::array`, `quantized_matmul`, `gather_qmm`, `dequantize`, `conv1d`, `fast::rms_norm`, `fast::rope`, `fast::scaled_dot_product_attention`, `fast::gated_delta_update`, in-place unified-memory slot writes, and Metal cache control.
- **Qwen4 MoE (`src/qwen4.rs`):** Full `qwen4_moe` forward pass matching `mlx-lm`:
  - 4-stream HyperConnections (`hc_norm`, `h_pre`/`h_post`/`h_res`)
  - Zero-RAM `pread` Per-Layer Embeddings (PLE) n-gram hash table lookups across sharded quantized tables + causal dilated `conv1d` + sigmoid-gated projection
  - Hybrid layers: GatedDeltaNet linear attention (`mx::fast::gated_delta_update`) and FullAttention with Query-Shared Attention (QSA) + partial RoPE
  - Routed SwitchMLP (`256` experts, `top-8`) + shared expert
- **Bounded MoE Expert Offload (`src/experts.rs`):** Per-layer LRFU slot pool (`32..256` slots). Immutable quantized weights (`weight`, `scales`, `biases`) are read directly from read-only SafeTensors shards via `pread` in bounded batches (`<= 16`) and written in-place into pre-allocated unified-memory Metal buffers (zero disk copies, zero GPU reallocation on cache miss).
- **Live Memory & Pressure Adaptation (`src/memory.rs`):**
  - Samples live macOS available headroom (`host_statistics64`), kernel VM pressure (`kern.memorystatus_vm_pressure_level`), and swap usage (`vm.swapusage`) with no installed-RAM tiers.
  - Admission check releases non-active caches before refusing with retryable HTTP `503` (`Retry-After: 5`) if `Hard` pressure persists.
  - In-generation relief ladder (250 ms throttle): Metal cache flush -> RAM prefix eviction -> halve routed expert slots down to the 32-slot floor -> retryable `503` after 3 consecutive `Hard` samples.
  - Idle relief (5 s idle) flushes the Metal cache and trims RAM prefix snapshots; demand-driven expert growth requires a 30 s cooldown and `>= 25%` step.
- **RAM + Bounded SSD Prefix Cache (`src/kv_cache.rs`):** Snapshots attention KV + GatedDeltaNet recurrent + PLE states at the last `<|im_end|>` boundary in RAM and under `--ssd-cache-dir/chunks/` (LRU-evicted to `--ssd-max-gb`).
- **Auto Context Compaction Telemetry (`src/server.rs`):** Serves OpenAI `/v1/chat/completions` (streaming & non-streaming, `usage`, `reasoning_content`, `tool_calls`), `/health` (`max_context_tokens`, `expert_slots`, `footprint_bytes`, `available_bytes`, `kernel_pressure`), `/v1/models`, and flushes per-turn `telemetry.jsonl` (`recomputed_tokens`, `prefill_ms`, `decode_tok_s`, `completion_tokens`, `cancelled`).

## Build & Unit Tests

```sh
MLX_DIR=/path/to/mlx-install scripts/build-micromlx.sh /tmp/micromlx-build

# Or test against a local microMLX checkout:
MLX_DIR=/path/to/mlx-install MACOSX_DEPLOYMENT_TARGET=14.0 \
  cargo test --release --locked --manifest-path /path/to/microMLX/Cargo.toml
```

## Real-Model Verification (`Qwen4-35B-A3B-oQ3e-mtp`)

- **Machine:** `Mac18,5` (Apple Silicon), 32 GiB RAM, `macOS 27.2.1` (`26B131`), AC power, Low Power Mode **on** (`pmset -g custom`: `lowpowermode 1`, `pmset -g ps`: AC Power).
- **Competing load:** Live desktop session with ~4.0–6.5 GiB available headroom (`kernel_pressure` 1–2); single-client sequential turns.
- **Auto expert slots (no `--expert-slots`):** Started in **1.95 s**, automatically chose **32 expert slots** (~3.01 GiB initial footprint, growing to 36 slots / 5.09 GiB on demand).
- **64 pinned expert slots (in-place unified-memory cache):** Started in **2.07 s**, ~6.29–6.52 GiB footprint.
  - Turn 1 (`prompt_tokens: 118`, `recomputed_tokens: 118`, `completion_tokens: 35`): `prefill_ms: 9440`, `decode_tok_s: 6.89` (coherent output: `"1 2 3 4 5 6 7 8 9 10 11 12 13 14 15"`).
  - Turn 2 (`prompt_tokens: 175`, **`recomputed_tokens: 65`** — 110 tokens reused from prefix cache, `completion_tokens: 24`): `prefill_ms: 5544`, `decode_tok_s: 4.57` under live `kernel_pressure: 2` (coherent 20-word Apple Silicon sentence).
  - SSD cache persisted two `.kv` prefix chunks under `chunks/` and flushed valid `telemetry.jsonl` records per turn.
- **5-phase stress & contention verification (`ec2752d`, same `Mac18,5`, 32 GiB RAM, `macOS 27.2.1` (`26B131`), AC power, Low Power Mode **on**):**
  - **Long-context QSA sparse (>2048 tokens) + RAM/SSD prefix reuse (`64` pinned slots, ~6.18–7.24 GiB footprint):** 4,685-token prefill completed in **25.16 s** (down from 53.72 s after `MADV_RANDOM` on mapped SafeTensors shards), recalled both planted facts, hit RAM prefix cache on turn 2 (`recomputed_tokens: 39`, **1.32 s**, `19.2 tok/s`), and hit SSD prefix cache after server restart (`recomputed_tokens: 34`, **1.93 s**, `19.0 tok/s`).
  - **Cancellation storm & 6-client concurrency (`64` pinned slots):** Mid-prefill stream abort, mid-decode stream abort, and mid-prefill non-streaming disconnect all cancelled promptly (follow-up turn **1.39 s**, down from 30.14 s before non-streaming `CancelOnDrop`). Six concurrent mixed clients (sync, stream, tool call, thinking, queue-cancel) all completed cleanly.
  - **Incompressible RAM contention & idle unload/reload (auto slots):** Gradual slot growth (`32 -> 64`, 4 GiB uniform headroom reserve) kept swap flat (`520.6 -> 512.6 MiB`, zero new swap vs +6.1 GiB previously) under a 10 GiB incompressible hog. Under a 16 GiB incompressible hog (`kernel_pressure: 2`), `microMLX` shrunk `128 -> 32` slots (`10.04 -> 4.57 GiB` footprint) via direct `take` without swap spikes and recovered cleanly (`42`/`72`). `--idle-unload-secs 10` released GPU memory to `0.00 GiB` and reloaded cleanly on demand.
  - **20-turn endurance (`64` pinned slots):** Mixed arithmetic + multi-byte Turkish UTF-8 turns all succeeded with bounded `gpu_active_bytes` (`6.38 -> 6.45 GiB`) and `gpu_cache_bytes` (`0.80 GiB` under the 1 GiB limit).
- **Direct `pread` expert loads, step KV/QSA caches & pressure stress (`a558269`, same `Mac18,5`, 32 GiB RAM, `macOS 27.2.1` (`26B131`), AC power, Low Power Mode **on**, ~9 GiB competing local model):**
  - Replaced `MADV_RANDOM` mmap `memmove` expert misses (which caused 16–32 serial 16 KiB page faults per projection) with direct contiguous `pread` into unified-memory Metal buffers (`mlx_c_pread_at`), pre-allocated KV & QSA indexer caches in 256-token steps (`KV_STEP`), reported `prompt_tokens_details.cached_tokens` in OpenAI `usage`, seeded `MemoryMonitor` post-load, and capped growth to 75% of spare headroom.
  - **Before (`f6faf31`):** 4.4K cold prefill + 80-token decode stalled `> 166s` (98% time in `memmove` page faults), self-induced `kernel_pressure: 2`, and added `+2.2 GiB` swap.
  - **After (`a558269`, adaptive `128 -> 194` slots, `13.8–14.6 GiB` footprint):** 4.4K cold finished in **45.36s** (`16.8 tok/s`, `0` new swap, `kp=1`), 9.1K warm (`4,394` cached) in **24.99s** (`21.3 tok/s`), 18.5K warm (`9,117` cached) in **48.50s** (**23.5 tok/s**). Under an added **10 GiB incompressible RAM hog** (`kp=2`), 18.6K/18.7K turns hit RAM prefix cache (`18,474` / `18,593` cached) at **5.80s / 0.97s TTFT** and **19.1 / 22.0 tok/s** with 100% recall (`COBALT-8821`); after releasing the hog, recovery turn completed in **1.94s** (`kp=1`).
- **Not yet tested:** Physical 8 GiB Mac, sustained native `Hard` (`kernel_pressure: 4`) 503 recovery, macOS 14/15/26 runtime execution.
