#!/bin/sh
# AI guard (M16): Aere's AI is ON-DEVICE ONLY. This fails (exit 1) when anything under "Aere Browser/" names Apple's
# server-side model, the `fm` command-line tool, a model provider, or the open `LanguageModel` protocol that routes a
# session to some other model. Nothing is allow-listed: not code, not comments, not Info.plist.
#
#   tools/ai-guard.sh [folder]      default folder: "Aere Browser" next to this script's parent
#
# Run by: the app target's "AI guard" build phase, tools/e2e.sh and tools/make-aere-browser-dmg.sh. The E2E suite also
# checks the built binary for the server-model symbol (AIGuardBinaryE2ETests).
set -eu

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="${1:-$root/Aere Browser}"
[ -d "$dir" ] || { echo "ai-guard: no such folder: $dir" >&2; exit 64; }

# case-insensitive: the server model's type name, "private cloud compute" in any spelling, the fm tool, a model-provider
# flag. Case-sensitive, whole word: the bare `LanguageModel` protocol and `LanguageModelExecutor`.
pattern_ci='private[ _-]?cloud[ _-]?compute|/usr/bin/fm([^A-Za-z0-9_]|$)|model-provider|model_provider'
pattern_cs='(^|[^A-Za-z0-9_])LanguageModel([^A-Za-z0-9_]|$)|LanguageModelExecutor'

found=0
if grep -rIniE --exclude-dir=.git "$pattern_ci" "$dir"; then found=1; fi
if grep -rInE --exclude-dir=.git "$pattern_cs" "$dir"; then found=1; fi
if [ "$found" -ne 0 ]; then
  echo "ai-guard: FAILED. Aere's AI is on-device only (SystemLanguageModel); the lines above must go." >&2
  exit 1
fi
echo "ai-guard: ok (no server-model, fm or model-provider references under $dir)"
