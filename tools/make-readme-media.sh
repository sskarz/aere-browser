#!/bin/bash
# Turns the clips ReadmeMediaE2ETests recorded (dist/readme-media/*.mp4 + hero PNGs) into the README's
# GIFs and stills in docs/media/. Record first:
#   TEST_RUNNER_AERE_RECORD_README=1 tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/ReadmeMediaE2ETests"
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/dist/readme-media"
OUT="$ROOT/docs/media"
WIDTH="${WIDTH:-720}"
FPS="${FPS:-15}"
command -v ffmpeg >/dev/null || { echo "ffmpeg is needed (brew install ffmpeg)" >&2; exit 1; }
[ -d "$SRC" ] || { echo "No $SRC: record the clips first (see the top of this script)" >&2; exit 1; }
mkdir -p "$OUT"
for clip in "$SRC"/*.mp4; do
    name="$(basename "$clip" .mp4)"
    ffmpeg -v error -y -i "$clip" -filter_complex \
        "fps=$FPS,scale=$WIDTH:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle" \
        "$OUT/$name.gif"
    echo "$OUT/$name.gif $(du -h "$OUT/$name.gif" | cut -f1)"
done
for still in "$SRC"/hero-*.png; do
    sips -Z 1600 "$still" --out "$OUT/$(basename "$still")" >/dev/null
    echo "$OUT/$(basename "$still") $(du -h "$OUT/$(basename "$still")" | cut -f1)"
done
