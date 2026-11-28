#!/bin/sh
set -eu
[ "$#" -eq 1 ] || { echo "Pass the absolute path to the review .app" >&2; exit 2; }
case "$1" in /*.app) ;; *) exit 2;; esac
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
dir="$root/artifacts/macos-finder"
mkdir -p "$dir"
work=$(mktemp -d "$dir/run.XXXXXXXX")
xcrun swiftc -O "$root/tests/macos/FinderGesture.swift" -o "$work/FinderGesture"
"$work/FinderGesture" "$1" "$work" > "$work/desktop.log" 2>&1 || {
    cat "$work/desktop.log" >&2; exit 1;
}
cat "$work/desktop.log"
printf 'Finder evidence: %s\n' "$work"
