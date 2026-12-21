#!/bin/zsh
# Runs the unit tier (Aere BrowserUnitTests): plain XCTestCase tests of Aere's logic, hosted by the app but with no test
# session, window, fixture server or WebKit view, so a test takes milliseconds instead of ~1.5 s (docs/features/unit-tier.md).
#
#   tools/unit.sh                                          the whole unit target, and the property tests in tools/props
#   tools/unit.sh --quick                                  after every change: all but the slow classes, about 10 s of tests
#   AERE_SEED=72 tools/unit.sh --quick                     replays one failure of the random tab and Space test (AERE_STEPS
#                                                          as its report says); AERE_FIRST_SEED and AERE_SEQUENCES run others,
#                                                          AERE_SECONDS stops after that long
#   tools/unit.sh --nightly                                also the few tests over 5 s, left out of every other run
#   tools/unit.sh --build-only                             compile the app and the unit tests, run nothing
#   tools/unit.sh -only-testing:"Aere BrowserUnitTests/CommandBarCommandsUnitTests"
#   tools/unit.sh -test-iterations 3 -run-tests-until-failure ...   extra xcodebuild arguments go through as they are
#   tools/unit.sh --verbose ...                            stream the whole xcodebuild log
#   AERE_UNIT_DD=/tmp/aere-dd-unit-x tools/unit.sh ...     own derived data (default /tmp/aere-dd-unit)
#
# It always runs `test` on the "Aere Browser Unit" scheme (the unit target only; tools/e2e.sh's "Aere Browser" scheme
# doesn't build it) with -only-testing "Aere BrowserUnitTests" or "Aere BrowserUnitTests/…" (the whole target when none
# is given), XCTest parallel testing on, and the host app's bundle id suffixed `.unit` (its own UserDefaults domain,
# apart from tools/e2e.sh's slots). It refuses anything naming Aere BrowserUITests or another target, a test plan or an
# .xctestrun, and runs tools/ai-guard.sh, check-private-api.py and check-managed-items.sh first. One run per derived-data
# folder at a time (a lock in <derived data>.lock). Afterwards it removes this run's hosts' /tmp/aere-uitest-<uuid>/
# folders and empty <bundle id>.uitest.<uuid>.plist files (recorded by the hosts, UnitHostLedger), never another run's.
# Prints the result (total / passed / failed / skipped, from the .xcresult). Exit status is xcodebuild's, or 1 when only the property tests
# failed. Those run with the whole target and with --quick, never with -only-testing or a replay.
set -uo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

# Left out of --quick: they start real child processes, draw artifacts or chew through huge inputs (over 1 s a class).
slow_classes=(AgentPaneUnitTests AgentBridgeUnitTests ArtifactCommentsUnitTests ArtifactRenderUnitTests ArtifactToolsUnitTests AgentPaneStreamingPerfUnitTests WebsitesListPerfUnitTests OpenCodeFollowPerfUnitTests ProjectMemoryOverviewPerfUnitTests PastedTextPerfUnitTests AgentPaneCommandMenuPerfUnitTests AereThemeFontPerfUnitTests AgentMonitorLayoutPerfUnitTests DogEarAwakeReasonPerfUnitTests ProjectThreadSafetyPerfUnitTests)

# Left out unless --nightly (or named with -only-testing): huge or hostile inputs, 33 s of the tier's 77 s of test time.
nightly_tests=(ArtifactCommentsUnitTests/testADiagramsNodeHasItsWordsAndAHugePageStillAnswers
               ArtifactRenderUnitTests/testHostileTextIsQuick AgentBridgeUnitTests/testQAHugeJSONAndTOML)

verbose=0
quick=0
nightly=0
build_only=0
args=()
while (( $# )); do
  case "$1" in
    --verbose) verbose=1; shift ;;
    --quick) quick=1; shift ;;
    --nightly) nightly=1; shift ;;
    --build-only) build_only=1; shift ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) args+=("$1"); shift ;;
  esac
done

