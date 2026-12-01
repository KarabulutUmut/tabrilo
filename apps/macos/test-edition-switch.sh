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
lease="$apps/test-lease"
lease_pid=
cleanup() {
    if [ -n "$lease_pid" ]; then
        touch "$lease/finish"
        wait "$lease_pid" || true
    fi
    rm -rf "$apps"
}
trap cleanup EXIT
extract_fixture() {
    mkdir "$3"
    /usr/bin/python3 -I - "$root/apps/macos" "$1" "$2" "$3" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, sys.argv[1])
from promote_review import extract, receipt, require
package = Path(sys.argv[2]).absolute()
require(receipt(package)["edition"] == sys.argv[3], "Wrong fixture edition")
extract(package, Path(sys.argv[4]).resolve())
PY
}
extract_fixture "$core" core "$apps/Tabrilo Core"
coreapp="$apps/Tabrilo Core/Tabrilo.app"
before=$(shasum -a 256 "$coreapp/Contents/MacOS/Tabrilo")
env PATH=/usr/bin:/bin "$coreapp/Contents/MacOS/Tabrilo" --office-check "$root/tests/fixtures" "$evidence/core" > "$evidence/core.txt"
extract_fixture "$office" office "$apps/Tabrilo Office"
officeapp="$apps/Tabrilo Office/Tabrilo.app"
env PATH=/usr/bin:/bin "$officeapp/Contents/MacOS/Tabrilo" --office-check "$root/tests/fixtures" "$evidence/office" > "$evidence/office.txt"
[ "$before" = "$(shasum -a 256 "$coreapp/Contents/MacOS/Tabrilo")" ]
codesign --verify --deep --strict "$coreapp"
codesign --verify --deep --strict "$officeapp"
[ ! -d "$coreapp/Contents/Helpers/OfficeWorker.app/Contents/Helpers/LibreOffice.app" ]
core_id=$(plutil -extract CFBundleIdentifier raw -o - "$coreapp/Contents/Info.plist")
office_id=$(plutil -extract CFBundleIdentifier raw -o - "$officeapp/Contents/Info.plist")
[ "$core_id" != "$office_id" ]
mkdir -m 700 "$lease"
env PATH=/usr/bin:/bin "$coreapp/Contents/MacOS/Tabrilo" --edition-lease-check "$lease" hold > "$evidence/core-lease.txt" &
lease_pid=$!
for attempt in 1 2 3 4 5; do
    [ -s "$evidence/core-lease.txt" ] && break
    sleep 1
done
[ "$(cat "$evidence/core-lease.txt")" = owned ]
env PATH=/usr/bin:/bin "$officeapp/Contents/MacOS/Tabrilo" --edition-lease-check "$lease" try > "$evidence/office-occupied.txt"
[ "$(cat "$evidence/office-occupied.txt")" = occupied ]
touch "$lease/finish"
wait "$lease_pid"
lease_pid=
env PATH=/usr/bin:/bin "$officeapp/Contents/MacOS/Tabrilo" --edition-lease-check "$lease" try > "$evidence/office-owns.txt"
[ "$(cat "$evidence/office-owns.txt")" = owned ]
jq -n --arg core "$core_id" --arg office "$office_id" --arg source "$(plutil -extract source raw -o - "$core/review.json")" \
    '{manualEditionSelection:"core to office",coreIdentity:$core,officeIdentity:$office,source:$source,corePreserved:true,simultaneousLeaseRefused:true,leaseTransferredAfterExit:true}' > "$evidence/result.json"
printf '%s\n' "$evidence/result.json"
