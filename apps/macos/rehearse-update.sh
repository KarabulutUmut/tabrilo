#!/bin/sh
# Isolate the installed-update channel. Migration uses the receipt-verified 0.2.2 payload.
# The Ed25519 seed never enters the bundle, feed directory, arguments or logs.
set -eu
umask 077
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$root"
source_app=${1:?Pass the absolute path to a review Tabrilo.app}
scenario=${2:-migration}
predecessor=${3:-"$root/artifacts/package/macos/3fcf7a2bb347b63e1a9469f043bed1e053fd8e10/core"}
case "$scenario" in migration|schedule|redirect|accept|tampered|truncated|cancel|wrong-edition|wrong-arch|wrong-os|stale) ;; *) exit 2;; esac
review_version=$(plutil -extract CFBundleShortVersionString raw -o - "$source_app/Contents/Info.plist")
edition=$(plutil -extract TabriloEdition raw -o - "$source_app/Contents/Info.plist")
[ "$edition" = core ]
[ "$(plutil -extract TabriloRenderer raw -o - "$source_app/Contents/Info.plist")" = bundled ]
codesign --verify --deep --strict "$source_app"
run=$(uuidgen | tr '[:upper:]' '[:lower:]')
id="com.karabulutumut.tabrilo.rehearsal.$edition.$run"
channel="rehearsal-$edition-arm64"
work=$(mktemp -d "${TMPDIR:-/tmp}/tabrilo-update.XXXXXXXX")
evidence="$root/artifacts/macos/rehearsals/$run"
destination=
owned_state=
owned_engine=
server=
cleanup() {
    if [ -n "$server" ]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
    if [ -x "$work/consent" ]; then "$work/consent" "$id" quit cleanup >/dev/null 2>&1 || true; fi
    if [ -n "$owned_engine" ] && [ "$owned_engine" = "$HOME/Library/Application Scripts/$id.office-worker" ]; then rm -rf "$owned_engine"; fi
    if [ "$owned_state" = "$HOME/Library/Application Support/$id" ]; then
        defaults delete "$id" >/dev/null 2>&1 || true
        rm -rf "$owned_state"
    fi
    if [ -n "$destination" ]; then rm -rf "$destination"; fi
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$evidence" "$work/feed" "$work/keys" "$work/new" "$HOME/Applications"
destination=$(mktemp -d "$HOME/Applications/.tabrilo-rehearsal.XXXXXXXX")
state="$HOME/Library/Application Support/$id"
mkdir "$state"
owned_state=$state
printf 'Rehearsal %s, %s\nInstallation %s\nEvidence %s\n' "$edition" "$scenario" "$destination" "$evidence"
xcrun swiftc apps/macos/Tests/RehearsalKey.swift -o "$work/keygen"
"$work/keygen" "$work/keys"
xcrun swiftc apps/macos/Tests/UpdateConsent.swift -o "$work/consent"
if [ "$scenario" != schedule ]; then "$work/consent" "$id" preflight desktop; fi
sh apps/macos/restore-runtime.sh sparkle "$work/sparkle"
sign="$work/sparkle/bin/sign_update"
# Port zero reserves an unused loopback port atomically. Serve only this
# operation's public appcast and archive directory.
python3 -I -u - "$work/feed" "$scenario" >"$work/server.log" 2>&1 <<'PY' &
import functools, http.server, os, sys, time
class Feed(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if sys.argv[2] == 'redirect' and self.path.endswith('.zip'):
            self.send_response(302)
            self.send_header('Location', '/forbidden-transfer')
            self.end_headers()
        else:
            super().do_GET()
    def list_directory(self, path):
        self.send_error(404)
    def copyfile(self, source, output):
        while data := source.read(131072):
            output.write(data)
            if sys.argv[2] == 'cancel':
                time.sleep(.025)
server = http.server.ThreadingHTTPServer(('127.0.0.1',0), functools.partial(Feed,directory=sys.argv[1]))
print(server.server_port, flush=True)
server.serve_forever()
PY
server=$!
for attempt in 1 2 3 4 5; do [ -s "$work/server.log" ] && break; sleep 1; done
port=$(head -1 "$work/server.log")
case "$port" in ''|*[!0-9]*) exit 1;; esac
base="http://127.0.0.1:$port"
old=10001
new=10002
set_identity() {
    app=$1; build=$2
    p="$app/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "$id" "$p"
    plutil -replace CFBundleVersion -string "$build" "$p"
    plutil -replace CFBundleShortVersionString -string "$3" "$p"
    plutil -replace TabriloChannel -string rehearsal "$p"
    plutil -insert SUFeedURL -string "$base/feed.xml" "$p"
    plutil -insert SUPublicEDKey -string "$(cat "$work/keys/public")" "$p"
    plutil -insert NSAppTransportSecurity -dictionary "$p"
    plutil -insert NSAppTransportSecurity.NSAllowsLocalNetworking -bool YES "$p"
    worker="$app/Contents/Helpers/OfficeWorker.app"
    plutil -replace CFBundleIdentifier -string "$id.office-worker" "$worker/Contents/Info.plist"
    codesign --force --sign - --entitlements apps/macos/office-worker.entitlements "$worker"
    printf '%s\n' "$build" > "$app/Contents/Resources/rehearsal-build"
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"
}
old_version=0.2.2
if [ "$scenario" = migration ]; then
    old=$(plutil -extract build raw -o - "$predecessor/review.json")
    new=$(plutil -extract CFBundleVersion raw -o - "$source_app/Contents/Info.plist")
    [ "$new" -gt "$old" ]
    [ "$(plutil -extract version raw -o - "$predecessor/review.json")" = "$old_version" ]
    mkdir "$work/old"
    python3 -IB - "$root/apps/macos" "$predecessor" "$work/old" <<'PYOLD'
from pathlib import Path
import sys
sys.path.insert(0, sys.argv[1])
from promote_review import extract
extract(Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve())
PYOLD
    [ ! -e "$work/old/Tabrilo.app/Contents/Helpers/OfficeWorker.app/Contents/Helpers" ]
    shasum -a 256 "$work/old/Tabrilo.app/Contents/MacOS/Tabrilo" "$source_app/Contents/MacOS/Tabrilo" > "$evidence/source-executables.txt"
    ditto "$work/old/Tabrilo.app" "$destination/Tabrilo.app"
else
    ditto "$source_app" "$destination/Tabrilo.app"
fi
set_identity "$destination/Tabrilo.app" "$old" "$old_version"
ditto "$source_app" "$work/new/Tabrilo.app"
set_identity "$work/new/Tabrilo.app" "$new" "$review_version"
testbin="$destination/Tabrilo.app/Contents/MacOS/Tabrilo"
permission_receipt() {
    open -g -n --stdout "$1" "$destination/Tabrilo.app" --args --rehearsal-permissions
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        if grep -Eq '^Accessibility=(true|false) InputMonitoring=(true|false)$' "$1" 2>/dev/null; then return 0; fi
        sleep 1
    done
    echo "The launched test app did not emit a permission receipt." >&2
    return 1
}
permission_receipt "$evidence/permissions-before.txt"
if [ "$scenario" = migration ]; then
    [ "$edition" = core ]
    engine_dir="$HOME/Library/Application Scripts/$id.office-worker"
    mkdir -m 700 "$engine_dir"
    owned_engine=$engine_dir
    legacy=$(defaults read com.karabulutumut.tabrilo.core OfficeRendererBundle)
    ditto "$legacy" "$engine_dir/LibreOffice.app"
    "$testbin" --select-office-engine "$engine_dir/LibreOffice.app"
fi
old_hash=$(shasum -a 256 "$testbin" | cut -d' ' -f1)
new_hash=$(shasum -a 256 "$work/new/Tabrilo.app/Contents/MacOS/Tabrilo" | cut -d' ' -f1)
[ "$old_hash" != "$new_hash" ]
if [ "$scenario" = migration ]; then
    env -u TABRILO_CHECK_OFFICE_ENGINE PATH=/usr/bin:/bin "$testbin" --office-check "$root/tests/fixtures" "$evidence/before" > "$evidence/office-before.txt"
    test -s "$evidence/before/fixture.pdf"
    mv "$engine_dir/LibreOffice.app" "$engine_dir/offline.app"
fi
printf '%s\n' 'Synthetic preserved export.' > "$destination/export.txt"
jq -n --arg path "$destination/export.txt" '{version:3,shortcuts:{wheel:"Primary+Shift+J"},modeKeys:["Alt","Ctrl","Shift"],appearance:"Dark",useTray:true,keepHistory:true,checkUpdatesOnStartup:false,recent:[{operation:"convert.pdf",path:$path,created:"2026-01-01T00:00:00Z"}]}' > "$state/preferences.json"
prefs=$(shasum -a 256 "$state/preferences.json")
expected=$(shasum -a 256 "$destination/export.txt")
archive="Tabrilo-$channel-$new.zip"
ditto -c -k --sequesterRsrc --keepParent "$work/new/Tabrilo.app" "$work/feed/$archive"
attributes=$("$sign" --ed-key-file "$work/keys/test-seed" "$work/feed/$archive")
item_channel="$channel"
item_version="$new"
minimum_os=15.0
case "$scenario" in
    tampered) printf 'tampered' >> "$work/feed/$archive";;
    truncated) /usr/bin/truncate -s 1048576 "$work/feed/$archive";;
    wrong-edition) if [ "$edition" = core ]; then item_channel=rehearsal-office-arm64; else item_channel=rehearsal-core-arm64; fi;;
    wrong-arch) item_channel="rehearsal-$edition-x86_64";;
    wrong-os) minimum_os=99.0;;
    stale|schedule) item_version="$old";;
