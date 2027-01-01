#!/bin/zsh
# Pre-warmed Mac DerivedData cache of `origin/main` using APFS copy-on-write (`cp -cR`).
#
#   tools/warm-main.sh update                 update /tmp/aere-dd-main from a clean detached worktree of origin/main
#                                             (requires healthy RAM/disk, /tmp/aere-compile.lock, and cache lock;
#                                             records the origin/main SHA in /tmp/aere-dd-main/.aere-main-sha)
#   tools/warm-main.sh clone [--allow-stale] <dest>
#                                             clone /tmp/aere-dd-main to a non-existent <dest> via APFS `cp -cR` when
#                                             supported (macOS `cp` may fall back to copying bytes; speed/disk savings
#                                             are not guaranteed). Rejects stale caches (vs locally known origin/main,
#                                             zero network) unless --allow-stale is passed to reuse as an incremental
#                                             seed. Falls back cleanly (exit 0) when absent, stale, busy, or cross-volume.
#
# Safety:
# - Never deletes anything outside /tmp/aere-dd-main (plus the temporary detached worktree, compile lock, and sibling
#   clone staging folder it created itself).
# - Coordinates readers (`clone`) and writer (`update`) with an exclusive `flock` on /tmp/aere-dd-main.lock.
# - Canonicalizes both cache and destination paths before checking containment, copies into a staging sibling folder,
#   and publishes with atomic no-replace `renameatx_np(..., RENAME_EXCL)` so an existing <dest> is never overwritten.
# - `tools/e2e.sh` still writes and checks its own `aere-e2e-build.stamp`; `.aere-main-sha` is cache metadata only.
set -euo pipefail
zmodload zsh/system

SCRIPT_PATH="${0:A}"
ROOT="${0:A:h:h}"
MAIN_DD="/tmp/aere-dd-main"
SHA_FILE="$MAIN_DD/.aere-main-sha"
CACHE_LOCK="/tmp/aere-dd-main.lock"
COMPILE_LOCK="/tmp/aere-compile.lock"
MIN_FREE_RAM_PCT=25
MIN_FREE_RAM_BYTES=$(( 6 * 1024 * 1024 * 1024 ))
MIN_FREE_DISK_KB=$(( 12 * 1024 * 1024 ))

# Top-level state for EXIT/INT/TERM traps.
_warm_owns_compile_lock=0
_warm_wt=""
_warm_wt_added=0
_warm_cache_fd=""
_warm_stage=""

usage() {
  sed -n '2,20p' "$SCRIPT_PATH" | sed 's/^# \{0,1\}//'
}

require_macos() {
  if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: tools/warm-main.sh requires macOS (APFS copy-on-write)" >&2
    exit 1
  fi
}

