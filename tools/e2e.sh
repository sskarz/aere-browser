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
#   tools/e2e.sh ... --real-import=/tmp/test-home  the same, reading browsers from a test home (filled by tools/import-fill)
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
#   tools/e2e.sh --workers 2 ...                   run on 2 copies of the test host at once, on one build, each with
#                                                  an even share of the tests (by the times in tools/e2e-times.tsv);
#                                                  default 1, at most what this Mac's memory carries (3 on 16 GB, 8 on
#                                                  24 GB; $AERE_E2E_MAX_WORKERS to change it)
#   tools/e2e.sh --changed[=<ref>] ...             only the classes this branch touches against origin/main (or <ref>),
#                                                  picked by tools/e2e-affected.py; for review runs, never for releases
#   tools/e2e.sh --timings ...                     also print the slowest classes and tests from the result
#   tools/e2e.sh --premerge                        before a merge, under 3 minutes after the build: the fixed-sleep check,
#                                                  tools/unit.sh, the [premerge] tests of tools/e2e-expectations.txt, then
#                                                  the tests nearest this branch's change that still fit (by the times in
#                                                  tools/e2e-times.tsv). The full suite runs at night and before a release
#   tools/e2e.sh --release-checks                  before a release, next to the full suite: the [release] tests of
#                                                  tools/e2e-expectations.txt on real public websites, one by one
#
# Flakes and new tests (docs/features/build-flavors-and-parallel-testing.md, "Flakes, retries and --verify"):
#   Every run retries each failed test once, alone (one worker, after the other passes), and reports it as
#   FLAKY (failed, then passed alone) or FAILED. A flaky result doesn't fail the run but always shows in the verdict
#   and goes into the flake log (~/Library/Logs/Aere/e2e-flakes.tsv, or $AERE_E2E_FLAKE_LOG).
#   tools/e2e.sh --strict ...                      no retry: any failure fails the run (releases, flake hunting)
#   tools/e2e.sh --verify[=N] [...]                gate for new and changed tests: runs the test methods this branch
#                                                  adds or changes (or the -only-testing ones) N times in one host
#                                                  (default 10, 10-20), then 3 times more while the CPU is busy; stops
#                                                  at the first failure; 20-minute cap. Needs a build (--no-build ok)
#   tools/e2e.sh --flake-report[=DAYS]             top offenders in the flake log (default 7 days), then exit
#   tools/e2e.sh --include-quarantined ...         also run the [quarantined] tests of tools/e2e-expectations.txt
#   tools/e2e.sh --nightly ...                     also run the [nightly] tests
#   tools/e2e.sh --no-preflight ...                skip the checks before a run (cursor, memory, leftovers, display)
#
# tools/e2e-expectations.txt lists the special tests (solo, flaky, slow, quarantined, nightly, ultrawide), each with
# a date and a reason. It is checked against the real tests before every run: a missing test or an expired
# quarantine stops the run.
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
# left in the slot's folder (0 after a clean run). Exit status: 0 when nothing FAILED (tests listed under [flaky] in
# tools/e2e-expectations.txt that passed alone don't count), non-zero when a test failed again alone, a class or host
# failed outside a test, a test host crashed or never started, a result bundle couldn't be read, or xcodebuild failed
# without a failed test; 3 when the only problem is NEW flaky tests (failed in the run, passed alone, not listed under
# [flaky]): they are printed as "NEW FLAKY" and must be fixed or listed; --verify: non-zero on any failure or when it
# hits its 20-minute cap.
set -uo pipefail

ROOT="${0:A:h:h}"
cd "$ROOT"

slot=""
verbose=0
real_sites=0
real_ask=0
real_import=0
real_import_home=""
real_ai=0
wait_minutes=0
build_only=0
no_build=0
workers=1
changed=""
premerge=0
release_checks=0
workers_given=0
timings=0
strict=0
verify=0
flake_report=""
include_quarantined=0
nightly=0
preflight=1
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
    --real-import=*) real_import=1; real_import_home="${1#--real-import=}"; shift ;;
    --real-ai) real_ai=1; shift ;;
    --build-only) build_only=1; shift ;;
    --no-build) no_build=1; shift ;;
    --premerge) premerge=1; shift ;;
    --release-checks) release_checks=1; shift ;;
    --workers) workers_given=1; workers="${2:-}"; shift 2 || { echo "error: --workers needs a number" >&2; exit 64; } ;;
    --workers=*) workers_given=1; workers="${1#--workers=}"; shift ;;
    --changed) changed="origin/main"; shift ;;
    --changed=*) changed="${1#--changed=}"; shift ;;
    --timings) timings=1; shift ;;
    --strict) strict=1; shift ;;
    --verify) verify=10; shift ;;
    --verify=) verify=bad; shift ;;
    --verify=*) verify="${1#--verify=}"; shift ;;
    --flake-report) flake_report=7; shift ;;
    --flake-report=*) flake_report="${1#--flake-report=}"; shift ;;
    --include-quarantined) include_quarantined=1; shift ;;
    --nightly) nightly=1; shift ;;
    --no-preflight) preflight=0; shift ;;
    -h|--help) sed -n '2,70p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) args+=("$1"); shift ;;
  esac
