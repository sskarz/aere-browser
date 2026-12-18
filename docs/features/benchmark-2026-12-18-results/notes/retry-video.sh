#!/bin/zsh
# Video suite again, all 5 browsers: night2's video runs all showed YouTube "Error 153" (the embed URL opened top-level
# gets no embedding origin), so they measured an error page. realworld.py now plays it inside a page of ours (/video).
# $1 = seconds of playback. Stashes the owner's Aere data and always restores it.
set -u
SRC=/tmp/aere-bench-src; OUT=/tmp/aere-bench/2026-12-18; A="/Applications/Aere Browser.app"; P=dia=$HOME/aere-bench-profiles/dia
VS=${1:-240}
log() { print -r -- "$(date +%H:%M:%S) $*" >> $OUT/night.log; }
restore() {
  for i in {1..30}; do pgrep -f '/Applications/Aere Browser.app/Contents/MacOS/Aere Browser --skip-onboarding' >/dev/null || break; sleep 2; done
  zsh $SRC/tools/bench/aere-release-storage.sh restore >> $OUT/night.log 2>&1
  zsh $SRC/tools/bench/aere-release-storage.sh status >> $OUT/night.log 2>&1
  log "video retry: restore done"; touch $OUT/VIDEO.DONE
}
cd $SRC
log "video retry: stash first (video $VS s)"
zsh tools/bench/aere-release-storage.sh stash >> $OUT/night.log 2>&1 || { log "video retry: stash failed, not running"; zsh tools/bench/aere-release-storage.sh status >> $OUT/night.log 2>&1; touch $OUT/VIDEO.DONE; exit 1; }
trap 'restore' EXIT
trap 'log "video retry stopped by signal"; exit 143' TERM HUP INT
python3 tools/bench/realworld.py --aere-app "$A" --aere-release --profile $P --browsers aere,safari,chrome,ardia,dia \
  --plan video:1 --video-seconds $VS --budget-min 40 --out $OUT/realworld-video-retry > $OUT/realworld-video-retry.log 2>&1
log "video retry: realworld rc=$?"
