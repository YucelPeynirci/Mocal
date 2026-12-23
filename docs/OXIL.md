# Oxil integration

**Benchmark conditions.** The project owner confirmed that the historical in-house benchmarks reported below ran with macOS Low Power Mode enabled.

Pinned to upstream commit `b922bbdbd940e6fa19aac2b70430e2900ade09ac` (v0.2.6, Apache-2.0); `scripts/build-oxil.sh` applies `patches/oxil/`.

## v0.2.6 upgrade (clean reset from legacy v0.1.7 patches)

Upgraded from v0.1.7 (`d34a8c4ea`) to v0.2.6 (`b922bbdbd`), dropping all 18 legacy v0.1.7 bugfix/workaround patches and keeping only two minimal patches to satisfy Mocal's criteria:

- **What upstream v0.2.6 now provides natively:** Direct Metal 3/4 + NAX decode and prefill, continuous batching (`B=1..32`), `WaitingPrefix` coalescing, live `host_statistics64` headroom sampling (`free_ram_headroom_bytes`), macOS kernel VM pressure sampling, lazy `VisionTower` eviction, mid-prefill pressure checks, SSE drop-cancellation, and `MTLResidencySet` cleanup.
- **Patch `0001-live-headroom-and-swap-policy.patch`:** Keeps `MLX_METAL_FAST_SYNCH` off by default so our macOS 14.0-targeted `libmlx` (which omits Metal 3.2 `fence_wait`) works out of the box; applies uniform live-headroom thresholds (`4 GiB` Soft / `2 GiB` Hard) across all Mac RAM sizes; escalates macOS kernel `Warn` (`>= 2`) to at least `Soft` and `Critical` (`>= 4`) to `Hard` regardless of Oxil's own footprint ratio; adds the secondary swap-growth policy (`swap > 1 GiB` and `>= 64 MiB` growth latched for 2 s -> at least `Soft`).
- **Patch `0002-in-generation-idle-relief-and-telemetry-flush.patch`:** Adds a throttled (250 ms) bounded in-generation relief ladder (`ReliefLadder`: CacheFlush -> RamChunks -> MediaCache -> VisionTower -> IdleSlots -> Checkpoints, never touching active KV/GDN, aborting with retryable HTTP 503 only after 3 consecutive `Hard` readings once non-active tiers are exhausted); checks idle pressure every 5 s with bounded non-active release and no idle reloads; flushes `telemetry.jsonl` per completed turn so Mocal's status bar and Auto-context `bestPrefillTps` stay live.

### v0.2.6 verification

- **Build & unit tests:** Clean apply on `b922bbdbd`; `oxil-server` builds with `MACOSX_DEPLOYMENT_TARGET=14.0` against bundled MLX 0.32.5 (`minos 14.0`, `status=ok runtime=0.32.5 compiled=0.32.5`). `cargo test --release --locked -p oxil-engine -p oxil-server --lib` passes 48 + 32 = 80 tests.
- **Real-model check** (`Mac18,5`, Apple M6 12-core GPU, 32 GiB RAM, macOS 27.2.1 `26B131`, AC Power, Low Power Mode on; `Qwen4-35B-A3B-oQ3e-mtp`, TQ4 KV, mmap PLE, lazy vision, MTP enabled, Direct Metal 4 NAX, all 256 experts resident, ~16.17 GiB physical footprint, no competing active load):
  - Startup ready in ~5.3–6.0 s (`decode_backend=direct-metal4-nax`, `max_context_tokens=1048576`).
  - Single-turn completion: `359.6 ms` TTFT, `38.39 tok/s` decode, immediate `telemetry.jsonl` flush verified.
  - 2-way concurrent batching: `25.18 tok/s` and `29.72 tok/s` simultaneously (~`54.9 tok/s` aggregate).
  - 6 s idle timer wakeup and post-idle completion passed cleanly.
- **Open:** Sustained real Warn/Hard contention and MoE expert-slot offloading (not present in upstream v0.2.6 Direct Metal 4) remain unverified on v0.2.6.

---

## Historical v0.1.7 notes (archived for reference)

### What upstream already has (reused, not rewritten)

`reclaim_memory` releases resources in ascending order of disruption and stops at the first step that restores the target: Metal cache and SSD handles, RAM cache chunks, vision caches, vision tower, rewind checkpoints, idle LRU sessions, and as a last resort the active slot. Admission is rejected only at Hard. Restoration is lazy and on demand (sessions, vision tower reload when used), so nothing is proactively reloaded and eviction/reload oscillation cannot be driven by the controller.

## Patch 0001: live system headroom

Upstream compared the process footprint with a static ceiling derived from installed RAM. The patch makes `MemoryGuard::evaluate` use

`ceiling = min(static ceiling, footprint + available - reserve)`

where `available` is free + inactive + purgeable + speculative memory and `reserve` is 5% of physical memory clamped to 1-4 GiB. Two overrides: critical kernel memory pressure is Hard, and swap above 1 GiB that grew by at least 64 MiB since the previous reading is at least Soft. It is on by default and disabled with `--no-live-headroom`. Because the existing reclaim steps re-evaluate after each step, a pass stops once headroom is restored instead of draining every tier.

Tests (`cargo test -p oxil-engine -p oxil-server --lib`, all pass): the policy is pure and covered for ample headroom, shrinking and restored headroom, critical pressure, swap growth, and equal treatment of equal headroom on different installed memory. A real-allocation test (`--ignored`) shows the sampler sees a 3 GiB allocation (available 9 -> 7 GiB on the development Mac).

