#!/bin/zsh
# Builds an optimized "Aere Browser Dev.app" (Release configuration with the Dev identity: bundle id
# com.sanskarthapa.Aere-Browser.dev, the DEV icon, its own data) and copies it to ~/Applications.
#
#   tools/install-dev.sh                    → ~/Applications/Aere Browser Dev.app
#   tools/install-dev.sh --dest <dir>       → <dir>/Aere Browser Dev.app
#   tools/install-dev.sh --sync             the same with Sync through real iCloud (docs/development.md, "Sync"). Runs only on
#                                           the Macs registered in the developer account; prints which those are. Without an
#                                           account in Xcode, set AERE_ASC_KEY (path of the .p8), AERE_ASC_KEY_ID, AERE_ASC_ISSUER_ID.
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
sync=0
while (( $# )); do
  case "$1" in
    --dest) DEST="${2:?--dest needs a folder}"; shift 2 ;;
    --dest=*) DEST="${1#--dest=}"; shift ;;
    --sync) sync=1; shift ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "error: unknown argument '$1' (use --dest <dir>, --sync)" >&2; exit 64 ;;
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

extra=()
if (( sync )); then
  extra=("AERE_ENTITLEMENTS=Aere Browser/Aere_Browser+Sync.entitlements" -allowProvisioningUpdates)
  if [[ -n "${AERE_ASC_KEY:-}" ]]; then
    extra+=(-authenticationKeyPath "$AERE_ASC_KEY" -authenticationKeyID "${AERE_ASC_KEY_ID:?}" -authenticationKeyIssuerID "${AERE_ASC_ISSUER_ID:?}")
  fi
fi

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
  "${extra[@]}" \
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
if (( sync )); then
  # macOS doesn't start an app whose profile doesn't allow what it was signed for, so look before it replaces anything.
  profile="$(mktemp -t aere-profile)" signed="$(mktemp -t aere-signed)"
  trap 'rm -f "$profile" "$signed"' EXIT
  security cms -D -i "$APP/Contents/embedded.provisionprofile" -o "$profile" || { echo "error: no provisioning profile in the app" >&2; exit 1; }
  codesign -d --entitlements - --xml "$APP" > "$signed" 2>/dev/null
  value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true; }
  container="iCloud.com.sanskarthapa.Aere-Browser"
  [[ "$(value "$signed" com.apple.developer.icloud-container-identifiers)" == *"$container"* ]] || { echo "error: the app isn't signed for $container" >&2; exit 1; }
  [[ "$(value "$profile" Entitlements:com.apple.developer.icloud-container-identifiers)" == *"$container"* ]] || { echo "error: the profile doesn't allow $container" >&2; exit 1; }
  [[ "$(value "$profile" Entitlements:com.apple.developer.icloud-services)" == *[*]* || "$(value "$profile" Entitlements:com.apple.developer.icloud-services)" == *CloudKit* ]] \
    || { echo "error: the profile doesn't allow CloudKit" >&2; exit 1; }
  [[ -n "$(value "$profile" Entitlements:com.apple.developer.aps-environment)" ]] || { echo "error: the profile doesn't allow push" >&2; exit 1; }
  echo "==> Sync build: until $(value "$profile" ExpirationDate), on the Macs with these provisioning UDIDs:"
  value "$profile" ProvisionedDevices | sed '1d;$d'
fi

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
