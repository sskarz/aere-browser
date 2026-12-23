#!/bin/zsh
# Night plan 2026-12-18 (Mac mini only): the small agent round first, then the Ardia-comparable speed rows for six
# browsers in short chunks. Every chunk waits for a quiet Mac (gate below) and never starts one that could still be
# running when the 1 AM nightly test run begins.
#
#   tools/bench/night-2026-12-18.sh [--dry-run] [--skip-agent] [--repeats-fast N] [--repeats-slow N]
#
# Before the first real run (see the PR / thread for who does what):
#   - Helium and Aside installed in /Applications and opened once by the owner (Gatekeeper prompt, first-run screens)
#   - the Ardia command line at ~/.local/bin/ardia (the agent round's Ardia side uses the installed CLI)
#   - SPEED_APP:  the Aere under test: a bench build (tools/bench/build-bench-app.sh), or with SPEED_RELEASE=1 a
#                 published build (its owner data stashed first: aere-release-storage.sh stash; restore after)
#   - AGENT_APP:  bench build of the agent-grant branch (PR 211) on top of the same main, unit tests passed
#   - AGENT_REPO: a checkout of claude/project-thread-p59f8t-agentic (tools/agent-bench)
#   - screen unlocked, Screen Sharing connected, lock screen set to Never
#   STOP_AT=YYYY-MM-DDTHH:MM: start no chunk that would end after it (stops cleanly between chunks)
#
# Chunks: one suite round across all browsers per realworld.py call, the browser order rotated each round (as Ardia
# rotates). launch / tabops / memory are cheap (--repeats-fast, default 5); idle / power are long (--repeats-slow,
# default 2, as agreed for 2026-12-18; the full 5 x 6 browsers is ~12 h).
set -u
HERE="${0:A:h}"
REPO="${HERE:h:h}"
SPEED_APP="${SPEED_APP:-/tmp/night-apps/speed/Aere Browser Dev.app}"
AERE_FLAGS=(); [[ "${SPEED_RELEASE:-0}" == 1 ]] && AERE_FLAGS=(--aere-release)
AGENT_APP="${AGENT_APP:-$HOME/aere-agent-bench/app/Aere Browser Dev.app}"
AGENT_REPO="${AGENT_REPO:-/tmp/bench-agentic}"
OUT="${OUT:-/tmp/aere-bench/night-2026-12-18}"
BROWSERS=(${=${NIGHT_BROWSERS:-aere ardia chrome zen helium aside}})   # NIGHT_BROWSERS="aere chrome" to drop some
# firefox is available too (/Applications/Firefox.app, launched like zen: throwaway -profile + user.js), not in the
# default list: NIGHT_BROWSERS="aere ardia chrome zen firefox helium aside" adds it.
FAST=5; SLOW=2; DRY=0; AGENT=1   # agreed 2026-12-18: 5 x launch/tabops/memory, 2 x idle/power
while (( $# )); do
  case $1 in
    --dry-run) DRY=1 ;;
    --skip-agent) AGENT=0 ;;
    --repeats-fast) FAST=$2; shift ;;
    --repeats-slow) SLOW=$2; shift ;;
    *) echo "unknown argument $1" >&2; exit 64 ;;
  esac
  shift
done
# minutes one round of each suite takes for all six browsers (realworld.py --dry-run, 2026-12-18)
typeset -A MIN=(launch 11 tabops 21 memory 21 idle 50 power 41)
NIGHTLY_AT="${NIGHTLY_AT:-01:00}"
DIALOGS=/tmp/aere-bench/dialogs-onscreen   # exit 0 while a system dialog window is on screen
mkdir -p /tmp/aere-bench
[[ -x "$DIALOGS" ]] || swiftc -O -o "$DIALOGS" "$HERE/dialogs-onscreen.swift" || { echo "cannot build $DIALOGS" >&2; exit 1; }
PAUSE="${PAUSE:-/tmp/bench-night/PAUSE}"   # while this file exists, the running chunk finishes and nothing new starts
mkdir -p "$OUT"
LOG="$OUT/night.log"
say() { print -r -- "$(date '+%H:%M:%S') $*" | tee -a "$LOG"; }