# is_unit_selector <value>: the whole unit target or something inside it, never a prefix such as "Aere BrowserUnitTestsX".
is_unit_selector() { [[ "$1" == "Aere BrowserUnitTests" || "$1" == "Aere BrowserUnitTests/"?* ]]; }

has_only=0
only_values=()
expect_value=""      # the option whose separate value comes next (-only-testing, -test-iterations, ...)
for a in "${args[@]}"; do
  case "$a" in
    *"Aere BrowserUITests"*|*"Aere%20BrowserUITests"*)
      echo "error: refusing to run Aere BrowserUITests (XCUITest takes over the desktop; docs/development.md)" >&2; exit 64 ;;
    *"Aere BrowserE2ETests"*|*"Aere%20BrowserE2ETests"*)
      echo "error: tools/unit.sh runs only Aere BrowserUnitTests; E2E tests run with tools/e2e.sh" >&2; exit 64 ;;
  esac
  if [[ -n "$expect_value" ]]; then
    if [[ "$expect_value" == -only-testing ]]; then
      is_unit_selector "$a" || { echo "error: -only-testing must name Aere BrowserUnitTests or Aere BrowserUnitTests/... (got '$a')" >&2; exit 64; }
      only_values+=("$a")
    elif [[ "$expect_value" == -skip-testing ]]; then
      is_unit_selector "$a" || { echo "error: -skip-testing must name Aere BrowserUnitTests/... (got '$a')" >&2; exit 64; }
    fi
    expect_value=""
    continue
  fi
  case "$a" in
    -testPlan*|-xctestrun*|-only-test-configuration*|-skip-test-configuration*)
      echo "error: $a is not allowed here; select tests with -only-testing:\"Aere BrowserUnitTests/...\"" >&2; exit 64 ;;
    -scheme|-project|-workspace|-target|-destination|-derivedDataPath|-resultBundlePath|-scheme=*|-project=*|-workspace=*)
      echo "error: tools/unit.sh sets $a itself (AERE_UNIT_DD picks the derived data)" >&2; exit 64 ;;
    -only-testing)
      has_only=1; expect_value=-only-testing ;;
    -only-testing:*)
      has_only=1
      is_unit_selector "${a#-only-testing:}" || { echo "error: -only-testing must name Aere BrowserUnitTests or Aere BrowserUnitTests/... (got '$a')" >&2; exit 64; }
      only_values+=("${a#-only-testing:}") ;;
    -skip-testing)
      expect_value=-skip-testing ;;
    -skip-testing:*)
      is_unit_selector "${a#-skip-testing:}" || { echo "error: -skip-testing must name Aere BrowserUnitTests/... (got '$a')" >&2; exit 64; } ;;
    # xcodebuild options whose value is a separate argument: the value is never read as an action.
    -test-iterations|-test-repetition-relaunch-enabled|-parallel-testing-worker-count|-maximum-parallel-testing-workers|\
    -parallel-testing-enabled|-test-timeouts-enabled|-default-test-execution-time-allowance|\
    -maximum-test-execution-time-allowance|-collect-test-diagnostics|-maximum-concurrent-test-device-destinations|\
    -configuration|-sdk|-arch|-jobs|-toolchain|-xcconfig)
      expect_value="$a" ;;
    test|build|build-for-testing|test-without-building|clean|archive|analyze)
      echo "error: don't pass an xcodebuild action ('$a'); tools/unit.sh always runs 'test'" >&2; exit 64 ;;
  esac
done
[[ -n "$expect_value" ]] && { echo "error: $expect_value needs a value" >&2; exit 64; }
# The random test's settings reach the test host with xcodebuild's TEST_RUNNER_ prefix.
for v in AERE_SEED AERE_STEPS AERE_FIRST_SEED AERE_SEQUENCES AERE_SECONDS; do
  [[ -n "${(P)v:-}" ]] && export "TEST_RUNNER_$v=${(P)v}"
