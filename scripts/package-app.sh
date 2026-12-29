#!/bin/sh
# Assemble Mocal.app from already-built components (developer/release machine only).
# Usage: scripts/package-app.sh <out-dir> <zerostack-bin> <micromlx-bin> <mlx-lib-dir> <RUST_NOTICES.txt>
# <mlx-lib-dir> comes from scripts/build-mlx.sh (macOS 14.0 deployment target, no JACCL; mlx_nax.metallib
# holds the Neural Accelerator kernels, loaded only on macOS 26.2+ with a supporting GPU).
# (make the notices with scripts/collect-notices.py)
# SIGN_IDENTITY: codesigning identity (default "-" = ad-hoc). Release builds need a
# Developer ID identity plus notarization (see docs/RELEASE.md); this script does not notarize.
set -eu
OUT=${1:?out dir}; ZS=${2:?zerostack}; MMLX=${3:?micromlx}; MLX=${4:?mlx lib dir}; NOTICES=${5:?RUST_NOTICES.txt}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ID=${SIGN_IDENTITY:--}
# Hardened runtime (library validation) needs one Team ID across all binaries, i.e. a real identity.
[ "$ID" = "-" ] && OPTS="" || OPTS="--options runtime"
APP="$OUT/Mocal.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/mlx" "$APP/Contents/Resources/licenses"
(cd "$ROOT/app" && swift build -c release)
cp "$ROOT/app/.build/release/Mocal" "$APP/Contents/MacOS/"
cp "$ROOT/app/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Only the raw public key belongs in the signed bundle. Never package a signing secret.
# Without it the installed app could never update itself.
KEY=${MOCAL_UPDATE_PUBLIC_KEY:-$ROOT/release/update.pub}
[ "$(wc -c < "$KEY")" -eq 32 ] || { echo "Expected a 32-byte Ed25519 public key" >&2; exit 1; }
cp "$KEY" "$APP/Contents/Resources/update.pub"
cp "$ZS" "$APP/Contents/Helpers/zerostack"
cp "$MMLX" "$APP/Contents/Helpers/micromlx"
cp "$MLX/libmlx.dylib" "$MLX/mlx.metallib" "$MLX/mlx_nax.metallib" "$APP/Contents/Resources/mlx/"
chmod u+w "$APP"/Contents/Resources/mlx/* "$APP"/Contents/Helpers/*
# Make the bundle self-contained: no Homebrew or build-machine path may remain.
OLD=$(otool -L "$APP/Contents/Helpers/micromlx" | awk '/libmlx.dylib/{print $1}')
install_name_tool -change "$OLD" "@loader_path/../Resources/mlx/libmlx.dylib" "$APP/Contents/Helpers/micromlx"
install_name_tool -id "@rpath/libmlx.dylib" "$APP/Contents/Resources/mlx/libmlx.dylib"
for f in "$APP"/Contents/MacOS/* "$APP"/Contents/Helpers/* "$APP"/Contents/Resources/mlx/*.dylib; do
  otool -l "$f" | awk '/cmd LC_RPATH/ {r=1;next} r && / path / {sub(/^.*path /,""); sub(/ \(offset.*$/,""); print; r=0}' |
    while IFS= read -r rpath; do
      case "$rpath" in
        /usr/lib/swift|/usr/lib/*|/System/Library/*) ;;
        /*|@loader_path/../lib) install_name_tool -delete_rpath "$rpath" "$f" ;;
      esac
    done
done
MLX_IMAGE="$APP/Contents/Resources/mlx/libmlx.dylib"
if ! otool -l "$MLX_IMAGE" | awk '/path @loader_path \(offset/ {found=1} END {exit !found}'; then
  install_name_tool -add_rpath "@loader_path" "$MLX_IMAGE"
fi
# An ad-hoc local build reports the actual minimum of its dependencies. A
# distribution build must satisfy the project's macOS 14 deployment target.
if [ "$ID" = "-" ]; then
  MINIMUM=$(python3 "$ROOT/scripts/audit-app.py" "$APP" --local)
else
  MINIMUM=$(python3 "$ROOT/scripts/audit-app.py" "$APP")
fi
cp "$ROOT/release/model-manifest.json" "$APP/Contents/Resources/manifest.json"
cp "$ROOT/LICENSE" "$APP/Contents/Resources/licenses/Mocal-MIT.txt"
cp "$ROOT/patches/zerostack/LICENSE" "$APP/Contents/Resources/licenses/ZeroStack-GPL-3.0.txt"
cp "$ROOT/docs/THIRD_PARTY.md" "$APP/Contents/Resources/licenses/THIRD_PARTY.md"
cp "$ROOT/docs/dependency-licenses.tsv" "$ROOT/docs/SOURCE.md" "$ROOT"/docs/licenses/* "$NOTICES" "$APP/Contents/Resources/licenses/"
cp "$MLX/../LICENSE" "$APP/Contents/Resources/licenses/MLX-MIT.txt"
cp "$MLX/../include/metal_cpp/LICENSE.txt" "$APP/Contents/Resources/licenses/metal-cpp-Apache-2.0.txt"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string></array>
<key>CFBundleIdentifier</key><string>org.mocal.app</string>
<key>CFBundleName</key><string>Mocal</string>
<key>CFBundleExecutable</key><string>Mocal</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${APP_VERSION:-0.0.2}</string>
<key>CFBundleVersion</key><string>${APP_BUILD:-2}</string>
<key>LSMinimumSystemVersion</key><string>$MINIMUM</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>Folder</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.folder</string></array>
</dict></array>
</dict></plist>
PLIST
# Remove Mach-O debug records that carry build machine paths before signing.
for f in "$APP"/Contents/MacOS/* "$APP"/Contents/Helpers/*; do
  /usr/bin/strip -S "$f"
done
for f in "$APP"/Contents/Resources/mlx/*.dylib "$APP"/Contents/Helpers/*; do codesign --force $OPTS --sign "$ID" "$f"; done
codesign --force $OPTS --sign "$ID" "$APP"
codesign --verify --deep --strict "$APP"
(cd "$OUT" && ditto -c -k --keepParent Mocal.app Mocal.zip && shasum -a 256 Mocal.zip > Mocal.zip.sha256)
echo "$OUT/Mocal.zip"
