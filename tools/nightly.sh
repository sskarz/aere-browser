#!/bin/zsh
# The nightly test run (1 AM, at most 30 minutes after the builds): everything that is too slow to wait for before a merge.
#
#   tools/nightly.sh                 one run now, on this checkout as it is
#   tools/nightly.sh --update        first bring this checkout to the latest main (what the schedule runs; it refuses a
#                                    checkout that --install didn't make, so it never throws away anyone's work)
#   tools/nightly.sh --only random   one part: e2e, random, tsan or asan
#   tools/nightly.sh --install       schedule it: its own checkout in ~/Library/Application Support/Aere Nightly, and a
#                                    launchd agent of this account that runs it at 1 AM every night
#   tools/nightly.sh --uninstall     take the schedule and that checkout away
#   tools/nightly.sh --status        when it last ran and what it found
#
# What runs, in order, with the time each may take:
#   1. the full E2E suite with its [nightly] tests (3 copies of the app)                    until 22 min
#   2. random lists of tab and Space actions, new seeds every night                         4 min
#   3. the unit tier under a sanitizer: Thread on odd days of the year, Address on even     what is left of 30 min
# Compiling comes first and isn't counted. A part that runs over is stopped and reported as such.
#
# The report: ~/Library/Logs/Aere/nightly/<date>.txt (kept 30 days; `latest.txt` is the last one), with the failed tests,
# how to replay a random failure, and where the logs are. A notification shows up only when something failed. Needs the Mac
# on and the account signed in; a Mac asleep at 1 AM runs it when it wakes.
set -uo pipefail

ROOT="${0:A:h:h}"
HOME_DIR="$HOME/Library/Application Support/Aere Nightly"
REPO="$HOME_DIR/aere-browser"
LABEL="com.sanskarthapa.aere.nightly"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
REPORTS="$HOME/Library/Logs/Aere/nightly"
SLOT="${AERE_NIGHTLY_SLOT:-90}"
BUDGET=1800 E2E_END=1320 RANDOM_SECONDS=240

die() { print -u2 -- "error: $*"; exit 1; }

install() {
  local origin; origin="$(git -C "$ROOT" remote get-url origin)" || die "no origin remote in $ROOT"
  mkdir -p "$HOME_DIR" "$REPORTS" "$HOME/Library/LaunchAgents"
  chmod 700 "$HOME_DIR"
  [[ -d "$REPO/.git" ]] || git clone -q "$origin" "$REPO" || die "could not clone $origin"
  git -C "$REPO" fetch -q origin main && git -C "$REPO" checkout -q --detach origin/main || die "could not bring $REPO to main"
  [[ -x "$REPO/tools/nightly.sh" ]] || die "main has no tools/nightly.sh yet; merge it first"
  # PATH: launchd gives only the system folders, and git's sign-in helper (gh) is in Homebrew's.
  cat > "$PLIST" <<PLISTEND
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>$REPO/tools/nightly.sh</string><string>--update</string></array>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>1</integer><key>Minute</key><integer>0</integer></dict>
  <key>EnvironmentVariables</key><dict><key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string></dict>
  <key>StandardOutPath</key><string>$REPORTS/launchd.log</string>
  <key>StandardErrorPath</key><string>$REPORTS/launchd.log</string>
</dict>
</plist>
PLISTEND
  plutil -lint -s "$PLIST" || die "$PLIST is not valid"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
  launchctl bootstrap "gui/$(id -u)" "$PLIST" || die "launchd refused $PLIST"
  print "==> Scheduled for 1 AM every night ($PLIST). Reports: $REPORTS"
}

uninstall() {
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
  rm -f "$PLIST"
  rm -rf "$HOME_DIR"
  print "==> The nightly run is no longer scheduled. Reports stay in $REPORTS"
}

status() {
  if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then print "scheduled: 1 AM every night"; else print "not scheduled (tools/nightly.sh --install)"; fi
  [[ -f "$REPORTS/latest.txt" ]] && cat "$REPORTS/latest.txt" || print "no report yet"
}

