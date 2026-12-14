#!/bin/sh
# AI guard (M16): Aere's AI is ON-DEVICE ONLY. This fails (exit 1) when anything under "Aere Browser/" names Apple's
# server-side model, the `fm` command-line tool, a model provider, or the open `LanguageModel` protocol that routes a
# session to some other model. Nothing is allow-listed: not code, not comments, not Info.plist.
#
#   tools/ai-guard.sh [folder]      default folder: "Aere Browser" next to this script's parent
#
# (M18) Second rule: on-device AI and cloud agents stay apart. Nothing under "<folder>/Features/AI/" may
#   - `import AereAgentKit` (the framework that talks to model providers and agent programs), or
#   - name a type, function or constant declared under "<folder>/Agents/" (the names are read from the declarations
#     there: `class|struct|enum|protocol|actor|typealias|func|let|var` at the start of a line, plus any `extension Foo`
#     target; only identifiers beginning with "Agent" or "Agents" are checked, so common words never match).
# "Aere AgentKit/" is NOT scanned (provider names belong there); "Aere Browser/Agents/" is scanned by the first rule
# like the rest of the app, so agent code in the app names no provider either.
#
# Run by: the app target's "AI guard" build phase, tools/e2e.sh, tools/unit.sh and tools/make-aere-browser-dmg.sh. The E2E suite also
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

# (M18) Features/AI must not reach the agents.
ai_dir="$dir/Features/AI"
agents_dir="$dir/Agents"
if [ -d "$ai_dir" ]; then
  if grep -rInE --exclude-dir=.git '^[[:space:]]*(@testable[[:space:]]+)?import[[:space:]]+AereAgentKit([^A-Za-z0-9_]|$)' "$ai_dir"; then
    echo "ai-guard: FAILED. Features/AI is on-device only and must not import AereAgentKit (M18)." >&2
    exit 1
  fi
  if [ -d "$agents_dir" ]; then
    names="$(grep -rhoE --include='*.swift' \
        '^[[:space:]]*((public|internal|private|fileprivate|final|nonisolated|static|@MainActor|open)[[:space:]]+)*(class|struct|enum|protocol|actor|typealias|func|let|var|extension)[[:space:]]+Agents?[A-Za-z0-9_]*' \
        "$agents_dir" | grep -oE 'Agents?[A-Za-z0-9_]*$' | sort -u)"
    if [ -n "$names" ]; then
      alternation="$(printf '%s\n' "$names" | paste -sd '|' -)"
      if grep -rInE --exclude-dir=.git "(^|[^A-Za-z0-9_])($alternation)([^A-Za-z0-9_]|$)" "$ai_dir"; then
        echo "ai-guard: FAILED. Features/AI must not use agent types from Agents/ (M18: on-device AI and cloud agents stay apart)." >&2
        exit 1
      fi
    fi
  fi
fi
echo "ai-guard: ok (no server-model, fm or model-provider references under $dir; Features/AI uses no agent code)"
