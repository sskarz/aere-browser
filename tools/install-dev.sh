#!/bin/zsh
# Builds an optimized "Aere Browser Dev.app" (Release configuration with the Dev identity: bundle id
# com.sanskarthapa.Aere-Browser.dev, the DEV icon, its own data) and copies it to ~/Applications.
#
#   tools/install-dev.sh                    → ~/Applications/Aere Browser Dev.app
#   tools/install-dev.sh --dest <dir>       → <dir>/Aere Browser Dev.app
#
# The Dev app is a different app from the shipped "Aere Browser" (com.sanskarthapa.Aere-Browser): its own
# Application Support folder ("Aere Browser Dev"), UserDefaults, ~/Library/WebKit/<bundle id>/, Keychain service
# prefix and notification permission, so the two can be installed side by side.
#
# It never launches the app. It refuses to replace a copy that is running (quit it first).
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

DEST="$HOME/Applications"
while (( $# )); do
  case "$1" in
    --dest) DEST="${2:?--dest needs a folder}"; shift 2 ;;
    --dest=*) DEST="${1#--dest=}"; shift ;;
    -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument '$1' (use --dest <dir>)" >&2; exit 64 ;;
  esac
done
DEST="${DEST:A}"

DD="${AERE_DEV_DD:-/tmp/aere-dev-install-dd}"
# /tmp is shared by every account: never build from derived data someone else owns or can write.
if [[ -e "$DD" || -L "$DD" ]] && { [[ -L "$DD" || ! -O "$DD" ]] || [[ -n "$(find "$DD" -maxdepth 0 -perm -0002)" ]]; }; then
  echo "error: $DD is not a folder owned by $(id -un) and closed to others; remove it or set AERE_DEV_DD" >&2; exit 1
fi
NAME="Aere Browser Dev"
EXPECTED_ID="com.sanskarthapa.Aere-Browser.dev"

echo "==> Building $NAME (Release configuration, Dev identity) into $DD"
xcodebuild -project "Aere Browser.xcodeproj" \
  -scheme "Aere Browser" \
  -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$DD" \
  -skipPackagePluginValidation \
  AERE_FLAVOR=dev \
  AERE_BUNDLE_SUFFIX= \
  ONLY_ACTIVE_ARCH=YES \
  ENABLE_CODE_COVERAGE=NO \
  build | tail -3

APP="$DD/Build/Products/Release/$NAME.app"
[[ -d "$APP" ]] || { echo "error: $APP not found" >&2; exit 1; }

plist="$APP/Contents/Info.plist"
id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")"
flavor="$(/usr/libexec/PlistBuddy -c 'Print :AereBuildFlavor' "$plist")"
if [[ "$id" != "$EXPECTED_ID" || "$flavor" != "dev" ]]; then
  echo "error: built app has bundle id '$id' and flavor '$flavor' (expected $EXPECTED_ID / dev)" >&2; exit 1
fi
codesign --verify --deep --strict "$APP"
"$ROOT/tools/check-no-coverage.sh" "$APP"

TARGET="$DEST/$NAME.app"
if pgrep -f "$TARGET/Contents/MacOS/" >/dev/null 2>&1; then
  echo "error: $TARGET is running; quit it and run this again" >&2; exit 1
fi

echo "==> Installing to $TARGET"
mkdir -p "$DEST"
STAGED="$DEST/.$NAME.app.installing"
rm -rf "$STAGED"
ditto "$APP" "$STAGED"
rm -rf "$TARGET"
mv "$STAGED" "$TARGET"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET/Contents/Info.plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$TARGET/Contents/Info.plist")"
echo "==> Done: $TARGET ($id, version $version, build $build). Not launched."
