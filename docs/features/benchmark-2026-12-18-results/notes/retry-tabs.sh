#!/bin/zsh
# Re-runs the tabs suite for aere,chrome,ardia,dia (their night2 runs hit macOS Local Network prompts, answered 06:35). Re-stashes the owner's Aere data,
# runs, and always restores it.
set -u
SRC=/tmp/aere-bench-src; OUT=/tmp/aere-bench/2026-12-18; A="/Applications/Aere Browser.app"; P=dia=$HOME/aere-bench-profiles/dia
log() { print -r -- "$(date +%H:%M:%S) $*" >> $OUT/night.log; }
restore() {
  for i in {1..30}; do pgrep -f '/Applications/Aere Browser.app/Contents/MacOS/Aere Browser --skip-onboarding' >/dev/null || break; sleep 2; done
  zsh $SRC/tools/bench/aere-release-storage.sh restore >> $OUT/night.log 2>&1
  zsh $SRC/tools/bench/aere-release-storage.sh status >> $OUT/night.log 2>&1
  log "retry: restore done"; touch $OUT/RETRY.DONE
}
cd $SRC
log "retry: tabs for aere,chrome,ardia,dia; stash first"
zsh tools/bench/aere-release-storage.sh stash >> $OUT/night.log 2>&1 || { log "retry: stash failed, not running"; zsh tools/bench/aere-release-storage.sh status >> $OUT/night.log 2>&1; touch $OUT/RETRY.DONE; exit 1; }
trap 'restore' EXIT
trap 'log "retry stopped by signal"; exit 143' TERM HUP INT
python3 tools/bench/realworld.py --aere-app "$A" --aere-release --profile $P --browsers aere,chrome,ardia,dia \
  --plan tabs:1 --budget-min 75 --out $OUT/realworld-tabs-retry > $OUT/realworld-tabs-retry.log 2>&1
log "retry: realworld rc=$?"