esac
cat > "$work/feed/feed.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
<title>Isolated Tabrilo native update</title><item><title>Tabrilo $edition $review_version</title>
<sparkle:version>$item_version</sparkle:version><sparkle:shortVersionString>$review_version</sparkle:shortVersionString>
<sparkle:channel>$item_channel</sparkle:channel><sparkle:minimumSystemVersion>$minimum_os</sparkle:minimumSystemVersion>
<enclosure url="$base/$archive" $attributes type="application/octet-stream"/></item></channel></rss>
XML
"$sign" --ed-key-file "$work/keys/test-seed" "$work/feed/feed.xml"
"$sign" --verify --ed-key-file "$work/keys/test-seed" "$work/feed/feed.xml"
cp "$work/feed/feed.xml" "$evidence/"
if [ "$scenario" = schedule ]; then
    # Backdate only this ephemeral domain so the real daily Sparkle timer expires in seconds.
    requests() { awk '/"GET \/feed.xml HTTP/{n++} END{print n+0}' "$work/server.log"; }
    wait_request() {
        for attempt in $(seq 1 25); do [ "$(requests)" -gt "$1" ] && return; sleep 1; done
        echo "Expected a scheduled feed request" >&2; return 1
    }
    open -n "$destination/Tabrilo.app"
    sleep 5
    [ "$(requests)" = 0 ]
    "$work/consent" "$id" quit cleanup
    jq '.checkUpdatesOnStartup=true' "$state/preferences.json" > "$work/opted-in.json"
    cp "$work/opted-in.json" "$state/preferences.json"
    open -n "$destination/Tabrilo.app"
    wait_request 0
    "$work/consent" "$id" quit cleanup
    before=$(requests)
    defaults write "$id" SULastCheckTime -date "$(date -u -v-1d -v+9S '+%Y-%m-%dT%H:%M:%SZ')"
    open -n "$destination/Tabrilo.app" --args --rehearsal-scheduler
    sleep 2
    [ "$(requests)" = "$before" ]
    wait_request "$before"
    ! grep -q '"GET .*\.zip HTTP' "$work/server.log" || exit 1
    cp "$work/server.log" "$evidence/schedule.log"
    echo "Verified opt-out, startup request and Sparkle scheduled request without downloading an archive."
    exit 0
