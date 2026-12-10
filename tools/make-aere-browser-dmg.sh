#!/bin/zsh
# Builds a universal (arm64 + x86_64) Release "Aere Browser.app" (the Release identity: bundle id
# com.sanskarthapa.Aere-Browser, never the Dev one — AERE_FLAVOR=release is passed explicitly) without the debugger
# entitlement (get-task-allow) and packages it as dist/Aere-Browser-<version>-<build>.dmg
# (app + /Applications link). Signs with the first available signing identity, or with
# $AERE_SIGN_IDENTITY when set (e.g. a "Developer ID Application" identity for notarized
# distribution). Does not launch, install or notarize anything.
#
# Versions: the marketing version (CFBundleShortVersionString) is the first line of the VERSION file (x.y.z, see
# tools/bump-version.sh); the build number (CFBundleVersion) is `git rev-list --count HEAD` (+ 576 on the squashed public
# history, see SQUASHED_ROOT), which only goes up while releases are cut from one history. A build number must map to one commit, so the script refuses to build with
# uncommitted changes to tracked files unless --allow-dirty is given (local experiments only; never publish those).
set -euo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

ALLOW_DIRTY=0
for arg in "$@"; do
  case "$arg" in
    --allow-dirty) ALLOW_DIRTY=1 ;;
    *) echo "usage: $0 [--allow-dirty]" >&2; exit 64 ;;
  esac
done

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
(( ALLOW_DIRTY == 0 )) || echo "warning: --allow-dirty: build $BUILD_NUMBER does not match a commit; do not publish this build" >&2

DD="${AERE_RELEASE_DD:-/tmp/aere-release-dd}"
STAGE="$(mktemp -d /tmp/aere-dmg-stage.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> Checking AI is on-device only"
"$ROOT/tools/ai-guard.sh"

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
if [[ ! -d "$APP/Contents/Frameworks/Sparkle.framework" ]]; then
  echo "error: Sparkle.framework is not embedded in the app" >&2; exit 1
fi

echo "==> Verifying app signature"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --verbose=2 "$APP" 2>&1 | grep -E '^(Authority|TeamIdentifier|Runtime Version|flags)' || true
lipo -info "$APP/Contents/MacOS/Aere Browser"
if codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q get-task-allow; then
  echo "error: get-task-allow is still in the app's entitlements" >&2; exit 1
fi

echo "==> Staging"
ditto "$APP" "$STAGE/Aere Browser.app"
ln -s /Applications "$STAGE/Applications"
# Licence and third-party notices travel with the app (GPL v3 + MIT notices).
cp "$ROOT/LICENSE" "$STAGE/LICENSE.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$STAGE/Third-Party Notices.txt"

mkdir -p dist
DMG="dist/Aere-Browser-$VERSION-$BUILD.dmg"
rm -f "$DMG"

echo "==> Creating $DMG"
hdiutil create -volname "Aere Browser" -srcfolder "$STAGE" -ov -format UDZO -fs APFS "$DMG" >/dev/null

IDENTITY="${AERE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' 'NR==1 {print $2}')}"
if [[ -n "$IDENTITY" ]]; then
  echo "==> Signing dmg with: $IDENTITY"
  codesign --force --sign "$IDENTITY" --timestamp=none "$DMG"
  codesign --verify --verbose=2 "$DMG"
fi

echo "==> Verifying dmg"
hdiutil verify "$DMG" >/dev/null && echo "hdiutil verify: OK"

echo "==> Done: $DMG (version $VERSION, build $BUILD, $(du -h "$DMG" | cut -f1))"
