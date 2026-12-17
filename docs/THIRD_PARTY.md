# Third-party components

| Component | License | Source |
| --- | --- | --- |
| SimpleMacAI | GPL-3.0-only | this repository |
| ZeroStack (patched, see `patches/zerostack`) | GPL-3.0-only | https://github.com/gi-dellav/zerostack at the commit pinned in `scripts/build-zerostack.sh` |
| Oxil (patched, see `patches/oxil`) | Apache-2.0 | https://github.com/zach0028/oxil at the commit pinned in `scripts/build-oxil.sh` |
| MLX (`libmlx`, `libjaccl`, `mlx.metallib`) | MIT | https://github.com/ml-explore/mlx |
| Qwen4-35B-A3B and listed quantizations (downloaded at setup, not bundled) | Apache-2.0 per model cards | see `docs/UPSTREAM.md` |

Corresponding source for the GPL components is the pinned upstream commit plus the patches in this repository. Rust crate dependencies of the bundled binaries keep their own licenses; the full list is produced from `Cargo.lock` at release time (`cargo license`) and must be reviewed before publishing (open item in TODO.md).
