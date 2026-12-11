#!/bin/sh
# Use Sparkle itself on the exact round-tripped review ZIP. No Keychain access or feed service.
set -eu
umask 077
r=$1
[ "$(jq -er .channel "$r")" = review ]
[ "$(jq -er .publisherMode "$r")" = ad-hoc ]
asset=$(jq -er .archive "$r")
v=$(jq -er .version "$r")
[ "$asset" = "Tabrilo-$v-macos-arm64.zip" ]
zip="$(dirname "$r")/$asset"
hash=$(shasum -a 256 "$zip" | cut -d' ' -f1)
[ "$hash" = "$(jq -er .sha256 "$r")" ]
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/keys"
xcrun swiftc apps/macos/Tests/RehearsalKey.swift -o "$work/keygen"
"$work/keygen" "$work/keys"
sh apps/macos/restore-runtime.sh sparkle "$work/sparkle"
sign="$work/sparkle/bin/sign_update"
seed="$work/keys/test-seed"
signature=$("$sign" -p --ed-key-file "$seed" "$zip")
"$sign" --verify --ed-key-file "$seed" "$zip" "$signature"
build=$(jq -er .build "$r")
url="https://release.invalid/v$v/$asset"
cat > "$work/feed.xml" <<XML
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:channel>rehearsal-core-arm64</sparkle:channel><sparkle:version>$build</sparkle:version>
<sparkle:shortVersionString>$v</sparkle:shortVersionString><sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
<enclosure url="$url" length="$(stat -f%z "$zip")" sparkle:edSignature="$signature" type="application/zip" />
</item></channel></rss>
XML
"$sign" --ed-key-file "$seed" "$work/feed.xml"
"$sign" --verify --ed-key-file "$seed" "$work/feed.xml"
feed=$(shasum -a 256 "$work/feed.xml" | cut -d' ' -f1)
sed 's/rehearsal-core-arm64/rehearsal-core-x8664/' "$work/feed.xml" > "$work/changed.xml"
if "$sign" --verify --ed-key-file "$seed" "$work/changed.xml"; then exit 1; fi
jq --arg feed "$feed" --arg url "$url" --arg signature "$signature" --arg public "$(cat "$work/keys/public")"    '{purpose:"native-signature-rehearsal",platform,source,version,build,architecture,minimumOS,publisherMode,cdhash,assetSHA256:.sha256,
     channel:"rehearsal-core-arm64",url:$url,feedSHA256:$feed,publicKey:$public,archiveSignature:$signature}' "$r" > signature-test.json
