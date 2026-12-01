#!/bin/sh
# Promote an inspected local review package, or restore a retained review package.
set -eu
[ "$#" -eq 1 ] || { echo "Pass one package directory for the canonical installation." >&2; exit 2; }
exec /usr/bin/python3 -I "$(dirname "$0")/promote_review.py" "$1"
