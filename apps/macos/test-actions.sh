#!/bin/sh
set -eu
[ "$#" -eq 2 ] && [ "$2" = --replace-test-clipboard ] || {
    echo "Pass an absolute .app path and --replace-test-clipboard. This test replaces the system clipboard and opens a disposable Terminal directory." >&2
    exit 2
}
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
mkdir -p "$root/artifacts/macos/actions"
stage=$(mktemp -d "$root/artifacts/macos/actions/run.XXXXXXXX")
xcrun swiftc "$root/tests/macos/NativeActions.swift" -o "$stage/NativeActions"
"$stage/NativeActions" "$1" "$stage"
printf '%s\n' "$stage/actions.json"
