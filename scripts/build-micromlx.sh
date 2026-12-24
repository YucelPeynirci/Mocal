#!/bin/sh
# Build the in-repo microMLX Rust inference engine against the macOS 14.0 MLX prefix.
# Usage: MLX_DIR=/path/to/mlx-install scripts/build-micromlx.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ -z "${MLX_DIR:-}" ]; then
  echo "MLX_DIR must point to the MLX install prefix from scripts/build-mlx.sh" >&2
  exit 1
fi
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export MICROMLX_PORTABLE_RPATH=1
CARGO_HOME_DIR="${CARGO_HOME:-$HOME/.cargo}"
RUSTC_SYSROOT=$(rustc --print sysroot)
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$ROOT=/src --remap-path-prefix=$CARGO_HOME_DIR=/cargo --remap-path-prefix=$RUSTC_SYSROOT=/rustc"
cargo build --release --locked --manifest-path "$ROOT/micromlx/Cargo.toml"
echo "$ROOT/micromlx/target/release/micromlx"
