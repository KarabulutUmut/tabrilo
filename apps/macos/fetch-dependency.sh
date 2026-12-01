#!/bin/sh
# Callers verify the pinned digest before using the downloaded file.
set -eu
url=$1
output=$2
timeout=$3
download() {
    curl --fail --location --silent --show-error --proto '=https' --proto-redir '=https' \
        --retry 2 --max-time "$timeout" --output "$output" --write-out '%{http_code}' "$1"
}
status=$(download "$url") && exit 0
case "$status:$url" in
    618:https://github.com/*/releases/download/*)
        # Request a fresh asset redirect when a cache returns an expired signed URL.
        download "$url?tabrilo_retry=$(date +%s)" >/dev/null ;;
    *) echo "Dependency download failed (HTTP $status)." >&2; exit 1 ;;
esac
