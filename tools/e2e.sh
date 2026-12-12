#!/bin/zsh
# Runs the non-intrusive app-hosted E2E tests (Aere BrowserE2ETests) in a "slot", so several runs can go at once.
#
#   tools/e2e.sh                                   whole E2E target, default slot
#   tools/e2e.sh -only-testing:"Aere BrowserE2ETests/NotificationsSmokeE2ETests"
#   tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/AdversarialAddressesE2ETests"
#   tools/e2e.sh --verbose ...                     stream the whole xcodebuild log
#   tools/e2e.sh --slot 3 --wait=60 ...            wait up to 60 min for a busy slot instead of failing (default 90)
#   AERE_E2E_DD=/tmp/aere-dd-x tools/e2e.sh ...    own derived data (several worktrees sharing one slot in turn)
#   tools/e2e.sh --slot 2 --real-sites -only-testing:"Aere BrowserE2ETests/RealSiteRenderingE2ETests"
#                                                  opt-in real-website tests (sets TEST_RUNNER_AERE_REAL_SITES=1; loads public sites)
#   tools/e2e.sh --slot 1 --real-import -only-testing:"Aere BrowserE2ETests/RealBrowserImportE2ETests"
#                                                  opt-in import check against THIS Mac's real browser data (sets
#                                                  TEST_RUNNER_AERE_REAL_IMPORT=1): read-only copies into /tmp, Dev build only
#   tools/e2e.sh --slot 5 --real-ai -only-testing:"Aere BrowserE2ETests/RealAIE2ETests"
#                                                  opt-in check of Apple's REAL on-device model on this Mac (sets
#                                                  TEST_RUNNER_AERE_REAL_AI=1): no download, no prompt, invented text only
#
# Slot   bundle id                                  derived data          snapshots
# (none) com.sanskarthapa.Aere-Browser.dev          /tmp/aere-dd          /tmp/aere-e2e-snapshots/
# N      com.sanskarthapa.Aere-Browser.dev.slotN    /tmp/aere-dd-slotN    /tmp/aere-e2e-snapshots-slotN/
#
# A slot's bundle id gives it its own ~/Library/WebKit/<bundle id>/ (WebKit data stores), UserDefaults domain,
# test data-store ledger (/tmp/aere-test-datastores-<bundle id>.txt) and caches. Everything else a test writes is
# already per session (/tmp/aere-uitest-<uuid>/, fixture ports :0, uuid-named temp folders).
#
# Rules this script enforces (docs/development.md): it always runs `test` with -only-testing:"Aere BrowserE2ETests…" (the
# whole E2E target when none is given) and refuses anything naming Aere BrowserUITests, a test plan or an
# .xctestrun, which could start XCUITest and take over the desktop. Extra arguments go to xcodebuild as they are.
# One run per slot at a time (a lock in /tmp/aere-e2e-slot-<name>.lock); keep to 2–3 slots at once.
#
# Prints the result (total / passed / failed / skipped, from the .xcresult) and how many WebKit data stores are
# left in the slot's folder (0 after a clean run). Exit status is xcodebuild's.
set -uo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

slot=""
verbose=0
real_sites=0
real_import=0
real_ai=0
wait_minutes=0
args=()
while (( $# )); do
  case "$1" in
    --slot) slot="${2:-}"; shift 2 || { echo "error: --slot needs a number" >&2; exit 64; } ;;
    --slot=*) slot="${1#--slot=}"; shift ;;
    --verbose) verbose=1; shift ;;
    --wait) wait_minutes=90; shift ;;
    --wait=*) wait_minutes="${1#--wait=}"; shift ;;
    --real-sites) real_sites=1; shift ;;
    --real-import) real_import=1; shift ;;
    --real-ai) real_ai=1; shift ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) args+=("$1"); shift ;;
  esac
done

if [[ ! "$wait_minutes" =~ '^[0-9]+$' ]]; then
  echo "error: --wait takes whole minutes (got '$wait_minutes')" >&2; exit 64
fi

if [[ -n "$slot" && ! "$slot" =~ '^[1-9][0-9]?$' ]]; then
  echo "error: --slot must be a number from 1 to 99 (got '$slot')" >&2; exit 64
