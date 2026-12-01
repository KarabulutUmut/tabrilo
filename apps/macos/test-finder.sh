#!/bin/sh
set -eu
case "$#" in
    1) TABRILO_TEST_CLIPBOARD=0 ;;
    2) [ "$2" = --replace-test-clipboard ] || exit 2; TABRILO_TEST_CLIPBOARD=1 ;;
    *) echo "Pass the absolute app path and optionally --replace-test-clipboard" >&2; exit 2 ;;
esac
export TABRILO_TEST_CLIPBOARD
case "$1" in /*.app) ;; *) exit 2;; esac
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
dir="$root/artifacts/macos-finder"
mkdir -p "$dir"
work=$(mktemp -d "$dir/run.XXXXXXXX")
cp "$root/tests/macos/FinderGesture.swift" "$work/main.swift"
xcrun swiftc -O "$work/main.swift" "$root/apps/macos/Sources/ReviewBackground.swift" -o "$work/FinderGesture"
"$work/FinderGesture" "$1" "$work" > "$work/desktop.log" 2>&1 || {
    cat "$work/desktop.log" >&2; exit 1;
}
cat "$work/desktop.log"
printf 'Finder evidence: %s\n' "$work"
