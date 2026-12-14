#!/bin/zsh
# Runs the unit tier (Aere BrowserUnitTests): plain XCTestCase tests of Aere's logic, hosted by the app but with no test
# session, window, fixture server or WebKit view, so a test takes milliseconds instead of ~1.5 s (docs/features/unit-tier.md).
#
#   tools/unit.sh                                          the whole unit target
#   tools/unit.sh -only-testing:"Aere BrowserUnitTests/CommandBarCommandsUnitTests"
#   tools/unit.sh --verbose ...                            stream the whole xcodebuild log
#   AERE_UNIT_DD=/tmp/aere-dd-unit-x tools/unit.sh ...     own derived data (default /tmp/aere-dd-unit)
#
# It always runs `test` with -only-testing:"Aere BrowserUnitTests…" (the whole target when none is given), XCTest parallel
# testing on, and the host app's bundle id suffixed `.unit` (its own UserDefaults domain, apart from tools/e2e.sh's slots).
# It refuses anything naming Aere BrowserUITests or another target, a test plan or an .xctestrun. Extra arguments go to
# xcodebuild as they are. Prints the result (total / passed / failed / skipped, from the .xcresult). Exit status is
# xcodebuild's.
set -uo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

verbose=0
args=()
while (( $# )); do
  case "$1" in
    --verbose) verbose=1; shift ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) args+=("$1"); shift ;;
  esac
done

has_only=0
expect_only_value=0
for a in "${args[@]}"; do
  if (( expect_only_value )); then
    expect_only_value=0
    [[ "$a" == "Aere BrowserUnitTests"* ]] || { echo "error: -only-testing must name Aere BrowserUnitTests (got '$a')" >&2; exit 64; }
    continue
  fi
  case "$a" in
    *"Aere BrowserUITests"*|*"Aere%20BrowserUITests"*)
      echo "error: refusing to run Aere BrowserUITests (XCUITest takes over the desktop; docs/development.md)" >&2; exit 64 ;;
    *"Aere BrowserE2ETests"*|*"Aere%20BrowserE2ETests"*)
      echo "error: tools/unit.sh runs only Aere BrowserUnitTests; E2E tests run with tools/e2e.sh" >&2; exit 64 ;;
    -testPlan*|-xctestrun*|-only-test-configuration*|-skip-test-configuration*)
      echo "error: $a is not allowed here; select tests with -only-testing:\"Aere BrowserUnitTests/...\"" >&2; exit 64 ;;
    -only-testing)
      has_only=1; expect_only_value=1 ;;
    -only-testing:*)
      has_only=1
      [[ "${a#-only-testing:}" == "Aere BrowserUnitTests"* ]] || { echo "error: -only-testing must name Aere BrowserUnitTests (got '$a')" >&2; exit 64; } ;;
    test|build|build-for-testing|test-without-building|clean|archive|analyze)
      echo "error: don't pass an xcodebuild action ('$a'); tools/unit.sh always runs 'test'" >&2; exit 64 ;;
  esac
done
(( expect_only_value )) && { echo "error: -only-testing needs a value" >&2; exit 64; }
(( has_only )) || args=(-only-testing:"Aere BrowserUnitTests" "${args[@]}")

dd="${AERE_UNIT_DD:-/tmp/aere-dd-unit}"
# /tmp is shared by every account: never build from derived data someone else owns or can write (audit SC-2).
if [[ -e "$dd" || -L "$dd" ]] && { [[ -L "$dd" || ! -O "$dd" ]] || [[ -n "$(find "$dd" -maxdepth 0 -perm -0002)" ]]; }; then
  echo "error: $dd is not a folder owned by $(id -un) and closed to others; remove it or set AERE_UNIT_DD" >&2; exit 1
fi

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$dd/Logs/unit"
result="$dd/Logs/unit/unit-$stamp.xcresult"
log="$dd/Logs/unit/unit-$stamp.log"
echo "==> Unit tier: derived data $dd"
echo "    tests: ${(j: :)${(@M)args:#-only-testing*}}"
echo "    log: $log"

started=$SECONDS
cmd=(xcodebuild test -skipPackagePluginValidation
  -project "Aere Browser.xcodeproj"
  -scheme "Aere Browser"
  -destination "platform=macOS"
  -derivedDataPath "$dd"
  -parallel-testing-enabled YES
  -resultBundlePath "$result"
  "AERE_BUNDLE_SUFFIX=.unit"
  "${args[@]}")
if (( verbose )); then
  "${cmd[@]}" 2>&1 | tee "$log"
else
  "${cmd[@]}" 2>&1 | tee "$log" | grep --line-buffered -E '\.swift:[0-9]+(:[0-9]+)?: error: |^error: |^xcodebuild: error|Test Case .* failed|^\*\* (TEST|BUILD) |^Testing failed'
fi
rc=${pipestatus[1]}
elapsed=$(( SECONDS - started ))

echo "==> Result: $(( elapsed / 60 )) min $(( elapsed % 60 )) s"
if [[ -d "$result" ]]; then
  xcrun xcresulttool get test-results summary --path "$result" --compact 2>/dev/null | /usr/bin/python3 -I -c '
import json, sys
try:
    s = json.load(sys.stdin)
except Exception:
    print("    (no test summary in the result bundle)"); sys.exit(0)
if not s.get("totalTestCount"):
    print("    no tests ran ({}); see the log".format(s.get("result", "?")))
print("    {}: total {}, passed {}, failed {}, skipped {}, expected failures {}".format(
    s.get("result", "?"), s.get("totalTestCount", "?"), s.get("passedTests", "?"), s.get("failedTests", "?"),
    s.get("skippedTests", "?"), s.get("expectedFailures", 0)))
for f in s.get("testFailures", [])[:20]:
    print("    FAILED {}: {}".format(f.get("testIdentifierString", f.get("testName", "?")), f.get("failureText", "").splitlines()[0][:200] if f.get("failureText") else ""))
'
  echo "    result bundle: $result"
else
  echo "    no result bundle (xcodebuild stopped before testing; see $log)"
fi
exit $rc
