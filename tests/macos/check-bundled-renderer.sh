#!/bin/sh
# Called only on package.sh's disposable extracted installation.
set -eu
bundle=$1
work=$2
fixtures=$3
[ "$bundle" = "$work/Tabrilo.app" ] && [ -f "$work/file-list" ]
case "$(basename "$work")" in tabrilo-install.*) ;; *) exit 2;; esac
engine="$bundle/Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.app"
binary="$bundle/Contents/MacOS/Tabrilo"
mv "$engine" "$work/authentic.app"
reject() {
    if env -u TABRILO_CHECK_OFFICE_ENGINE CFFIXED_USER_HOME="$work/profile" PATH=/usr/bin:/bin "$binary" --office-check "$fixtures" "$work/$1" > "$work/$1.log" 2>&1; then
        echo "Package check accepted $1 renderer" >&2; exit 1
    fi
    grep -F "$2" "$work/$1.log"
    test ! -f "$work/$1/fixture.pdf"
}
reject missing 'engine is missing'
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
printf '\n' >> "$engine/Contents/Resources/NOTICE"
reject corrupted 'signature check'
