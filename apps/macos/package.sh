#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
edition=${1:-core}
[ "$edition" = core ] || exit 2
status=$(git status --porcelain)
[ -z "$status" ] || { echo "Commit the package inputs before making a review receipt." >&2; exit 1; }
revision=$(git rev-parse HEAD)
parent="$root/artifacts/package/macos/$revision"
if [ "${TABRILO_COORDINATED:-0}" = 1 ] || [ "${TABRILO_PACKAGE_CHANNEL:-review}" = stable ]; then
    parent="$root/artifacts/package/coordinated/$revision/macos-${TABRILO_PACKAGE_CHANNEL:-review}"
fi
mkdir -p "$parent"
out="$parent/$edition"
[ ! -e "$out" ] || { echo "This revision and edition already have a package; inspect its receipt." >&2; exit 1; }
stage=$(mktemp -d "$parent/.package.XXXXXXXX")
install=$(mktemp -d "${TMPDIR:-/tmp}/tabrilo-install.XXXXXXXX")
trap 'rm -rf "$stage" "$install"' EXIT
sh apps/macos/build.sh "$edition" "$stage"
app="$stage/Tabrilo.app"
plist="$app/Contents/Info.plist"
[ "$(plutil -extract TabriloSourceRevision raw -o - "$plist")" = "$revision" ]
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
build=$(plutil -extract CFBundleVersion raw -o - "$plist")
name="Tabrilo-$version-macos-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$name"
ditto -x -k "$stage/$name" "$install"
bundle="$install/Tabrilo.app"
codesign --verify --deep --strict "$bundle"
codesign -dv --verbose=4 "$bundle" 2>"$install/signature.txt"
grep -qx 'Signature=adhoc' "$install/signature.txt" || { echo "Unsupported outer publisher signature" >&2; exit 2; }
cdhash=$(sed -n 's/^CDHash=//p' "$install/signature.txt")
printf '%s\n' "$cdhash" | grep -Eq '^[0-9a-f]{40}$'
testbin="$bundle/Contents/MacOS/Tabrilo"
[ "$(lipo -archs "$testbin")" = arm64 ]
[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$bundle/Contents/Info.plist")" = 15.0 ]
[ "$(plutil -extract CFBundleIdentifier raw -o - "$bundle/Contents/Info.plist")" = com.karabulutumut.tabrilo.core ]
env PATH=/usr/bin:/bin "$testbin" --self-check "$root/tests/fixtures/navigation.pdf"
mkdir -m 700 "$install/profile"
env -u TABRILO_CHECK_OFFICE_ENGINE CFFIXED_USER_HOME="$install/profile" PATH=/usr/bin:/bin "$testbin" --office-check "$root/tests/fixtures" "$install/office-results"
(cd "$bundle" && find . -type f -print0) > "$install/file-list"
(cd "$bundle" && xargs -0 shasum -a 256 < "$install/file-list") > "$stage/inventory.sha256"
(cd "$app" && shasum -c --status "$stage/inventory.sha256")
# Compare executable permissions and link destinations after the round trip.
python3 -I - "$app" "$bundle" "$stage/symlinks.txt" <<'PYMETA'
import os, stat, sys
from pathlib import Path
def metadata(root):
    root = Path(root)
    return {str(p.relative_to(root)): (stat.S_IMODE(p.lstat().st_mode) & 0o111,
                                      os.readlink(p) if p.is_symlink() else None)
            for directory, dirs, files in os.walk(root) for name in dirs + files
            for p in (Path(directory) / name,)}
before = metadata(sys.argv[1])
if before != metadata(sys.argv[2]):
    sys.exit("Package changed paths, executable permissions or symlink targets")
Path(sys.argv[3]).write_text("".join(f"{p} -> {link}\n" for p, (_, link) in sorted(before.items()) if link is not None))
PYMETA
hash=$(shasum -a 256 "$stage/$name" | cut -d' ' -f1)
bytes=$(stat -f%z "$stage/$name")
installed=$(find "$bundle" -type f -exec stat -f%z {} + | awk '{s+=$1} END {printf "%.0f",s}')
jq -n --arg channel "$(plutil -extract TabriloChannel raw -o - "$plist")" --arg source "$revision" --arg edition "$edition" --arg version "$version" --arg build "$build" \
  --arg file "$name" --arg digest "$hash" --arg cdhash "$cdhash" --argjson bytes "$bytes" --argjson installed "$installed" \
  '{source:$source,edition:$edition,renderer:"bundled",rendererBundle:"LibreOffice.bundle",version:$version,build:$build,platform:"macos",architecture:"arm64",minimumOS:"15.0",publisherMode:"ad-hoc",cdhash:$cdhash,channel:$channel,archive:$file,sha256:$digest,archiveBytes:$bytes,installedFileBytes:$installed}' > "$stage/review.json"
if [ "${TABRILO_COORDINATED:-0}" = 1 ]; then
    python3 -I scripts/native-evidence.py collect macos "$stage" "$install/office-results"
fi
sh tests/macos/check-bundled-renderer.sh "$install" "$root/tests/fixtures"
status=$(git status --porcelain)
[ -z "$status" ] || { echo "Package inputs changed during verification." >&2; exit 1; }
head=$(git rev-parse HEAD)
[ "$head" = "$revision" ] || { echo "HEAD changed during package verification." >&2; exit 1; }
# Retain the checked ZIP, inventory and receipt. Expanded apps are temporary.
rm -rf "$stage/Tabrilo.app"
mv "$stage" "$out"
cat "$out/review.json"
printf '%s\n' "$out/$name"
