# M18 Phase 5: the Agent pane

The pane-ui stream adds its own sections to this file. This section is the launch side.

## Launch side (acp-client)

Code: `Aere AgentKit/` (`AgentChatProcess`, `AgentRPCChannel`, `ACPClient`, `CodexAppServerClient`, `AgentChatFileSandbox`), `Aere Browser/Agents/Pane/Launch/` (`AgentPaneLauncher`, `AgentPaneDeferredClient`), `Aere Browser/Agents/Bridge/Consent/AgentPaneKeys.swift`, small edits to `AgentMCPServer`, `AgentBridgeServer`, `AgentBridgeFeature`. Both clients implement the committed `AgentChatClient` contract; no contract changed.

### Protocols

- **ACP** (protocol 1, JSON-RPC 2.0 over stdio): `initialize` (client capabilities, no terminal), `session/new` (cwd + the MCP server), `session/prompt` (text blocks, `resource` blocks when the agent says `embeddedContext`, else a text block with a header), `session/update` (message / thought chunks, tool calls merged by id, plan), `session/request_permission` (answered `selected` / `cancelled`), `session/cancel`, `fs/read_text_file` / `fs/write_text_file`. `auth_required` (-32000) maps to `notSignedIn`; an agent that exits at once with a "not logged in" line on stderr does too.
- **codex app-server** (JSONL, no `jsonrpc` member): `initialize` + `initialized`, `account/read` (no account = `notSignedIn`), `thread/start` (`cwd`, a chosen `model`, and a per-thread `config.mcp_servers.aere`; since 2026-12-11 no approval policy, sandbox or ephemeral flag: Codex follows the person's own config), `turn/start`, `turn/interrupt`, `item/*` notifications, command / file / elicitation approvals as permission requests (accept, accept for session, decline), unknown requests answered with a denial. `item/completed` of a command can come late (after the next step, or after the turn) or not at all, so while commands stand open `CodexAppServerClient` asks `thread/backgroundTerminals/list` which of them still run (first after 1.5 s, then less and less often) and ends those that were missing twice. That method needs `experimentalApi` in `initialize`; with it, what Codex sends the model stays the same (compared on 0.180.0). A Codex that can't answer is left as it was.

### Process rules

`posix_spawn` in its own process group; stdout split into lines (8 MiB cap: an oversize line is skipped and reported as one failure); stderr kept in a 16 KiB ring; `close()` = SIGTERM to the group, SIGKILL after 2 s, idempotent, `.exited` delivered once; deinit kills the group. A malformed line is one `.failed` event, never a crash. Updates and answers share one ordered stream, so a turn's last chunk is handled before its end.

### Launch commands

| Agent | Command | Credentials |
|---|---|---|
| Claude Code | `claude-agent-acp` | the user's own Claude login; no key is passed |
| Codex | `codex-acp`, else `codex app-server` | the user's own Codex login |
| Antigravity (replaced Gemini CLI, beta 21) | `agy acp` | its own Google sign-in (`agy login`); no key |
| Copilot | `copilot --acp --stdio` | its own CLI sign-in |

(Beta 21, owner: "1:1 parity" with the harness in a terminal) Every agent gets the person's whole login environment, read once with the detection from `$SHELL -l -i -c` (falling back to `-l -c`, then to the app's own environment with the login PATH), minus the shell's PWD / OLDPWD / SHLVL / `_`. Before beta 21 it was built from nothing (HOME, PATH, TERM, LANG, USER, LOGNAME, TMPDIR, SHELL). Only a key Aere delivers (`AgentChatLaunch.deliveredKeyVariable`) may be used for an ACP `authenticate`; a key in the person's own environment is left to the agent. The working folder is the picked project folder, else an empty folder of the chat's own (0700, `AgentChatFolders`), kept until the chat is deleted. Detection (`AgentDetector`) runs the first time `choices()` is asked and is cached; nothing runs before.

### Claude Code's chat adapter (one-press setup, beta 19)