update=0 only="" given=("$@")
while (( $# )); do
  case "$1" in
    --install) install; exit ;;
    --uninstall) uninstall; exit ;;
    --status) status; exit ;;
    --update) update=1; shift ;;
    --only) only="${2:-}"; [[ "$only" == (e2e|random|tsan|asan) ]] || die "--only takes e2e, random, tsan or asan"; shift 2 ;;
    --only=*) only="${1#--only=}"; [[ "$only" == (e2e|random|tsan|asan) ]] || die "--only takes e2e, random, tsan or asan"; shift ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option '$1' (see --help)" ;;
  esac
done

cd "$ROOT"
mkdir -p "$REPORTS"
if (( update )) && [[ -z "${AERE_NIGHTLY_UPDATED:-}" ]]; then
  [[ "$ROOT" == "${REPO:A}" ]] || die "--update is for the nightly run's own checkout ($REPO), not $ROOT"
  if git fetch -q origin main; then
    git checkout -q --detach --force origin/main && git clean -qfd || die "could not bring $ROOT to main"
  else
    print "could not reach GitHub: testing the main of last time"
  fi
  # The script itself may have changed: run the new one.
  AERE_NIGHTLY_UPDATED=1 exec "$ROOT/tools/nightly.sh" "${given[@]}"
fi

lock="$REPORTS/.lock"
if ! mkdir "$lock" 2>/dev/null; then
  owner="$(cat "$lock/pid" 2>/dev/null)"
  [[ -n "$owner" ]] && kill -0 "$owner" 2>/dev/null && die "a nightly run is going on (pid $owner)"
  rm -rf "$lock"; mkdir "$lock" || die "could not take $lock"
fi
print $$ > "$lock/pid"
child=""
# The part that runs, with everything it started: its own process group, never anyone else's tests.
stop_child() { [[ -n "$child" ]] && kill -TERM -- "-$child" 2>/dev/null; }
trap 'stop_child; rm -rf "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

name="$(date +%Y-%m-%d-%H%M)"
report="$REPORTS/$name.txt"
logs="$REPORTS/$name"
mkdir -p "$logs"
DD="$ROOT/.nightly"   # ignored by git
export AERE_E2E_DD="$DD/e2e" AERE_UNIT_DD="$DD/unit"
mkdir -p "$DD"; chmod 700 "$DD"
failed=()
say() { print -r -- "$*" | tee -a "$report"; }

# part <name> <seconds, 0: no limit> <command...>: runs it in its own process group; 124 when it ran over.
part() {
  local part_name="$1" limit="$2"; shift 2
  local log="$logs/$part_name.log" began=$SECONDS rc
  setopt local_options monitor
  "$@" > "$log" 2>&1 &
  child=$!
  local over="$logs/.$part_name.over"
  if (( limit > 0 )); then
    ( sleep $limit || exit; : > "$over"; kill -TERM -- "-$child" 2>/dev/null; sleep 20; kill -KILL -- "-$child" 2>/dev/null ) &
    local watcher=$!
  fi
  wait $child; rc=$?
  if (( limit > 0 )); then
    # Ran over: the watcher still has to make sure nothing is left; otherwise it is done.
    if [[ -f "$over" ]]; then wait $watcher 2>/dev/null; rc=124; rm -f "$over"; else kill -TERM -- "-$watcher" 2>/dev/null; wait $watcher 2>/dev/null; fi
  fi
  child=""
  part_took=$(( SECONDS - began ))
  return $rc
}

# finish_part <name> <exit code>: one line in the report, and the failures under it.
finish_part() {
  local part_name="$1" rc="$2" log="$logs/$1.log" result
  case "$rc" in
    0) result="passed" ;;
    3) result="passed, with new flaky tests"; failed+=("$part_name") ;;
    124) result="STOPPED: ran over its time"; failed+=("$part_name") ;;
    *) result="FAILED (exit $rc)"; failed+=("$part_name") ;;
  esac
  say "$part_name: $result, $(( part_took / 60 )) min $(( part_took % 60 )) s"
  grep -hE '^==> Verdict|^ +(Passed|Failed): total' "$log" | sed -E 's/^(==> )? */  /' | tee -a "$report"
  (( rc == 0 )) && return
  grep -hE '^ +(FAILED|NEW FLAKY) |error: |WARNING: ThreadSanitizer|ERROR: AddressSanitizer' "$log" | sort -u | head -30 | cut -c1-300 | tee -a "$report"
  say "  log: $log"
}

