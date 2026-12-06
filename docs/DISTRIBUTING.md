# Handing Verba out

Free, without an Apple developer account, to people who are sent a link.

## How it fits together

```
dist/site/                 one folder, uploaded as it is to any static host
├── index.html             the page people open: one line to copy
├── install.sh             what that line runs: download, put in Applications, open
├── Verba.zip              the app (about 11 MB)
├── version.json           what installed copies check, twice a day, for updates
└── robots.txt             keeps search engines out
```

- **Why a line in Terminal.** macOS blocks an app that is not notarized when it was
  downloaded through a browser, because the browser flags the file. `curl` does not flag it,
  so the app opens with no warning. Checked on 28/11/2026: a `curl` download has no
  `com.apple.quarantine` attribute, the same zip flagged as a browser download is rejected.
- **Why updates come from inside the app.** Same reason. The menu bar menu shows "Update to
  x.y…" and one click swaps the app and reopens it. Permissions survive, because the signature
  requirement is the bundle identifier.
- **Who it works for.** macOS 26 or newer, Apple silicon only. The build is arm64.

## Publishing a version

1. Pick the address once. Vercel's free plan works well: deploy the `dist/site` folder as a
   static project and the address is `https://<name>.vercel.app`. This copy lives at
   `https://verba-talk.vercel.app` (project `verba-talk`), the default in `scripts/release.sh`.
2. Build the release with that address baked in:

   ```sh
   SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
   SITE_URL=https://<name>.vercel.app VERSION=2.1.0 NOTES="What changed" \
   scripts/release.sh
   ```

3. Upload `dist/site/` to that address: `scripts/deploy.sh` (checks the Vercel account and team, then deploys).
4. Send the link. Installed copies find the new version on their own within 12 hours.

Every new release needs a higher `VERSION`. The build number is the date and time, and it is
what copies compare.

## Keeping it among friends

- The page carries `noindex` and `robots.txt` says no to every crawler. Only people with the
  link find it.
- The address is the only key. A `*.vercel.app` name nobody can guess is enough; changing it
  later means installed copies stop seeing updates, so pick it once.
- Nothing is collected: no analytics, no accounts. Each person's API key, if any, is their own.

## Before the first release

- Licence: MIT (`LICENSE`), with the original author's line kept.
- Personal words: put the names from your own dictionary, company and colleagues in
  `~/.detta-private-words` (one per line, outside the repo). `scripts/release.sh` runs
  `scripts/check_private.sh` on the source and again on what will be uploaded, app included,
  and stops if any of them is there. Test data uses invented names only.
- `THIRD_PARTY_NOTICES.md` must ship with any copy of the source.
- Screenshots for a page must come from a clean copy (`APP_NAME=VerbaDemo`), never from a
  personal one: History and Dictionary hold real names and dictated text.
