#!/bin/sh
# Build the pinned, minimal Oxil server with Mocal patches.
# Developer-only; end users receive the prebuilt binary.
# Usage: scripts/build-oxil.sh <empty-work-dir>
set -eu
PIN=b922bbdbd940e6fa19aac2b70430e2900ade09ac
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${1:?usage: build-oxil.sh <empty-work-dir>}
[ -z "$(ls -A "$WORK" 2>/dev/null)" ] || { echo "work dir must be empty" >&2; exit 1; }
git clone --quiet https://github.com/zach0028/oxil.git "$WORK/src"
git -C "$WORK/src" checkout --quiet "$PIN"
for p in "$ROOT"/patches/oxil/*.patch; do [ -f "$p" ] && git -C "$WORK/src" apply "$p"; done
# Needs MLX headers/libs at $MLX_DIR (developer machines only; the app bundles libmlx). Build MLX with
# scripts/build-mlx.sh and run this with MACOSX_DEPLOYMENT_TARGET=14.0 so the engine targets macOS 14.
# Keep the build machine's paths out of the binary (panic locations).
export CARGO_PROFILE_RELEASE_STRIP=none
export RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo --remap-path-prefix=$WORK=/build --remap-path-prefix=$HOME=/home"
(cd "$WORK/src" && cargo build --release --locked -p oxil-server)
echo "$WORK/src/target/release/oxil-server"
