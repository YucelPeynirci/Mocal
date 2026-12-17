#!/bin/sh
# Assemble SimpleMacAI.app from already-built components (developer/release machine only).
# Usage: scripts/package-app.sh <out-dir> <zerostack-bin> <oxil-server-bin> <mlx-lib-dir>
# SIGN_IDENTITY: codesigning identity (default "-" = ad-hoc). Release builds need a
# Developer ID identity plus notarization (see docs/RELEASE.md); this script does not notarize.
set -eu
OUT=${1:?out dir}; ZS=${2:?zerostack}; OX=${3:?oxil-server}; MLX=${4:?mlx lib dir}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ID=${SIGN_IDENTITY:--}
# Hardened runtime (library validation) needs one Team ID across all binaries, i.e. a real identity.
[ "$ID" = "-" ] && OPTS="" || OPTS="--options runtime"
APP="$OUT/SimpleMacAI.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/mlx" "$APP/Contents/Resources/licenses"
(cd "$ROOT/app" && swift build -c release)
cp "$ROOT/app/.build/release/SimpleMacAI" "$APP/Contents/MacOS/"
cp "$ZS" "$APP/Contents/Helpers/zerostack"
cp "$OX" "$APP/Contents/Helpers/oxil-server"
cp "$MLX/libmlx.dylib" "$MLX/libjaccl.dylib" "$MLX/mlx.metallib" "$APP/Contents/Resources/mlx/"
chmod u+w "$APP"/Contents/Resources/mlx/* "$APP"/Contents/Helpers/*
# Make the bundle self-contained: no Homebrew path may remain.
OLD=$(otool -L "$APP/Contents/Helpers/oxil-server" | awk '/libmlx.dylib/{print $1}')
install_name_tool -change "$OLD" "@loader_path/../Resources/mlx/libmlx.dylib" "$APP/Contents/Helpers/oxil-server"
install_name_tool -id "@rpath/libmlx.dylib" "$APP/Contents/Resources/mlx/libmlx.dylib"
install_name_tool -id "@rpath/libjaccl.dylib" "$APP/Contents/Resources/mlx/libjaccl.dylib"
install_name_tool -add_rpath "@loader_path" "$APP/Contents/Resources/mlx/libmlx.dylib" 2>/dev/null || true
for f in "$APP"/Contents/Helpers/oxil-server "$APP"/Contents/Resources/mlx/*.dylib; do
  if otool -L "$f" | grep -q /opt/homebrew; then echo "unbundled dependency in $f" >&2; exit 1; fi
done
cp "$ROOT/release/model-manifest.json" "$APP/Contents/Resources/manifest.json"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/licenses/SimpleMacAI-GPL-3.0.txt"
cp "$ROOT/docs/THIRD_PARTY.md" "$APP/Contents/Resources/licenses/THIRD_PARTY.md"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.simplemacai.app</string>
<key>CFBundleName</key><string>SimpleMacAI</string>
<key>CFBundleExecutable</key><string>SimpleMacAI</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
for f in "$APP"/Contents/Resources/mlx/*.dylib "$APP"/Contents/Helpers/*; do codesign --force $OPTS --sign "$ID" "$f"; done
codesign --force $OPTS --sign "$ID" "$APP"
codesign --verify --deep --strict "$APP"
(cd "$OUT" && ditto -c -k --keepParent SimpleMacAI.app SimpleMacAI.zip && shasum -a 256 SimpleMacAI.zip > SimpleMacAI.zip.sha256)
echo "$OUT/SimpleMacAI.zip"
