# What pays for a model (2026-12-27)

Sanskar: "i can't tell when opencode in aere agents is using my api key or my opencode go sub, same goes with all the other harness and providers." In
a narrow box a model's name lost its provider ("OpenCode Go / GLM 5.3" was "GLM 5.3"), and nothing else said whose money it was.

Now a small tag stands on the model: in the message box and the model menu on the Mac, in the new chat's box, its list and a running chat's bottom line
on the iPhone. Picked from two mockups (the other had it beside the usage ring).

## The tag

`AgentPay` (kind, name, source), told apart by shape as well as words:

| Kind | Looks | Words |
|---|---|---|
| plan | an outline | "Go plan", "Max plan", "Plus plan", "AI Pro" |
| key | filled, with a key | "API key", "Token" |
| balance | a dashed outline | "Balance", "Account", "AWS Bedrock" |
| free | words alone | "Free", "Local" |

- Where a key comes from is in the menu's heading and the tooltip: "From your shell", "Saved in Aere", "Saved in OpenCode", "Saved in Codex". Never any part of the key.
- The tag is always whole; the model's name gives way.
- The menu lists models under who they come from (`AgentChatConfigOption.grouped`), each heading with its tag. Free models of somebody who charges say so themselves.
- Not known: no tag. Never a guess.

## Where it comes from

It belongs to each model choice (`Choice.pay`), so it travels with the agent's settings to the box, the menu and the iPhone (`RemoteOption.Choice.pay`).

| Agent | Asked | Notes |
|---|---|---|
| Claude Code | ACP `auth/status` | A key beats the subscription, from the shell or the person's own in Aere (`docs/features/own-api-keys.md`). The adapter (0.120.1) calls `ANTHROPIC_AUTH_TOKEN` a "Claude subscription": with that variable set and "OAuth token" as the detail it is a token |
| Codex | `account/read`, again at `account/updated` | A key in the environment is ignored by `app-server`. No tag with another `modelProvider`: Codex doesn't say who pays there |
| Antigravity | the tier in its session answer | With the person's own key from Aere: "API key" |
| OpenCode | `/api/integration` and `/api/model` of its own local service (`OpenCodePayLook`) | By provider: the start of the model's id. The first of a provider's `connections` is the one it uses |
| Copilot | nothing says it | no tag |

`OpenCodePayLook` starts `opencode serve` with what the chat was started with, asks twice and ends it. One look serves every chat that begins within ten
minutes; it looks again after a sign-in or a sign-out in Aere, and when a chat lists models of a provider it hadn't.

What paid last time is kept while Aere runs (`AgentPaneOptionsMemory.paying`), so that a new chat's tag doesn't come late. It is forgotten when somebody signs
in or out of OpenCode in Aere, when an own key is added or removed, and when a chat that had a tag hears that nobody knows any more.

OpenCode's own models cost something or nothing by the price in `/api/model`: without one there is no tag. Settings' local model is "Local", or "API key" where it
was saved with one: that may be anybody's server.

## Not known

- Over its limit the Go plan can go on from the balance, if the person turned that on at OpenCode. OpenCode doesn't say that per reply: the tag stays "Go plan".
- A sign-out in Terminal while a chat is open is seen with the next look.

Tests: `AgentPayUnitTests`.