day=$(( 10#$(date +%j) ))
sanitizer=$([[ -n "$only" && "$only" == ?san ]] && print "$only" || { (( day % 2 )) && print tsan || print asan; })
wants() { [[ -z "$only" || "$only" == "$1" ]]; }
typeset -A flag=(tsan -enableThreadSanitizer asan -enableAddressSanitizer)

say "Aere nightly, $(date '+%Y-%m-%d %H:%M'), $(git log -1 --format='%h %s')"
# Compiling first, so that it doesn't eat into the tests' time.
typeset -A built
if wants e2e; then part build-e2e 0 tools/e2e.sh --slot $SLOT --build-only && built[e2e]=1 || finish_part build-e2e 1; fi
if wants random; then part build-unit 0 tools/unit.sh --build-only && built[random]=1 || finish_part build-unit 1; fi
if wants $sanitizer; then
  AERE_UNIT_DD="$DD/$sanitizer" part build-$sanitizer 0 tools/unit.sh --build-only ${flag[$sanitizer]} YES && built[sanitizer]=1 || finish_part build-$sanitizer 1
fi

start=$SECONDS
left() { print $(( BUDGET - (SECONDS - start) )); }
if [[ -n "${built[e2e]:-}" ]]; then
  part e2e $E2E_END tools/e2e.sh --slot $SLOT --no-build --nightly --workers 3; finish_part e2e $?
fi
if [[ -n "${built[random]:-}" ]]; then
  # New seeds every night: a million for each day since 1970.
  AERE_FIRST_SEED=$(( $(date +%s) / 86400 * 1000000 )) AERE_STEPS=100 AERE_SECONDS=$RANDOM_SECONDS AERE_SEQUENCES=500000 \
    part random $(( RANDOM_SECONDS + 120 )) tools/unit.sh \
      -only-testing:"Aere BrowserUnitTests/WorkspaceRandomUnitTests" -only-testing:"Aere BrowserUnitTests/WorkspaceRandomSecondHalfUnitTests"
  rc=$?; finish_part random $rc
  if (( rc != 0 )); then
    bundle="$(sed -n 's/^ *result bundle: //p' "$logs/random.log" | tail -1)"
    [[ -d "$bundle" ]] && xcrun xcresulttool get test-results tests --path "$bundle" 2>/dev/null | /usr/bin/python3 -I -c '
import json, sys
def walk(node):
    if node.get("nodeType") == "Failure Message":
        print("\n".join("  " + line for line in node["name"].splitlines()[:60]))
    for child in node.get("children", []): walk(child)
for node in json.load(sys.stdin).get("testNodes", []): walk(node)' | tee -a "$report"
  fi
fi
if [[ -n "${built[sanitizer]:-}" ]]; then
  if (( $(left) < 120 )); then
    say "$sanitizer: not run, only $(left) s left"; failed+=($sanitizer)
  else
    AERE_UNIT_DD="$DD/$sanitizer" part $sanitizer $(left) tools/unit.sh ${flag[$sanitizer]} YES; finish_part $sanitizer $?
  fi
fi
took=$(( SECONDS - start ))
say "Tests took $(( took / 60 )) min $(( took % 60 )) s, builds $(( start / 60 )) min. $( (( ${#failed} )) && print "Look at: ${(j:, :)failed}." || print "All passed.")"
ln -sf "$name.txt" "$REPORTS/latest.txt"
# Result bundles grow by hundreds of MB a night: the last few are enough next to the reports.
for kind in e2e unit; do for dd in "$DD"/*(N/); do rm -rf "$dd/Logs/$kind"/*(N/om[4,-1]); done; done
find "$REPORTS" -mindepth 1 -maxdepth 1 -name '20*' -mtime +30 -exec rm -rf {} +
if (( ${#failed} )); then
  (( update )) && osascript -e "display notification \"Look at: ${(j:, :)failed}. tools/nightly.sh --status shows the report.\" with title \"Aere's nightly tests\"" >/dev/null 2>&1
  exit 1
fi
