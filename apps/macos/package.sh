#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
edition=${1:-core}
case "$edition" in core|office) ;; *) exit 2;; esac
status=$(git status --porcelain)
[ -z "$status" ] || { echo "Commit the package inputs before making a review receipt." >&2; exit 1; }
revision=$(git rev-parse HEAD)
parent="$root/artifacts/package/macos/$revision"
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
name="Tabrilo-$version-$edition-macos-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$name"
ditto -x -k "$stage/$name" "$install"
bundle="$install/Tabrilo.app"
codesign --verify --deep --strict "$bundle"
testbin="$bundle/Contents/MacOS/Tabrilo"
env PATH=/usr/bin:/bin "$testbin" --self-check "$root/tests/fixtures/navigation.pdf"
env PATH=/usr/bin:/bin "$testbin" --office-check "$root/tests/fixtures" "$install/office-results"
(cd "$bundle" && find . -type f -print0) > "$install/file-list"
(cd "$bundle" && xargs -0 shasum -a 256 < "$install/file-list") > "$stage/inventory.sha256"
(cd "$app" && shasum -c --status "$stage/inventory.sha256")
# Symlinks in upstream frameworks remain links in the isolated installation.
(cd "$bundle" && find . -type l -exec /bin/sh -c 'for f do printf "%s -> %s\n" "$f" "$(readlink "$f")"; done' sh {} +) > "$stage/symlinks.txt"
hash=$(shasum -a 256 "$stage/$name" | cut -d' ' -f1)
bytes=$(stat -f%z "$stage/$name")
installed=$(find "$bundle" -type f -exec stat -f%z {} + | awk '{s+=$1} END {printf "%.0f",s}')
jq -n --arg source "$revision" --arg edition "$edition" --arg version "$version" --arg build "$build" \
  --arg file "$name" --arg digest "$hash" --argjson bytes "$bytes" --argjson installed "$installed" \
  '{source:$source,edition:$edition,version:$version,build:$build,platform:"macos",architecture:"arm64",minimumOS:"15.0",channel:"review",archive:$file,sha256:$digest,archiveBytes:$bytes,installedFileBytes:$installed}' > "$stage/review.json"
status=$(git status --porcelain)
[ -z "$status" ] || { echo "Package inputs changed during verification." >&2; exit 1; }
head=$(git rev-parse HEAD)
[ "$head" = "$revision" ] || { echo "HEAD changed during package verification." >&2; exit 1; }
# Retain the checked ZIP, inventory and receipt. Expanded apps are temporary.
rm -rf "$stage/Tabrilo.app"
mv "$stage" "$out"
cat "$out/review.json"
printf '%s\n' "$out/$name"
