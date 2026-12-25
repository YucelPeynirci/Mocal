#!/bin/sh
# Build the pinned microMLX Rust inference engine against the macOS 14.0 MLX prefix.
# Developer-only; end users receive the prebuilt binary.
# Usage: MLX_DIR=/path/to/mlx-install scripts/build-micromlx.sh <empty-work-dir>
#   or:  MLX_DIR=/path/to/mlx-install MICROMLX_SRC=/path/to/microMLX scripts/build-micromlx.sh
set -eu
PIN=a558269c9aef102531fb4bbab260be31cbcd5094
REPO=https://github.com/YucelPeynirci/microMLX.git
if [ -z "${MLX_DIR:-}" ]; then
  echo "MLX_DIR must point to the MLX install prefix from scripts/build-mlx.sh" >&2
  exit 1
fi
if [ -n "${MICROMLX_SRC:-}" ]; then
  SRC=$(cd "$MICROMLX_SRC" && pwd)
else
  WORK=${1:?usage: MLX_DIR=/path/to/mlx-install build-micromlx.sh <empty-work-dir>}
  [ -z "$(ls -A "$WORK" 2>/dev/null)" ] || { echo "work dir must be empty" >&2; exit 1; }
  git clone --quiet "$REPO" "$WORK/src"
  git -C "$WORK/src" checkout --quiet "$PIN"
  SRC=$(cd "$WORK/src" && pwd)
fi
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export MICROMLX_PORTABLE_RPATH=1
CARGO_HOME_DIR="${CARGO_HOME:-$HOME/.cargo}"
RUSTC_SYSROOT=$(rustc --print sysroot)
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$SRC=/src --remap-path-prefix=$CARGO_HOME_DIR=/cargo --remap-path-prefix=$RUSTC_SYSROOT=/rustc --remap-path-prefix=$HOME=/home"
cargo build --release --locked --manifest-path "$SRC/Cargo.toml"
echo "$SRC/target/release/micromlx"
