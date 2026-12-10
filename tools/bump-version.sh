#!/bin/zsh
# Edits the VERSION file (the marketing version of the Release build). Does not commit anything.
#
#   tools/bump-version.sh patch     1.0.0 -> 1.0.1
#   tools/bump-version.sh minor     1.0.1 -> 1.1.0
#   tools/bump-version.sh major     1.1.0 -> 2.0.0
#   tools/bump-version.sh 1.4.2     sets it exactly
#
# The build number needs no bump: tools/make-aere-browser-dmg.sh uses `git rev-list --count HEAD` (+ 576 on the squashed public history).
set -euo pipefail

ROOT="${0:A:h:h}"
FILE="$ROOT/VERSION"
[[ $# -eq 1 ]] || { echo "usage: $0 <major|minor|patch|x.y.z>" >&2; exit 64; }

current="$(head -n1 "$FILE" 2>/dev/null | tr -d '[:space:]' || true)"
[[ "$current" =~ '^([0-9]+)\.([0-9]+)\.([0-9]+)$' ]] || { echo "error: $FILE does not hold x.y.z (got '$current')" >&2; exit 1; }
major=$match[1]; minor=$match[2]; patch=$match[3]

case "$1" in
  major) next="$((major + 1)).0.0" ;;
  minor) next="$major.$((minor + 1)).0" ;;
  patch) next="$major.$minor.$((patch + 1))" ;;
  *)
    [[ "$1" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo "error: '$1' is not major, minor, patch or x.y.z" >&2; exit 64; }
    next="$1" ;;
esac

print -r -- "$next" > "$FILE"
echo "VERSION: $current -> $next (not committed)"
