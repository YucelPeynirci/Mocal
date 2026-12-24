//! Bounded per-layer LRFU routed-expert slot cache backed by read-only SafeTensors `pread`.
//!
//! Never writes to disk. When `capacity == num_experts`, all experts stay resident for the
//! direct `gather_qmm` fast path. Under memory pressure, `resize(new_cap)` shrinks the slot
//! pool immediately while keeping the hottest experts warm; missing experts are read in
//! bounded batches (<= 16) via `pread` and rotated into victim slots via `slice_update`.

use crate::mlx::{Array, Dtype};
use crate::safetensors::SafetensorsStore;
use std::io;
use std::sync::Arc;

const MAX_MISS_BATCH: usize = 16;

#[derive(Clone)]
pub struct ExpertProjKeys {
    pub weight: String,
    pub scales: String,
    pub biases: String,
    pub group_size: i32,
    pub bits: i32,
}

#[derive(Clone)]
pub struct ExpertLayerSpec {
    pub num_experts: usize,
    pub gate: ExpertProjKeys,
    pub up: ExpertProjKeys,
    pub down: ExpertProjKeys,
}

struct ProjCache {
    weight: Array,
    scales: Array,
    biases: Array,
    w_shape_tail: Vec<i32>,
    s_shape_tail: Vec<i32>,
    w_dtype: Dtype,
    s_dtype: Dtype,
    w_row_bytes: usize,
    s_row_bytes: usize,
    group_size: i32,
    bits: i32,
}

impl ProjCache {
    fn alloc(store: &SafetensorsStore, keys: &ExpertProjKeys, capacity: usize) -> io::Result<Self> {
        let wm = store.meta(&keys.weight).ok_or_else(|| {
            io::Error::new(io::ErrorKind::NotFound, format!("missing {}", keys.weight))
        })?;
        let sm = store.meta(&keys.scales).ok_or_else(|| {
            io::Error::new(io::ErrorKind::NotFound, format!("missing {}", keys.scales))
        })?;
        let total = wm.shape[0] as usize;
        let w_row_bytes = wm.nbytes / total;
        let s_row_bytes = sm.nbytes / total;
        let w_shape_tail = wm.shape[1..].to_vec();
        let s_shape_tail = sm.shape[1..].to_vec();

        let mut w_shape = vec![capacity as i32];
        w_shape.extend_from_slice(&w_shape_tail);
        let mut s_shape = vec![capacity as i32];
        s_shape.extend_from_slice(&s_shape_tail);

        let (weight, scales, biases) = if capacity == total {
            (
                store.load(&keys.weight)?,
                store.load(&keys.scales)?,
                store.load(&keys.biases)?,
            )
        } else {
            let w = Array::zeros(&w_shape, wm.dtype);
            let s = Array::zeros(&s_shape, sm.dtype);
            let b = Array::zeros(&s_shape, sm.dtype);
            Array::eval_many(&[&w, &s, &b]);
            (w, s, b)
        };

        Ok(Self {
            weight,
            scales,
            biases,
            w_shape_tail,
            s_shape_tail,
            w_dtype: wm.dtype,
            s_dtype: sm.dtype,
            w_row_bytes,
            s_row_bytes,
            group_size: keys.group_size,
            bits: keys.bits,
        })
    }

    fn update_slot(&mut self, slot: usize, w_bytes: &[u8], s_bytes: &[u8], b_bytes: &[u8]) {
        self.weight.write_bytes_at(slot * self.w_row_bytes, w_bytes);
        self.scales.write_bytes_at(slot * self.s_row_bytes, s_bytes);
        self.biases.write_bytes_at(slot * self.s_row_bytes, b_bytes);
    }

    fn eval(&self) {
        Array::eval_many(&[&self.weight, &self.scales, &self.biases]);
    }

    fn bytes_per_slot(&self) -> u64 {
        (self.w_row_bytes + 2 * self.s_row_bytes) as u64
    }
}

/// Pure LRFU replacement tracker (unit-tested independently of MLX).
pub struct LrfuTable {
    capacity: usize,
    expert_to_slot: Vec<Option<usize>>,
    slot_to_expert: Vec<Option<usize>>,
    scores: Vec<f32>,
    tick: u64,
}

impl LrfuTable {
    pub fn new(num_experts: usize, capacity: usize, prefill_all: bool) -> Self {
        let mut expert_to_slot = vec![None; num_experts];
        let mut slot_to_expert = vec![None; capacity];
        let scores = vec![0.0f32; capacity];
        if prefill_all {
            for i in 0..capacity.min(num_experts) {
                expert_to_slot[i] = Some(i);
                slot_to_expert[i] = Some(i);
            }
        }
        Self {
            capacity,
            expert_to_slot,
            slot_to_expert,
            scores,
            tick: 0,
        }
    }