canon_path() {
  /usr/bin/python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

check_owned_non_symlink() {
  local p="$1" kind="$2"
  if [[ -e "$p" || -L "$p" ]] && { [[ -L "$p" || ! -O "$p" ]] || [[ -n "$(find "$p" -maxdepth 0 -perm -0002)" ]]; }; then
    echo "error: $p is not a $kind owned by $(id -un) and closed to others" >&2
    exit 1
  fi
}

acquire_cache_lock() {
  local timeout="${1:-0}"
  check_owned_non_symlink "$CACHE_LOCK" "file"
  { umask 077; : >>"$CACHE_LOCK"; } 2>/dev/null || { echo "error: cannot open $CACHE_LOCK" >&2; return 1; }
  check_owned_non_symlink "$CACHE_LOCK" "file"
  zsystem flock -t "$timeout" -f _warm_cache_fd "$CACHE_LOCK" 2>/dev/null || { _warm_cache_fd=""; return 75; }
  return 0
}

release_cache_lock() {
  if [[ -n "$_warm_cache_fd" ]]; then
    zsystem flock -u "$_warm_cache_fd" 2>/dev/null || true
    _warm_cache_fd=""
  fi
}

cleanup() {
  local rc=$?
  if [[ -n "$_warm_stage" && -d "$_warm_stage" ]]; then
    rm -rf "$_warm_stage" || echo "warning: failed to remove staging folder $_warm_stage" >&2
    _warm_stage=""
  fi
  if (( _warm_wt_added )); then
    if ! git -C "$ROOT" worktree remove --force "$_warm_wt"; then
      echo "warning: failed to remove temporary worktree $_warm_wt (run: git worktree remove --force '$_warm_wt')" >&2
    fi
    _warm_wt_added=0
  fi
  if [[ -n "$_warm_wt" && -d "$_warm_wt" ]]; then
    if ! rmdir "$_warm_wt"; then
      echo "warning: temporary folder $_warm_wt still exists and could not be removed" >&2
    fi
    _warm_wt=""
  fi
  release_cache_lock
  if (( _warm_owns_compile_lock )); then
    rm -f "$COMPILE_LOCK/owner" 2>/dev/null || true
    rmdir "$COMPILE_LOCK" 2>/dev/null || true
    _warm_owns_compile_lock=0
  fi
  exit $rc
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

format_age() {
  local mtime now age
  mtime="$(stat -f %m "$SHA_FILE" 2>/dev/null || echo 0)"
  now="$(date +%s)"
  age=$(( now - mtime ))
  (( age < 0 )) && age=0
  if (( age < 60 )); then
    echo "${age}s"
  elif (( age < 3600 )); then
    echo "$(( age / 60 ))m"
  elif (( age < 86400 )); then
    echo "$(( age / 3600 ))h$(( (age % 3600) / 60 ))m"
  else
    echo "$(( age / 86400 ))d$(( (age % 86400) / 3600 ))h"
  fi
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
  if [[ -z "$free_bytes" || ! "$free_bytes" =~ '^[0-9]+$' ]]; then
    echo "error: could not parse available RAM bytes from vm_stat; refusing to warm $MAIN_DD" >&2
    return 75
  fi
  if (( free_bytes < MIN_FREE_RAM_BYTES )); then
    echo "error: less than 6 GB available RAM ($(( free_bytes / 1048576 )) MB); refusing to warm $MAIN_DD" >&2
    return 75
  fi
  free_kb="$(df -k /tmp 2>/dev/null | awk 'NR==2 { print $4 }')"
  if [[ -z "$free_kb" || ! "$free_kb" =~ '^[0-9]+$' ]] || (( free_kb < MIN_FREE_DISK_KB )); then
    echo "error: less than 12 GB free disk on /tmp ($(( ${free_kb:-0} / 1024 )) MB); refusing to warm $MAIN_DD" >&2
    return 75
  fi
  return 0
}

atomic_publish_no_replace() {
  local src="$1" dst="$2"
  /usr/bin/python3 -I -c '
import ctypes, errno, os, sys
src, dst = os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2])
libc = ctypes.CDLL(None, use_errno=True)
AT_FDCWD = -2
RENAME_EXCL = 0x00000004
rc = libc.renameatx_np(AT_FDCWD, src, AT_FDCWD, dst, RENAME_EXCL)
if rc != 0:
    err = ctypes.get_errno()
    print(f"renameatx_np failed: {os.strerror(err)}", file=sys.stderr)
    sys.exit(17 if err == errno.EEXIST else 1)
' "$src" "$dst"
}

