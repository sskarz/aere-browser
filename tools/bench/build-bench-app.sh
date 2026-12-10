#!/bin/zsh
# Builds the benchmark copy of Aere: Release configuration (optimized, like the shipped app), Dev flavor with the
# ".bench" bundle suffix → "Aere Browser Dev.app" with bundle id com.sanskarthapa.Aere-Browser.dev.bench and its own
# storage ("Aere Browser Dev bench"), so benchmark runs never touch the owner's apps or the test slots' data.
#
#   tools/bench/build-bench-app.sh <dest dir>     → <dest dir>/Aere Browser Dev.app
#
# Never launches the app. tools/bench/cleanup-bench-app.sh removes everything a benchmark run of it leaves behind.
set -euo pipefail
ROOT="${0:A:h:h:h}"
DEST="${1:?usage: build-bench-app.sh <dest dir>}"
DD="${AERE_BENCH_DD:-/tmp/aere-bench-dd}"
cd "$ROOT"
xcodebuild -skipPackagePluginValidation -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DD" \
  AERE_FLAVOR=dev AERE_BUNDLE_SUFFIX=.bench ONLY_ACTIVE_ARCH=YES build | tail -2
APP="$DD/Build/Products/Release/Aere Browser Dev.app"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
[[ "$id" == "com.sanskarthapa.Aere-Browser.dev.bench" ]] || { echo "error: unexpected bundle id $id" >&2; exit 1; }
mkdir -p "$DEST"
rm -rf "$DEST/Aere Browser Dev.app"
ditto "$APP" "$DEST/Aere Browser Dev.app"
echo "$DEST/Aere Browser Dev.app"
