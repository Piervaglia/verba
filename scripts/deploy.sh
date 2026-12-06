#!/bin/sh
# Puts dist/site (made by scripts/release.sh) online at the permanent address.
# Checks first that the Vercel CLI is logged into the right account and team.
set -eu
cd "$(dirname "$0")/../dist/site"
SCOPE="${VERCEL_SCOPE:-piervaglia}"
PROJECT="${VERCEL_PROJECT:-verba-talk}"
VERCEL="npx --yes vercel@latest"

echo "Vercel account: $($VERCEL whoami 2>/dev/null | tail -1)"
$VERCEL teams ls 2>&1 | grep -Eq "(^|[[:space:]])$SCOPE[[:space:]]" || { echo "Not logged into the team $SCOPE: run '$VERCEL login'." >&2; exit 1; }
$VERCEL link --yes --project "$PROJECT" --scope "$SCOPE" >/dev/null
# The link drops a token file and a .gitignore here: neither may be uploaded.
rm -f .env.local .gitignore
printf '.vercel\n.env*\n' > .vercelignore
$VERCEL deploy --prod --yes --scope "$SCOPE" | tail -1
