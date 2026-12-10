#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
bundle=$1
cache="$root/.tools/macos"
[ "$(uname -m)" = arm64 ] || { echo "The pinned Mac media tools require arm64." >&2; exit 1; }
mkdir -p "$cache/webp" "$cache/qpdf" "$bundle/Contents/Helpers" "$bundle/Contents/Resources/licenses/webp"
fetch() {
  file=$1
  url=$2
  hash=$3
  if [ ! -f "$file" ]; then
    partial=$(mktemp "$file.XXXXXX")
    if ! sh "$root/apps/macos/fetch-dependency.sh" "$url" "$partial" 300; then rm -f "$partial"; exit 1; fi
    if ! echo "$hash  $partial" | shasum -a 256 -c -; then rm -f "$partial"; exit 1; fi
    mv -f "$partial" "$file"
  fi
  echo "$hash  $file" | shasum -a 256 -c -
}
webp=libwebp-1.6.0-mac-arm64
fetch "$cache/webp/$webp.tar.gz" "https://storage.googleapis.com/downloads.webmproject.org/releases/webp/$webp.tar.gz" bc6bf84cc70f3f8574fba797d1e4a7dea4feebe9fa4be919f202413ea2b3b8f2
fetch "$cache/qpdf/qpdf-12.4.3.zip" https://github.com/qpdf/qpdf/releases/download/v12.4.3/qpdf-12.4.3-bin-macos-arm64.zip 037bd95c5ebce1fea87ee4da7e4c03a0fa1dd3aba048965e0fd666280154f7bb
stage=$(mktemp -d "$cache/media.XXXXXX")
trap 'rm -rf "$stage"' EXIT
tar -xzf "$cache/webp/$webp.tar.gz" -C "$stage" "$webp/lib/libwebp.a" "$webp/lib/libsharpyuv.a" "$webp/include/webp"
xcrun swiftc -target arm64-apple-macosx15.0 -O -import-objc-header "$stage/$webp/include/webp/encode.h" -Xcc "-I$stage/$webp/include" "$root/apps/macos/MediaHelpers/EncodeWebP.swift" "$stage/$webp/lib/libwebp.a" "$stage/$webp/lib/libsharpyuv.a" -o "$bundle/Contents/Helpers/TabriloWebP"
unzip -q "$cache/qpdf/qpdf-12.4.3.zip" -d "$stage/qpdf"
mkdir -p "$bundle/Contents/Helpers/qpdf/bin" "$bundle/Contents/Helpers/qpdf/lib"
cp "$stage/qpdf/bin/qpdf" "$bundle/Contents/Helpers/qpdf/bin/"
cp -P "$stage/qpdf/lib/"* "$bundle/Contents/Helpers/qpdf/lib/"
cp "$root/packaging/licenses/libwebp/"* "$bundle/Contents/Resources/licenses/webp/"
cp "$root/packaging/licenses/qpdf-NOTICE.txt" "$root/packaging/licenses/Apache-2.0.txt" "$bundle/Contents/Resources/licenses/"
