#!/bin/zsh
# Fails if any Mach-O file inside the given app has code-coverage instrumentation (an __llvm_prf_cnts section).
#
#   tools/check-no-coverage.sh "<path>/Aere Browser.app"
#
# (Real-input play-test 2026-12-13) Release builds came out instrumented: Xcode turns coverage on for scheme builds,
# so the app, the `aere` helper and AereAgentKit all carried it. An instrumented program writes `default.profraw`
# into its working folder when it exits, and the helper runs in the agent's folder, so every agent chat left that
# file in the person's project (and Aere then saw "changes that aren't committed" in a copy the agent never touched).
# The project turns coverage off for Release (ENABLE_CODE_COVERAGE[config=Release] = NO) and the build scripts pass
# ENABLE_CODE_COVERAGE=NO; this check makes sure nothing slipped through.
set -euo pipefail

APP="${1:?usage: check-no-coverage.sh <app bundle>}"
[[ -d "$APP" ]] || { echo "error: $APP is not a folder" >&2; exit 64; }

found=()
while IFS= read -r -d '' file; do
  [[ "$(file -b "$file")" == *Mach-O* ]] || continue
  # grep reads it all (no -q): an early exit would SIGPIPE otool and pipefail would hide the match.
  if otool -l "$file" 2>/dev/null | grep '__llvm_prf_cnts' >/dev/null; then found+=("${file#$APP/}"); fi
done < <(find "$APP" -type f -print0)

if (( ${#found} )); then
  echo "error: code-coverage instrumentation in the built app (it would write default.profraw where it runs):" >&2
  print -rl -- "${found[@]}" | sed 's/^/  /' >&2
  exit 1
fi
echo "==> No code-coverage instrumentation in $(basename "$APP")"
