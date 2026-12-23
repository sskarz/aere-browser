#!/bin/bash
# The measurements of the second speed round, one probe build with one thing switched off at a time.
#
#   round2.sh <harness dir> <probe app>        PARTS="newtab switch" for some of it; STOP_AT=HHMM (today) to end early
#
# DIALOG_OK=1 with PARTS=speed runs beside an unanswered system question (Speedometer needs no keys).
# Safe to start again: finished chunks are skipped. <harness dir> is tools/bench of this commit with
# ../speed-and-power-2026-12-22/realworld-system-cpu.patch applied. The app has probe-switches.patch (this folder).
set -u
H="$1"; APP="$2"
OUT="${OUT:-/tmp/aere-bench/round2}"; STOP_AT="${STOP_AT:-2359}"
mkdir -p "$OUT"
say() { echo "$(date '+%F %H:%M:%S') $*" | tee -a "$OUT/run.log"; }
late() { local now; now=$((10#$(date +%H%M))); (( now >= 10#$STOP_AT )); }
busy() {
  [[ -e /tmp/bench-night/PAUSE ]] && { echo "paused by another thread"; return; }
  [[ -z "${DIALOG_OK:-}" ]] && /tmp/aere-bench/dialogs-onscreen >/dev/null 2>&1 && { echo "a system question is on screen"; return; }
  { netstat -an | grep '[.]5900 ' | grep -q ESTAB || pmset -g assertions | grep -q "Remote user is connected"; } && { echo "Screen Sharing is on"; return; }
  ps -axo command= | grep -Eq "^[^ ]*/(xcodebuild|xctest|swift-frontend) " && { echo "a build or test is running"; return; }
  (( $(sysctl -n vm.loadavg | awk '{print int($2)}') >= 4 )) && echo "the Mac is busy"
}
gate() {    # 20 quiet seconds in a row
  local quiet=0 why last=""
  while (( quiet < 20 )); do
    late && return 1
    why="$(busy)"
    if [[ -n "$why" ]]; then quiet=0; [[ "$why" != "$last" ]] && say "waiting: $why"; last="$why"; else quiet=$((quiet + 10)); fi
    sleep 10
  done
}
chunk() {   # <label> <command>...: once each, in a quiet minute
  local label="$1" d="$OUT/$1"; shift
  [[ -e "$d.done" ]] && return 0
  gate || { say "stopped before $label: it is $STOP_AT"; return 1; }
  say "start $label"
  RW_LABEL="${label#*-r?-}" RW_SYSTEM_CPU="$H/system_cpu.py" RW_SYSTEM_CPU_OUT="$OUT/system-cpu.jsonl" \
    caffeinate -dimsu "$@" --out "$d" >> "$d.log" 2>&1
  local rc=$?
  say "end $label exit $rc"
  (( rc == 0 )) && touch "$d.done"
  [[ "$*" == *--aere-keep-storage* ]] || zsh "$H/cleanup-bench-app.sh" >> "$OUT/run.log" 2>&1
  return 0
}
AWAKE=(--aere-arg=-aere.tabs.sleepPace --aere-arg=never)
rw() { local label="$1" browsers="$2" plan="$3" off="$4"; shift 4
  chunk "$label" python3 "$H/realworld.py" --aere-app "$APP" --aere-arg="--perf-off=$off" "${AWAKE[@]}" --browsers "$browsers" --plan "$plan:1" "$@"; }
abba() {    # <function> <a> <b>: a b b a
  "$1" 1 "$2" && "$1" 2 "$3" && "$1" 3 "$3" && "$1" 4 "$2"
}
newtab() { rw "newtab-r$1-$2" aere tabops "$2" --tabops-n 10 --switch-n 1 --baseline-seconds 0; }
switch() { rw "switch-r$1-${3:-$2}" "${3:-aere}" tabops "$2" --tabops-n 1 --switch-n 20 --baseline-seconds 0 --keep-timing-videos; }
power() { rw "power-r$1-$2" "$2" power blocking --power-seconds 40 --baseline-seconds 30; }
speed() {   # Speedometer with Aere's data kept, so its ad lists are ready before the test starts
  local off="$2" browser=aere; [[ "$2" == safari ]] && { off=none; browser=safari; }
  chunk "speed-r$1-$2" python3 "$H/browserbench.py" --aere-app "$APP" --aere-keep-storage --aere-arg="--perf-off=$off" "${AWAKE[@]}" \
    --settle 60 --expect-fps 60 --benchmarks speedometer --browsers "$browser" --plan speedometer:1; }
for part in ${PARTS:-newtab switch speed power}; do
  case "$part" in
    newtab) abba newtab none warm ;;
    # `dropview` off is the new behaviour: the last page stays in the window.
    switch) abba switch none dropview && switch 5 dropview && switch 6 none && switch 7 none chrome && switch 8 none safari ;;
    speed) # Whenever the kept data was wiped (this script or another chunk did), an uncounted run gets the lists again.
           rm -rf "$OUT/speed-r0-none.done" "$OUT/speed-r0-none"
           zsh "$H/cleanup-bench-app.sh" >> "$OUT/run.log" 2>&1
           speed 0 none || break
           for r in 1 2 3; do
             order=(none swipe blocking safari); (( r == 2 )) && order=(safari blocking swipe none)
             for v in "${order[@]}"; do speed "$r" "$v" || break 2; done
           done
           zsh "$H/cleanup-bench-app.sh" >> "$OUT/run.log" 2>&1 ;;
    power) power 1 aere && power 1 chrome && power 1 safari && power 2 safari && power 2 chrome && power 2 aere ;;
  esac || break
done
say "finished: $(ls "$OUT"/*.done 2>/dev/null | wc -l | tr -d ' ') chunks done"
