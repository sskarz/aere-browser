#!/bin/zsh
# Builds a universal (arm64 + x86_64) Release "Aere Browser.app" (the Release identity: bundle id
# com.sanskarthapa.Aere-Browser, never the Dev one — AERE_FLAVOR=release is passed explicitly) without the debugger
# entitlement (get-task-allow) and packages it as dist/Aere-Browser-<version>-<build>.dmg
# (app + /Applications link). The disk image window is laid out by dmgbuild (tools/dmg: Aere's paper background with
# the drag arrow, the two icons centred on it), installed offline from the pinned wheels in tools/dmg/wheels into a
# throwaway venv; nothing is installed globally. Signs with $AERE_SIGN_IDENTITY when set, else a "Developer ID Application" identity
# when the keychain has one, else the first signing identity. Every piece of code inside the app (Sparkle's
# XPC services / Autoupdate / Updater.app, AereAgentKit, the aere helper) is re-signed inside-out with that identity,
# the hardened runtime and a secure timestamp, because notarization refuses Sparkle's ad-hoc signatures.
# With a Developer ID identity the dmg is then notarized (`xcrun notarytool`, keychain profile $AERE_NOTARY_PROFILE,
# default "aere-notary") and stapled, so it opens on other Macs without the "Apple could not verify" warning.
# --no-notarize skips that (local experiments only). Does not install anything, and opens the finished app only
# to ask its version (which shows nothing and touches no data).
#
# With AERE_SYNC_PROFILE=<Developer ID provisioning profile> the app gets Sync through iCloud (docs/development.md,
# "Sync"). Without it there is no Sync in the app, whatever the source says, and updating to it takes the Sync page away
# from everyone who uses it. So a notarized build refuses to start without it; AERE_SYNC_PROFILE=none says it is meant.
#
# Versions: the marketing version (CFBundleShortVersionString) is the first line of the VERSION file (x.y.z, see
# tools/bump-version.sh); the build number (CFBundleVersion) is `git rev-list --count HEAD` (+ 576 on the squashed public
# history, see SQUASHED_ROOT), which only goes up while releases are cut from one history. A build number must map to one commit, so the script refuses to build with
# uncommitted changes to tracked files unless --allow-dirty is given (local experiments only; never publish those).
set -euo pipefail
# Checks read a command's whole output into a string, never `cmd | grep -q`: under pipefail grep -q exits at the
# first match, the writer gets SIGPIPE and the pipeline fails even though the text was found.

ROOT="${0:A:h:h}"
cd "$ROOT"

ALLOW_DIRTY=0
NOTARIZE=1
for arg in "$@"; do
  case "$arg" in
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --no-notarize) NOTARIZE=0 ;;
    *) echo "usage: $0 [--allow-dirty] [--no-notarize]" >&2; exit 64 ;;
  esac
done

