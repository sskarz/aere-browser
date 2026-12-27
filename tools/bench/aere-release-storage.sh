#!/bin/zsh
# Lets a benchmark run the PUBLISHED Aere (e.g. /Applications/Aere Browser.app) from an empty profile, like every other
# browser, without losing the owner's own data. The published app has no storage switch, so its data is moved aside:
#
#   tools/bench/aere-release-storage.sh stash     # moves the owner's Aere data to ~/aere-bench-stash/<time>/files
#   tools/bench/aere-release-storage.sh wipe      # (between runs) deletes what a benchmark run left; refuses unless a
#                                                 # COMPLETE stash is active, so the owner's data can never be the target
#   tools/bench/aere-release-storage.sh restore   # moves the benchmark's leftovers to <stash>/leftovers/ and the
#                                                 # owner's data back; deletes nothing
#   tools/bench/aere-release-storage.sh status
#
# Every command but status refuses while the published Aere is running. Preferences go through `defaults
# export/import` (cfprefsd caches the plist). Keychain items (saved passwords, agent keys) are never touched.
# restore is safe to run again after a failure: it only moves, never deletes, and never moves onto an existing path.
set -uo pipefail
ID="com.sanskarthapa.Aere-Browser"
L="$HOME/Library"
STASH_ROOT="$HOME/aere-bench-stash"
ACTIVE="$STASH_ROOT/ACTIVE"          # holds the path of the stash in use (written BEFORE anything moves)
# The app group container comes first: most of the data is in it, and an Aere that finds it uses it. macOS lets another program
# move it only with Full Disk Access; without that `stash` stops before anything has moved.
PATHS=("$L/Group Containers/UK7W47N4TX.$ID"
       "$L/Application Support/Aere Browser" "$L/WebKit/$ID" "$L/Caches/$ID" "$L/HTTPStorages/$ID"
       "$L/HTTPStorages/$ID.binarycookies" "$L/Saved Application State/$ID.savedState" "$L/Cookies/$ID.binarycookies")

running() {
  # the published app's executable, wherever it was started from (a Dev build has another name). ps's output is
  # captured first: `ps | grep -q` under pipefail can fail with SIGPIPE and read as "not running".
  local out
  out="$(ps -axo comm=)" || return 0      # cannot tell: treat as running
  grep -Eq '/Aere Browser\.app/Contents/MacOS/Aere Browser$' <<<"$out"
}

die() { echo "error: $*" >&2; exit 1; }

cmd="${1:-status}"
if [[ "$cmd" != status ]] && running; then die "the published Aere is running; quit it first"; fi

case "$cmd" in
  stash)
    [[ -e "$ACTIVE" ]] && die "a stash is already active: $(cat "$ACTIVE") (run restore first)"
    dest="$STASH_ROOT/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$dest/files" || die "cannot create $dest"
    print -r -- "$dest" > "$ACTIVE" || die "cannot write $ACTIVE"
    defaults export "$ID" "$dest/defaults.plist" 2>/dev/null || echo "(no preferences to export)"
    for p in "${PATHS[@]}"; do
      [[ -e "$p" || -L "$p" ]] || continue
      rel="${p#$L/}"
      mkdir -p "$dest/files/${rel:h}"
      [[ ! -e "$dest/files/$rel" ]] || die "$dest/files/$rel already exists; stash stopped (restore puts back what moved)"
      mv "$p" "$dest/files/$rel" || die "could not move $p; stash stopped (run restore to put back what moved)"
      echo "stashed $rel"
    done
    defaults delete "$ID" >/dev/null 2>&1 || true
    touch "$dest/COMPLETE"
    echo "stash active: $dest"
    ;;
  wipe)
    [[ -f "$ACTIVE" ]] || die "no active stash: run stash first (the owner's data is never wiped)"
    dest="$(cat "$ACTIVE")"
    [[ -f "$dest/COMPLETE" ]] || die "the stash at $dest is not complete: run restore, then stash again"
    for p in "${PATHS[@]}"; do
      rm -rf "$p"
      [[ ! -e "$p" && ! -L "$p" ]] || die "could not wipe $p (the terminal needs Full Disk Access)"
    done
    defaults delete "$ID" >/dev/null 2>&1 || true
    echo "wiped benchmark data of $ID"
    ;;
  restore)
    [[ -f "$ACTIVE" ]] || die "no active stash"
    dest="$(cat "$ACTIVE")"
    [[ -d "$dest/files" ]] || die "stash folder $dest is missing"
    left="$dest/leftovers/$(date +%Y%m%d-%H%M%S)"
    # The benchmark's copies are set aside first, also where the owner had nothing: their Aere would take one for theirs. (After a
    # stash that stopped halfway, or a restore that did, what is there may be the owner's own.)
    if [[ -f "$dest/COMPLETE" ]]; then
      for p in "${PATHS[@]}"; do
        rel="${p#$L/}"
        [[ -e "$p" || -L "$p" ]] || continue
        mkdir -p "$left/${rel:h}"
        mv "$p" "$left/$rel" || die "could not move the benchmark's $rel aside; run restore again"
      done
    fi
    rm -f "$dest/COMPLETE"     # from here on the stash is partly back: never wipe against it again
    for p in "${PATHS[@]}"; do
      rel="${p#$L/}"
      [[ -e "$dest/files/$rel" || -L "$dest/files/$rel" ]] || continue     # nothing of the owner's to put back
      if [[ -e "$p" || -L "$p" ]]; then                                      # made since: set it aside
        mkdir -p "$left/${rel:h}"
        mv "$p" "$left/$rel" || die "could not move the benchmark's $rel aside; nothing else changed for it"
      fi
      [[ ! -e "$p" ]] || die "$p came back before it could be restored (is something running?); run restore again"
      mkdir -p "${p:h}"
      mv "$dest/files/$rel" "$p" || die "could not move back $rel (it is still in $dest/files)"
      echo "restored $rel"
    done
    defaults delete "$ID" >/dev/null 2>&1 || true
    [[ -f "$dest/defaults.plist" ]] && defaults import "$ID" "$dest/defaults.plist"
    rm -f "$ACTIVE"
    echo "owner data restored. The benchmark's own leftovers (if any) are in $dest/leftovers; delete $dest when done."
    ;;
  status)
    if [[ -f "$ACTIVE" ]]; then
      dest="$(cat "$ACTIVE")"
      echo "stash ACTIVE: $dest ($([[ -f "$dest/COMPLETE" ]] && echo complete || echo INCOMPLETE)); owner data is moved aside"
    else
      echo "no stash active"
    fi
    if running; then echo "published Aere is running"; else echo "published Aere is not running"; fi
    ;;
  *) die "usage: aere-release-storage.sh stash|wipe|restore|status" ;;
esac
