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
# /tmp is shared by every account: never build from derived data someone else owns or can write (audit SC-2).
if [[ -e "$DD" || -L "$DD" ]] && { [[ -L "$DD" || ! -O "$DD" ]] || [[ -n "$(find "$DD" -maxdepth 0 -perm -0002)" ]]; }; then
  echo "error: $DD is not a folder owned by $(id -un) and closed to others; remove it or set AERE_BENCH_DD" >&2; exit 1
fi
cd "$ROOT"
xcodebuild -skipPackagePluginValidation -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DD" \
  AERE_FLAVOR=dev AERE_BUNDLE_SUFFIX=.bench ONLY_ACTIVE_ARCH=YES ENABLE_CODE_COVERAGE=NO build | tail -2
APP="$DD/Build/Products/Release/Aere Browser Dev.app"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
[[ "$id" == "com.sanskarthapa.Aere-Browser.dev.bench" ]] || { echo "error: unexpected bundle id $id" >&2; exit 1; }
"$ROOT/tools/check-no-coverage.sh" "$APP" >&2  # (2026-12-13) coverage counters skew the numbers
mkdir -p "$DEST"
rm -rf "$DEST/Aere Browser Dev.app"
ditto "$APP" "$DEST/Aere Browser Dev.app"
echo "$DEST/Aere Browser Dev.app"
