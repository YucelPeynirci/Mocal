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

## Not done (open)

- Progressive expert offload and on-demand restore (above).
- No Qwen4 inference was run: the available checkpoint is about 29 GB on a 32 GB Mac that is already serving another workload and compressing memory, so a second instance would have disturbed that workload. Measuring the relief steps, throughput, and recovery under real CPU/GPU contention is open.
