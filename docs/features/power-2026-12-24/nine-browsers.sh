#!/bin/bash
# Power of nine browsers, each against its own idle: two rounds, the second in the opposite order.
#
#   nine-browsers.sh <harness dir> <Aere bench app>
#
# PARTS="safari rest" (default) or one of them:
#   safari   Aere, Chrome and Safari, and the controls that say whether the test is hard on Safari
#   rest     Firefox, Zen, Helium, Ardia, Dia, Aside
#   again    Aere, Chrome and Safari once more (round 3): to compare them with browsers measured on another day
#   trial    one short run of each suite in BROWSERS (default safari), to see that keys and players work
# STOP_AT=HHMM (its next occurrence) starts no run after that. Safe to start again: runs that counted are skipped.
# Nobody's browser is quit: a run waits while one of the eight others is open, and doesn't count if one is opened during it.
# The owner's installed Aere may stay open.
set -u
H="${1:?harness dir}"; APP="${2:?Aere bench app}"
OUT="${OUT:-/tmp/aere-bench/nine}"; STOP_AT="${STOP_AT:-}"; T=/tmp/aere-bench
DIA="${DIA:-$HOME/Library/Application Support/Dia}"     # signed in by the owner; copied, never written
export BENCH_TAB_SLEEP=shipped      # every browser as it ships
mkdir -p "$OUT" "$T"
[[ -f "$DIA/User Data/Local State" ]] || { echo "no set-up Dia profile at $DIA"; exit 1; }
say() { echo "$(date '+%F %H:%M:%S') $*" | tee -a "$OUT/run.log"; }
deadline=0
if [[ -n "$STOP_AT" ]]; then
  deadline=$(date -j -f "%Y%m%d%H%M%S" "$(date +%Y%m%d)${STOP_AT}00" +%s) || exit 64
  (( deadline <= $(date +%s) )) && deadline=$((deadline + 86400))
fi
late() { (( deadline && $(date +%s) >= deadline )); }
# Built here: a missing tool would read as "no question on screen".
"$T/dialogs-onscreen" >/dev/null 2>&1; [[ $? -le 1 ]] || swiftc -O "$H/dialogs-onscreen.swift" -o "$T/dialogs-onscreen" || exit 1
main_programs=()        # each browser's main program, as `ps` prints it; helpers and daemons don't matter
for app in Safari "Google Chrome" Firefox Zen Helium Ardia Dia Aside; do
  main_programs+=("/$app.app/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "/Applications/$app.app/Contents/Info.plist")") || exit 1
