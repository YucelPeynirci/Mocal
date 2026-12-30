# microMLX

Mocal reserves a kernel-selected loopback listener for the lifetime of its engine controller. Patch 0001 accepts the inherited socket on standard input when Mocal sets `MOCAL_INHERIT_LISTENER`. It checks the address before serving. This keeps the same endpoint reserved between model changes without trusting an existing HTTP responder. Standalone launches retain normal TCP binding.

`microMLX` (MIT, https://github.com/YucelPeynirci/microMLX) is Mocal's lean Rust inference engine built directly on top of the bundled macOS 14.0 `libmlx.dylib` (v0.33.0). It implements the `mlx-lm` `qwen4_moe` architecture without Python, Homebrew, or external runtime dependencies, and is pinned by commit in `scripts/build-micromlx.sh`.

Patch 0002 adds aggregate `thinking_tokens` and `longest_decode_step_ms` fields to local inference telemetry. The latter measures wall time between generated tokens including scheduling, backpressure and initial sampling. It cannot identify the cause of a pause by itself. No prompt or response text is recorded by these counters.

Patch 0003 replaces microMLX's own expert pool with experts read in place from the model file (see "Experts in the macOS file cache"). Telemetry reports `expert_resident_bytes` out of `expert_bytes`, the experts macOS held in RAM when the request ended.

Patch 0004 gives the GPU each layer's experts as one tensor while RAM has room for all of them (see "Two ways to run the experts").

Patch 0005 refuses requests that come from a web page: any request with an `Origin` header or a host name other than the loopback address gets HTTP 403. Without it, a page could have reached the local engine by pointing its own domain at this Mac (DNS rebinding). It applies only while the engine listens on a loopback address.

The model sometimes calls a tool and stops without closing its thinking. Complete calls at the very end of such thinking run instead of being lost and repeated. A call quoted earlier in the thinking, for example from a file, never runs.

The pinned engine switches thinking on or off. Low, High and Extra high additionally receive distinct effort guidance in the app prompt. The levels do not impose token budgets or guarantee a duration.

## Architecture

- **MLX FFI bridge (`csrc/mlx_bridge.{h,cpp}`, `src/mlx.rs`):** Thin C ABI wrapping `mlx::core::array`, `quantized_matmul`, `gather_qmm`, `dequantize`, `conv1d`, `fast::rms_norm`, `fast::rope`, `fast::scaled_dot_product_attention`, `fast::gated_delta_update`, no-copy Metal buffers over mapped file pages, and Metal cache control.
- **Qwen4 MoE (`src/qwen4.rs`):** Full `qwen4_moe` forward pass matching `mlx-lm`:
  - 4-stream HyperConnections (`hc_norm`, `h_pre`/`h_post`/`h_res`)
  - Per-Layer Embeddings (PLE) n-gram hash table lookups from the mapped file (missing pages read in parallel) across sharded quantized tables + causal dilated `conv1d` + sigmoid-gated projection
  - Hybrid layers: GatedDeltaNet linear attention (`mx::fast::gated_delta_update`) and FullAttention with Query-Shared Attention (QSA) + partial RoPE
  - Routed SwitchMLP (`256` experts, `top-8`) + shared expert
- **Experts in the macOS file cache (`src/experts.rs`, `src/align.rs`):** microMLX has no expert pool and no residency policy. The model file is mapped read-only and the GPU receives no-copy Metal buffers for just the experts the current tokens use. macOS keeps recently used experts in otherwise unused RAM and drops them when another application needs it; these pages are never written to swap. Missing pages are read by parallel threads into the file cache before the GPU starts, joined up to 1 MiB. Prefill chunks of 512 tokens or more also read the next layer's experts while the GPU works on the current one.
  - A Metal buffer must start on a 16 KiB page, so on the first start `align_model` rewrites each SafeTensors shard with its tensors ordered by size alignment and the header padded to a page. The result is still a valid SafeTensors file, at most about 16 KiB larger. The new shard is synced, read back and compared before it replaces the original, one shard at a time; an interrupted run continues at the next start. This needs free disk space for one shard (about 5 GB) plus 1 GiB. Without it, or for a linked file, the original stays and experts are copied on use.
- **Two ways to run the experts:** With only the needed experts mapped, the CPU waits for the GPU in every layer to learn which ones the token uses. That costs more the faster the GPU is. While available RAM covers the missing experts plus the memory reserve, a background thread reads them all and generation then uses each layer as one mapped tensor without waiting. Long prompts still run expert by expert, which was faster in earlier measurements. Any memory pressure returns to separate experts at the next check, and the engine tries again after 30 s. Patch 0006 doubles that wait after each such return, up to 4 minutes, so a Mac that is just too full does not keep switching.
- **Drafting with normal sampling (patch 0008):** The MTP head proposes the token after next, and one pass checks both. The engine still picks every token from the model's own probabilities with the same temperature, top-p, top-k and penalty. The draft only counts when it equals the picked token, and the token picked instead of a rejected draft is kept, so drafting does not change what the model says. In 160 short answers per engine the choice of words did not differ measurably (permutation test at six positions, lowest p 0.12). Compaction summaries were written at 31.5 instead of 26.5 tokens/s; short chat, thinking and code answers stayed at 29-30 tokens/s (Mac18,5, 32 GiB, macOS 27.2.1, Low Power Mode on, one run each).
- **Live Memory & Pressure Adaptation (`src/memory.rs`):**
  - Samples live macOS available headroom (`host_statistics64`), kernel VM pressure (`kern.memorystatus_vm_pressure_level`), and swap usage (`vm.swapusage`) with no installed-RAM tiers.
  - Admission check releases non-active caches before refusing with retryable HTTP `503` (`Retry-After: 5`) if `Hard` pressure persists.
  - In-generation relief ladder (250 ms throttle): Metal cache flush -> RAM prefix eviction -> retryable `503` after 3 consecutive `Hard` samples.
  - After 5 s without a request, freed Metal and heap memory goes back to macOS. Prefix snapshots stay unless there is pressure. Prefill uses 4,096-token chunks when the experts do not fit in available RAM, so each is read from disk fewer times.
- **RAM + Bounded SSD Prefix Cache (`src/kv_cache.rs`):** Snapshots attention KV + GatedDeltaNet recurrent + PLE states at the last `<|im_end|>` boundary in RAM and under `--ssd-cache-dir/chunks/` (LRU-evicted to `--ssd-max-gb`). RAM holds one snapshot per chat, for up to four chats, at about 27 MB per 1,000 tokens. Single requests without tools, such as compaction summaries, leave none. A compacted chat replaces its earlier snapshot (patch 0007): the engine recognizes it by the last 256 tokens of that snapshot. Before, each compaction left about 0.7 GB behind, up to four times; in a repeated test the footprint now returns to about 4.2 GB after each compaction. In four unrelated 10,000-token requests with tools, 9 s apart (Mac18,5 (M6), 32 GiB, macOS 27.2.1, AC, Low Power Mode on), the footprint went from about 3,370 MB right after a request to 3,007-3,013 MB when idle, without growing.
- **Auto Context Compaction Telemetry (`src/server.rs`):** Serves OpenAI `/v1/chat/completions` (streaming & non-streaming, `usage`, `reasoning_content`, `tool_calls`), `/health` (`max_context_tokens`, `footprint_bytes`, `available_bytes`, `kernel_pressure`), `/v1/models`, and flushes per-turn `telemetry.jsonl` (`recomputed_tokens`, `prefill_ms`, `decode_tok_s`, `completion_tokens`, `cancelled`).

## Build & Unit Tests

```sh
MLX_DIR=/path/to/mlx-install scripts/build-micromlx.sh /tmp/micromlx-build

# Or test against a local microMLX checkout:
MLX_DIR=/path/to/mlx-install MACOSX_DEPLOYMENT_TARGET=14.0 \
  cargo test --release --locked --manifest-path /path/to/microMLX/Cargo.toml
```

## Real-Model Verification (`Qwen4-35B-A3B-oQ3e-mtp`)

### Experts in the file cache

`Mac18,5` (Apple M6), 32 GiB RAM, macOS 27.2.1, AC power, Low Power Mode **on**, model on the internal SSD, live desktop session, one client, prompts of 3,489 and 3,243 tokens without a reusable prefix, 128 output tokens, temperature 0. Expert slots do not apply. Single runs, so small differences are noise.

| Condition | Prefill tok/s | Decode tok/s | Total s | Experts in RAM | Engine footprint | Swap written |
|---|---|---|---|---|---|---|
| Model evicted from the file cache | 325 / 453 | 23.0 / 20.1 | 16.6 / 13.8 | 13.4 GiB | 3.2-3.3 GiB | 0 |
| Model in the file cache | 402 / 482 | 24.8 / 19.8 | 14.1 / 13.6 | 13.4 GiB | 3.1-3.3 GiB | 0 |
| 12 GiB competing memory load | 279 / 294 | 13.0 / 14.1 | 23.1 / 20.4 | 11.0-11.4 GiB | 3.2 GiB | 2.3 / 1.7 GiB (whole system) |

The table was measured with v0.0.34. Patch 0004, same Mac and conditions, 220 output tokens, prompts of 23, 3,181 and 26 tokens, single runs of the packaged engines:

| Engine | Decode tok/s | Engine CPU (one core = 100%) |
|---|---|---|
| v0.0.34 | 22.4 / 24.2 / 26.1 | 76 / 69 / 73% |
| v0.0.35 | 34.4 / 34.1 / 38.5 | 53 / 43 / 39% |

These runs use temperature 0, where the engine also drafts tokens with the MTP head. Normal chats use the model's default temperature of 1.0 and are slower; up to v0.0.35 they did not draft. Same Mac, otherwise idle, AC power, Low Power Mode on, packaged engines run in turn (v0.0.34, v0.0.35, v0.0.34, v0.0.35), default sampling, 450 output tokens, model in the file cache:

| Engine | Short prompt, decode tok/s | Long prompt, decode tok/s | Wired RAM while generating (whole system) |
|---|---|---|---|
| v0.0.34 | 20.3 / 20.1 | 18.3 / 19.1 | 8.4-9.0 GiB |
| v0.0.35 | 29.5 / 29.5 | 26.3 / 26.4 | 18.8-19.0 GiB |

The extra 10 GiB is wired only while tokens are generated. One second after the reply, wired RAM of the whole system was back from 18.8 to 3.2 GiB (3.1 GiB before the engine started), and the experts were ordinary file cache again.

When another process took 12 GiB and then 20 GiB during generation, the engine returned to separate experts and kept answering without errors, briefly at 6-7 tokens/s. System swap grew by up to 7 GiB under the 20 GiB load. In a separate run, full speed came back about 30 s after 12 GiB was freed.

- **Answers:** 28 of 32 exact-answer questions matched, including all 8 lookups in a long text. Three misses were wording or spelling; one was a wrong answer (a sorted list without its first number, correct with thinking on).
- **Conversion:** a `kill -9` in the middle recovered at the next start.
- **Not yet tested:** Macs with less than 32 GiB, macOS 14/15/26.
