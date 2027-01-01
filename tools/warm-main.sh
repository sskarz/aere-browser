#!/bin/zsh
# Pre-warmed Mac DerivedData cache of `origin/main` using APFS copy-on-write (`cp -cR`).
#
#   tools/warm-main.sh update          update /tmp/aere-dd-main from a clean detached worktree of origin/main
#                                      (only when /tmp/aere-compile.lock is acquired cleanly and RAM/disk are healthy;
#                                      records the origin/main SHA in /tmp/aere-dd-main/.aere-main-sha)
#   tools/warm-main.sh clone <dest>    clone /tmp/aere-dd-main to <dest> via APFS `cp -cR` (< 0.5 s, ~0 extra bytes)
#                                      when valid; falls back cleanly (exit 0) if absent or not on the same APFS volume
#
# Safety:
# - Never deletes anything outside its own managed /tmp/aere-dd-main path (plus the temporary detached worktree and
#   /tmp/aere-compile.lock it created itself during `update`).
# - `clone` never deletes or overwrites an existing <dest>.
# - `tools/e2e.sh` still writes and checks its own `aere-e2e-build.stamp`; `.aere-main-sha` is cache metadata only.
set -euo pipefail

SCRIPT_PATH="${0:A}"
ROOT="${0:A:h:h}"
MAIN_DD="/tmp/aere-dd-main"
SHA_FILE="$MAIN_DD/.aere-main-sha"
COMPILE_LOCK="/tmp/aere-compile.lock"
MIN_FREE_RAM_PCT=25
MIN_FREE_RAM_BYTES=$(( 6 * 1024 * 1024 * 1024 ))
MIN_FREE_DISK_KB=$(( 12 * 1024 * 1024 ))

usage() {
  sed -n '2,14p' "$SCRIPT_PATH" | sed 's/^# \{0,1\}//'
}

require_macos() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: tools/warm-main.sh requires macOS (APFS copy-on-write)" >&2
    exit 1
  fi
}

check_main_dd_owner() {
  if [[ -e "$MAIN_DD" || -L "$MAIN_DD" ]] && { [[ -L "$MAIN_DD" || ! -O "$MAIN_DD" ]] || [[ -n "$(find "$MAIN_DD" -maxdepth 0 -perm -0002)" ]]; }; then
    echo "error: $MAIN_DD is not a folder owned by $(id -un) and closed to others" >&2
    exit 1
  fi
}

validate_main_dd() {
  [[ -d "$MAIN_DD" && ! -L "$MAIN_DD" && -O "$MAIN_DD" ]] || return 1
  [[ -z "$(find "$MAIN_DD" -maxdepth 0 -perm -0002)" ]] || return 1
  [[ -f "$SHA_FILE" && ! -L "$SHA_FILE" ]] || return 1
  local sha
  sha="$(tr -d '[:space:]' < "$SHA_FILE" 2>/dev/null || true)"
  [[ "$sha" =~ '^[0-9a-f]{40}$' ]] || return 1
  [[ -d "$MAIN_DD/Build/Products/Debug/Aere Browser Dev.app" ]] || return 1
  return 0
}

check_health() {
  local mp_out mp_rc=0 free_pct="" free_bytes="" free_kb=""
  mp_out="$(memory_pressure -Q 2>&1)" || mp_rc=$?
  if (( mp_rc != 0 )) || print -r -- "$mp_out" | grep -qiE 'warn|critical'; then
    echo "error: memory_pressure is not normal; refusing to warm $MAIN_DD" >&2
    return 75
  fi
  free_pct="$(print -r -- "$mp_out" | sed -n 's/.*free percentage:[[:space:]]*\([0-9][0-9]*\)%.*/\1/p' | head -1)"
  if [[ -z "$free_pct" ]] || (( free_pct < MIN_FREE_RAM_PCT )); then
    echo "error: low free memory (${free_pct:-unknown}%, need >= ${MIN_FREE_RAM_PCT}%); refusing to warm $MAIN_DD" >&2
    return 75
  fi
  free_bytes="$(vm_stat 2>/dev/null | awk '
    /page size of/ { match($0, /[0-9]+/); ps = substr($0, RSTART, RLENGTH) }
    /^Pages (free|inactive|speculative):/ { gsub(/[^0-9]/, "", $NF); pages += $NF }
    END { if (ps > 0 && pages > 0) printf "%.0f\n", ps * pages }
  ')"
  if [[ -n "$free_bytes" ]] && (( free_bytes < MIN_FREE_RAM_BYTES )); then
    echo "error: less than 6 GB available RAM ($(( free_bytes / 1048576 )) MB); refusing to warm $MAIN_DD" >&2
    return 75
  fi
  free_kb="$(df -k /tmp 2>/dev/null | awk 'NR==2 { print $4 }')"
  if [[ -z "$free_kb" ]] || (( free_kb < MIN_FREE_DISK_KB )); then
    echo "error: less than 12 GB free disk on /tmp ($(( ${free_kb:-0} / 1024 )) MB); refusing to warm $MAIN_DD" >&2
    return 75
  fi
  return 0
}