done

support=(/usr/bin/python3 -I "$ROOT/tools/e2e-support.py")
flake_log="${AERE_E2E_FLAKE_LOG:-$HOME/Library/Logs/Aere/e2e-flakes.tsv}"

if [[ -n "$flake_report" ]]; then
  [[ "$flake_report" =~ '^[0-9]+$' ]] || { echo "error: --flake-report takes whole days (got '$flake_report')" >&2; exit 64; }
  exec "${support[@]}" flake-report --days "$flake_report" --log "$flake_log"
fi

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
if [[ "$verify" != 0 ]]; then
  if [[ ! "$verify" =~ '^[0-9]+$' ]] || (( verify < 2 || verify > 100 )); then
    echo "error: --verify takes a repeat count from 2 to 100 (got '$verify')" >&2; exit 64
  fi
  (( build_only )) && { echo "error: --verify runs tests; drop --build-only" >&2; exit 64; }
  [[ -n "$changed" ]] && { echo "error: --verify picks the changed test methods itself; drop --changed" >&2; exit 64; }
  (( strict )) && echo "note: --verify never retries; --strict changes nothing" >&2
  (( workers > 1 )) && echo "note: --verify runs in one host; --workers is ignored" >&2
  workers=1
fi

if (( premerge )); then
  if (( has_only || build_only || verify || strict || nightly )) || [[ -n "$changed" ]]; then
    echo "error: --premerge picks the tests itself; it goes only with --slot, --workers, --no-build and --timings" >&2; exit 64
  fi
  (( workers_given )) || workers=3
fi

