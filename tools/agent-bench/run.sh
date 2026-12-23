#!/bin/zsh
# Runs one plan of the browser-agent bench (Ardia's harness, vendored with an `aere` side) against the bench copy of
# Aere. See tools/agent-bench/README.md.
#
#   tools/agent-bench/run.sh <plan> [--dry-run] [--max-lanes N] [--results DIR] [--app ARDIA.app]
#   tools/agent-bench/run.sh bench <bench.py arguments...>     e.g. `bench tasks`, `bench stop`, `bench summarize DIR`
#
# <plan> is a name in tools/agent-bench/plans (smoke, round-small, round-full, round-full-codex) or a path.
# BENCH_HOME (default ~/aere-agent-bench) holds results, scratch and app copies; AERE_BENCH_APP (default
# $BENCH_HOME/app/Aere Browser Dev.app) is the bench copy built by tools/bench/build-bench-app.sh "$BENCH_HOME/app".
# A real run holds /tmp/aere-bench/QUIET (as tools/bench/realworld.py and browserbench.py do), so it never overlaps the
# speed benchmarks; --dry-run launches nothing and takes no lock.
set -euo pipefail
HERE="${0:A:h}"
export BENCH_HOME="${BENCH_HOME:-$HOME/aere-agent-bench}"
export AERE_BENCH_APP="${AERE_BENCH_APP:-$BENCH_HOME/app/Aere Browser Dev.app}"
BENCH=(python3 -I "$HERE/vendor/ardia-bench/harness/bench.py")
QUIET=/tmp/aere-bench/QUIET

(( $# )) || { sed -n '5,6p' "$0" | sed 's/^# *//' >&2; exit 64; }

if [[ "$1" == bench ]]; then
  shift
  exec "${BENCH[@]}" "$@"
fi

asked="$1"; shift
plan="$asked"
[[ -f "$plan" ]] || plan="$HERE/plans/${plan%.json}.json"
[[ -f "$plan" ]] || { echo "error: no plan $asked (see $HERE/plans)" >&2; exit 64; }
name="${${plan:t}%.json}"
args=("$@")
dry=0
(( ${args[(Ie)--dry-run]} )) && dry=1
(( ${args[(Ie)--results]} )) || args+=(--results "$BENCH_HOME/results/$name")

if (( dry )); then
  exec "${BENCH[@]}" plan "$plan" "${args[@]}"
fi

# The QUIET lock: created exclusively with our pid, waited on while another benchmark holds it, removed only if ours.
mkdir -p "${QUIET:h}"
until python3 -I -c 'import os, sys
fd = os.open(sys.argv[1], os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
os.write(fd, f"{sys.argv[2]} agent-bench\n".encode()); os.close(fd)' "$QUIET" "$$" 2>/dev/null; do
  echo "[agent-bench] $QUIET exists ($(head -c 80 "$QUIET" 2>/dev/null || true)) — waiting" >&2
  sleep 30
done
release() {
  [[ "$(head -n 1 "$QUIET" 2>/dev/null | cut -d' ' -f1)" == "$$" ]] && rm -f "$QUIET"
  return 0
}
trap release EXIT
trap 'release; exit 130' INT TERM
echo "[agent-bench] took $QUIET; results in $BENCH_HOME/results/$name" >&2
"${BENCH[@]}" plan "$plan" "${args[@]}"
