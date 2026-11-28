#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
case "${1:-}" in ''|--cross-volume) ;; *) exit 2;; esac
sh "$root/apps/macos/restore-archive.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/tabrilo-files.XXXXXXXX")
cleanup() {
    if [ -d "$work/volume" ] && [ "$(stat -f %d "$work/volume")" != "$(stat -f %d "$work")" ]; then
        hdiutil info -plist > "$work/mounts.plist"
        python3 - "$work" <<'MOUNT' || { echo "Unknown mount identity. Inspect $work" >&2; return 1; }
import os, plistlib, sys
work = os.path.realpath(sys.argv[1])
with open(work + "/mounts.plist", "rb") as f:
    images = plistlib.load(f)["images"]
matches = [i for i in images if os.path.realpath(i.get("image-path", "")) == work + "/test.dmg"]
assert len(matches) == 1 and any(os.path.realpath(e.get("mount-point", "")) == work + "/volume" for e in matches[0]["system-entities"])
MOUNT
        hdiutil detach "$work/volume" >/dev/null || { printf 'Inspect test mount %s\n' "$work/volume" >&2; return 1; }
    fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/inputs" "$work/members" "$work/bin"
archive="$root/.tools/macos/libarchive"
xcrun swiftc -O -I "$archive/include" "$root/apps/macos/Workers/ArchiveReader.swift" \
    "$archive/lib/libarchive.a" -lz -liconv -o "$work/bin/TabriloArchiveReader"
xcrun swiftc -O "$root/apps/macos/Sources/PinnedFiles.swift" "$root/apps/macos/Sources/MacArchive.swift" \
    "$root/apps/macos/Sources/MacMove.swift" "$root/tests/macos/FileOperations.swift" -o "$work/bin/FileOperations"
printf 'verified archive entry\n' > "$work/members/sample.txt"
(cd "$work/members" && COPYFILE_DISABLE=1 /usr/bin/tar -cf "$work/inputs/sample.tar" sample.txt &&
  /usr/bin/zip -Xq "$work/inputs/sample.zip" sample.txt)
gzip -cn "$work/members/sample.txt" > "$work/inputs/sample.gz"
gzip -cn "$work/inputs/sample.tar" > "$work/inputs/sample.tar.gz"
cp "$work/inputs/sample.tar.gz" "$work/inputs/sample.tgz"
cp "$root/tests/fixtures/entry.rar" "$work/inputs/entry.rar"
ln -s sample.txt "$work/members/linked"
(cd "$work/members" && COPYFILE_DISABLE=1 /usr/bin/tar -cf "$work/inputs/linked.tar" linked)
printf 'invalid archive' > "$work/inputs/invalid.tar"
head -c 24 "$work/inputs/sample.zip" > "$work/inputs/broken.zip"
python3 - "$work/inputs" <<'PY'
from pathlib import Path
from zipfile import ZipFile
import sys, warnings
base = Path(sys.argv[1])
data = bytearray((base / "sample.gz").read_bytes())
data[-8] ^= 1
(base / "broken.gz").write_bytes(data)
for kind, names in [("case", ("Entry", "entry")), ("unicode", ("caf\u00e9", "cafe\u0301")), ("repeat", ("a", "a"))]:
    with warnings.catch_warnings(), ZipFile(base / (kind + ".zip"), "w") as archive:
        warnings.simplefilter("ignore")
        for name in names:
            archive.writestr(name, b"same")
PY
if [ "${1:-}" = --cross-volume ]; then
    mkdir "$work/volume"
    hdiutil create -quiet -size 192m -fs APFS -volname TabriloMoveTest "$work/test.dmg"
    hdiutil attach -nobrowse -mountpoint "$work/volume" "$work/test.dmg" >/dev/null
    "$work/bin/FileOperations" "$work" "$work/volume"
else
    "$work/bin/FileOperations" "$work"
fi