if (( release_checks )); then
  if (( has_only || build_only || verify || nightly || premerge || workers_given || include_quarantined || real_ask || real_import || real_ai || ${#args} )) || [[ -n "$changed" ]]; then
    echo "error: --release-checks picks the tests itself and runs them one by one; it goes only with --slot, --no-build, --strict and --timings" >&2; exit 64
  fi
fi

# The expectations file must name real tests, and no quarantine may have expired.
"${support[@]}" expectations check || { echo "error: fix tools/e2e-expectations.txt first" >&2; exit 65; }
# Each worker is a whole browser with its WebKit processes, so memory sets the limit: 3 on 16 GB, 8 from 24 GB up.
max_workers="${AERE_E2E_MAX_WORKERS:-}"
if [[ -z "$max_workers" ]]; then
  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 ))
  max_workers=3
  (( mem_gb >= 24 )) && max_workers=8
fi
[[ "$max_workers" =~ '^[1-9][0-9]?$' ]] || { echo "error: AERE_E2E_MAX_WORKERS takes a number from 1 to 99 (got '$max_workers')" >&2; exit 64; }
(( ! workers_given && workers > max_workers )) && workers=$max_workers     # --premerge's own default
if [[ ! "$workers" =~ '^[1-9][0-9]?$' ]] || (( workers > max_workers )); then
  echo "error: --workers takes 1 to $max_workers on this Mac (got '$workers'); each is a whole browser (AERE_E2E_MAX_WORKERS changes the limit)" >&2; exit 64
fi
if (( build_only )) && { (( workers > 1 )) || [[ -n "$changed" ]] || (( timings )); }; then
  echo "error: --workers, --changed and --timings are for runs; --build-only runs nothing" >&2; exit 64
fi

# --release-checks: the real-website tests named in [release], with every switch they need.
if (( release_checks )); then
  picked="$("${support[@]}" expectations list release)"
  [[ -n "$picked" ]] || { echo "error: the [release] list in tools/e2e-expectations.txt is empty" >&2; exit 65; }
  for t in ${(f)picked}; do args+=("-only-testing:Aere BrowserE2ETests/$t"); done
  has_only=1
  real_sites=1
  export TEST_RUNNER_AERE_REAL_ADBLOCK=1 TEST_RUNNER_AERE_REAL_EXTENSIONS=1
  echo "==> --release-checks: ${#args} tests on real sites; one whose site doesn't answer is skipped and named at the end"
fi

# --changed and --verify compare with origin/main: bring it up to date first (a stale ref picks other PRs' tests).
if [[ -n "$changed" || "$verify" != 0 ]] || (( premerge )) && [[ "${changed:-origin/main}" == origin/main ]]; then
  git fetch -q origin main 2>/dev/null || echo "warning: could not fetch origin/main; comparing with the local copy, which may be stale" >&2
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
    picked_classes=(${(f)picked})
    for c in "${picked_classes[@]}"; do args+=("-only-testing:Aere BrowserE2ETests/$c"); done
    has_only=1
    echo "==> --changed: ${#picked_classes} classes against $changed"
  fi
fi
# --verify: the test methods this branch adds or changes against origin/main, unless the caller named tests.
if (( verify )) && (( ! has_only )); then
  picked="$("${support[@]}" changed-tests --base origin/main)" || { echo "error: could not work out the changed tests" >&2; exit 65; }
  if [[ -z "$picked" ]]; then
    echo "==> --verify: this branch adds or changes no test methods; nothing to verify"
    exit 0
  fi
  picked_tests=(${(f)picked})
  for t in "${picked_tests[@]}"; do args+=("-only-testing:Aere BrowserE2ETests/$t"); done
  has_only=1
  echo "==> --verify: ${#picked_tests} changed test methods against origin/main"
  (( ${#picked_tests} > 30 )) && echo "    note: that many tests may not finish $verify runs inside the 20-minute cap; name fewer with -only-testing" >&2
fi
swap_used_mb() { sysctl -n vm.swapusage 2>/dev/null | sed -n 's/.*used = \([0-9.]*\)M.*/\1/p' | cut -d. -f1; }

# --premerge: the cheap checks first, then the tests that fit (picked by tools/e2e-support.py premerge).
premerge_cap=180
premerge_notes=()
if (( premerge )); then
  # As for every run below, but before the tests are picked: how many fit depends on the workers.
  swap_now="$(swap_used_mb)"
  [[ -n "$swap_now" ]] && (( swap_now > 6144 )) && workers=1
  echo "==> --premerge"
  sleeps="$("$ROOT/tools/check-test-sleeps.sh" --against=origin/main 2>&1)" || { print -r -- "$sleeps" | grep -v '^    ' >&2; exit 65; }
  print -r -- "$sleeps" | tail -1 | sed 's/^==> /    sleep check: /'
  picked="$("${support[@]}" premerge --workers "$workers" --base origin/main)" || exit 65
  picked_tests=(${(f)picked})
  for t in "${picked_tests[@]}"; do
    if [[ "$t" == "!"* ]]; then premerge_notes+=("${t#!}"); echo "    ${t#!}"; continue; fi
    args+=("-only-testing:Aere BrowserE2ETests/$t")
  done
  has_only=1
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
# (A build-only run never touches the pointer: tools/playtest/pt doesn't wait for it.)
(( build_only )) && : > "$lock/build-only"
# INT/TERM must end the script: a zsh trap without `exit` runs and then carries on, which would start the next
# xcodebuild pass after the lock was already released.
trap 'rm -rf "$lock"' EXIT     # replaced below once the run's helpers exist
trap 'exit 130' INT
trap 'exit 143' TERM

count_other_runs() {   # live E2E runs in other slots (a slot lock whose owner is still running)
  local n=0 other p
  for other in /tmp/aere-e2e-slot-*.lock(N); do
    [[ "$other" == "$lock" ]] && continue
    p="$(cat "$other/pid" 2>/dev/null || true)"
    [[ -n "$p" ]] && kill -0 "$p" 2>/dev/null && (( n++ ))
  done
  echo $n
}
# A real-input play-test (tools/playtest/pt) moves the real pointer and takes focus: pointer and focus tests would
# flake under it. Wait for it (play-tests are short); after 20 min run anyway with a warning.
playtest_lock="/tmp/aere-playtest-$(id -un)/input.lock"
pt_waited=0
while (( ! build_only )) && [[ -f "$playtest_lock/owner" ]]; do
  pt_pid="$(cut -d' ' -f2 "$playtest_lock/owner" 2>/dev/null || true)"
  [[ -n "$pt_pid" ]] && kill -0 "$pt_pid" 2>/dev/null || break
  if (( pt_waited >= 1200 )); then
    echo "warning: a real-input play-test is still running (pid $pt_pid); pointer/focus tests may flake" >&2; break
  fi
  (( pt_waited )) || echo "==> a real-input play-test is running (tools/playtest/pt, pid $pt_pid); waiting up to 20 min"
  sleep 15; (( pt_waited += 15 ))
done

others="$(count_other_runs)"
busy=$(( others + 1 ))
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

# Who runs where. The caller's selection (-only-testing / -skip-testing values) decides which entries of
# tools/e2e-expectations.txt matter for this run.
only_values=()
skip_values=()
passthrough=()     # the caller's arguments without their test selection, for the solo and retry passes
next=""
for a in "${args[@]}"; do
  if [[ -n "$next" ]]; then
    [[ "$next" == only ]] && only_values+=("$a") || { skip_values+=("$a"); passthrough+=("$a"); }
    next=""; continue
  fi
  case "$a" in
    -only-testing) next=only ;;
    -only-testing:*) only_values+=("${a#-only-testing:}") ;;
    -skip-testing) next=skip; passthrough+=("$a") ;;
    -skip-testing:*) skip_values+=("${a#-skip-testing:}"); passthrough+=("$a") ;;
    *) passthrough+=("$a") ;;
  esac