fi

# Refuse anything that could run the host XCUITest target.
has_only=0
expect_only_value=0
for a in "${args[@]}"; do
  if (( expect_only_value )); then
    expect_only_value=0
    [[ "$a" == "Aere BrowserE2ETests"* ]] || { echo "error: -only-testing must name Aere BrowserE2ETests (got '$a')" >&2; exit 64; }
    continue
  fi
  case "$a" in
    *"Aere BrowserUITests"*|*"Aere%20BrowserUITests"*)
      echo "error: refusing to run Aere BrowserUITests (XCUITest takes over the desktop; docs/development.md)" >&2; exit 64 ;;
    -testPlan*|-xctestrun*|-only-test-configuration*|-skip-test-configuration*)
      echo "error: $a is not allowed here; select tests with -only-testing:\"Aere BrowserE2ETests/...\"" >&2; exit 64 ;;
    -only-testing)
      has_only=1; expect_only_value=1 ;;
    -only-testing:*)
      has_only=1
      [[ "${a#-only-testing:}" == "Aere BrowserE2ETests"* ]] || { echo "error: -only-testing must name Aere BrowserE2ETests (got '$a')" >&2; exit 64; } ;;
    test|build|build-for-testing|test-without-building|clean|archive|analyze)
      echo "error: don't pass an xcodebuild action ('$a'); tools/e2e.sh always runs 'test'" >&2; exit 64 ;;
  esac
done
(( has_only )) || args+=("-only-testing:Aere BrowserE2ETests")

if [[ -n "$slot" ]]; then
  name="slot$slot"
  suffix=".slot$slot"
  dd="${AERE_E2E_DD:-/tmp/aere-dd-slot$slot}"
  snapshots="/tmp/aere-e2e-snapshots-slot$slot"
else
  name="default"
  suffix=""
  dd="${AERE_E2E_DD:-/tmp/aere-dd}"
  snapshots="/tmp/aere-e2e-snapshots"
fi
# /tmp is shared by every account: never build from derived data someone else owns or can write (audit SC-2).
if [[ -e "$dd" || -L "$dd" ]] && { [[ -L "$dd" || ! -O "$dd" ]] || [[ -n "$(find "$dd" -maxdepth 0 -perm -0002)" ]]; }; then
  echo "error: $dd is not a folder owned by $(id -un) and closed to others; remove it or set AERE_E2E_DD" >&2; exit 1
fi
bundle_id="com.sanskarthapa.Aere-Browser.dev$suffix"
stores="$HOME/Library/WebKit/$bundle_id/WebsiteDataStore"

# One run per slot: a lock folder holding the owner's pid (a stale lock from a dead run is taken over).
# --wait[=MIN]: queue for the slot instead of failing (checked every 15 s); the run still holds the lock alone.
lock="/tmp/aere-e2e-slot-$name.lock"
wait_until=$(( SECONDS + wait_minutes * 60 ))
announced=0
while ! mkdir "$lock" 2>/dev/null; do
  owner="$(cat "$lock/pid" 2>/dev/null || true)"
  if [[ -n "$owner" ]] && kill -0 "$owner" 2>/dev/null; then
    if (( SECONDS >= wait_until )); then
      if (( wait_minutes > 0 )); then
        echo "error: slot '$name' still busy after $wait_minutes min (tools/e2e.sh pid $owner)" >&2
      else
        echo "error: slot '$name' is busy (tools/e2e.sh pid $owner); use another --slot or --wait" >&2
      fi
      exit 75
    fi
    (( announced )) || { echo "==> slot '$name' busy (pid $owner); waiting up to $wait_minutes min"; announced=1; }
    sleep 15
    continue
  fi
  # A stale lock from a dead run is taken over.
  rm -rf "$lock"
done
echo $$ > "$lock/pid"
trap 'rm -rf "$lock"' EXIT INT TERM

