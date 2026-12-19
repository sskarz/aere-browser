#!/bin/zsh
# Phase A: which of five suspects slows Aere's page loads / new tab. One probe build of origin/main with
# --perf-off=<switch>; 6 variants x 3 rounds (forward, reversed, forward), loads:1 + tabops:1 per chunk; then a
# Speedometer 3.1 A/B (main vs cookies off, 3 each, alternating).
set -u
H=/tmp/aere-bench/phaseA/harness/tools/bench
APP="$HOME/aere-perf-bench/app/Aere Browser Dev.app"
OUT=/tmp/aere-bench/phaseA; LOG=$OUT/run.log
V=(main extcss cookies clip rebuild blocking)
say() { print -r -- "$(date '+%H:%M:%S') $*" | tee -a $LOG; }
busy() {
  [[ -e /tmp/bench-night/PAUSE ]] && return 0
  ls /tmp/bench-night/PAUSE.* >/dev/null 2>&1 && return 0
  /tmp/aere-bench/dialogs-onscreen >/dev/null 2>&1 && return 0
  pgrep -f "xcodebuild|xctest|tools/e2e.sh|tools/nightly.sh|aere-playtest-dd.*/Aere Browser Dev.app/Contents/MacOS/|swift-frontend" >/dev/null && return 0
  (( $(sysctl -n vm.loadavg | awk '{printf "%d", $2}') >= 6 ))
}
gate() { local q=0 said=0; while (( q < ${1:-120} )); do if busy; then q=0; (( said++ == 0 )) && say "waiting (pause, dialog, build/test or load)"; else q=$((q+20)); fi; sleep 20; done; }
( while [[ ! -e $OUT/run.done ]]; do caffeinate -u -t 2; sleep 30; done ) &
for r in 1 2 3; do
  order=($V); (( r == 2 )) && order=(${(Oa)V})
  for v in $order; do
    d=$OUT/r$r-$v; [[ -e $d.done ]] && continue
    gate 120
    say "start r$r $v"
    python3 $H/realworld.py --aere-app "$APP" --aere-arg=--perf-off=${v/main/none} --browsers aere \
      --plan loads:1,tabops:1 --baseline-seconds 30 --out $d >> $d.log 2>&1 && touch $d.done
    say "end r$r $v exit $?"
    zsh $H/cleanup-bench-app.sh >> $LOG 2>&1
  done
done
for r in 1 2 3; do
  for v in main cookies; do
    (( r == 2 )) && v=${${v/main/X}/cookies/main} && v=${v/X/cookies}
    d=$OUT/sp$r-$v; [[ -e $d.done ]] && continue
    gate 120
    say "start speedometer $r $v"
    python3 $H/browserbench.py --aere-app "$APP" --aere-arg=--perf-off=${v/main/none} --browsers aere \
      --benchmarks speedometer --plan speedometer:1 --expect-fps 60 --out $d >> $d.log 2>&1 && touch $d.done
    say "end speedometer $r $v exit $?"
    zsh $H/cleanup-bench-app.sh >> $LOG 2>&1
  done
done
touch $OUT/run.done; say "phase A done"
