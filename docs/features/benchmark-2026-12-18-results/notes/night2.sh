#!/bin/zsh
# Overnight measured run 2026-12-18 (restart 02:4x without Zen: its first launch raises a Gatekeeper prompt only
# the owner may answer). browserbench, then realworld (never both), then the owner's Aere data back.
set -u
SRC=/tmp/aere-bench-src; OUT=/tmp/aere-bench/2026-12-18; mkdir -p $OUT
B=aere,safari,chrome,ardia,dia; A="/Applications/Aere Browser.app"; P=dia=$HOME/aere-bench-profiles/dia
log() { print -r -- "$(date +%H:%M:%S) $*" >> $OUT/night.log; }
restore() {
  for i in {1..30}; do pgrep -f '/Applications/Aere Browser.app/Contents/MacOS/Aere Browser --skip-onboarding' >/dev/null || break; sleep 2; done
  zsh $SRC/tools/bench/aere-release-storage.sh restore >> $OUT/night.log 2>&1
  zsh $SRC/tools/bench/aere-release-storage.sh status >> $OUT/night.log 2>&1
  log "restore done"; touch $OUT/NIGHT.DONE
}
trap 'restore' EXIT
trap 'log "stopped by signal"; exit 143' TERM HUP INT
cd $SRC
log "browserbench start (night2, browsers $B)"
python3 tools/bench/browserbench.py --aere-app "$A" --aere-release --profile $P --browsers $B --expect-fps 60 \
  --benchmarks speedometer,jetstream,motionmark --plan speedometer:3,jetstream:1,motionmark:1 \
  --budget-min 125 --out $OUT/browserbench > $OUT/browserbench.log 2>&1
log "browserbench rc=$?"; touch $OUT/BROWSERBENCH.DONE
[[ -f $OUT/HOLD_REALWORLD ]] && { log "HOLD_REALWORLD present: waiting"; while [[ -f $OUT/HOLD_REALWORLD ]]; do sleep 10; done; }
end=$(date -j -f '%Y-%m-%d %H:%M' '2026-12-18 07:50' +%s); now=$(date +%s); budget=$(( (end - now) / 60 ))
plan=""; vs=360
# priority (coordinator 02:33): coldstart:2 + loads:1, then workflows:1, then video:1, then tabs:1; shorter video ok
for cand in "coldstart:2,loads:1,workflows:1,video:1,tabs:1 360" "coldstart:2,loads:1,workflows:1,video:1,tabs:1 180" \
            "coldstart:2,loads:1,workflows:1,video:1,tabs:1 120" "coldstart:2,loads:1,workflows:1,video:1 360" \
            "coldstart:2,loads:1,workflows:1,video:1 180" "coldstart:2,loads:1,workflows:1,video:1 120" \
            "coldstart:2,loads:1,workflows:1 360" "coldstart:2,loads:1 360"; do
  p=${cand% *}; v=${cand#* }
  est=$(python3 tools/bench/realworld.py --dry-run --aere-app "$A" --aere-release --profile $P --browsers $B --plan $p --video-seconds $v | sed -nE 's/^estimated total: ([0-9]+) min.*/\1/p')
  log "candidate $p video $v: ${est} min (+3 baseline) vs budget $budget"
  plan=$p; vs=$v
  if (( est + 3 <= budget )); then break; fi
done
log "realworld start: plan $plan video $vs budget $budget"
python3 tools/bench/realworld.py --aere-app "$A" --aere-release --profile $P --browsers $B \
  --plan $plan --video-seconds $vs --budget-min $budget --out $OUT/realworld > $OUT/realworld.log 2>&1
log "realworld rc=$?"; touch $OUT/REALWORLD.DONE
