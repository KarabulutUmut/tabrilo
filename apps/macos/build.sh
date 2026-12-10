#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
export MACOSX_DEPLOYMENT_TARGET=15.0
[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] || { echo "Build on a native Apple Silicon Mac." >&2; exit 1; }
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
# "core" is the installed compatibility identity.
edition=core
[ "${1:-core}" = core ] || { echo "Build the canonical Tabrilo app with no edition argument." >&2; exit 2; }
default="$root/artifacts/development.noindex/core"
dest=${2:-$default}
mkdir -p "$dest"
dest=$(cd "$dest" && pwd -P)
work=$(mktemp -d "$dest/build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
bundle="$work/Tabrilo.app"
contents="$bundle/Contents"
worker="$contents/Helpers/OfficeWorker.app"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Resources/licenses" "$worker/Contents/MacOS"
sh apps/macos/restore-runtime.sh sparkle "$work/sparkle"
ditto "$work/sparkle/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
sh apps/macos/build-downloader.sh "$contents/Frameworks/Sparkle.framework" "$work"
cp "$work/sparkle/LICENSE" "$contents/Resources/licenses/Sparkle-LICENSE.txt"
sh apps/macos/restore-archive.sh
sh apps/macos/install-media-tools.sh "$bundle"
iconset="$work/Tabrilo.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -s format png --resampleHeightWidth "$size" "$size" shared/design/tabrilo.svg --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -s format png --resampleHeightWidth "$retina" "$retina" shared/design/tabrilo.svg --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns -o "$contents/Resources/Tabrilo.icns" "$iconset"
cp THIRD_PARTY_NOTICES.txt "$contents/Resources/licenses/"
cp tests/fixtures/libarchive-COPYING.txt .tools/macos/libarchive/libarchive-notices.txt "$contents/Resources/licenses/"
cp LICENSE "$contents/Resources/licenses/Tabrilo-LICENSE.txt"
cp shared/design/tokens.json shared/design/wheel-icons.json shared/design/tabrilo-tray.svg "$contents/Resources/"
cp shared/macos-dependencies.json shared/contracts/wheel.json shared/contracts/commands.json shared/contracts/formats.json "$contents/Resources/"
cp apps/macos/Info.plist "$contents/Info.plist"
revision=$(git rev-parse HEAD)
if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then revision="$revision-dirty"; fi
# Commit timestamp is stable in shallow checkouts and fits Sparkle integer ordering.
build=$(git log -1 --format=%ct)
id="com.karabulutumut.tabrilo.$edition"
p="$contents/Info.plist"
plutil -insert CFBundleVersion -string "$build" "$p"
plutil -insert CFBundleIdentifier -string "$id" "$p"
plutil -insert TabriloSourceRevision -string "$revision" "$p"
channel=${TABRILO_PACKAGE_CHANNEL:-review}
case "$channel" in review|stable) ;; *) echo "Unsupported package channel" >&2; exit 2;; esac
if [ "${TABRILO_COORDINATED:-0}" = 1 ] || [ "$channel" = stable ]; then
    version=$(plutil -extract version raw -o - shared/contracts/release.json)
    printf '%s\n' "$version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
    plutil -replace CFBundleShortVersionString -string "$version" "$p"
