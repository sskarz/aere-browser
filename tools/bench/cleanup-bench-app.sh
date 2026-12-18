#!/bin/zsh
# Removes what a benchmark run of the ".bench" Aere build leaves on this Mac (its bundle id and storage folder
# are only ever used by benchmarks). Refuses while it is running.
set -uo pipefail
ID="com.sanskarthapa.Aere-Browser.dev.bench"
# "[a]ere-bench": the pattern must not match grep's own command line (it did whenever any other "Aere Browser Dev"
# was running, e.g. a test host, so the cleanup refused for no reason; lesson #273).
# The bench app is started with --skip-onboarding (browserbench.py, bench.py); a test host never is (the
# force-quit test's second copy is, and is told apart by --ui-testing-storage-id), wherever the
# app sits (browserbench's copy lives in /tmp/aere-bench-apps, which the first pattern didn't match; #775).
# ps's output is captured first: `ps | grep -q` under pipefail can fail with SIGPIPE and read as "not running".
procs="$(ps -axo command)" || { echo "error: cannot list processes" >&2; exit 1; }
procs="$(grep -v -- "--ui-testing-storage-id=" <<<"$procs")"
if grep -Eq "^[^ ]*[a]ere-bench/.*Aere Browser Dev.app/Contents/MacOS/|^[^ ]*Aere Browser De[v].app/Contents/MacOS/.*--skip-onboarding" <<<"$procs"; then
  echo "error: the bench app is running" >&2; exit 1
fi
rm -rf "$HOME/Library/Application Support/Aere Browser Dev bench" \
       "$HOME/Library/WebKit/$ID" "$HOME/Library/Caches/$ID" "$HOME/Library/HTTPStorages/$ID" \
       "$HOME/Library/Saved Application State/$ID.savedState" "$HOME/Library/Preferences/$ID.plist"
defaults delete "$ID" >/dev/null 2>&1 || true
echo "removed bench app data for $ID"
