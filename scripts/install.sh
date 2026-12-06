#!/bin/sh
# Installs Verba. Run with:  curl -fsSL __SITE_URL__/install.sh | sh
#
# Downloads the app, puts it in Applications and opens it. Nothing else: no admin password,
# nothing running in the background besides Verba itself. To remove it later, drag
# Verba from Applications to the Bin.
#
# Everything is inside main, called on the last line: if the download of this script is cut
# short, the shell has nothing half-written to run.
set -eu

main() {
    SITE="${DETTA_SITE:-__SITE_URL__}"
    APP="/Applications/Verba.app"
    ID="com.pierluigivagliante.detta"

    say() { printf '\n  %s\n' "$1"; }

    major=$(sw_vers -productVersion | cut -d. -f1)
    if [ "$major" -lt 26 ]; then
        say "Verba needs macOS 26 (Tahoe) or newer. This Mac has $(sw_vers -productVersion)."
        exit 1
    fi
    if [ "$(uname -m)" != "arm64" ]; then
        say "Verba needs a Mac with Apple silicon (M1 or newer)."
        exit 1
    fi
    [ -w /Applications ] || APP="$HOME/Applications/Verba.app"
    mkdir -p "$(dirname "$APP")"

    if [ -d "$APP" ]; then
        other=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || echo unknown)
        if [ "$other" != "$ID" ]; then
            say "There is already a different app called Verba in $(dirname "$APP"). Move it away and run this again."
            exit 1
        fi
    fi

    say "Downloading Verba…"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL "$SITE/Verba.zip" -o "$tmp/Verba.zip"
    ditto -x -k "$tmp/Verba.zip" "$tmp/unzipped"
    [ -d "$tmp/unzipped/Verba.app" ] || { say "The download looks broken. Try again in a minute."; exit 1; }

    # Copied next to the old one first: a failure here leaves the old app untouched.
    rm -rf "$APP.new"
    ditto "$tmp/unzipped/Verba.app" "$APP.new"
    xattr -dr com.apple.quarantine "$APP.new" 2>/dev/null || true

    # A copy that is running goes first, or the new one cannot start.
    pkill -x Verba 2>/dev/null || true
    tries=0
    while pgrep -x Verba >/dev/null 2>&1 && [ "$tries" -lt 25 ]; do sleep 0.2; tries=$((tries + 1)); done

    rm -rf "$APP.old"
    [ -d "$APP" ] && mv "$APP" "$APP.old"
    mv "$APP.new" "$APP"
    rm -rf "$APP.old"
    open "$APP"

    say "Done. Verba is open: follow the welcome window. You can close this Terminal."
    echo
}

main "$@"