    pub fn capacity(&self) -> usize {
        self.capacity
    }

    pub fn lookup(&self, expert: usize) -> Option<usize> {
        self.expert_to_slot.get(expert).copied().flatten()
    }

    pub fn touch(&mut self, slot: usize) {
        self.tick += 1;
        // Exponential decay + frequency bump (LRFU)
        if self.tick % 256 == 0 {
            for s in &mut self.scores {
                *s *= 0.85;
            }
        }
        self.scores[slot] += 1.0;
    }

    /// Pick a victim slot that is not in `protected_slots`.
    pub fn pick_victim(&self, protected_slots: &[bool]) -> usize {
        // First prefer any empty slot.
        for (slot, occ) in self.slot_to_expert.iter().enumerate() {
            if occ.is_none() && !protected_slots[slot] {
                return slot;
            }
        }
        // Otherwise pick the unprotected slot with the lowest LRFU score.
        let mut best_slot = 0;
        let mut best_score = f32::INFINITY;
        for (slot, &score) in self.scores.iter().enumerate() {
            if !protected_slots[slot] && score < best_score {
                best_score = score;
                best_slot = slot;
            }
        }
        best_slot
    }

    pub fn install(&mut self, slot: usize, expert: usize) {
        if let Some(old_exp) = self.slot_to_expert[slot] {
            self.expert_to_slot[old_exp] = None;
        }
        self.slot_to_expert[slot] = Some(expert);
        self.expert_to_slot[expert] = Some(slot);
        self.scores[slot] = 1.0;
    }

    /// Return the indices of the `keep` hottest occupied slots (for shrinking).
    pub fn hottest_slots(&self, keep: usize) -> Vec<usize> {
        let mut slots: Vec<(usize, f32)> = self
            .slot_to_expert
            .iter()
            .enumerate()
            .filter_map(|(s, occ)| occ.map(|_| (s, self.scores[s])))
            .collect();
        slots.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
        slots.truncate(keep);
        slots.into_iter().map(|(s, _)| s).collect()
    }
}

pub struct LayerExpertCache {
    store: Arc<SafetensorsStore>,
    spec: ExpertLayerSpec,
    gate: ProjCache,
    up: ProjCache,
    down: ProjCache,
    lrfu: LrfuTable,
    pub hits: u64,
    pub misses: u64,
}

impl LayerExpertCache {
    pub fn new(
        store: Arc<SafetensorsStore>,
        spec: ExpertLayerSpec,
        initial_slots: usize,
    ) -> io::Result<Self> {
        let cap = initial_slots.clamp(1, spec.num_experts);
        let full = cap == spec.num_experts;
        let gate = ProjCache::alloc(&store, &spec.gate, cap)?;
        let up = ProjCache::alloc(&store, &spec.up, cap)?;
        let down = ProjCache::alloc(&store, &spec.down, cap)?;
        let lrfu = LrfuTable::new(spec.num_experts, cap, full);
        Ok(Self {
            store,
            spec,
            gate,
            up,
            down,
            lrfu,
            hits: 0,
            misses: 0,
        })
    }

    pub fn capacity(&self) -> usize {
        self.lrfu.capacity()
    }

    pub fn bytes_per_slot(&self) -> u64 {
        self.gate.bytes_per_slot() + self.up.bytes_per_slot() + self.down.bytes_per_slot()
    }

