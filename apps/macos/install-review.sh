#!/bin/sh
# Install a locally inspected package into a separate per-edition folder.
set -eu
package=${1:?Pass the directory containing the inspected review.json and ZIP}
package=$(cd "$package" && pwd -P)
receipt="$package/review.json"
edition=$(plutil -extract edition raw -o - "$receipt")
case "$edition" in core) name='Tabrilo Core';; office) name='Tabrilo Office';; *) exit 2;; esac
version=$(plutil -extract version raw -o - "$receipt")
case "$version" in ''|*[!0-9.]*) exit 2;; esac
archive="Tabrilo-$version-$edition-macos-arm64.zip"
[ "$(plutil -extract archive raw -o - "$receipt")" = "$archive" ]
[ "$(plutil -extract platform raw -o - "$receipt")" = macos ]
[ "$(plutil -extract architecture raw -o - "$receipt")" = arm64 ]
[ "$(uname -m)" = arm64 ]
[ "$(plutil -extract channel raw -o - "$receipt")" = review ]
hash=$(plutil -extract sha256 raw -o - "$receipt")
actual=$(shasum -a 256 "$package/$archive" | cut -d' ' -f1)
[ "$actual" = "$hash" ] || { echo "Review archive checksum mismatch." >&2; exit 1; }
apps=${2:-"$HOME/Applications"}
mkdir -p "$apps"
apps=$(cd "$apps" && pwd -P)
destination="$apps/$name"
mkdir "$destination" || { echo "This edition already has an installation directory. Choose a fresh parent directory." >&2; exit 1; }
stage=$(mktemp -d "$destination/.install.XXXXXXXX")
cleanup() { rm -rf "$stage"; rmdir "$destination" 2>/dev/null || true; }
trap cleanup EXIT
ditto -x -k "$package/$archive" "$stage"
app="$stage/Tabrilo.app"
codesign --verify --deep --strict "$app"
p="$app/Contents/Info.plist"
[ "$(plutil -extract CFBundleIdentifier raw -o - "$p")" = "com.karabulutumut.tabrilo.$edition" ]
[ "$(plutil -extract TabriloEdition raw -o - "$p")" = "$edition" ]
[ "$(plutil -extract TabriloChannel raw -o - "$p")" = review ]
[ "$(plutil -extract TabriloSourceRevision raw -o - "$p")" = "$(plutil -extract source raw -o - "$receipt")" ]
[ "$(plutil -extract CFBundleVersion raw -o - "$p")" = "$(plutil -extract build raw -o - "$receipt")" ]
mv "$app" "$destination/Tabrilo.app"
printf '%s\n' "$destination/Tabrilo.app"