For the full Oxil workspace suite against the pinned MLX build, run
`MLX_ENABLE_TF32=0 MLX_GATED_DELTA_FALLBACK=1 cargo test --release --locked --workspace`
from the patched Oxil checkout. The GDN recurrence tests compare against a
full-precision, step-by-step reference. On NAX hardware, the default TF32 path
and MLX's fused BF16 recurrence can differ from that reference by more than
the test's `1e-4` threshold. Apply these settings to the test process only.

## Measured limitation

After the 3 GiB allocation was freed, `available` did not recover within 5 s (7 -> 7 GiB) on a Mac that was already compressing memory: the kernel immediately reused the pages. A reclaim pass may therefore release more tiers than strictly needed before headroom is observed. This is bounded by the fixed tier list and does not cause reload churn, but it is not yet measured under a real model.

## Patch 0002: no installed-RAM tiers, live pool sizing, relief during generation

- **No fixed ceiling in live mode.** Without `--memory-ceiling-gib`, the ceiling follows live headroom only (an explicit value still caps it). The tier tables for hot-pool bytes, slots and checkpoints (and the "needs N GiB" RAM warning) are used only with `--no-live-headroom`.
- **Hot pool sized from headroom.** Before each turn `pool_limits(available, pool_bytes, reserve)` gives a quarter of what the pool could occupy (1-32 GiB), one slot per GiB (1-4), 3-4 checkpoints. Equal headroom gives equal limits on any Mac. Limits shrink at once and grow again only after a 30 s quiet period and a >=25% step, so pressure that comes and goes does not make the pool evict and refill repeatedly.
- **Relief while generating.** Every emitted token calls a tick; at most every 250 ms it reads the live level. While pressure lasts it performs one bounded release per reading in the existing order (Metal cache and SSD handles, RAM chunks, media cache, rewind checkpoints, idle LRU slots) and resets when pressure clears. The running generation's own KV/GDN state is never touched. If critical (Hard) pressure persists for three more readings after every step is spent, the turn ends with a retryable memory-pressure error instead of a silently truncated answer.
- **Tested:** the policy (`live_budget.rs`) is pure and unit tested: equal headroom, bounds, shrink-at-once/grow-after-cooldown, step order, reset, throttle, stop only on persistent Hard. 32 + 13 library tests pass and both patches apply in order to a fresh pinned checkout. The real-model checks below cover release during generation. The numbers (quarter of spare, 250 ms, 3 readings, 30 s) are initial policy values.

## Expert offload: what was established

Upstream stores each MoE layer's experts as stacked `[256, ...]` MLX arrays and consumes them in fused Metal kernels; only the PLE table can be file-backed, and it is read row by row on the CPU. A spike (`tests/support/mmap_array_spike.cpp`, MLX 0.32) checked the one primitive that offload by the OS would need:

- `mx::array(void*, shape, dtype, deleter)` over a read-only `mmap` is used **without a copy**: process footprint stayed at 0.02 GiB after the GPU read 1 GiB of the mapping, results matched, `madvise(MADV_DONTNEED)` followed by another read was correct, and system wired memory did not grow.
- So clean file-backed pages can be dropped by the kernel under pressure without swap writes and are read back on demand, with no new copy on disk.

What blocks using it for experts, and why it is not implemented: the checkpoint stores `gate_proj` and `up_proj` separately and the loader concatenates them (a copy that would defeat the mapping); the fused decode kernels expect that layout; tensor offsets in safetensors are not page aligned; and throughput with page faults on routed experts is unknown. All of that needs the real model. An incident worth recording: the first spike run converted 2 GiB to float32 (8 GiB), briefly pushed system wired memory to 14 GiB and raised swap on the shared Mac by about 150 MB; the final spike reads without materializing.

## Patch 0003: routed-expert slots, relief and idle unload

