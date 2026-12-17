#!/bin/sh
# Resolve the newest published Mocal release (including pre-releases).
# The version-specific installer still pins and verifies the archive SHA-256.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077
die() { echo "Mocal: $*" >&2; exit 1; }
case "${1:-}" in '') [ "$#" -eq 0 ] || die "Unexpected arguments." ;; --resolve-only) [ "$#" -eq 1 ] || die "Unexpected arguments." ;; *) die "Unexpected arguments." ;; esac
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die "Apple Silicon is required."
[ "$(id -u)" -ne 0 ] || die "Run without sudo."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mocal-latest.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM
fetch() { curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 --connect-timeout 15 --max-time 60 "$@"; }
fetch --header 'Accept: application/vnd.github+json' --output "$WORK/releases.json" 'https://api.github.com/repos/YucelPeynirci/Mocal/releases?per_page=100' || die "Could not check releases. Try again later."
field() { plutil -extract "$1" raw -o - "$WORK/releases.json" 2>/dev/null; }
i=0
best_date=
best_url=
while tag=$(field "$i.tag_name"); do
    case "$tag" in
        v[0-9]*) case "$tag" in *[!A-Za-z0-9._-]*) tag= ;; esac ;;
        *) tag= ;;
    esac
    if [ -n "$tag" ] && [ "$(field "$i.draft" || true)" = false ]; then
        date=$(field "$i.published_at" || true)
        base="https://github.com/YucelPeynirci/Mocal/releases/download/$tag"
        installer=no
        archive=no
        j=0
        while name=$(field "$i.assets.$j.name"); do
            if [ "$(field "$i.assets.$j.state" || true)" = uploaded ]; then
                asset_url=$(field "$i.assets.$j.browser_download_url" || true)
                case "$name" in
                    install.sh) [ "$asset_url" != "$base/install.sh" ] || installer=yes ;;
                    Mocal.zip) [ "$asset_url" != "$base/Mocal.zip" ] || archive=yes ;;
                esac
            fi
            j=$((j+1))
        done
        if [ "$installer" = yes ] && [ "$archive" = yes ] && [ -n "$date" ] && [ "$date" != null ]; then
            newest=$(printf '%s\n%s\n' "$best_date" "$date" | LC_ALL=C sort | tail -n 1)
            if [ "$newest" = "$date" ] && [ "$date" != "$best_date" ]; then
                best_date=$date
                best_url="$base/install.sh"
            fi
        fi
    fi
    i=$((i+1))
done
[ -n "$best_url" ] || die "No complete published Mocal release found."
if [ "${1:-}" = --resolve-only ]; then printf '%s\n' "$best_url"; exit 0; fi
echo "Installing Mocal $(basename "$(dirname "$best_url")")..."
fetch --output "$WORK/install.sh" "$best_url" || die "Could not download the release installer."
/bin/sh "$WORK/install.sh"
