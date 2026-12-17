#!/bin/sh
# SimpleMacAI installer: one command, normal user account, no sudo.
#   curl -fsSL <release-url>/install.sh | sh
# Installs ~/Applications/SimpleMacAI.app. Model setup happens inside the app.
# Environment (optional): SIMPLEMACAI_BASE_URL  directory URL holding SimpleMacAI.zip and
#                                              SimpleMacAI.zip.sha256 (default: latest release)
#                         SIMPLEMACAI_DEST      install directory (default: ~/Applications)
set -eu
BASE=${SIMPLEMACAI_BASE_URL:-https://github.com/simplemacai/simplemacai/releases/latest/download}
DEST=${SIMPLEMACAI_DEST:-$HOME/Applications}

[ "$(id -u)" -ne 0 ] || { echo "Run as a normal user, not root." >&2; exit 1; }
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || { echo "SimpleMacAI needs an Apple Silicon Mac." >&2; exit 1; }
MAJOR=$(sw_vers -productVersion | cut -d. -f1)
[ "$MAJOR" -ge 14 ] || { echo "macOS 14 or newer is required." >&2; exit 1; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/simplemacai.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

echo "Downloading SimpleMacAI…"
curl -fsSL --proto '=https,file,http' -o "$TMP/SimpleMacAI.zip" "$BASE/SimpleMacAI.zip"
curl -fsSL --proto '=https,file,http' -o "$TMP/SimpleMacAI.zip.sha256" "$BASE/SimpleMacAI.zip.sha256"
EXPECTED=$(awk '{print $1}' "$TMP/SimpleMacAI.zip.sha256")
ACTUAL=$(shasum -a 256 "$TMP/SimpleMacAI.zip" | awk '{print $1}')
[ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] || { echo "Checksum mismatch; nothing was installed." >&2; exit 1; }

mkdir -p "$DEST"
ditto -x -k "$TMP/SimpleMacAI.zip" "$TMP/out"
codesign --verify --deep --strict "$TMP/out/SimpleMacAI.app" || { echo "Signature check failed; nothing was installed." >&2; exit 1; }
# Replace atomically so a repeated install never leaves a half-written app.
rm -rf "$DEST/.SimpleMacAI.new"
mv "$TMP/out/SimpleMacAI.app" "$DEST/.SimpleMacAI.new"
rm -rf "$DEST/SimpleMacAI.app"
mv "$DEST/.SimpleMacAI.new" "$DEST/SimpleMacAI.app"
echo "Installed $DEST/SimpleMacAI.app"
[ -n "${SIMPLEMACAI_NO_LAUNCH:-}" ] || open "$DEST/SimpleMacAI.app"
