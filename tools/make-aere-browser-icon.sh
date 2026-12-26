#!/bin/sh
# Regenerates Aere Browser's app icons (Mac and iPhone) and the brand SVG/PNGs.
# Run from the repo root:  tools/make-aere-browser-icon.sh
#
# The mark's geometry is shared with the app ("Aere Browser/Design/AereBrowserMarkGeometry.swift"), so the
# generator is compiled together with it (a plain `swift script.swift` can only take one file).
set -eu
cd "$(dirname "$0")/.."
out="${TMPDIR:-/tmp}/make-aere-browser-icon"
xcrun swiftc -O -parse-as-library \
  tools/make-aere-browser-icon.swift \
  "Aere Browser/Design/AereBrowserMarkGeometry.swift" \
  -o "$out"
"$out"