fi
if [ "$channel" = stable ]; then
    [ "$revision" = "${TABRILO_APPROVED_RELEASE_COMMIT:-}" ] && [ -z "$(git status --porcelain)" ] || exit 2
    key=$(jq -er '.publicKey | select(type == "string" and test("^[A-Za-z0-9+/]{43}=$"))' shared/contracts/macos-update.json)
    [ "$(printf '%s' "$key" | base64 -D | wc -c | tr -d ' ')" = 32 ] || exit 2
    [ "$(jq -er .publisherMode shared/contracts/macos-update.json)" = ad-hoc ] || { echo "No approved Mac publisher mode" >&2; exit 2; }
    feed=$(plutil -extract macFeed raw -o - shared/contracts/release.json)
    [ "$feed" = https://karabulutumut.github.io/tabrilo/updates/macos-arm64.xml ] || exit 2
    plutil -insert SUFeedURL -string "$feed" "$p"
    plutil -insert SUPublicEDKey -string "$key" "$p"
fi
plutil -insert TabriloChannel -string "$channel" "$p"
plutil -insert TabriloEdition -string "$edition" "$p"
plutil -insert TabriloArchitecture -string arm64 "$p"
w="$worker/Contents/Info.plist"
plutil -create xml1 "$w"
plutil -insert CFBundleExecutable -string TabriloOfficeWorker "$w"
plutil -insert CFBundleIdentifier -string "$id.office-worker" "$w"
plutil -insert CFBundleName -string TabriloOfficeWorker "$w"
plutil -insert CFBundlePackageType -string APPL "$w"
plutil -insert CFBundleVersion -string "$build" "$w"
plutil -insert LSBackgroundOnly -bool YES "$w"
plutil -insert LSMinimumSystemVersion -string 15.0 "$w"
xcrun swiftc -target arm64-apple-macosx15.0 -O apps/macos/Sources/OfficeEngine.swift apps/macos/Workers/OfficeWorker.swift -o "$worker/Contents/MacOS/TabriloOfficeWorker"
sh apps/macos/restore-runtime.sh office "$worker/Contents/Helpers"
# Keep upstream signed contents intact and exclude the private renderer from Open With.
mv "$worker/Contents/Helpers/LibreOffice.app" "$worker/Contents/Helpers/LibreOffice.bundle"
# Run the same Office CLI entry in the existing worker identity. The vendor bundle stays sealed.
renderer="$worker/Contents/Helpers/LibreOffice.bundle/Contents"
for item in Frameworks Resources; do
    ln -s "Helpers/LibreOffice.bundle/Contents/$item" "$worker/Contents/$item"
done
cli="$worker/Contents/MacOS/TabriloOfficeCommand"
xcrun swiftc -target arm64-apple-macosx15.0 -O -import-objc-header apps/macos/Workers/OfficeCommand.h \
    apps/macos/Workers/OfficeCommand.swift "$renderer/Frameworks/libuno_sal.dylib.3" "$renderer/Frameworks/libmergedlo.dylib" -o "$cli"
for lib in libuno_sal.dylib.3 libmergedlo.dylib; do
    upstream=$(otool -D "$renderer/Frameworks/$lib" | tail -1)
    install_name_tool -change "$upstream" "@executable_path/../Frameworks/$lib" "$cli"
done
codesign --force --sign - "$cli"
cp packaging/licenses/LibreOffice-macos-sources.json packaging/licenses/LibreOffice-sources.json packaging/licenses/LibreOffice-external.json "$contents/Resources/licenses/"
codesign --force --sign - --entitlements apps/macos/office-worker.entitlements "$worker"
archive="$root/.tools/macos/libarchive"
xcrun swiftc -target arm64-apple-macosx15.0 -O -I "$archive/include" apps/macos/Workers/ArchiveReader.swift "$archive/lib/libarchive.a" -lz -liconv -o "$contents/MacOS/TabriloArchiveReader"
xcrun swiftc -target arm64-apple-macosx15.0 -O -I "$archive/include" -F "$contents/Frameworks" -framework Sparkle \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    apps/macos/Sources/*.swift "$archive/lib/libarchive.a" -lz -liconv -o "$contents/MacOS/Tabrilo"
# The renderer retains its upstream signature. Seal the completed review app last.
codesign --force --sign - "$bundle"
codesign --verify --strict --deep "$bundle"
if [ -e "$dest/Tabrilo.app" ]; then
    [ "$dest" = "$default" ] || { echo "Choose a fresh output directory." >&2; exit 2; }
    prior=$(plutil -extract CFBundleIdentifier raw -o - "$dest/Tabrilo.app/Contents/Info.plist")
    case "$prior" in com.karabulutumut.tabrilo|"$id") ;; *) exit 2;; esac
    mv "$dest/Tabrilo.app" "$work/previous.app"
fi
if ! mv "$bundle" "$dest/Tabrilo.app"; then
    if [ -e "$work/previous.app" ]; then mv "$work/previous.app" "$dest/Tabrilo.app"; fi
    exit 1
fi
printf '%s\n' "$dest/Tabrilo.app"
