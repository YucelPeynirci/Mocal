#!/bin/sh
# Release step: pin the archive URL and SHA-256 into a copy of install.sh.
# Usage: scripts/make-release-installer.sh <Mocal.zip> <https-url-of-that-zip> <out-install.sh>
# Upload the output next to the zip as the release asset named install.sh.
set -eu
ZIP=${1:?zip}; URL=${2:?https url of the zip}; OUT=${3:?output path}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
case "$URL" in https://?*/Mocal.zip) ;; *) echo "URL must be https and end in /Mocal.zip" >&2; exit 1 ;; esac
case "$URL" in *[!A-Za-z0-9._~:/%+-]*) echo "URL has unsupported characters" >&2; exit 1 ;; esac
SHA=$(shasum -a 256 "$ZIP" | awk '{print $1}')
sed -e "s|^DEFAULT_URL=.*|DEFAULT_URL=\"$URL\"|" -e "s|^DEFAULT_SHA256=.*|DEFAULT_SHA256=\"$SHA\"|" "$ROOT/install.sh" > "$OUT"
grep -q "^DEFAULT_SHA256=\"$SHA\"" "$OUT" && grep -q "^DEFAULT_URL=\"$URL\"" "$OUT"
sh -n "$OUT"
echo "$OUT pinned to $SHA"