    /// Resize the slot pool (shrink immediately or grow on demand) while preserving warm slots.
    pub fn resize(&mut self, new_capacity: usize) -> io::Result<()> {
        let target = new_capacity.clamp(1, self.spec.num_experts);
        if target == self.lrfu.capacity() {
            return Ok(());
        }
        if target == self.spec.num_experts {
            // Promote to full residency.
            self.gate = ProjCache::alloc(&self.store, &self.spec.gate, target)?;
            self.up = ProjCache::alloc(&self.store, &self.spec.up, target)?;
            self.down = ProjCache::alloc(&self.store, &self.spec.down, target)?;
            self.lrfu = LrfuTable::new(self.spec.num_experts, target, true);
            return Ok(());
        }

        let keep_slots = self.lrfu.hottest_slots(target);
        let old_experts: Vec<usize> = keep_slots
            .iter()
            .filter_map(|&s| self.lrfu.slot_to_expert[s])
            .collect();

        let mut new_lrfu = LrfuTable::new(self.spec.num_experts, target, false);

        if keep_slots.is_empty() {
            self.gate = ProjCache::alloc(&self.store, &self.spec.gate, target)?;
            self.up = ProjCache::alloc(&self.store, &self.spec.up, target)?;
            self.down = ProjCache::alloc(&self.store, &self.spec.down, target)?;
            self.lrfu = new_lrfu;
            return Ok(());
        }

        let idx_i32: Vec<i32> = keep_slots.iter().map(|&s| s as i32).collect();
        let idx_arr = Array::from_i32_slice(&idx_i32, &[idx_i32.len() as i32]);

        let mut next_gate = ProjCache::alloc(&self.store, &self.spec.gate, target)?;
        let mut next_up = ProjCache::alloc(&self.store, &self.spec.up, target)?;
        let mut next_down = ProjCache::alloc(&self.store, &self.spec.down, target)?;

        let copy_kept = |old: &ProjCache, new: &mut ProjCache| {
            let kept_w = old.weight.take(&idx_arr, 0);
            let kept_s = old.scales.take(&idx_arr, 0);
            let kept_b = old.biases.take(&idx_arr, 0);
            let k = idx_i32.len() as i32;
            let mut w_start = vec![0i32];
            let mut w_stop = vec![k];
            for &d in &old.w_shape_tail {
                w_start.push(0);
                w_stop.push(d);
            }
            let mut s_start = vec![0i32];
            let mut s_stop = vec![k];
            for &d in &old.s_shape_tail {
                s_start.push(0);
                s_stop.push(d);
            }
            new.weight = new.weight.slice_update(&kept_w, &w_start, &w_stop);
            new.scales = new.scales.slice_update(&kept_s, &s_start, &s_stop);
            new.biases = new.biases.slice_update(&kept_b, &s_start, &s_stop);
            new.eval();
        };

        copy_kept(&self.gate, &mut next_gate);
        copy_kept(&self.up, &mut next_up);
        copy_kept(&self.down, &mut next_down);

        for (new_slot, exp) in old_experts.into_iter().enumerate() {
            new_lrfu.install(new_slot, exp);
        }

        self.gate = next_gate;
        self.up = next_up;
        self.down = next_down;
        self.lrfu = new_lrfu;
        Ok(())
    }

    /// Run SwitchGLU (`down(silu(gate(x)) * up(x))`) for `x: [B, S, D]` and `indices: [B, S, K]`.
    pub fn forward(&mut self, x: &Array, indices: &Array) -> io::Result<Array> {
        let cap = self.lrfu.capacity();
        if cap == self.spec.num_experts {
            return Ok(self.run_gather_qmm(x, indices));
        }

        let b = x.dim(0);
        let s = x.dim(1);
        let k = indices.dim(2);
        let raw_idx = indices.to_vec_i32();

        // If the number of unique experts needed fits inside `cap`, resolve all in one pass.
        // Otherwise (large prefill with small slot pool), process token chunks so every
        // chunk's unique experts fit inside `cap`.
        let mut unique = raw_idx.clone();
        unique.sort_unstable();
        unique.dedup();

        if unique.len() <= cap {
            let slot_idx = self.ensure_loaded_and_remap(&raw_idx, &unique)?;
            let slot_arr = Array::from_i32_slice(&slot_idx, &[b, s, k]);
            return Ok(self.run_gather_qmm(x, &slot_arr));
        }

        // Chunked prefill path for small slot pools (process 1..N tokens at a time).
        let d = x.dim(2);
        let tokens_per_chunk = (cap / (k as usize).max(1)).max(1) as i32;
        let mut chunks = Vec::new();
        let mut t = 0i32;
        while t < s {
            let t_end = (t + tokens_per_chunk).min(s);
            let x_chunk = x.slice(&[0, t, 0], &[b, t_end, d]);
            let idx_chunk = indices.slice(&[0, t, 0], &[b, t_end, k]);
            let sub_raw = idx_chunk.to_vec_i32();
            let mut sub_uniq = sub_raw.clone();
            sub_uniq.sort_unstable();
            sub_uniq.dedup();
            let slot_idx = self.ensure_loaded_and_remap(&sub_raw, &sub_uniq)?;
            let slot_arr = Array::from_i32_slice(&slot_idx, &[b, t_end - t, k]);
            chunks.push(self.run_gather_qmm(&x_chunk, &slot_arr));
            t = t_end;
        }
        let refs: Vec<&Array> = chunks.iter().collect();
        Ok(Array::concatenate(&refs, 1))
    }

