# The Agent pane

A coding agent chat beside the page or as a tab. Aere starts the agent as a child process over stdio and draws what it sends; the agent
drives Aere only through its chat's own session. Code: `Aere AgentKit/` (clients, processes), `Aere Browser/Agents/Pane/` (`Launch`, `UI`,
`Chats`), `Aere Browser/Agents/Tools/`; file headers list contents and identifiers.

**Elsewhere:** [agents-redesign.md](agents-redesign.md), [agent-chats-and-folders.md](agent-chats-and-folders.md),
[agent-queue-steer.md](agent-queue-steer.md), [coordinator-inbox.md](coordinator-inbox.md) §4, [chat-media.md](chat-media.md),
[inkwell.md](inkwell.md), [context-budget.md](context-budget.md), [earlier-chat-and-memory.md](earlier-chat-and-memory.md),
[agent-sign-in-sheet-2026-12-16.md](agent-sign-in-sheet-2026-12-16.md), [m18-agent-bridge.md](m18-agent-bridge.md),
[m18-agent-safety.md](m18-agent-safety.md), [m18-agent-settings.md](m18-agent-settings.md), [your-machines.md](your-machines.md),
[iphone-app.md](iphone-app.md).

Lessons #1711 to #1724, #1730 to #1748, 2316 to 2331 and 2399 in `docs/bugs-and-lessons.md`.

**The rules everything here keeps:**

- **Aere doesn't steer the harness.** It gives the window, its skill and its MCP server: no system prompt, instructions or tool policy; it
  sets only what the agent lists and the person picked, in the chat, for a project or in Settings (see "Settings of a chat"). One exception,
  approved by the owner: a Codex project chat gets a fixed role note as developer instructions, and any Codex chat a line about the person's
  other Macs while one lets agents in (`ProjectMCPTools.roleNote`, 2326, 2327, 2521). A project's own instructions, written by the person, go
  to its agents word for word ([project-instructions.md](project-instructions.md)).
- **Someone used to a harness's commands uses them here the same way.** Only the window differs.
- **Nothing runs before it is needed:** no detection before `choices()` is asked, no agent before the pane opens, none with Agents off. Two
  exceptions after launch: Aere's own copy of Claude Code when it is behind (20 s later), and deletes of chats that an agent still owes.