busy=0
for other in /tmp/aere-e2e-slot-*.lock(N); do
  p="$(cat "$other/pid" 2>/dev/null || true)"
  [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && (( busy++ ))
done
(( busy > 3 )) && echo "warning: $busy E2E runs at once; more than 2–3 slows every run and invites timeouts" >&2

# AI is on-device only: refuse to test a tree that names Apple's server-side model, `fm` or a model provider.
"$ROOT/tools/ai-guard.sh" >/dev/null || { "$ROOT/tools/ai-guard.sh" >&2; exit 65; }

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$dd/Logs/e2e"
result="$dd/Logs/e2e/e2e-$stamp.xcresult"
log="$dd/Logs/e2e/e2e-$stamp.log"

echo "==> E2E slot '$name': bundle id $bundle_id, derived data $dd"
echo "    tests: ${(j: :)${(@M)args:#-only-testing*}}"
echo "    log: $log"

cmd=(xcodebuild test
  -skipPackagePluginValidation
  -project "Aere Browser.xcodeproj"
  -scheme "Aere Browser"
  -destination "platform=macOS"
  -derivedDataPath "$dd"
  -resultBundlePath "$result"
  "AERE_BUNDLE_SUFFIX=$suffix"
  "${args[@]}")

# --real-sites: the opt-in real-website tests (RealSitesE2ETests, RealSiteRenderingE2ETests) load public pages.
# xcodebuild passes TEST_RUNNER_* variables to the test host as the same name without the prefix.
(( real_sites )) && export TEST_RUNNER_AERE_REAL_SITES=1 && echo "    real sites: ON (TEST_RUNNER_AERE_REAL_SITES=1; read-only public websites)"

# --real-import: RealBrowserImportE2ETests copies (read-only) the real browsers' bookmark / history / session files
# to /tmp/aere-real-import-<uuid>/ and imports from the copies into the test session's throwaway storage. It
# refuses to run in anything but a Dev bundle id. Only counts and timings are printed (REAL-IMPORT lines).
(( real_import )) && export TEST_RUNNER_AERE_REAL_IMPORT=1 && echo "    real import: ON (TEST_RUNNER_AERE_REAL_IMPORT=1; read-only copies of this Mac's browser data, Dev build only)"

# --real-ai: RealAIE2ETests uses Apple's real on-device model (only with --ai-engine=apple in the session). It never
# downloads a model or shows a prompt; it skips when the model isn't available. Invented text only; M16-METRIC lines.
(( real_ai )) && export TEST_RUNNER_AERE_REAL_AI=1 && echo "    real AI: ON (TEST_RUNNER_AERE_REAL_AI=1; Apple's on-device model on this Mac, invented text only)"

if (( verbose )); then
  "${cmd[@]}" 2>&1 | tee "$log"
  rc=${pipestatus[1]}
else
  # Show failures and the final verdict as they happen, not the whole log.
  "${cmd[@]}" 2>&1 | tee "$log" | grep --line-buffered -E 'REAL-IMPORT |M16-METRIC |\.swift:[0-9]+(:[0-9]+)?: error: |^error: |^xcodebuild: error|Test Case .* failed|^\*\* (TEST|BUILD) |^Testing failed|^Test session results' 
  rc=${pipestatus[1]}
fi

echo "==> Result ($name)"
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
  echo "    no result bundle (the build probably failed; see $log)"
fi

# cfprefsd writes a test session's emptied defaults suite back as an empty plist after the session deleted it
# (#185); the harness removes those older than 2 min at each class start, so the last ones of a run stay behind.
# Remove this slot's empty ones now (only <bundle id>.uitest.<uuid>.plist files holding an empty dictionary).
sleep 2
for f in "$HOME/Library/Preferences/$bundle_id".uitest.*.plist(N); do
  [[ $(stat -f %z "$f") -le 256 ]] || continue
  [[ "$(/usr/bin/plutil -convert json -o - "$f" 2>/dev/null)" == "{}" ]] && rm -f "$f"
done
prefs_left=("$HOME/Library/Preferences/$bundle_id".uitest.*.plist(N))
left_prefs=${#prefs_left}

left=0
[[ -d "$stores" ]] && left=$(find "$stores" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')
echo "    WebKit data stores left in ~/Library/WebKit/$bundle_id/WebsiteDataStore: $left"
echo "    test defaults files left in ~/Library/Preferences ($bundle_id.uitest.*): $left_prefs"
echo "    snapshots: $snapshots/"
exit $rc
