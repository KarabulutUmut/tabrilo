#!/bin/sh
# Build the pinned Sparkle downloader with redirect refusal on its actual URLSession.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
framework=$1
work=$2
cache="$root/.tools/macos"
manifest="$root/shared/macos-dependencies.json"
pin=$(plutil -extract assets.sparkle.sourceCommit raw -o - "$manifest")
url=$(plutil -extract assets.sparkle.sourceURL raw -o - "$manifest")
hash=$(plutil -extract assets.sparkle.sourceSHA256 raw -o - "$manifest")
archive="$cache/sparkle-$pin.tar.gz"
if [ ! -f "$archive" ]; then
    curl --proto '=https' --proto-redir '=https' --fail --silent --show-error --location --retry 2 --max-time 180 "$url" -o "$work/downloader-source"
    printf '%s  %s\n' "$hash" "$work/downloader-source" | shasum -c -a 256 -
    mv "$work/downloader-source" "$archive"
fi
printf '%s  %s\n' "$hash" "$archive" | shasum -c -a 256 -
tar -xf "$archive" -C "$work"
cd "$work/Sparkle-$pin"
cp "$root/apps/macos/TabriloReleaseRedirect.h" Downloader/
patch -s -p1 < "$root/apps/macos/sparkle-download-redirect.patch"
xcodebuild -quiet -project Sparkle.xcodeproj -target SparkleDownloader -configuration Release \
    ARCHS=arm64 MACOSX_DEPLOYMENT_TARGET=15.0 CODE_SIGNING_ALLOWED=NO \
    OBJROOT="$work/objects" SYMROOT="$work/products" build
service="$framework/Versions/B/XPCServices/Downloader.xpc"
cp "$work/products/Release/Downloader.xpc/Contents/MacOS/Downloader" "$service/Contents/MacOS/Downloader"
codesign --force --sign - --options runtime "$service"
codesign --force --sign - --options runtime "$framework"
codesign --verify --deep --strict "$framework"
