#!/bin/zsh
# Benchmark run on the new Mac mini: Ardia's published rows for 9 browsers, fast rows first, then idle and power.
#
#   new-mini-run.sh check       reads only: apps, versions, what is running, load, memory, dialogs, tools
#   new-mini-run.sh quit        asks every browser to quit through its own Quit menu item; never force-quits one
#   new-mini-run.sh preflight   one short launch + tab run per browser (proves the tab keys and that no prompt appears)
#   new-mini-run.sh run         the measured rounds; safe to start again, finished chunks are skipped
#   new-mini-run.sh restore     puts the owner's Aere data back (also done at the end of `run`)
#
# By hand before `quit`: Do Not Disturb on (no command line switch exists), hands off the mouse and keyboard.
# Every chunk waits for a quiet Mac and for /tmp/bench-night/PAUSE to be gone. Test leftovers are listed, never killed.
set -u
HERE="${0:A:h}"
OUT="${OUT:-/tmp/aere-bench/new-mini}"
AERE="${AERE:-/Applications/Aere Browser.app}"
DIA="${DIA:-$HOME/Library/Application Support/Dia}"        # signed in and set up by the owner; copied, never written
PAUSE="${PAUSE:-/tmp/bench-night/PAUSE}"
FAST="${FAST:-3}"; SLOW="${SLOW:-2}"
ALL=(aere safari chrome firefox zen helium ardia dia aside)
T=/tmp/aere-bench
typeset -A IDS=(aere com.sanskarthapa.Aere-Browser safari com.apple.Safari chrome com.google.Chrome firefox org.mozilla.firefox
  zen app.zen-browser.zen helium net.imput.helium ardia com.ardia.browser dia company.thebrowser.dia aside at.studio.AsideBrowser)
typeset -A APP=(aere "$AERE" safari /Applications/Safari.app chrome "/Applications/Google Chrome.app"
  firefox /Applications/Firefox.app zen /Applications/Zen.app helium /Applications/Helium.app ardia /Applications/Ardia.app
  dia /Applications/Dia.app aside /Applications/Aside.app)
