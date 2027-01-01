# The Agent pane

A chat with a coding agent beside the page, or as a tab. Aere starts the agent as a child process, talks to it over stdio and draws what
it sends; the agent drives Aere only through its chat's own session. The code is in `Aere AgentKit/` (clients, processes),
`Aere Browser/Agents/Pane/` (`Launch`, `UI`, `Chats`) and `Aere Browser/Agents/Tools/`; each file's header says what it holds and lists its
identifiers.

**Elsewhere:** new chat box, Settings, projects [agents-redesign.md](agents-redesign.md); folders, own copies, several chats, resting,
deleting [agent-chats-and-folders.md](agent-chats-and-folders.md); messages while it works [agent-queue-steer.md](agent-queue-steer.md); the
agent's own questions [coordinator-inbox.md](coordinator-inbox.md) §4; pictures [chat-media.md](chat-media.md); usage
[inkwell.md](inkwell.md), [context-budget.md](context-budget.md); Aere's copy of a chat
[earlier-chat-and-memory.md](earlier-chat-and-memory.md); signing in
[agent-sign-in-sheet-2026-12-16.md](agent-sign-in-sheet-2026-12-16.md); socket and keys [m18-agent-bridge.md](m18-agent-bridge.md); grants and
an agent's tabs [m18-agent-safety.md](m18-agent-safety.md); finding agents [m18-agent-settings.md](m18-agent-settings.md); other Macs,
iPhone [your-machines.md](your-machines.md), [iphone-app.md](iphone-app.md).

Lessons #1711 to #1724, #1730 to #1748, 2316 to 2331 and 2399 in `docs/bugs-and-lessons.md`.

**The rules everything here keeps:**

- **Aere doesn't steer the harness.** It gives the window, its skill and its MCP server, no system prompt, instructions or tool policy. What
  it sets is only what the agent lists and the person picked, in the chat, for a project or in Settings (see "Settings of a chat"). One
  exception, approved by the owner: a Codex project chat gets a fixed role note as developer instructions, and any Codex chat a line about the person's other
  Macs while one lets agents in (`ProjectMCPTools.roleNote`, 2326, 2327, 2521). A project's own instructions, written by the person, go to its agents word for word
  ([project-instructions.md](project-instructions.md)).
- **Someone used to a harness's commands uses them here the same way.** Only the window differs.
- **Nothing runs before it is needed:** no detection before `choices()` is asked, no agent before the pane was opened, none with Agents off.
  Two exceptions after launch: Aere's own copy of Claude Code when it is behind (20 s later), and deletes of chats that an agent still owes.
