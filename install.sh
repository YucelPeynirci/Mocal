#!/bin/sh
# This script uses only tools shipped with macOS. Obtain the SHA-256 digest
# from a trusted source before installing a remote archive.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

# Empty in the repository. scripts/make-release-installer.sh writes the pinned
# release archive URL and its SHA-256 here, so the published installer needs no arguments.
DEFAULT_URL=""
DEFAULT_SHA256=""

die() { echo "Mocal: $*" >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || die "Run as a standard user, without sudo."
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die "Apple Silicon is required."
# The package's own minimum macOS version is checked below, before anything is replaced.
if [ "$#" -eq 0 ] && [ -n "$DEFAULT_URL" ] && [ -n "$DEFAULT_SHA256" ]; then set -- "$DEFAULT_URL" "$DEFAULT_SHA256"; fi
[ "$#" -eq 2 ] || die "Usage: sh install.sh https://archive/Mocal.zip EXPECTED_SHA256"

MODE=release
case "${HOME:-}" in /*) ;; *) die "A user home directory is required." ;; esac
DEST="$HOME/Applications"
BIN="$HOME/.local/bin"
if [ "$1" = --local-test ]; then
    MODE=fixture
    case "$2" in /*) BASE=$2 ;; *) die "Use an absolute fixture archive directory." ;; esac
    DEST="$DEST/Mocal Test"
    BIN="$DEST/bin"
else
    case "$1" in https://?*) URL=$1 ;; *) die "The release URL must use HTTPS." ;; esac
    EXPECTED=$2
fi

[ ! -L "$HOME/Applications" ] || die "Applications must be a directory in your home folder."
APP="$DEST/Mocal.app"
BACKUP="$DEST/.Mocal.previous"
LOCK="$DEST/.Mocal.install-lock"
[ ! -L "$DEST" ] || die "Applications must be a directory in your home folder."
mkdir -p "$DEST"
[ -O "$DEST" ] || die "Applications must be owned by your account."
ln -s "$$" "$LOCK" 2>/dev/null || die "Another install holds $LOCK. See the release recovery instructions if it was interrupted."
STAGE=
cleanup() {
    result=$?
    trap - EXIT HUP INT TERM
    if [ ! -e "$APP" ] && [ ! -L "$APP" ] && [ -d "$BACKUP" ] && [ ! -L "$BACKUP" ]; then
        mv "$BACKUP" "$APP" || result=1
    fi
    if [ -n "$STAGE" ]; then rm -rf "$STAGE"; fi
    rm -f "$LOCK"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
[ ! -L "$APP" ] && [ ! -L "$BACKUP" ] || die "Refusing an app or backup symlink."
if [ -e "$BACKUP" ]; then
    [ -d "$BACKUP" ] && [ ! -e "$APP" ] || die "A previous version is still at $BACKUP. Inspect it before installing."
    mv "$BACKUP" "$APP"
fi
[ ! -e "$APP" ] || [ -d "$APP" ] || die "The install destination is occupied."
STAGE=$(mktemp -d "$DEST/.Mocal.stage.XXXXXXXX")
ZIP="$STAGE/Mocal.zip"
CHECKSUM="$STAGE/Mocal.zip.sha256"

if [ "$MODE" = release ]; then
    echo "Downloading Mocal…"
    curl -q --fail --silent --show-error --location --proto '=https' --tlsv1.2 --proto-redir '=https' \
        --output "$ZIP" "$URL"
else
    cp "$BASE/Mocal.zip.sha256" "$CHECKSUM"
    cp "$BASE/Mocal.zip" "$ZIP"
    EXPECTED=$(awk 'NR == 1 { print $1 }' "$CHECKSUM")
fi
case "$EXPECTED" in *[!0-9a-f]*) die "Invalid release checksum." ;; esac
[ "${#EXPECTED}" -eq 64 ] || die "Invalid release checksum."
ACTUAL=$(shasum -a 256 "$ZIP" | awk '{print $1}')
[ "$EXPECTED" = "$ACTUAL" ] || die "Checksum mismatch."

# zipinfo uses the central directory's uncompressed byte count. The extract
# must fit alongside the archive and the current app on the same volume.
BYTES=$(LC_ALL=C zipinfo -t "$ZIP" | awk '/uncompressed/ {for (i=2;i<=NF;i++) if ($i == "bytes" && $(i+1) ~ /^uncompressed/) { print $(i-1); exit }}')
case "$BYTES" in ''|*[!0-9]*) die "Invalid release archive." ;; esac
AVAILABLE_KIB=$(df -Pk "$DEST" | awk 'END {print $4}')
awk -v need="$BYTES" -v free="$AVAILABLE_KIB" 'BEGIN { exit !(need > 0 && free * 1024 >= need) }' \
    || die "There is not enough disk space to unpack Mocal."

ditto -x -k "$ZIP" "$STAGE/unpacked"
NEW="$STAGE/unpacked/Mocal.app"
[ -d "$NEW" ] && [ ! -L "$NEW" ] || die "Release archive is missing Mocal.app."
codesign --verify --deep --strict "$NEW" || die "Signature verification failed."
for bundle in "$NEW" "$APP"; do
    if [ -d "$bundle" ]; then
        identifier=$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")
        [ "$identifier" = org.mocal.app ] || die "Unexpected application at $bundle."
    fi
done
REQUIRED=$(plutil -extract LSMinimumSystemVersion raw "$NEW/Contents/Info.plist")
INSTALLED=$(sw_vers -productVersion)
awk -v have="$INSTALLED" -v need="$REQUIRED" 'BEGIN {
    if (need !~ /^[0-9]+(\.[0-9]+){0,2}$/) exit 1
    split(have, h, "."); split(need, n, ".")
    for (i=1; i<=3; i++) {
        if (h[i]+0 > n[i]+0) exit 0
        if (h[i]+0 < n[i]+0) exit 1
    }
}' || die "The package requires macOS $REQUIRED."
# Gatekeeper only assesses files that carry com.apple.quarantine, which browsers and
# other quarantine-aware apps add and curl does not. This installer never adds or
# removes that attribute. If the archive or the app does carry it, macOS would apply
# Gatekeeper, so require a Developer ID notarized build instead of installing something
# the system would reject. Otherwise the ad-hoc signature (valid, but unnotarized) is
# what the app has: it is open source and the SHA-256 above pins its exact bytes.
for item in "$ZIP" "$NEW"; do
    if xattr -p com.apple.quarantine "$item" >/dev/null 2>&1; then
        syspolicy_check distribution "$NEW" >/dev/null 2>&1 \
            || die "This download is quarantined and not notarized, so macOS would block it. Install with the one-line command from the README instead of a browser download."
        break
    fi
done

# Each rename is on the destination filesystem. Retain the old app until the
# verified replacement is in place. The exit trap restores it on failure.
if [ -d "$APP" ]; then mv "$APP" "$BACKUP"; fi
mv "$NEW" "$APP"
if [ -d "$BACKUP" ]; then rm -rf "$BACKUP"; fi
echo "Installed $APP"
LAUNCHER="$BIN/mocal"
case "$APP" in *"'"*) APP_QUOTABLE=no ;; *) APP_QUOTABLE=yes ;; esac
if [ "$APP_QUOTABLE" = yes ] && [ ! -L "$BIN" ] && mkdir -p "$BIN" && [ -O "$BIN" ] && [ ! -L "$LAUNCHER" ]; then
    printf '#!/bin/sh\n# Opens Mocal. Installed by install.sh; safe to delete.\nexec /usr/bin/open %s\n' "'$APP'" > "$LAUNCHER.new" \
        && chmod 755 "$LAUNCHER.new" && mv -f "$LAUNCHER.new" "$LAUNCHER"
fi
echo
echo "Start Mocal when you are ready:"
echo "    open \"$APP\"      (or run $LAUNCHER)"
echo "Mocal is open source and not notarized by Apple. If macOS shows a warning, read it; you can"
echo "approve the app yourself in System Settings > Privacy & Security. Nothing is approved for you."
