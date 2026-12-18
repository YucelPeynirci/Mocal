#!/bin/sh
# Build the pinned, minimal Oxil server with Mocal patches.
# Developer-only; end users receive the prebuilt binary.
# Usage: scripts/build-oxil.sh <empty-work-dir>
set -eu
PIN=d34a8c4ea5591e667163952da41b6056cf6f939f
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${1:?usage: build-oxil.sh <empty-work-dir>}
[ -z "$(ls -A "$WORK" 2>/dev/null)" ] || { echo "work dir must be empty" >&2; exit 1; }
git clone --quiet https://github.com/zach0028/oxil.git "$WORK/src"
git -C "$WORK/src" checkout --quiet "$PIN"
for p in "$ROOT"/patches/oxil/*.patch; do git -C "$WORK/src" apply "$p"; done
# Needs MLX headers/libs at $MLX_DIR (developer machines only; the app bundles libmlx). Build MLX with
# scripts/build-mlx.sh and run this with MACOSX_DEPLOYMENT_TARGET=14.0 so the engine targets macOS 14.
(cd "$WORK/src" && cargo build --release --locked -p oxil-server)
echo "$WORK/src/target/release/oxil-server"
