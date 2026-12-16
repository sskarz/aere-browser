#!/bin/zsh
# The nightly test run (1 AM, at most 30 minutes after the builds, usually 25): everything that is too slow to wait for before a merge.
#
#   tools/nightly.sh                 one run now, on this checkout as it is
#   tools/nightly.sh --update        first bring this checkout to the latest main (what the schedule runs; it refuses a
#                                    checkout that --install didn't make, so it never throws away anyone's work)
#   tools/nightly.sh --only random   one part: e2e, random, unit, tsan or asan
#   tools/nightly.sh --install       schedule it: its own checkout in ~/Library/Application Support/Aere Nightly, and a
#                                    launchd agent of this account that runs it at 1 AM every night
#   tools/nightly.sh --uninstall     take the schedule and that checkout away
#   tools/nightly.sh --status        when it last ran and what it found
#
# What runs, in order, with the time each may take:
#   1. the full E2E suite with its [nightly] tests (3 copies of the app)                    until 22 min
#   2. random lists of tab and Space actions, new seeds every night                         4 min
#   3. the whole unit tier, with the tests every other run leaves out                       2 min
#   4. the unit tier under a sanitizer: Thread on odd days of the year, Address on even     what is left of 30 min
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
notify() { osascript -e "display notification \"$1 tools/nightly.sh --status shows the report.\" with title \"Aere's nightly tests\"" >/dev/null 2>&1; }

# One run at a time, and nothing changes the checkout under it. The owner is a pid and when it started: a pid alone may
# belong to something else by now.
lock="$REPORTS/.lock"
me() { print "$1 $(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null)"; }
take_lock() {
  mkdir -p "$REPORTS"
  if ! mkdir "$lock" 2>/dev/null; then
    local owner; owner="$(cat "$lock/pid" 2>/dev/null)"
    [[ -n "$owner" && "$owner" == "$(me "${owner%% *}")" ]] && return 1
    rm -rf "$lock"; mkdir "$lock" || return 1
  fi
  me $$ > "$lock/pid"
  locked=1
}
locked=0
trap '(( locked )) && rm -rf "$lock"' EXIT

install() {
  local origin; origin="$(git -C "$ROOT" remote get-url origin)" || die "no origin remote in $ROOT"
  take_lock || die "a nightly run is going on; try again when it is done"
  mkdir -p "$HOME_DIR" "$HOME/Library/LaunchAgents"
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
  <key>ExitTimeOut</key><integer>45</integer>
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
  # First, so that a run which is going on isn't left without its files.
  take_lock || die "a nightly run is going on; stop it (launchctl kill TERM gui/$(id -u)/$LABEL) or try again when it is done"
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
  rm -f "$PLIST"
  rm -rf "$HOME_DIR"
  print "==> The nightly run is no longer scheduled. Reports stay in $REPORTS"
}

status() {
  if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then print "scheduled: 1 AM every night"; else print "not scheduled (tools/nightly.sh --install)"; fi
  [[ -f "$REPORTS/latest.txt" ]] || { print "no report yet"; return; }
  local days=$(( ($(date +%s) - $(stat -Lf %m "$REPORTS/latest.txt")) / 86400 ))
  (( days )) && print "No run for $days day(s). The last one:"
  cat "$REPORTS/latest.txt"
  grep -qE '^(Tests took|DID NOT FINISH)' "$REPORTS/latest.txt" && return
  local owner; owner="$(cat "$lock/pid" 2>/dev/null)"
  if [[ -n "$owner" && "$owner" == "$(me "${owner%% *}")" ]]; then print "(still running)"; else print "DID NOT FINISH: it was cut off"; fi
}

update=0 only="" given=("$@")
while (( $# )); do
  case "$1" in
    --install) install; exit ;;
    --uninstall) uninstall; exit ;;
    --status) status; exit ;;
    --update) update=1; shift ;;
    --only) only="${2:-}"; [[ "$only" == (e2e|random|unit|tsan|asan) ]] || die "--only takes e2e, random, unit, tsan or asan"; shift 2 ;;
    --only=*) only="${1#--only=}"; [[ "$only" == (e2e|random|unit|tsan|asan) ]] || die "--only takes e2e, random, unit, tsan or asan"; shift ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option '$1' (see --help)" ;;
  esac
done

cd "$ROOT"
(( ! update )) || [[ "$ROOT" == "${REPO:A}" ]] || die "--update is for the nightly run's own checkout ($REPO), not $ROOT"
# After the update the new script takes over with the same pid, so the lock is its own already.
if [[ -n "${AERE_NIGHTLY_UPDATED:-}" && "$(cat "$lock/pid" 2>/dev/null)" == "$(me $$)" ]]; then
  locked=1
else
  take_lock || { (( update )) && notify "Not run: another run is going on."; die "a nightly run is going on ($(cat "$lock/pid" 2>/dev/null))"; }
  unset AERE_NIGHTLY_UPDATED
fi