cmd_update() {
  require_macos
  check_main_dd_owner

  git -C "$ROOT" fetch -q origin main
  local target_sha
  target_sha="$(git -C "$ROOT" rev-parse --verify origin/main)"

  if validate_main_dd && [[ "$(tr -d '[:space:]' < "$SHA_FILE")" == "$target_sha" ]]; then
    echo "==> $MAIN_DD is already warm at ${target_sha[1,8]}"
    exit 0
  fi

  check_health || exit $?

  if ! mkdir "$COMPILE_LOCK" 2>/dev/null; then
    local owner
    owner="$(cat "$COMPILE_LOCK/owner" 2>/dev/null || true)"
    echo "error: $COMPILE_LOCK is busy${owner:+ ($owner)}; refusing to wait or overwrite" >&2
    exit 75
  fi

  _warm_owns_lock=1
  _warm_wt=""
  _warm_wt_added=0
  cleanup() {
    local rc=$?
    if (( _warm_wt_added )); then
      git -C "$ROOT" worktree remove --force "$_warm_wt" >/dev/null 2>&1 || true
    fi
    if [[ -n "$_warm_wt" && -d "$_warm_wt" ]]; then
      rmdir "$_warm_wt" >/dev/null 2>&1 || true
    fi
    if (( _warm_owns_lock )); then
      rm -f "$COMPILE_LOCK/owner" 2>/dev/null || true
      rmdir "$COMPILE_LOCK" 2>/dev/null || true
    fi
    exit $rc
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  print -r -- "warm-main pid=$$" > "$COMPILE_LOCK/owner"

  # Re-check under the lock in case another update finished just before we acquired it.
  if validate_main_dd && [[ "$(tr -d '[:space:]' < "$SHA_FILE")" == "$target_sha" ]]; then
    echo "==> $MAIN_DD is already warm at ${target_sha[1,8]}"
    exit 0
  fi
  check_health || exit $?

  mkdir -p "$MAIN_DD"
  chmod 700 "$MAIN_DD"
  # Invalidate metadata inside $MAIN_DD before building so an interrupted run never looks valid.
  rm -f "$SHA_FILE"

  _warm_wt="$(mktemp -d /tmp/aere-warm-main-wt.XXXXXX)"
  git -C "$ROOT" worktree add --detach "$_warm_wt" "$target_sha" >/dev/null
  _warm_wt_added=1

  mkdir -p "$MAIN_DD/Logs/warm-main"
  local log="$MAIN_DD/Logs/warm-main/update.log"
  echo "==> Updating $MAIN_DD from origin/main (${target_sha[1,8]})"
  local build_rc=0
  (
    cd "$_warm_wt"
    xcodebuild build-for-testing \
      -skipPackagePluginValidation \
      -project "Aere Browser.xcodeproj" \
      -scheme "Aere Browser" \
      -destination "platform=macOS" \
      -derivedDataPath "$MAIN_DD" \
      -only-testing:"Aere BrowserE2ETests" \
      AERE_BUNDLE_SUFFIX=
  ) >"$log" 2>&1 || build_rc=$?

  if (( build_rc != 0 )) || ! grep -qE '^\*\* TEST BUILD SUCCEEDED \*\*' "$log" || [[ ! -d "$MAIN_DD/Build/Products/Debug/Aere Browser Dev.app" ]]; then
    echo "error: warm-main build failed (exit $build_rc); see $log" >&2
    tail -20 "$log" >&2 || true
    exit $(( build_rc != 0 ? build_rc : 65 ))
  fi

  local tmp_sha="$SHA_FILE.tmp.$$"
  print -r -- "$target_sha" > "$tmp_sha"
  mv -f "$tmp_sha" "$SHA_FILE"
  echo "==> Warmed $MAIN_DD at ${target_sha[1,8]} (log: $log)"
}

cmd_clone() {
  require_macos
  local raw_dest="${1:-}"
  if [[ -z "$raw_dest" ]]; then
    echo "error: clone requires <dest>" >&2
    usage >&2
    exit 64
  fi
  local dest="${raw_dest:A}"
  if [[ "$dest" == "$MAIN_DD" || "$dest" == "$MAIN_DD/"* ]]; then
    echo "error: destination cannot be inside $MAIN_DD (got '$dest')" >&2
    exit 64
  fi

  if [[ -d "$COMPILE_LOCK" ]]; then
    local owner
    owner="$(cat "$COMPILE_LOCK/owner" 2>/dev/null || true)"
    if [[ "$owner" == warm-main* ]]; then
      echo "==> $MAIN_DD is currently being updated ($owner); falling back cleanly to a cold build at $dest"
      exit 0
    fi
  fi

  if ! validate_main_dd; then
    echo "==> No valid warm cache at $MAIN_DD; falling back cleanly to a cold build at $dest"
    exit 0
  fi

  if [[ -e "$dest" || -L "$dest" ]]; then
    echo "error: destination $dest already exists; leaving it untouched" >&2
    exit 1
  fi

  local dest_parent="${dest:h}"
  if [[ ! -d "$dest_parent" || ! -w "$dest_parent" ]]; then
    echo "error: parent folder $dest_parent does not exist or is not writable" >&2
    exit 1
  fi

  if ! df -T apfs "$MAIN_DD" >/dev/null 2>&1 || [[ "$(stat -f %d "$MAIN_DD")" != "$(stat -f %d "$dest_parent")" ]]; then
    echo "==> $dest_parent is not on the same APFS volume as $MAIN_DD; falling back cleanly to a cold build at $dest"
    exit 0
  fi

  local sha
  sha="$(tr -d '[:space:]' < "$SHA_FILE")"
  typeset -F SECONDS=0
  cp -cR "$MAIN_DD" "$dest"
  printf '==> Cloned %s (%s) to %s via APFS copy-on-write in %.2f s\n' "$MAIN_DD" "${sha[1,8]}" "$dest" "$SECONDS"
}

case "${1:-}" in
  update)
    (( $# == 1 )) || { echo "error: update takes no extra arguments" >&2; exit 64; }
    cmd_update
    ;;
  clone)
    (( $# == 2 )) || { echo "error: clone takes exactly one <dest> argument" >&2; exit 64; }
    cmd_clone "$2"
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    usage >&2
    exit 64
    ;;
esac
