#!/bin/bash
# Puts the README's two stills (dist/readme-media/hero-*.png, made by ReadmeMediaE2ETests) into docs/media/. The README
# has no recordings of the app (the owner's call, 2026-12-23: they go out of date with every change). Take the stills first:
#   TEST_RUNNER_AERE_RECORD_README=1 tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/ReadmeMediaE2ETests/testHeroStills"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/dist/readme-media"
OUT="$ROOT/docs/media"
[ -d "$SRC" ] || { echo "No $SRC: take the stills first (see the top of this script)" >&2; exit 1; }
mkdir -p "$OUT"
for still in "$SRC"/hero-light.png "$SRC"/hero-dark.png; do
    sips -Z 1600 "$still" --out "$OUT/$(basename "$still")" >/dev/null
    echo "$OUT/$(basename "$still") $(du -h "$OUT/$(basename "$still")" | cut -f1)"
done
