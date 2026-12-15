#!/bin/zsh
# Fails if the test targets hold more fixed sleeps than tools/test-sleep-budget.txt allows.
#
#   tools/check-test-sleeps.sh             # check (prints the count and the 15 files that sleep longest)
#   tools/check-test-sleeps.sh --update    # lower the budget to the current count (never raises it)
#   tools/check-test-sleeps.sh --against=<ref>   # also pass over the budget when this branch added none since it left
#                                          # <ref> (tools/e2e.sh --premerge: someone else's sleeps don't block you)
#
# (Test speed, step D 2026-12-14) The app-hosted E2E target spent ~11 minutes of every full run in fixed
# `Task.sleep`s. Most "let it settle" sleeps wait for something a test can name and wait for (`waitUntil { … }`,
# the awaiters in Harness/Awaiters.swift), and a "make sure nothing happens" sleep needs only the app's own
# constant + at most 0.5 s. This ratchet keeps the count from growing again: remove sleeps, then run --update.
# Counted: `Task.sleep`, `usleep(` and `Thread.sleep` in "Aere BrowserE2ETests" (and "Aere BrowserUnitTests"
# when it exists). Seconds are summed from literal durations only (.milliseconds(N), .seconds(N),
# nanoseconds: N, usleep(N), Thread.sleep(forTimeInterval: N)); a computed duration counts as one sleep of 0 s.
# See docs/features/test-sleeps.md.
# Written for zsh (${0:A:h:h}, print -r): re-run under zsh when started as `bash tools/check-test-sleeps.sh` or `sh …`.
if [ -z "${ZSH_VERSION:-}" ]; then
  command -v zsh >/dev/null 2>&1 || { echo "error: check-test-sleeps.sh needs zsh" >&2; exit 1; }
  exec zsh "$0" "$@"
fi
set -euo pipefail

ROOT="${0:A:h:h}"
BUDGET_FILE="$ROOT/tools/test-sleep-budget.txt"
UPDATE=0
AGAINST=""
case "${1:-}" in
  "") ;;
  --update) UPDATE=1 ;;
  --against=?*) AGAINST="${1#--against=}" ;;
  *) echo "usage: check-test-sleeps.sh [--update | --against=<ref>]" >&2; exit 64 ;;
esac

# sleeps_in <root>: one line per file with sleeps: "<count>\t<seconds>\t<path relative to the root>"
sleeps_in() {
local root="$1" d
local -a dirs
for d in "Aere BrowserE2ETests" "Aere BrowserUnitTests"; do
  [[ -d "$root/$d" ]] && dirs+=("$root/$d")
done
(( ${#dirs} )) || { echo "error: no test folders under $root" >&2; return 1; }
find "${dirs[@]}" -type f -name '*.swift' -print0 | ROOT="$root" perl -0 -ne '
  chomp; my $file = $_; local $/ = "\n"; open(my $fh, "<", $file) or die "cannot read $file\n";
  my ($n, $s) = (0, 0);
  while (my $line = <$fh>) {
    next if $line =~ m{^\s*//};
    while ($line =~ /(Task\.sleep|usleep\(|Thread\.sleep)(.{0,80})/g) {
      my ($kind, $rest) = ($1, $2); $n++;
      $rest =~ s/_//g;
      if ($kind eq "usleep(") { $s += $1 / 1e6 if $rest =~ /^\s*(\d+(?:\.\d+)?)\s*\)/; }
      elsif ($kind eq "Thread.sleep") { $s += $1 if $rest =~ /^\(forTimeInterval:\s*(\d+(?:\.\d+)?)\s*\)/; }
      elsif ($rest =~ /^\(for:\s*\.milliseconds\((\d+(?:\.\d+)?)\)/) { $s += $1 / 1e3; }
      elsif ($rest =~ /^\(for:\s*\.seconds\((\d+(?:\.\d+)?)\)/) { $s += $1; }
      elsif ($rest =~ /^\(nanoseconds:\s*(\d+(?:\.\d+)?)\s*\)/) { $s += $1 / 1e9; }
      elsif ($rest =~ /^\(nanoseconds:\s*(\d+(?:\.\d+)?)\s*\*\s*(\d+(?:\.\d+)?)\s*\)/) { $s += $1 * $2 / 1e9; }
    }
  }
  close($fh);
  (my $rel = $file) =~ s{^\Q$ENV{ROOT}\E/}{};
  printf("%d\t%.2f\t%s\n", $n, $s, $rel) if $n;
'
}
report="$(sleeps_in "$ROOT")"

count=0; seconds=0
while IFS=$'\t' read -r n s _; do
  [[ -n "$n" ]] || continue
  (( count += n )); (( seconds += s ))
done <<< "$report"

echo "==> $count fixed sleeps in the test targets (~$(printf '%.0f' $seconds) s of literal sleep time)"
echo "    Top 15 files by summed sleep time:"
print -r -- "$report" | sort -t $'\t' -k2,2 -g -r | head -15 | while IFS=$'\t' read -r n s f; do
  printf '    %7.2f s  %3d  %s\n' "$s" "$n" "$f"
done

[[ -f "$BUDGET_FILE" ]] || { echo "error: $BUDGET_FILE is missing" >&2; exit 1; }
budget="$(tr -dc '0-9' < "$BUDGET_FILE")"
[[ -n "$budget" ]] || { echo "error: $BUDGET_FILE holds no number" >&2; exit 1; }

if (( UPDATE )); then
  if (( count < budget )); then
    print -r -- "$count" > "$BUDGET_FILE"
    echo "==> Budget lowered from $budget to $count"
  else
    echo "==> Budget stays at $budget (the count, $count, is not lower; --update never raises it)"
  fi
  exit 0
fi

if (( count > budget )) && [[ -n "$AGAINST" ]]; then
  base="$(git -C "$ROOT" merge-base "$AGAINST" HEAD)" || { echo "error: no merge base with $AGAINST (fetch it first)" >&2; exit 1; }
  old="$(mktemp -d)"
  trap 'rm -rf "$old"' EXIT
  git -C "$ROOT" archive "$base" -- "Aere BrowserE2ETests" "Aere BrowserUnitTests" | tar -x -C "$old"
  before="$(sleeps_in "$old" | awk -F '\t' '{ n += $1 } END { print n + 0 }')"
  if (( count <= before )); then
    echo "==> Over the budget of $budget, but this branch adds none ($before before it, $count now)"
    exit 0
  fi
  echo "error: this branch adds $(( count - before )) fixed sleep(s)" >&2
fi
if (( count > budget )); then
  echo "error: $count fixed sleeps, budget $budget (tools/test-sleep-budget.txt). Don't add fixed sleeps: wait for the" >&2
  echo "       condition the next assertion checks (waitUntil { … }, Harness/Awaiters.swift); a negative wait is the" >&2
  echo "       app's own constant + at most 0.5 s. See docs/development.md." >&2
  exit 1
fi
echo "==> Within the budget ($count of $budget)"
