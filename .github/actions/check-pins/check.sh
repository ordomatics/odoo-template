#!/bin/bash
# Refuses a submodule pin that goes backwards from the released one (main's):
# older code on the production database erases the data of fields it lacks.
# On purpose: a commit with the trailer "Backward-Pin: <path>".
set -euo pipefail

base="${1:-origin/main}"
git rev-parse -q --verify "$base^{commit}" >/dev/null || { echo "No $base yet: nothing to compare with."; exit 0; }
allowed=$(git log "$base..HEAD" --format='%(trailers:key=Backward-Pin,valueonly)')

bad=0
while read -r oldmode newmode old new status path; do
  [ "$oldmode $newmode" = ":160000 160000" ] || continue
  if grep -qxF -- "$path" <<<"$allowed"; then echo "⚠️  $path: not checked (Backward-Pin)"; continue; fi
  # In its own checkout, which holds the credentials.
  if [ "$(git -C "$path" rev-parse --is-shallow-repository)" = true ]; then
    git -C "$path" fetch -q --unshallow origin
  fi
  for sha in "$old" "$new"; do
    git -C "$path" cat-file -e "$sha^{commit}" 2>/dev/null || git -C "$path" fetch -q origin "$sha" || true
  done
  if git -C "$path" merge-base --is-ancestor "$old" "$new" 2>/dev/null; then
    echo "✅ $path: ${old::8} → ${new::8}"
  else
    lost=$(git -C "$path" rev-list --count "$new..$old" 2>/dev/null || echo "an unknown number of")
    echo "❌ $path: ${old::8} → ${new::8} loses $lost released commit(s)"
    bad=1
  fi
done < <(git diff --raw --no-abbrev "$base" HEAD)

[ "$bad" = 0 ] || { echo "Pin the newer commit, or say it is meant: a commit with the trailer \"Backward-Pin: <path>\"."; exit 1; }
