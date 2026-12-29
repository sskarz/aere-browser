# An API key of your own, for every agent that takes one (2026-12-29)

Sanskar, 2026-12-29: "some people may use the other harnesses with api keys, make sure we're handling this correctly (also ensure this is on the desktop side as well)."
Claude Code, Codex and Antigravity can be signed in with a key instead of an account, on the Mac and from the iPhone. OpenCode has always had its keys, one for each service.

## What the person sees

- **On the Mac**: Settings ▸ AI Agents, the agent's own row and its sign-in sheet have "Use an API key" as the last way. It says who charges, and what becomes of the sign-in there is. All keys stand under "Your own keys", the agents' own ones marked with their agent.
- **On the iPhone**: Settings ▸ a Mac ▸ an agent ▸ Account (`AgentSettingsScreen`, `KeySheet`). The key goes to that Mac once and isn't kept on the phone; Face ID is asked for unless it is turned off.
- A key is tried with its service before it is saved. Refused: it isn't saved. If the service can't be reached the person may save it all the same.
- Chats that run go on as they began. New ones, and those that are started again, use the key.

## How each agent takes it

Tried with the real programs on Linux and made-up keys, 2026-12-29. Aere changes no settings file of theirs and adds no launch flag.

| Agent | How | Who keeps it | The account it had |
|---|---|---|---|
| Codex 0.180.0 | app-server `account/login/start` `{type: "apiKey"}`, as `codex login --with-api-key` does ([docs](https://learn.chatgpt.com/docs/auth.md)) | Codex, where it keeps its sign-in | is signed out: Codex has one or the other |
| Claude Code, adapter 0.120.1 | `ANTHROPIC_API_KEY` in its environment, which it takes before its own sign-in ([docs](https://code.claude.com/docs/en/authentication.md)) | this Mac's Keychain, by Aere | stays, and pays again once the key is removed |
| Antigravity 1.5.32 | its ACP sign-in `gemini-api-key`, with the key in `_meta.apiKey`; good for as long as that program runs ([docs](https://antigravity.google/docs/gemini-api/)) | this Mac's Keychain, by Aere | see "Not tried" |
| OpenCode | the variables of its services (`AgentOpenCodeEnvironment`) | this Mac's Keychain, for each profile | its own accounts stay |

- None of them checks a key when it gets it: that is why Aere does (`AgentServiceCheck`).
- `GEMINI_API_KEY` alone does nothing in Antigravity: it also wants `modelProvider` in its settings, which Aere never edits. With a key it offers Gemini models only.
- Codex ignores `OPENAI_API_KEY` in its environment.
- Claude Code: a key or token in the person's own shell wins over the one in Settings, as in Terminal (`AgentOwnKey.isDecided`).

## Rules

- **One key for each agent on a Mac**, not for each profile, as with its account (`AgentAccountCatalog.thisMac`). OpenCode's belong to a profile.
- **Read without Touch ID.** It is the agent's sign-in, and a chat may start while nobody is there: from the phone, or by a project. OpenCode's keys keep their question.
- **Signing in with the account again removes the key** (`forgetOwnKey`): the person said who is to pay.
- **A key only goes in.** No page, phone or log gets it back: a phone sees `sk-ant-…4f2a`, of Codex only that there is one. `RemoteKeyChange` hides it in its own description.
- **The tag on the model says it** ([what pays](what-pays.md)): "API key", with "Saved in Aere", or "Saved in Codex".
- A phone adds, changes and removes keys, and still can't sign an agent out of its account in any other way ([signing in from it](agent-sign-in-from-iphone.md)).

## Not tried

- A real key with any of the three, and what Antigravity's Google sign-in does after a chat with a key.
- GitHub Copilot, which has no such way in Aere.

Tests: `AgentOwnKeyUnitTests`, `AgentSettingsE2ETests+OwnKeys`, `PhoneDemoTests`, `PhoneLinkTests`. Code: `AgentOwnKey`, `RemoteHostKeys`.
