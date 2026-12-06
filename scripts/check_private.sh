#!/bin/sh
# Stops a release that still carries personal words: names from your own dictionary, your
# company, colleagues. The list lives OUTSIDE the repo (one word per line, # for comments),
# so the list itself is never shared:
#   ~/.detta-private-words   (or the file in DETTA_PRIVATE_WORDS)
# Usage: scripts/check_private.sh [extra folder to scan, e.g. dist/site]
set -eu
cd "$(dirname "$0")/.."
LIST="${DETTA_PRIVATE_WORDS:-$HOME/.detta-private-words}"
if [ ! -s "$LIST" ]; then
    echo "No private word list at $LIST: create it (one word per line) before releasing." >&2
    exit 1
fi
words=$(mktemp); trap 'rm -f "$words" "$words.files"' EXIT
grep -v '^[[:space:]]*#' "$LIST" | sed 's/[[:space:]]*$//' | grep -v '^$' > "$words"

# What would be shared: the files git tracks (or everything outside build folders), plus extras.
if git rev-parse --git-dir >/dev/null 2>&1 && [ -n "$(git ls-files)" ]; then
    git ls-files > "$words.files"
else
    find . -type f -not -path './.git/*' -not -path './.build/*' -not -path './build/*' \
        -not -path './DerivedData*' -not -path './dist/*' -not -name 'CLAUDE.local.md' \
        -not -path './archive/LEGGIMI-*' -not -path './archive/PIANO-*' > "$words.files"
fi
for extra in "$@"; do [ -e "$extra" ] && find "$extra" -type f >> "$words.files"; done

found=0
while IFS= read -r file; do
    [ -f "$file" ] || continue
    case "$file" in *.png|*.icns|*.zip|*.wav|*.aiff|*.caf) continue ;; esac
    if hits=$(LC_ALL=C grep -n -i -w -F -f "$words" "$file" 2>/dev/null); then
        echo "$hits" | sed "s|^|$file:|" | cut -c1-160
        found=1
    fi
done < "$words.files"

# The app itself: the words it would carry inside.
for app in build/*.app dist/*.app; do
    bin="$app/Contents/MacOS/$(basename "$app" .app)"
    [ -f "$bin" ] || continue
    hits=$(strings "$bin" | LC_ALL=C grep -i -w -F -f "$words" | sort -u || true)
    if [ -n "$hits" ]; then
        echo "$bin carries: $(echo "$hits" | head -5 | tr '\n' ' ')"
        found=1
    fi
done

if [ "$found" = 1 ]; then
    echo "Personal words found above. Replace them with invented ones, or remove a word from $LIST if it is generic." >&2
    exit 1
fi
echo "No personal words found."