cmd_update() {
  require_macos
  check_owned_non_symlink "$MAIN_DD" "folder"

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
  _warm_owns_compile_lock=1
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  print -r -- "warm-main pid=$$" > "$COMPILE_LOCK/owner"

  # Lock order: compile lock -> cache lock (prevents mutating $MAIN_DD while a clone reads it).
  if ! acquire_cache_lock 0; then
    echo "error: $MAIN_DD is currently being cloned ($CACHE_LOCK busy); refusing to mutate it" >&2
    exit 75
  fi

  # Re-check under both locks in case another update finished just before we acquired them.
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
  local allow_stale=0 raw_dest=""
  while (( $# )); do
    case "$1" in
      --allow-stale) allow_stale=1; shift ;;
      -*) echo "error: unknown flag '$1' for clone (expected [--allow-stale] <dest>)" >&2; exit 64 ;;
      *)
        if [[ -n "$raw_dest" ]]; then
          echo "error: clone takes exactly one <dest> argument" >&2
          exit 64
        fi
        raw_dest="$1"
        shift
        ;;
    esac
  done
  if [[ -z "$raw_dest" ]]; then
    echo "error: clone requires <dest>" >&2
    usage >&2
    exit 64
  fi

  local main_real dest_real
  main_real="$(canon_path "$MAIN_DD")"
  dest_real="$(canon_path "$raw_dest")"
  if [[ "$dest_real" == "/" || "$dest_real" == "$main_real" || "$dest_real" == "$main_real/"* ]]; then
    echo "error: destination cannot be / or inside $main_real (got '$dest_real')" >&2
    exit 64
  fi
  if [[ -e "$dest_real" || -L "$dest_real" || -L "$raw_dest" ]]; then
    echo "error: destination $dest_real already exists; leaving it untouched" >&2
    exit 1
  fi

  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  # Coordinate with `update` via $CACHE_LOCK so we never copy a DerivedData tree while it is mutated in place.
  if ! acquire_cache_lock 0; then
    echo "==> $MAIN_DD is busy (update or another clone holds $CACHE_LOCK); falling back cleanly to a cold build at $dest_real"
    exit 0
  fi

  if ! validate_main_dd; then
    echo "==> No valid warm cache at $MAIN_DD; falling back cleanly to a cold build at $dest_real"
    exit 0
  fi

  local sha age origin_sha="" behind=""
  sha="$(tr -d '[:space:]' < "$SHA_FILE")"
  age="$(format_age)"
  origin_sha="$(git -C "$ROOT" rev-parse --verify origin/main 2>/dev/null || true)"
  if [[ -n "$origin_sha" && "$sha" != "$origin_sha" ]]; then
    behind="$(git -C "$ROOT" rev-list --count "$sha..$origin_sha" 2>/dev/null || echo unknown)"
    if (( ! allow_stale )); then
      echo "==> Warm cache $MAIN_DD (${sha[1,8]}, age $age) is behind local origin/main (${origin_sha[1,8]}, $behind commit(s) behind); falling back cleanly to a cold build (run 'tools/warm-main.sh update' or pass --allow-stale to reuse as an incremental seed)"
      exit 0
    fi
    echo "warning: reusing stale warm cache ${sha[1,8]} (age $age, $behind commit(s) behind local origin/main ${origin_sha[1,8]}) as an incremental seed" >&2
  elif [[ -z "$origin_sha" ]]; then
    echo "warning: local origin/main ref is unavailable; cannot verify freshness of warm cache ${sha[1,8]} (age $age)" >&2
  fi

  local dest_parent="${dest_real:h}"
  if [[ ! -d "$dest_parent" || ! -w "$dest_parent" ]]; then
    echo "error: parent folder $dest_parent does not exist or is not writable" >&2
    exit 1
  fi
  if [[ -e "$dest_real" || -L "$dest_real" || -L "$raw_dest" ]]; then
    echo "error: destination $dest_real already exists; leaving it untouched" >&2
    exit 1
  fi

  if ! df -T apfs "$main_real" >/dev/null 2>&1 || [[ "$(stat -f %d "$main_real")" != "$(stat -f %d "$dest_parent")" ]]; then
    echo "==> $dest_parent is not on the same APFS volume as $main_real; falling back cleanly to a cold build at $dest_real"
    exit 0
  fi

  _warm_stage="$(mktemp -d "$dest_parent/.aere-warm-clone.XXXXXX")"
  typeset -F SECONDS=0
  cp -cR "$main_real" "$_warm_stage/dd"
  if ! atomic_publish_no_replace "$_warm_stage/dd" "$dest_real"; then
    echo "error: could not publish clone to $dest_real (destination may already exist); staging folder will be cleaned up" >&2
    exit 1
  fi
  rmdir "$_warm_stage" || echo "warning: staging folder $_warm_stage was not empty after publish" >&2
  _warm_stage=""
  printf '==> Cloned %s (%s, age %s) to %s via cp -cR in %.2f s\n' "$main_real" "${sha[1,8]}" "$age" "$dest_real" "$SECONDS"
}

case "${1:-}" in
  update)
    (( $# == 1 )) || { echo "error: update takes no extra arguments" >&2; exit 64; }
    cmd_update
    ;;
  clone)
    shift
    cmd_clone "$@"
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
