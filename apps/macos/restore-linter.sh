#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
version=$(plutil -extract assets.actionlint.version raw -o - "$root/shared/dependencies.json")
[ "$version" = 1.7.12 ] || { echo 'Review and pin the matching arm64 linter checksum.' >&2; exit 1; }
dir="$root/.tools/actionlint"
mkdir -p "$dir"
stage=$(mktemp -d "$dir/restore.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
url="https://github.com/rhysd/actionlint/releases/download/v$version/actionlint_${version}_darwin_arm64.tar.gz"
curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --max-time 120 "$url" -o "$stage/asset"
echo "aba9ced2dee8d27fecca3dc7feb1a7f9a52caefa1eb46f3271ea66b6e0e6953f  $stage/asset" | shasum -a 256 -c -
tar -xf "$stage/asset" -C "$stage" actionlint
mv -f "$stage/actionlint" "$dir/actionlint"