busy() {   # something timing-sensitive or heavy is on the Mac
  pgrep -f "xcodebuild|xctest|tools/e2e.sh|tools/unit.sh|tools/nightly.sh|aere-playtest-dd.*/Aere Browser Dev.app/Contents/MacOS/|swift-frontend" >/dev/null && return 0
  "$DIALOGS" >/dev/null 2>&1 && return 0   # a system dialog on screen (e.g. a privacy prompt) takes focus
  [[ -e "$PAUSE" ]] && return 0                             # someone else needs the Mac: start nothing new
  (( $(sysctl -n vm.loadavg | awk '{printf "%d", $2}') >= 6 )) && return 0
  return 1
}
locked() { ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; }
GATE_QUIET=180   # seconds of quiet before a chunk; 60 once our own chunks are running back to back
gate() {   # GATE_QUIET quiet seconds in a row, screen unlocked
  local quiet=0
  while (( quiet < GATE_QUIET )); do
    if busy || locked; then quiet=0; else quiet=$((quiet + 20)); fi
    sleep 20
  done
}
fits_before_nightly() {   # $1 minutes: false if the chunk could still run when the nightly starts (until it ended)
  local now=$(date +%s) at=$(date -j -f '%H:%M' "$NIGHTLY_AT" +%s)
  (( at < now - 6*3600 )) && at=$((at + 86400))          # tonight's 1 AM is tomorrow's date
  [[ -e "$OUT/nightly-$(date -j -f %s $at +%F).done" ]] && return 0
  (( now + $1 * 60 + 600 < at || now > at + 4 * 3600 ))
}
wait_nightly() {   # sleeps until the nightly has started and finished, then marks it done for this night
  say "waiting out the nightly test run"
  until pgrep -f tools/nightly.sh >/dev/null || (( $(date +%s) > $(date -j -f '%H:%M' "$NIGHTLY_AT" +%s) + 1800 )); do sleep 60; done
  while pgrep -f tools/nightly.sh >/dev/null; do sleep 60; done
  touch "$OUT/nightly-$(date +%F).done"
}
chunk() {   # $1 label, $2 minutes, then the command
  local label=$1 mins=$2; shift 2
  if [[ -e "$OUT/$label.done" ]]; then say "skip $label (done)"; return; fi
  if (( DRY )); then say "would run $label (~$mins min): $*"; return; fi
  [[ -e "$PAUSE" ]] && say "paused ($PAUSE exists) before $label"
  fits_before_nightly $mins || wait_nightly
  gate
  fits_before_nightly $mins || { wait_nightly; gate; }      # a long pause may have run into the nightly
  if [[ -n "${STOP_AT:-}" ]] && (( $(date +%s) + mins * 60 > $(date -j -f '%Y-%m-%dT%H:%M' "$STOP_AT" +%s) )); then
    say "stop: $label (~$mins min) would end after STOP_AT $STOP_AT"; return
  fi
  say "start $label (~$mins min) load $(sysctl -n vm.loadavg) screensharing $(netstat -an | grep -c '\.5900 .*ESTAB')"
  ( while [[ ! -e "$OUT/$label.end" ]]; do caffeinate -u -t 2; sleep 30; done ) &
  "$@" >> "$OUT/$label.log" 2>&1
  local rc=$?
  GATE_QUIET=60
  touch "$OUT/$label.end"
  say "end $label exit $rc"
  (( rc == 0 )) && touch "$OUT/$label.done"
  zsh "$HERE/cleanup-bench-app.sh" >> "$LOG" 2>&1
}
rotated() {   # browser list rotated by $1
  local n=$1 k=${#BROWSERS}
  local i; local -a out
  for (( i = 0; i < k; i++ )); do out+=(${BROWSERS[$(( (i + n) % k + 1 ))]}); done
  print -r -- ${(j:,:)out}
}

[[ -d "$SPEED_APP" ]] || say "WARNING: no Aere bench build at $SPEED_APP"
for b in ${BROWSERS:#aere}; do
  app=$(cd "$HERE" && python3 -c 'import sys, browserbench as bb; print(bb.APPS[sys.argv[1]])' $b)
  [[ -d "$app" ]] || say "WARNING: $b not found at $app"
done
(( AGENT )) && [[ ! -x "$HOME/.local/bin/ardia" ]] && say "WARNING: no Ardia CLI at ~/.local/bin/ardia; the Ardia agent runs will fail"

# 1. the small agent round (16 runs: 8 tasks x Claude Code on Aere and on Ardia; ~30 min)
if (( AGENT )); then
  chunk agent-round-small 30 env BENCH_HOME="$HOME/aere-agent-bench" AERE_BENCH_APP="$AGENT_APP" \
    zsh "$AGENT_REPO/tools/agent-bench/run.sh" round-small
fi

# 2. the speed rows: cheap suites first, so a short night still has every row at least once
r=0
for (( i = 1; i <= FAST; i++ )); do   # round by round, so a short night still has every row with the same repeats
  for suite in launch tabops memory; do
    chunk "$suite-r$i" ${MIN[$suite]} python3 "$HERE/realworld.py" --aere-app "$SPEED_APP" $AERE_FLAGS \
      --browsers "$(rotated $r)" --plan "$suite:1" --out "$OUT/$suite-r$i"
    r=$((r + 1))
  done
done
for (( i = 1; i <= SLOW; i++ )); do
  for suite in idle power; do
    chunk "$suite-r$i" ${MIN[$suite]} python3 "$HERE/realworld.py" --aere-app "$SPEED_APP" $AERE_FLAGS \
      --browsers "$(rotated $r)" --plan "$suite:1" --out "$OUT/$suite-r$i"
    r=$((r + 1))
  done
done

# 3. one table over every chunk (Ardia's row ids, median (min-max, n))
(( DRY )) && exit 0
cat "$OUT"/*-r*/runs.jsonl > "$OUT/all-runs.jsonl" 2>/dev/null
python3 "$HERE/realworld.py" --summarize "$OUT/all-runs.jsonl" --rows-json "$OUT/rows.json" > "$OUT/summary.md" 2>>"$LOG"
say "done: $OUT/summary.md, $OUT/rows.json"