done
props=0
if (( ! has_only )); then
  if (( quick )) && [[ -n "${AERE_SEED:-}" ]]; then
    only_values=("Aere BrowserUnitTests/WorkspaceRandomUnitTests/testRandomActionsKeepTabsAndSpacesRight")
  else
    props=1
    only_values=("Aere BrowserUnitTests")
    if (( ! nightly )); then for t in "${nightly_tests[@]}"; do args+=(-skip-testing:"Aere BrowserUnitTests/$t"); done; fi
    if (( quick )); then for c in "${slow_classes[@]}"; do args+=(-skip-testing:"Aere BrowserUnitTests/$c"); done; fi
  fi
  args=(-only-testing:"${only_values[1]}" "${args[@]}")
elif (( quick )); then
  echo "error: --quick picks the tests itself; leave out -only-testing" >&2; exit 64
fi

# Cheapest check first: the app uses no private API name that isn't on the approved list.
"$ROOT/tools/check-private-api.py" || exit 65
# Every stored table, sidebar row kind, Library section and list row is written down in ManagedItems (and the check itself
# still catches one that isn't).
"$ROOT/tools/check-managed-items.sh" --self-test || exit 65
"$ROOT/tools/check-managed-items.sh" || exit 65

dd="${AERE_UNIT_DD:-/tmp/aere-dd-unit}"
dd="${dd%/}"
# /tmp is shared by every account: never build from derived data someone else owns or can write (audit SC-2).
if [[ -e "$dd" || -L "$dd" ]] && { [[ -L "$dd" || ! -O "$dd" ]] || [[ -n "$(find "$dd" -maxdepth 0 -perm -0002)" ]]; }; then
  echo "error: $dd is not a folder owned by $(id -un) and closed to others; remove it or set AERE_UNIT_DD" >&2; exit 1
fi

# One run per derived-data folder: a lock folder holding the owner's pid, as tools/e2e.sh's slot lock (a stale lock
# from a dead run is taken over). Another unit run at the same time needs its own AERE_UNIT_DD.
lock="$dd.lock"
# mkdir of the lock fails forever when the folder above it is missing: make that first.
mkdir -p "${lock:h}" || { echo "error: can't make ${lock:h} for $lock" >&2; exit 1; }
while ! mkdir "$lock" 2>/dev/null; do
  # Nothing there and still no lock (no permission, say): stop instead of trying forever.
  [[ -e "$lock" || -L "$lock" ]] || { echo "error: can't make the lock folder $lock" >&2; exit 1; }
  owner="$(cat "$lock/pid" 2>/dev/null || true)"
  if [[ -n "$owner" ]] && kill -0 "$owner" 2>/dev/null; then
    echo "error: $dd is in use (tools/unit.sh pid $owner); wait for it or set AERE_UNIT_DD" >&2
    exit 75
  fi
  rm -rf "$lock"
done
echo $$ > "$lock/pid"
# INT/TERM must end the script (a zsh trap without `exit` runs and then carries on).
props_pid=""
trap '[[ -n "$props_pid" ]] && kill "$props_pid" 2>/dev/null; rm -rf "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# AI is on-device only: refuse to test a tree that names Apple's server-side model, `fm` or a model provider.
"$ROOT/tools/ai-guard.sh" >/dev/null || { "$ROOT/tools/ai-guard.sh" >&2; exit 65; }

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$dd/Logs/unit"
result="$dd/Logs/unit/unit-$stamp.xcresult"
log="$dd/Logs/unit/unit-$stamp.log"
# Each test host records its storage id in $hosts (UnitHostLedger; xcodebuild passes TEST_RUNNER_* to the host without
# the prefix), so the cleanup below touches only this run's files. $run_start is the run's start for the age checks.
hosts="$dd/Logs/unit/unit-$stamp.hosts"
run_start="$dd/Logs/unit/unit-$stamp.start"
rm -rf "$hosts"
mkdir -p "$hosts"
: > "$run_start"
export TEST_RUNNER_AERE_UNIT_HOSTS_DIR="$hosts"
bundle_id="com.sanskarthapa.Aere-Browser.dev.unit"

