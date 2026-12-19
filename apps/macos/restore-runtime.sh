#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cache="$root/.tools/macos"
mkdir -p "$cache"
work=$(mktemp -d "$cache/runtime.XXXXXXXX")
mounted=0
cleanup() {
    if [ "$mounted" = 1 ]; then hdiutil detach "$work/volume" >/dev/null || return 1; fi
    rm -rf "$work"
}
trap cleanup EXIT
destination=$1
manifest="$root/shared/macos-dependencies.json"
url=$(plutil -extract assets.office.url raw -o - "$manifest")
hash=$(plutil -extract assets.office.sha256 raw -o - "$manifest")
archive="$cache/LibreOffice-$hash.dmg"
fetch_verified() {
    sh "$root/apps/macos/fetch-dependency.sh" "$1" "$work/download" 600 &&
        printf '%s  %s\n' "$hash" "$work/download" | shasum -a 256 -c -
}
if [ ! -f "$archive" ]; then
    if ! fetch_verified "$url"; then
        fetch_verified "$(plutil -extract assets.office.archiveURL raw -o - "$manifest")"
    fi
    mv "$work/download" "$archive"
fi
printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
mkdir -p "$destination"
mkdir "$work/volume"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/volume" "$archive"
mounted=1
codesign --verify --strict -R='anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7"' "$work/volume/LibreOffice.app"
lipo "$work/volume/LibreOffice.app/Contents/MacOS/soffice" -verify_arch arm64
revision=$(sed -nE 's/^buildid=([0-9a-f]{40})$/\1/p' "$work/volume/LibreOffice.app/Contents/Resources/versionrc")
expected=$(plutil -extract assets.office.sourceCommit raw -o - "$manifest")
printf 'Verified TDF arm64 code signature. Renderer source revision: %s\n' "$revision"
[ -n "$revision" ] && [ "$revision" = "$expected" ] || { echo "Renderer and source record disagree" >&2; exit 1; }
ditto "$work/volume/LibreOffice.app" "$destination/LibreOffice.app"
