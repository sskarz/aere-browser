# Inkwell: the usage meter for agent chats

A small ring in a chat's header (the agent pane's, or a project page's) shows how full the chat's context is ("42%").
Pressing it opens the Inkwell menu: the context, the account's plan limits or what the chat cost, and under **Details**
the last reply's tokens (cache reads and writes, new input, the answer and its thinking), the whole chat's tokens when the
agent keeps that total, the tokens by model, and, for an agent that lists `/context`, a row that runs it.

## Rule

Only what the agent itself reports. Aere never estimates a number, never reads an agent's credentials, never calls a
provider itself, and never changes how an agent runs. A part an agent doesn't report is left out (the menu says so for
plan limits). The ring hides until the agent reports something.

## Where each number comes from

| Agent | Context | Plan limits | Money | Details |
|---|---|---|---|---|
| Claude Code (`claude-agent-acp`) | ACP `usage_update` `used`/`size` | `quota/status` + `quota/status_update` (agent advertises `quota`) | `usage_update.cost` (Claude Code's `total_cost_usd`). On a plan (`auth/status` kind `account`) it shows only under Details as "Price at API rates" | `session/prompt` answer `usage` + `_meta.quota.model_usage`; `/context` |
| Codex (`codex app-server`) | `thread/tokenUsage/updated` `last.totalTokens` of `modelContextWindow` (Codex's own status-line count) | `account/rateLimits/read` once (ChatGPT sign-in) + `account/rateLimits/updated` (merged, sparse) | not reported | `tokenUsage.total` as the whole chat |
| OpenCode (`opencode acp`) | `usage_update` at the end of each turn | not reported | `usage_update.cost` | prompt answer `usage` |
| Antigravity (`agy acp`) | `usage_update` | not reported over ACP | not reported | whatever it sends |
| Any other ACP agent | `usage_update` if sent | `quota/status` if advertised | `usage_update.cost` if sent | prompt answer `usage`, `cumulativeUsage` |

Token fields differ between agents (Anthropic counts cached input beside `inputTokens`, ACP and OpenAI inside it, and
OpenCode also counts thinking beside the answer). `Tokens.shape` checks which way the counts add up to the total; "New
input" and the cache share are only worked out when they add up in one of those ways, otherwise the agent's own input
count shows as "Input". A cost or meter with no currency or unit shows as a bare number, never as dollars.

A chat that wakes from rest starts a new agent process whose first reports are partial (an account, a plan), so the
chat keeps showing what it knew (`AgentChatUsage.filled(from:)`) until the new process reports each part again.

## Code

- `Aere AgentKit/AgentChatUsage.swift`: `AgentChatUsage` and the parsing of every message above.
- `ACPClient` / `CodexAppServerClient`: yield `.usage` whenever a part changes.
- `Aere Browser/Agents/Pane/UI/AgentPaneInkwell.swift`: the ring (`AgentInkwellButton`) and the menu's rows (`AgentInkwell.items`).
- `AgentPaneMenu`'s `.meter` rows; `AgentPaneController` "usage" menu.
- Tests: `AgentPaneUnitTests+Inkwell.swift` (fake agent: `inkwell` prompts, `--usage`).
