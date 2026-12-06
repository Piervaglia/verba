#!/bin/sh
# Puts build/Verba.app in /Applications and opens it.
#
# Refuses to overwrite an app with another bundle identifier: the notarized
# Detta from Tild is also called Detta.app, and replacing it by accident would
# lose a build that needs no local toolchain to run.
set -eu
cd "$(dirname "$0")/.."

APP_NAME="${APP_NAME:-Verba}"
SRC="build/$APP_NAME.app"
DST="/Applications/$APP_NAME.app"

identifier() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || echo unknown
}

[ -d "$SRC" ] || { echo "No $SRC: run scripts/build_app.sh first." >&2; exit 1; }

if [ -d "$DST" ] && [ "$(identifier "$DST")" != "$(identifier "$SRC")" ]; then
    echo "$DST is another app ($(identifier "$DST")). Move it away first." >&2
    exit 1
fi

# Two copies would both tap the same shortcut, so the running one goes first.
# And it has to be gone, not just told to go: opening the app while the old
# instance is still on its way out fails with LaunchServices error -600.
# Verba was called Detta until November 2026: the old process goes too.
killall "$APP_NAME" Detta 2>/dev/null || true
tries=0
while { pgrep -x "$APP_NAME" || pgrep -x Detta; } >/dev/null 2>&1 && [ "$tries" -lt 25 ]; do
    sleep 0.2
    tries=$((tries + 1))
done

rm -rf "$DST"
ditto "$SRC" "$DST"
# The same app under its old name would tap the same keys: it goes, but only if it is this
# app (same bundle id), never another Detta.
OLD="/Applications/Detta.app"
if [ "$APP_NAME" = Verba ] && [ -d "$OLD" ] && [ "$(identifier "$OLD")" = "$(identifier "$SRC")" ]; then
    rm -rf "$OLD"
    echo "Removed the old $OLD"
fi
open "$DST" || { sleep 2; open "$DST"; }
echo "Installed $DST"
