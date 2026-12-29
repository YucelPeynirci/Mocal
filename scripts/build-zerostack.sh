#!/bin/sh
# Build the pinned, minimal ZeroStack (ACP only) with Mocal patches.
# Developer-only; end users receive the prebuilt binary.
# Usage: scripts/build-zerostack.sh <empty-work-dir>
set -eu
PIN=fe51d38966ed1186e8239ffc4f892da8c1305bf1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${1:?usage: build-zerostack.sh <empty-work-dir>}
[ -z "$(ls -A "$WORK" 2>/dev/null)" ] || { echo "work dir must be empty" >&2; exit 1; }
git clone --quiet https://github.com/gi-dellav/zerostack.git "$WORK/src"
git -C "$WORK/src" checkout --quiet "$PIN"
for p in "$ROOT"/patches/zerostack/*.patch; do git -C "$WORK/src" apply "$p"; done
# Keep the build machine's paths out of the binary (panic locations).
export CARGO_PROFILE_RELEASE_STRIP=none
export RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo --remap-path-prefix=$WORK=/build --remap-path-prefix=$HOME=/home"
(cd "$WORK/src" && cargo build --release --locked --no-default-features --features acp,mcp,multimodal)
echo "${CARGO_TARGET_DIR:-$WORK/src/target}/release/zerostack"
