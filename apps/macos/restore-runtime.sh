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
component=$1
destination=$2
manifest="$root/shared/macos-dependencies.json"
url=$(plutil -extract "assets.$component.url" raw -o - "$manifest")
hash=$(plutil -extract "assets.$component.sha256" raw -o - "$manifest")
case "$component" in
    sparkle) archive="$cache/sparkle-2.10.1.tar.xz";;
    office) archive="$cache/LibreOffice_26.8.3_MacOS_aarch64.dmg";;
    *) exit 2;;
esac
fetch_verified() {
    sh "$root/apps/macos/fetch-dependency.sh" "$1" "$work/download" 600 &&
        printf '%s  %s\n' "$hash" "$work/download" | shasum -a 256 -c -
}
if [ ! -f "$archive" ]; then
    if ! fetch_verified "$url"; then
        [ "$component" = office ] || exit 1
        version=$(plutil -extract assets.office.version raw -o - "$manifest")
        file="LibreOffice_${version}_MacOS_aarch64.dmg"
        # TDF's versioned archive and one of its listed HTTPS mirrors serve the same pinned image.
        fetch_verified "https://downloadarchive.documentfoundation.org/libreoffice/old/$version/mac/aarch64/$file" ||
            fetch_verified "https://mirror.faigner.de/tdf/libreoffice/_testing_/${version%.*}/mac/aarch64/$file"
    fi
    mv "$work/download" "$archive"
fi
printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
mkdir -p "$destination"
if [ "$component" = sparkle ]; then
    tar -xf "$archive" -C "$destination" Sparkle.framework LICENSE bin
else
    mkdir "$work/volume"
    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/volume" "$archive"
    mounted=1
    codesign --verify --strict -R='anchor apple generic and identifier "org.libreoffice.script" and certificate leaf[subject.OU] = "7P5S3ZLCN7"' "$work/volume/LibreOffice.app"
    grep -qx 'buildid=861effc5289d539f15c4c18d1ba8579ffd78728b' "$work/volume/LibreOffice.app/Contents/Resources/versionrc"
    ditto "$work/volume/LibreOffice.app" "$destination/LibreOffice.app"
fi
