//! Read-only sharded SafeTensors store using `pread` (zero disk copies, thread-safe).

use crate::mlx::{Array, Dtype};
use serde::Deserialize;
use std::collections::HashMap;
use std::fs::File;
use std::io;
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;

#[derive(Debug, Clone)]
pub struct TensorMeta {
    pub shard_idx: usize,
    pub dtype: Dtype,
    pub shape: Vec<i32>,
    /// Absolute byte offset of tensor data within the shard file.
    pub file_offset: u64,
    pub nbytes: usize,
}

#[derive(Deserialize)]
struct IndexJson {
    weight_map: HashMap<String, String>,
}

#[derive(Deserialize)]
struct RawEntry {
    dtype: String,
    shape: Vec<usize>,
    data_offsets: [u64; 2],
}

pub struct SafetensorsStore {
    shards: Vec<Arc<File>>,
    shard_paths: Vec<PathBuf>,
    tensors: HashMap<String, TensorMeta>,
}

impl SafetensorsStore {
    pub fn open(model_dir: &Path) -> io::Result<Self> {
        let index_path = model_dir.join("model.safetensors.index.json");
        let shard_names: Vec<String> = if index_path.exists() {
            let text = std::fs::read_to_string(&index_path)?;
            let idx: IndexJson = serde_json::from_str(&text)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
            let mut names: Vec<String> = idx.weight_map.into_values().collect();
            names.sort();
            names.dedup();
            names
        } else {
            vec!["model.safetensors".to_string()]
        };

        let mut shards = Vec::with_capacity(shard_names.len());
        let mut shard_paths = Vec::with_capacity(shard_names.len());
        let mut tensors = HashMap::new();

        for (shard_idx, name) in shard_names.iter().enumerate() {
            let path = model_dir.join(name);
            let file = File::open(&path)?;
            let mut len_buf = [0u8; 8];
            file.read_exact_at(&mut len_buf, 0)?;
            let header_len = u64::from_le_bytes(len_buf) as usize;
            let mut header_buf = vec![0u8; header_len];
            file.read_exact_at(&mut header_buf, 8)?;
            let data_base = 8 + header_len as u64;

            let raw: HashMap<String, serde_json::Value> = serde_json::from_slice(&header_buf)
                .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;

            for (key, val) in raw {
                if key == "__metadata__" {
                    continue;
                }
                let entry: RawEntry = serde_json::from_value(val)
                    .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
                let dtype = Dtype::from_safetensors(&entry.dtype).ok_or_else(|| {
                    io::Error::new(
                        io::ErrorKind::InvalidData,
                        format!("unsupported dtype {} for {key}", entry.dtype),
                    )
                })?;
                let start = entry.data_offsets[0];
                let end = entry.data_offsets[1];
                let shape: Vec<i32> = entry.shape.into_iter().map(|d| d as i32).collect();
                tensors.insert(
                    key,
                    TensorMeta {
                        shard_idx,
                        dtype,
                        shape,
                        file_offset: data_base + start,
                        nbytes: (end - start) as usize,
                    },
                );
            }

            shards.push(Arc::new(file));
            shard_paths.push(path);
        }

        Ok(Self {
            shards,
            shard_paths,
            tensors,
        })
    }

    pub fn contains(&self, name: &str) -> bool {
        self.tensors.contains_key(name)
    }

    pub fn meta(&self, name: &str) -> Option<&TensorMeta> {
        self.tensors.get(name)
    }

    pub fn keys(&self) -> impl Iterator<Item = &String> {
        self.tensors.keys()
    }

    pub fn shard_count(&self) -> usize {
        self.shard_paths.len()
    }

    /// Load a full tensor into an MLX array via `pread`.
    pub fn load(&self, name: &str) -> io::Result<Array> {
        let meta = self.tensors.get(name).ok_or_else(|| {
            io::Error::new(io::ErrorKind::NotFound, format!("missing tensor: {name}"))
        })?;
        let mut buf = vec![0u8; meta.nbytes];
        self.shards[meta.shard_idx].read_exact_at(&mut buf, meta.file_offset)?;
        Ok(Array::from_bytes(&buf, &meta.shape, meta.dtype))
    }

    /// Read a contiguous range of rows along axis 0 (`row_start..row_start + row_count`)
    /// directly via `pread` without touching the rest of the tensor.
    pub fn read_rows_bytes(&self, name: &str, row_start: usize, row_count: usize) -> io::Result<Vec<u8>> {
        let meta = self.tensors.get(name).ok_or_else(|| {
            io::Error::new(io::ErrorKind::NotFound, format!("missing tensor: {name}"))
        })?;
        assert!(!meta.shape.is_empty(), "scalar tensor {name}");
        let total_rows = meta.shape[0] as usize;
        assert!(row_start + row_count <= total_rows, "row OOB in {name}");
        let row_bytes = meta.nbytes / total_rows;
        let offset = meta.file_offset + (row_start * row_bytes) as u64;
        let mut buf = vec![0u8; row_count * row_bytes];
        self.shards[meta.shard_idx].read_exact_at(&mut buf, offset)?;
        Ok(buf)
    }

    /// Read a single row along axis 0 into a pre-allocated buffer via `pread`.
    pub fn read_row_into(&self, name: &str, row: usize, dst: &mut [u8]) -> io::Result<()> {
        let meta = self.tensors.get(name).ok_or_else(|| {
            io::Error::new(io::ErrorKind::NotFound, format!("missing tensor: {name}"))
        })?;
        let total_rows = meta.shape[0] as usize;
        let row_bytes = meta.nbytes / total_rows;
        debug_assert_eq!(dst.len(), row_bytes);
        let offset = meta.file_offset + (row * row_bytes) as u64;
        self.shards[meta.shard_idx].read_exact_at(dst, offset)
    }
}
