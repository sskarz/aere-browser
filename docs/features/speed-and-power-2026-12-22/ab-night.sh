#!/bin/bash
# New-tab speed, then tab-switch and scroll power, of one probe build with one thing switched off at a time.
#
#   ab-night.sh <harness dir> <probe app> <system_cpu.py>
#
# Forward, reversed, forward: three rounds of each. Safe to start again: finished chunks are skipped. Starts no chunk
# after STOP_AT (HHMM). <harness dir> is tools/bench with realworld-system-cpu.patch applied.
set -u
H="$1"; APP="$2"; CPU="$3"
OUT="${OUT:-/tmp/aere-bench/speed46}"; STOP_AT="${STOP_AT:-0500}"
mkdir -p "$OUT"
say() { echo "$(date '+%F %H:%M:%S') $*" | tee -a "$OUT/run.log"; }
late() { local now; now=$((10#$(date +%H%M))); (( now >= 10#$STOP_AT && now < 1200 )); }
busy() {
  [[ -e /tmp/bench-night/PAUSE ]] && { echo "paused by another thread"; return; }
  /tmp/aere-bench/dialogs-onscreen >/dev/null 2>&1 && { echo "a system question is on screen"; return; }
  { netstat -an | grep '[.]5900 ' | grep -q ESTAB || pmset -g assertions | grep -q "Remote user is connected"; } && { echo "Screen Sharing is on"; return; }
  ps -axo command= | grep -Eq "^[^ ]*/(xcodebuild|xctest|swift-frontend) " && { echo "a build or test is running"; return; }
  (( $(sysctl -n vm.loadavg | awk '{print int($2)}') >= 4 )) && echo "the Mac is busy"
}
gate() {    # 60 quiet seconds in a row
  local quiet=0 why last=""
  while (( quiet < 60 )); do
    late && return 1
    why="$(busy)"
    if [[ -n "$why" ]]; then quiet=0; [[ "$why" != "$last" ]] && say "waiting: $why"; last="$why"; else quiet=$((quiet + 10)); fi
    sleep 10
  done
}
chunk() {   # <label> <variant> <suite> <--perf-off value> [harness arguments]
  local label="$1" variant="$2" suite="$3" off="$4" d="$OUT/$1"; shift 4
  [[ -e "$d.done" ]] && return 0
  late && { say "stopped before $label: it is $STOP_AT"; return 1; }
  gate || { say "stopped before $label: it is $STOP_AT"; return 1; }
  say "start $label"
  RW_LABEL="$variant" RW_SYSTEM_CPU="$CPU" RW_SYSTEM_CPU_OUT="$OUT/system-cpu.jsonl" caffeinate -dimsu \
    python3 "$H/realworld.py" --aere-app "$APP" --aere-arg="--perf-off=$off" --aere-arg=-aere.tabs.sleepPace --aere-arg=never \
    --browsers aere --plan "$suite:1" --out "$d" "$@" >> "$d.log" 2>&1
  local rc=$?
  say "end $label exit $rc"
  (( rc == 0 )) && touch "$d.done"
  zsh "$H/cleanup-bench-app.sh" >> "$OUT/run.log" 2>&1
  return 0
}
rounds() {  # <suite function> <variant>...
  local run="$1" r v i; shift
  for r in 1 2 3; do
    local order=("$@")
    if (( r == 2 )); then order=(); for (( i = $#; i > 0; i-- )); do order+=("${!i}"); done; fi
    for v in "${order[@]}"; do "$run" "$r" "$v" || return 1; done
  done
}
# New tabs, everything as shipped: with the change, and with new tabs fading in after a fixed wait (slower than beta 45).
newtab() { chunk "tabops-r$1-$2" "$2" tabops "${2/after/none}" --tabops-n 8 --switch-n 10 --baseline-seconds 0; }
# Local pages only, so ad blocking is off in every one: its lists would be compiled during the measured minutes.
power() { chunk "power-r$1-$2" "$2" power "blocking,${2/after/none}" --baseline-seconds 60; }
rounds newtab after freshskip && rounds power after blend clip blend,clip
say "finished: $(ls "$OUT"/*.done 2>/dev/null | wc -l | tr -d ' ') of 18 chunks"
