#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cache="$root/.tools/macos"
manifest="$root/shared/macos-dependencies.json"
version=$(plutil -extract assets.archive.version raw -o - "$manifest")
digest=$(plutil -extract assets.archive.sha256 raw -o - "$manifest")
url=$(plutil -extract assets.archive.url raw -o - "$manifest")
prefix="$cache/libarchive"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export MACOSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-15.0}
policy=$(shasum -a 256 "$root/apps/macos/libarchive-single-volume.patch" | cut -d " " -f 1)
key="$version-$policy-$(uname -m)-$MACOSX_DEPLOYMENT_TARGET-$digest"
if [ -f "$prefix/.build" ] && [ "$(cat "$prefix/.build")" = "$key" ] &&
   [ -s "$prefix/lib/libarchive.a" ] && [ -s "$prefix/libarchive-notices.txt" ] && [ -f "$prefix/include/module.modulemap" ]; then exit 0; fi
mkdir -p "$cache/downloads"
work=$(mktemp -d "$cache/build-archive.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
source="$cache/downloads/libarchive-$version.tar.xz"
if [ ! -f "$source" ]; then
    curl --fail --location --silent --show-error --max-time 180 --proto '=https' --proto-redir '=https' \
      "$url" -o "$work/source"
    printf '%s  %s\n' "$digest" "$work/source" | shasum -a 256 -c -
    mv "$work/source" "$source"
fi
printf '%s  %s\n' "$digest" "$source" | shasum -a 256 -c -
tar -xf "$source" -C "$work"
cd "$work/libarchive-$version"
patch -s -p1 < "$root/apps/macos/libarchive-single-volume.patch"
PKG_CONFIG=/usr/bin/false ./configure --prefix="$work/install" --enable-static --disable-shared \
    --disable-bsdtar --disable-bsdcat --disable-bsdcpio --disable-bsdunzip \
    --without-bz2lib --without-libb2 --without-lz4 --without-zstd --without-lzma \
    --without-openssl --without-md --without-xml2 --without-expat --disable-dependency-tracking > "$work/configure.log" ||
    { tail -40 "$work/configure.log" >&2; exit 1; }
make -s -j4 libarchive.la
make -s install-libLTLIBRARIES install-includeHEADERS
mkdir -p "$prefix/include" "$prefix/lib"
cp "$work/install/include/archive.h" "$work/install/include/archive_entry.h" "$prefix/include/"
# Atomic replacement permits simultaneous native edition builds to read the previous library.
mv "$work/install/lib/libarchive.a" "$prefix/lib/libarchive.a"
python3 - "$work/notices" <<'NOTICES'
from pathlib import Path
import re, sys
sections = {}
for source in sorted(Path("libarchive").iterdir()):
    if source.suffix not in (".c", ".h"):
        continue
    text = source.read_text(errors="replace")
    for comment in re.findall(r"/\*[\s\S]*?\*/", text):
        if re.search("copyright|public domain|spdx-license|permission is|redistribution and use", comment, re.I):
            sections.setdefault(comment, []).append(source.name)
with open(sys.argv[1], "w") as out:
    out.write(Path("COPYING").read_text())
    for comment, filenames in sections.items():
        out.write("\n" + ", ".join(filenames) + "\n" + comment + "\n")
NOTICES
mv "$work/notices" "$prefix/libarchive-notices.txt"
cat > "$prefix/include/module.modulemap" <<'MAP'
module CTabriloArchive [system] {
    header "archive.h"
    header "archive_entry.h"
    header "TabriloZlib.h"
    export *
}
MAP
# Use the SDK's public zlib header through the Clang system search path.
printf '#include <zlib.h>\n' > "$prefix/include/TabriloZlib.h"
printf '%s\n' "$key" > "$prefix/.build"
