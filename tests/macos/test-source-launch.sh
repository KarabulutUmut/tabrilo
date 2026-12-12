#!/bin/sh
# A fresh hosted user owns this LaunchServices session. Never signal another copy.
set -eu
[ "$RUNNER_ENVIRONMENT" = github-hosted ] && [ "$GITHUB_ACTIONS" = true ] || exit 2
app="$PWD/artifacts/development.noindex/core/Tabrilo.app"
open artifacts/development.noindex/core/Tabrilo.app
for i in 1 2 3 4 5; do
    if pid=$(/usr/bin/pgrep -x -u "$(id -u)" Tabrilo); then break; fi
    sleep 1
done
[ "$(ps -p "$pid" -o comm=)" = "$app/Contents/MacOS/Tabrilo" ] || exit 1
if sh apps/macos/build.sh > "$RUNNER_TEMP/running.log" 2>&1; then exit 1; fi
grep -F 'quit Tabrilo from the menu bar' "$RUNNER_TEMP/running.log"
kill -TERM "$pid"
for i in 1 2 3 4 5; do
    if ! kill -0 "$pid" 2>/dev/null; then exit 0; fi
    sleep 1
done
exit 1
