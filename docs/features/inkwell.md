# Inkwell: the usage meter for agent chats

A small ring in a chat's header (the agent pane's, a project page's, a remote project's, or below a chat's box on iPhone)
shows the account's plan limits as **Concentric Twin Rings** (`RemoteUsageIndicator`, approved `a3` Option A):

- **Dual-window plans (5-hour + weekly):** outer ring = 5-hour window, inner ring = weekly window (softer contrast when
  normal; each ring independently shifts to warm amber at `>= 80%` and Aere red at `>= 95%`). The readout shows the
  5-hour % by default and automatically switches to the weekly % when weekly is `>= 80%` and tighter than 5-hour.
  Accessibility announces both windows (e.g. `"5-hour 28%, weekly 64%"`).
- **Single-window plans (only 5-hour, only weekly, or another single percentage window):** collapses to a single full
  ring (no empty inner ring).
- **No plan limit (API key, local model, or usage unavailable):** falls back to the chat's context window ring and %.

Pressing it opens the Inkwell menu (or sheet on iPhone) with **plan limits** (5-hour bar + reset time, weekly bar +
reset time) first, **Context** cleanly below, **Tokens**, and, for an agent that lists `/context`, a row that runs it.
When no plan limits are present, **Context** stays at the top.

**Tokens** says how many, and unfolds what they went to (Sanskar, 2026-12-27: the row before it, "Details", opened
too but looked like a label; [mockup B](https://claude.ai/artifact/5TuTfjLa5Sq56Jq6ya6k62)): one bar with what came from the
cache, what was written to it, the new input, the answer and its thinking; the tokens by model; on a plan, what the chat would
cost at API rates; and for Codex the account's last 14 days. Where the agent reports both, a switch goes between **Last
reply** and **Whole chat**. The bar only shows when the parts add up to the total. The model that did most comes first.
What is open and picked stays that way while the window lives.

With made-up numbers: [the last reply](images/usage-tokens/mac-reply.png) and [the whole chat](images/usage-tokens/mac-whole.png),
[Codex with its days](images/usage-tokens/mac-codex-dark.png) in the dark; on the iPhone [Claude Code](images/usage-tokens/iphone-claude.png)
and [Codex in the dark](images/usage-tokens/iphone-codex-dark.png).

## Rule

Only what the agent itself reports. Aere never estimates a number, never reads an agent's credentials, never calls a
provider itself, and never changes how an agent runs. A part an agent doesn't report is left out (the menu says so for
plan limits). The ring hides until the agent reports something.

## Where each number comes from

| Agent | Context | Plan limits | Money | Tokens |
|---|---|---|---|---|
| Claude Code (`claude-agent-acp`) | ACP `usage_update` `used`/`size` | `quota/status` + `quota/status_update` (agent advertises `quota`) | `usage_update.cost` (Claude Code's `total_cost_usd`). On a plan (`auth/status` kind `account`) it shows only under Tokens as "This chat at API rates" | last reply: `session/prompt` answer `usage` + `_meta.quota.model_usage`; whole chat with its subagents, by model: `usage_update.cumulativeUsage` (adapters after 0.119.2; Aere's copy is 0.120.1) |
| Codex (`codex app-server`) | `thread/tokenUsage/updated` `last.totalTokens` of `modelContextWindow` (Codex's own status-line count) | `account/rateLimits/read` once (ChatGPT sign-in) + `account/rateLimits/updated` (merged, sparse) | not reported | whole chat: `tokenUsage.total`; last reply: what that total gained from the turn's start to its end; days: `account/usage/read` `dailyUsageBuckets` (ChatGPT sign-in, at most every 5 minutes). Codex leaves out the days without use, so `codexDays` puts them back as 0: the bars are the last 14 days of the calendar, up to yesterday while it has said nothing of today. Its price per chat is an estimate of its own, so it is left out |
| OpenCode (`opencode acp`) | `usage_update` at the end of each turn | the Go plan's, from its own local service (see below) | `usage_update.cost` | prompt answer `usage` |
| Antigravity (`agy acp`) | `usage_update` | its own `/usage` (see below) | not reported | prompt answer `usage`, with its cache reads |
| Any other ACP agent | `usage_update` if sent | `quota/status` if advertised | `usage_update.cost` if sent | prompt answer `usage`, `cumulativeUsage` |

Token fields differ between agents (Anthropic counts cached input beside `inputTokens`, ACP and OpenAI inside it, and
OpenCode also counts thinking beside the answer). `Tokens.shape` checks which way the counts add up to the total; "New
input" and the cache share are only worked out when they add up in one of those ways, otherwise the agent's own input
count shows as "Input". A cost or meter with no currency or unit shows as a bare number, never as dollars.

A chat that wakes from rest starts a new agent process whose first reports are partial (an account, a plan), so the
chat keeps showing what it knew (`AgentChatUsage.filled(from:)`) until the new process reports each part again.

## What the agents really send (checked live, 2026-12-16)

- **Claude Code** (`claude-agent-acp` 0.117.1, a Max plan): `usage_update` with `used`, `size` and, at the turn's end,
  `cost`; `quota/status` and `quota/status_update` with the pools `plan`, one per model with its own weekly allowance,
  and `extra_usage`; `auth/status` with `kind` "account"; the prompt answer's `usage` and `_meta.quota.model_usage`. Which
  windows come is up to the account (this one sent weekly limits and no 5-hour one).
- **Claude Code's `size` is the model's whole window** (1M). Its own `/context` measures against the smaller window it
  works in (400k there), so `/context` can say 9% where the ring says 4%. ACP doesn't carry the smaller number, so Aere
  doesn't show it.
- **Antigravity** (`agy acp` 1.5.29): `usage_update` with `used` and `size` only, and the prompt answer's `usage`
  (thinking counted inside the answer). No `quota`, no `auth.status`, no cost, no `/context`.
  From 1.5.31 its own `/usage` command gives the plan limits (Gemini and Claude/GPT groups, weekly and 5-hour). Aere runs
  it in one hidden side session per chat (PRs 203, 205). For an older agy, which has no `/usage` (Aere's own copy was
  pinned at 1.5.29 until 2026-12-19), the menu says the version is too old and offers "Update Antigravity". That runs
  agy's own `agy update`, or re-downloads Aere's pinned copy (now 1.5.32). The open chats go on with it by themselves
  (`agent-chats-and-folders.md`, "A new version of its agent"); the updater's "please restart agy" isn't shown.
- **OpenCode's Go plan** (2026-12-29; asked 2.5.1, 2.6.7 and 2.7.0 on Linux with a made-up account and a stand-in for OpenCode's website, not yet a real Go plan).
  ACP doesn't carry it, but `GET /api/experimental/usage/limits` of OpenCode's own local service gives the 5-hour, weekly and monthly window:
  `percent`, `limited`, `resetsAt`. `OpenCodeGoLook` starts `opencode serve`, asks and ends it, at most every three minutes for all chats together:
  when a chat begins, after each reply, and at once after a sign-in or sign-out in Aere or a reply that failed (the limit may be used up). One that
  didn't answer is left alone for a minute.
  - **Only of the OpenCode account it is signed in to.** Go used with a key gets `null`, also from OpenCode itself: the menu says "Sign in to OpenCode to see
    its limits." and the phone "Sign in on your Mac". A key that is only in the environment may be for other models: then only a chat on Go says it.
  - A chat shows them only while it is on a Go model: they don't count for the others (`hasNoPools`, so that a woken chat drops them too). The phone shows
    them for OpenCode as a whole.
  - Its `cost` is every token at the model's list price, also on Go, where nobody pays that. So on a Go model it is "This chat at API rates" under Tokens,
    not "Spent", as on the other agents' plans. It is one sum for the chat: after a change to a model that is paid per use it still holds what Go did.
  - `budgets` (what a company lets a member spend) aren't shown.
- A turn without the model (Claude Code's `/context`) answers with all zeros: the last real reply stays under Tokens.
- A chat reopened from an earlier one may have no context count until its next message; the ring says "Usage" until then. Its
  tokens: Codex says the whole chat's at once, Claude Code's come back with its next answer.

Checked again with real chats on 2026-12-27:

- **Claude Code** (`claude-agent-acp` 0.120.1): the whole chat's tokens and models add up; the context agrees with `/context` (38.2k). The
  title of a chat is written by a small model of its own, which is why two are listed after one message.
- **Codex** (0.179.0, ChatGPT Plus): the last reply and the whole chat are what its own record of the chat says; 5-hour and
  weekly limit, credits, and the days.
- **OpenCode** (2.6.6, a free model): answer and thinking, $0.00, no plan limits. Only the last reply.
- **Antigravity** (1.6.1): new input, answer and thinking, plan limits. Only the last reply.
- Not checked: GitHub Copilot (no account on this Mac).

## On the iPhone

Aere Agents shows the same numbers (Sanskar, 2026-12-25; [mockup](https://claude.ai/artifact/ARq2N1J89e7yoDSDV8gfWT)):

- **A ring below a chat's box**, at the end of the line with the Mac and the folder. It opens a card: how full this chat is, what it cost, its agent's limits,
  the same **Tokens** row as on the Mac (2026-12-27), and the way to all agents. On a small iPhone the card scrolls to Tokens as it unfolds, and
  what doesn't fit side by side in large letters stands below each other. Where the names need the room the percentage goes and the ring stays.
- **Usage** in the sidebar: every agent of a Mac with its plan and limits. With several Macs one is picked at the top.
- **A small ring on an agent** in the card that picks one, once 80% of any of its limits is used.

With the app's pretend Mac: [the card](images/iphone-agents-usage/card.png) and [in the dark](images/iphone-agents-usage/card-dark.png), [the page](images/iphone-agents-usage/page.png), [the ring on an agent](images/iphone-agents-usage/picker.png),
[the largest text on an iPhone SE](images/iphone-agents-usage/largest-text.png); an iPhone Duo [closed](images/iphone-agents-usage/duo-closed.png), [open](images/iphone-agents-usage/duo-open.png) and
[as the left of two apps](images/iphone-agents-usage/duo-split-left.png).

An agent that says nothing has "Not reported". A limit whose reset time has passed shows its name and an empty bar without a number: what was used
before says nothing about now, and Aere doesn't guess. While the Mac is away the last known limits stay, paler.

How it gets there:

- `RemoteEvent.usage` (`RemoteUsage`), only to phones, only when it changed: how full a chat is that the phone looks at (in whole percents) with its tokens and price, and
  for each agent the names of its limits, how much is used, when they reset, and the plan's name. Never the account: only what
  Claude Code (on a plan) and Antigravity say is a plan's name, another agent's label may be a person's, so it stays on the Mac. `RemoteProjects.saysUsage` says that a Mac can do it (betas up to 51 can't).
- `RemoteHostUsage` keeps what any chat on this Mac heard last, by agent. A chat that only repeats its older numbers changes nothing.
- While the page or the card is open the phone asks (`RemoteRequest.usage`, again every five minutes). An agent nobody heard from for five minutes
  (Antigravity 15, since it keeps a file of every session) is started once out of sight, says its limits, and is closed. No message goes to a model.
  They all start in one shared folder (`AgentChatFolders.unseen`), since Claude Code keeps a folder for every folder it was started in.
  One that is signed out isn't started (the phone says to sign in on the Mac, and its old numbers go). OpenCode gets no chat, whose saved keys would ask for Touch ID on the Mac: only its local service is asked, without them.

## In a narrow header

In a tab a long title is cut; the state and the ring stay whole. Beside a page the ring is on the second line, after the folder
and the state, and drops its words when those need the room (`AgentPaneView.layOutTwoLineHeader`).
The menu is as tall as its rows need, up to the pane's height.

## Code

- `Aere AgentKit/AgentChatUsage.swift`: `AgentChatUsage` and the parsing of every message above.
- `ACPClient` / `CodexAppServerClient`: yield `.usage` whenever a part changes.
- `Aere Browser/Agents/Pane/UI/AgentPaneInkwell.swift`: the ring (`AgentInkwellButton`) and the menu's rows (`AgentInkwell.items`).
- `AgentUsageDetails.swift`: what is under Tokens, drawn by hand; `InkTween` moves it.
- `AgentPaneMenu`'s `.meter` and `.fold` rows; `AgentPaneController` "usage" menu.
- For the iPhone: `Aere AgentKit/Remote/RemoteUsage.swift` (what travels, and the words both use), `RemoteHostUsage`, `PhoneUsage.swift`, `phone/Aere Agents/Screens/Usage.swift`.
- Tests: `AgentPaneUnitTests+Inkwell.swift` (fake agent: `inkwell` prompts, `--usage`), `testThePhoneHearsEachAgentsUsage`, `testUsageIsAskedForWhileItIsOnScreen`, `testHowLimitsAreNamed`, `testAPressOnTokensUnfoldsWhatTheyWentTo`, `testTheDaysOfTheAccountStandUnderTheTokens`, `testCodexDays`, `testTokensInWords`, `testWhereTheTokensStandInTheBar`.