mkdir -p "$OUT"
say() { print -r -- "$(date '+%F %H:%M:%S') $*" | tee -a "$OUT/run.log"; }
tools() {
  [[ -x $T/bbtool && $T/bbtool -nt "$HERE/bbtool.swift" ]] || swiftc -O "$HERE/bbtool.swift" -o $T/bbtool || exit 1
  [[ -x $T/dialogs-onscreen ]] || swiftc -O "$HERE/dialogs-onscreen.swift" -o $T/dialogs-onscreen || exit 1
}
pids_of() {   # main process of an app, by executable path (helpers live deeper in the bundle)
  local exe="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "${APP[$1]}/Contents/Info.plist" 2>/dev/null)"
  [[ -n "$exe" ]] || return 0
  ps -axo pid=,comm= | while read -r pid comm; do
    [[ "$comm" == *"/${APP[$1]:t}/Contents/MacOS/$exe" ]] && print $pid
  done
}
test_procs() { ps -axo pid=,etime=,command= | grep -E "xcodebuild|xctest|swift-frontend|tools/(e2e|unit|nightly)\.sh|/tmp/aere-[^ ]*/Aere Browser Dev\.app/" | grep -v grep | cut -c1-140; }
load1() { sysctl -n vm.loadavg | awk '{print int($2)}'; }
free_pct() { memory_pressure -Q | awk '/free percentage/ {print int($NF)}'; }
locked() { ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; }
dialog() { $T/dialogs-onscreen >/dev/null 2>&1; }
sharing() { [[ -n "$(netstat -an | grep '[.]5900 ' | grep ESTAB)" ]] || pmset -g assertions | grep -q "Remote user is connected"; }
watch_sharing() { while :; do sharing && print "$(date '+%F %T')" >> "$1"; sleep 5; done; }   # evidence that a chunk must be redone
why_busy() {  # $1 "dialog-ok": a system prompt may stay up (for chunks that send no keys or clicks)
  [[ -e "$PAUSE" ]] && { print "paused by $PAUSE"; return; }
  sharing && { print "SCREEN SHARING is connected"; return; }
  [[ -n "$(test_procs)" ]] && { print "tests or builds are running"; return; }
  [[ "${1:-}" != dialog-ok ]] && dialog && { print "a system dialog is on screen"; return; }
  locked && { print "the screen is locked"; return; }
  (( $(load1) >= 4 )) && { print "load $(load1)"; return; }
  ps -axo pcpu=,comm= | awk '/mds_stores|mdworker|backupd|photoanalysisd/ {s+=$1} END {exit !(s>20)}' && { print "Spotlight or another indexer is busy"; return; }
  (( $(free_pct) < 40 )) && print "free memory $(free_pct) %"
}
mute() {      # sound stays off for every browser alike; stops the run if it cannot be muted
  [[ "$(osascript -e 'output muted of (get volume settings)')" == true ]] && return 0
  say "system audio was not muted; muting it"
  osascript -e 'set volume output muted true' >/dev/null
  [[ "$(osascript -e 'output muted of (get volume settings)')" == true ]] || { say "cannot mute the system audio"; exit 1; }
}
gate() {      # $1 quiet seconds in a row, $2 passed to why_busy
  local quiet=0 why last=""
  while (( quiet < $1 )); do
    why="$(why_busy ${2:-})"
    if [[ -n "$why" ]]; then quiet=0; [[ "$why" != "$last" ]] && say "waiting: $why"; last="$why"; else quiet=$((quiet + 10)); fi
    sleep 10
  done
}
check() {
  tools; local bad=0 b
  for b in $ALL; do
    if [[ -d "${APP[$b]}" ]]; then
      say "$b $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "${APP[$b]}/Contents/Info.plist") running: ${$(pids_of $b):-no}"
    else say "MISSING: $b (${APP[$b]})"; bad=1; fi
  done
  [[ -f "$DIA/User Data/Local State" ]] || { say "MISSING: a set-up Dia profile at $DIA"; bad=1; }
  [[ -x $T/venv/bin/python && -f $T/visualmetrics/visualmetrics-portable.py ]] || say "note: visualmetrics is not set up (only the page-load rows use it, not these)"
  local left="$(test_procs)"; [[ -n "$left" ]] && say "tests, builds or leftovers (not killed):"$'\n'"$left"
  say "load $(sysctl -n vm.loadavg) free memory $(free_pct) % swap $(sysctl -n vm.swapusage)"
  local why="$(why_busy)"; say "quiet: ${why:-yes}"
  return $bad
}
still_open() { local b; for b in $ALL; do [[ -n "$(pids_of $b)" ]] && print -n "$b "; done; }
quit_all() {
  tools; local b p
  for b in $ALL; do for p in $(pids_of $b); do say "quit $b (pid $p): $($T/bbtool quit $p)"; done; done
  for _ in {1..40}; do [[ -z "$(still_open)" ]] && break; sleep 0.5; done
  [[ -z "$(still_open)" ]] || { say "STOP: still open (a question in its window?): $(still_open)"; return 1; }
  say "all browsers are closed"
}
rotated() { local i k=${#ALL}; local -a o; for (( i = 0; i < k; i++ )); do o+=(${ALL[$(( (i + $1) % k + 1 ))]}); done; print -r -- ${(j:,:)o}; }
AERE_SHIPPED=(--aere-app "$AERE" --aere-release)
AERE_ARGS=($AERE_SHIPPED --aere-arg=-aere.tabs.sleepPace --aere-arg=never)   # its own "never sleep" setting, for this launch only
chunk() {     # $1 label, then the command
  local label=$1; shift
  [[ -e "$OUT/$label.done" ]] && { say "skip $label (done)"; return 0; }
  local ok=""; [[ $label == *(launch|speedometer)* ]] && ok=dialog-ok
  gate 60 $ok
  mute
  dialog && { say "NOTE $label: a system prompt is on screen (this row sends no keys or clicks)"; print "$label" >> "$OUT/with-prompt.txt"; }
  [[ -z "$(still_open)" ]] || { say "STOP: a browser is open before $label: $(still_open)"; exit 1; }
  say "start $label: free memory $(free_pct) %, swap $(sysctl -n vm.swapusage | awk '{print $6}')"
  local seen="$OUT/$label.sharing" w; rm -f "$seen"; watch_sharing "$seen" & w=$!
  caffeinate -dimsu "$@" >> "$OUT/$label.log" 2>&1; local rc=$?
  kill $w 2>/dev/null; wait $w 2>/dev/null
  if [[ -s "$seen" ]]; then
    local to="$OUT/redo/$label-$(date '+%H%M%S')"; mkdir -p "$OUT/redo"; mv "$OUT/$label" "$to"; mv "$OUT/$label.log" "$seen" "$to/"
    say "REDO $label: Screen Sharing was connected during it"; return 75
  fi
  say "end $label exit $rc"
  (( rc == 0 )) && touch "$OUT/$label.done"
  return $rc
}
real() { chunk "$1" python3 "$HERE/realworld.py" $AERE_ARGS --profile "dia=$DIA" --browsers "$(rotated $2)" --plan "$3:1" --out "$OUT/$1" ${@:4}; }
shipped() { chunk "$1" env BENCH_TAB_SLEEP=shipped python3 "$HERE/realworld.py" $AERE_SHIPPED --profile "dia=$DIA" --browsers "$(rotated $2)" --plan memory:1 --out "$OUT/$1"; }
fast() {      # $1 <suite>-r<round>
  local suite=${1%-r*} i=${1##*-r}; local -A at=(launch 0 tabops 1 memory 2 speedometer 3)
  local n=$(( (i - 1) * 3 + at[$suite] ))
  if [[ $suite == speedometer ]]; then
    chunk $1 python3 "$HERE/browserbench.py" $AERE_ARGS --profile "dia=$DIA" --expect-fps 60 --benchmarks speedometer --browsers "$(rotated $n)" --plan speedometer:1 --out "$OUT/$1"
  else real $1 $n $suite --baseline-seconds 0; fi   # the idle power baseline is only for the idle and power rows
}
stash() {     # reuse a complete stash; refuse a half-restored one, whose files are partly back in place
  local st; st=$(zsh "$HERE/aere-release-storage.sh" status)
  [[ $st == *INCOMPLETE* ]] && { say "a stash is half restored: run restore first ($st)"; return 1; }
  [[ $st == "stash ACTIVE"* ]] || zsh "$HERE/aere-release-storage.sh" stash
}
restore() { zsh "$HERE/aere-release-storage.sh" restore; }

case "${1:-check}" in
  check) check ;;
  quit) quit_all ;;
  restore) restore ;;
  steps)        # steps <chunk>...: exactly these, in this order (launch-r1 speedometer-r1 idle-r1 memory-as-shipped-r1 ...)
    shift; check && quit_all && stash || exit 1
    trap restore EXIT
    left=($@); typeset -A tries
    while (( ${#left} )); do
      pick=${left[1]}
      if dialog; then pick=""; for l in $left; do [[ $l == (launch|speedometer)-* ]] && { pick=$l; break; }; done; fi
      [[ -z "$pick" ]] && { say "only rows with real input are left; waiting for the system prompt to go"; while dialog; do sleep 15; done; continue; }
      i=${pick##*-r}
      case $pick in
        (launch|tabops|memory|speedometer)-r*) fast $pick ;;
        idle-r*) real $pick $(( (i - 1) * 4 )) idle ;;
        power-r*) real $pick $(( (i - 1) * 4 + 2 )) power ;;
        memory-as-shipped-r*) shipped $pick $(( (i - 1) * 3 )) ;;
        *) say "unknown step $pick" ;;
      esac
      rc=$?; tries[$pick]=$(( ${tries[$pick]:-0} + 1 ))
      (( rc == 75 && ${tries[$pick]} < 4 )) || left=(${left:#$pick})   # 75: once more, before anything else
    done
    say "steps done: $*" ;;
  preflight)
    check && quit_all && stash || exit 1
    trap restore EXIT
    real preflight-launch 0 launch
    if dialog; then say "a system prompt is on screen: the tab-key proof waits; run preflight again once it is gone"
    else real preflight-tabs 0 tabops --tabops-n 1 --switch-n 4; fi
    say "read $OUT/preflight-*/summary.md before starting run" ;;
  run)
    check && quit_all && stash || exit 1
    trap restore EXIT
    # Fast rounds. The start of the order moves by 3 each round and by 1 for each suite. Launch and Speedometer send no
    # keys, so while a system prompt is on screen they go first; tabs and memory wait until it is gone.
    left=(); for (( i = 1; i <= FAST; i++ )); do for suite in launch tabops memory speedometer; do left+=($suite-r$i); done; done
    while (( ${#left} )); do
      pick=${left[1]}
      if dialog; then pick=""; for l in $left; do [[ $l == (launch|speedometer)-* ]] && { pick=$l; break; }; done; fi
      [[ -z "$pick" ]] && { say "only rows with real input are left; waiting for the system prompt to go"; while dialog; do sleep 15; done; continue; }
      left=(${left:#$pick}); fast $pick
    done
    for (( i = 1; i <= SLOW; i++ )); do
      real "idle-r$i" $(( (i - 1) * 4 )) idle; real "power-r$i" $(( (i - 1) * 4 + 2 )) power
    done
    cat "$OUT"/{launch,tabops,memory,idle,power}-r*/runs.jsonl(N) > "$OUT/all-runs.jsonl"
    python3 "$HERE/realworld.py" --summarize "$OUT/all-runs.jsonl" --rows-json "$OUT/rows.json" > "$OUT/summary.md"
    say "matched rows done: $OUT/summary.md"
    # only if time allows: memory again with each browser's own tab sleeping (SHIPPED=0 leaves it out)
    for (( i = 1; i <= ${SHIPPED:-3}; i++ )); do shipped "memory-as-shipped-r$i" $(( (i - 1) * 3 )); done
    if (( ${SHIPPED:-3} > 0 )); then
      cat "$OUT"/memory-as-shipped-r*/runs.jsonl > "$OUT/as-shipped-runs.jsonl"
      { print "# AS SHIPPED: tab sleeping at each browser's own default. Not the matched rows."; print
        python3 "$HERE/realworld.py" --summarize "$OUT/as-shipped-runs.jsonl"; } > "$OUT/summary-as-shipped.md"
    fi
    say "done: $OUT/summary.md; check every Speedometer score against its screenshot" ;;
  *) echo "usage: $0 check|quit|preflight|run|restore" >&2; exit 64 ;;
esac
