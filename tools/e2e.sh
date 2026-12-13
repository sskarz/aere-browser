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
#   tools/e2e.sh --slot 4 --real-ask -only-testing:"Aere BrowserE2ETests/RealAskProviderE2ETests"
#                                                  opt-in "Ask <provider>" check against the providers' LIVE sites (sets
#                                                  TEST_RUNNER_AERE_REAL_ASK=1): signed out, one harmless question each
#   tools/e2e.sh --slot 5 --real-ai -only-testing:"Aere BrowserE2ETests/RealAIE2ETests"
#                                                  opt-in check of Apple's REAL on-device model on this Mac (sets
#                                                  TEST_RUNNER_AERE_REAL_AI=1): no download, no prompt, invented text only
#
# Faster runs (docs/features/build-flavors-and-parallel-testing.md, "Faster runs"):
#   tools/e2e.sh --build-only                      compile the app and tests once (build-for-testing), run nothing
#   tools/e2e.sh --no-build ...                    run on that build (test-without-building); refuses if the sources
#                                                  changed since, so a run never tests stale code
#   tools/e2e.sh --workers 2 ...                   split the classes across 2 copies of the test host (XCTest parallel
#                                                  testing, one build); 1–3, default 1; 16 GB Macs: keep to 2
#   tools/e2e.sh --changed[=<ref>] ...             only the classes this branch touches against origin/main (or <ref>),
#                                                  picked by tools/e2e-affected.py; for review runs, never for releases
#   tools/e2e.sh --timings ...                     also print the slowest classes and tests from the result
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
real_ask=0
real_import=0
real_ai=0
wait_minutes=0
build_only=0
no_build=0
workers=1
changed=""
timings=0
args=()
while (( $# )); do
  case "$1" in
    --slot) slot="${2:-}"; shift 2 || { echo "error: --slot needs a number" >&2; exit 64; } ;;
    --slot=*) slot="${1#--slot=}"; shift ;;
    --verbose) verbose=1; shift ;;
    --wait) wait_minutes=90; shift ;;
    --wait=*) wait_minutes="${1#--wait=}"; shift ;;
    --real-sites) real_sites=1; shift ;;
    --real-ask) real_ask=1; shift ;;
    --real-import) real_import=1; shift ;;
    --real-ai) real_ai=1; shift ;;
    --build-only) build_only=1; shift ;;
    --no-build) no_build=1; shift ;;
    --workers) workers="${2:-}"; shift 2 || { echo "error: --workers needs a number" >&2; exit 64; } ;;
    --workers=*) workers="${1#--workers=}"; shift ;;
    --changed) changed="origin/main"; shift ;;
    --changed=*) changed="${1#--changed=}"; shift ;;
    --timings) timings=1; shift ;;
    -h|--help) sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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

(( build_only && no_build )) && { echo "error: --build-only and --no-build don't go together" >&2; exit 64; }
if [[ ! "$workers" =~ '^[1-3]$' ]]; then
  echo "error: --workers takes 1, 2 or 3 (got '$workers'); more copies of the host than that swap on a 16 GB Mac" >&2; exit 64
fi
if (( build_only )) && { (( workers > 1 )) || [[ -n "$changed" ]] || (( timings )); }; then
  echo "error: --workers, --changed and --timings are for runs; --build-only runs nothing" >&2; exit 64
fi

# --changed: only the classes this branch touches (tools/e2e-affected.py prints class names, ALL, or nothing).
if [[ -n "$changed" ]]; then
  (( has_only )) && { echo "error: --changed picks the classes itself; drop -only-testing" >&2; exit 64; }
  picked="$(/usr/bin/python3 -I "$ROOT/tools/e2e-affected.py" --base "$changed")" || { echo "error: tools/e2e-affected.py failed" >&2; exit 65; }
  if [[ "$picked" == "ALL" ]]; then
    echo "==> --changed: this change needs the whole suite (tools/e2e-affected.py --explain says why)"
  elif [[ -z "$picked" ]]; then
    echo "==> --changed: nothing here can change what a test sees (docs, art, benchmarks); no tests to run"
    exit 0
  else
    for c in ${(f)picked}; do args+=("-only-testing:Aere BrowserE2ETests/$c"); done
    has_only=1
    echo "==> --changed: ${#${(f)picked}} classes against $changed"
  fi
fi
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
# INT/TERM must end the script: a zsh trap without `exit` runs and then carries on, which would start the next
# xcodebuild pass after the lock was already released.
trap 'rm -rf "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