fi
open -n "$destination/Tabrilo.app" --args --check-update
expected_ui=reject
case "$scenario" in migration) expected_ui=accept;; accept|cancel) expected_ui=$scenario;; stale|wrong-edition|wrong-arch) expected_ui=current;; wrong-os) expected_ui=os;; esac
if ! "$work/consent" "$id" "$new" "$expected_ui" > "$evidence/consent.txt"; then
    cat "$evidence/consent.txt"; exit 1
fi
cat "$evidence/consent.txt"
if [ "$scenario" = redirect ]; then
    grep -q 'GET .*\.zip HTTP.* 302 ' "$work/server.log"
    if grep -q 'GET /forbidden-transfer' "$work/server.log"; then exit 1; fi
    cp "$work/server.log" "$evidence/redirect.log"
fi
actual=$(plutil -extract CFBundleVersion raw -o - "$destination/Tabrilo.app/Contents/Info.plist")
if [ "$scenario" = cancel ]; then
    [ "$actual" = "$old" ]
    [ "$expected" = "$(shasum -a 256 "$destination/export.txt")" ]
    [ "$old_hash" = "$(shasum -a 256 "$testbin" | cut -d' ' -f1)" ]
    printf '%s\n' "Cancelled transfer left build $old installed." > "$evidence/interruption.txt"
    "$work/consent" "$id" quit cleanup
    open -n "$destination/Tabrilo.app" --args --check-update
    "$work/consent" "$id" "$new" accept > "$evidence/retry-consent.txt"
    actual=$(plutil -extract CFBundleVersion raw -o - "$destination/Tabrilo.app/Contents/Info.plist")
