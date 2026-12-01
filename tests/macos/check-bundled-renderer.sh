#!/bin/sh
# Called only on package.sh's disposable extracted installation.
set -eu
work=$(cd "$1" && pwd -P)
fixtures=$2
temp_root=$(cd "${TMPDIR:-/tmp}" && pwd -P)
[ "$(dirname "$work")" = "$temp_root" ] || exit 2
case "$(basename "$work")" in tabrilo-install.*) ;; *) exit 2;; esac
bundle="$work/Tabrilo.app"
[ -f "$work/file-list" ] && [ -O "$work" ] && [ ! -L "$bundle" ] || exit 2
engine="$bundle/Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.bundle"
binary="$bundle/Contents/MacOS/Tabrilo"
[ "$(cd "$engine" && pwd -P)" = "$engine" ] || exit 2
[ ! -L "$engine/Contents/Resources/NOTICE" ] || exit 2
mv "$engine" "$work/authentic.app"
reject() {
    if env -u TABRILO_CHECK_OFFICE_ENGINE CFFIXED_USER_HOME="$work/profile" PATH=/usr/bin:/bin "$binary" --office-check "$fixtures" "$work/$1" > "$work/$1.log" 2>&1; then
        echo "Package check accepted $1 renderer" >&2; exit 1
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