- **An agent dies with its chat**, and its key with it.
- **Everything an agent sends is untrusted:** capped where it is stored, not where it is drawn (#1737), and shown as text.
- **What the person answers must be there in full** (2399), and an answer goes only to the question that was on screen.
- **Never a key in arguments, `ps`, a log or a config file.**

## Launch side

The pane knows only the contracts: `AgentChatClient` (`AgentChatContracts.swift`), `AgentPaneLaunching` and `AgentPaneSessionKeying`
(`AgentPaneContracts.swift`), reached through `AgentPaneServices.launcher` and `.keys`.

| Agent (`AgentPaneAgentKind`) | Command | Client |
|---|---|---|
| Claude Code | `claude-agent-acp` | `ACPClient` |
| Codex | `codex-acp` if it is on the PATH, else `codex app-server` | `ACPClient`, else `CodexAppServerClient` |
| Antigravity (a stored `gemini` decodes to it) | `agy acp` | `ACPClient` |
| GitHub Copilot | `copilot --acp --stdio` | `ACPClient` |
| OpenCode | `opencode acp` | `ACPClient` |

- **Every agent uses its own login.** Only OpenCode gets keys the person saved in Aere, in its environment, and never over a variable they
  set themselves (`AgentOpenCodeEnvironment`).
- **Environment:** the person's whole login environment (`AgentDetector.readLoginEnvironment`), else the app's own with the login PATH.
- **Which program:** login PATH, then the folders installers use (`AgentDetector`, `alsoSearched`), then Aere's own copy. The person's copy
  always wins. A program from Aere's folder runs with Aere's Node first on its PATH.
- **Working folder:** the chat's, else an empty one of its own (`AgentChatFolders`).
- **`AgentPaneLauncher`** hands out an `AgentPaneDeferredClient`, which looks up its launch in `start()`. Closed meanwhile, it never starts
  (#1721). The launcher keeps weak references, so that switching Agents off can close every client and revoke every key (#1720).
- **No file or terminal capability is offered:** the agent uses its own tools. `ACPClient` can serve `fs/*` inside one folder
  (`AgentChatFileSandbox`, #1715, #1723), but the pane gives it none. A terminal would need a consent design first.

### Processes and protocols

- **`AgentChatProcess`** uses `posix_spawn` with a process group of its own, not `Process` (#1724). `close()` is SIGTERM to the group, then
  SIGKILL after 2 s; deinit kills and reaps. Lines are capped at 8 MiB, stderr is a 16 KiB ring. A program that closed its stdout but lives on
  is killed after 1 s (#1714). A child that calls `setsid` escapes; that can't be fixed from outside.
- **`AgentRPCChannel`** puts updates and answers in one ordered stream. Answered from the reader's thread, a turn ends before its last
  chunk (#1711). A malformed line is one `.failed` event.
- Both clients: a failed `start()` closes the program (#1718), a closed client throws `.closed` (#1717), at most 16 permission requests wait
  and more are cancelled at once (`maxPendingPermissions`, #1716), "not logged in" becomes `notSignedIn`.
- **ACP** (protocol 1): `session/new` sends the folder, Aere's MCP server, a project's instructions, servers, plugins
  and further folders. Settings
  are the agent's `configOptions`, or the older `models` and `modes`; `current_mode_update` updates the `mode` option in `configOptions` too
  (not only `legacyModeID`), ignoring unknown values.
- **Codex app-server:** Aere's server and its key go in `thread/start`'s per-thread config, over the pipe: nothing in argv, nothing in
  `~/.codex` (#1712). Starting or reopening a thread sends no approval policy and no sandbox; a turn sends them once a permission preset is
  set, else Codex keeps the person's config. Live `serviceTiers` from `model/list` show as the `Speed` option (`service_tier`), prepending
  `Standard` (`default`) when absent, and are sent on `turn/start` only when picked (resetting to `default` when switching away from a model
  supporting a sticky tier). Command and file approvals honor Codex's ordered `availableDecisions` (including `acceptWithExecpolicyAmendment`,
  `applyNetworkPolicyAmendment`, and `cancel`, omitting any amendment whose full rule/host can't be shown verbatim on the button), falling back
  to the standard three choices (or `accept`/`decline`/`cancel` for `humanCommand`) when absent. The card never drops reject options.
  `item/permissions/requestApproval` shows a permission card displaying the full `fileSystem`/`network` grants alongside any `reason`, with
  turn/chat/decline choices (empty, malformed, or overflowed requests reply empty; oversized/cut requests present a decline-only card). A cancel
  that comes before the turn has an id goes out once it has one (#1719).
  A command's `item/completed` can come late (after the next step, or after the turn) or not at all, so while commands stand open
  `CodexAppServerClient` asks `thread/backgroundTerminals/list` which still run (first after 1.5 s, then less and less often) and ends
  those that were missing twice (2467). That needs `experimentalApi` in `initialize`; what Codex sends the model stays the same (compared
  on 0.180.0). A Codex that can't answer is left as it was.
- `AgentChatLaunch` prints only the names of its variables (#1722).

### A chat's key

`AgentPaneKeys` makes one key per chat, in memory, only its SHA-256 kept. The agent starts the `aere` helper with it (`AERE_CLIENT_TOKEN`),
which attaches to the chat's open `AgentSession` without a consent card. It works only for a program under that client's, and a dropped
connection doesn't end the session. A revoked key is refused by name ("This chat has ended."), so that a stale helper gets no consent card.
The helper stays up and answers every request with the reason (#1713): tests read the error, not an exit code.

### Setting an agent up

From Settings ▸ AI Agents or onboarding, never from a chat; onboarding only finishes agents already on the Mac (`setUpAgentsAlreadyHere`).
One task per agent, later presses join it.

- **Everything goes to** `~/Library/Application Support/<app name>/Agent Adapters/`: no sudo, nothing global, no shell profile touched.
- **Every version is pinned in source** with the day it was reviewed (`AgentAdapterInstaller.packages`, `packagesReviewed`,
  `AgentAdapterCopies.reviewed`): change both together. npm runs with `--ignore-scripts --before=<that day>`.
- Node (`AgentNodeRuntime`, when the Mac has none of `minimumMajor`), Antigravity (`AgentAntigravityRuntime`) and OpenCode
  (`AgentOpenCodeRuntime`) are downloads. The SHA-256 is checked before unpacking, then one rename puts them in place.
- **Claude Code's copy moves on by itself** (`AgentAdapterCopies`), because the models a chat lists come from the Claude Code inside it. One
  folder per version, used only once it has started; a running chat keeps its own; old ones go at the next start, before the first chat.
- **The person's newer `claude`** runs in the adapter instead (`AgentOwnClaudeCode`, `CLAUDE_CODE_EXECUTABLE`) once it has opened a chat
  nobody sees and named its models. Not when they have their own adapter or set that variable.
- **Update** (`AgentUpdater`): the person's copy runs its own updater, Aere's is installed again at the pinned build. Running chats keep theirs.
- **Signed out:** the chat says so with a link to Settings ▸ AI Agents, where Aere's own sheet signs in.
- **A new agent on the Mac** is found without a relaunch, by its program file alone (`hasNewAgentPrograms`).

## Pane side

| Type | Holds |
|---|---|
| `AgentPaneController` | one per window: open and close, its chats, sending, keys, menus, history |
| `AgentPaneFeature` | install, quit, the monitor's Expand, `resetForTests` |
| `AgentPaneView` | the pane (`aere.agentPane`) with header, transcript, cards and composer |
| `AgentPaneChat` | one chat = one pane session + one client: start, send, cancel, answers, streaming, rest and wake |
| `AgentPaneTranscript`, `AgentPaneMarkdown`, `AgentPaneStreamingMarkdown` | the rows; answers as Markdown, rebuilt only where they changed |
| `AgentPanePermissionCard`, `AgentPaneApprovalPlan`, `AgentPaneQuestionCard`, `AgentPaneCards` | what waits for the person |
| `AgentPaneComposer`, `AgentPaneMenu`, `AgentPaneAttachments`, `AgentPaneContext`, `AgentPaneDrafts`, `ListContinuation` | the message box, its menus, files, the selection, unsent words, lists |
| `AgentChatModes`, `AgentChatNames`, `AgentDeletedChats` (`AgentChatMemory.swift`) | what Aere remembers about a chat by its id |

### Place and opening

- Docked on the side away from the sidebar (`BrowserRootView.isAgentPaneOnLeft`). The page card's frame just gives up `agentPaneReservation`,
  so floating sidebar, Split View and Space swipes need no case of their own. `AgentPaneWidth` leaves the page its minimum. One width for all
  windows: every open pane follows, except the one being dragged (#1745).
- Under tests the motion is instant unless `sidebarAnimationOverride` is set.
- ⇧⌘A, the View menu, the Command Bar and the sidebar's Cue button all call `toggleAgentPane()`. Private windows refuse. With Agents off
  the pane offers to turn them on and starts nothing.
- It opens on the new chat box, with the last chats under Recent. Side or tab is remembered (`aere.agentPane.placement`); as a tab it is
  the sidebar row `aere.agentChatRow`.
- **× and ⇧⌘A put the pane away; its chats go on.** Closing a chat or its window, or Agents off, ends them: client closed, key revoked,
  session closed. Observers exist only while the pane is open.
- **Pages an agent opens are tabs in the person's sidebar**, never pages inside the pane.
- **Expand:** `AgentPaneFeature.handleExpand` is tried first *inside* the monitor's default handler. Replacing the handler would be undone
  by tests that reset it (#1734). Under tests only with `routesExpandUnderTests`.
- **Agents outside the pane** (MCP, command line) are rows with Watch, Take over and Stop. Their ids only grow while the pane is open, else a
  press hits the wrong row (#1746).

### A turn

- Start: session → own copy if chosen → the folder's `.mcp.json` card → client → `newSession` or `loadSession`.
- **The end waits for the last chunk** (`drainEvents`): for the client's `.turnEnded` marker if it sends one, else for a quiet hop, at most
  `drainLimit` (#1730, #1747).
- Chunks are drawn once per frame and revealed smoothly (`revealMaxDelay`; off under tests). Thoughts and tool calls fold into one line in
  plain words (`AgentPaneToolText`).
- `displayText` drops bidi, control and format characters, except newline, tab and the joiners emoji need (#1740). HTML shows as typed; only
  web and mail links work.
- Esc closes an open menu first, then stops the turn and answers every waiting question `.cancelled`. Copilot needs Esc twice.
- One more chat always opens: past `maxAwake` running agents in a window the longest idle ones rest (`makeRoom`), never one on screen, at
  work, or with a question or message waiting.
- **A failed start gives the words and files back** to the box (2317), before anything typed since, with **Try again**: the same
  conversation, model, mode and thinking (2322, 2323). Only a session the agent has written is reopened (`writtenSessionID`).
- The header's clock stops with the chat, also when Agents goes off (#1748).

### What goes with a message

- Nothing by itself. The agent reads page, tabs and history through its MCP tools, behind the usual grants. Only a selection the person
  sends from the page goes along, once, fenced as untrusted text, with one audit row that has its size and host, never its text.
- Files are copied to a private folder in Caches and go as what the agent takes: picture, inline text or link (`AgentPaneAttachments`).
- **Page reads race a deadline** (`AgentUserContext.readDeadline`, 3 s), or a hung page locks the box for good (#1741). The check for
  password and text fields goes through shadow roots to the real field (#1742).
- Unsent words stay with the chat they were typed for, in memory only (`AgentPaneDrafts`).
- **Sent reply Ink Tether (`AgentMessageReply.InkTetherLayout`, #2651):** On Mac (`AgentPaneQuoteChipView` / `AgentPaneUserRow`) and iPhone/Duo (`InkTetherView` / `Bubble`), the `24 × 25 pt` curved connector's round-capped lower stem (`y = 23.6`, `lineWidth = 1.65` → painted bottom `24.425 pt`) uses positive spacing (`bubbleGap = 2 pt`, yielding `2.575 pt` painted clearance at 1× and `>= 2.239 pt` across Mac zoom `0.75×–2.0×`) instead of the old `-5 pt` negative overlap. `trailingInset = 20 pt` places the stem centerline `25.8 pt` from the bubble edge so it clears rounded and continuous short-pill corners (e.g., `"Yes publish it"`), while non-bubble follow-ups keep `plainBodyGap = 4 pt`.

### Settings of a chat

- Agent, model, options and permission chips show only what the agent lists. The last pick per agent is used again if it is still offered.
  A refused change says so and the old value stays.
- **Permission mode:** each agent has a usual mode for new chats, one of its own (`AgentPanePermissionDefault.usual`, Auto unless changed), picked with
  "Use for new chats" beside a mode in the chat's menu or in Settings ▸ AI Agents ▸ "New chats start in". `match` finds the agent's own mode for
  Auto; without one it falls back to accepting edits, never to a mode that asks nothing (Copilot's "autopilot" is one).
  With "The agent's own default", or when nothing fits, Aere sets none. A pick in a chat is for that chat. A usual mode that never asks holds only
  for chats the person begins at the Mac: one begun by a phone, a coordinator or a plan starts in Auto (`mustAsk`).
- **A mode's symbol** says how freely the agent works (`AgentModeLook`, the same on the iPhone): eye, hand, pen, shield, open lock. It is read off the
  mode's name; one Aere can't read has none.
- **Codex's modes** are its own `/permissions`: "Ask for approval" and "Auto" both keep it in its folder and differ in who answers what it wants
  beyond that, the person or Codex's own reviewer (`approvalsReviewer`). Codex has no reviewer without its sandbox. The person's own `[sandbox_workspace_write]`
  settings hold in both, and what a profile of theirs keeps out (`deny`) Codex goes on keeping out under a policy. With an older Codex, or an
  organization that rules the reviewer out, Auto asks the person. Which modes there are comes from Codex (`permissionProfile/list`): one the
  organization rules out is gone, and the person's own profiles, or one Codex gets later, are in the menu under their names. Aere can't tell
  what those allow, so they have no symbol and can't be picked from an iPhone, and a chat whose profile is gone comes back in Read only.
  New chats start in the profile that the person's config names, unless they picked a mode for Codex. Full access ends a profile's `deny` for the thread
  (0.180.0), so the thread is put back into the profile before the next mode goes out.
  In a profile the person's config says who is asked: a reopened thread answers with the mode it was in last, so that is never taken for the config. Aere's written list counts only with a Codex that doesn't know the question.
  Asking for Codex's `:workspace` by name would lose the person's network setting (0.180.0), so its own modes go out as a policy.
- **What the reviewer refuses** (`AgentChatHeld`) comes as a card, "Codex held this back", with the reason and Allow Once, on the Mac, the iPhone and
  in the coordinator's chat. (In a chat on the iPhone the card that opens it says so too: `PhoneText.waiting`.) Codex goes on without it, so the card holds no turn; the person's next message takes it away, and so does quitting Aere (in the Rust app it stays). Allowed, the review goes back to
  Codex as it came (`thread/approveGuardianDeniedAction`), and a message lets it try that one thing again. Its reviewer still looks at it, knowing of the yes. Stop takes a yes back that Codex hasn't heard yet; its line then says "Taken back".
  Of a change that review names only the files, and of a tool only its name: the button says so ("Allow these files once").
  That message is in Aere's own words: Codex's reviewer takes what the person says as leave, so nothing the agent wrote may stand in it. What can't be shown
  whole can't be allowed. (Each kind of refusal was sent back to codex-cli 0.180.0 as `testEachKindOfRefusalIsShownWholeAndGoesBack` makes it.)
- **A usual mode that never asks** is for chats the person begins at the Mac. One an agent or a phone began, and one opened again that was in another mode,
  starts in a mode that asks (`mustAsk`).
- **A reopened chat comes back in the mode it was in** (`AgentChatModes`), or a chat in Plan would come back in Auto and act. A mode that
  never asks isn't brought back. Until the agent is in its mode again no message goes (`owedMode`).

### Permission card

- First in, first out, one at a time; an answer is tied to its request's id (#1739). End of turn and cancel answer all that wait.
- **Press guard** (`answerGuardDelay`, 0.5 s after it appears or moves), never first responder, no Return or Esc default. The guard counts from
  when the card stands still, also when the pane around it moved (2330).
- Empty arguments show nothing; a file's path that climbs is written out (`readablePaths`, never for a command); long answers wrap (2321).
- **A numbered row per answer,** the agent's own words, as on a question's card. In a chat too low for them the answers stand beside each
  other (`isLow`), and only then are the command's lines cut further.

### A plan to approve

All of a plan can be read, drawn like an answer, before it is approved. Each agent presents one its own way:

| Agent | Where the plan is | How it is approved | What Aere does |
|---|---|---|---|
| Claude Code | in its question: a `switch_mode` call, `rawInput.plan` | permission request | `AgentChatToolCall.plan`, apart from the short `detail`; `AgentPaneApprovalPlanView` scrolls, the answers always show |
| Codex | an item of its own, `plan`, only in its Plan mode, which Aere doesn't offer | the person writes back | part of the answer, also when a chat from Terminal is opened |
| Antigravity | a file it writes; the answer only links to it | the person writes back | the file's text becomes part of the answer (`ACPClient.showWrittenPlan`), a later change stands at its end |
| OpenCode | the answer | the person writes back | nothing |

- Nothing stays out of sight (`showsAll` in `AgentPaneMarkdownParser.parse`): link targets, HTML and link definitions are written out, code
  wraps, no media loads. A plan above 200,000 characters can only be refused.
- A thread's plan is approved in the thread. The coordinator's card has only "Read the plan": its "Allow once" would pick one of the agent's
  ways to go on without showing which.
- The iPhone draws it too (`PhoneAsk.Part.plan`). Keeping on planning isn't shown as a failed step, though the agent reports one.

### Earlier chats

- The clock button (`aere.agentPane.history`) lists the agent's OWN sessions, also those from a terminal: ACP `session/list` without a folder
  filter, Codex `thread/list`. Only when the agent says that it can (`canListSessions`, `canLoadSessions`).
- Reopening replays them: `session/load`, whose id is set before the call so that no update is lost, or `thread/resume`; then
  `.historyLoaded`. No policy or prompt goes with it.
- **Agents file sessions by folder,** so a chat reopens in the folder it ran in (`AgentChatResumeFolder`). A chat folder of Aere's that is
  gone is made again, empty.
- **A new chat is remembered only once its first message is sent.** Agents write a session with its first prompt; an empty one can't be
  reopened (`AgentPaneLastChat`, `AgentPaneRecentChats`).
- What can't be reopened shows Aere's own copy if there is one, else a new chat says why.

## Agent commands, as in the terminal

- "/" lists every command the agent sends (`maxListedCommands` only guards against thousands, 2316). ↑ ↓ highlight, Tab fills in the
  highlighted or first one, Return fills in only a highlighted one and otherwise sends, Esc closes (`commandMenuKey`).
- **A command that shows nothing** gets a line, "OpenCode ran /compact.", with the context before and after if known (`commandRanLine`,
  2319). A command is a listed name or a lone "/word", so a path isn't one (`commandName`).
- **Housekeeping isn't the work:** `/compact`, `/clear` and the like (`housekeepingCommands`) don't name the chat, and in a project's thread
  they aren't news for the coordinator (`endsQuietCommandTurn`, 2318). Only a turn that ended well and holds back no background work counts.

### Agent commands, as in each terminal

A command is **sent** by the agent and passed on as typed, or **Aere's control** when it is about the window, or it is about the terminal
itself (themes, vim, editor, undo, export) and not listed. The lists are in code: `AgentPaneAereCommand.entries(for:)`, and
`CodexAppServerClient.builtinCommands` for Codex's native calls. Aere's controls, with aliases:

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

Copilot has clear, status, copy, help and exit. Codex's native calls: compact, review, mcp, status, goal, fork, `/skills` and the skills themselves (`$name`).

- **The agent wins a name it shares with Aere.** An alias goes with its command, except those in `keptAliases`.
- An Aere command runs at once and never reaches the agent; text after one that takes none stays in the box. In a project `/new` is a new
  thread, and the coordinator can't be closed with `/exit`.
- Codex's own commands refuse files and a selection, which stay in the box.
- **Codex traps:** one process per thread, so after `/fork` the chat rests before the copy opens. `/goal` starts turns of its own
  (`.background(inTurn:)`), which end none of ours. A review's answer comes whole, maybe only in `exitedReviewMode`, from a turn named by
  `rootTurnId`.
- **OpenCode ends a command's turn at once and runs it unseen.** `AgentOpenCodeFollow` reads its store with `opencode api --standalone` until
  the `idle` message after the command's own, at most 30 minutes. Remove it when OpenCode streams this over ACP.
- **New skills while a chat runs** (`AgentPaneSkillWatch`; Codex tells by itself): what appears in the agent's skill folders is added,
  Antigravity's marked "In a new chat". It never watches the home folder or a guarded one (macOS would ask), nor a whole project. What was
  there at the start and not listed stays unlisted: the agent chose that.

## Tools & skills

(In Settings an agent's row opens [Plugins & Skills](agent-plugins.md) since 2026-12-29.) A sheet (`AgentToolsSheetController`, `aere.agentTools`) from `/mcp` in a chat whose agent lists none. It
shows what the agent really has, read and changed through **the agent's own command line**, never a list of Aere's. The commands and skill
folders per agent are in the headers of `AgentToolsHarnesses.swift` and `AgentToolsSkills.swift`. Copilot has none.

- OpenCode has no remove command: `AgentToolsConfigEdit` takes that one entry out, byte for byte, and leaves a file that changed meanwhile.
- Commands run in the project or the agent's config folder, never in the home folder, which an agent run there looks through
  (`AgentToolsProgram.workFolder`). Their output goes to files, so a server they start can't hold Aere. Closing the sheet stops a list or a
  sign-in, never an add or remove.
- Removing asks first, because Undo can't bring a server back. Aere's own server and skills go with Disconnect.

**A folder's `.mcp.json`** (`ClaudeProjectServers`): Claude Code asks in Terminal before it starts a folder's servers, so a chat asks too, on
a card, before the agent starts, and again on waking if servers came.

- The answer is written only where Claude Code keeps it, the folder's `.claude/settings.local.json` (2328), every other key kept. A file Aere
  created is hidden from git through `.git/info/exclude`, unless git ignores it already.
- **Only the person's own answers count**, never the committed `.claude/settings.json`: a repository could switch its own servers on.
- One answer frees every chat that waits on that folder, and an own copy shares it for the servers that are the same.
- `CLAUDE_CONFIG_DIR` moves Claude Code's files; read them through `AgentToolsServices.claudeDir()`.

## Limits

Stored per chat: an answer 60,000 characters, a thought 20,000, a tool's title 300, its input and its output 4,000 each, 200 tools per
activity row, 50 plan steps, 400 rows (trimmed 100 at a time), 32 waiting questions. Sent: a selection of 8,000 characters, 10 files of
50 MB, pictures inline to 5 MB, text to 256 KB. Read: 200 sessions a page, 2,000 replayed Codex items.

What is dropped is said where it is missing. Trimming rows sends `.reloaded`, or the transcript keeps indexes that no longer match (#1738).

**Gaps:** Anthropic's terms for ACP with a subscription were unsettled in June 2026; the owner checks them before shipping. Copilot chats
and `codex-acp` have no recorded run against the real programs. In a very small window the pane keeps a sliver, because the page keeps its
minimum. Codex's `thread/list` may leave out threads that Aere itself started (not checked with a real Codex). Not tested: a real agent
flooding the pane, VoiceOver on queued cards, trackpad drags of the divider.

## Tests

- **`AgentPaneE2ETests`** (`Aere BrowserE2ETests/Features/AgentPane/`), files named for their part. `+PaneProcess` runs the real launcher, key
  and helper; `+PaneQA`, `+ProtocolQAKeys` a hostile agent; quiet commands and Try again in a project are in `+CoordinatorInbox`.
- **Unit tier:** `AgentPaneUnitTests` (also `AgentPaneTerminalCommandsUnitTests.swift`), `AgentPaneAgentCommandsUnitTests`,
  `AgentPanePlanCardUnitTests`, `AgentPaneOptionsMemoryUnitTests`, `AgentPaneStreamingMarkdownUnitTests`, `AgentAdapterCopiesUnitTests`,
  `AgentOwnClaudeCodeUnitTests`, `ListContinuationUnitTests`, `AgentToolsUnitTests`, `AgentProjectServersUnitTests`.
- **Settings:** `AgentSettingsE2ETests` `+ChatSetup`, `+ToolsAndSkills`.
- **Fakes:** `FakePaneChatClient` (`AgentPaneUISupport.swift`), scripted by a tag in the message. `AgentPaneFakeACPAgent.py` and
  `AgentPaneHostileAgent.py` are real child processes, scripted by words in the prompt; their heads list them.
- **With the real Codex,** opt-in with `TEST_RUNNER_AERE_REAL_AGENTS=1`: `+ProtocolRealCodex`, and `+RealPane` with `--real-sites`.
- **Traps:** a send isn't done at Return, so `paneSend` waits for `sentMessages` to grow (#1731). Wait for a page field's value before the
  next click, or its keys land in the composer (#1732). Helpers live in `Features/AgentPane/`, not `Harness/` (#1736). An agent started in
  ~/Documents waits on macOS's privacy question: keep test projects in /tmp. `projectContextChanged()` fires on every `ProjectSpaces.didChangeNotification`,
  not only Space switches: profile-replacement branches (`shouldRestartEmptyBox`, `switchedSpaceReplacement`) must stay gated on `isOtherProfile`
  so forks and agent switches preserving an originating `profileID` (`#2415`) are not swapped out during same-profile refreshes (#2650).