echo "==> Unit tier: derived data $dd"
shown_joined=() shown_separate=()
for v in "${only_values[@]}"; do shown_joined+=("-only-testing:\"$v\""); shown_separate+=("-only-testing \"$v\""); done
echo "    tests: ${(j: :)shown_joined}  (same as: ${(j: :)shown_separate})"
echo "    log: $log"

started=$SECONDS
if (( build_only )); then
  # A sanitizer changes the build; every other option is about running.
  build_args=()
  for (( i = 1; i < ${#args}; i++ )); do [[ "${args[i]}" == -enable*Sanitizer ]] && build_args+=("${args[i]}" "${args[i+1]}"); done
  xcodebuild build-for-testing -skipPackagePluginValidation -project "Aere Browser.xcodeproj" -scheme "Aere Browser Unit" \
    -destination "platform=macOS" -derivedDataPath "$dd" "AERE_BUNDLE_SUFFIX=.unit" "${build_args[@]}" > "$log" 2>&1
  rc=$?
  if (( rc == 0 && props )); then (cd tools/props && swift build --build-tests -j 2) >> "$log" 2>&1; rc=$?; fi
  rm -rf "$hosts" "$run_start"
  (( rc == 0 )) && echo "==> Built in $(( SECONDS - started )) s" || { echo "==> Build failed: see $log"; grep -E 'error:' "$log" | head -10; }
  exit $rc
fi
cmd=(xcodebuild test -skipPackagePluginValidation
  -project "Aere Browser.xcodeproj"
  -scheme "Aere Browser Unit"
  -destination "platform=macOS"
  -derivedDataPath "$dd"
  -parallel-testing-enabled YES
  -resultBundlePath "$result"
  "AERE_BUNDLE_SUFFIX=.unit"
  "${args[@]}")
props_log="$dd/Logs/unit/unit-$stamp.props.log"
if (( props )); then
  (cd tools/props && exec swift test -j 2) > "$props_log" 2>&1 &
  props_pid=$!
fi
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
if s.get("startTime") and s.get("finishTime"):
    print("    tests, with the app starting: {:.1f} s".format(s["finishTime"] - s["startTime"]))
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
if (( props )); then
  wait $props_pid; props_rc=$?; props_pid=""
  if (( props_rc == 0 )); then
    echo "    property tests (tools/props): passed"
  else
    echo "    property tests (tools/props): FAILED; see $props_log (the first run in a checkout downloads tear)"
    grep -E 'error:|^✘|✗|Minimal counterexample|Replay natively' "$props_log" | head -20
    (( rc == 0 )) && rc=1
  fi
fi
# Remove what this run's hosts left: their /tmp/aere-uitest-<uuid>/ session folders and their defaults suites' plists
# when cfprefsd wrote them back empty (as tools/e2e.sh does for its slot). Only ids the hosts recorded in $hosts, only
# files and folders made after the run started and owned by this account; other runs' files are never touched.
sleep 2
removed_folders=0
removed_prefs=0
for entry in "$hosts"/*(N); do
  id="${entry:t}"
  [[ "$id" =~ '^[A-Za-z0-9_-]+$' ]] || continue
  folder="/tmp/aere-uitest-$id"
  if [[ -d "$folder" && ! -L "$folder" && -O "$folder" && "$folder" -nt "$run_start" ]]; then
    rm -rf "$folder" && (( removed_folders++ ))
  fi
  f="$HOME/Library/Preferences/$bundle_id.uitest.$id.plist"
  if [[ -f "$f" && ! -L "$f" && -O "$f" && "$f" -nt "$run_start" ]] && [[ $(stat -f %z "$f") -le 256 ]] \
     && [[ "$(/usr/bin/plutil -convert json -o - "$f" 2>/dev/null)" == "{}" ]]; then
    rm -f "$f" && (( removed_prefs++ ))
  fi
done
echo "    cleaned up: $removed_folders /tmp/aere-uitest-* folders, $removed_prefs empty $bundle_id.uitest.*.plist files"
rm -rf "$hosts" "$run_start"
exit $rc
