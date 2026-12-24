#!/bin/bash
# Power of nine browsers, each against its own idle: two rounds, the second in the opposite order.
#
#   nine-browsers.sh <harness dir> <Aere bench app>
#
# PARTS="safari rest" (default) or one of them:
#   safari   Aere, Chrome and Safari, and the controls that say whether the test is hard on Safari
#   rest     Firefox, Zen, Helium, Ardia, Dia, Aside
#   trial    one short run of each suite in BROWSERS (default safari), to see that keys and players work
# STOP_AT=HHMM (today) starts no run after that. Safe to start again: runs that counted are skipped.
# Nobody's browser is quit: a run waits while Safari, Chrome or any other browser it needs is open. The owner's installed Aere may stay open.
set -u
H="${1:?harness dir}"; APP="${2:?Aere bench app}"
OUT="${OUT:-/tmp/aere-bench/nine}"; STOP_AT="${STOP_AT:-2359}"; T=/tmp/aere-bench
DIA="${DIA:-$HOME/Library/Application Support/Dia}"     # signed in by the owner; copied, never written
export BENCH_TAB_SLEEP=shipped      # every browser as it ships
mkdir -p "$OUT"
say() { echo "$(date '+%F %H:%M:%S') $*" | tee -a "$OUT/run.log"; }
late() { local now; now=$((10#$(date +%H%M))); (( now >= 10#$STOP_AT )); }
sharing() { netstat -an | grep '[.]5900 ' | grep -q ESTAB || pmset -g assertions | grep -q "Remote user is connected"; }
busy() {
  [[ -e /tmp/bench-night/PAUSE ]] && { echo "paused by another thread"; return; }
  "$T/dialogs-onscreen" >/dev/null 2>&1 && { echo "a system question is on screen"; return; }
  sharing && { echo "Screen Sharing is on"; return; }
  pmset -g | grep -q "lowpowermode *1" && { echo "Low Power Mode is on (WebKit then draws at half rate)"; return; }
  ps -axo command= | grep -Eq "^[^ ]*/(xcodebuild|xctest|swift-frontend) " && { echo "a build or test is running"; return; }
  local open; open="$(ps -axo comm= | grep -E "/(Safari|Google Chrome|Firefox|Zen|Helium|Ardia|Dia|Aside)\.app/Contents/MacOS/[^/]*$" | head -1)"
  [[ -n "$open" ]] && { echo "a browser is open: $open"; return; }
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
counted() { python3 -c 'import json,sys
rec = json.loads(open(sys.argv[1]).read().splitlines()[-1])
print(rec["validity"]["verdict"], "; ".join(rec["validity"]["reasons"]))
sys.exit(rec["validity"]["verdict"] != "VALID")' "$1/runs.jsonl"; }
run() {     # <label> <browser> <suite> [option]...: until it counts, twice at most
  local label="$1" browser="$2" suite="$3" d try watcher; shift 3
  d="$OUT/$label"
  [[ -e "$d.done" ]] && return 0
  for try in 1 2; do
    gate || { say "stopped before $label: it is $STOP_AT"; return 1; }
    [[ -e "$d" ]] && { mkdir -p "$OUT/not-counted"; mv "$d" "$OUT/not-counted/$label-$(date +%H%M%S)"; }
    say "start $label"
    rm -f "$d.sharing"
    ( while :; do sharing && date >> "$d.sharing"; sleep 5; done ) & watcher=$!
    caffeinate -dimsu python3 "$H/realworld.py" --aere-app "$APP" --profile "dia=$DIA" --browsers "$browser" --plan "$suite:1" \
      --settle 45 --power-seconds 30 --power-settle 8 --mix-seconds 150 --baseline-seconds 0 --no-hidden "$@" --out "$d" >> "$d.log" 2>&1
    kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
    [[ "$browser" == aere ]] && zsh "$H/cleanup-bench-app.sh" >> "$OUT/run.log" 2>&1
    [[ -s "$d.sharing" ]] && { say "$label: Screen Sharing came on during it"; continue; }
    say "end $label: $(counted "$d")"
    counted "$d" >/dev/null && { touch "$d.done"; return 0; }
  done
  say "$label did not count twice; going on"
}
both() { run "$1-r$2-power" "$1" power && run "$1-r$2-everyday" "$1" everyday; }
round() {   # <round> <browser>...
  local r="$1" b; shift
  for b in "$@"; do both "$b" "$r" || return 1; done
}
for part in ${PARTS:-safari rest}; do
  case "$part" in
    trial)
      for b in ${BROWSERS:-safari}; do
        run "trial-$b-power" "$b" power --power-seconds 6 --settle 15 && run "trial-$b-everyday" "$b" everyday --power-seconds 10 --settle 15 --mix-seconds 60 || break
      done ;;
    safari)
      # Is it the private window, or the keys? The normal window only sees this Mac's own pages.
      round 1 safari chrome aere &&
      run safariwindow-r1-power safari power --safari-normal &&
      run safarikeys-r1-power safari power --switch-keys safari=cmd+1,cmd+2 &&
      run chromekeys-r1-power chrome power --switch-keys chrome=ctrl+shift+tab,ctrl+tab &&
      run safariwindow-r2-power safari power --safari-normal &&
      round 2 aere chrome safari ;;
    rest) round 1 firefox zen helium ardia dia aside && round 2 aside dia ardia helium zen firefox ;;
  esac || break
done
say "finished: $(ls "$OUT"/*.done 2>/dev/null | wc -l | tr -d ' ') runs counted"
