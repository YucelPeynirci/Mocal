#!/bin/sh
# Build the pinned microMLX Rust inference engine against the macOS 14.0 MLX prefix.
# Developer-only; end users receive the prebuilt binary.
# Usage: MLX_DIR=/path/to/mlx-install scripts/build-micromlx.sh <empty-work-dir>
#   or:  MLX_DIR=/path/to/mlx-install MICROMLX_SRC=/path/to/microMLX scripts/build-micromlx.sh
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PIN=555783dd21770f31be40804e45d1e4419a815345
REPO=https://github.com/YucelPeynirci/microMLX.git
if [ -z "${MLX_DIR:-}" ]; then
  echo "MLX_DIR must point to the MLX install prefix from scripts/build-mlx.sh" >&2
  exit 1
fi
if [ -n "${MICROMLX_SRC:-}" ]; then
  # Patch an isolated copy, leaving the developer's checkout untouched.
  WORK=$(mktemp -d)
  SRC="$WORK/src"
  mkdir "$SRC"
  cp -R "$MICROMLX_SRC"/Cargo.toml "$MICROMLX_SRC"/Cargo.lock "$MICROMLX_SRC"/build.rs "$MICROMLX_SRC"/src "$MICROMLX_SRC"/csrc "$MICROMLX_SRC"/README.md "$MICROMLX_SRC"/LICENSE "$SRC/"
else
  WORK=${1:?usage: MLX_DIR=/path/to/mlx-install build-micromlx.sh <empty-work-dir>}
  [ -z "$(ls -A "$WORK" 2>/dev/null)" ] || { echo "work dir must be empty" >&2; exit 1; }
  git clone --quiet "$REPO" "$WORK/src"
  git -C "$WORK/src" checkout --quiet "$PIN"
  SRC=$(cd "$WORK/src" && pwd)
fi
for patch in "$ROOT"/patches/micromlx/*.patch; do patch -s -d "$SRC" -p1 < "$patch"; done
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export MICROMLX_PORTABLE_RPATH=1
CARGO_HOME_DIR="${CARGO_HOME:-$HOME/.cargo}"
RUSTC_SYSROOT=$(rustc --print sysroot)
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$SRC=/src --remap-path-prefix=$CARGO_HOME_DIR=/cargo --remap-path-prefix=$RUSTC_SYSROOT=/rustc --remap-path-prefix=$HOME=/home"
cargo build --release --locked --manifest-path "$SRC/Cargo.toml"
echo "${CARGO_TARGET_DIR:-$SRC/target}/release/micromlx"
