#!/bin/sh
# Read-only audit for binary/source pins that Dependabot does not manage.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
manifest="$root/shared/macos-dependencies.json"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fetch() { curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 40 "$1"; }
changed=0
compare() {
    pin=$(jq -er --arg name "$1" '.assets[$name].version' "$manifest")
    [ "$1" != office ] || pin=$(echo "$pin" | cut -d. -f1-3)
    [ -n "$2" ] || { echo "Could not identify the current $1 release." >&2; exit 1; }
    echo "$1: pinned $pin, upstream $2"
    if [ "$pin" != "$2" ]; then changed=1; fi
}
for pair in 'sparkle sparkle-project/Sparkle' 'archive libarchive/libarchive' 'qpdf qpdf/qpdf'; do
    name=$(echo "$pair" | cut -d' ' -f1)
    repo=$(echo "$pair" | cut -d' ' -f2)
    fetch "https://api.github.com/repos/$repo/releases/latest" > "$work/release.json"
    version=$(jq -er '.tag_name | sub("^v";"")' "$work/release.json")
    compare "$name" "$version"
done
fetch 'https://chromium.googlesource.com/webm/libwebp/+refs/tags?format=JSON' > "$work/tags"
version=$(tail -n +2 "$work/tags" | jq -er '[keys[] | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$")) | ltrimstr("v") | split(".") | map(tonumber)] | max | map(tostring) | join(".")')
compare webp "$version"
fetch 'https://download.documentfoundation.org/libreoffice/stable/' > "$work/office.html"
version=$(sed -E -n 's/.*href="([0-9]+\.[0-9]+\.[0-9]+)\/".*/\1/p' "$work/office.html" | jq -R -s -e -r 'split("\n") | map(select(length>0) | split(".") | map(tonumber)) | max | map(tostring) | join(".")')
compare office "$version"
[ "$changed" = 0 ] || { echo "Review changed upstream releases, format support, notices and archive hashes." >&2; exit 1; }
