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

## Not done (open)

- Release is evaluated at admission, between turns and on explicit reclaim commands, not inside a single long generation.
- Progressive expert offload and on-demand expert restore for the MoE layers do not exist upstream and are not implemented: weights are loaded as whole MLX arrays and only the PLE table can be memory-mapped. This needs a loader change and a real model to validate.
- No Qwen4 inference was run: the available checkpoint is about 29 GB on a 32 GB Mac that is already serving another workload and compressing memory, so a second instance would have disturbed that workload.
