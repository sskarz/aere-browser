# Agent sign-in without Terminal (2026-12-16)

Settings ▸ AI Agents ▸ "Sign in…" used to write `Sign in to <Agent>.command` and open it in Terminal. To a person that
looked like something running behind their back. Now it opens a **sign-in sheet** on the Settings window. The sheet uses
each agent's OWN sign-in, unmodified, out of sight:

| Agent | How the sheet signs it in | Where the agent keeps it |
|---|---|---|
| Antigravity (`agy`) | ACP `initialize` lists `oauth-personal` "Continue with Google": `authenticate`; agy opens its own page, then Google's | agy's own files |
| Claude Code (`claude-agent-acp`) | ACP lists `claude-ai-login` / `console-login` as `type: "terminal"` (only when the client says `auth.terminal: true`): Aere runs the adapter with those args hidden; it prints the address, opens the browser and takes a pasted code on stdin | Claude Code's own Keychain item / config |
| GitHub Copilot (`copilot --acp`) | ACP lists `copilot-login` with `_meta["terminal-auth"] {command, args: ["login"]}`: `copilot login` hidden (browser flow) | Keychain (`copilot-cli`) |
| Codex | `codex app-server` `account/login/start {type: chatgpt}` (as the "ChatGPT plan" line) | `~/.codex` |
| OpenCode | `opencode serve --hostname 127.0.0.1 --port 0` with a random `OPENCODE_SERVER_PASSWORD`; `/api/integration/{id}/connect/oauth` per provider | OpenCode's own files |

Stages (the sheet's accessibility value): `asking` → `choose` (one button per way the agent offers; the agent's own
API-key methods left out; "Use an API key" is Aere's, and last: [your own API keys](own-api-keys.md)) → `waiting` ("Finish in your browser", the one-time code when the program
printed one, "Open the sign-in page", a box for a code the page gives) → `done` (the account from ACP `auth/status`) or
`failed` (the agent's own words + Try again). Cancel / Esc ends what the sheet started (the agent, its login program,
OpenCode's server). Only a finished sign-in clears the row's "Signed out".

## Rules

- Aere never reads, copies or stores an agent's sign-in. It reads only the address, the code and the exit status of a
  login program, and the output is never logged.
- A terminal method's `env` is never applied. An older `_meta["terminal-auth"]` command must be an absolute path to a program.
- OpenCode: only `/api/integration…` routes on 127.0.0.1, `GET /api/model` ([what pays](what-pays.md)) and `DELETE /api/credential/{id}` to sign one account out
  (`mayAsk`; never reading `/api/credential`, which lists secrets); ids are checked segment by segment. The API is marked experimental in OpenCode 2.5.1; an OpenCode without it gets "Update OpenCode".
- Antigravity terms §6: third-party UI over ACP with the unmodified agy and its own Google sign-in is allowed; token
  reuse is not. Google's "Make sure that you downloaded this app from Google" page is Google's usual check for agy.

## What the real agents do (checked 2026-12-16 on the Mac mini)

- agy 1.5.29 also lists `agent-platform` (Gemini Enterprise). It opens no page and fails without a Google Cloud project, so
  it is a button only when `GOOGLE_CLOUD_PROJECT` is set. agy has no `auth.status`, so "You're signed in" names no account.
- claude-agent-acp 0.117.1 starts a chat while signed out and answers "Authentication required" only to the first message.
  The pane then says the same as for a failed start, with the Settings link; the row stays "Signed out" until a message is
  answered or the sheet finishes (`AgentPaneSignInMemory.messageNeedsSignIn`).
- Both login programs work over pipes, without a terminal.
- Copilot CLI 1.0.125 says it is signed out when a chat starts. Its one method is `copilot-login`, with an absolute path in
  `_meta["terminal-auth"]`. `copilot login` opens github.com's authorize page and returns to 127.0.0.1; it showed no code.
- Codex CLI 0.177.3 also says so when a chat starts; "Sign in with ChatGPT" opens auth.openai.com.
- OpenCode 2.5.1 chats without an account, so its ready row always has "Add account…". Its provider list is
  empty for about 0.3 s after the server listens and can still grow after that: Aere waits until it settles. GitHub
  Copilot's form requires an Enterprise address only when Enterprise is picked (`when`): Aere leaves such fields out.
- A chat that finds an agent signed out updates its row in a Settings window that is already open.

## Code and tests

- `Aere AgentKit/AgentSignIn.swift` (`AgentACPSignIn`, `AgentLoginCommand`), `Aere AgentKit/OpenCodeSignIn.swift`.
- `Aere Browser/Agents/Settings/AgentSignInSheet.swift` (controller + view), `AgentPaneLaunching.signInRoute`.
- Fake: `Aere BrowserE2ETests/Features/AgentPane/AgentSignInFakeAgent.py` (ACP methods, a login program, an OpenCode server).
- Unit: `AgentSignInUnitTests`. E2E: `AgentSettingsE2ETests+SignIn.swift`.
- Real sign-ins in play-tests: Debug builds honour `AERE_PLAYTEST_AGENT_HOME=/tmp/...` (HOME, `CLAUDE_CONFIG_DIR`,
  `CODEX_HOME` and XDG folders for the agent), so a play-test can sign out and in without touching the Mac's own accounts.
  Copilot keeps its token in the login Keychain, which a different HOME doesn't separate.

## Pictures

From the E2E tests (fake agent): choosing a way in light and dark, waiting with a one-time code, signed in.

![Choose, light](media/agent-sign-in/choose-light.jpg) ![Choose, dark](media/agent-sign-in/choose-dark.jpg)
![Waiting with a code](media/agent-sign-in/waiting-with-code.jpg) ![Signed in](media/agent-sign-in/done.jpg)

From the play-test with the real agents on 2026-12-16: Antigravity signed in, and Claude Code waiting for the code from claude.ai.

![Antigravity signed in](media/agent-sign-in/real-antigravity-done.jpg) ![Claude Code waiting](media/agent-sign-in/real-claude-code-waiting.jpg)

## OpenCode's accounts (2026-12-27)

- **Order.** OpenCode's own account (id `opencode`) comes first and is the only button that can be the black one that Return
  presses; then OpenAI, GitHub Copilot, Google's plan and xAI, then the rest by name (`OpenCodeIntegration.isBefore`). When
  its own is missing or signed in already, no button looks picked. The list was by name before, so DigitalOcean looked like
  the answer. The phone's list has the same order.
- **What the row shows.** Every account, a line each with Sign Out…. OpenCode can hold several, also of one provider. Whose
  it is comes from its `label` ("default" means it doesn't know: "Signed in"); `needs_auth` reads "Sign-in ended".
- **When it is asked.** Settings comes to the front (at most every 5 s), a sign-in finishes, an account is signed out, or
  "Check again". So a sign-in in a terminal shows by itself. Each ask runs OpenCode's local service for about 1.7 s.
- **Tried with the real OpenCode** 2.5.1 and 2.6.7 on Linux with made-up sign-ins: the order, the accounts, signing one of
  several out. An OpenCode that is already running (a chat's) sees the change at once.
- **The other rows.** Codex's row says "Signed out" when its own line does. Claude Code's and Codex's "Signed out" goes
  away when it was signed in somewhere else, if the agent itself said "signed out" since (`AgentPaneSignInMemory.heard`; it is
  asked when the chat fails and when Settings comes to the front). A sign-in that the service refuses still looks like one to
  the agent, so then it takes the row's "Sign in…" or a chat that works. Antigravity and Copilot can't be asked outside a chat, so theirs
  goes away with a sign-in from Aere or the next chat that starts.
