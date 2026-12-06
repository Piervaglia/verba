#!/bin/sh
# Builds the copy given to friends and lays out the website that hands it out:
#
#   NOTES="What changed" scripts/release.sh     (SITE_URL defaults to https://verba-talk.vercel.app)
#
# leaves in dist/site/ everything to upload, as it is, to any static host:
#   index.html    the page people open (from site/index.html)
#   install.sh    what the one line on that page runs
#   Verba.zip     the app
#   version.json  what installed copies check for updates, with the zip's signature
#
# The app is not notarized (that costs 99 $ a year). A copy fetched by curl, or by the app
# itself, carries no quarantine and opens normally; one downloaded through a browser would be
# blocked until the user allows it in System Settings. Hence the one line in Terminal.
#
# Updates are signed with a key kept in ~/.detta-release-key (made on the first release).
# Keep a copy of that file somewhere safe and private: without it, installed copies can no
# longer be updated; with it, anyone could.
set -eu
cd "$(dirname "$0")/.."

# The permanent address: every installed copy looks for updates here, so it never changes.
SITE_URL="${SITE_URL:-https://verba-talk.vercel.app}"
SITE_URL="${SITE_URL%/}"
# Installed copies fetch code from here and run it with Microphone and Accessibility, so only
# an encrypted address. ALLOW_HTTP=1 is for a test on this Mac (http://127.0.0.1:…) only.
case "$SITE_URL" in
    https://*) ;;
    *) [ "${ALLOW_HTTP:-}" = 1 ] || { echo "SITE_URL must start with https://" >&2; exit 1; } ;;
esac
BUILD="$(date +%Y%m%d%H%M)"
VERSION="${VERSION:-$(date +%Y.%-m.%-d)}"
NOTES="${NOTES:-}"
KEY="${DETTA_RELEASE_KEY:-$HOME/.detta-release-key}"

if [ ! -f "$KEY" ]; then
    echo "First release: making the signing key in $KEY. Back it up somewhere private."
    swift scripts/sign_update.swift keygen "$KEY" >/dev/null
fi
PUBLIC="$(swift scripts/sign_update.swift public "$KEY")"

# Nothing personal ships: names from your dictionary, your company, colleagues.
scripts/check_private.sh

VERSION="$VERSION" BUILD="$BUILD" UPDATE_URL="$SITE_URL" UPDATE_KEY="$PUBLIC" scripts/build_app.sh

OUT=dist/site
rm -rf "$OUT"
mkdir -p "$OUT"
ditto -c -k --keepParent build/Verba.app "$OUT/Verba.zip"
SIGNATURE="$(swift scripts/sign_update.swift sign "$KEY" "$OUT/Verba.zip")"
sed "s#__SITE_URL__#$SITE_URL#g" scripts/install.sh > "$OUT/install.sh"
sed -e "s#__SITE_URL__#$SITE_URL#g" -e "s#__VERSION__#$VERSION#g" site/index.html > "$OUT/index.html"
[ -f site/robots.txt ] && cp site/robots.txt "$OUT/"
# Written by Python so quotes or line breaks in the notes cannot break the file every
# installed copy reads.
VERSION="$VERSION" BUILD="$BUILD" NOTES="$NOTES" SIGNATURE="$SIGNATURE" python3 -c '
import json, os
print(json.dumps({k.lower(): os.environ[k] for k in ("VERSION", "BUILD", "NOTES", "SIGNATURE")}, indent=2, ensure_ascii=False))
' > "$OUT/version.json"

# Once more on what will actually be uploaded, the app inside included.
rm -rf dist/check && mkdir -p dist/check && ditto -x -k "$OUT/Verba.zip" dist/check
cp -R dist/check/Verba.app dist/Verba.app && rm -rf dist/check
scripts/check_private.sh "$OUT" || { rm -rf "$OUT" dist/Verba.app; exit 1; }
rm -rf dist/Verba.app

SIZE=$(du -h "$OUT/Verba.zip" | cut -f1)
echo
echo "Ready in $OUT ($SIZE zip, version $VERSION, build $BUILD, signed)."
echo "Upload that folder to $SITE_URL. People install with:"
echo "  curl -fsSL $SITE_URL/install.sh | sh"
