# microMLX

Mocal reserves a kernel-selected loopback listener for the lifetime of its engine controller. Patch 0001 accepts the inherited socket on standard input when Mocal sets `MOCAL_INHERIT_LISTENER`. It checks the address before serving. This keeps the same endpoint reserved between model changes without trusting an existing HTTP responder. Standalone launches retain normal TCP binding.

`microMLX` (MIT, https://github.com/YucelPeynirci/microMLX) is Mocal's lean Rust inference engine built directly on top of the bundled macOS 14.0 `libmlx.dylib` (v0.33.0). It implements the `mlx-lm` `qwen4_moe` architecture without Python, Homebrew, or external runtime dependencies, and is pinned by commit in `scripts/build-micromlx.sh`.

Patch 0002 adds aggregate `thinking_tokens` and `longest_decode_step_ms` fields to local inference telemetry. The latter measures wall time between generated tokens including scheduling, backpressure and initial sampling. It cannot identify the cause of a pause by itself. No prompt or response text is recorded by these counters.

Patch 0003 replaces microMLX's own expert pool with experts read in place from the model file (see "Experts in the macOS file cache"). Telemetry reports `expert_resident_bytes` out of `expert_bytes`, the experts macOS held in RAM when the request ended.

Patch 0004 gives the GPU each layer's experts as one tensor while RAM has room for all of them (see "Two ways to run the experts").

Patch 0005 refuses requests that come from a web page: any request with an `Origin` header or a host name other than the loopback address gets HTTP 403. Without it, a page could have reached the local engine by pointing its own domain at this Mac (DNS rebinding). It applies only while the engine listens on a loopback address.

The model sometimes calls a tool and stops without closing its thinking. Complete calls at the very end of such thinking run instead of being lost and repeated. A call quoted earlier in the thinking, for example from a file, never runs.

Patch 0010 opens images with macOS (ImageIO). Before, the engine ran `ffprobe` and `ffmpeg`, which Mocal does not ship, so on a Mac without them reading an image failed, and so did every later message of that chat. An image that cannot be opened now becomes a short note to the model. Camera rotation is applied and transparent parts become white. Videos still need `ffmpeg`; Mocal's agent does not send videos.

Patch 0009 tells Qwen4 its thinking level. The model learned the levels from a first system message of its own, `Reasoning effort is set to low.` (`low`, `high` or `xhigh`; see `encoding_qwen4.py` in the model folder). Without the patch the engine only switches thinking on or off, so Low, High and Extra high differ only by one sentence of guidance in the app prompt. Other models keep their prompt. The levels do not impose token budgets or guarantee a duration.

Thinking tokens before the first action, for two coding tasks (an expression evaluator and a cron parser) with Mocal's prompt and four tools, stopped at 2,500 by the test:

| Engine | Level | Runs | Median | Range |
|---|---|---|---|---|
| v0.0.37 | Low | 3 | 2,500 (all stopped) | at least 2,500 |
| v0.0.38 | Low | 8 | 619 | 11-1,393 |
| v0.0.38 | High | 8 | 1,447 | 130 to at least 2,500 (2 stopped) |

Conditions: Mac18,5 (M6), 32 GiB, macOS 27.2.1, AC power, Low Power Mode on, two requests at a time, load about 2, another idle engine running, 2026-12-31. Expert residency was not recorded. Whole tasks, Extra high and answer quality were not compared.

With thinking off the engine sends no level message. Sending `Reasoning effort is set to off.` made 11 of 50 short requests end in a broken tool call and an empty reply; without it there were none, as in v0.0.37. At Low and High all 80 requests gave valid calls, with and without the message.

The engine still differs from the model's own format in these ways: it leaves out the thinking of earlier steps, it sends tool results as user messages, and it adds line breaks around the thinking marks.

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
- **Tried and dropped, drafting with normal sampling:** Letting the MTP head draft tokens at the model's default temperature wrote compaction summaries at 31.5 instead of 26.5 tokens/s and left short answers at 29-30. In a long coding session the median was 22.1 tokens/s against 26.1 for v0.0.35, and three of 30 calls thought for 16,384 tokens without an answer, against none of 86. The cause of those three was not established. Drafting stays limited to temperature 0.
- **Live Memory & Pressure Adaptation (`src/memory.rs`):**
  - Samples live macOS available headroom (`host_statistics64`), kernel VM pressure (`kern.memorystatus_vm_pressure_level`), and swap usage (`vm.swapusage`) with no installed-RAM tiers.
  - Admission check releases non-active caches before refusing with retryable HTTP `503` (`Retry-After: 5`) if `Hard` pressure persists.
  - In-generation relief ladder (250 ms throttle): Metal cache flush -> RAM prefix eviction -> retryable `503` after 3 consecutive `Hard` samples.
  - After 5 s without a request, freed Metal and heap memory goes back to macOS. Prefix snapshots stay unless there is pressure. Prefill uses 4,096-token chunks when the experts do not fit in available RAM, so each is read from disk fewer times.
- **RAM + Bounded SSD Prefix Cache (`src/kv_cache.rs`):** Snapshots attention KV + GatedDeltaNet recurrent + PLE states at the last `<|im_end|>` boundary in RAM and under `--ssd-cache-dir/chunks/` (at most `--ssd-max-gb`, 20 in the app). RAM holds one snapshot per chat, for up to four chats, at about 27 MB per 1,000 tokens. Single requests without tools, such as compaction summaries, leave none. A compacted chat replaces its earlier snapshot (patch 0007): the engine recognizes it by the last 256 tokens of that snapshot. Before, each compaction left about 0.7 GB behind, up to four times; in a repeated test the footprint now returns to about 4.2 GB after each compaction. In four unrelated 10,000-token requests with tools, 9 s apart (Mac18,5 (M6), 32 GiB, macOS 27.2.1, AC, Low Power Mode on), the footprint went from about 3,370 MB right after a request to 3,007-3,013 MB when idle, without growing.
- **What stays on disk (patch 0008):** There is no index: a snapshot's file name holds its token hash, length and number of uses, and its modification time is the last use.
  - Chats are written only after a 5 s pause without memory pressure, so a run of tool calls saves its last state instead of every step. A chat is written again only after it grew by 6,144 tokens and by a quarter of its length. Up to that much is computed again after a restart, and a chat closed before the pause is not saved.
  - When the limit is reached, older copies of the chat being saved go first, then the snapshot with the largest time since last use divided by one plus its uses. A use counts when the chat comes back after 10 minutes, up to 8. A snapshot larger than the limit is not written.
  - A snapshot on disk is preferred over a shorter one in RAM, such as the shared system prompt, when it saves at least 1,024 tokens.
  - Simulated with the real cache code, small stand-in arrays and synthetic work (350 visits, half of them to 6 or 20 recurring chats, restarts and pressure in between; two seeds each). "Returning" is the share of a returning chat's prompt that did not need computing; writes are scaled to 27 MB per 1,000 tokens. Real use will differ.

    | Limit | Recurring chats | Returning, before → after | Written, before → after |
    |---|---|---|---|
    | 20 GiB | 6 | 36-39% → 66-67% | 1,356-1,415 → 791-814 GB |
    | 20 GiB | 20 | 22-23% → 40-50% | 1,339-1,419 → 811-822 GB |
    | 5 GiB | 6 | 26-29% → 34-38% | 1,369-1,435 → 1,046-1,102 GB |
    | 5 GiB | 20 | 13-16% → 19-21% | 1,351-1,436 → 1,031-1,177 GB |
  - Real model, one run each, 1 GiB limit: a 13,000-token chat came back after an hour (simulated by changing file times), four other chats of about 7,400 tokens filled the disk cache, and the engine restarted. Before, that chat had been evicted and its next request took 29.3 s; now it reused 13,124 of 13,183 tokens and took 4.4 s. Written until then: 1,807 → 1,492 MB. The same snapshot gave the same answer from RAM and from disk; without any cache the wording can differ, because the prompt is then computed in other steps. Mac18,5 (M6), 32 GiB, macOS 27.2.1, AC, Low Power Mode on, load about 2, 78% of memory free at the start, swap unchanged; other running apps were not recorded.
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

These runs use temperature 0, where the engine also drafts tokens with the MTP head. Normal chats use the model's default temperature of 1.0, without drafting, and are slower. Same Mac, otherwise idle, AC power, Low Power Mode on, packaged engines run in turn (v0.0.34, v0.0.35, v0.0.34, v0.0.35), default sampling, 450 output tokens, model in the file cache:

| Engine | Short prompt, decode tok/s | Long prompt, decode tok/s | Wired RAM while generating (whole system) |
|---|---|---|---|
| v0.0.34 | 20.3 / 20.1 | 18.3 / 19.1 | 8.4-9.0 GiB |
| v0.0.35 | 29.5 / 29.5 | 26.3 / 26.4 | 18.8-19.0 GiB |

The extra 10 GiB is wired only while tokens are generated. One second after the reply, wired RAM of the whole system was back from 18.8 to 3.2 GiB (3.1 GiB before the engine started), and the experts were ordinary file cache again.

When another process took 12 GiB and then 20 GiB during generation, the engine returned to separate experts and kept answering without errors, briefly at 6-7 tokens/s. System swap grew by up to 7 GiB under the 20 GiB load. In a separate run, full speed came back about 30 s after 12 GiB was freed.

- **Answers:** 28 of 32 exact-answer questions matched, including all 8 lookups in a long text. Three misses were wording or spelling; one was a wrong answer (a sorted list without its first number, correct with thinking on).
- **Conversion:** a `kill -9` in the middle recovered at the next start.
- **Not yet tested:** Macs with less than 32 GiB, macOS 14/15/26.