busy=0
for other in /tmp/aere-e2e-slot-*.lock(N); do
  p="$(cat "$other/pid" 2>/dev/null || true)"
  [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && (( busy++ ))
done
(( busy > 3 )) && echo "warning: $busy E2E runs at once; more than 2–3 slows every run and invites timeouts" >&2

# AI is on-device only: refuse to test a tree that names Apple's server-side model, `fm` or a model provider.
"$ROOT/tools/ai-guard.sh" >/dev/null || { "$ROOT/tools/ai-guard.sh" >&2; exit 65; }

# --no-build reuses the products in $dd; a stamp written after each build says which sources and slot they came
# from, so a run never tests code older than the tree it's started from.
fingerprint() {
  local head
  head="$(git rev-parse HEAD 2>/dev/null)" || return 0    # not a usable checkout: empty fingerprint, never matches
  {
    echo "$head"
    git diff --binary --no-ext-diff HEAD -- "Aere Browser" "Aere AgentKit" "Aere BrowserE2ETests" "Aere Browser.xcodeproj" aere
    git ls-files -o --exclude-standard -z -- "Aere Browser" "Aere AgentKit" "Aere BrowserE2ETests" "Aere Browser.xcodeproj" aere \
      | xargs -0 shasum 2>/dev/null
  } | shasum | cut -d' ' -f1
}
build_stamp="$dd/aere-e2e-build.stamp"
tree="$(fingerprint)"
if (( no_build )); then
  if [[ ! -f "$build_stamp" ]]; then
    echo "error: no build to reuse in $dd; run tools/e2e.sh${slot:+ --slot $slot} --build-only first" >&2; exit 66
  fi
  built_suffix="$(sed -n 's/^suffix=//p' "$build_stamp")"
  built_tree="$(sed -n 's/^tree=//p' "$build_stamp")"
  if [[ "$built_suffix" != "$suffix" ]]; then
    echo "error: $dd was built for slot '${built_suffix:-default}', not '$name'; build this slot with --build-only" >&2; exit 66
  fi
  if [[ -z "$tree" || "$built_tree" != "$tree" ]]; then
    echo "error: the sources changed since the build in $dd; run --build-only again (or drop --no-build)" >&2; exit 66
  fi
fi

swap_used_mb() { sysctl -n vm.swapusage 2>/dev/null | sed -n 's/.*used = \([0-9.]*\)M.*/\1/p' | cut -d. -f1; }
swap_before="$(swap_used_mb)"
if (( workers > 1 )); then
  # Each worker is a whole browser (WebKit processes included). Past ~6 GB of swap a 16 GB Mac is already
  # short of memory and more workers only add timeouts, so fall back to one.
  if [[ -n "$swap_before" ]] && (( swap_before > 6144 )); then
    echo "warning: ${swap_before} MB of swap in use; running with 1 worker instead of $workers (free memory first)" >&2
    workers=1
  fi
fi

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$dd/Logs/e2e"
result="$dd/Logs/e2e/e2e-$stamp.xcresult"
log="$dd/Logs/e2e/e2e-$stamp.log"

echo "==> E2E slot '$name': bundle id $bundle_id, derived data $dd"
echo "    tests: ${(j: :)${(@M)args:#-only-testing*}}"
echo "    log: $log"

# --workers: tests that need the pointer, the key window or full screen to themselves (tools/e2e-solo.txt) are
# skipped in the parallel pass and run afterwards on one worker, on the same build.
solo=()
passthrough=()     # the caller's arguments without their test selection, for the solo pass
if (( workers > 1 )); then
  only_values=()
  skip_values=()
  next=""
  for a in "${args[@]}"; do
    if [[ -n "$next" ]]; then
      [[ "$next" == only ]] && only_values+=("$a") || skip_values+=("$a")
      next=""; continue
    fi
    case "$a" in
      -only-testing) next=only ;;
      -only-testing:*) only_values+=("${a#-only-testing:}") ;;
      -skip-testing) next=skip ;;
      -skip-testing:*) skip_values+=("${a#-skip-testing:}") ;;
    esac
  done
  # Everything but -only-testing (with its value) goes to the solo pass too: the caller's -skip-testing,
  # retries, timeouts, settings.
  next=""
  for a in "${args[@]}"; do
    if [[ "$next" == only ]]; then next=""; continue; fi
    if [[ "$next" == skip ]]; then passthrough+=("$a"); next=""; continue; fi
    case "$a" in
      -only-testing) next=only ;;
      -only-testing:*) ;;
      -skip-testing) next=skip; passthrough+=("$a") ;;
      *) passthrough+=("$a") ;;
    esac
  done
  covered() {   # covered <full test id> <selector values...>: is the test inside any of the selectors?
    local full="$1"; shift
    local v
    for v in "$@"; do [[ "$full" == "$v" || "$full" == "$v/"* ]] && return 0; done
    return 1
  }
  for id in ${(f)"$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$ROOT/tools/e2e-solo.txt" 2>/dev/null)"}; do
    [[ -z "$id" ]] && continue
    full="Aere BrowserE2ETests/$id"
    covered "$full" "${only_values[@]}" || continue
    covered "$full" "${skip_values[@]}" && continue     # the caller skipped it
    solo+=("$id")
  done
  # A run of nothing but solo tests just runs them, on one pass.
  only_solo=1
  for v in "${only_values[@]}"; do (( ${solo[(Ie)${v#Aere BrowserE2ETests/}]} )) || { only_solo=0; break; }; done
  (( only_solo )) && solo=()
  for id in "${solo[@]}"; do args+=("-skip-testing:Aere BrowserE2ETests/$id"); done
fi

(( workers > 1 )) && echo "    workers: $workers copies of the test host (XCTest parallel testing)"

base=(-skipPackagePluginValidation
  -project "Aere Browser.xcodeproj"
  -scheme "Aere Browser"
  -destination "platform=macOS"
  -derivedDataPath "$dd"
  "AERE_BUNDLE_SUFFIX=$suffix")

# --real-sites: the opt-in real-website tests (RealSitesE2ETests, RealSiteRenderingE2ETests) load public pages.
# xcodebuild passes TEST_RUNNER_* variables to the test host as the same name without the prefix.
(( real_sites )) && export TEST_RUNNER_AERE_REAL_SITES=1 && echo "    real sites: ON (TEST_RUNNER_AERE_REAL_SITES=1; read-only public websites)"

# --real-ask: RealAskProviderE2ETests opens each "Ask <provider>" site (ChatGPT, Gemini, Claude, Perplexity, Copilot,
# Mistral) in the throwaway signed-out test session and lets Aere send ONE short invented question to each; providers
# that need an account must end in the sign-in wait. ASK-REAL lines; snapshots ask-<provider>.png.
(( real_ask )) && export TEST_RUNNER_AERE_REAL_ASK=1 && echo "    real Ask providers: ON (TEST_RUNNER_AERE_REAL_ASK=1; one invented question to each provider's live site)"

# --real-import: RealBrowserImportE2ETests copies (read-only) the real browsers' bookmark / history / session files
# to /tmp/aere-real-import-<uuid>/ and imports from the copies into the test session's throwaway storage. It
# refuses to run in anything but a Dev bundle id. Only counts and timings are printed (REAL-IMPORT lines).
(( real_import )) && export TEST_RUNNER_AERE_REAL_IMPORT=1 && echo "    real import: ON (TEST_RUNNER_AERE_REAL_IMPORT=1; read-only copies of this Mac's browser data, Dev build only)"

# --real-ai: RealAIE2ETests uses Apple's real on-device model (only with --ai-engine=apple in the session). It never
# downloads a model or shows a prompt; it skips when the model isn't available. Invented text only; M16-METRIC lines.
(( real_ai )) && export TEST_RUNNER_AERE_REAL_AI=1 && echo "    real AI: ON (TEST_RUNNER_AERE_REAL_AI=1; Apple's on-device model on this Mac, invented text only)"

# run_xcodebuild <log> <command...>: sets rc to xcodebuild's exit status.
run_xcodebuild() {
  local out="$1"; shift
  if (( verbose )); then
    "$@" 2>&1 | tee "$out"
    rc=${pipestatus[1]}
  else
    # Show failures and the final verdict as they happen, not the whole log.
    "$@" 2>&1 | tee "$out" | grep --line-buffered -E 'REAL-IMPORT |M16-METRIC |\.swift:[0-9]+(:[0-9]+)?: error: |^error: |^xcodebuild: error|Test Case .* failed|^\*\* (TEST|BUILD) |^Testing failed|^Test session results'
    rc=${pipestatus[1]}
  fi
}

# Build (unless --no-build), then test on that build: build-for-testing, then test-without-building. The stamp
# for --no-build goes away before compiling starts and comes back only when the build succeeded, so an
# interrupted or failed build never leaves a stamp next to half-built products.
rc=0
if (( ! no_build )); then
  rm -f "$build_stamp"
  build_log="$log"
  (( build_only )) || build_log="$dd/Logs/e2e/e2e-$stamp-build.log"
  echo "    building (build-for-testing)"
  run_xcodebuild "$build_log" xcodebuild build-for-testing "${base[@]}" -resultBundlePath "$dd/Logs/e2e/e2e-$stamp-build.xcresult" "${args[@]}"
  if (( rc == 0 )) && grep -qE '^\*\* TEST BUILD SUCCEEDED \*\*' "$build_log"; then
    printf 'suffix=%s\ntree=%s\nbuilt=%s\n' "$suffix" "$tree" "$stamp" > "$build_stamp"
  else
    (( rc == 0 )) && rc=65
    echo "==> Build failed ($name): see $build_log"
    exit $rc
  fi
fi

if (( build_only )); then
  elapsed=$SECONDS
  echo "==> Built ($name) in $(( elapsed / 60 )) min $(( elapsed % 60 )) s; run tests on it with tools/e2e.sh${slot:+ --slot $slot} --no-build ..."
  exit 0
fi

cmd=(xcodebuild test-without-building "${base[@]}" -resultBundlePath "$result" "${args[@]}")
# The scheme keeps parallel testing off; --workers turns it on for this run only. Classes are the unit XCTest
# hands out, so a slow class still runs on one worker.
(( workers > 1 )) && cmd+=(-parallel-testing-enabled YES -parallel-testing-worker-count "$workers"
                           -maximum-parallel-testing-workers "$workers")
run_xcodebuild "$log" "${cmd[@]}"
results=("$result")

if (( ${#solo} )); then
  main_rc=$rc
  solo_result="$dd/Logs/e2e/e2e-$stamp-solo.xcresult"
  solo_log="$dd/Logs/e2e/e2e-$stamp-solo.log"
  echo "==> ${#solo} tests that need the pointer or the screen to themselves, on one worker (tools/e2e-solo.txt)"
  solo_cmd=(xcodebuild test-without-building "${base[@]}" -resultBundlePath "$solo_result" "${passthrough[@]}")
  for id in "${solo[@]}"; do solo_cmd+=("-only-testing:Aere BrowserE2ETests/$id"); done
  run_xcodebuild "$solo_log" "${solo_cmd[@]}"
  (( main_rc != 0 )) && rc=$main_rc
  results+=("$solo_result")
fi

elapsed=$SECONDS
swap_after="$(swap_used_mb)"

echo "==> Result ($name): $(( elapsed / 60 )) min $(( elapsed % 60 )) s; swap ${swap_before:-?} -> ${swap_after:-?} MB"
for result in "${results[@]}"; do
(( ${#results} > 1 )) && echo "    ${result:t}:"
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
  if (( timings )); then
    # Slowest classes and tests (seconds of test time; with --workers the classes overlap in wall time).
    xcrun xcresulttool get test-results tests --path "$result" --compact 2>/dev/null | /usr/bin/python3 -I -c '
import json, sys
try:
    root = json.load(sys.stdin)
except Exception:
    print("    (no per-test timings in the result bundle)"); sys.exit(0)
def secs(n):
    d = n.get("durationInSeconds")
    if isinstance(d, (int, float)):
        return float(d)
    total = 0.0
    for part in str(n.get("duration", "")).split():      # "0.42s", "1m 5s", "120ms"
        try:
            if part.endswith("ms"):
                total += float(part[:-2]) / 1000
            elif part.endswith("s"):
                total += float(part[:-1])
            elif part.endswith("m"):
                total += float(part[:-1]) * 60
            elif part.endswith("h"):
                total += float(part[:-1]) * 3600
        except ValueError:
            pass
    return total
classes, tests = {}, []
def walk(n, cls=None):
    kind = n.get("nodeType", "")
    if kind == "Test Suite":
        cls = n.get("name", "?")
    if kind == "Test Case":
        t = secs(n)
        tests.append((t, "{}/{}".format(cls, n.get("name", "?"))))
        classes[cls] = classes.get(cls, 0.0) + t
    for c in n.get("children", []) or []:
        walk(c, cls)
for n in root.get("testNodes", []):
    walk(n)
if not tests:
    print("    (no per-test timings in the result bundle)"); sys.exit(0)
print("    test time {:.0f} s over {} tests; slowest classes:".format(sum(t for t, _ in tests), len(tests)))
for c, t in sorted(classes.items(), key=lambda kv: -kv[1])[:15]:
    print("      {:7.1f} s  {}".format(t, c))
print("    slowest tests:")
for t, n in sorted(tests, reverse=True)[:10]:
    print("      {:7.1f} s  {}".format(t, n))
'
  fi
  echo "    result bundle: $result"
else
  echo "    no result bundle (xcodebuild stopped before testing; see ${result%.xcresult}.log)"
fi
done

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