Settings ▸ AI Agents "Connected" means the agent can use Aere (its MCP config points at Aere's helper). The pane also
needs `claude-agent-acp` for Claude Code, which most people don't have. With `claude` on the PATH and no adapter, the
Claude Code choice has `needsSetup`: its button stays pressable, the line under it says "Press to finish setting up", and
one press runs `AgentPaneLaunching.setUp(.claude)` and then starts the chat. `AgentAdapterInstaller` installs a pinned
`@agentclientprotocol/claude-agent-acp` with `npm install --prefix <Application Support>/<storage folder>/Agent Adapters/Claude Code/…
--ignore-scripts` (a new folder that gets the version's name once it is whole) on the login-shell PATH (never global, never sudo); it needs Node.js 22+, and says so in one sentence
when it's missing or old. The launcher uses an adapter on the PATH first, else Aere's copy. Settings' Claude Code row reads
the same choices: "✓ Connected · chat needs setup" with a Set up button, and Connect on Claude Code does the setup in the
same press. Tests: `AgentPaneUnitTests+Setup.swift` (unit tier: the Claude choice's setup offer, the installer's Node
and npm handling), `AgentPaneE2ETests+Setup.swift` (a signed-out agent points to Settings; onboarding sets up only
agents already here), `AgentSettingsE2ETests+ChatSetup.swift`.

### Capabilities

File access (`fs/*`) is offered only when a project folder is picked, and is confined to it (real path, symlinks resolved, root-prefix check, 2 MB, regular files). Without a folder the capability is absent and an agent that asks anyway is refused. Terminal is always off (open item: a terminal capability needs its own consent design).

### Per-chat MCP keys

`AgentPaneLauncher.mcpServer(for:)` issues a key (`AgentPaneKeys`, `aere_` + base64url, only the SHA-256 kept, memory only) and hands the agent the built `aere` helper with `AERE_CLIENT_TOKEN`, `AERE_SOCKET` (this app's socket) and `AERE_HELPER_NO_LAUNCH=1`. A hello carrying a live pane key attaches the connection to the chat's already open `AgentSession`: no consent card, the session's grants, safety and audit apply (audit rows carry the chat's session id). Closing the connection does not close the session. Revoking a key (chat closed) ends its connections; a revoked or ended key is refused ("This chat has ended.", shown by the helper's fallback server), a pane key in `cli` mode is refused, a made-up key is an ordinary unverified client with the consent card. For codex the key travels in `thread/start`'s config over the pipe, so it is not in argv or `ps`.

### Fake agent and tests

`Aere BrowserE2ETests/Features/AgentPane/AgentPaneFakeACPAgent.py` (python3 stdlib, `--acp` / `--codex`) is a real child process with prompt keywords (stream, think, tool, plan, permission, cancel, caps, fsread / fswrite, echo, bigline, malformed, exit, `mcp:<tool>`, which starts the MCP server it was given and calls the tool). Tests in `AgentPaneE2ETests+Protocol*.swift` (31 in the class including pane-ui's): ACP (streaming order, thoughts, tools, plan, permissions, cancel, file confinement incl. symlinks, malformed / oversize lines, exit mid-turn, sign-in mapping, embedded vs text context, process gone after close / deinit / SIGTERM-ignoring agent), codex (same plus approvals, interrupt, failed turn, thread config and argv), launcher (no detection before choices, commands, key only in env, temp folder removed), keys (end to end through the fake agent and the real helper, no consent card, audit, grant card for the chat's session, survives connection close, revoke, ended, cli refused, bogus key).

Run: `tools/e2e.sh --slot 1 --wait -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests"`.

### Real codex

Opt-in `testRealCodexAppServerSmoke` (`TEST_RUNNER_AERE_REAL_AGENTS=1`, read-only, empty temp folder, gpt-6-luna, no `CODEX_HOME`). Result 2026-12-11: `PANE-REAL codex Codex 0.167.0 first=6000ms reply1="ready" second=6468ms toolCalls=1 mcpCalls=1 permissions=0 auditedTabs=true`: the nested `config.mcp_servers` works, the MCP `tabs` call reached Aere under the chat's session, and codex asked for no approval.

### Untested / open

- claude-agent-acp, codex-acp, gemini and copilot are untested against the real programs (not installed here / no key).
- Claude Code gets no Anthropic API key (its own login only); delivering one is not wired.
- Anthropic's position on ACP use with a subscription was in flux in June 2026: the owner checks before shipping.
- Terminal capability off; images in prompts not sent.

### Lessons (#1711 up)

- #1724 `Process` is the wrong tool for an agent that must die with its chat: use `posix_spawn` with its own group, kill the group, and reap in deinit or the child stays a zombie.
- #1711 Responses and notifications must go through one ordered stream; resolving an answer from the reader thread let a turn end before its last chunk.
- #1712 A nested per-thread `config` in `thread/start` carries the MCP server and its key over the pipe: nothing in argv, nothing written to `~/.codex`.
- #1713 In mcp mode the helper does not exit on a refusal: its fallback server answers every request with the reason as a JSON-RPC error, so tests read the error, not an exit code.

### QA round (acp-client, hostile agent; lessons #1714 up)

`AgentPaneHostileAgent.py` (next to the fake agent; ACP and codex) is a real child process that floods updates mixed with stray responses and unsupported requests, sends hostile `fs/*` paths and huge numbers, requests permissions in storms, closes its stdout but stays alive, writes a 20 MiB line with no newline, binary / NUL / 200,000-deep JSON, starts grandchildren and exits first, never answers `initialize`, answers it with a string, and answers `turn/start` late. Tests: `AgentPaneUnitTests+QA.swift` in the unit tier (the clients) and `+ProtocolQAKeys.swift` (secrets and keys). Bugs found, each with a regression test (checked by putting the bug back and watching the test fail):

- #1714 stdout closed, program alive: the dispatch read source fired again and again (0.63 CPU-seconds per 0.6 s in the test host) and the chat waited for an answer forever. Now the source is cancelled at EOF (its descriptor is never read again: a closed number can be reused by another file), and a program that stays alive without a voice for 1 s is killed, so the turn throws `.closed` and the events end. stderr EOF cancels its source too.
- #1715 `fs/read_text_file` with `line: Int.min` or `limit: Int.max` (valid JSON from a hostile agent) trapped on `line - 1` / `start + limit` and crashed the whole app (`Crash: Aere Browser Dev` in the test). Both are clamped.
- #1716 Permission requests were unbounded (one card each). At most 16 wait for the person (`ACPClient` / `CodexAppServerClient.maxPendingPermissions`); more are answered "cancelled" / "cancel" at once.
- #1717 `start()` after `close()` spawned a program nobody would close (only deinit killed it). A closed client throws `.closed`.
- #1718 A failed `start()` (initialize timeout or non-object answer, codex not signed in) left the program running until the client was released. The clients close themselves.
- #1719 codex: a cancel that came before `turn/start` was answered did nothing (no turn id yet) and the turn ran to the end. The interrupt is sent as soon as the id arrives.
- #1720 Agents switched off mid-chat left chat keys live and the agent programs running (only the socket and sessions went). `AgentBridgeFeature.stop()` now revokes every chat key (`AgentPaneKeys.revokeAll`) and closes every client the launcher handed out (`AgentPaneLauncher.closeAllClients`, weak references; the pane owns the clients).
- #1721 `AgentPaneDeferredClient.close()` while its launch was still being resolved (a Keychain read) let the program start afterwards. `start()` checks again and throws `.closed`.
- #1722 `AgentChatLaunch` printed its environment (a delivered Gemini key) in any `print` / failed assertion: it now prints variable names only. The revoked-key list is 2,000 long (was 200), so a stale helper keeps getting "this chat has ended" instead of an ordinary consent card.
- #1723 (hardening, no bug shown) a write to a dangling symlink inside the project folder is refused; Foundation's atomic write replaces the link and doesn't write through it, as the test shows.

Verified, no bug: floods of 5,000 updates keep order; stray responses, unknown requests / notifications / updates are quiet or answered -32601; absolute / `..` / symlinked-folder / NUL / 1 MB / fifo / folder paths refused, writes outside refused, 3 MB writes refused; an endless line is one report and the stream recovers; binary and deep JSON are failures, not crashes; a grandchild dies with the group on close and when its agent exits first; close during `initialize`, two closes at once, prompt / newSession / respond / cancel after close, 100 concurrent cancels, an overlapping prompt; the key reaches the child only in its environment (`ps` of the agent and of the `aere` helper show no key; the app's own `OPENAI_API_KEY` / `ANTHROPIC_API_KEY` never reach the agent); a Connect key is no chat key and the other way round; two helpers with one key both end on revoke and a replay is refused with no card; a closed chat's pending grant card call ends.

Not tested: real claude-agent-acp / codex-acp / gemini / copilot; a child that calls `setsid` leaves the group and survives (can't be fixed from outside); DNS-level or kernel-level limits of a 1 MB path beyond the 255-byte component error.

## Pane side

(M18 Phase 5, stream pane-ui, 2026-12-11.) What the person sees and touches: the docked pane, its chat, context chips, permission card, Watch mode and the monitor's Expand. The launch side (the real `AgentPaneLaunching` / `AgentChatClient` / session keys and the fake ACP agent process) is the acp-client stream's; the pane only talks to the contracts in `Aere AgentKit/AgentChatContracts.swift` and `Aere Browser/Agents/Pane/AgentPaneContracts.swift` through `AgentPaneServices.launcher` / `.keys`.

### Files

| File | What |
|---|---|
| `Agents/Pane/UI/AgentPaneController.swift` | One per browser window (`BrowserWindowController.agentPaneController`): open / close / toggle, the chat, chips, sending, Esc, external-session rows, Watch. `AgentPaneFeature` (install, Expand routing, `resetForTests`). |
| `Agents/Pane/UI/AgentPaneView.swift` | The pane (`aere.agentPane`): header, Chat / Watch tabs, agent chooser, transcript, plan, permission card, chips, composer, Send / Stop, the Watch host (`watchPane`, a `TabPaneView`). |
| `Agents/Pane/UI/AgentPaneChat.swift` | One chat = one pane session + one agent client: start, send, cancel, permission answers, streamed events gathered per frame, close. |
| `Agents/Pane/UI/AgentPaneTranscript.swift` | Transcript rows (user, reply, notice, condensed activity), plan checklist. |
| `Agents/Pane/UI/AgentPaneContext.swift` | Context chips: what is gathered, what is refused, audit row, history switch per agent. |
| `Agents/Pane/UI/AgentPanePermissionCard.swift` | The agent's permission question as a guarded card. |
| `Agents/Pane/UI/AgentPaneApprovalPlan.swift` | The plan on that card, and the words about it. |
| `Agents/Pane/UI/AgentPaneQuestionCard.swift`, `AgentQuestionParts.swift`, `AgentPaneAnswersRow.swift` | The agent's own question in the message box's place, its rows, and "You answered" afterwards (`coordinator-inbox.md` §4). |
| `Agents/Pane/UI/AgentPaneDivider.swift` | `AgentPaneWidth` (default 360, 280–720 pt), `aere.agentPane.width`, the divider. |
| `Agents/Settings/AgentsPaneSection.swift` | Settings ▸ Agents ▸ "Agent pane". |
| `BrowserShell/BrowserRootView.swift` | Room for the pane beside the card, its display-link motion. |
| `BrowserShell/WebViewHostContainerView.swift` | `TabPaneView` (Watch-mode lending removed 2026-12-13). |
| `BrowserShell/BrowserWindowController.swift`, `BrowserWindow.swift` | `toggleAgentPane()`, `openAgentPane(animated:)`, `agentPaneAvailability`, Esc, window close; interim ⇧⌘A. |
| `Agents/Monitor/AgentMonitorController.swift` | Expand opens the pane. |

### Layout

- The pane is docked on the side away from the sidebar: right of the page card, left of it when the sidebar is on the right (`BrowserRootView.isAgentPaneOnLeft`). It has the card's height and sits `BrowserRootView.outerEdge` (8 pt) from it. The card's frame is the docked / collapsed frame minus `agentPaneReservation = (width + 8) × shownFraction`, so the collapsed sidebar, the floating sidebar, Split View, the Space push and the page-fit rule (#380, #430: frames computed from locals) all work unchanged with the pane open.
- Width: `AgentPaneWidth.clamp` keeps the page at least `SidebarWidth.minimumPageWidth` (300 pt). One width for every window, saved under `aere.agentPane.width` (removed at the default). The divider `aere.agentPane.divider` (10 pt, centred in the gap, splitter role, resize cursor) drags it; a double click resets it. Hidden while the pane moves.
- Opening / closing slides on a display link over `AereMotion.Timing.sidebarCollapse` (0.19 s, `fastStart`), started in the same turn as the key press; instant under the XCTest host unless `BrowserRootView.sidebarAnimationOverride` is set. Hooks: `holdsAgentPaneClock`, `advanceAgentPane(toFraction:)`, `landAgentPaneMotion()`, counters `agentPaneMotionsStarted/Finished`. A second toggle mid-flight lands the first; a window going away lands it.

> **Superseded in part (Agents redesign PR 2, 2026-12-14).** The pane has no chooser screen any more: it opens on
> the new chat box with an agent chip in the composer. See [agents-redesign.md](agents-redesign.md#pr-2-agent-chip).

### Opening it

- ⇧⌘A in any browser window (until the Lead lands the rebindable `BrowserShortcut.toggleAgentPane`, a fixed fallback in `BrowserWindow.performKeyEquivalent`), and, with that change, View ▸ Agent Pane and the Command Bar's "Agent Pane" (`AppCommand.agentPane`).
- Private windows refuse it (`refusedOpens`, page notice "The Agent pane isn't available in private windows."; `agentPaneAvailability` disabled).
- With Agents off it opens showing `aere.agentPane.unavailable` ("Agents are switched off…") and starts nothing; turning Agents on while it is open shows the chooser.

### Chat

- The chooser (`aere.agentPane.chooser`) lists `launcher.choices()`: `aere.agentPane.agent.<kind>` with value `available` / `unavailable`, and the reason under an unavailable one (`aere.agentPane.agentReason.<kind>`). Nothing runs until the pane is open AND an agent is picked.
- Picking starts a chat: `AgentSessionManager.openSession(AgentIdentity(kind: .pane, clientID: "pane.<kind>"))` → `launcher.makeClient` → `start()` → `newSession(mcpServer(for: session))`, so the agent drives Aere only through its own session (grants, hard blocks, audit and marking as for any agent).
- Composer `aere.agentPane.composer`: Return sends, ⇧Return / ⌥Return add a line. (2026-12-22) In a list the new line starts the next item, as in Google Docs (`ListContinuation`): `1.` `1)` `a.` `A.` `i.` `I.` and the bullets `-` `*` `•`. Items after it are renumbered (also when an item is taken out again), an empty item ends the list (or goes back up to the list around it), ⌘Z takes it back in one step, and text between ``` fences is left alone. A letter or roman number counts only as the first (`a.`, `i.`) or right after the one before it, so "J. Smith" stays text. While a turn runs Send becomes Stop (`aere.agentPane.stop`); Esc stops it when the focus is in the pane or the permission card is up.
- What is typed and not sent stays with the chat it was typed for (2026-12-22, `AgentPaneDrafts`): through the Tabs side and back, the pane's ×, another chat, another Space, and closing and reopening the chat. The new chat box's words and files wait for the window's next one (a project's new thread has its own place), and a project's coordinator has one place whichever chat it is now. ⌘Z never brings one chat's words into another's box (the composer has its own undo stack). Kept in memory only: unsent words go when Aere quits.
- Streaming: chunks are appended to the last entry and drawn once per frame (`AgentPaneChat.flushDelay` = 1/60 s); only changed rows re-measure. Thoughts and tool calls of a turn fold into one activity line, "Used N tools · thought S s" (`aere.agentPane.activity.<id>`, value `collapsed` / `expanded`); a click shows each tool's title, input and output (`aere.agentPane.activityDetails.<id>`). The plan is a checklist (`aere.agentPane.plan`, value `done/total`).
- Ending: New Chat (`aere.agentPane.newChat`), the pane's × (`aere.agentPane.close`), closing the window, or Agents off → `client.close()`, `keys.revokeKey(session)`, `closeSession(session)`. An agent that exits on its own writes a notice ("… exit N"), ends its session and leaves the chat `failed`.
- Status: the pane's own accessibility value ("ready", "working · 1:24", "resting"…). *(2026-12-25: no longer written beside the title.)*

### Context chips

`aere.agentPane.chip.<kind>`, value `on` / `off`, hint `aere.agentPane.chipHint` ("Sends this tab's title + address").

| Chip | Default | Sends | Never |
|---|---|---|---|
| This tab (`page`) | on, stays on | title + address (http(s) only; user, password and fragment removed) | — |
| Page text (`pageText`) | off, one message | visible page text (`extractAIPageText`, ≤ 40,000 characters) | form values (not page text) |
| Selection (`selection`) | off, one message | selected text (aere world, ≤ 8,000) | a selection while the focus is in an input / textarea / select / contenteditable |
| All tabs (`tabs`) | off, one message | titles + addresses of the Space's tabs (≤ 50; query removed) | — |
| History (`history`) | hidden unless Settings allows it for this agent | ≤ 25 recent titles + addresses | — |

Private windows are never context (the pane is refused there). Passwords, addresses, cookies and typed form values are never read. Each send writes one audit row (`.read`, action `pane context: pageText(1234 B), tabs(456 B)`, the origin, decision `sent`): kinds, host and byte counts, never the text.

### Permission card

`aere.agentPane.permissionCard`, one button per option `aere.agentPane.permission.<kind>` (e.g. `allow_once`, `reject_once`). Guarded like `AgentGrantCardView`: never first responder, no Return / Esc default, presses in the first 0.5 s after it appears or moves are ignored (`answerGuardDelay`, `ignoredEarlyPresses`). Esc cancels the turn and answers the question `.cancelled`.

**A plan to approve (2026-12-24).** All of a plan can be read, drawn like an answer, before it is approved. How each agent presents one,
checked live over the protocol with the versions named:

| Agent | Where the plan is | How it is approved | What Aere does |
|---|---|---|---|
| Claude Code (`claude-agent-acp` 0.117.1) | In its question: a `switch_mode` call, `rawInput.plan` | `session/request_permission`: manually approve edits, auto mode, bypass permissions, keep planning | `AgentChatToolCall.plan` (at most 200,000 characters, apart from the 4 KB `detail`). The card shows it in `AgentPaneApprovalPlanView`, which scrolls; the card ends at the top of the chat and the answers always show |
| Codex | An item of its own, `plan`, only in its experimental Plan mode, which Aere doesn't offer (read from the 0.180.0 schema; a plan made in Terminal, opened in Aere, checked live) | No request: the person writes back | Part of the answer, in a turn and when a chat from Terminal is opened |
| Antigravity (`agy` 1.6.1) | A file of its own (`implementation_plan.md`, a write with `ArtifactMetadata.RequestFeedback`); the answer only links to it | No request: the person writes back | The file's text is part of the answer (`ACPClient.showWrittenPlan`). When it changes the file later (`edit_file`), the new text is in the call's diff and stands at the end of the answer |
| OpenCode (2.6.6) | The answer | No request: the person writes back | Nothing to do |

- A plan that the person sends back ("No, keep planning") isn't shown as a failed step, though the agent reports it as one.
- What such a call sends besides its plan stands above it on the card. The step in the chat ("Plan: Add hello.txt") has the plan until
  Aere quits, like every step's details.
- A beta 46 to 48 on another Mac gets the plan in the call's input, as before. A plan that such an Aere cut can't be answered from here.
- A thread's plan is approved in the thread. The coordinator chat's card names it and has one button, "Read the plan": its "Allow once"
  would pick one of the agent's ways to go on without showing which.
- Nothing of a plan stays out of sight (`AgentPaneMarkdownParser.parse`, `showsAll`): a link's target stands behind its words, HTML and
  link definitions stand there as typed, and code wraps and has its whole height. A plan above 200,000 characters can only be refused.
- The iPhone draws it too (`PhoneAsk.Part.plan`), with every character that wouldn't show written out, and gives the agent's own words
  on its buttons: only "manually approve edits" and "keep planning", the rest is for the Mac. A Linux machine sends plans the same way.

### Watch mode

> **Removed (2026-12-13):** Watch mode was replaced by agent tabs in the sidebar (PR 39). The lending code below (`TabPaneView.borrow`, `returnBorrowed`, `releaseLens`) was deleted as unused; this section is history.

- The Watch tab (`aere.agentPane.watchTab`, titled with the agent tab's page title, kept current by an observation) shows the chat's agent tab, or the tab an Expand / Take over asked for. The pane's `watchPane` borrows the tab's LIVE `WKWebView` (`TabPaneView.borrow`): no reload, no resize from a snapshot, no transform. While lent, the source pane skips it in `syncContent`, so the agent window showing the tab again doesn't pull it back, and its marking slot moves to the pane (ring, chip, Take over / Stop draw on the Watch tab).
- Watching counts as "in front" for watch-mode sites (`AgentWatchMode.isInFront`: the pane's window is a user window on screen). `AgentInputHosting` only moves a web view that has no window, so it leaves the watched one alone.
- The monitor's lens and the pane never both hold it: the pane calls `AgentMonitorController.releaseLens(tabID:)` first, and the lens refuses views in a visible user window.
- The Chat tab, closing the pane, a closed tab or the end of the session give it back (`returnBorrowed`): the source pane shows it again with the same page.

### Monitor Expand and other agents

- The monitor's Expand (and Take over) now opens the pane in the person's front window (the chat's own window when the session is the pane's) on the session's tab (`AgentPaneFeature.handleExpand`, tried first by `AgentMonitorController.bringAgentTabInFront`; under tests only with `AgentPaneFeature.routesExpandUnderTests`). Aere is activated only outside tests.
- Sessions of other agents (MCP / command line) show in the Chat tab as condensed rows `aere.agentPane.external.<n>` ("Claude Code · Reading the page"; a click expands the last steps) with Watch / Take over / Stop (`aere.agentPane.external.watch|takeOver|stop.<n>`).

### Settings ▸ Agents ▸ Agent pane

`aere.settings.agents.pane`: the toggle's key (`aere.settings.agents.paneShortcut`), "Let <Agent> see my history when I ask" per agent (`aere.settings.agents.paneHistory.<kind>`, key `aere.agentPane.history.<kind>`, off), and a note on what is sent (`aere.settings.agents.paneNote`).

### Tests

`Aere BrowserE2ETests/Features/AgentPane/AgentPaneE2ETests+PaneShell.swift`, `+PaneChat.swift`, `+PaneWatch.swift`, `+PaneLooks.swift`; helpers in `Features/AgentPane/AgentPaneUISupport.swift` (an in-process `FakePaneChatClient` / `FakePaneLauncher` / `FakePaneKeys` in `AgentPaneServices`; the tag in a message scripts the fake: `[slow]`, `[tools]`, `[ask]`, `[exit]`, else an echo of the message and its context). Real events throughout: ⇧⌘A as a key equivalent, real clicks on the chooser / chips / activity rows / permission buttons / tabs, real keys into the composer and into page fields, a real divider drag and double click, a real click on the monitor's Expand.

```
tools/e2e.sh --slot 2 --wait -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests"
```

Result 2026-12-11: 11 tests, 11 pass (in-process fake client). Snapshots `agent-pane-*.png` in `/tmp/aere-e2e-snapshots-slot2/` (Light / Dark review set `agent-pane-review-<light|dark>-<chat|watch>.png`).

**Real process (committed with the merge of `orch/pane`, 36d5c2a):** `AgentPaneE2ETests+PaneProcess.swift` (3 tests) runs the pane on the real `AgentPaneLauncher` and `AgentPaneKeys` with the fake agent script as a real child process over ACP: streaming, a tool line, a plan, the permission card (early press ignored, real click answers), Esc cancelling at the agent and the next turn working, the tab chip's text line, × ending the process (pid gone), the key (`liveKeyCount` 0) and the session; the agent starting the built `aere` helper with the chat's key and navigating through the chat's own session, the grant card answered by a real click on Read, Watch showing that live tab with no reload; the agent exiting with status 3; Agents off starting no process. On a non-committing merge of `orch/pane-acp-client` (2026-12-11): the whole class 45 tests, 44 pass, 1 skipped (acp-client's opt-in real Codex smoke), two runs in a row. After the merge (36d5c2a, slot 2): 45 tests, 44 pass, 1 skipped, 0 data stores left.

**Verified on the real Codex (2026-12-11):** `AgentPaneE2ETests+RealPane.swift` (opt-in) drives the pane like a person (⇧⌘A, a click on Codex, typed questions + Return) with the owner's real `codex app-server`, model gpt-6-luna, an empty temporary working folder, no project folder, no `CODEX_HOME`, nothing written to `~/.codex`; Codex reaches Aere only through the chat's own MCP key. Grant cards are answered by real clicks after their press guard (Read; "Read and act" only on wikipedia.org for its search box). Run:

```
TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 2 --wait --real-sites \
  -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests/testRealPaneCodexFixture" \
  -only-testing:"Aere BrowserE2ETests/AgentPaneE2ETests/testRealPaneCodexRealSites"
```

Results (`grep PANE-REAL-UI` in the slot's e2e log), 2 tests, 2 pass, first run: fixture page secret word: pass, 19.4 s, 3 tool calls, 1 Read grant, answer "PELICAN", the navigation audited under the chat's session, key revoked on close; Wikipedia search box: pass, 25.1 s, 7 tool calls, 1 Read + 1 Read-and-act grant, "WebKit is a browser engine primarily used by Apple's Safari…"; Hacker News top story: pass, 8.2 s, 2 tool calls, the reply equals the page's first `.titleline` link. Codex asked no permission questions of its own (permission card not reached on the real path). Snapshots of the run: `agent-pane-real-codex-<fixture|chat|watch>.png` (Watch shows the live Hacker News tab with the agent chip). Not run with Claude Code through the pane (its ACP adapter isn't installed here). **Open:** Once, before the drain fix settled, a turn right after a cancel showed no reply ("echo"); not seen again in three full runs.

### Lessons

- **#1730 The turn's end overtook its last chunks.** The agent's chunks come on the client's `events` stream (handled by one task) while `prompt()`'s answer returns on another, so the answer could win: the chat went back to `ready` (and wrote "Stopped.") before the final text was drawn. Everything the agent sent before answering is already buffered in the stream, so `AgentPaneChat.drainEvents()` hops the main actor until a hop handles no event (≤ 64 hops) before ending the turn (replaced by #1747).
- **#1731 A test's "send" isn't done at Return.** Sending gathers the chips' context asynchronously first, so a test that waits for `ready` right after Return sees the old `ready`. `paneSend` waits for `sentMessages` to grow.
- **#1732 Keys into a page field are still on their way when the next click lands** (as #126): typing into two page fields and then opening the pane put the tail of the second field's text into the composer. Type one field, wait for its `value`, then click the next.
- **#1733 A lent web view must be skipped by its own pane.** Reparenting the agent tab's web view into the Watch pane is undone the moment the agent window re-shows that tab (`syncContent` re-adds it). `TabPaneView.borrow` records the lender, the lender skips a borrowed tab and rebinds its marking slot, and `returnBorrowed` gives it back explicitly.
- **#1734 Expand must route through the default handler.** Monitor tests reset `expandHandler` to `bringAgentTabInFront`; replacing the handler would have been undone by them, so the pane is tried first inside the default handler.
- **#1735 The Watch tab's title came from the session's change notices, which don't fire for a page title.** It now observes the tab's `TabWebState.title` directly.
- **#1736 The ownership hook reads `Harness/AgentPane` as a folder,** so `Harness/AgentPaneUISupport.swift` was refused; the helpers live in `Features/AgentPane/`.

### QA round (pane-ui; lessons #1737–#1748)

A hostile agent (`AgentPaneHostileAgent.py`, new `ui:` modes: `huge` = 20 MiB of answer in 512 KiB chunks, `chunks:N`, `tools:N` with 3,000-character titles and 20 KiB outputs, `alt:N` = N × (thought + tool, answer), `bidi` = bidi overrides, controls, separators, markdown / HTML-looking text, a ZWJ emoji and a 1 MiB thought) ran as a real child process through the real launcher, key, socket and session. Everything else was driven by real clicks and keys through `window.sendEvent`.

Tests (`AgentPaneE2ETests+PaneQA.swift`, `+PaneQAWatch.swift`, 9):
- `testQAHostileFloodsKeepTheTranscriptBoundedAndResponsive`: the longest main-thread stall was 42–50 ms while 20 MiB streamed in. The answer is cut at 60,000 characters with a note. 5,001 chunks were drawn in 7 flushes. 1,000 tools fold into one row that keeps the newest 200 and says "… 800 earlier tool calls not shown". 800 rows are trimmed to ≤ 501 with one "Earlier lines" note, and the view's rows equal the chat's entries. Bidi / control characters are dropped, while `<script>`, `**bold**` and the emoji stay as plain text. Afterwards the chat still answers, and × ends the process.
- `testQAPermissionStormQueuesEveryQuestionAndGuardsTheSwap`: `storm:20` leaves 16 questions queued (the client refuses 4) with the oldest shown. A real click answers it. A click right after on the card that slid in is ignored. A replaced card's `onAnswer` answers nothing. Esc cancels the rest (the agent reports `cancelled=18 other=2`).
- `testQAChipsNeverLeakAndAHungPageDoesNotLockTheComposer`: `cleaned()` drops credentials, fragments and non-web schemes. A selection in a shadow-root field typed by real keys is not read. A page stuck in an endless script with Page text on: the send goes after the 1 s test deadline without the text, and the composer works again. "All tabs" never lists the agent's own tabs. In a private window ⇧⌘A is refused, no agent starts and `gather` returns nothing.
- `testQAIdleBudgetAndChatsEndWithTheirWindowOrAgentsOff`: a closed pane has no pane view, clock, motion, chat, observers or process. Closing a window mid-turn ends its process, revokes the key and closes the session. Switching Agents off mid-turn (question waiting) does the same, removes the card, and stops the header clock.
- `testQAWatchFromTwoWindowsAlwaysGivesThePageBackHome`, `testQAWatchedTabNavigatesCrashesAndClosesAndAQuestionComesWhileWatching`, `testQAWatchedPageSurvivesLayoutChangesAndTakeOver`: two windows' panes on one agent tab, the borrower's window closing, navigation, a web-process crash and the tab closing while watched, a permission card while watching, animated sidebar collapse / expand, sidebar on the right, tab switches, and the pane's own close / open motion. The web view always goes back to the agent window's pane and is never reloaded (load token and request count unchanged).
- `testQAExternalRowsKeepUniqueIDsAsSessionsComeAndGo`, `testQADividerAndWidthAtTheExtremes`: covers real drags far past both limits, the double-click reset followed by the other window, stored NaN / ∞ / negative / 1e12 / string widths, windows down to 330 × 260 and up to 2400 × 1400, and the collapsed sidebar or sidebar on the right in a small window. No view in the pane ever has a negative or non-finite frame.

Each fix was proven by reverting it: the matching test failed at the expected assertion (#1738, #1739, #1741, #1743, #1744, #1745, #1746, #1747, #1748). #1740 is covered by the floods test but its revert was not run. Reverting #1742 did NOT make the chips test fail: WebKit's `getSelection()` already reports nothing for a selection inside a shadow root, so the shadow-field check passes either way, and the deep `activeElement` walk is defensive only.

- **#1737 The pane's limits are the agent's limits, not the person's.** An agent can send anything at any rate, so every store the pane keeps is capped where it is filled, not where it is drawn. The caps are: an answer 60,000 characters, a thought 20,000, a tool title 300, tool input / output 4,000 each, 200 tools per activity row, 400 rows (trimmed 100 at a time), 50 plan steps and 32 queued questions.
- **#1738 The transcript grew without bound.** 20 MiB of answer went into one `NSTextField`, 10,000 tools into one row, and thousands of rows into the stack. Each cap now says what it dropped: a note at the end of the answer, "… N earlier tool calls not shown" in the activity details, and one "… Earlier lines (N) aren't shown." notice at the top. Trimming rows sends `.reloaded`, so the transcript is rebuilt once and doesn't keep indexes that no longer match. Length is tracked as the text grows (O(1) per chunk), not recounted.
- **#1739 A second permission question replaced the first.** The first was never answered, and the agent waited on it forever (the client allows 16 at once). Questions now queue first in, first out, and the card shows the head. An answer is tied to its request id, so a card replaced under the pointer can't answer the next question. Cancel / Esc / end of turn answer every waiting question "cancelled". Duplicates are ignored, and more than 32 are refused at once.
- **#1740 Bidi overrides and control characters from the agent reached the label.** U+202E could make an answer read backwards next to the person's own text. `AgentPaneChat.displayText` drops Cc / Cf / Zl / Zp scalars except newline, tab and the ZWJ / ZWNJ that emoji and some scripts need. Line and paragraph separators become newlines.
- **#1741 A hung page locked the composer for good.** Reading Page text or the selection called into the page with no timeout, so a page in an endless script never answered and the send never finished (`isSending` stayed true). Both reads now race a deadline (`AgentUserContext.readDeadline`, 3 s, counted in `timedOutReads`), and the message goes without that block.
- **#1742 The field check stopped at a shadow host.** `document.activeElement` stops at the shadow host, so the password / editable check saw a plain element (in practice WebKit's `getSelection()` hides a shadow selection anyway, so nothing was read; defensive). The script now walks `shadowRoot.activeElement` down to the real field.
- **#1743 Two panes watching one tab lost the page's home.** When B borrowed from A, the lending record named A as the source, so B letting go put the web view into A's pane, or into nowhere once A was gone. Now a pane that starts watching makes every other pane stop watching that tab, and `TabPaneView.borrow` keeps the original source when the page is taken from another borrower.
- **#1744 Closing the watched tab left an empty Watch tab and a stale lending record.** The controller now registers `WebKitTab.watchClose` while watching: the close ends Watch, drops the record and refreshes the sessions. The watcher is removed again when Watch ends.
- **#1745 The pane width is one setting, but only the window that changed it followed.** Every open pane now follows `aere.agentPane.width` from the settings observer, except while its own divider is being dragged.
- **#1746 External rows reused ids.** Row ids were `external.<index>` with the index taken from the current count. When a session ended and another came, two rows briefly shared an id and a test (or VoiceOver) pressed the wrong one. The index now only grows, and resets when the pane closes.
- **#1747 A fast agent's turn ended mid-answer (replaces #1730's 64-hop limit).** Each main-actor hop handles about one buffered event, so with a few thousand chunks still queued the turn ended at hop 64 and the rest was drawn under the next message. The real clients put `.turnEnded` into the stream just before `prompt` returns. Once a client has been seen doing that, the turn waits for its marker; otherwise (and after a failure, which sends none) it waits for a quiet hop. Either way it waits at most `drainLimit` (5 s) and stops early if the chat closes.
- **#1748 The header clock kept ticking after Agents was switched off mid-turn.** `refreshAll` returns before `refreshPhase` once agents are off, so the 1 s timer was never stopped. `endChat` now stops it with the chat.

Considered and left: chips read the selected tab even while a Peek is open (the Peek page is not sent, so nothing leaks, but the person may have meant the Peek). In a very small window the pane keeps a sliver while the page keeps its minimum. If the agent window closes while its tab is watched, the web view stays in the Watch pane with no home window until Watch ends; it is then released with the tab.

Untested: a real agent (Claude Code / Codex) flooding the pane; the on-screen look of the cap notes in Dark (Light snapshots only); VoiceOver reading the queued card; real trackpad drags of the divider.

## Finding the pane (2026-12-11)

Owner: "there is no button that is obvious to me on how to spawn the ai agent stuff". Before this the pane opened only from ⇧⌘A, View ▸ Agent Pane and the Command Bar, and with Agents off (the default) it only said to go to Settings.

- **Sidebar footer button** (`aere.agentPaneButton`, `AgentPaneButton`): Cue looking over an edge ([cue-mascot.md](cue-mascot.md)), at the left end of the footer. A click is ⇧⌘A. While the pane is open he is up and red ink runs under him (accessibility value `open` / `closed`); he also shows what the agents do. Hidden in private windows.
- **Hello**: until the pane has been opened once (`aere.agentPane.everOpened` in standard defaults), he comes up, looks left and right, blinks and goes down again, once per launch, 0.9 s after a window shows him. Never under Reduce Motion or the XCTest host.
- **Turn on Agents** (`aere.agentPane.turnOn`): with Agents off the pane's note now names the agents and offers a primary button that flips the same switch as Settings ▸ Agents; the chooser follows.

Tests: `AgentPaneE2ETests+Discovery.swift` (footer button toggles and tracks the pane, room beside Downloads, hidden in private windows; Turn on Agents shows only while off and leads to the chooser).

## Aere sets agents up itself (beta 20, 2026-12-12)

Owner: "if it's not fully set up, just set it up for the user. If they are missing dependencies, just install it for them in a non-harmful way. This should also apply in onboarding." Beta 19 stopped with "Claude Code's chat needs Node.js 22 or newer. Install it from nodejs.org…", and Gemini CLI / GitHub Copilot only said "isn't on this Mac".

- **Private Node.js** (`AgentNodeRuntime`): when the Mac has no Node.js 22+ on the login PATH, Aere downloads Node.js 26.15.0 LTS from nodejs.org/dist into `~/Library/Application Support/<Aere Browser | Aere Browser Dev>/Agent Adapters/Node/`. The archive's SHA-256 must equal the value pinned in the source (copied from the release's SHASUMS256.txt after verifying its PGP signature with the Node.js release keys) before it is unpacked; a mismatch deletes it. Unpacked in a staging folder and moved into place in one rename; older pinned versions are removed. No sudo, nothing in /usr/local, no shell profile or PATH changes for the rest of the Mac. A user's own Node 22+ is used and nothing is downloaded.
- **One-press installs** (`AgentAdapterInstaller.packages`): Claude Code's adapter (`@agentclientprotocol/claude-agent-acp` 0.119.2, whose SDK ships Claude Code itself; it moves on by itself, see below), Gemini CLI (`@google/gemini-cli` 0.73.0), GitHub Copilot (`@github/copilot` 1.0.125) and Codex (`@openai/codex` 0.177.3), each `npm install --prefix <Aere's folder> --ignore-scripts --before=<review day>` at its pinned version (the packages under it no newer than that day; bump `packagesReviewed`, or `AgentAdapterCopies.reviewed` for Claude Code, with a version), with npm's cache in Aere's folder. An agent not on the Mac is offered as "Not on this Mac yet. Press to install it"; the press shows plain progress under the button ("Downloading Node.js, which it runs on… 40%", "Installing Gemini CLI…"), then starts the chat, or says the one thing only the person can give (Gemini's API key). The person's own copy on PATH always wins.
- **Claude Code's copy moves on by itself** (2026-12-25, `AgentAdapterCopies`): the model list a chat shows comes from the Claude Code inside the copy, so a new model needs a newer copy. When an Aere update brings another version, Aere downloads it in the background (~20 s after the start, or when agents are looked for; one look an hour, a day's rest after a failed download; never on a connection that is metered or in Low Data Mode), checks that its Claude Code starts, and only then uses it. Each version has a folder, `Agent Adapters/Claude Code/<version>`. A running chat keeps the copy it started with; new chats and chats that wake take the new one. Older copies are deleted at the next start, before the first chat. A failed download or check leaves the old copy in use and says nothing. A `claude-agent-acp` the person installed is never touched. After the move Aere asks once what Claude Code offers, for project Models and the iPhone.
- **Running them**: a program from Aere's folder runs with Aere's Node first on its PATH (`#!/usr/bin/env node` finds a new enough Node even when the user's is old). The detection, the launcher and Settings use the same lookup (`AgentAdapterInstaller.programPath`).
- **Signing in**: when an agent Aere installed says it isn't signed in, the pane opens Terminal with a small script in Aere's folder that runs that agent's own sign-in (`codex login`, `copilot`, the `claude` program that came with the adapter) and says "Sign in to X in the Terminal window Aere just opened, then start a new chat". Gemini signs in with a key in Settings, as before.
- **Settings ▸ AI Agents**: a connected agent whose chat isn't set up is now set up by the page itself, once per launch, with its progress in the message line; "Set up" stays as a retry after a failure.
- **Onboarding**: finishing with "Use your coding agents in Aere" on also finishes, in the background, the setup of agents already on the Mac (`setUpAgentsAlreadyHere`); it never installs an agent the person doesn't have. A setup already running is joined, never started twice (the launcher keeps one task per agent).

Tests: `AgentPaneUnitTests+Setup.swift` (unit tier: fake Node tarball: download, hash check, unpack, npm on Aere's Node with its cache in Aere's folder; wrong hash refused and nothing left; user's own Node 22+ used; Node versions and npm errors read; sign-in commands point at Aere's own programs), `AgentPaneE2ETests+Setup.swift` (a signed-out agent says to sign in from Settings ▸ AI Agents; onboarding sets up only agents already here), `AgentSettingsE2ETests+ChatSetup.swift` (set up without a press, failure leaves Set up for a retry).

## Antigravity replaces Gemini CLI (beta 21, 2026-12-12)

Owner: "it says Gemini CLI but that's deprecated, should be Antigravity, also i already have antigravity cli installed so it
didn't check properly." Google moved Gemini CLI users to the Antigravity CLI, `agy`.

- **Pane row** `AgentPaneAgentKind.antigravity` (raw value `antigravity`; a stored `"gemini"` decodes to it), shown as
  "Antigravity". It starts `agy acp` and nothing more (owner: Aere provides UI, skill and MCP, never harness behaviour), and
  signs in with the person's own Google account; there is no API-key gate any more. When it says it isn't signed in, the
  pane opens Terminal with `agy login`, for the person's own copy too.
- **Finding it** (`AgentDetector`): `agy` replaces `gemini` in `programNames`, and `Environment.alsoSearched` adds the
  folders installers use (`~/.local/bin` where Google's installer puts `agy`, `/opt/homebrew/bin` for the
  `antigravity-cli` cask, `/usr/local/bin`, `~/.npm-global/bin`, `~/.bun/bin`, `~/.volta/bin`, `~/bin`) after the login
  PATH, so a PATH line that only ~/.zshrc adds (a `zsh -l -c` never reads it) no longer hides a program.
- **Setting it up** (`AgentAntigravityRuntime`): not an npm package. One press downloads Google's official build
  (1.5.29, `storage.googleapis.com/antigravity-public/antigravity-cli/…/cli_mac_<arch>.tar.gz`, signed Developer ID
  Google LLC EQHXZ8M8AV), checks the SHA-256 pinned in source, and moves the single `antigravity` file into
  `<Agent Adapters>/Antigravity/`. No Node.js, no `~/.local/bin`, no shell profile edits (Aere never runs `agy install`).
  The person's own `agy` always wins.
- **Settings**: the Installed list shows "Antigravity" (`aere.settings.agents.detected.agy`, no "API key only");
  "Your agents" no longer lists Gemini CLI (`AgentConnectTarget.allCases` leaves `geminiCLI` out; it still decodes). The
  Antigravity row counts as installed with its app, its CLI folder (`~/.gemini/antigravity-cli`) or `~/.local/bin/agy`,
  and now takes Aere's skill in `~/.gemini/skills/aere` (read by both the app and the CLI).
- Full environment for every agent (see Launch commands), `AgentPaneUnitTests+LoginEnvironment.swift` (unit tier).
- Tests: `AgentPaneUnitTests+Antigravity.swift` (unit tier: found in its installer folder outside the login PATH, Google's
  pinned build installed into Aere's folder, a wrong hash refused, Gemini becomes Antigravity everywhere) and
  `AgentPaneE2ETests+Antigravity.swift` (the pane offers Antigravity and starts `agy acp`); Settings and Connect tests moved
  from Gemini CLI to Antigravity.

## Chat redesign, "Notebook" (2026-12-12)

The chat was rebuilt from the mockups (design A, "Notebook"). What changed and where:

- **Answers are Markdown** (`AgentPaneMarkdown.swift`): headings, paragraphs, bullet / numbered / task lists with
  nesting, quotes, rules, fenced code (language label, keyword / string / comment colours, Copy button
  `aere.agentPane.copyCode.<n>`, scrolls sideways, at most 360 pt tall), GFM tables (column alignment), inline bold,
  italic, code, strikethrough and links. Only http(s) and mailto links work; they open in a new tab beside the chat.
  `<` outside code spans is escaped, so HTML-looking text shows as typed. While an answer streams, only the blocks that
  changed are rebuilt (`viewsMade`).
- **Tool trail** (`AgentPaneTranscript.swift`): a run of thinking and tool calls is a trail of steps (red ring
  while running, tick when done, cross when failed), open while the agent works, folded once it's done
  (`aere.agentPane.activity.<n>`). Each step (`aere.agentPane.tool.<entry>.<i>`) opens to its input, output and file
  changes as coloured diffs (ACP `diff` content; Codex `fileChange` unified diffs). `activityDetails.<n>` now carries
  its text as its accessibility value (it's a view of steps, not a label).
- **Working mark** (`aere.agentPane.working`): under the last row while a turn runs, the "ink trail": a red pen at the
  right end bobs up and down while the wavy line it wrote slides left and fades out ("Paper Feed", 2026-12-16,
  `InkFeedLayer`). It never restarts: the line's shape repeats exactly every 8.8 s, so one long path slid left by one
  period wraps onto an identical frame. The threads list's working glyph and an artifact's making card use the same
  feed without the pen. With it a handwritten phrase ("reading the page", "running a command", "waiting for you") and
  the seconds. Core Animation only; still (line with the pen at its tip) when hidden, waiting or under Reduce Motion.
- **Empty chat** (`aere.agentPane.empty`): the mark, "What should <agent> do?" and three suggestions
  (`aere.agentPane.suggestion.<n>`) that send with this tab.
- **Composer card** (`AgentPaneComposer.swift`): files and context tokens above the message; under it + (`add`), the
  model pill (`model`), the options pill (`options`) and round Send / Stop. The old chip row is gone: page context
  lives in the + menu (`aere.agentPane.chip.<kind>`, same ids and on/off values) and shows as tokens with ×
  (`aere.agentPane.token.<kind>`).
- **Files** (`AgentPaneAttachments.swift`): + ▸ Photos and files… (⌘U), + ▸ Screenshot of this page, ⌘V of files or a
  picture, or drop on the pane. Up to 10 files, 50 MB each; Aere copies them into
  `Caches/<build>/Agent Attachments/<chat>/` (0700 / 0600), removed when the chat ends and at launch. Pictures go as
  ACP `image` blocks when the agent says it takes them (≤ 5 MB), else as `resource_link`; text files ≤ 256 KB go inline
  as `resource` when the agent takes embedded context; Codex gets pictures as `localImage` paths.
- **Model and options** (`AgentPaneMenu.swift`, in-pane menus, not NSMenu): only what the agent offers. ACP session
  config options (`configOptions`, `session/set_config_option`, `config_option_update`), the older `models` / `modes`
  fields (`session/set_model`, `session/set_mode`), and Codex's `model/list` with reasoning effort per model. An agent
  that offers nothing shows no pills. Picks are remembered per agent (`aere.agentPane.option.<kind>.<id>`) and applied
  to its next chat when still offered. A refused change leaves a notice and the old value.
- **Tests**: `AgentPaneUnitTests+ChatProtocol.swift` (unit tier) (ACP and Codex against the fake agent process: settings, legacy
  models, pictures and their fallback, diffs, commands, model list and effort) and `AgentPaneE2ETests+ChatRedesign.swift`
  (Markdown, streaming, empty state, working mark, tool trail, files / screenshot / paste / drop / limits, tokens, and the
  model and options menus for every agent kind).

### Aere doesn't steer the harness (owner rule, 2026-12-11)

Aere provides the UI, the skill and the MCP server; it never changes how an agent works. Audit of the pane's launch
and protocol code:
- Removed: Codex `thread/start` used to force `approvalPolicy: on-request`, `sandbox: read-only` (or workspace-write
  with a folder) and `ephemeral: true`. Now Codex follows the person's own `~/.codex` config.
- Kept, because it's only what launching needs: each agent's own launch command (`claude-agent-acp`, `codex
  app-server`, `agy acp`, `copilot --acp --stdio`), the person's full Terminal environment (see "Antigravity replaces
  Gemini CLI") with Aere's keys kept out of arguments, the working folder, and Aere's MCP server in the
  session. No system prompt, instructions, tool policy, mode or permission is injected; ACP `session/new` sends only
  `cwd` and `mcpServers`. One owner-approved exception (2026-12-17): a Codex project chat gets a fixed two-sentence
  role note as its `developerInstructions`, ahead of the person's own (`ProjectMCPTools.roleNote`).
- Settings (model, mode, thinking) are only what the agent lists, changed only when the person picks one; the last
  pick per agent is applied again only if the agent still offers it. Permission questions always go to the person.

### Permission mode and slash commands (2026-12-11)

- **Permission pill** (`aere.agentPane.permissions`): the agent's own `mode` setting (ACP config option in the
  `mode` category, or the older `modes`), or for Codex its approval presets (Read only / Auto / Full access, sent as
  turn `approvalPolicy` + `sandboxPolicy` only after the person picks one; before that Codex follows its own config,
  shown as what `thread/start` reported). A pick is for that chat only.
- **A reopened chat is in the mode it was in** (2026-12-24): most agents start a reopened session in their own default
  (Claude Code goes back to its last mode by itself), and Aere then put it in Settings' mode for new chats, so a chat in
  Plan came back in Auto and acted. `AgentChatModes` keeps the
  last mode of the newest 300 chats per agent, whoever changed it (an approved plan does), and
  `AgentPanePermissionDefault.reopened` picks the one it comes back in. A mode that never asks isn't kept, not even when the
  agent goes back to it by itself: that chat starts in Settings' mode. While the agent hasn't gone back to its mode no message goes (`owedMode`): it says so, and the person
  sends again or picks a mode. A chat Aere never saw stays in Plan when the agent says that it is planning. On a Linux machine the
  agent's Plan mode is kept the same way (`HostRecord.isPlanning`).
- **Default for new chats**: Settings ▸ AI Agents ▸ Agent chat pane ▸ "New chats start in"
  (`aere.settings.agents.panePermission`, key `aere.agents.defaultPermissionMode`): Auto (default), Accept edits, Ask
  first, Plan only, or the agent's own default. `AgentPanePermissionDefault.match` finds the fitting mode among the ones
  the agent lists (Auto without an Auto mode falls back to an accept-edits mode, never to bypass); nothing fits = the
  agent's own default stays.
- **Slash commands**: typing `/` lists the agent's own commands (`available_commands_update`) above the composer
  (`aere.agentPane.command.<name>`); a click fills in `/name `, and the message goes as typed, as in the terminal.

### Agent commands, as in the terminal (2026-12-17, slash-command / MCP audit)

The audit's rule: someone used to a harness's commands uses them here the same way; only the window differs.

- **Every command**: the "/" menu lists all the commands the agent sends (`maxListedCommands`, 500, only guards against
  thousands); it scrolls. It used to stop at 30 (the audit's OpenCode listed 28, Claude Code with skills 40+).
- **Keys** (`AgentPaneComposerTextView.onMenuKey`, `AgentPaneController.commandMenuKey`): ↑ ↓ move a highlight
  (`AgentPaneMenuRow.isKeyed`, selected for VoiceOver, scrolled into view), Tab fills in the highlighted command or the
  first, Return fills in a highlighted one, and with nothing highlighted Return sends as always (a full `/compact`
  typed out runs). Esc closes the menu and keeps the text.
- **A command that shows nothing**: `/compact` in OpenCode sends only a compaction event, in Antigravity only its
  context size (both captured 2026-12-17). The chat then says "OpenCode ran /compact." and, when the agent reported it,
  "Context: 41k → 12k of 1M tokens." (`AgentPaneChat.commandRanLine`). A command is "/name" for a name the agent
  listed, or a lone "/word" (`commandName`); paths ("/usr/bin is…") aren't.
- **Housekeeping commands are the person's, not the work**: a housekeeping command (`/compact`, `/clear`, `/context`,
  `/cost`, `/model`…, `AgentPaneChat.housekeepingCommands`) or a command that showed nothing doesn't name the chat, and
  in a project thread it isn't news for the coordinator: no note, no card, no wake (`endsQuietCommandTurn`, for that
  turn only, only when it ended well, and not when it carried background work still to be told). A command with work in it ("/review the login page"), one that failed, and
  every later turn (a background job, the agent's own follow-up) report as always; a resolved thread still reopens.
- **Who started a thread** (`ProjectThreadOrigin`, kept in the thread's record and carried through an agent switch and
  Try again): the coordinator's notes end with "(The person started this thread, not you.)", "(The person started
  this thread from your plan.)" or "(The person handed this thread over from another one, not you.)", and
  `list_threads` says "started by the coordinator", "by the person", "by the person from your plan" or "handed over by
  the person", so the coordinator no longer says it didn't start a thread it was told about (or claims one it didn't).
- **A start that fails keeps the message**: when an agent can't start or wake (the audit's OpenCode coordinator: "didn't
  answer in time"), the person's words go back in the box, the chat says "Your message wasn't sent. It's back in the
  box below." and **Try again** (`aere.agentPane.notice.<id>.tryAgain`, main pane only, on the newest such line while
  the chat has failed) reopens the same conversation: the agent's session with its model, or a project chat from its
  own record (its rows, who started it, its key and number: never a second record), and sends the words as its next
  message once the replay is in. The chat's own settings go with it (model, Plan or ask-before-edits mode, thinking:
  `shownPicks` → `carryPicks`, not Settings' defaults). Only a session the agent wrote is reopened (`writtenSessionID`);
  one made just before the start failed starts fresh. If it can't start at all the words stay in the box. Words typed meanwhile stay after the ones given back (never replaced, never held for later), files
  sent with the message come back to the box, and a wake that fails at once (inside the send) gives the words back too
  (the box is emptied before the send, never after). A message of only files ("Take a look at this file.") brings its
  files back but no words, which weren't the person's. Try again shows on the line this chat added, never on a saved
  one of a reopened project chat.
  Messages from others that were waiting are still dropped with their own line.
- **No full window** (2026-12-24; it held 8 chats and then refused): one more chat always opens. Past `maxAwake` (8) agents
  running in a window, the idle chats used longest ago rest at once (`makeRoom`, the same `rest` as after 10 idle minutes).
  Never one on screen, at work (the background included), with a message on its way or a question waiting: then more run.
- **Permission cards**: no arguments (`{}`, `[]`, `null`) show nothing rather than code; in a file's call (`read`,
  `edit`, `delete`, `move`, `search`, never a command) a path that climbs is read against the chat's folder and the home
  folder shows as "~" where a path starts with it ("~/Documents/…" instead of Antigravity's "../../../../Users/…"; the
  raw title stays in the tooltip); a button too long for the card wraps (`ScribbleNSButton.fittingSize`) instead of
  being cut off.
- **A new agent without a relaunch**: when the picker opens or Aere comes to the front, the agents not on this Mac are
  looked for again by their program files on the login PATH (`hasNewAgentPrograms`, no shell); only when one is there
  does detection run again, and the open picker updates. Only with Agents on and the pane open, one look at a time for
  all windows, at most every 2 s (`agentRecheckInterval`, 0 in tests).

Not changed: the OpenCode coordinator's timeout didn't happen again on 609e7441 in five tries (new and folder projects,
another OpenCode chat busy, switching the coordinator to OpenCode, two OpenCode chats in one folder; every
`session/new` answered in under 0.3 s), so no cause on Aere's side was found; the message it lost is what's fixed.

Tests: `AgentPaneAgentCommandsUnitTests` (unit), `AgentPaneE2ETests+AgentCommands.swift` (every command and the keys, a
command that shows nothing, a failed start and Try again, one chat more than run at once, a new agent in the picker) and
`testAThreadCommandWithWorkInItStillReachesTheCoordinator`,
`testAThreadFromThePlanSaysSo`, `testAQuietCommandDoesNotSwallowWorkWaitingInTheBackground`,
`testACoordinatorTriedAgainTwiceKeepsOneRecordAndOneTryAgain` (`+CoordinatorInbox`). Pictures:
`docs/playtest/pr-agent-commands/`.

### Agent commands, as in each terminal (2026-12-17, PR 2)

Owner rule: someone used to a harness's commands uses them the same way in Aere; only the window differs. Every
command of each agent's own terminal was checked against what the agent sends Aere (Claude Code's adapter 0.117.1,
OpenCode 2.6.1 and Antigravity 1.5.29 over ACP, `available_commands_update`, probed in a scratch project; Codex 0.178's
app-server schema and `codex-rs/tui/src/slash_command.rs`; the terminals' own command references). Each command is one of:

- **Sent by the agent**: listed as it sends it and passed through as typed. The agent wins a name it shares with Aere.
- **Aere's control** (`AgentPaneAereCommand`): the command of that terminal that is its window's own (a new chat, the
  chat picker, the model picker…). Listed under "In Aere" after the agent's own, by that terminal's name and aliases,
  only when the agent didn't send that name; typed or picked, it runs in Aere at once (in any phase) and never goes to
  the agent. Or, for Codex, a **native call** of its app-server (`CodexAppServerClient.builtinCommands`).
- **Terminal-only**: about the terminal itself (themes, vim, key maps, status line, voice, editor, IDE, terminal setup,
  update, bug report, quit-the-app). Not listed.

| Command (aliases) | Claude Code | Codex | OpenCode | Antigravity | In Aere |
| --- | --- | --- | --- | --- | --- |
| Skills, custom commands, plugins, MCP prompts | sent | `skills/list` (refreshed on `skills/changed`), run as `$name …` + a `skill` item | sent | sent | as the agent's |
| /compact | sent | `thread/compact/start` | sent | sent | its turn ("Summarized the conversation") |
| /review [text] | sent | `review/start` inline (uncommitted changes, or custom instructions) | sent (followed, see below) | — | its turn; Codex: a "Review: …" row and the answer |
| /init, /goal, /loop, /schedule, /plan… (the agent's own) | sent | /goal: `thread/goal/get|set|clear` (+ pause, resume); /init: canned prompt, not listed | init, goal, automation sent | goal, schedule, plan… sent | as the agent's |
| /mcp [verbose \| login <server>] | sent (adapter's) | `mcpServerStatus/list`; a server that needs a sign-in says "/mcp login <server>" (listing starts none), which gives its Sign in link (`mcpServer/oauth/login`, "Signed in to X." on `mcpServer/oauthLogin/completed`) | terminal (/mcps): Settings | sent? no: terminal | Codex: the list as its answer |
| /status | Aere (one line: model, permissions, folder, context) | the client's status (model, effort, permissions, folder, account, context, limits, thread) | Aere | Aere (its terminal has none; sent, it reached the model) | |
| /fork (/branch) | terminal | `thread/fork`, opened as a chat of its own ("Fork of …") | terminal | terminal | Codex only |
| /skills | terminal (the "/" menu lists them) | the skills, as its answer | terminal | terminal | |
| /clear (/reset, /new), /new | Aere: new chat here | Aere: /new, /clear | Aere: /new, /clear | Aere: /clear (/new) | a new chat with the same agent in the same folder; a project's: + New thread |
| /resume (/continue), /sessions, /switch | Aere | Aere | Aere: /sessions (/resume, /continue) | Aere: /resume (/switch, /conversation) | Earlier chats (a project's: its Threads) |
| /model [name], /models | sent (Aere's if not) | Aere | Aere: /models | Aere | the model chip's menu; with a name, that model |
| /effort, /variants, /thinking | sent | in /model | Aere: /variants (/thinking, /effort) | Aere: /effort (/thinking) | the settings chip's menu |
| /permissions (/allowed-tools) | Aere | Aere | — | Aere | the permission chip's menu (with a name, that mode) |
| /usage (/cost, /stats, /quota) | sent; /cost, /stats: Aere | Aere | Aere: /usage (/stats) | Aere: /usage (/quota) | the usage meter |
| /rename <name> | sent (Aere's if not) | Aere | Aere | Aere | renames the chat |
| /mention | — | Aere | — | — | Add files |
| /copy | Aere | Aere | Aere | Aere | the last answer on the pasteboard |
| /login, /logout, /connect (/auth) | Aere | Aere: /logout | Aere: /connect (/login, /auth) | Aere: /logout | Settings ▸ AI Agents |
| /help | Aere | — | Aere | Aere | puts "/" and what followed it in the box (the menu, filtered) |
| /exit (/quit, /q) | Aere | — (terminal) | Aere | Aere | closes the chat (asks first; the coordinator stays) |
| /diff | terminal | `command/exec` of git: not listed | terminal | terminal | |
| /undo, /redo, /rewind | terminal | terminal (`thread/revert` exists; not wired) | terminal: undo is OpenCode's HTTP API only, not ACP | terminal | not listed |
| /export, /btw, /cd, /agents, /hooks, /memory, /config, /settings, /doctor, /theme, /vim, /keymap, /statusline, /title, /ide, /voice, /terminal-setup… | terminal | terminal | terminal | terminal | not listed |

Copilot gets /clear, /status, /copy, /help and /exit. The table lives in code as `AgentPaneAereCommand.entries(for:)` and
`CodexAppServerClient.builtinCommands`.

**Skills added while a chat runs.** Checked per agent with a skill made mid-chat, then "/name" in the same chat:
Claude Code runs it (its adapter sends the list again only after the next turn) and OpenCode runs it (it never sends the
list again); Antigravity runs only the skills it had when the chat started (it lists the new one in a new chat); Codex
sends `skills/changed`. So while a chat runs, `AgentPaneSkillWatch` watches the skill folders that agent reads skills
from (an FSEvents stream on each that exists, and only events inside one count; for one that isn't there yet, a vnode
source on its nearest folder that is, one or two levels up, which only says an entry of that folder came or went and
never looks inside the project; SKILL.md heads are read on the watch's own queue, only for the folders that changed) (the chat's folder and those above it up to its git project's top, and the person's own: Claude
`.claude/skills`; OpenCode `.opencode/skills|skill`, `.claude/skills`, `.agents/skills`, `~/.config/opencode/…`;
Antigravity `.agents/skills` and its `_agents`/`.agent` variants, `~/.gemini/…`) and adds the skills that appear there
(name and description from SKILL.md's front matter) and the agent didn't list; for Antigravity marked "In a new chat".
Skills there when the watch started are never added (what the agent didn't list then, it chose not to).

**OpenCode's commands showed nothing (the play-test's `/review the README wording`).** OpenCode 2.6.1's ACP server
answers a prompt that is one of its commands (`/review`, `/init`, `/goal`, a custom command, an MCP prompt; not
`/compact`, not a skill) as soon as it is submitted (`packages/cli/src/acp/turn.ts`, `execute`: `if (prompt.command)
return "succeeded"`) and closes the turn's events; the command then runs in the same session with nothing sent. Its run
is in OpenCode's own store: `ACPClient` follows such a turn (an OpenCode command that ended with nothing shown) with
`opencode api --standalone GET /api/session/<id>/message` every 1.5 s, sending the answer's text and its tool calls as
the turn's events until OpenCode's `idle` message (its outcome: anything but succeeded says so), at most 30 minutes;
Stop interrupts it (`session/cancel`). `--standalone` reads the store in a short-lived server of its own (no
background service). `AgentOpenCodeFollow`. Remove when OpenCode streams a command's run over ACP.

**Codex's review answer** comes whole in `item/completed` (no deltas), from a turn whose `turn/started` names the
review's turn as its `rootTurnId`; a compaction's turn id comes only with `turn/started`. The client adopts the turn
from `turn/started` (`rootTurnId ?? id`) when the call's answer had none, matches `turn/completed` on either, and
shows an `agentMessage` that had no deltas when it completes.

Tests: `AgentPaneUnitTests` (`AgentPaneTerminalCommandsUnitTests.swift`: Codex's list, skills, /compact, /review, /mcp
with sign-in, /status, /goal, /fork against the fake `--codex`; OpenCode's follow against the fake `--opencode`; the
table; the skill watch), `AgentPaneE2ETests+TerminalCommands` (Aere's controls with real keys, the "In Aere" heading,
the agent winning a clash, Codex /fork, a new skill in the menu). Pictures: `docs/playtest/pr-agent-commands-2/`.

What the play-test changed (real Claude Code, Codex 0.178, OpenCode 2.6.1, Antigravity; a chat, a coordinator, a
thread):
- Codex /fork: Codex opens a thread in one process at a time, and the process that forked keeps the copy loaded
  (`thread/unsubscribe` doesn't let go: "already has an active writer"). The chat rests once the turn ends (it wakes as
  itself), and the copy opens when its process has ended.
- Codex /goal: an active goal makes Codex start turns of its own (`turn/started` with no prompt). They come as the agent
  working outside a prompt (`.background(inTurn:)`), each answering in a reply of its own, and end none of ours.
- OpenCode: a run that fails says OpenCode's own words (`error.message` of the `idle` message: "Free usage limit
  reached. …"), and a command whose turn ended in a problem gets no "OpenCode ran /x." line.
- Antigravity and Copilot get Aere's /status: their terminals have none, and sent, it reached the model as a message.
- The skill watch never covers the home folder or "/": a skill folder whose agent folder isn't there yet (`~/.agents`)
  is left out until the next chat. (Watching home covers ~/Documents, which macOS guards.) Test projects live in /tmp:
  an agent started in ~/Documents waits on macOS's privacy prompt and the chat times out.

What the review changed: the skill watch looks above a chat's folder only up to its git top (a folder in no repository,
such as Aere's scratch chats in $TMPDIR, is only itself), climbs two levels at most and never watches /var, /tmp,
~/Library, ~/Documents, ~/Desktop or ~/Downloads themselves; Codex reads a command only from the typed text (not a
selection or file that comes with it); a prompt Codex takes into its own goal turn ends with that turn; Claude Code's
reply never splits on its "in a turn" signal; an OpenCode run ends only on an `idle` after its own message, and Stop ends
the follow within 5 s; text after an Aere command that takes nothing ("/new fix the login bug") stays in the box; a fork
made while the chat can't rest says where the copy is instead of failing to open it.

What the second review changed (PR 187): the skill watch never streams a project folder (or `.claude`, `~/.config`,
`~/.gemini`): only the skill folders themselves, with a vnode source waiting for a missing one, reads off the main
thread and stops whenever the agent goes; OpenCode's follow reads the store without tying up a thread, gives a read 10 s
(a child that keeps its output open can't hold it), ends the read in flight on Stop, reads every 5 s after the first
minute, and follows only commands OpenCode listed; Codex's own commands (/review, /compact, …) refuse files, pictures
and a selection, which stay in the box, instead of dropping them; Stop reaches a /compact whose turn id came late; a
goal's turn that starts right after ours ends answers in a row of its own; a fork made while Codex works on its own
waits in Earlier chats instead of ending that work; a review whose answer comes only in `exitedReviewMode` shows it;
an older `skills/list` answer can't replace a newer one; an alias follows its command when the agent sends the command
itself (Claude Code's /cost and /stats stay Aere's usage meter); "/help rev" opens the menu filtered by "rev"; /copy's
test writes to a pasteboard of its own.

What the verification review changed: the skill watch starts its stream and vnode sources before it reads the folders,
arms again when a folder appeared meanwhile, reads every folder when a waited-for one appears or FSEvents couldn't
follow (dropped events, the root moved), and keeps its state in a core that FSEvents retains until `stop` ended it on
the watch's queue; an OpenCode store read uses its own read source and closes the pipe only in its cancel handler
(never under a read), a read ended before its process started terminates it once started, Stop's 5 s grace counts from
the press and reads again at once, and closing the chat ends the read; a Codex review's fallback text never reaches a
later turn, and a turn that starts while a compaction waits for its id is taken as ours only when it names a root or
the call was `thread/compact/start` (a goal's turn isn't interrupted by Stop); an alias whose command the agent sends
goes to it by that command's name ("/continue" → "/resume"); the person's own Codex command forwarded by the coordinator
goes as the command alone; "/help /model and more" filters by "model"; in a test host the pane's pasteboard is a
private one from the start.

### Updating an agent (2026-12-19)

Settings ▸ AI Agents ▸ Your agents: each agent on this Mac has **Update <agent>** in its row's menu (right-click, and its
… button where the row shows one, `aere.menu.agent.update`). The row reads "Updating…" (value `updating`), and the message line then shows the
agent's own last line ("Claude Code is up to date (2.1.345)") or why it stopped. `AgentUpdater` runs the person's copy's
OWN updater, the same as typing it in Terminal: `claude update`, `codex update`, `agy update`, `opencode upgrade` and
`copilot update`. Each finds out for itself whether it came from its installer, npm or Homebrew. A copy Aere installed in
its own Agent Adapters folder is installed again at the build Aere pins instead. Nothing else changes, and nothing uses
sudo. The usage meter's **Update Antigravity** (agy before 1.5.31 has no `/usage`, so no plan limits) goes the same way
(`AgentUpdates`, one update at a time per agent). A chat already running keeps its agent, and the next chat starts the
new version. Claude Code is the exception: its chats run its ACP adapter (`claude-agent-acp`, Aere's pinned copy unless
the person has their own), which moves on by itself after an Aere update that brings a newer one (`AgentAdapterCopies`).

**The person's own Claude Code, when it is newer** (2026-12-26, owner's pick, `AgentOwnClaudeCode`): new models come between
Aere's updates as soon as the person updates Claude Code, or it updates itself. Aere's adapter then runs their `claude`
(`CLAUDE_CODE_EXECUTABLE`) instead of the one in Aere's copy. A version is used once it has opened a chat that nobody sees and has
said which models it has (about a second, half a minute at most; before the first chat after it changed, or when agents are looked for). One
that can't is passed over for an hour and Aere's copy runs; so it is when a chat with it doesn't start, until it has opened one again. Nothing changes when theirs isn't newer, when they have their own
`claude-agent-acp`, or when they set that variable themselves. The model menu starts with **Update <agent>** when the person has the
agent's own program: its own updater, as in Settings. A new chat starts again with the new list; one that has begun keeps its agent.

### MCP servers & skills, as in each agent (2026-12-17)

Each agent's own MCP servers and skills, in plain words: Settings ▸ AI Agents ▸ Your agents ▸ **Tools & skills** on the
rows of Claude Code, Codex, OpenCode and Antigravity (`aere.settings.agents.tools.<agent>`, also "Tools & Skills…" on
right-click and Return on a row with no other button), or **/mcp** in a chat (OpenCode's terminal calls it /mcps too) when
the agent didn't list a /mcp of its own; from a chat the chat's folder is shown, so the project's own servers and skills
are there too. A sheet (`AgentToolsSheetController`, `aere.agentTools`) lists what the agent really has, read through the
agent's OWN command line, never a list of Aere's (`Agents/Tools/`):

| Agent | Servers listed by | Add | Remove | Sign in |
| --- | --- | --- | --- | --- |
| Claude Code 2.1.345 | `claude mcp list` (text: "name: target - ✔ Connected"); scope from its own files, read only (~/.claude.json `mcpServers`, `projects[<folder>].mcpServers`, the folder's `.mcp.json`) | `claude mcp add --scope local\|user NAME -- CMD…` / `--transport http NAME URL` (local, its default, needs a project) | `claude mcp remove NAME --scope …`; claude.ai connectors and plugins' servers say where instead (claude.ai/customize/connectors, /plugin) | `claude mcp login NAME` |
| Codex 0.178.0 | `codex mcp list --json` (a project's `.codex/config.toml` servers are shown as shared) | `codex mcp add NAME -- CMD…` / `--url URL` (user only) | `codex mcp remove NAME` | `codex mcp login NAME` (opens the browser itself) |
| Antigravity 1.5.29 | `agy mcp list` (a table, read by its column headings) | `agy mcp add NAME -- CMD…` / `NAME URL` (user only, ~/.gemini/config/mcp_config.json) | `agy mcp remove NAME` | none: the sheet says to add its key as a header (-H) |
| OpenCode 2.6.1 | its config files (`opencode mcp list` only lists what its running service has connected: none standalone) — ~/.config/opencode/opencode.json(c), config.json, the project's opencode.json(c) and .opencode/, `mcp.servers.<name>` (2.6) or `mcp.<name>` | `opencode mcp add [--global] NAME -- CMD…` / `--url URL` (the project, its default) | no command: Aere takes that one entry out of the file, byte for byte (`AgentToolsConfigEdit`: comments, order and the rest stay) | `opencode mcp auth NAME` in Terminal (said plainly) |

- **Before adding**, the form shows exactly what the server will run ("It runs npx -y …" / "It connects to …") and the
  agent's own command that adds it ("Claude Code adds it with: claude mcp add --scope user …"), as the terminal would run
  it (`aere.agentTools.preview`). The scope buttons follow the agent's own default (Claude Code and OpenCode: this project
  first, when there is one).
- **Removing** asks first (`aere.agentTools.removeAsk`): the server lives in the agent's own settings, so Undo can't bring
  it back; adding it again does.
- **Skills** (`AgentToolsSkills`): every folder with a SKILL.md in the agent's skills folders (Claude ~/.claude/skills +
  .claude/skills; Codex ~/.agents/skills, ~/.codex/skills + the project's; OpenCode ~/.config/opencode/skills|skill,
  ~/.claude/skills, ~/.agents/skills + the project's .opencode/, .claude/, .agents/; Antigravity ~/.gemini/skills,
  ~/.gemini/config/skills, ~/.agents/skills, ~/.gemini/antigravity-cli/skills + the project's .agents/skills), with its
  name and description from the front matter and which other agents read the same folder. Show in Finder (Return), Move
  to Trash (⌫, with the 8 s Undo), and "Add a skill…", which copies a chosen folder with a SKILL.md into the agent's own
  folder. Aere's own skills ("aere", "aere-projects") are listed but go with Disconnect.
- Every command runs with the same login environment as the agent's chats (`AgentPaneLauncher.toolsProgram`), in the
  project folder for a project scope and otherwise in the agent's own config folder (~/.claude, ~/.codex,
  ~/.config/opencode, ~/.gemini; never the home folder itself, which an agent run there would look through:
  `AgentToolsProgram.workFolder`); output goes to files, not pipes (a server a command starts can't keep Aere waiting).
  A list or a sign-in still waiting stops when the sheet closes; an add or remove finishes, and its result shows in the
  next sheet that opens; everything stops when Aere quits. A command that takes too long ends with its whole process
  group. The skills list is read off the main thread too. Names go after `--` in each agent's remove command. Config files are
  read and edited off the main thread, and written with their own permissions from the start; a file changed meanwhile
  is left as it is ("Try again"). OpenCode's remove edits only the file and place the server was listed from, keeps every
  comment, and leaves a config that still parses. The agent's own servers come first; Aere's own
  "aere" server, like Aere's skills, is listed but goes with Disconnect. Claude Code run outside a trusted folder says a
  user server is "Not checked": the sheet says "Checked when a chat starts".

**A folder's .mcp.json** (`ClaudeProjectServers`). Claude Code in Terminal asks before it starts a folder's `.mcp.json`
servers the person hasn't answered for. A Claude Code chat in such a folder now asks too, before the agent starts: a card
"Needs you · <folder>'s MCP servers" lists each server and what it runs, with **Use these servers** / **Don't**
(`AgentPaneCard.Kind.projectServers`, `aere.card.<id>.use` / `.decline`); the chat waits ("Needs you · This folder's MCP servers" in the
chats list, "waiting for your answer about this folder's MCP servers…" in the pane) and starts the agent after the
answer. A chat closed first leaves the card "Not answered"; an answer that can't be saved says so (Claude Code then
decides as it would on its own). In an own copy the answer file (`.claude/settings.local.json`) isn't counted as work
that keeps the copy (`AgentWorktrees.workStatus`). The answer is kept where Claude Code keeps it, so the
agent then does exactly what it would in Terminal: checked on 2.1.345, that is the folder's `.claude/settings.local.json`
(`enabledMcpjsonServers` / `disabledMcpjsonServers`). Older versions kept the same lists in ~/.claude.json
`projects[<folder>]`, and 2.1.345 moves them from there into settings.local.json when it next runs (lesson 2328), so
both are read and only settings.local.json is written (read, changed and written back in one step, every other key
kept; an empty file counts as none). Only the person's own answers count: the folder's settings.local.json, Claude
Code's user settings.json and ~/.claude.json, never the repository's committed `.claude/settings.json`, which could
otherwise switch its own servers on. `enableAllProjectMcpServers` answers yes for all, settings.local.json's value
winning over the user's. When Aere makes settings.local.json first in a git project, it adds it to that
project's own `.git/info/exclude` (local, never committed; a worktree's goes in the shared git folder), unless git already
ignores it, so it isn't committed by accident. Claude Code 2.1.345 uses git's global ignore file for this; Aere changes
nothing outside the project. git runs there only in a git project, only when git is really installed (no Apple
install dialog), with the person's environment minus git overrides and a time limit; the line is appended, never
rewritten. Answers are saved one at a time (two chats answering at once are both saved; a file changed meanwhile is read
again once), and ~/.claude.json's old per-folder `enableAllProjectMcpServers` counts after local and user.
An own copy shares its project folder's answers (copied into the copy, where Claude Code reads them), and an answer
there counts for the project folder too. An answer in one chat lets every other chat waiting on the same folder go on
("Answered in another chat"); a chat woken later asks about servers added meanwhile; a card saved while it waited comes
back after a relaunch as "Not answered", with no buttons. When CLAUDE_CONFIG_DIR (in the
environment Aere's chats run with) moves Claude Code's own folder, its settings.json, .claude.json and skills are read
there (`AgentToolsServices.claudeDir()`); OpenCode still reads ~/.claude/skills. The card takes the first press once it
has stood still for the guard's half second, also after the pane around it moved (lesson 2330).

Tests: `AgentToolsUnitTests` (each agent's real list output, the commands, OpenCode's edits, skills, the approval files,
/mcp), `AgentSettingsE2ETests.testToolsAndSkillsListAddAndRemoveFromAnAgentsRow`,
`AgentPaneE2ETests.testAFoldersMcpServersAreAskedAboutAndSlashMcpOpensTools`,
`AgentPaneE2ETests.testTheMcpJsonCardTakesTheFirstClick`, `AgentProjectServersUnitTests`. Pictures: `docs/playtest/pr-mcp-skills/`.

## Session history and resume (2026-12-12)

Owner: "an interface for people's agents" with session history that isn't Aere-specific, and "if I just used Claude
Code in a session and I close the agent tab, it should reopen me to that same session where I left off". So the pane
lists the harness's OWN sessions and reopens one through the harness's own protocol. (Since 2026-12-25 Aere keeps a copy for when the harness can't:
[earlier-chat-and-memory.md](earlier-chat-and-memory.md).)

- **What's listed**: every session the agent itself keeps, including ones started in a terminal or another app.
  ACP: `session/list` {cursor?} with **no `cwd` filter**, each `{sessionId, cwd, title?, updatedAt? (ISO 8601)}`, paged
  by the agent's `nextCursor`. Codex: `thread/list` {cursor?, limit 50, sortKey `updated_at`}, each `{id, name?, preview,
  cwd, updatedAt (unix seconds)}`, title = `name` else `preview`. API: `AgentChatClient.listSessions(cursor:)` →
  `AgentChatSessionPage {sessions: [AgentChatSessionSummary {id, title, cwd?, updatedAt?}], nextCursor?}`;
  `AgentPaneChat.listSessions(cursor:)` (throws until the chat is ready). Bounded by `AgentChatSessionParsing`: ≤ 200
  sessions a page, titles one line ≤ 200 characters with control / bidi / line characters dropped (as
  `AgentChatText.line`), ids ≤ 512, paths and cursors ≤ 4096.
- **What's loaded**: `AgentPaneChat(choice:model:resume: AgentPaneResume(id, cwd, title))` calls
  `AgentChatClient.loadSession(_:cwd:options:)` instead of `newSession`. ACP `session/load` {sessionId, cwd, mcpServers:
  [Aere's, as in session/new]}: the agent replays the history as `session/update`s before answering (the client sets the
  session id first so none is dropped); `user_message_chunk` → `.userMessageChunk`, agent text / thoughts / tool calls
  as usual; after the answer `.historyLoaded`; the answer's `configOptions` / `models` / `modes` are read exactly like
  `session/new`'s. Codex `thread/resume` {threadId, cwd, config.mcp_servers.aere, model only when picked; **no approval
  policy or sandbox**}: the answer's `thread.turns[].items[]` are replayed (`userMessage` text parts → `.userMessageChunk`,
  `agentMessage` → `.messageChunk`, every other item skipped, newest 2,000 items at most), then `.historyLoaded`; no
  turns in the answer = just `.historyLoaded`. In the chat, replayed user chunks in a row make one `.user` row (no
  context), agent text makes agent rows, and every replayed activity row is finished (its tools count as completed,
  no "thought N s"). `start()` returns once `.historyLoaded` was handled (at most `drainLimit`).
- **Capability rules**: read live from the agent, never assumed. ACP `agentCapabilities.loadSession` →
  `AgentChatAgentInfo.canLoadSessions`; `agentCapabilities.sessionCapabilities.list` (an object) → `canListSessions`.
  Codex: both true (part of the app-server). A chat with a `resume` whose agent can't load starts a new session with the
  notice "Couldn't reopen that chat: <agent> can't reopen its earlier chats. This is a new one." Clients that don't
  implement history (test doubles) inherit default `listSessions` / `loadSession` that throw.
- **The folder**: agents file sessions by folder (Claude Code under `~/.claude/projects/<folder>`), so a session reopens
  in the folder it ran in (`AgentChatResumeFolder.resolve`). An Aere chat without a project ran in
  an `aere-agent-chat-<uuid>` folder of its own (`AgentChatFolders`; before 2026-12-25 a temporary one, removed on close): when that
  exact folder is gone it is made again, empty, 0700. Any other
  folder that's gone, or no folder, falls back to the launch's own working folder.
- **Fallback**: a failed load (unknown session, the agent's error) starts a new session in the same process and adds the
  notice "Couldn't reopen that chat: <the agent's reason>. This is a new one." (rows replayed before the failure stay
  above it). If the agent process is gone the chat fails as any start does. Exception: the saved last chat reopened on
  its own when the pane opens (`resumeIsLastChat`) and that the agent says no longer exists
  (`AgentPaneChat.isMissingSession`: "not found", "no conversation found", "no rollout found") fails quietly: no notice,
  replayed rows dropped, and the stale entry forgotten; any other failure keeps the entry and shows the notice, so the pane just opens on a new chat (bug 2026-12-13, "Couldn't reopen that chat: Resource not found").
- **The last chat** (`AgentPaneLastChat`, Codable {kind, sessionID, cwd?, title?}, JSON in `AereSettings.shared.defaults`
  under `aere.agentPane.lastChat`, `load()` / `save(_:)` / `clear()`): saved for a reopened session as soon as it loads,
  and for a NEW session only when its first message is sent (Claude Code and Codex write a session to disk only with its
  first prompt; remembering an empty one made the next opening fail with "Resource not found"). It keeps the folder the
  client sent (`AgentChatClient.sessionWorkingDirectory()`); the first message sent becomes its title when it has none. Only ids, a path and a one-line title: the transcript is
  the agent's (and `ChatCopies`'). `AgentPaneServices.resetForTests()` clears it so no test reopens another's chat. Reopening it when the
  pane opens again is the pane controller's job (`AgentPaneLastChat.load()?.resume`).
- **No steering**: listing and loading send only the fields above; no prompt, instruction or policy is added.

Tests (`AgentPaneE2ETests+SessionHistory.swift`, fake agent `--sessions FILE` [`--page-size N`] [`--no-history`]
[`--no-turns`] [`--lazy-sessions`: a new session is stored only with its first prompt, like Claude Code] [`--load-error TEXT`]): parsing bounds; ACP list (a "terminal" session with a bidi, 400-character title; paging; dates), reopen
with the transcript in order (user rows joined, activity finished, settings read), the Aere chat folder made again vs
another gone folder falling back, a failed reopen's notice and new session, an agent without history; Codex list (name
vs preview, unix dates), resume replay (pictures and commands left out), `thread/resume` params carry the MCP server and
no policy, a resume without turns, a failed resume. **Fakes only**: not yet run against real `claude-agent-acp`,
`codex app-server`, `agy acp` or `copilot` (open item). Open: Codex's `thread/list` defaults to interactive sources
(`cli`, `vscode`); threads Aere itself started over the app-server may only appear if Codex counts them as interactive
(not checked on a real codex; the last chat reopens by id either way).

## Overhaul: agent tabs, chat as a tab, no spoonfed context (2026-12-12)

Owner feedback: pages an agent controls should be normal sidebar tabs, not pages inside the pane; the pane's tab strip
felt clunky; the chat should also open full width as a tab; reopening should go back to the last session; "Send with
the message", the "This page" chip and the screenshot attachment are redundant because agents can look things up
themselves. This supersedes the Watch mode, context chip and screenshot parts above (kept for history).

- **Agent pages are sidebar tabs.** The pane's chat session has `homeWindow` = the pane's window; its tabs open in that
  window's current Space (see m18-agent-safety "Where tabs live"), marked as the agent's. Selecting one shows the live
  web view in the page card (no reload) and counts as in front for watch-mode sites. Watch mode, the Chat / Watch tab
  strip (`chatTab`, `watchTab`, `watchPane`) and `TabPaneView` lending from the pane are gone. External sessions' rows
  keep Take over / Stop; their Watch and the monitor's Expand select the agent tab in a window that shows it, else hand
  it to the monitor's lens (`AgentMonitorController.expandFromPane`).
- **The pill caption** next to the sidebar address bar is no longer drawn (it said "Paused — you have control").
- **Chat as a tab.** Header button `aere.agentPane.placement` (value `side` / `tab`). In tab mode the window's sidebar
  gets a row `aere.agentChatRow` (`SidebarContent` kind `.agentChat`, top of Today, not draggable, × closes the chat);
  selecting it shows the pane full width in the page card (no card drawn, content in a centred column, at most 880 pt). Any other
  tab in front hides it; the row stays. The placement is remembered under `aere.agentPane.placement` ("tab", absent =
  side) and ⇧⌘A reopens it the same way. `BrowserWindowController`: `agentChatRowID`, `agentChatTabOpen`,
  `isShowingAgentChat`, `showAgentChatTab()` / `leaveAgentChatTab()` / `removeAgentChatTab()`.
- **History button** `aere.agentPane.history` (clock glyph), shown only when the agent lists its sessions
  (`canListSessions`). The menu asks the agent when it opens: rows `aere.agentPane.history.<n>` (title, "2 h ago ·
  ~/folder"), `aere.agentPane.history.more` for the agent's next page. Picking one starts the agent again on it
  (`AgentPaneResume`), its messages replayed.
- **Last chat.** Opening the pane (once per opening) restarts the last chat's agent on its session when that agent is
  still available; New Chat shows the picker. Only saved for agents that can reopen sessions (`canLoadSessions`);
  otherwise cleared.
- **Context.** Nothing is attached by default. The + menu is Files and Photos only (no screenshot, no This page /
  All tabs / History toggles; the Settings history switch is gone). Only a selection picked from the page's selection
  popup goes, once, as a token (`aere.agentPane.token.selection`). The agent gets the page, tabs and history through
  its MCP tools (`page`, `browser`, `history`; see m18-agent-bridge), each behind the usual grant cards.

Tests: `AgentPaneE2ETests+AgentTabs.swift` (agent pages in the sidebar with no reload and no caption; external rows;
chat as a tab, back to the side, placement remembered; history menu with paging and reopen; no history button and no
resume for an agent without history; reopening goes back to the last chat). `+ChatRedesign`, `+PaneChat`, `+PaneQA`,
`+PaneLooks`, `+PaneProcess`, `+RealPane` updated; `+PaneWatch` and `+PaneQAWatch` removed.

## One list of agents (2026-12-13)

The chooser lists every agent of the roster (`AereAgent`, see `m18-agent-settings.md` "One list of agents"), in its
order, with the status words Settings shows (`AereAgentState.line`; "Signed out" and setup progress stay the pane's own).
(Agents redesign PR 1: Cursor and `AgentPaneChooserNoChatRow` are gone; every roster agent chats in the pane. See `agents-redesign.md`.) Before that, an agent Aere can't run chats for (Cursor) got an `AgentPaneChooserNoChatRow` (`aere.agentPane.agent.cursor`, value
`noChat`, disabled; its line `aere.agentPane.agentReason.cursor`: "✓ Connected · Cursor can browse with Aere, but Aere
can't run its chats yet."). (Agents redesign PR 2: the chooser, `chooserCards` and `chooserRows` are gone; the agent is a chip in the composer.
The pane now reads only the chat detection, not the connector, before a new chat starts.)
