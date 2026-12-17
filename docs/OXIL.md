# Oxil integration

Pinned to upstream commit `d34a8c4ea5591e667163952da41b6056cf6f939f` (v0.1.7, Apache-2.0); `scripts/build-oxil.sh` applies `patches/oxil/`.

## What upstream already has (reused, not rewritten)

`reclaim_memory` releases resources in ascending order of disruption and stops at the first step that restores the target: Metal cache and SSD handles, RAM cache chunks, vision caches, vision tower, rewind checkpoints, idle LRU sessions, and as a last resort the active slot. Admission is rejected only at Hard. Restoration is lazy and on demand (sessions, vision tower reload when used), so nothing is proactively reloaded and eviction/reload oscillation cannot be driven by the controller.

## Patch 0001: live system headroom

Upstream compared the process footprint with a static ceiling derived from installed RAM. The patch makes `MemoryGuard::evaluate` use

`ceiling = min(static ceiling, footprint + available - reserve)`

where `available` is free + inactive + purgeable + speculative memory and `reserve` is 5% of physical memory clamped to 1-4 GiB. Two overrides: critical kernel memory pressure is Hard, and swap above 1 GiB that grew by at least 64 MiB since the previous reading is at least Soft. It is on by default and disabled with `--no-live-headroom`. Because the existing reclaim steps re-evaluate after each step, a pass stops once headroom is restored instead of draining every tier.

Tests (`cargo test -p oxil-engine -p oxil-server --lib`, all pass): the policy is pure and covered for ample headroom, shrinking and restored headroom, critical pressure, swap growth, and equal treatment of equal headroom on different installed memory. A real-allocation test (`--ignored`) shows the sampler sees a 3 GiB allocation (available 9 -> 7 GiB on the development Mac).

## Measured limitation

After the 3 GiB allocation was freed, `available` did not recover within 5 s (7 -> 7 GiB) on a Mac that was already compressing memory: the kernel immediately reused the pages. A reclaim pass may therefore release more tiers than strictly needed before headroom is observed. This is bounded by the fixed tier list and does not cause reload churn, but it is not yet measured under a real model.

## Patch 0002: no installed-RAM tiers, live pool sizing, relief during generation

- **No fixed ceiling in live mode.** Without `--memory-ceiling-gib`, the ceiling follows live headroom only (an explicit value still caps it). The tier tables for hot-pool bytes, slots and checkpoints (and the "needs N GiB" RAM warning) are used only with `--no-live-headroom`.
- **Hot pool sized from headroom.** Before each turn `pool_limits(available, pool_bytes, reserve)` gives a quarter of what the pool could occupy (1-32 GiB), one slot per GiB (1-4), 3-4 checkpoints. Equal headroom gives equal limits on any Mac. Limits shrink at once and grow again only after a 30 s quiet period and a >=25% step, so pressure that comes and goes does not make the pool evict and refill repeatedly.
- **Relief while generating.** Every emitted token calls a tick; at most every 250 ms it reads the live level. While pressure lasts it performs one bounded release per reading in the existing order (Metal cache and SSD handles, RAM chunks, media cache, rewind checkpoints, idle LRU slots) and resets when pressure clears. The running generation's own KV/GDN state is never touched. If critical (Hard) pressure persists for three more readings after every step is spent, the turn ends with a retryable memory-pressure error instead of a silently truncated answer.
- **Tested:** the policy (`live_budget.rs`) is pure and unit tested: equal headroom, bounds, shrink-at-once/grow-after-cooldown, step order, reset, throttle, stop only on persistent Hard. 32 + 13 library tests pass and both patches apply in order to a fresh pinned checkout. **Not tested:** the wiring inside a real generation, because no Qwen4 could be run (below). The numbers (quarter of spare, 250 ms, 3 readings, 30 s) are initial values, not measurements.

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
- **Idle unload:** after `--idle-unload-secs` (default 600) without a request the worker drops the whole model (one timer armed only while idle; no polling). The next real request reloads it.

Measured on a 32 GiB Mac, Qwen4-35B-A3B-oQ3e-mtp, checkpoint read in place (not copied), isolated server, other workload idle:
- Real generation works: correct text; fully resident experts ran at about 42 tok/s (short outputs); first request 5-6 s including growing 32 to 256 slots from disk.
- Idle unload: footprint 18.1 GB to 0.58 GB after the timeout; the next request reloaded in 7.6 s (checkpoint pages were still cached by the OS).
- Contention: a competing 9 GB incompressible allocation started during a 1500-token generation. Relief ran CacheFlush, RamChunks, MediaCache, then Experts once: footprint 18.2 to 11.0 GB, the generation finished (about 32 tok/s on 128 slots), no swap growth. During the following 40 s idle the footprint stayed at 11.0 GB. The next request restored 128 to 256 slots (ttft 4.3 s, about 40 tok/s).
- A zero-filled "hog" is compressed by macOS and creates no pressure; use incompressible data for contention tests.
- `available` (free + inactive + purgeable + speculative) can read several GiB while the kernel already reports Warn, so the kernel level, not `available` alone, must drive in-generation relief; it does.

Limits, stated plainly:
- The 6.0 GiB minimum working set in the manifest is provisional: 3.5 GiB resident at the smallest tier was measured at start, but generation at 32 slots (throughput, hit rate) was **not** benchmarked.
- A deliberately creeping 15 GB allocation test was stopped by its own guard after the system reached Warn and swap rose by about 540 MB (from 0.6 to 1.1 GB). It did not reach the engine floor, so the ladder below 128 slots, `Hard` handling and the retryable stop are untested on a real model.
- Quality at reduced slots is exact up to accumulation order (grouped routing) by design, but no output-equivalence run was done on the real model.
- Slot hit rates and throughput at 32/64 slots, and concurrent tabs, are not measured.

## Not done (open)

- Benchmark at small slot counts and with several tabs; the real `Hard` path and retryable stop on a real model.
- Loading the checkpoint in place already avoids a copy; making expert pages OS-managed (mmap spike above) remains unneeded unless slot reads prove too slow.
