#!/bin/zsh
# Archives the iPhone apps and uploads them to TestFlight, for the team's own testers only ("internal testing only": such a
# build can never be given to outside testers or go to the App Store), unless --outside is given.
#
#   tools/phone-testflight.sh [--dry-run] [--outside] [browser] [agents]      both when none is named
#
# --dry-run stops at the finished .ipa, signed for the App Store, and uploads nothing.
# --outside makes builds that outside testers can get as well. Nobody outside has one before it is added to a group for them
# in App Store Connect and Apple has reviewed it. Apple would take such a build for the App Store too.
#
# Needs: the App IDs and the App Store Connect records of both apps (docs/features/iphone-app.md, "TestFlight"), and an App Store
# Connect key: ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID. Without the three, the account signed in to Xcode is used.
#
# The build number is the time (UTC, 20261225.0042 as 20261225.42), since Apple only takes numbers that go up and a branch counts other
# commits than main. AERE_PHONE_BUILD sets another. Everything goes to $AERE_PHONE_OUT (default: dist/phone), logs too; builds.txt
# there says which commit a build is. AERE_JOBS=2 runs at most two build tasks at once, for a build Mac that has other work.
set -euo pipefail

ROOT="${0:A:h:h}"
# Paths are from where the script was called.
[[ -z "${ASC_KEY_PATH:-}" ]] || ASC_KEY_PATH="${ASC_KEY_PATH:A}"
OUT="${AERE_PHONE_OUT:-$ROOT/dist/phone}"
OUT="${OUT:A}"
cd "$ROOT"

DRY=0
INSIDE=true
APPS=()
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    --outside) INSIDE=false ;;
    browser|agents) APPS+=("$arg") ;;
    *) echo "usage: $0 [--dry-run] [--outside] [browser] [agents]" >&2; exit 64 ;;
  esac
done
(( ${#APPS} )) || APPS=(browser agents)

[[ -z "$(git status --porcelain --untracked-files=no)" ]] || { echo "error: uncommitted changes: a build has to be one commit" >&2; exit 1; }
# The projects take whole folders, so a file that git doesn't know would be in the app.
[[ -z "$(git ls-files --others --exclude-standard -- phone "Aere AgentKit" "Aere Browser")" ]] || { echo "error: new files that aren't committed: a build has to be one commit" >&2; exit 1; }
BUILD="${AERE_PHONE_BUILD:-$(date -u +%Y%m%d).$((10#$(date -u +%H%M)))}"
[[ "$BUILD" =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || { echo "error: '$BUILD' is no build number" >&2; exit 1; }
mkdir -p "$OUT"

AUTH=()
if [[ -n "${ASC_KEY_PATH:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}" ]]; then
  [[ -f "${ASC_KEY_PATH:-}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]] || { echo "error: set ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID, or none of them" >&2; exit 1; }
  AUTH=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

JOBS=()
if [[ -n "${AERE_JOBS:-}" ]]; then
  [[ "$AERE_JOBS" =~ '^[1-9][0-9]*$' ]] || { echo "error: AERE_JOBS is '$AERE_JOBS', not a whole number above 0" >&2; exit 1; }
  JOBS=(-jobs "$AERE_JOBS")
fi

OPTIONS="$OUT/ExportOptions.plist"
cat > "$OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>export</string>
	<key>teamID</key><string>UK7W47N4TX</string>
	<key>signingStyle</key><string>automatic</string>
	<key>iCloudContainerEnvironment</key><string>Production</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>testFlightInternalTestingOnly</key><$INSIDE/>
	<key>uploadSymbols</key><true/>
</dict>
</plist>
PLIST

# Shows what went wrong, never the whole log.
run() {
  local log="$1"; shift
  "$@" > "$log" 2>&1 && return 0
  grep -E 'error:|ITMS-|\*\* [A-Z ]+ FAILED' "$log" | tail -20 >&2 || true
  echo "error: see $log" >&2
  exit 1
}

# What a build for the App Store has to carry: iCloud's Production side and Apple's real push service.
value() { /usr/libexec/PlistBuddy -c "Print :$1" "$box/entitlements.plist" 2>/dev/null || true; }
check() {
  local ipa="$1" id="$2" box app found part
  box="$(mktemp -d)"
  ditto -x -k "$ipa" "$box"
  app=("$box"/Payload/*.app)
  found="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app[1]/Info.plist")"
  [[ "$found" == "$id" ]] || { echo "error: $ipa is $found, not $id" >&2; exit 1; }
  codesign --verify --deep --strict "$app[1]" || { echo "error: the signature of $id doesn't hold" >&2; exit 1; }
  # The extension fetches from iCloud too, so it has to be on the same side as the app.
  for part in "$app[1]" "$app[1]"/PlugIns/*.appex(N); do
    found="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$part/Info.plist")"
    # codesign adds to a file that is there.
    rm -f "$box/entitlements.plist"
    codesign -d --entitlements "$box/entitlements.plist" --xml "$part" 2>/dev/null || { echo "error: $found: no entitlements to read" >&2; exit 1; }
    [[ "$(value com.apple.developer.icloud-container-environment)" == Production ]] || { echo "error: $found isn't on iCloud's Production side" >&2; exit 1; }
    [[ "$(value get-task-allow)" != true ]] || { echo "error: $found lets a debugger in" >&2; exit 1; }
    # Pushes come to the app only.
    [[ "$part" != "$app[1]" || "$(value aps-environment)" == production ]] || { echo "error: $found isn't signed for Apple's real push service" >&2; exit 1; }
  done
  rm -rf "$box"
}

for name in $APPS; do
  case "$name" in
    browser) app="Aere Browser"; id="com.sanskarthapa.Aere-Browser-iPhone" ;;
    agents) app="Aere Agents"; id="com.sanskarthapa.Aere-Agents" ;;
  esac
  archive="$OUT/$name-$BUILD.xcarchive"
  export="$OUT/$name-$BUILD"
  echo "==> $app, build $BUILD, $([[ $INSIDE == true ]] && echo "own testers only" || echo "outside testers too")"
  rm -rf "$archive" "$export"
  run "$OUT/$name-archive.log" xcodebuild archive -project "phone/$app.xcodeproj" -scheme "$app" -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$OUT/DerivedData-$name" \
    -allowProvisioningUpdates $AUTH $JOBS CURRENT_PROJECT_VERSION="$BUILD"
  run "$OUT/$name-export.log" xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export" \
    -exportOptionsPlist "$OPTIONS" -allowProvisioningUpdates $AUTH
  ipa=("$export"/*.ipa)
  check "$ipa[1]" "$id"
  if (( DRY )); then
    echo "    ready, not uploaded: $ipa[1]"
    continue
  fi
  upload="$OUT/ExportOptions-upload.plist"
  cp "$OPTIONS" "$upload"
  plutil -replace destination -string upload "$upload"
  run "$OUT/$name-upload.log" xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export-upload" \
    -exportOptionsPlist "$upload" -allowProvisioningUpdates $AUTH
  echo "$BUILD $name $(git rev-parse HEAD)$([[ $INSIDE == true ]] || echo " outside")" >> "$OUT/builds.txt"
  echo "    uploaded. Apple takes some minutes to go through it."
done