Technique from an existing Apache-2.0 Oxil derivative (itself following oMLX's expert cache): per layer, either all experts stay resident (fused fast path) or a bounded `[C, ...]` slot pool is used. Missing experts are read with `pread` from the read-only checkpoint (nothing is written to disk), replaced by LRFU score, and a layer can switch between the two forms without losing warm slots. Ported onto the pin; no machine-specific data carried over. Parity of slot rotation and full restore is unit tested on Metal.

- **Start:** the engine loads at 32 of 256 slots (about 3.5 GiB resident at start, measured) and the first request sizes experts to live headroom: `target = (held + available - reserve) * 3/4`, clamped to 32..256.
- **Between turns:** shrink at once; grow only at the start of a request, after a 30 s quiet period and a step of at least 25%. Idle never restores experts.
- **During generation:** the relief ladder gains an `Experts` step (halve slots, applied by each layer at its next forward, repeated until 32) after the cheap releases and before checkpoints and idle slots. Generation continues on the slower slot path.
- **Idle unload:** (Mocal passes `0`, which disables it so idle release is pressure-driven only, see 0005) after `--idle-unload-secs` (default 600) without a request the worker drops the whole model (one timer armed only while idle; no polling). The next real request reloads it.

Measured on a 32 GiB Mac, Qwen4-35B-A3B-oQ3e-mtp, checkpoint read in place (not copied), isolated server, other workload idle:
- Real generation works: correct text; fully resident experts ran at about 42 tok/s (short outputs); first request 5-6 s including growing 32 to 256 slots from disk.
- Idle unload: footprint 18.1 GB to 0.58 GB after the timeout; the next request reloaded in 7.6 s (checkpoint pages were still cached by the OS).
- Contention: a competing 9 GB incompressible allocation started during a 1500-token generation. Relief ran CacheFlush, RamChunks, MediaCache, then Experts once: footprint 18.2 to 11.0 GB, the generation finished (about 32 tok/s on 128 slots), no swap growth. During the following 40 s idle the footprint stayed at 11.0 GB. The next request restored 128 to 256 slots (ttft 4.3 s, about 40 tok/s).
- A zero-filled "hog" is compressed by macOS and creates no pressure; use incompressible data for contention tests.
- `available` (free + inactive + purgeable + speculative) can read several GiB while the kernel already reports Warn, so the kernel level, not `available` alone, must drive in-generation relief; it does.

Limits, stated plainly:
- The 6.0 GiB minimum working set in the manifest stays provisional. Measured below: peak RSS 3.8-4.3 GB while generating at the 32-slot tier. It was never run against a real 4/6/8 GiB competing-headroom scenario, so it is not confirmed.
- A deliberately creeping 15 GB allocation test was stopped by its own guard after the system reached Warn and swap rose by about 540 MB. It did not reach the engine floor, so the ladder below 128 slots, `Hard` handling and the retryable stop are untested on a real model. Simulations are not claimed as benchmarks.

### Growing memory pressure during generation

Two streamed requests with a 2,500-token limit ran against the same live-sized engine while a competing process progressively allocated incompressible memory.

- The first request completed all 2,500 tokens at 33.3 tok/s (5.5 s to first token). The engine ran cache, RAM-chunk and media release steps, then halved expert residency from 256 to 128 slots. Sampled swap stayed at 750 MB for the duration of the request.
- The second request was submitted after the competing allocation reached 10 GiB. The engine grew experts from 128 to 215 slots at request start. The watchdog sampled macOS Warn and swap rising from 750 to 3,288 MB, then killed the engine. The allocator also hit its swap guard and freed its buffers. The client received an incomplete HTTP stream and there was no completed-request telemetry.
- The request-start resize precedes the worker's pressure evaluation. This is a path to investigate before increasing residency under competing load. The logs show the resize and swap spike in the same window, with insufficient sampling to attribute the swap increase to either process. The run leaves sustained `Hard`, a retryable stop and post-pressure recovery unverified.

### Slot-tier benchmark (`OXIL_EXPERT_SLOTS=N`, test-only pin)

`OXIL_EXPERT_SLOTS=N` pins every layer to N slots (no live sizing) so small tiers are measured without creating memory pressure. Same checkpoint, temp 0, streamed client, 200-token replies, OS page cache warm (the cold first read took 9.9 s of SSD reads at 32 slots; later reads 1-2 s). Other workload idle, swap unchanged unless noted. Per-request counters (hits, misses, bytes read, read and stall time) are one `info` log line; no other telemetry.

| Slots | tok/s (old miss path) | tok/s (batched) | p50 ms (old / batched) | p95 ms (batched) | miss rate | peak RSS GB |
|---|---|---|---|---|---|---|
| 32 | 12-19 | 19-22 | 72-91 / 67-76 | 87-118 | 36-42% | 3.8 / 4.3 |
| 64 | 15-24 | 26-28 | 55-62 / 55-61 | 65-90 | 17-27% | 5.6 / 5.8 (6.1 unbounded batch) |
| 96 | 21-31 | not run | 48-53 / - | - | 8-12% | 7.4 |
| 128 | 28-34 | 30-36 | 43-47 / 45-48 | 59-75 | 5-14% | 9.1 / 9.8 |
| 192 | 29-38 | not run | 38-52 / - | - | 1-11% | 12.6 |
| 256 (fused, all resident) | 37-46 | 38-46 | 31-34 / 31-41 | 43-65 | - | footprint about 18 GB |

Findings behind the code change:
- Misses cost little in disk time (warm reads 1-2 s per 200 tokens) but stalled generation 4-6 s per 200 tokens. Cause: each miss did six separate reads, tensor uploads and slice updates, with a one-thread spawn per read. Read and write time was not the policy, it was the per-miss overhead.
- Change: all misses of a layer step are read in one parallel pass for the six projections, and consecutive victim slots are written with one update; batches are capped at 16 experts so the transient host copy stays small (an uncapped version cost 0.5-0.7 GB more peak RSS). Hit/miss counts are unchanged (replacement policy untouched).
- A/B result: miss stall 6.0 to 3.7-4.1 s at 32 slots and 4-6 to 2-2.8 s at 64; decode +25-60% at 32/64, small at 128, none at 256. Every output hash is bit-identical between old and new at 32, 64, 128 and 256 (5 prompts each), and unit tests (scattered multi-miss rotation vs full restore) pass on Metal.
- A 32-slot re-run with the 16-expert cap was disturbed by another engine loading on the same Mac (cold page cache, swap +108 MB on the shared machine); its speed is not used. The 64-slot re-run was clean: same speed as uncapped, peak RSS 5.8 GB.
- Same prompt, temp 0: the cold-prefill run differs from cached reruns even at 256 slots, so that difference is not caused by reduced slots. Reduced-slot output differs from the fused full-resident output (different kernel path and f32 group accumulation), so equality with 256 slots is not claimed.
- Not changed because not measured as a cost: LRFU policy, 30 s cooldown and the halving step. Prefill at small tiers works but re-reads experts in slot-sized groups (about 2.6-4.6 s for a 1300-token prompt at 32-96 slots versus 1.5 s fully resident).

Concurrent clients (64 slots, isolated engine, 4 simultaneous streamed requests of 150 tokens): requests are served one after another in arrival order (ttft 0.9, 6.9, 12.8, 16.3 s), all finished, 23-28 tok/s each, no errors. This is engine-level queuing only; ZeroStack/ACP tabs through the app against this engine were not run.

## Patch 0004: admission before expert restore

The worker checks pressure and reclaims before trying to grow expert residency. The restore checks a fresh macOS sample, the greater of physical footprint and active GPU bytes, reclaimable headroom, and the projected resident growth plus the largest layer's temporary allocation. Native Warn and critical pressure block growth, as does new swap growth above 1 GiB. Stable swap alone permits growth under normal pressure. The swap reading keeps an increase visible across repeated admission and reclaim samples for two seconds.

Growth happens on request start in increments of up to 64 slots, with an eight-slot minimum increment except when reaching full residency. Each growing layer checks pressure and its estimated transient allocation again before replacing its tensors. An interruption leaves completed layers usable. Reclaim reduces the larger layers by roughly a quarter per step, keeping each replacement bounded to one layer and leaving active KV alone. The existing 30-second cooldown and 600-second idle unload remain in effect. The tests verify the cooldown boundary. The live run below did not produce enough post-shrink data to tune it.

Persistent critical pressure returns a retryable memory error before saving the interrupted turn's hot KV. Streaming responses report overload with a retry hint and omit the successful terminal marker. A closed event channel without a finish event fails both the streaming and JSON paths.

### Deterministic checks and real-model measurements

- Clean pin plus patches 0001–0004 applied in order. Release-mode engine, model and server library suites passed 86 tests, with one host-allocation test ignored. Policy and fault tests covered native Warn/critical samples, a rising versus stable swap sample above 1 GiB, transient headroom, persistent Hard, an incomplete stream and the retry hint. These tests inject conditions in-process.

## Patch 0005: idle expert relief

While loaded and idle, the worker checks live memory pressure every 5 s (`IDLE_WATCH_MS`). When pressure is `Soft` or `Hard`, `IdleRelief` drains cheap caches (`CacheFlush`, `RamChunks`, `MediaCache`, skipping wait on 0-byte no-ops) and steps `Experts` down by 25% per interval (`IDLE_RELEASE_MS` = 1 s) until pressure returns to `Ok` or the 32-slot floor is reached. Hot sessions and checkpoints are touched only under `Hard` pressure. As soon as pressure clears, eviction stops and experts are never reloaded while idle; they restore on demand on subsequent requests.

- **Unit tests:** `cargo test -p oxil-engine -p oxil-server --lib` passes 37 + 15 tests (1 ignored), including `idle_release_is_staged_keeps_conversations_and_stops_when_pressure_clears`.
- **Real-model measurement:** With Qwen4-35B-A3B-oQ3e-mtp grown to 224 slots (`14.93 GiB` physical footprint) and held idle, 13.5 GiB of incompressible contention raised macOS pressure to level 2 (`Soft`). The idle worker stepped experts `224 → 168 → 126 → 95 → 72` at ~1.4 s intervals (`14.97 → 6.98 GiB`), stopped immediately when kernel pressure returned to level 1 (`Ok`), held `6.96 GiB` steady after contention was released, and completed the next request (`ready`).
- Sequential A/B on the same 32 GiB host, fixed Qwen4, same 200-token prompt and one process at a time. These are first requests to each engine. The OS page cache was shared across the sequential runs.

| First request | TTFT | Token/s | Client p95 gap | Final physical footprint | Final active GPU | Restore | Swap delta |
|---|---:|---:|---:|---:|---:|---|---:|
| Patch 0003 | 5.65 s | 40.0 | 64.8 ms | 18.28 GB | 17.37 GB | 32 → 256 before first token | 0 MiB |
| Patch 0004 | 1.81 s | 27.3 | 82.3 ms | 8.94 GB | 8.56 GB | 32 → 96 in 329 ms | 0 MiB |

- With 1,152 MiB of controlled incompressible RAM and CPU work, the next request grew 96 → 160 in 536 ms, then decoded at 22.2 token/s (TTFT 710 ms, p95 103.7 ms). After release the following request grew 160 → 224 in 771 ms and decoded at 35.6 token/s (TTFT 917 ms, p95 71.0 ms). An attempted 224 → 256 restore then stopped partway through as per-layer admission tightened. Both concurrent ACP prompts ended on the shared engine.
- The host stayed at native pressure level 1 with zero change in swap usage and swapouts. Sampled reclaimable headroom reached 6.25 GiB across the patched run. This was a transient sample, with controlled-load release requested below 8 GiB. Sustained 4/6/8 GiB targets, real Warn/Hard, GPU contention and the provisional 6 GiB model floor remain unverified.
- Both first requests reported two cache writes and no cache hydration. The patched CPU/RAM request logged 2,611 MiB of expert reads, then 153 MiB after the competing allocation was released. These are logical engine reads and cache-operation counts. Physical SSD read/write bytes, baseline restore duration in isolation and peak footprint were not captured.

## Not done (open)

- Sustained or higher-duty GPU competition, fixed 96/192-tier benchmark parity, sustained 4/6/8 GiB headroom scenarios, and the retryable stop under real sustained kernel `Hard`.
- Loading the checkpoint in place already avoids a copy; making expert pages OS-managed (mmap spike above) remains unneeded unless slot reads prove too slow.

## Bundled engine on coding and terminal workloads

A 32 GB Apple Silicon Mac ran the fixed Qwen4 Q3 checkpoint from its existing read-only cache, with one bundled Oxil engine and two guarded ZeroStack ACP tabs in synthetic folders. A separate run added two CPU hash workers and a small Metal compute queue. The competing load was released when the watchdog reached its safety threshold. The Metal worker logged at least 300 completed batches. These workloads and prompts differ, so the columns describe the runs individually.

| Measured item | Two coding tasks, permission and follow-up | Two terminal tasks with CPU/Metal load, then follow-up |
| --- | ---: | ---: |
| Independently checked acceptance | 4/4 | 3/3 |
| Oxil requests including tool-loop calls | 14 | 8 |
| Engine TTFT median / nearest-rank p95, excluding queue delay | 0.74 / 10.28 s | 1.02 / 11.00 s |
| Max queue delay | 12.71 s | 13.11 s |
| Median decode | 41.3 tok/s | 38.4 tok/s |
| Peak engine physical footprint | 18.09 GiB | 17.89 GiB |
| Engine-accounted disk reads / writes | 10.50 GiB / 2.30 MiB | 17.28 GiB / 0 MiB |
| Lowest sampled reclaimable headroom | 6.13 GiB | 6.29 GiB |
| Native memory pressure / swap delta / swapouts | Normal / 0 MiB / 0 MiB | Normal / 0 MiB / 0 MiB |

The fresh coding run restored 32 → 96 → 160 → 224 → 256 slots at request start in 705, 549, 792 and 2,082 ms. Under the competing workload, the final 224 → 256 attempt logged an incomplete restore after 2,734 ms. Disk byte counts are per-process macOS accounting, with cache effects and separate machine-wide swap observations. No sustained headroom target, real Hard pressure or smaller physical Mac was exercised. The 6 GiB floor remains provisional. See [task checks](ZEROSTACK.md#real-coding-and-terminal-acceptance).

## Patch 0007: faster expert recency decay

**Question.** At a fixed slot budget, can a different replacement score keep better experts resident? A miss cannot be bypassed (the expert must be in a slot to run), so only the choice of victim can change.

**Method.** A test-only build (not shipped) logged each routed layer step's expert ids from real Qwen4 runs (two workloads of four prompts, each run twice, 160 tokens, temperature 0; 29.5K and similar layer steps, 40 layers). A replay of the existing policy against that log reproduced the engine's own per-request counters (104,273 simulated versus 104,256 logged misses at 64 slots), so candidate policies could be compared offline on identical routing: pure LRU, pure LFU, six decay rates, count-capped and unit weights, and combinations.

**Finding.** The longest memory was the worst. Pure LFU missed 15% more than the old LRFU (decay 0.015) and shorter memory missed less; the gain flattened between 0.15 and 0.5. Replayed misses versus the old policy with decay 0.15: 32 slots -10.7%, 64 -16.8%, 96 -19.5%, 128 -17.0% (first workload); 48 -16.9%, 96 -21.9% (second, independent workload). Capping prefill token counts added at most 1-2% and was not adopted. The change is the single constant `LRFU_LAMBDA` 0.015 -> 0.15 (half-life about 67 -> 6.7 forward steps). No new state, thread, telemetry, prefetch or disk write; the batched reads, eviction ladder and slot growth/shrink code are untouched.

**Real engine A/B** (same prompts, seed and pinned slot count, fresh engine and SSD cache per run, OS page cache warm, 8 requests):

| Slots | Misses (old / new) | MiB read | Miss stall | Mean decode tok/s |
|---|---|---|---|---|
| 32 | 161,703 / 142,330 (-12%) | 212,232 / 186,802 | 28.0 s / 24.1 s | 20.9 / 22.3 (+7%) |
| 64 | 104,256 / 85,204 (-18%) | 136,832 / 111,827 | 19.8 s / 16.2 s | 24.5 / 26.7 (+9%), reproduced in a second pair |
| 192 | 16,920 / 17,018 (+0.6%) | 22,203 / 22,332 | 7.7 s / 8.6 s | 34.5 / 34.5 |

Counters are exactly reproducible run to run, and the 64-slot reduction matches the replay (-16.8% predicted, -18.3% measured). With a 15 GiB incompressible competing allocation held during the 64-slot run (OS page cache for the checkpoint squeezed out, pressure level 1, swap unchanged), misses and bytes read still fell 18% but throughput did not change (10.3 / 10.2 tok/s, repeated in reverse order with 10.2 / 10.1), so under that contention the gain is only the lower logical read volume, not speed. Physical SSD reads were not measured separately.

**Output equivalence.** Not bit-identical at small tiers: at 32 and 64 slots some temperature-0 outputs diverge in wording (both correct on the arithmetic prompt), while at 192 slots every output hash is identical. The same holds for the old policy: changing only the slot count (64 versus 96 versus 192) already changes most outputs, because steps routing to more unique experts than slots are summed in groups whose composition depends on what is resident, and floating-point accumulation order differs. Quality equivalence beyond the checked prompts was not measured (no logits comparison). Parity of slot rotation and full restore still passes on Metal (3 unit tests). Normal fully resident operation does not use the score, and a full-model run stayed at 36 tok/s decode with correct recall. Live-sized competition runs are not comparable between binaries because the engine chooses its own slot count from live headroom (one pair ended with 7 and one with 4 GiB more resident).

## Patch 0008: fewer slot upload copies and compact prefill groups

Profile (64 slots, pinned, warm page cache, same prompts/seed, 8 requests; times summed over the run): of 17.3 s miss stall, 7.6 s was the checkpoint read, **8.0 s was turning the read buffers into MLX arrays** (host buffer → temporary `Vec` → MLX allocation: two extra full copies of ~109 GiB), 0.3 s the in-place slot updates, the rest allocation. GPU time (waiting on the per-layer routing sync, ~30 s) is the largest block but is not miss handling.

1. `array_from_raw_bytes` now passes an aligned caller buffer straight to MLX (one copy) and keeps the old vector path only for unaligned input. Array creation 8.0 → 2.9 s, stall 17.3 → 10.1 s, outputs bit-identical at 64 slots.
2. Multi-group prefill (more unique experts than slots) ran `gather_qmm` over all routes for every group, with other groups' routes masked to zero score. Routes outside the group now sort behind a sentinel slot and are sliced off before `gather_qmm` (`routed_compact`); zero rows are re-appended so the existing unsort/combine kernel and its accumulation order are unchanged. Decode is untouched (single group). A 3.3K-token prompt prefill: 12.2 → 8.9 s at 32 slots, 8.8 → 7.4 s at 64. An in-process check against the masked path over 658 groups: 573 bit-identical, 85 differ by at most one bf16 step (max 0.0156) in about 2% of elements, i.e. the same accumulation-order noise the grouping already had.

Real A/B against v0.0.7 (pinned slots, fresh engine, warm cache): 32 slots decode 22.3 → 24.2 tok/s, stall 24.1 → 16.7 s; 64 slots 26.7 → 28.7 tok/s, stall 16.2 → 10.2 s; 192 slots 34.5 → 35.0 (same counters). Outputs: identical at 192, 6 of 8 at 64, 1 of 8 at 32 (prefill grouping rounding). With a 15 GiB competing allocation at 64 slots: 10.6 tok/s (was ~10.2), stall 59 → 53.5 s, no swap change; there the physical read dominates. Engine memory: ~all of the footprint is GPU/unified (6.2 GiB at 64 slots after a request, host heap ~0.2 GiB); the transient staging per batch is ~20 MiB. Nothing idle was found to remove.

## Patch 0009: direct storage for large raw tensor uploads

The large typed upload copies the byte slice directly into MLX-owned storage, including unaligned slices. The Metal regression overwrites the caller's unaligned buffer after upload and checks the complete tensor. It passed against MLX 0.32.5, along with the three expert-slot tests covering rotation, preservation and restore.

### Native memory commitments and swap writes

Patch 0010 follows the Darwin swap-out counter. Recent writes above 1 GiB of occupied swap trigger the existing bounded relief policy even when total occupancy is steady. Static swap is tolerated, and growth remains demand driven.

An optional native supervisor can start the loopback server with `--external-reserve-bytes N` and update commitments with `POST /v1/memory/reservation` and a JSON `reserve_bytes` field. Oxil includes these bytes in live admission, expert growth and hot-cache sizing. The update records a commitment for Oxil's next pressure check. Browser-origin writes are rejected. The app continues to use its default standalone configuration.

Validation on macOS 27.2.1: 39 engine tests and 15 server tests passed. The existing 3 GiB allocation test was skipped. An isolated discovery server verified the opt-in API, hard pressure from an excessive reservation, release, browser rejection and rejection of non-loopback configuration.

## Patch 0011: optional minimum prompt length for HYPIC recording

`--min-record-prompt-tokens N` skips recording new text-serving chunks from prompts shorter than `N` while preserving live conversation KV and reuse of existing cached entries. The default of zero retains the standalone behavior.

A real Qwen4 test with an isolated SSD cache and 64 expert slots used three 43–44 token prompts and one longer prompt. With the default, the short prompts created four chunk files. With a 256-token threshold, they created zero, and the longer prompt still created two. Both runs produced zero swap writes.

## Patch 0012: stop text prefill after a streaming client disconnects

Text-serving prefill checks the existing request cancellation token between GPU
steps and cached chunks. A submitted GPU step finishes before the worker can
cancel. The worker drops the partial turn and services the next request.

In a Qwen4 test at 64 expert slots, the next short request completed 4.91 s
after disconnecting a long text stream, versus 17.10 s on the previous engine.
Neither run wrote to swap. The test covered cold text prefill.

## Patch 0013: optional concurrent text serving

`--decode-slots 1..=4` controls how many streaming text requests can make
progress on the existing Metal worker. The default is one. Each request retains
its own KV, sampler and cancellation token. The worker rotates at verified
decode boundaries and between cold or exact-prefix text prefill steps. The
memory policy reduces available slots under pressure. Vision and requests that
need cached rewind or suffix stitching retain their existing prefill path.

At 64 expert slots with Qwen4, two streaming slots reduced short-request
first-token latency from 9.36 s to 0.99 s during a long decode. Under bounded
CPU and Metal compute plus 768 MiB of competing RAM, it fell from 12.33 s to
1.49 s while long decode throughput changed from 27.91 to 29.04 tokens/s.
During a cold 5.5K-token prefill, a short request finished in 5.02 s instead of
15.44 s. The first token on the long request took 20.59 s instead of 14.52 s.
The measured runs recorded zero swap writes. The tests used the model's MTP
draft path. Concurrent DFlash and vision serving were outside these tests.

## Compact offload prefill and bounded Metal source storage

Oxil patch 0015 passes the compact rows directly to the fused prefill
combine. Out-of-group routes contribute the same zero rows without a padding
tensor or concatenation. The full-row kernel still specializes without a
tail check. The Metal test compares compact and explicitly padded BF16
results exactly, keeping the weighted reduction and shared expert order.

On an M6 with 32 GiB, the same Qwen4 oQ3e checkpoint, TQ4 KV, MTP plus
DFlash, four configured decode slots and a 43/2,451-token input pair, the
64-slot offload build reduced sampled concurrent peak physical footprint
from 8,616 to 8,564 MiB. Steady physical footprint after both requests fell
from 7,759 to 7,727 MiB. MLX's process-lifetime active peak fell from
8.345 to 8.340 decimal GB. Long single-request prefill/delivery TTFT
was 8.40 to 7.04 s and client-observed decode 32.95 to 35.14 tok/s.
Under simultaneous 1 GiB touched RAM, four CPU threads and a Metal
compute queue, long TTFT was 40.58 to 36.74 s and client-observed decode
4.28 to 4.29 tok/s. These are individual runs, with OS cache and admission
order affecting timing. Full residency at 256 slots showed no memory
gain (sampled parallel peak 18,056 and 18,083 MiB). Both tiers matched
all greedy output strings, completed idle reload correctly and produced
zero swapouts. The three non-interleaved offload samples read the same
6,935, 26,655 and 3,858 MiB from expert checkpoints; the counter is not
attributed to individual interleaved requests. HYPIC recorded and
hydrated the same chunk counts. Expert weights remain read-only.

MLX patch 0003 compacts generated Metal source once when it enters the
existing source cache. Generated code, cache keys and compiled pipelines
are kept. With allocation stacks enabled and a 2,451-token request,
the two baseline runs retained 18.77–18.79 MiB of live heap and the two
candidate runs retained 16.37–16.59 MiB. The baseline retained 131
source-generation allocations attributed to `write_signature`, about
3.98 MiB at that call site. In matched low and high graphics states,
physical footprint at 10 s after unload was 50.83 to 49.25 MiB and
572.58 to 570.81 MiB. Both binaries exhibited a higher graphics
accounting state around 524–525 MiB with zero MLX active bytes. The
follow-up below identifies its largest mappings. Peak and steady
results above use separate runs without stack logging.

Idle unload drops the runtime that owns model/draft tensors and the
expert pool, tokenizer, hot KV/GDN and HYPIC RAM state. It flushes
persistent HYPIC records and clears the MLX tensor cache after those
drops. Remaining live heap stacks include compiled Metal pipelines,
shader archive metadata and source text. Heap object sizes do not
include resident free allocator pages or all driver allocations. This
profile does not assign every dirty page to a model subsystem. A trial
that requested global malloc-zone pressure relief did not reliably
improve footprint and was discarded.


## Metal graphics pages after idle unload

On the measured M6 host, the recurring elevated graphics footprint included
three `IOAccelerator (graphics)` regions at the former CPU-visible addresses
of the main Qwen4 embedding weight, scale and bias buffers. The checkpoint
sizes and mapped sizes matched exactly: 508,559,360 bytes and two regions of
15,892,480 bytes. The three regions accounted for 515.31 MiB of dirty pages
and had zero reclaimable bytes in that snapshot. The Metal buffer objects
had already been deallocated. MLX active and cache counters were both zero,
the Metal device reported 2.69 MiB allocated, and all 13,086 submitted command
buffers had completed. The same PID lost all three mappings 32.35 s after
unload without another request. This shows delayed driver-side retirement of
real graphics pages following residency use. It does not establish a general
release deadline or the driver's internal retirement algorithm.

The same regions occurred with MTP and DFlash disabled and without malloc
stack logging. In a four-run comparison under four CPU threads, 1 GiB of
touched RAM and a simultaneous Metal workload, temporarily disabling
MLX wiring eliminated the large second-unload footprint in both trials.
With the default wiring, one run showed the high state and one settled
immediately. Time to first token and footprint overlapped during inference.
Staged logical removal of buffers from a Metal residency set already occurs
in MLX during allocator cache clear. A separate probe called `endResidency`
for all seven sets after idle cache clear and restored residency on demand.
The second-unload footprint remained about 706–707 MiB, compared with
700 MiB in the immediate control. The control dropped below 400 MiB after
18.1 s. The two probe runs took 29.4 s and more than 35 s. All trials had
zero swapouts. Parallel greedy text can vary with request interleaving.
The runtime retains the existing residency and cache policies.

Apple documents residency set lifecycle and resource removal in
[Metal residency sets](https://developer.apple.com/documentation/metal/simplifying-gpu-resource-management-with-residency-sets).

### Default MLX wiring

Oxil patch 0016 drops its 85% Metal wired-limit override and leaves the MLX
wired limit at its upstream default of zero. It retains the existing allocator
cache limits and expert, KV and idle-unload policies.

On the same 32 GiB M6, the dual-draft Qwen4 oQ3e checkpoint used 64 expert
slots, TQ4 KV and four decode slots. A 2,451-token request preceded two
concurrent requests with 1 GiB of touched RAM, four CPU matmul workers and one
Metal compute worker. The engine unloaded on idle, answered a short demand
reload, then unloaded again. The second idle observation lasted over 42 s.

| Wiring limit | Second idle physical peak | Second idle graphics peak | Swapouts |
| --- | ---: | ---: | ---: |
| 85% of working set, two runs | 672–699 MiB | 524–526 MiB | 0 |
| 8 GiB | 698 MiB | 526 MiB | 0 |
| 12 GiB | 698 MiB | 526 MiB | 0 |
| MLX default, two runs | 35–193 MiB | 3–21 MiB | 0 |

Both MLX counters were zero at each second unload. All six runs gave the
same greedy text for all requests. Parallel peak physical memory was
8,419–8,442 MiB with full wiring and 8,429–8,435 MiB with no wiring.
Long parallel decode was 5.20–5.37 versus 5.35–5.40 tokens/s. Physical
process disk writes in the parallel phase were 102 MiB in each run, and
physical reads were 146–447 versus 9–63 MiB. File-cache state varied between
starts, so the read counts do not establish a general storage improvement.

The longer matrix used 4,849 input tokens and separate MTP and DFlash
runs with 64 slots under 4 GiB of competing RAM and 256 slots under 2 GiB,
each with six CPU workers and one Metal worker. The 256-slot 4 GiB pilot
with full wiring crossed the 128 MiB swapout guard and was stopped. The
completed matrix had zero swapouts. At 256 slots, MTP repeated parallel
decode was 12.19–12.23 versus 11.98–12.02 tokens/s, and quiet long decode
was 44.97–46.37 versus 41.59–44.19 tokens/s. DFlash quiet decode was
48.69 versus 47.38 tokens/s. Across those two draft paths, the short
first token moved from 0.29–0.32 s to 0.96–1.00 s and the reload first
token from 3.70–3.78 s to 4.80–5.43 s. The 256-slot MTP parallel SSD
I/O was about 103 MiB read and 116 MiB written with either setting.
Outputs matched at 256 slots. The first 64-slot MTP pair scheduled the
parallel requests in different orders, and some parallel text differed;
all non-interleaved outputs matched within each configuration pair.

These measurements demonstrate removal of the delayed post-unload graphics
state in the tested scenario. Active physical peaks and steady decode memory
overlapped across settings. Other Apple GPU and macOS versions were outside
this comparison.

### RAM-only cache hits and failed SSD writes

Oxil patch 0017 stops an empty HYPIC verification plan (a RAM-only hit) from
synchronizing the SSD writer. On the pinned engine, a queued write that failed
with an ordinary filesystem error was returned to that unrelated request. The
patch tracks ordered manifest paths only until completion, so a failed boundary
write is reported by the explicit writer flush and the boundary is persisted on
retry. A test with an injected failure covers both.

The oxil-kv library and NVMe tier tests (10) pass, including cold reopen,
integrity, TQ4 and the LRU quota checks. On a 32 GiB Mac mini M6 (macOS 27.2.1,
AC, Low Power Mode on), two runs per binary from one cloned cache image gave
identical restart restores (460, 478 and 456 cached tokens), TTFT of 0.49–0.63 s
in both, and no swapouts. No speed or SSD-write benefit was measured; this is a
reliability fix only.

## Patch 0018: large prefill steps unless a request is waiting

With expert slots below 256 every prefill step streams the whole expert set again (about 19.5 GB logical for 64 slots, 40 layers), so step size sets the cost of a cold prompt. Since patch 0013 the worker used 512-token steps whenever more than one decode slot was configured, even with nobody else waiting. The worker now uses 2,048-token steps (the single-slot size) and drops to 512 only while another request is queued or running.

Pinned Oxil plus 0001-0017, Qwen4-35B-A3B-oQ3e-mtp, TQ4, MTP, 64 expert slots, two decode slots, 12 GiB engine ceiling, 32 GiB Mac mini M6, macOS 27.2.1, AC, Low Power Mode on, no new swapouts in any run, two repeats per arm. A test-only override of the step size gave:

| Step | 4,092-token cold TTFT | 18,321-token cold TTFT | Sampled peak (18K) |
|---|---|---|---|
| 512 (old) | 16.8-17.9 s | 64.8-65.0 s | 8.3 GiB |
| 2,048 | 11.5 s | 40.0-40.3 s | 8.7 GiB |
| 4,096 | 10.5 s | 38.4-38.6 s | 9.5 GiB |
| 8,192 | 10.5 s | 37.1-37.6 s | 10.5 GiB |

Larger than 2,048 gains 4-9% for 0.8-1.8 GiB more footprint and was not adopted. With the adopted policy a single request measured 11.4-11.6 s and 39.6-39.9 s. With a short request submitted one second after a cold 4K prompt: the 4K prompt finished first token in 13.8-14.8 s instead of 16.8-17.6 s, while the short request waited 9.7-10.3 s (one run 6.8 s) instead of 5.9-6.8 s, because it can only start at the next step boundary of the 2,048-token step already running. Token boundaries changed, so greedy text is not bit-identical to the 512-step run after the first few tokens (the same holds for any change in step size); equality between step sizes was not claimed.
