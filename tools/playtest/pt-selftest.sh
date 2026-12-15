#!/bin/zsh
# Self-test of pt's safety checks (nightly 2026-12-15, PT-1 and PT-2) with fakes: no app, no build, no input.
# Runs a copy of pt from a scratch checkout, so its session folder (and KEY) is never this checkout's real one, and
# HOME points at a scratch folder, so the data wipe can only touch that.
#   tools/playtest/pt-selftest.sh      → prints "ok" lines; exits non-zero on the first failure
set -uo pipefail

HERE="${0:A:h}"
SCRATCH="$(mktemp -d /tmp/aere-pt-selftest.XXXXXX)" || exit 1
SCRATCH="${SCRATCH:A}"
FAKE_ROOT="$SCRATCH/checkout"
mkdir -p "$FAKE_ROOT/tools/playtest" "$SCRATCH/home"
cp "$HERE/pt" "$FAKE_ROOT/tools/playtest/pt"
PT=("$FAKE_ROOT/tools/playtest/pt")
KEY="$(print -rn -- "$FAKE_ROOT" | shasum | cut -c1-10)"
SESSION="/tmp/aere-playtest-$(id -un)/$KEY"
pids=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  rm -rf "$SCRATCH" "$SESSION"
  rmdir "/tmp/aere-playtest-$(id -un)" 2>/dev/null
  return 0
}
trap cleanup EXIT
fail() { print -u2 -- "FAIL: $*"; exit 1; }
run_pt() { HOME="$SCRATCH/home" AERE_PLAYTEST_DD="${DD_UNDER_TEST:-$SCRATCH/dd-unused}" "${PT[@]}" "$@"; }

# PT-1: a pid left in the session file that now belongs to another process is never killed.
mkdir -p "$SESSION"; chmod 700 "$SESSION" "/tmp/aere-playtest-$(id -un)"
sleep 600 & other=$!; pids+=($other)
print -r -- "$other" > "$SESSION/pid"
out="$(DD_UNDER_TEST=/tmp/aere-pt-selftest-none run_pt stop 2>&1)"
kill -0 "$other" 2>/dev/null || fail "pt stop killed an unrelated process (pid $other)"
[[ "$out" == *"is not the play-test app any more; not killing it"* ]] || fail "pt stop didn't say why it left pid $other: $out"
[[ ! -f "$SESSION/pid" ]] || fail "the stale pid file was kept"
print "ok: pt stop leaves a recycled pid alone"
print -r -- "$other" > "$SESSION/pid"
out="$(run_pt status 2>&1)"
[[ "$out" == *"not running (this checkout)"* ]] || fail "pt status took pid $other for the app: $out"
print "ok: pt status doesn't take a recycled pid for the app"
rm -f "$SESSION/pid"

# PT-2: `pt clean --dd` never deletes outside /tmp, whatever the path says.
under_tmp() { [[ "${1:A}" == (/tmp|/private/tmp)(/*|) ]]; }
base=""
for b in "${TMPDIR:-}" "$HOME" "$HERE"; do [[ -n "$b" && -d "$b" ]] && ! under_tmp "$b" && { base="${b:A}"; break; }; done
[[ -n "$base" ]] || fail "no folder outside /tmp to test with"
outside="$(mktemp -d "$base/.aere-pt-selftest.XXXXXX")" || fail "no scratch folder in $base"
pt2() {   # pt2 <AERE_PLAYTEST_DD> <what>: must refuse and keep $outside
  out="$(DD_UNDER_TEST="$1" run_pt clean --dd 2>&1)"
  [[ -f "$outside/dd/file" ]] || { rm -rf "$outside"; fail "pt clean --dd deleted $outside/dd through $2"; }
  [[ "$out" == *"must resolve to a folder under /tmp"* ]] || { rm -rf "$outside"; fail "no refusal for $2: $out"; }
}
mkdir -p "$outside/dd"; touch "$outside/dd/file"
pt2 "/tmp/..$outside/dd" "/tmp/.."
ln -s "$outside" "$SCRATCH/out-link"
pt2 "$SCRATCH/out-link/dd" "a symlinked parent"
pt2 "/tmp" "/tmp itself"
rm -rf "$outside"
print "ok: pt clean --dd refuses /tmp/.., symlinked parents that lead outside /tmp, and /tmp itself"

# A real build folder under /tmp is still removed.
dd="$SCRATCH/dd-real"; mkdir -m 700 "$dd"; touch "$dd/file"
DD_UNDER_TEST="$dd" run_pt clean --dd >/dev/null 2>&1
[[ ! -e "$dd" ]] || fail "pt clean --dd didn't remove a build folder under /tmp ($dd)"
print "ok: pt clean --dd still removes a build folder under /tmp"