IDENTITIES="$(security find-identity -v -p codesigning)"
IDENTITY="${AERE_SIGN_IDENTITY:-$(print -r -- "$IDENTITIES" | awk -F'"' '/"Developer ID Application:/ {print $2; exit}')}"
[[ -n "$IDENTITY" ]] || IDENTITY="$(print -r -- "$IDENTITIES" | awk -F'"' 'NR==1 {print $2}')"
[[ -n "$IDENTITY" ]] || { echo "error: no code signing identity in the keychain" >&2; exit 1; }
NOTARY_PROFILE="${AERE_NOTARY_PROFILE:-aere-notary}"
if [[ "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "warning: signing with '$IDENTITY', not a Developer ID Application identity: the dmg will not be notarized and other Macs will refuse it" >&2
  NOTARIZE=0
fi

SYNC_PROFILE="${AERE_SYNC_PROFILE:-}"
if [[ -z "$SYNC_PROFILE" ]] && (( NOTARIZE )); then
  echo "error: this release would have no Sync, and take it away from everyone who uses it." >&2
  echo "       Set AERE_SYNC_PROFILE=<Developer ID provisioning profile> (docs/development.md, \"Sync\"), or AERE_SYNC_PROFILE=none to leave Sync out." >&2
  exit 1
fi
[[ "$SYNC_PROFILE" != none ]] || SYNC_PROFILE=""
if [[ -n "$SYNC_PROFILE" ]]; then
  [[ -f "$SYNC_PROFILE" ]] || { echo "error: AERE_SYNC_PROFILE: no file at $SYNC_PROFILE" >&2; exit 1; }
  [[ "$IDENTITY" == "Developer ID Application:"* ]] || { echo "error: a release with Sync needs a Developer ID Application identity" >&2; exit 1; }
fi

[[ -f VERSION ]] || { echo "error: VERSION file missing" >&2; exit 1; }
MARKETING="$(head -n1 VERSION | tr -d '[:space:]')"
if [[ ! "$MARKETING" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "error: VERSION must look like 1.2.3 (got '$MARKETING')" >&2; exit 1
fi
# The public history was squashed into one root commit after build 575 had shipped from the old history.
# Builds from that history add 576, so their numbers keep rising past every build made before it.
SQUASHED_ROOT="0619078e01d9213e305ef219fbb258fa192f16ad"
BUILD_OFFSET=0
if git rev-list --max-parents=0 HEAD | grep -qx "$SQUASHED_ROOT"; then BUILD_OFFSET=576; fi
BUILD_NUMBER="$(( $(git rev-list --count HEAD) + BUILD_OFFSET ))"
if (( ALLOW_DIRTY == 0 )) && ! git diff --quiet HEAD --; then
  echo "error: uncommitted changes to tracked files; commit them (build $BUILD_NUMBER must map to a commit) or pass --allow-dirty" >&2
  git status --short -uno >&2
  exit 1
fi
# The app's targets are folder-synchronized: an untracked file under a source folder is compiled into the build too.
UNTRACKED="$(git ls-files --others --exclude-standard -- "Aere Browser" "Aere AgentKit" aere "Aere Browser.xcodeproj")"
if (( ALLOW_DIRTY == 0 )) && [[ -n "$UNTRACKED" ]]; then
  echo "error: untracked files in the app's source folders would be built in; commit or remove them, or pass --allow-dirty" >&2
  print -r -- "$UNTRACKED" >&2
  exit 1
fi
(( ALLOW_DIRTY == 0 )) || echo "warning: --allow-dirty: build $BUILD_NUMBER does not match a commit; do not publish this build" >&2

DD="${AERE_RELEASE_DD:-/tmp/aere-release-dd}"
# /tmp is shared by every account: derived data (package checkouts, Sparkle's binaries, build products) that this
# user doesn't own, or that others can write, could put someone else's code into a signed, notarized release.
if [[ -e "$DD" || -L "$DD" ]] && { [[ -L "$DD" || ! -O "$DD" ]] || [[ -n "$(find "$DD" -maxdepth 0 -perm -0002)" ]]; }; then
  echo "error: $DD is not a folder owned by $(id -un) and closed to others; remove it or set AERE_RELEASE_DD" >&2; exit 1
fi
STAGE="$(mktemp -d /tmp/aere-dmg-stage.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> Checking AI is on-device only"
"$ROOT/tools/ai-guard.sh"

# Signing keeps what the app in the derived data was signed for, so one from an earlier release isn't built upon.
rm -rf "$DD/Build/Products/Release/Aere Browser.app"
echo "==> Building Release $MARKETING ($BUILD_NUMBER)"
xcodebuild -skipPackagePluginValidation \
  -project "Aere Browser.xcodeproj" \
  -scheme "Aere Browser" \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath "$DD" \
  AERE_FLAVOR=release \
  AERE_BUNDLE_SUFFIX= \
  MARKETING_VERSION="$MARKETING" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  ENABLE_CODE_COVERAGE=NO \
  build | tail -3

APP="$DD/Build/Products/Release/Aere Browser.app"
[[ -d "$APP" ]] || { echo "error: $APP not found" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
FLAVOR="$(/usr/libexec/PlistBuddy -c 'Print :AereBuildFlavor' "$APP/Contents/Info.plist")"
if [[ "$BUNDLE_ID" != "com.sanskarthapa.Aere-Browser" || "$FLAVOR" != "release" ]]; then
  echo "error: built app is $BUNDLE_ID ($FLAVOR), not the Release identity" >&2; exit 1
fi
if [[ "$VERSION" != "$MARKETING" || "$BUILD" != "$BUILD_NUMBER" ]]; then
  echo "error: built app is $VERSION ($BUILD), expected $MARKETING ($BUILD_NUMBER)" >&2; exit 1
fi
"$ROOT/tools/check-no-coverage.sh" "$APP"
# The state dump (DevTools/StateDump.swift) names every open tab; it belongs in Dev builds only.
if grep -qa "aere.state-dump" "$APP/Contents/MacOS/"*; then
  echo "error: the Dev-only state dump is in the Release app" >&2; exit 1
fi
# The benchmarks' switches (Agents/Sessions/AgentLaunchGrants.swift, DevTools/VideoStatsLog.swift) belong in Dev builds only.
if grep -qa -e "--agent-grant-origins" -e "--bench-video-stats" "$APP/Contents/MacOS/"*; then
  echo "error: a Dev-only benchmark switch is in the Release app" >&2; exit 1
fi
if [[ ! -d "$APP/Contents/Frameworks/Sparkle.framework" ]]; then
  echo "error: Sparkle.framework is not embedded in the app" >&2; exit 1
fi
# (M18) The agent framework and the `aere` helper (MCP / CLI front door) ship inside the app.
HELPER="$APP/Contents/Helpers/aere"
if [[ ! -d "$APP/Contents/Frameworks/AereAgentKit.framework" ]]; then
  echo "error: AereAgentKit.framework is not embedded in the app" >&2; exit 1
fi
if [[ ! -x "$HELPER" ]]; then
  echo "error: the aere helper is not at Contents/Helpers/aere" >&2; exit 1
fi
HELPER_ID="$(codesign -d --verbose=2 "$HELPER" 2>&1 | sed -n 's/^Identifier=//p')"
if [[ "$HELPER_ID" != "com.sanskarthapa.Aere-Browser.helper" ]]; then
  echo "error: the aere helper is signed as '$HELPER_ID', not com.sanskarthapa.Aere-Browser.helper" >&2; exit 1
fi

# Re-sign inside-out: bare executables, then bundles deepest first (find -depth), then the app with its own
# entitlements. --preserve-metadata keeps each piece's identifier, entitlements and flags (Sparkle's Downloader.xpc
# entitlements, the helper's com.sanskarthapa.Aere-Browser.helper identifier).
echo "==> Re-signing nested code with: $IDENTITY"
resign() { codesign --force --sign "$IDENTITY" --options runtime --timestamp --preserve-metadata=identifier,entitlements,flags "$1"; }
SPARKLE_B="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
[[ -f "$SPARKLE_B/Autoupdate" ]] && resign "$SPARKLE_B/Autoupdate"
resign "$HELPER"
find "$APP/Contents" -depth -type d \( -name '*.xpc' -o -name '*.app' -o -name '*.appex' -o -name '*.framework' \) -print0 |
  while IFS= read -r -d '' bundle; do resign "$bundle"; done
find "$APP/Contents" -type f -name '*.dylib' -print0 | while IFS= read -r -d '' lib; do resign "$lib"; done
if [[ -n "$SYNC_PROFILE" ]]; then
  # Only its contents: not where it was downloaded from, nor who may read it.
  cat "$SYNC_PROFILE" > "$APP/Contents/embedded.provisionprofile"
  chmod 644 "$APP/Contents/embedded.provisionprofile"
  SIGNED_FOR="$SYNC_PROFILE"
else
  # (The team of $IDENTITY, which has just signed the helper. The group in the app must begin with it.)
  SIGNED_FOR="$(codesign -d --verbose=2 "$HELPER" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
fi
/usr/bin/python3 "$ROOT/tools/sync-signing.py" entitlements "$SIGNED_FOR" "$STAGE/app.entitlements"
codesign --force --sign "$IDENTITY" --options runtime --timestamp --preserve-metadata=identifier,flags --entitlements "$STAGE/app.entitlements" "$APP"
rm "$STAGE/app.entitlements"
if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then
  # Nothing inside may keep an ad-hoc or Apple Development signature: notarization refuses both.
  find "$APP" -type f -perm -u+x -print0 | while IFS= read -r -d '' exe; do
    [[ "$(file -b "$exe")" == *Mach-O* ]] || continue
    if [[ "$(codesign -d --verbose=2 "$exe" 2>&1)" != *$'\n'"Authority=Developer ID Application:"* ]]; then
      echo "error: $exe is not signed with the Developer ID identity" >&2; exit 1
    fi
  done
fi

echo "==> Verifying app signature"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --verbose=2 "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|Runtime Version|flags)' || true
lipo -info "$APP/Contents/MacOS/Aere Browser"
if [[ "$(codesign -d --entitlements :- "$APP" 2>/dev/null)" == *get-task-allow* ]]; then
  echo "error: get-task-allow is still in the app's entitlements" >&2; exit 1
fi
/usr/bin/python3 "$ROOT/tools/sync-signing.py" check "$APP"
# The app itself, which stops after saying its version: macOS kills one whose profile doesn't fit before it gets that far.
APP_SAYS="$("$APP/Contents/MacOS/Aere Browser" --version)" || { echo "error: macOS doesn't start the finished app" >&2; exit 1; }
echo "$APP_SAYS"
if [[ -n "$SYNC_PROFILE" ]]; then
  [[ "$APP_SAYS" == "$VERSION ($BUILD), with Sync" ]] || { echo "error: the finished app has no Sync" >&2; exit 1; }
else
  [[ "$APP_SAYS" == "$VERSION ($BUILD)" ]] || { echo "error: expected '$VERSION ($BUILD)'" >&2; exit 1; }
fi
# (M18) The helper: hardened runtime, no get-task-allow, both architectures, and it runs.
codesign --verify --strict --verbose=2 "$HELPER"
if [[ "$(codesign -d --verbose=2 "$HELPER" 2>&1)" != *flags=*runtime* ]]; then
  echo "error: the aere helper is not signed with the hardened runtime" >&2; exit 1
fi
if [[ "$(codesign -d --entitlements :- "$HELPER" 2>/dev/null)" == *get-task-allow* ]]; then
  echo "error: get-task-allow is in the aere helper's entitlements" >&2; exit 1
fi
lipo -info "$HELPER"
"$HELPER" --version

echo "==> Staging"
ditto "$APP" "$STAGE/Aere Browser.app"
# Licence and third-party notices travel with the app (GPL v3 + MIT notices).
cp "$ROOT/LICENSE" "$STAGE/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/Third-Party Notices.txt"

mkdir -p dist
DMG="dist/Aere-Browser-$VERSION-$BUILD.dmg"
rm -f "$DMG"

echo "==> Creating $DMG (window laid out by dmgbuild)"
# dmgbuild writes the window's layout (.DS_Store) and background straight into the image: no Finder scripting, no
# Automation prompt. Its venv lives in the staging folder and goes with it.
DMG_ART="$ROOT/tools/dmg"
DMG_VENV="$STAGE/dmgbuild-venv"
/usr/bin/python3 -m venv "$DMG_VENV"
"$DMG_VENV/bin/python" -m pip install --quiet --disable-pip-version-check --no-index --find-links "$DMG_ART/wheels" \
  --require-hashes -r "$DMG_ART/requirements.txt"
"$DMG_VENV/bin/python" -m dmgbuild -s "$DMG_ART/dmg-settings.py" -D stage="$STAGE" -D art="$DMG_ART" \
  "Aere Browser" "$DMG" >/dev/null
[[ -f "$DMG" ]] || { echo "error: dmgbuild made no $DMG" >&2; exit 1; }

# The app as people get it: laying out the window must not touch what was signed (beta 33's first image did).
echo "==> Verifying the app inside the dmg"
DMG_MOUNT="$STAGE/mounted"
mkdir -p "$DMG_MOUNT"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$DMG_MOUNT" "$DMG"
app_ok=1
codesign --verify --deep --strict --verbose=2 "$DMG_MOUNT/Aere Browser.app" || app_ok=0
hdiutil detach -quiet "$DMG_MOUNT" || hdiutil detach -quiet -force "$DMG_MOUNT"
(( app_ok )) || { echo "error: the app inside $DMG fails strict signature verification" >&2; exit 1; }

echo "==> Signing dmg with: $IDENTITY"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --verbose=2 "$DMG"

if (( NOTARIZE )); then
  echo "==> Notarizing $DMG (keychain profile '$NOTARY_PROFILE'; usually 1–10 minutes)"
  if ! xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$STAGE/notary.json"; then
    cat "$STAGE/notary.json" >&2
    echo "error: notarization failed. No credentials? Run once:" >&2
    echo "  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <Apple ID> --team-id <team id>" >&2
    exit 1
  fi
  STATUS="$(/usr/bin/plutil -extract status raw "$STAGE/notary.json" 2>/dev/null || true)"
  SUBMISSION="$(/usr/bin/plutil -extract id raw "$STAGE/notary.json" 2>/dev/null || true)"
  if [[ "$STATUS" != "Accepted" ]]; then
    echo "error: notarization status '$STATUS'; Apple's log:" >&2
    [[ -n "$SUBMISSION" ]] && xcrun notarytool log "$SUBMISSION" --keychain-profile "$NOTARY_PROFILE" >&2
    exit 1
  fi
  echo "==> Stapling"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
else
  echo "warning: not notarized; Gatekeeper on other Macs will refuse this dmg" >&2
fi

echo "==> Verifying dmg"
hdiutil verify "$DMG" >/dev/null && echo "hdiutil verify: OK"

echo "==> Done: $DMG (version $VERSION, build $BUILD, $(du -h "$DMG" | cut -f1))"
if [[ -z "$SYNC_PROFILE" ]]; then
  echo "    NO SYNC in this release (no profile in AERE_SYNC_PROFILE). If the last one had Sync, it goes away for everyone who updates."
fi