    fn ensure_loaded_and_remap(&mut self, raw_idx: &[i32], unique: &[i32]) -> io::Result<Vec<i32>> {
        let cap = self.lrfu.capacity();
        let mut protected = vec![false; cap];
        let mut missing = Vec::new();

        for &exp_i32 in unique {
            let exp = exp_i32 as usize;
            if let Some(slot) = self.lrfu.lookup(exp) {
                protected[slot] = true;
                self.lrfu.touch(slot);
                self.hits += 1;
            } else {
                missing.push(exp);
                self.misses += 1;
            }
        }

        // Load missing experts in bounded batches (<= MAX_MISS_BATCH) via `pread`.
        for batch in missing.chunks(MAX_MISS_BATCH) {
            let mut loaded = Vec::with_capacity(batch.len());
            for &exp in batch {
                let mut gw = vec![0u8; self.gate.w_row_bytes];
                let mut gs = vec![0u8; self.gate.s_row_bytes];
                let mut gb = vec![0u8; self.gate.s_row_bytes];
                let mut uw = vec![0u8; self.up.w_row_bytes];
                let mut us = vec![0u8; self.up.s_row_bytes];
                let mut ub = vec![0u8; self.up.s_row_bytes];
                let mut dw = vec![0u8; self.down.w_row_bytes];
                let mut ds = vec![0u8; self.down.s_row_bytes];
                let mut db = vec![0u8; self.down.s_row_bytes];

                self.store.read_row_into(&self.spec.gate.weight, exp, &mut gw)?;
                self.store.read_row_into(&self.spec.gate.scales, exp, &mut gs)?;
                self.store.read_row_into(&self.spec.gate.biases, exp, &mut gb)?;
                self.store.read_row_into(&self.spec.up.weight, exp, &mut uw)?;
                self.store.read_row_into(&self.spec.up.scales, exp, &mut us)?;
                self.store.read_row_into(&self.spec.up.biases, exp, &mut ub)?;
                self.store.read_row_into(&self.spec.down.weight, exp, &mut dw)?;
                self.store.read_row_into(&self.spec.down.scales, exp, &mut ds)?;
                self.store.read_row_into(&self.spec.down.biases, exp, &mut db)?;

                loaded.push((exp, gw, gs, gb, uw, us, ub, dw, ds, db));
            }
            for (exp, gw, gs, gb, uw, us, ub, dw, ds, db) in loaded {
                let slot = self.lrfu.pick_victim(&protected);
                protected[slot] = true;
                self.lrfu.install(slot, exp);
                self.gate.update_slot(slot, &gw, &gs, &gb);
                self.up.update_slot(slot, &uw, &us, &ub);
                self.down.update_slot(slot, &dw, &ds, &db);
            }
        }

        let remapped = raw_idx
            .iter()
            .map(|&e| self.lrfu.lookup(e as usize).expect("expert must be resident") as i32)
            .collect();
        Ok(remapped)
    }

    fn run_gather_qmm(&self, x: &Array, slot_indices: &Array) -> Array {
        // x: [B, S, D] -> [B, S, 1, 1, D] for gather_qmm with rhs_indices: [B, S, K]
        let b = x.dim(0);
        let s = x.dim(1);
        let d = x.dim(2);
        let x5 = x.reshape(&[b, s, 1, 1, d]);

        let gate_out = Array::gather_qmm(
            &x5,
            &self.gate.weight,
            &self.gate.scales,
            Some(&self.gate.biases),
            None,
            Some(slot_indices),
            true,
            self.gate.group_size,
            self.gate.bits,
            false,
        );
        let up_out = Array::gather_qmm(
            &x5,
            &self.up.weight,
            &self.up.scales,
            Some(&self.up.biases),
            None,
            Some(slot_indices),
            true,
            self.up.group_size,
            self.up.bits,
            false,
        );
        let hidden = gate_out.silu().mul(&up_out);
        let down_out = Array::gather_qmm(
            &hidden,
            &self.down.weight,
            &self.down.scales,
            Some(&self.down.biases),
            None,
            Some(slot_indices),
            true,
            self.down.group_size,
            self.down.bits,
            false,
        );
        // [B, S, K, 1, D] -> [B, S, K, D]
        down_out.squeeze(-2)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lrfu_evicts_coldest_unprotected_slot() {
        let mut t = LrfuTable::new(256, 4, false);
        let mut prot = vec![false; 4];
        for i in 0..4 {
            let s = t.pick_victim(&prot);
            t.install(s, i * 10);
            prot[s] = true;
        }
        // Warm up slots 0, 2, 3; leave slot 1 cold
        t.touch(0);
        t.touch(0);
        t.touch(2);
        t.touch(3);
        let none_prot = vec![false; 4];
        let victim = t.pick_victim(&none_prot);
        assert_eq!(victim, 1);
        t.install(victim, 99);
        assert_eq!(t.lookup(10), None);
        assert_eq!(t.lookup(99), Some(1));
    }

    #[test]
    fn lrfu_hottest_slots_preserves_frequent_experts() {
        let mut t = LrfuTable::new(16, 4, true);
        t.touch(2);
        t.touch(2);
        t.touch(0);
        let top2 = t.hottest_slots(2);
        assert_eq!(top2.len(), 2);
        assert!(top2.contains(&2));
        assert!(top2.contains(&0));
    }
}