done
covered() {   # covered <full test id> <selector values...>: is the test inside any of the selectors?
  local full="$1"; shift
  local v
  for v in "$@"; do [[ "$full" == "$v" || "$full" == "$v/"* ]] && return 0; done
  return 1
}
named_exactly() {   # named_exactly <id>: did the caller pick this test or class by name, or a test inside it?
  local v
  for v in "${only_values[@]}"; do
    [[ "$v" == "Aere BrowserE2ETests/$1" || "$v" == "Aere BrowserE2ETests/$1/"* ]] && return 0
  done
  return 1
}
expectation_ids() { "${support[@]}" expectations list "$@" || { echo "error: tools/e2e-expectations.txt" >&2; exit 65; }; }

# [quarantined] and [nightly] tests are skipped unless asked for (or named exactly with -only-testing).
held=()
held_sections=()
(( include_quarantined )) || held_sections+=(quarantined)
(( nightly )) || held_sections+=(nightly)
if (( ${#held_sections} )); then
  for id in ${(f)"$(expectation_ids "${held_sections[@]}")"}; do
    [[ -z "$id" ]] && continue
    full="Aere BrowserE2ETests/$id"
    covered "$full" "${only_values[@]}" || continue
    covered "$full" "${skip_values[@]}" && continue
    named_exactly "$id" && continue
    held+=("$id")
    args+=("-skip-testing:$full"); passthrough+=("-skip-testing:$full")
  done
  (( ${#held} )) && echo "    held back (tools/e2e-expectations.txt [${(j:/:)held_sections}]): ${#held} — ${(j:, :)held}"
fi

# --workers: tests that need the pointer, the key window or full screen to themselves ([solo] in
# tools/e2e-expectations.txt) are skipped in the parallel pass and run afterwards on one worker, on the same build.
solo=()
only_solo=0
if (( workers > 1 && ! verify )); then
  for id in ${(f)"$(expectation_ids solo)"}; do
    [[ -z "$id" ]] && continue
    full="Aere BrowserE2ETests/$id"
    covered "$full" "${only_values[@]}" || continue
    covered "$full" "${skip_values[@]}" && continue     # the caller skipped it
    (( ${held[(Ie)$id]} )) && continue
    solo+=("$id")
  done
  # A run of nothing but solo tests just runs them, on one worker.
  only_solo=1
  for v in "${only_values[@]}"; do (( ${solo[(Ie)${v#Aere BrowserE2ETests/}]} )) || { only_solo=0; break; }; done
  (( only_solo )) && { solo=(); workers=1; }
  for id in "${solo[@]}"; do args+=("-skip-testing:Aere BrowserE2ETests/$id"); done
fi

if (( workers > 1 )); then
  echo "    workers: $workers copies of the test host, each with an even share of the tests"
  echo "    logs: ${log%.log}-w<worker>.log"
else
  echo "    log: $log"
fi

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
if [[ -n "$real_import_home" ]]; then
  [[ -d "$real_import_home" ]] || { echo "error: --real-import=$real_import_home is not a folder" >&2; exit 64; }
  export TEST_RUNNER_AERE_REAL_IMPORT_HOME="$real_import_home"
  echo "    real import home: $real_import_home (instead of this Mac's own home)"
fi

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

# run_shares <arguments...>: --workers N. Each worker is an xcodebuild of its own on the same build, with an even share
# of the tests by the times in tools/e2e-times.tsv (tools/e2e-support.py shares). XCTest's own parallel testing hands
# out whole classes in its own order, so a long class that came late left the other workers idle for the last 90 s.
# Sets rc (the first share's status that isn't 0), results and share_logs, and broken_share when a share failed without
# a failed test in its results: it ended early, so tests may be missing whatever the other shares say.
share_pids=()
share_tail=""
stop_shares() {
  local i pid
  local -a left
  [[ -n "$share_tail" ]] && kill "$share_tail" 2>/dev/null
  share_tail=""
  (( ${#share_pids} )) || return 0
  kill -INT "${share_pids[@]}" 2>/dev/null     # as Ctrl-C does, so each ends its test host
  for i in {1..20}; do
    left=()
    for pid in "${share_pids[@]}"; do kill -0 "$pid" 2>/dev/null && left+=("$pid"); done
    share_pids=("${left[@]}")
    (( ${#share_pids} )) || return 0
    sleep 0.5
  done
  kill -KILL "${share_pids[@]}" 2>/dev/null
  share_pids=()
}
share_logs=()
broken_share=0
broken_without_failure() {   # broken_without_failure <status> <result bundle>
  (( $1 )) && [[ -z "$("${support[@]}" failures "$2" 2>/dev/null)" ]]
}
run_shares() {
  local plan line n pid status_n
  local xctestruns=("$dd/Build/Products/Aere Browser_"*.xctestrun(N))
  (( ${#xctestruns} == 1 )) || { echo "error: expected one .xctestrun in $dd/Build/Products, found ${#xctestruns}; build again" >&2; rc=66; return; }
  local -a selection others mine
  local next=""
  for line in "$@"; do     # the test selection goes to the planner; anything else to every xcodebuild
    if [[ -n "$next" ]]; then selection+=("$line"); next=""; continue; fi
    case "$line" in
      -only-testing|-skip-testing) selection+=("$line"); next=1 ;;
      -only-testing:*|-skip-testing:*) selection+=("$line") ;;
      *) others+=("$line") ;;
    esac
  done
  plan="$("${support[@]}" shares --workers "$workers" -- "${selection[@]}")" || { echo "error: could not share out the tests" >&2; rc=65; return; }
  echo "    shares: $(print -r -- "$plan" | sed -n 's/^=[0-9]*\t\(.*\)/\1 s/p' | paste -sd, - | sed 's/,/, /g') expected"
  results=(); share_logs=(); share_pids=()
  for n in ${(f)"$(print -r -- "$plan" | sed -n 's/^=\([0-9]*\)\t.*/\1/p')"}; do
    (( n > 1 )) && sleep 1       # a browser needs the most memory while it starts: not all of them at once
    mine=(${(f)"$(print -r -- "$plan" | sed -n "s/^$n\t//p")"})
    results+=("$dd/Logs/e2e/e2e-$stamp-w$n.xcresult"); share_logs+=("$dd/Logs/e2e/e2e-$stamp-w$n.log")
    : >"${share_logs[-1]}"
    # A shell starts background commands with Ctrl-C ignored, and stop_shares and the watchdog stop with that signal.
    ( trap - INT
      exec xcodebuild test-without-building -xctestrun "${xctestruns[1]}" -destination "platform=macOS" \
        -parallel-testing-enabled NO -resultBundlePath "${results[-1]}" "${others[@]}" "${mine[@]}" \
        >"${share_logs[-1]}" 2>&1 </dev/null ) &
    share_pids+=($!)
  done
  # Failures as they happen, as in run_xcodebuild.
  local shown='\.swift:[0-9]+(:[0-9]+)?: error: |^xcodebuild: error|Test Case .* failed'
  (( verbose )) && shown=''
  tail -q -n +1 -F "${share_logs[@]}" 2>/dev/null > >(grep --line-buffered -E "$shown") &
  share_tail=$!
  rc=0
  local -a all_pids=("${share_pids[@]}")
  for n in {1..${#all_pids}}; do
    pid="${all_pids[n]}"
    wait "$pid"; status_n=$?
    share_pids=("${(@)share_pids:#$pid}")
    (( rc == 0 )) && rc=$status_n
    if broken_without_failure "$status_n" "${results[n]}"; then
      broken_share=1
      echo "    worker $n stopped with status $status_n and no failed test; see ${share_logs[n]}" >&2
    fi
  done
  sleep 1                      # the last lines of the logs
  stop_shares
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
  rm -f "$dd/Build/Products/"*.xctestrun(N)     # its name has the SDK version: an Xcode update would leave the old one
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

# --premerge: the 3 minutes start here, with everything built. A failing unit test stops it before any window opens.
if (( premerge )); then
  # Its own derived data per slot, so two worktrees can do this at once.
  export AERE_UNIT_DD="${AERE_UNIT_DD:-/tmp/aere-dd-unit${slot:+-slot$slot}}"
  "$ROOT/tools/unit.sh" --build-only || exit 65
  premerge_start=$SECONDS
  unit_capped="$dd/Logs/e2e/e2e-$stamp.unit-capped"
  "$ROOT/tools/unit.sh" &
  unit_pid=$!
  ( sleep $(( premerge_cap - 60 )) || exit; : > "$unit_capped"
    pkill -INT -P "$unit_pid"; sleep 5; pkill -KILL -P "$unit_pid"; kill "$unit_pid" ) </dev/null >/dev/null 2>&1 &
  unit_cap_pid=$!
  trap 'pkill -INT -P "$unit_pid"; kill "$unit_pid"; pkill -P "$unit_cap_pid"; kill "$unit_cap_pid"; rm -rf "$lock"' EXIT
  wait $unit_pid; unit_rc=$?
  pkill -P "$unit_cap_pid" 2>/dev/null; kill "$unit_cap_pid" 2>/dev/null
  trap 'rm -rf "$lock"' EXIT
  if [[ -e "$unit_capped" ]]; then
    echo "==> --premerge FAILED: the unit tests were stopped after $(( premerge_cap - 60 )) s (one hangs, or the Mac is busy)"; exit 124
  fi
  (( unit_rc == 0 )) || { echo "==> --premerge FAILED: unit tests"; exit 1; }
fi

# Preflight: what a failure needs to be read later, and what would make tests fail for reasons of their own.
# It only looks and reports; the one thing it changes is the pointer's position, and only when no other run is
# going (tests that use the real pointer fail when it is parked bottom-right, and another run's pointer tests
# must not be disturbed).
display="?"
if (( preflight )); then
  echo "==> Preflight"
  display="$(/usr/bin/osascript -l JavaScript -e '
ObjC.import("AppKit");
var screens = $.NSScreen.screens, main = $.NSScreen.mainScreen, f = main.frame;
Math.round(f.size.width) + "x" + Math.round(f.size.height) + " @" + main.backingScaleFactor + "x, " + screens.count + " display(s)"' 2>/dev/null)" || display="?"
  echo "    display: ${display:-?}"
  others="$(count_other_runs)"     # again: a build may have taken minutes, and another run may have started
  if (( others == 0 )); then
    # CGWarpMouseCursorPosition moves the pointer without posting an event (no Accessibility needed).
    if /usr/bin/osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); $.CGWarpMouseCursorPosition({x: 120, y: 120}); "ok"' >/dev/null 2>&1; then
      echo "    pointer: parked near the top-left of the main display"
    else
      echo "    warning: could not park the pointer; tests that use the real pointer can fail if it sits bottom-right" >&2
    fi
  else
    echo "    pointer: left where it is ($others other run(s) going)"
  fi
  free_pct="$(sysctl -n kern.memorystatus_level 2>/dev/null)"
  echo "    memory: ${free_pct:-?}% available, swap ${swap_before:-?} MB used"
  if [[ -n "$free_pct" ]] && (( free_pct < 20 )); then
    echo "    warning: only ${free_pct}% of memory is available; expect timeouts (close Simulators or other runs first)" >&2
  fi
  sims="$(pgrep -x Simulator | wc -l | tr -d ' ')"
  booted="$(xcrun simctl list devices booted 2>/dev/null | grep -c '(Booted)')"
  (( sims > 0 || booted > 0 )) && echo "    warning: Simulator is open ($sims app, $booted booted devices); it costs memory the test hosts need" >&2
  # Test hosts from runs that are not going any more (another slot's hosts are fine). Reported, never killed.
  hosts=(${(f)"$(pgrep -f 'Build/Products/Debug/Aere Browser Dev\.app/Contents/MacOS/' 2>/dev/null)"})
  if (( ${#hosts} > 0 && others == 0 )); then
    echo "    warning: ${#hosts} Aere test host(s) still running with no other run going (pids ${(j:, :)hosts}): left by a dead run?" >&2
  elif (( ${#hosts} > 0 )); then
    echo "    test hosts already running: ${#hosts} (from $others other run(s))"
  fi
fi

# watchdog <seconds> <unique text of the xcodebuild command line>: stops that xcodebuild (as Ctrl-C does, so it
# ends its test hosts) when time is up, and leaves a flag file behind.
capped_flag="$dd/Logs/e2e/e2e-$stamp.capped"
watchdog_pid=""
host_path="$dd/Build/Products/Debug/Aere Browser Dev.app/"     # this slot's test host (unique to its derived data)
start_watchdog() {
  # Its own stdin / stdout / stderr, so nothing reading this script's output waits on the watchdog's sleep.
  ( sleep "$1"
    if pkill -INT -f -- "$2"; then
      : > "$capped_flag"
      sleep 30
      pkill -KILL -f -- "$2" && pkill -KILL -f -- "$host_path"
    fi ) </dev/null >/dev/null 2>&1 &!
  watchdog_pid=$!
}
stop_watchdog() {
  [[ -n "$watchdog_pid" ]] || return 0
  pkill -P "$watchdog_pid" 2>/dev/null     # its sleep, which would otherwise live on
  kill "$watchdog_pid" 2>/dev/null
  watchdog_pid=""
}

load_pids=()
stop_load() { (( ${#load_pids} )) && kill "${load_pids[@]}" 2>/dev/null; load_pids=(); }
# One run's [solo] tests, or retries, at a time: suites side by side share the pointer, the key window and the screen.
# A lock on an open file: it goes when this script does, however it ends.
zmodload zsh/system
solo_lock="/tmp/aere-e2e-solo-$(id -un).lock"
solo_fd=""
take_solo() {
  { : >>"$solo_lock" } 2>/dev/null || { echo "warning: cannot write $solo_lock; not waiting for other runs' [solo] tests" >&2; return 0; }
  zsystem flock -t 0 -f solo_fd "$solo_lock" && return 0
  echo "    waiting for another run's [solo] tests or retries"
  zsystem flock -t 600 -f solo_fd "$solo_lock" && return 0
  solo_fd=""
  echo "warning: another run's [solo] tests are still going after 10 min; pointer and focus tests may flake" >&2
}
free_solo() { [[ -z "$solo_fd" ]] || zsystem flock -u "$solo_fd"; solo_fd=""; }

trap 'stop_shares; stop_load; stop_watchdog; free_solo; rm -rf "$lock"' EXIT

results=()
retry_results=()
verdict_rc=-1
if (( verify )); then
  # --verify: N runs in one host, stopping at the first failure, then 3 more while the CPU is busy. 20 min in all.
  cap=$(( 20 * 60 ))
  started=$SECONDS
  echo "==> --verify: $verify runs in one host (-test-iterations $verify -run-tests-until-failure)"
  cmd=(xcodebuild test-without-building "${base[@]}" -resultBundlePath "$result" "${args[@]}"
       -test-iterations "$verify" -run-tests-until-failure)
  start_watchdog "$cap" "$result"
  run_xcodebuild "$log" "${cmd[@]}"
  stop_watchdog
  results+=("$result")
  if (( rc == 0 )) && [[ ! -e "$capped_flag" ]]; then
    load_result="$dd/Logs/e2e/e2e-$stamp-load.xcresult"
    load_log="$dd/Logs/e2e/e2e-$stamp-load.log"
    cores="$(sysctl -n hw.ncpu 2>/dev/null || echo 8)"
    n=$(( cores / 2 )); (( n < 1 )) && n=1
    others="$(count_other_runs)"
    if (( others > 0 )); then
      # Never slow another slot's run down on purpose (its timeouts would land in the flake log); that run is
      # load enough.
      echo "==> --verify: 3 more runs, without extra CPU load ($others other run(s) going already load the machine)"
    else
      echo "==> --verify: 3 more runs while $n busy loops load the CPU"
      for i in {1..$n}; do nice -n 10 /usr/bin/yes </dev/null >/dev/null 2>&1 & load_pids+=($!); done
    fi
    left=$(( cap - (SECONDS - started) )); (( left < 60 )) && left=60
    start_watchdog "$left" "$load_result"
    run_xcodebuild "$load_log" xcodebuild test-without-building "${base[@]}" -resultBundlePath "$load_result" "${args[@]}" \
      -test-iterations 3 -run-tests-until-failure
    stop_watchdog
    stop_load
    results+=("$load_result")
  fi
  if [[ -e "$capped_flag" ]]; then
    # A test that hangs or crawls is what this gate is for, and an interrupted run may not record it as failed.
    echo "==> --verify FAILED: it did not finish within the 20-minute cap (a hanging or very slow test, or too many"
    echo "    tests for $verify runs: name fewer with -only-testing or lower the count)"
    rc=124
  elif (( rc == 0 )); then
    for r in "${results[@]}"; do
      [[ -d "$r" ]] || { echo "==> --verify FAILED: no result bundle at $r" >&2; rc=1; }
    done
  fi
else
  cmd=(xcodebuild test-without-building "${base[@]}" -resultBundlePath "$result" "${args[@]}")
  if (( premerge )); then
    left=$(( premerge_cap - (SECONDS - premerge_start) )); (( left < 30 )) && left=30
    start_watchdog "$left" "-resultBundlePath $dd/Logs/e2e/e2e-$stamp"
  fi
  if (( workers > 1 )); then
    run_shares "${args[@]}"
    (( ${#results} )) || exit $rc     # nothing started: no solo pass may stand in for the suite
  else
    (( only_solo )) && take_solo
    run_xcodebuild "$log" "${cmd[@]}"
    free_solo
    results=("$result")
  fi
  stop_watchdog
  first_rc=$rc
  if [[ -e "$capped_flag" ]]; then
    echo "==> --premerge FAILED: stopped at its 3-minute limit. A test hangs, the Mac is busy, or tools/e2e-times.tsv is" >&2
    echo "    out of date (after a full run: tools/e2e-support.py times <result bundles>)" >&2
    exit 124
  fi
  (( premerge )) && echo "==> --premerge: $(( SECONDS - premerge_start )) s after the build"

  if (( ${#solo} )); then
    solo_result="$dd/Logs/e2e/e2e-$stamp-solo.xcresult"
    solo_log="$dd/Logs/e2e/e2e-$stamp-solo.log"
    echo "==> ${#solo} tests that need the pointer or the screen to themselves, on one worker ([solo] in tools/e2e-expectations.txt)"
    solo_cmd=(xcodebuild test-without-building "${base[@]}" -resultBundlePath "$solo_result" "${passthrough[@]}")
    for id in "${solo[@]}"; do solo_cmd+=("-only-testing:Aere BrowserE2ETests/$id"); done
    take_solo
    run_xcodebuild "$solo_log" "${solo_cmd[@]}"
    free_solo
    (( first_rc == 0 )) && first_rc=$rc
    results+=("$solo_result")
    broken_without_failure "$rc" "$solo_result" && broken_share=1
  fi
  rc=$first_rc

  # Retry each failure once, alone: one worker, after everything else, on the same build. More than
  # $retry_cap failures is a real break, not flakes, so those aren't retried.
  retry_cap=25
  new_flaky_rc=3
  new_flaky_list=""
  failed_ids=()
  if (( rc != 0 )); then
    failed_ids=(${(fu)"$("${support[@]}" failures "${results[@]}" | cut -f1)"})
  fi
  if (( ${#failed_ids} && ! strict )); then
    if (( ${#failed_ids} > retry_cap )); then
      echo "==> ${#failed_ids} tests failed: more than $retry_cap, so not retried (that is a break, not flakes)"
    else
      retry_result="$dd/Logs/e2e/e2e-$stamp-retry.xcresult"
      retry_log="$dd/Logs/e2e/e2e-$stamp-retry.log"
      echo "==> Retrying ${#failed_ids} failed test(s) once, alone"
      retry_cmd=(xcodebuild test-without-building "${base[@]}" -resultBundlePath "$retry_result" "${passthrough[@]}")
      for id in "${failed_ids[@]}"; do retry_cmd+=("-only-testing:Aere BrowserE2ETests/$id"); done
      take_solo
      run_xcodebuild "$retry_log" "${retry_cmd[@]}"
      free_solo
      # (Review C1) The retry pass's own status never replaces the main pass's: the verdict below decides from the
      # main pass's status, the verdict and whether a pass broke.
      retry_rc=$rc
      rc=$first_rc
      retry_results=("$retry_result")
    fi
  fi
  if (( 1 )); then     # always: it also reports failures outside a test and a clean run's totals
    commit="$(git rev-parse --short HEAD 2>/dev/null)"
    branch="$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
    [[ "$branch" == HEAD ]] && branch="(detached)"
    verdict_args=(verdict --main "${results[@]}" --log "$flake_log" --commit "${commit:-?}" --branch "${branch:-?}"
                  --slot "${slot:-default}" --workers "$workers")
    (( ${#retry_results} )) && verdict_args+=(--retry "${retry_results[@]}")
    (( strict )) && verdict_args+=(--no-retry)
    (( release_checks )) && verdict_args+=(--name-skipped)
    verdict_out="$("${support[@]}" "${verdict_args[@]}")"
    verdict_rc=$?
  fi
  # A run whose failures all passed alone and are known flaky is green. Anything the verdict couldn't read
  # (no result, a build or launch error with no failed test) keeps xcodebuild's status, and is never green.
  # A pass that died outside a test (host crash, a worker that never started) can leave a readable bundle with
  # only the tests that did run; its log says so.
  broken_pass=$broken_share
  for l in "$log" "${share_logs[@]}" "${solo_log:-}"; do
    [[ -n "$l" && -f "$l" ]] || continue
    grep -qE 'Early unexpected exit|never began executing tests|Test runner exited|Testing cancelled|Restarting after unexpected exit|^\*\* TEST [A-Z ]*INTERRUPTED \*\*' "$l" && broken_pass=1
  done
  (( broken_pass && rc != 0 )) && echo "    note: a test host exited unexpectedly or never started; the run stays failed" >&2
  (( verdict_rc == 3 )) && new_flaky_list="$(print -r -- "$verdict_out" | grep -E '^    NEW FLAKY ' || true)"
  # Verdict: 0 all good (or only known flaky), 1 failed, 2 results unreadable (a failure too), 3 only NEW flaky tests.
  if (( verdict_rc == 1 || verdict_rc == 2 )); then
    (( rc == 0 )) && rc=1
    (( verdict_rc == 2 )) && echo "    note: a result bundle could not be read; the run counts as failed" >&2
  elif (( verdict_rc != 0 && verdict_rc != 3 )); then
    (( rc == 0 )) && rc=1      # the verdict itself failed (a Python error): never green
  elif (( rc != 0 && broken_pass )); then
    :                          # stays failed: tests after the crash never ran
  elif (( verdict_rc == 3 )); then
    rc=$new_flaky_rc
  elif (( rc != 0 && ${#failed_ids} > 0 )); then
    rc=0                       # every failure passed alone and is listed as known flaky
  fi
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

if (( ${#retry_results} )) && [[ -d "${retry_results[1]}" ]]; then
  echo "    retry pass: ${retry_results[1]}"
fi
[[ -n "${verdict_out:-}" ]] && echo "$verdict_out"
for note in "${premerge_notes[@]}"; do echo "==> $note"; done

# Failure evidence: each failing test attaches a screenshot of the app's windows and their view tree (the
# record(_:) override in AereE2ETestCase). Export them next to the result so they open without Xcode.
evidence="$dd/Logs/e2e/e2e-$stamp-failures"
for result in "${results[@]}" "${retry_results[@]}"; do
  [[ -d "$result" ]] || continue
  "${support[@]}" failures "$result" | grep -q . || continue
  out="$evidence/${result:t:r}"
  mkdir -p "$out"
  if xcrun xcresulttool export attachments --path "$result" --output-path "$out" --only-failures >/dev/null 2>&1; then
    "${support[@]}" name-attachments "$out" >/dev/null 2>&1     # <test>--failure-0-aere.mainWindow.png, not <UUID>.png
    count=$(find "$out" -type f ! -name manifest.json | wc -l | tr -d ' ')
    echo "    failure evidence: $out ($count files: window screenshots, view trees)"
  else
    rmdir "$out" 2>/dev/null
    echo "    failure evidence: in the result bundle's attachments (open ${result:t} in Xcode)"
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
if [[ -n "${new_flaky_list:-}" ]]; then
  echo "==> FAILED (exit $rc): NEW flaky test(s): failed in the run, passed alone, and not listed under [flaky] in"
  echo "    tools/e2e-expectations.txt. Fix them (often state an earlier test left behind) or list them:"
  print -r -- "$new_flaky_list"
fi
exit $rc