fi
case "$scenario" in migration|accept|cancel) [ "$actual" = "$new" ];; *) [ "$actual" = "$old" ];; esac
[ "$(cat "$destination/Tabrilo.app/Contents/Resources/rehearsal-build")" = "$actual" ]
[ "$expected" = "$(shasum -a 256 "$destination/export.txt")" ]
jq -e --arg path "$destination/export.txt" '.appearance=="Dark" and any(.recent[]; .path==$path)' "$state/preferences.json" >/dev/null
actual_hash=$(shasum -a 256 "$testbin" | cut -d' ' -f1)
if [ "$actual" = "$new" ]; then
    [ "$actual_hash" = "$new_hash" ]
    [ "$(plutil -extract CFBundleShortVersionString raw -o - "$destination/Tabrilo.app/Contents/Info.plist")" = "$review_version" ]
else
    [ "$actual_hash" = "$old_hash" ]
fi
permission_receipt "$evidence/permissions-after.txt"
if [ -n "$owned_engine" ]; then
    [ "$(defaults read "$id" OfficeRendererBundle)" = "$engine_dir/LibreOffice.app" ]
fi
[ "$prefs" = "$(shasum -a 256 "$state/preferences.json")" ]
if [ "$actual" = "$new" ]; then
    env -u TABRILO_CHECK_OFFICE_ENGINE PATH=/usr/bin:/bin "$testbin" --office-check "$root/tests/fixtures" "$evidence/after" > "$evidence/office-after.txt"
    test -s "$evidence/after/fixture.pdf"
fi
codesign --verify --deep --strict "$destination/Tabrilo.app"
jq -n --arg id "$id" --arg edition "$edition" --arg scenario "$scenario" --arg build "$actual" --arg install "$destination" \
  --arg oldSha256 "$old_hash" --arg installedSha256 "$actual_hash" --argjson servedBytes "$(stat -f%z "$work/feed/$archive")" \
  --arg source "$(plutil -extract TabriloSourceRevision raw -o - "$source_app/Contents/Info.plist")" \
  '{id:$id,edition:$edition,scenario:$scenario,installedBuild:$build,install:$install,source:$source,oldExecutableSHA256:$oldSha256,installedExecutableSHA256:$installedSha256,servedBytes:$servedBytes}' > "$evidence/result.json"
# Remove only this run's verified app and retain the synthetic state/exports.
"$work/consent" "$id" quit cleanup
[ "$(plutil -extract CFBundleIdentifier raw -o - "$destination/Tabrilo.app/Contents/Info.plist")" = "$id" ]
rm -rf "$destination/Tabrilo.app"
[ -s "$state/preferences.json" ]
[ "$expected" = "$(shasum -a 256 "$destination/export.txt")" ]
printf '%s\n' "Isolated removal preserved state and export." > "$evidence/removal.txt"
cat "$evidence/result.json"