done
open_browsers() {       # [app that may be open]
  local program line
  ps -axo comm= | while IFS= read -r line; do
    for program in "${main_programs[@]}"; do
      [[ "$line" == *"$program" && ( -z "${1:-}" || "$program" != "/$1.app/"* ) ]] && echo "$line"
    done
  done
}
app_of() { case "$1" in chrome) echo "Google Chrome" ;; aere) echo "" ;; *) echo "$(tr '[:lower:]' '[:upper:]' <<<"${1:0:1}")${1:1}" ;; esac; }
sharing() { netstat -an | grep '[.]5900 ' | grep -q ESTAB || pmset -g assertions | grep -q "Remote user is connected"; }
busy() {
  [[ -e /tmp/bench-night/PAUSE ]] && { echo "paused by another thread"; return; }
  "$T/dialogs-onscreen" >/dev/null 2>&1 && { echo "a system question is on screen"; return; }
  sharing && { echo "Screen Sharing is on"; return; }
  pmset -g | grep -Eq "powermode +1" && { echo "Low Power Mode is on (WebKit then draws at half rate)"; return; }
  ps -axo command= | grep -Eq "^[^ ]*/(xcodebuild|xctest|swift-frontend) " && { echo "a build or test is running"; return; }
  local open lock; open="$(open_browsers | head -1)"
  [[ -n "$open" ]] && { echo "a browser is open: $open"; return; }
  for lock in "$T/QUIET" /tmp/aere-e2e-slot-*.lock/pid; do      # another benchmark, or a test run
    [[ -e "$lock" ]] || continue
    if kill -0 "$(awk '{print $1; exit}' "$lock")" 2>/dev/null; then echo "$lock is held"; return; fi
    [[ "$lock" == "$T/QUIET" ]] && rm -f "$lock"                 # left by a benchmark that was killed
  done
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
verdict() { python3 -c 'import json,sys
rec = json.loads(open(sys.argv[1]).read().splitlines()[-1])
faults = [k for k, d in rec.get("phases", {}).items() if d.get("fault")]
print(rec["validity"]["verdict"], "; ".join(rec["validity"]["reasons"]))
# 0: counts (YouTube may refuse; the table leaves that phase out). 1: some phases count. 2: none.
sys.exit(2 if rec["validity"]["verdict"] == "INVALID" else 1 if set(faults) - {"video-youtube"} else 0)' "$1/runs.jsonl" 2>/dev/null; }
aside() { mkdir -p "$OUT/not-counted"; [[ -e "$1" ]] && mv "$1" "$OUT/not-counted/$(basename "$1")-$(date +%H%M%S)"; }
watcher=""
trap '[[ -n "$watcher" ]] && kill "$watcher" 2>/dev/null' EXIT
run() {     # <label> <browser> <suite> [option]...: again if a phase failed, twice at most
  local label="$1" browser="$2" suite="$3" d try rc text app=(--aere-app "$APP"); shift 3
  d="$OUT/$label"
  [[ "$browser" == dia ]] && app+=(--profile "dia=$DIA")
  [[ -e "$d.done" ]] && return 0
  for try in 1 2; do
    gate || { say "stopped before $label: it is $STOP_AT"; return 1; }
    aside "$d"
    say "start $label"
    rm -f "$d.spoiled"
    ( while kill -0 $$ 2>/dev/null; do
        sharing && echo "Screen Sharing came on" >> "$d.spoiled"
        open_browsers "$(app_of "$browser")" >> "$d.spoiled"
        sleep 5
      done ) & watcher=$!
    caffeinate -dimsu python3 "$H/realworld.py" "${app[@]}" --browsers "$browser" --plan "$suite:1" \
      --settle 45 --power-seconds 30 --power-settle 8 --mix-seconds 150 --baseline-seconds 0 --no-hidden "$@" --out "$d" >> "$d.log" 2>&1
    kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null; watcher=""
    [[ "$browser" == aere ]] && zsh "$H/cleanup-bench-app.sh" >> "$OUT/run.log" 2>&1
    if [[ -s "$d.spoiled" ]]; then say "$label doesn't count: $(sort -u "$d.spoiled" | head -3 | tr '\n' ' ')"; aside "$d"; continue; fi
    text="$(verdict "$d")"; rc=$?
    say "end $label: ${text:-nothing recorded, see $d.log}"
    (( rc == 0 || (rc == 1 && try == 2) )) && { touch "$d.done"; return 0; }
    (( rc == 1 )) || aside "$d"
  done
  say "$label did not count twice; going on"
}
both() {    # <browser> <round>
  # Starting Aside sets off about 2.5 minutes of macOS indexing (siriactionsd, a whole core): wait until it is over.
  local wait=45; [[ "$1" == aside ]] && wait=240
  run "$1-r$2-power" "$1" power --settle "$wait" && run "$1-r$2-everyday" "$1" everyday --settle "$wait"
}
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
      round 2 aere chrome safari &&
      run safarikeys-r2-power safari power --switch-keys safari=cmd+1,cmd+2 &&
      run chromekeys-r2-power chrome power --switch-keys chrome=ctrl+shift+tab,ctrl+tab ;;
    again) round 3 aere chrome safari ;;
    rest) round 1 firefox zen helium ardia dia aside && round 2 aside dia ardia helium zen firefox ;;
  esac || break
done
say "finished: $(ls "$OUT"/*.done 2>/dev/null | wc -l | tr -d ' ') runs counted"