- **An agent dies with its chat**, and its key with it.
- **All agent output is untrusted:** capped where stored, not where drawn (#1737), shown as text.
- **What the person answers must be there in full** (2399); an answer goes only to the question on screen.
- **Never a key in arguments, `ps`, a log or a config file.**

## Launch side

Contracts only (`AgentPaneServices.launcher`, `.keys`): `AgentChatClient` (`AgentChatContracts.swift`), `AgentPaneLaunching`,
`AgentPaneSessionKeying` (`AgentPaneContracts.swift`).

| Agent (`AgentPaneAgentKind`) | Command | Client |
|---|---|---|
| Claude Code | `claude-agent-acp` | `ACPClient` |
| Codex | `codex-acp` if it is on the PATH, else `codex app-server` | `ACPClient`, else `CodexAppServerClient` |
| Antigravity (a stored `gemini` decodes to it) | `agy acp` | `ACPClient` |
| GitHub Copilot | `copilot --acp --stdio` | `ACPClient` |
| OpenCode | `opencode acp` | `ACPClient` |

- **Own login each.** Only OpenCode gets keys the person saved in Aere, in its environment, never over a variable they set
  (`AgentOpenCodeEnvironment`).
- **Environment:** the person's full login environment (`AgentDetector.readLoginEnvironment`), else the app's with login PATH.
- **Which program:** login PATH → installer folders (`AgentDetector`, `alsoSearched`) → Aere's own copy; the person's copy wins. Aere's
  folder programs put Aere's Node first on PATH.
- **Working folder:** the chat's, else an empty own one (`AgentChatFolders`).
- **`AgentPaneLauncher`** gives an `AgentPaneDeferredClient` that looks up its launch in `start()`; closed meanwhile → never starts (#1721).
  Weak references let Agents off close every client and revoke every key (#1720).
- **No file or terminal capability:** the agent uses its own tools. `ACPClient` can serve `fs/*` in one folder (`AgentChatFileSandbox`,
  #1715, #1723), but the pane gives it none; a terminal needs a consent design first.

### Processes and protocols

- **`AgentChatProcess`** uses `posix_spawn` with its own process group, not `Process` (#1724). `close()`: SIGTERM to the group, SIGKILL
  after 2 s; deinit kills and reaps. Line cap 8 MiB, stderr a 16 KiB ring. A program that closed stdout but lives on dies after 1 s
  (#1714). A child calling `setsid` escapes; outside can't fix it.
- **`AgentRPCChannel`**: updates and answers in one ordered stream. Answered from the reader's thread, a turn ends before its last chunk
  (#1711). A malformed line is one `.failed` event.
- Both clients: failed `start()` closes the program (#1718); a closed client throws `.closed` (#1717); at most 16 permission requests wait,
  more cancelled at once (`maxPendingPermissions`, #1716); "not logged in" → `notSignedIn`.
- **ACP** (protocol 1): `session/new` sends folder, Aere's MCP server, project instructions, servers, plugins and further folders. Settings:
  the agent's `configOptions` or older `models`/`modes`; `current_mode_update` updates the `mode` option in `configOptions` too (not only
  `legacyModeID`), ignoring unknown values.
- **Codex app-server:** Aere's server and key go in `thread/start`'s per-thread config over the pipe: nothing in argv, nothing in `~/.codex`
  (#1712). Starting/reopening sends no approval policy or sandbox; a turn sends them once a permission preset is set, else Codex keeps the
  person's config. `serviceTiers` from `model/list` show as `Speed` (`service_tier`), prepending `Standard` (`default`) when absent, sent on
  `turn/start` only when picked. Approvals honor ordered `availableDecisions` (`acceptWithExecpolicyAmendment`, `applyNetworkPolicyAmendment`,
  `cancel`), else standard three (`accept`/`decline`/`cancel` for `humanCommand`), never dropping reject options; amendments show only if
  their full rule/host fits verbatim on the button. `item/permissions/requestApproval` → card with full `fileSystem`/`network` grants,
  `reason` and turn/chat/decline choices; malformed or cut per #2610. A cancel that comes before the turn has an id goes out once it has one
  (#1719). A command's `item/completed` can come late or never; `thread/backgroundTerminals/list` polling (first after 1.5 s, then less
  often; 2467) ends commands missing twice. `experimentalApi` in `initialize`; what Codex sends the model stays the same (compared on
  0.180.0); a Codex that can't answer stays as it was. Details: `CodexAppServerClient.swift`, #2610.
- `AgentChatLaunch` prints only the names of its variables (#1722).

### A chat's key

`AgentPaneKeys`: one key per chat in memory, only its SHA-256 kept. The agent starts the `aere` helper with it (`AERE_CLIENT_TOKEN`),
attaching to the chat's open `AgentSession` without a consent card. Works only for a program under that client's; a dropped connection
doesn't end the session. A revoked key is refused by name ("This chat has ended."), so a stale helper gets no consent card. Helper stays up,
answers every request with the reason (#1713): tests read the error, not exit code.

### Setting an agent up

From Settings ▸ AI Agents or onboarding, never a chat; onboarding only finishes agents already on the Mac (`setUpAgentsAlreadyHere`). One
task per agent; later presses join it.

- **Everything goes to** `~/Library/Application Support/<app name>/Agent Adapters/`: no sudo, nothing global, no shell profile touched.
- **Versions pinned in source** with reviewed day (`AgentAdapterInstaller.packages`, `packagesReviewed`, `AgentAdapterCopies.reviewed`):
  change both together. npm: `--ignore-scripts --before=<that day>`.
- Downloads: Node (`AgentNodeRuntime`, when the Mac lacks `minimumMajor`), Antigravity (`AgentAntigravityRuntime`), OpenCode
  (`AgentOpenCodeRuntime`); SHA-256 checked before unpacking, one rename into place.
- **Claude Code's copy moves on by itself** (`AgentAdapterCopies`): a chat's models come from the Claude Code inside it. One folder per
  version, used once started; a running chat keeps its own; old ones go at next start, before the first chat.
- **The person's newer `claude`** runs in the adapter instead (`AgentOwnClaudeCode`, `CLAUDE_CODE_EXECUTABLE`) once it opened a chat nobody
  sees and named its models; not with their own adapter or that variable set.
- **Update** (`AgentUpdater`): the person's copy runs its own updater; Aere reinstalls at the pinned build. Running chats keep theirs.
- **Signed out:** the chat links to Settings ▸ AI Agents, where Aere's sheet signs in.
- **A new agent on the Mac** is found without relaunch by its program file alone (`hasNewAgentPrograms`).

## Pane side

| Type | Holds |
|---|---|
| `AgentPaneController` | per window: open/close, chats, sending, keys, menus, history |
| `AgentPaneFeature` | install, quit, monitor Expand, `resetForTests` |
| `AgentPaneView` | pane (`aere.agentPane`): header, transcript, cards, composer |
| `AgentPaneChat` | one chat = pane session + client: start, send, cancel, answers, streaming, rest, wake |
| `AgentPaneTranscript`, `AgentPaneMarkdown`, `AgentPaneStreamingMarkdown` | rows; Markdown answers, rebuilt where changed |
| `AgentPanePermissionCard`, `AgentPaneApprovalPlan`, `AgentPaneQuestionCard`, `AgentPaneCards` | what waits for the person |
| `AgentPaneComposer`, `AgentPaneMenu`, `AgentPaneAttachments`, `AgentPaneContext`, `AgentPaneDrafts`, `ListContinuation` | message box, menus, files, selection, drafts, lists |
| `AgentChatModes`, `AgentChatNames`, `AgentDeletedChats` (`AgentChatMemory.swift`) | remembered per chat id |

### Place and opening

- Docked opposite the sidebar (`BrowserRootView.isAgentPaneOnLeft`). The page card's frame gives up `agentPaneReservation`, covering
  floating sidebar, Split View and Space swipes. `AgentPaneWidth` leaves the page its minimum. One width for all windows: every open pane
  follows except the one dragged (#1745).
- Under tests motion is instant unless `sidebarAnimationOverride` is set.
- ⇧⌘A, View menu, Command Bar, sidebar's Cue button call `toggleAgentPane()`. Private windows refuse. With Agents off the pane offers to
  enable them and starts nothing.
- Opens on the new chat box, last chats under Recent. Side/tab remembered (`aere.agentPane.placement`); as a tab, sidebar row
  `aere.agentChatRow`.
- **× and ⇧⌘A put the pane away; its chats go on.** Closing a chat/window or Agents off ends them: client closed, key revoked, session
  closed. Observers exist only while the pane is open.
- **Agent-opened pages are tabs in the person's sidebar**, never pages inside the pane.
- **Expand:** `AgentPaneFeature.handleExpand` is tried first *inside* the monitor's default handler; replacing it is undone by tests that
  reset it (#1734). Under tests only with `routesExpandUnderTests`.
- **Agents outside the pane** (MCP, command line): rows with Watch, Take over, Stop. Ids only grow while the pane is open, else a press hits
  the wrong row (#1746).

### A turn

- Start: session → own copy if chosen → the folder's `.mcp.json` card → client → `newSession`/`loadSession`.
- **End waits for the last chunk** (`drainEvents`): the client's `.turnEnded` if sent, else a quiet hop, at most `drainLimit` (#1730, #1747).
- Chunks draw once per frame, revealed smoothly (`revealMaxDelay`; off under tests). Thoughts/tool calls fold into one plain-word line
  (`AgentPaneToolText`).
- `displayText` drops bidi, control and format characters except newline, tab and joiners emoji need (#1740). HTML shows as typed; only web
  and mail links work.
- Esc closes an open menu first, then stops the turn and answers every waiting question `.cancelled`. Copilot needs Esc twice.
- One more chat always opens: past `maxAwake` running agents per window, the longest idle rest (`makeRoom`), never one on screen, at work, or
  waiting on a question/message.
- **Failed start returns words and files** to the box (2317), before anything typed since, with **Try again** for the same conversation,
  model, mode and thinking (2322, 2323). Only an agent-written session reopens (`writtenSessionID`).
- Header clock stops with the chat, also when Agents goes off (#1748).

### What goes with a message

- Nothing by itself. The agent reads page, tabs and history via MCP tools behind the usual grants. Only a selection sent from the page goes
  along, once, fenced as untrusted text, with one audit row carrying its size and host, never its text.
- Files copy to a private folder in Caches, sent as the agent takes them: picture, inline text or link (`AgentPaneAttachments`).
- **Page reads race a deadline** (`AgentUserContext.readDeadline`, 3 s), or a hung page locks the box (#1741). Password/text-field checks go
  through shadow roots to the real field (#1742).
- Unsent words stay with their chat, memory only (`AgentPaneDrafts`).
- **Sent reply Ink Tether (`AgentMessageReply.InkTetherLayout`, #2651):** positive spacing (`bubbleGap`, `trailingInset`) keeps the curved
  connector clear of bubbles and short-pill corners on Mac (`AgentPaneQuoteChipView`/`AgentPaneUserRow`) and iPhone/Duo
  (`InkTetherView`/`Bubble`); non-bubble follow-ups keep `plainBodyGap`. Geometry, tests: #2651.

### Settings of a chat

- Agent, model, options and permission chips show only what the agent lists; last pick per agent reused if still offered. A refused change
  says so; old value stays.
- **Permission mode:** each agent has a usual mode for new chats (`AgentPanePermissionDefault.usual`, Auto unless changed), set via "Use for
  new chats" beside a chat menu mode or Settings ▸ AI Agents ▸ "New chats start in". `match` finds the agent's own mode for Auto; without
  one it falls back to accepting edits, never to a mode that asks nothing (Copilot's "autopilot" is one). With "The agent's own default" or
  no match, Aere sets none. A chat pick is for that chat. A never-asking usual mode holds only for chats the person begins at the Mac: one
  begun by an agent, phone, coordinator or plan starts in Auto; one reopened in another mode starts in a mode that asks (`mustAsk`).
- **A mode's symbol** says how freely the agent works (`AgentModeLook`, same on the iPhone): eye, hand, pen, shield, open lock; read from
  the mode's name, unreadable gets none.
- **Codex's modes** are its own `/permissions`: "Ask for approval" and "Auto" both work in Codex's folder, differing only in who answers
  beyond it, the person or Codex's reviewer (`approvalsReviewer`); no reviewer without sandbox. The person's `[sandbox_workspace_write]`
  settings hold in both; a profile's `deny` holds under a policy. Older Codex or an org ruling out the reviewer makes Auto ask the person.
  Profiles (`permissionProfile/list`): org-ruled-out ones gone; the person's own or newer ones appear by name, unreadable by Aere (no symbol,
  not pickable from iPhone; a chat whose profile is gone returns in Read only). New chats start in the config's profile unless a mode was
  picked; Full access ends a profile's `deny` for the thread (0.180.0), so the thread returns to the profile before the next mode goes out. In a profile the config says
  who is asked; a reopened thread answers with its last mode, never the config. Aere's written list counts only with a Codex that doesn't
  know the question. Asking for `:workspace` by name would lose the person's network setting (0.180.0), so its own modes go out as a policy.
  Details: `CodexAppServerClient.swift`, #2480.
- **What the reviewer refuses** (`AgentChatHeld`): card "Codex held this back" with reason and Allow Once, on Mac, iPhone and coordinator
  chat (iPhone opening card: `PhoneText.waiting`). Codex goes on without it, so the card holds no turn. Next person message or quitting Aere
  removes it (stays in the Rust app). Allowed, the review returns as it came (`thread/approveGuardianDeniedAction`); a message lets it retry,
  its reviewer knowing of the yes. Stop takes back an unheard yes; its line says "Taken back". Where the review names only a change's files or
  a tool's name, the button says so ("Allow these files once"). The message is Aere's words only: nothing the agent wrote stands in it. What
  can't be shown whole can't be allowed. (Each kind of refusal was sent back to codex-cli 0.180.0 as
  `testEachKindOfRefusalIsShownWholeAndGoesBack` makes it; `AgentChatHeld.swift`.)
- **A reopened chat returns in its last mode** (`AgentChatModes`), or a Plan chat would return in Auto and act; a never-asking mode isn't
  brought back. Until the agent is in its mode again no message goes (`owedMode`).

### Permission card

- First in, first out, one at a time; an answer ties to its request's id (#1739). End of turn and cancel answer all waiting.
- **Press guard** (`answerGuardDelay`, 0.5 s after it appears or moves), never first responder, no Return/Esc default; counts from when the
  card stands still, also when the pane around it moved (2330).
- Empty arguments show nothing; a climbing file path is written out (`readablePaths`, never for a command); long answers wrap (2321).
- **A numbered row per answer**, the agent's own words, as on a question's card. In a chat too low, answers stand beside each other
  (`isLow`), and only then are command lines cut further.

### A plan to approve

All of a plan can be read, drawn like an answer, before approval. Each agent presents one its own way:

| Agent | Where the plan is | How it is approved | What Aere does |
|---|---|---|---|
| Claude Code | in its question: a `switch_mode` call, `rawInput.plan` | permission request | `AgentChatToolCall.plan`, apart from the short `detail`; `AgentPaneApprovalPlanView` scrolls, the answers always show |
| Codex | an item of its own, `plan`, only in its Plan mode, which Aere doesn't offer | the person writes back | part of the answer, also when a chat from Terminal is opened |
| Antigravity | a file it writes; the answer only links to it | the person writes back | the file's text becomes part of the answer (`ACPClient.showWrittenPlan`), a later change stands at its end |
| OpenCode | the answer | the person writes back | nothing |

- Nothing stays out of sight (`showsAll` in `AgentPaneMarkdownParser.parse`): link targets, HTML and link definitions written out, code wraps,
  no media loads. A plan above 200,000 characters can only be refused.
- A thread's plan is approved in the thread. The coordinator's card has only "Read the plan": "Allow once" would pick one of the agent's ways
  to go on without showing which.
- The iPhone draws it too (`PhoneAsk.Part.plan`). Keeping on planning isn't shown as a failed step, though the agent reports one.

### Earlier chats

- The clock button (`aere.agentPane.history`) lists the agent's OWN sessions, also terminal ones: ACP `session/list` without folder filter,
  Codex `thread/list`. Only when the agent says it can (`canListSessions`, `canLoadSessions`).
- Reopening replays them: `session/load` (id set before the call so no update is lost) or `thread/resume`; then `.historyLoaded`. No policy
  or prompt goes with it.
- **Agents file sessions by folder,** so a chat reopens in the folder it ran in (`AgentChatResumeFolder`). A chat folder of Aere's that is
  gone is made again, empty.
- **A new chat is remembered only once its first message is sent.** Agents write a session with its first prompt; an empty one can't be
  reopened (`AgentPaneLastChat`, `AgentPaneRecentChats`).
- Unreopenable chats show Aere's own copy if any, else a new chat says why.

## Agent commands, as in the terminal

- "/" lists every command the agent sends (`maxListedCommands` only guards against thousands, 2316). ↑ ↓ highlight, Tab fills the
  highlighted or first one, Return fills only a highlighted one and otherwise sends, Esc closes (`commandMenuKey`).
- **A command that shows nothing** gets a line, "OpenCode ran /compact.", with context before and after if known (`commandRanLine`, 2319).
  A command is a listed name or a lone "/word", so a path isn't one (`commandName`).
- **Housekeeping isn't the work:** `/compact`, `/clear` and the like (`housekeepingCommands`) don't name the chat and in a project's thread
  aren't news for the coordinator (`endsQuietCommandTurn`, 2318). Only a turn that ended well and holds back no background work counts.

### Agent commands, as in each terminal

A command is **sent** by the agent, passed on as typed, or **Aere's control** (about the window), or about the terminal itself (themes, vim,
editor, undo, export) and not listed. Lists in code: `AgentPaneAereCommand.entries(for:)`, `CodexAppServerClient.builtinCommands` for
Codex's native calls. Aere's controls, with aliases:

| In Aere | Claude Code | Codex | OpenCode | Antigravity |
|---|---|---|---|---|
| new chat, same agent and folder | clear (reset, new) | new, clear | new, clear | clear (new) |
| earlier chats | resume (continue) | resume | sessions (resume, continue) | resume (switch, conversation) |
| model menu, or that model | model | model | models | model |
| options menu | the agent's own | in model | variants (thinking, effort) | effort (thinking) |
| permission menu, or that mode | permissions (allowed-tools) | permissions | – | permissions |
| usage meter | usage (cost, stats) | usage | usage (stats) | usage (quota) |
| rename the chat | rename | rename | rename | rename |
| one line of status | status | its own | status | status |
| last answer copied | copy | copy | copy | copy |
| Settings ▸ AI Agents | login, logout | logout | connect (login, auth) | logout |
| the "/" menu, filtered | help | – | help | help |
| close the chat | exit (quit) | – | exit (quit, q) | exit (quit) |
| add files | – | mention | – | – |

Copilot has clear, status, copy, help and exit. Codex's native calls: compact, review, mcp, status, goal, fork, `/skills` and the skills
themselves (`$name`).

- **The agent wins a name it shares with Aere.** An alias goes with its command, except those in `keptAliases`.
- An Aere command runs at once and never reaches the agent; text after one taking none stays in the box. In a project `/new` is a new
  thread; the coordinator can't close with `/exit`.
- Codex's own commands refuse files and a selection, which stay in the box.
- **Codex traps:** one process per thread, so after `/fork` the chat rests before the copy opens. `/goal` starts turns of its own
  (`.background(inTurn:)`), ending none of ours. A review's answer comes whole, maybe only in `exitedReviewMode`, from a turn named by
  `rootTurnId`.
- **OpenCode ends a command's turn at once and runs it unseen.** `AgentOpenCodeFollow` reads its store with `opencode api --standalone` until
  the `idle` message after the command's own, at most 30 minutes. Remove when OpenCode streams this over ACP.
- **New skills while a chat runs** (`AgentPaneSkillWatch`; Codex tells by itself): what appears in the agent's skill folders is added,
  Antigravity's marked "In a new chat". Never watches home or a guarded folder (macOS would ask), nor a whole project. What was there at the
  start and not listed stays unlisted: the agent chose that.

## Tools & skills

(In Settings an agent's row opens [Plugins & Skills](agent-plugins.md) since 2026-12-29.) A sheet (`AgentToolsSheetController`,
`aere.agentTools`) from `/mcp` in a chat whose agent lists none. Shows what the agent really has, read and changed through **the agent's own
command line**, never a list of Aere's. Commands and skill folders per agent: headers of `AgentToolsHarnesses.swift` and
`AgentToolsSkills.swift`. Copilot has none.

- OpenCode has no remove command: `AgentToolsConfigEdit` takes that entry out byte for byte, leaving a file that changed meanwhile.
- Commands run in the project or agent config folder, never home (an agent run there looks through it; `AgentToolsProgram.workFolder`).
  Output goes to files, so started servers can't hold Aere. Closing the sheet stops a list or sign-in, never an add or remove.
- Removing asks first, because Undo can't bring a server back. Aere's own server and skills go with Disconnect.

**A folder's `.mcp.json`** (`ClaudeProjectServers`): Claude Code asks in Terminal before starting a folder's servers, so a chat asks too, on a
card before the agent starts, and again on waking if servers came.

- The answer is written only where Claude Code keeps it, the folder's `.claude/settings.local.json` (2328), other keys kept. A file Aere
  created is hidden from git through `.git/info/exclude`, unless git already ignores it.
- **Only the person's own answers count**, never the committed `.claude/settings.json`: a repository could switch its own servers on.
- One answer frees every chat waiting on that folder, and an own copy shares it for identical servers.
- `CLAUDE_CONFIG_DIR` moves Claude Code's files; read them through `AgentToolsServices.claudeDir()`.

## Limits

Stored per chat: answer 60,000 characters, thought 20,000, tool title 300, its input and output 4,000 each, 200 tools per activity row, 50
plan steps, 400 rows (trimmed 100 at a time), 32 waiting questions. Sent: selection 8,000 characters, 10 files of 50 MB, inline pictures
5 MB, text 256 KB. Read: 200 sessions a page, 2,000 replayed Codex items.

Dropped things are said where missing. Trimming rows sends `.reloaded`, or the transcript keeps indexes that no longer match (#1738).

**Gaps:** Anthropic's terms for ACP with a subscription were unsettled in June 2026; the owner checks them before shipping. Copilot chats
and `codex-acp` have no recorded run against the real programs. A very small window keeps a sliver (the page keeps its minimum). Codex's
`thread/list` may omit threads Aere itself started (not checked with a real Codex). Not tested: a real agent flooding the pane, VoiceOver
on queued cards, trackpad drags of the divider.

## Tests

- **`AgentPaneE2ETests`** (`Aere BrowserE2ETests/Features/AgentPane/`), files named for their part. `+PaneProcess` runs the real launcher, key
  and helper; `+PaneQA`, `+ProtocolQAKeys` a hostile agent; quiet commands and Try again in a project are in `+CoordinatorInbox`.
- **Unit tier:** `AgentPaneUnitTests` (also `AgentPaneTerminalCommandsUnitTests.swift`),
  `AgentPaneAgentCommandsUnitTests`, `AgentPanePlanCardUnitTests`, `AgentPaneOptionsMemoryUnitTests`, `AgentPaneStreamingMarkdownUnitTests`,
  `AgentAdapterCopiesUnitTests`, `AgentOwnClaudeCodeUnitTests`, `ListContinuationUnitTests`, `AgentToolsUnitTests`, `AgentProjectServersUnitTests`.
- **Settings:** `AgentSettingsE2ETests` `+ChatSetup`, `+ToolsAndSkills`.
- **Fakes:** `FakePaneChatClient` (`AgentPaneUISupport.swift`), scripted by a tag in the message. `AgentPaneFakeACPAgent.py` and
  `AgentPaneHostileAgent.py` are real child processes, scripted by words in the prompt; their heads list them.
- **With the real Codex,** opt-in with `TEST_RUNNER_AERE_REAL_AGENTS=1`: `+ProtocolRealCodex`, and `+RealPane` with `--real-sites`.
- **Traps:** a send isn't done at Return, so `paneSend` waits for `sentMessages` to grow (#1731). Wait for a page field's value before
  clicking, or keys land in the composer (#1732). Helpers live in `Features/AgentPane/`, not `Harness/` (#1736). An agent started in
  ~/Documents waits on macOS's privacy question: keep test projects in /tmp. `projectContextChanged()` fires on every `ProjectSpaces.didChangeNotification`,
  not only Space switches: profile-replacement branches (`shouldRestartEmptyBox`, `switchedSpaceReplacement`) must stay gated on `isOtherProfile`
  so forks and agent switches preserving an originating `profileID` (`#2415`) are not swapped out during same-profile refreshes (#2650).