name="${AERE_NIGHTLY_NAME:-$(date +%Y-%m-%d-%H%M%S)}"
report="$REPORTS/$name.txt"
logs="$REPORTS/$name"
mkdir -p "$logs"
DD="$ROOT/.nightly"   # ignored by git
failed=() child="" finished=0 ending=0
say() { print -r -- "$*" | tee -a "$report"; }
# `--status` shows this run from here on, so a run that dies never hides behind last night's result. A run of one part
# only prints its report: it says nothing about the rest.
: >> "$report"; [[ -n "$only" ]] || ln -sf "$name.txt" "$REPORTS/latest.txt"

# However the run ends: what it started is stopped first, then the lock goes.
finish() {
  (( ending )) && return; ending=1
  trap '' INT TERM HUP
  if [[ -n "$child" ]]; then kill -TERM $child 2>/dev/null; wait $child 2>/dev/null; stop_hosts; fi
  if (( ! finished )); then
    say "DID NOT FINISH${1:+: $1}"
    (( update )) && notify "It did not finish."
  fi
  rm -rf "$lock"
}
trap 'finish "it was stopped"; exit 130' INT
trap 'finish "it was stopped"; exit 143' TERM HUP
trap 'finish' EXIT

# xcodebuild's test hosts are in process groups of their own; only ones built in this run's folder are ever stopped.
stop_hosts() { pkill -KILL -f -- "^${DD:A}/.*/Contents/MacOS/" 2>/dev/null; return 0; }

# supervise <seconds, 0: no limit> <command...>: the command in its own process group (zsh can't do that without a
# terminal, as under launchd). Over the limit, told to stop, or left alone by a script that died: INT to the whole group, as
# Ctrl-C, TERM after 5 s and KILL after 15. 124 when it ran over. Only for the background: it replaces the shell.
supervise() {
  exec /usr/bin/perl -e '
    use strict; use POSIX ":sys_wait_h";
    my ($limit, @command) = @ARGV;
    my $parent = getppid();
    my ($stop, $over, $status) = (0, 0, undef);
    $SIG{$_} = sub { $stop = 1 } for qw(INT TERM HUP);
    my $pid = fork() // exit 71;
    if (!$pid) {
      setpgrp(0, 0);
      $SIG{$_} = "DEFAULT" for qw(INT TERM HUP QUIT);  # a background job starts with INT ignored
      exec { $command[0] } @command or exit 127;
    }
    eval { setpgrp($pid, $pid) };
    my $end = time + $limit;
    while (1) {
      if (waitpid($pid, WNOHANG) == $pid) { $status = $?; last }
      $over = 1 if $limit && time >= $end;
      last if $over || $stop || getppid() != $parent;
      select undef, undef, undef, 0.2;
    }
    # Also what a finished command left running in its group.
    if (kill 0, -$pid) {
      kill "INT", -$pid;
      for (1 .. 75) {
        kill "TERM", -$pid if $_ == 25;  # what a shell put in the background ignores INT
        $status = $? if !defined $status && waitpid($pid, WNOHANG) == $pid;
        last if !kill 0, -$pid;
        select undef, undef, undef, 0.2;
      }
      kill "KILL", -$pid;
    }
    waitpid($pid, 0) if !defined $status;
    exit($over ? 124 : $stop ? 143 : ($status & 127) ? 128 + ($status & 127) : $status >> 8);
  ' "$@"
}

# part <name> <seconds, 0: no limit> <command...>: runs it supervised, with its output in its own log.
part() {
  local part_name="$1" limit="$2"; shift 2
  local began=$SECONDS rc
  supervise $limit "$@" > "$logs/$part_name.log" 2>&1 &
  child=$!
  wait $child; rc=$?
  child=""
  (( rc == 124 )) && stop_hosts
  part_took=$(( SECONDS - began ))
  return $rc
}

# finish_part <name> <exit code>: one line in the report, and the failures under it.
finish_part() {
  local part_name="$1" rc="$2" log="$logs/$1.log" result full
  # The tools print a summary; what a sanitizer says is only in xcodebuild's own log.
  full=("$log" ${(f)"$(sed -n 's/^ *log: //p' "$log")"})
  local problems; problems="$(grep -hE 'WARNING: ThreadSanitizer|ERROR: AddressSanitizer' "${full[@]}" 2>/dev/null | sort | uniq -c | head -20)"
  case "$rc" in
    0) result="passed" ;;
    3) result="passed, with new flaky tests" ;;
    124) result="STOPPED: ran over its time" ;;
    *) result="FAILED (exit $rc)" ;;
  esac
  if (( rc == 0 )) && [[ "$part_name" != build-* ]]; then
    if [[ -n "$problems" ]]; then rc=1 result="FAILED: the sanitizer found something"
    elif ! grep -qE '^==> Verdict: [1-9][0-9]* passed|^ +Passed: total [1-9]' "$log"; then rc=1 result="FAILED: no test ran"; fi
  fi
  (( rc )) && failed+=("$part_name")
  say "$part_name: $result, $(( part_took / 60 )) min $(( part_took % 60 )) s"
  grep -hE '^==> Verdict|^ +(Passed|Failed): total|^ +property tests|random sequences played' "${full[@]}" 2>/dev/null | sed -E 's/^(==> )? */  /' | tee -a "$report"
  (( rc == 0 )) && return
  [[ -n "$problems" ]] && say "$problems"
  grep -hE '^ +(FAILED|NEW FLAKY) |error: ' "$log" | sort -u | head -30 | cut -c1-300 | tee -a "$report"
  say "  log: $log"
}

