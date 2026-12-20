#!/bin/sh
# Only mutate our private copy, never the source-built app.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
source="$root/artifacts/development.noindex/core/Tabrilo.app"
fixtures="$root/tests/fixtures"
work=$(mktemp -d "${TMPDIR:-/tmp}/tabrilo-install.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P)
bundle="$work/Tabrilo.app"
ditto "$source" "$bundle"
codesign --verify --deep --strict "$bundle"
codesign -dv --verbose=4 "$bundle" 2>"$work/signature.txt"
grep -qx 'Signature=adhoc' "$work/signature.txt"
grep -Eq '^CDHash=[0-9a-f]{40}$' "$work/signature.txt"
[ "$(plutil -extract TabriloSourceRevision raw -o - "$bundle/Contents/Info.plist")" = "$(git rev-parse HEAD)" ]
mkdir -m 700 "$work/profile"
engine="$bundle/Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.bundle"
binary="$bundle/Contents/MacOS/Tabrilo"
[ "$(cd "$engine" && pwd -P)" = "$engine" ] || exit 2
[ ! -L "$engine/Contents/Resources/NOTICE" ] || exit 2
env CFFIXED_USER_HOME="$work/profile" PATH=/usr/bin:/bin "$binary" --self-check "$fixtures/navigation.pdf"
env CFFIXED_USER_HOME="$work/profile" PATH=/usr/bin:/bin "$binary" --office-check "$fixtures" "$work/office-results"
mv "$engine" "$work/authentic.app"
reject() {
    if env -u TABRILO_CHECK_OFFICE_ENGINE CFFIXED_USER_HOME="$work/profile" PATH=/usr/bin:/bin "$binary" --office-check "$fixtures" "$work/$1" > "$work/$1.log" 2>&1; then
        echo "Source check accepted $1 renderer" >&2; exit 1
    fi
    grep -F "$2" "$work/$1.log"
    test ! -f "$work/$1/fixture.pdf"
}
reject missing 'engine is missing'
ln -s "$work/authentic.app" "$engine"
reject external-link 'engine is missing'
unlink "$engine"
mkdir -p "$engine/Contents/MacOS"
cp "$work/authentic.app/Contents/Info.plist" "$engine/Contents/Info.plist"
plutil -replace CFBundleVersion -string 0.0 "$engine/Contents/Info.plist"
reject wrong-version 'requires LibreOffice'
cp "$work/authentic.app/Contents/Info.plist" "$engine/Contents/Info.plist"
lipo /usr/bin/true -thin x86_64 -output "$engine/Contents/MacOS/soffice"
chmod 755 "$engine/Contents/MacOS/soffice"
reject wrong-architecture 'native arm64 executable'
mv "$engine" "$work/mock.app"
mv "$work/authentic.app" "$engine"
worker="$bundle/Contents/Helpers/OfficeWorker.app/Contents/MacOS"
command="$worker/TabriloOfficeCommand"
mv "$command" "$work/authentic-command"
reject missing-command 'Office command is missing'
cp /usr/bin/true "$command"
reject replaced-command 'worker signature check failed'
rc=0
"$worker/TabriloOfficeWorker" docx "$engine/Contents/MacOS/soffice" < "$fixtures/hyperlink.docx" > "$work/rejected-output" || rc=$?
[ "$rc" = 78 ] && [ ! -s "$work/rejected-output" ] || exit 1
mv -f "$work/authentic-command" "$command"
printf '\n' >> "$engine/Contents/Resources/NOTICE"
reject corrupted 'signature check'
