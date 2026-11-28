#!/bin/sh
# An explicit manual selection installs the other edition under its own identity.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
core=${1:?Pass inspected core package directory}
office=${2:?Pass inspected Office package directory}
run=$(uuidgen)
evidence="$root/artifacts/macos/edition-switch/$run"
mkdir -p "$evidence"
apps=$(mktemp -d "${TMPDIR:-/tmp}/tabrilo-switch.XXXXXXXX")
trap 'rm -rf "$apps"' EXIT
sh "$root/apps/macos/install-review.sh" "$core" "$apps"
coreapp="$apps/Tabrilo Core/Tabrilo.app"
before=$(shasum -a 256 "$coreapp/Contents/MacOS/Tabrilo")
env PATH=/usr/bin:/bin "$coreapp/Contents/MacOS/Tabrilo" --office-check "$root/tests/fixtures" "$evidence/core" > "$evidence/core.txt"
sh "$root/apps/macos/install-review.sh" "$office" "$apps"
officeapp="$apps/Tabrilo Office/Tabrilo.app"
env PATH=/usr/bin:/bin "$officeapp/Contents/MacOS/Tabrilo" --office-check "$root/tests/fixtures" "$evidence/office" > "$evidence/office.txt"
[ "$before" = "$(shasum -a 256 "$coreapp/Contents/MacOS/Tabrilo")" ]
if sh "$root/apps/macos/install-review.sh" "$core" "$apps" >/dev/null 2>&1; then exit 1; fi
[ ! -d "$coreapp/Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.app" ]
core_id=$(plutil -extract CFBundleIdentifier raw -o - "$coreapp/Contents/Info.plist")
office_id=$(plutil -extract CFBundleIdentifier raw -o - "$officeapp/Contents/Info.plist")
[ "$core_id" != "$office_id" ]
jq -n --arg core "$core_id" --arg office "$office_id" --arg source "$(plutil -extract source raw -o - "$core/review.json")" \
    '{manualEditionSelection:"core to office",coreIdentity:$core,officeIdentity:$office,source:$source,corePreserved:true}' > "$evidence/result.json"
printf '%s\n' "$evidence/result.json"