if (( update )); then
  if [[ -z "${AERE_NIGHTLY_UPDATED:-}" ]]; then
    updated=yes
    if part update 300 git fetch -q origin main; then
      git checkout -q --detach --force origin/main && git clean -qfd || { say "could not bring $ROOT to main"; exit 1; }
    else
      updated=stale
    fi
    # The script itself may have changed: run the new one.
    AERE_NIGHTLY_UPDATED=$updated AERE_NIGHTLY_NAME="$name" exec "$ROOT/tools/nightly.sh" "${given[@]}"
  elif [[ "$AERE_NIGHTLY_UPDATED" == stale ]]; then
    say "Could not reach GitHub: this is main as of $(git log -1 --format=%cr). See $logs/update.log"
    failed+=(update)
  fi
fi
export AERE_E2E_DD="$DD/e2e" AERE_UNIT_DD="$DD/unit"
mkdir -p "$DD"; chmod 700 "$DD"
# The Mac stays awake until this script ends.
caffeinate -i -w $$ &

day=$(( 10#$(date +%j) ))
sanitizer=$([[ -n "$only" && "$only" == ?san ]] && print "$only" || { (( day % 2 )) && print tsan || print asan; })
wants() { [[ -z "$only" || "$only" == "$1" ]]; }
typeset -A flag=(tsan -enableThreadSanitizer asan -enableAddressSanitizer)

say "Aere nightly, $(date '+%Y-%m-%d %H:%M'), $(git log -1 --format='%h %s')"
# Compiling first, so that it doesn't eat into the tests' time.
typeset -A built
# build <key> <command...>: at most an hour, which even a first build is far under.
build() {
  local key="$1" rc; shift
  part build-$key 3600 "$@"; rc=$?
  if (( rc )); then finish_part build-$key $rc; else built[$key]=1; fi
}
wants e2e && build e2e tools/e2e.sh --slot $SLOT --build-only
if wants random || wants unit; then build unit tools/unit.sh --build-only; fi
if wants $sanitizer; then
  AERE_UNIT_DD="$DD/$sanitizer" build $sanitizer tools/unit.sh --build-only ${flag[$sanitizer]} YES
fi

start=$SECONDS
left() { print $(( BUDGET - (SECONDS - start) )); }
within() { local l=$(left); (( l < 1 )) && l=1; print $(( $1 < l ? $1 : l )); }
if [[ -n "${built[e2e]:-}" ]]; then
  part e2e $E2E_END tools/e2e.sh --slot $SLOT --no-build --nightly --workers 3; finish_part e2e $?
fi
if wants random && [[ -n "${built[unit]:-}" ]]; then
  # New seeds every night: a million for each day since 1970.
  AERE_FIRST_SEED=$(( $(date +%s) / 86400 * 1000000 )) AERE_STEPS=100 AERE_SECONDS=$RANDOM_SECONDS AERE_SEQUENCES=500000 \
    part random $(within $(( RANDOM_SECONDS + 60 ))) tools/unit.sh \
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
if wants unit && [[ -n "${built[unit]:-}" ]]; then
  part unit $(within 120) tools/unit.sh --nightly; finish_part unit $?
fi
if [[ -n "${built[$sanitizer]:-}" ]]; then
  if (( $(left) < 60 )); then
    say "$sanitizer: not run, only $(left) s left"; failed+=($sanitizer)
  else
    # The first report ends the test host, so the test that caused it fails.
    TEST_RUNNER_TSAN_OPTIONS=halt_on_error=1 AERE_UNIT_DD="$DD/$sanitizer" part $sanitizer $(left) tools/unit.sh ${flag[$sanitizer]} YES; finish_part $sanitizer $?
  fi
fi
took=$(( SECONDS - start ))
say "Tests took $(( took / 60 )) min $(( took % 60 )) s, builds $(( start / 60 )) min. $( (( ${#failed} )) && print "Look at: ${(j:, :)failed}." || print "${only:-All} passed.")"
finished=1
# Result bundles grow by hundreds of MB a night: three days of them are enough next to the reports.
for kind in e2e unit; do rm -rf "$DD"/*/Logs/$kind/*(Nm+2); done
[[ $(stat -f %z "$REPORTS/launchd.log" 2>/dev/null || print 0) -gt 1000000 ]] && : > "$REPORTS/launchd.log"
find "$REPORTS" -mindepth 1 -maxdepth 1 -name '20*' -mtime +30 -exec rm -rf {} +
if (( ${#failed} )); then
  (( update )) && notify "Look at: ${(j:, :)failed}."
  exit 1
fi
