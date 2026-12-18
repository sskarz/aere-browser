#!/bin/zsh
# Lets a benchmark run the PUBLISHED Aere (e.g. /Applications/Aere Browser.app) from an empty profile, like every other
# browser, without losing the owner's own data. The published app has no storage switch, so its data is moved aside:
#
#   tools/bench/aere-release-storage.sh stash     # moves the owner's Aere data to ~/aere-bench-stash/<time>/
#   tools/bench/aere-release-storage.sh wipe      # (between runs) deletes what a benchmark run left; refuses unless
#                                                 # a stash is active, so the owner's data can never be the target
#   tools/bench/aere-release-storage.sh restore   # wipes the benchmark's leftovers and moves the owner's data back
#   tools/bench/aere-release-storage.sh status
#
# Every command refuses while the published Aere is running (it would hold these files open). Preferences go through
# `defaults export/import` (cfprefsd caches the plist, so moving the file alone is not enough). Keychain items
# (saved passwords, agent keys) are never touched: an empty profile simply does not list them.
set -uo pipefail
ID="com.sanskarthapa.Aere-Browser"
L="$HOME/Library"
STASH_ROOT="$HOME/aere-bench-stash"
ACTIVE="$STASH_ROOT/ACTIVE"          # holds the path of the stash in use
PATHS=("$L/Application Support/Aere Browser" "$L/WebKit/$ID" "$L/Caches/$ID" "$L/HTTPStorages/$ID"
       "$L/HTTPStorages/$ID.binarycookies" "$L/Saved Application State/$ID.savedState" "$L/Cookies/$ID.binarycookies")

running() {
  # the published app's own executable, wherever it was started from (never a Dev build: different name)
  ps -axo comm= | grep -Eq '/Aere Browser\.app/Contents/MacOS/Aere Browser$'
}

die() { echo "error: $*" >&2; exit 1; }

cmd="${1:-status}"
[[ "$cmd" == status ]] || ! running || die "the published Aere is running; quit it first"

case "$cmd" in
  stash)
    [[ -e "$ACTIVE" ]] && die "a stash is already active: $(cat "$ACTIVE") (run restore first)"
    dest="$STASH_ROOT/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$dest/files" || die "cannot create $dest"
    defaults export "$ID" "$dest/defaults.plist" 2>/dev/null || echo "(no preferences to export)"
    for p in "${PATHS[@]}"; do
      [[ -e "$p" ]] || continue
      rel="${p#$L/}"
      mkdir -p "$dest/files/${rel:h}"
      mv "$p" "$dest/files/$rel" || die "could not move $p (stash left at $dest, nothing deleted)"
      echo "stashed $rel"
    done
    defaults delete "$ID" >/dev/null 2>&1 || true
    print -r -- "$dest" > "$ACTIVE"
    echo "stash active: $dest"
    ;;
  wipe)
    [[ -f "$ACTIVE" ]] || die "no active stash: run stash first (the owner's data is never wiped)"
    dest="$(cat "$ACTIVE")"
    [[ -d "$dest/files" ]] || die "stash folder $dest is missing"
    for p in "${PATHS[@]}"; do rm -rf "$p"; done
    defaults delete "$ID" >/dev/null 2>&1 || true
    echo "wiped benchmark data of $ID"
    ;;
  restore)
    [[ -f "$ACTIVE" ]] || die "no active stash"
    dest="$(cat "$ACTIVE")"
    [[ -d "$dest/files" ]] || die "stash folder $dest is missing"
    for p in "${PATHS[@]}"; do rm -rf "$p"; done
    defaults delete "$ID" >/dev/null 2>&1 || true
    for p in "${PATHS[@]}"; do
      rel="${p#$L/}"
      [[ -e "$dest/files/$rel" ]] || continue
      mkdir -p "${p:h}"
      mv "$dest/files/$rel" "$p" || die "could not move back $rel (it is still in $dest)"
      echo "restored $rel"
    done
    [[ -f "$dest/defaults.plist" ]] && defaults import "$ID" "$dest/defaults.plist"
    rm -f "$ACTIVE"
    echo "owner data restored; the emptied stash folder $dest can be deleted"
    ;;
  status)
    if [[ -f "$ACTIVE" ]]; then echo "stash ACTIVE: $(cat "$ACTIVE") (owner data is moved aside)"; else echo "no stash active"; fi
    running && echo "published Aere is running" || echo "published Aere is not running"
    ;;
  *) die "usage: aere-release-storage.sh stash|wipe|restore|status" ;;
esac
