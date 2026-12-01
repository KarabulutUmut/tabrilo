#!/bin/sh
# Install an independently signed engine from an inspected Office fixture.
set -eu
[ "$#" -eq 1 ] || { echo "Pass the inspected Office review package directory." >&2; exit 2; }
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
exec /usr/bin/python3 -I "$root/apps/macos/install_engine.py" "$1"
