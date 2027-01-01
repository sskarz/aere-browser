# Several agent chats, in real folders (Project Spaces, step 1)

2026-12-13. Sanskar picked direction B, "Project Spaces", for multi-agent work in Aere (research canvas: options A/B/C).
B is built in three steps; this is **step 1**: the pane holds several chats at once, each works in a real folder (or
its own copy of a git project), at most a few run at once, and idle chats rest. Step 2 (a Space with a folder, the
threads in its sidebar, an inbox, `@agent` from the Command Bar) and step 3 (the Lead's MCP tools and skill, "Hand
to…") come later and build on the pieces here.

Rules this follows (owner): Aere provides only UI, skill and MCP and never changes how a harness behaves; no model
names in code; plain-language settings; anything missing is set up for the person without a password.

## What people see

- *(2026-12-16: the chat strip is gone; Sanskar: the sidebar's Chats already lists the chats.)* The pane's header
  names the chat on screen (as in the sidebar) after the agent's logo. You switch chats in the
  sidebar's Chats (or the new chat box's Recent, which lists the open ones with their state: "Working · 6 min",
  "Needs you · Run npm test", "Waiting for memory to free up", "Resting · opens again when you pick it") and
  close one with ⌘W on the Agents side or the row's right-click ▸ Close Chat. *(Before: a strip of chips under the
  header, one per chat, with "+N more" and a × on the chat on screen.)*
- **New Chat** opens the picker for another chat; the chat on screen goes on (an empty chat that isn't
  doing anything ends, as before). A window holds any number of chats: past 8 running agents the idle one used longest ago
  goes to sleep, and a message wakes it.
- **Chats in the sidebar** (2026-12-24) lists every chat outside projects, the one used last first, however old, in the
  sidebar's own scrolling. Opening one to read it doesn't move it. Closed and deleted chats and a project's threads aren't
  listed (`ProjectSpaces.savedChats`). Rows are made as they come into view (`ProjectSectionView.fillChats`).
  Pictures: [top](images/agent-chat-list/01-list-top.png), [end](images/agent-chat-list/02-list-end.png).
- **The chat's name** *(2026-12-25)*: the best there is wins (`AgentChatTitle.Source`): the name the person gave it, the title its
  agent gives it, a short one from the Mac's on-device model, else the first words of its first message, tidied ("can you
  please fix the login page. it…" → "Fix the login page"). While a better one is on its way a small pen stands for it, in the
  header and the sidebar, and then the name writes itself in. A new chat has no name, so its header is empty.
- **No state in the header** *(2026-12-25)*: "ready", "working" and the clock are gone. The working line in the chat, Cue and the
  sidebar say it; VoiceOver has it as the pane's value.
- **Folders are in one place, + ▸ Folder** *(2026-12-29, from a [mockup](https://claude.ai/artifact/9kE7irG2eNYdwTMxgmDdP4); before, a line
  under the message box)*. Nothing under the box or in the header names one; the + menu's Folder tile counts them. The menu
  (`AgentFolderPicker`, menu `workIn`) has the chat's folders on top, ticked, then the ones used last, "Open a Folder…" and a search of
  the folders on this Mac (Spotlight, `AgentFolderFinder`; in the play-tests it found nothing in Documents, most likely because macOS
  hadn't let that copy of Aere see it, so the folders of the profile's projects and earlier chats, and the folders those are in, are matched
  by name too; with nothing found, Return is "Open a Folder…"). It stays open after a pick, and Esc or its arrow goes back a step.
  Aere never picks a folder by itself, and the last one isn't used again unless it is picked (one picked for words that aren't sent
  yet comes back with them).
- **A ticked folder opens its own page** (menu `folder`): for a git project **Own copy** ("You merge it", the default) or **Your files**
  ("Changes them") until its agent has it, without Apple's developer tools an offer of those; Show in Finder; Add to *project* in a project's chat; Remove.
  Only the recent folders and how the agent works there are remembered (`aere.agentPane.recentFolders`, `.workMode`).
- **Any chat takes more folders, also after it started**: plain chats, a project's threads and its coordinator. They are that chat's only.
  One picked while the agent works is dashed and joins with the next message; nothing is said about it in the message.
- **The folder a chat began in stays**: agents keep a session by the folder it ran in. Its page then has "Show in Finder" and "New Chat in
  Another Folder". In a new chat the first folder picked is that one, and one that is removed gives its place to the next.
- **A chat without a folder** works in an empty one of its own (`AgentChatFolders`, `~/.aere/chats/aere-agent-chat-<uuid>`), never among
  the person's files. What its agent makes there stays until the chat is deleted (it was gone with every close before); an empty
  folder goes when the chat closes. Its right-click menu in the sidebar has "Show Files in Finder" once there are some.
  Chats that Aere starts out of sight to ask an agent something (`RemoteHostOptions.startUnseen`) share one that stays
  (`AgentChatFolders.unseen`): Claude Code keeps a folder for every folder it was started in. The list of an agent's earlier chats leaves them out.
- **The pane's ×, ⇧⌘A and the chat tab's ×** put the pane away: chats that were talked in go on (and rest when idle);
  empty ones end. A new chat with something written and not sent is what opens again, else the chat used last. Closing the window, switching Agents off, or `close(animated:)` ends every chat.
- **As many chats and threads work at once as you like.** *(2026-12-29. Before: Settings ▸ "Agents working at once", 1–8.)*

## How it works

- `AgentChatWorkplace` (Agents/Pane/Chats): `none` (an empty folder of its own, `AgentChatFolders`), `sameFolder(url)`, or
  `ownCopy` (project folder, copy, branch, base commit). It only decides the agent's working folder: the process's
  current directory and the folder in ACP `session/new` / codex `thread/start`. **Aere offers no file-system
  capability for it** (`AgentPaneLauncher` makes the client with `projectFolder: nil`), so the agent reads and writes
  with its own tools, exactly as in Terminal.
- **Folders added to a chat** *(2026-12-29)*: `AgentPaneChat.addedFolders` (`AgentChatFolder`, kept with the chat in
  `AgentPaneRecentChats` and, for a project's, in its file). Before a message goes, `joinFolders` makes the copies that are missing and
  gives the agent the whole list as it is now, `AgentChatClient.changeFolders`, in the agent's own way:
  - ACP agents that say they can: `session/resume` with `additionalDirectories`, in the same process. Tried 2026-12-29: Claude Code
    2.1.352 and Antigravity 1.6.5 keep the conversation and read and write there. The answer has the agent's default settings, so the
    chat's model and mode are set again before anyone sees them. Before the first message Claude Code
    has nothing to resume, so it gets `session/new` once more. It is asked to resume first all the same: Antigravity can, and **a folder in
    its `session/new` stays open to that session for good**, also in a new process and whatever later lists say (1.6.5, tried 2026-12-29).
  - Codex: `runtimeWorkspaceRoots` with the next `turn/start` (0.179.0). It keeps a folder until a list without it comes; then its
    sandbox stops writes there.
  - **Taking a folder out starts an ACP agent's program again** (`closeTakenOutFolders`: the chat rests as soon as the agent doesn't work, and the next message wakes it). A
    `session/resume` with a shorter list isn't enough: Antigravity 1.6.5 answers it without an error and reads on in the folder without
    asking. In a new process it asks, and still knows the conversation (tried 2026-12-29). `AgentChatAgentInfo.takesFoldersBack` is
    for those that surely forget it. An answer that is being written goes on, as does what the agent runs in the background; the chat then
    says that the folder is still open to it, and how long.
  - Antigravity opens a folder to its whole process, also to another session in it that never got the folder. So every chat has a program of
    its own, and a new chat's folders go to it with the first message: one taken out before that was never open.
  - An agent that can't gets the folder's path once, with the next message, as a dropped folder is.
  - **Never while a turn runs, nor while something it started still runs**: Claude Code and Antigravity end the turn as "cancelled".
  - "Always allow" in a project doesn't reach an added folder. Taken out, a folder's copy stays until the chat ends, since it may hold
    work; `AgentFolderUse` knows of it.
- **Titles** *(2026-12-25)*: Aere never asks an agent for a title and starts none differently to get one.
  - Agents that name their sessions say so: ACP's `session_info_update` (Claude Code, OpenCode), Codex's `thread/name/updated`, which
    comes only when someone names the thread. They arrive as `AgentChatEvent.title`. Placeholders ("New session - …") and the message
    said again don't count (`AgentChatTitle.fromAgent`).
  - An agent seen to name a chat once is waited for a little (`AgentPaneChat.agentTitleWait`, 6 s); without its title, and at once
    for the others, the on-device model is asked (`AgentChatTitles`, feature `chatTitles`, only with "Use on-device AI" on). Its
    answer must be 2 to 8 words about the message that name nothing the message doesn't.
  - A project's chats and threads keep their own names.
  - Earlier chats, the agent's own list, says the names Aere has; a chat Aere doesn't know has its listed title, or its tidied first
    words where the agent lists the message instead (Codex, `AgentChatSessionSummary.titleIsMessage`).
- `AgentWorktrees`: `git worktree add -b aere/<agent>-<4 hex> <copy> HEAD` into `~/.aere/copies/<project>-<hash>/`
  (`~/.aere-dev/` for Dev builds). Outside the project, and without spaces in the path (Application Support has one,
  which trips some build tools). Git is Homebrew's when present, else Apple's once `xcode-select -p` finds the tools,
  run with `GIT_TERMINAL_PROMPT=0`. When a chat ends: nothing changed → the copy and its branch go; commits only →
  the copy goes, the branch stays (a notice names it); uncommitted changes → closing the chat asks "Keep this chat's
  copy?" (Keep / Delete) and says what is only in it, every other end keeps it and says where. (Review) A copy on no
  branch, or with a merge or rebase half-done, counts as one with changes: its commits would go with it. The notice names
  only branches that have the commits. After the answer the copy is looked at again: one that changed, or that another chat
  needs by now, stays (`AgentCopyEnd`). The question names the branch the copy is on now; for another branch than the chat's
  own the notice says only that the copy was on it, as its commits may be older than the chat. Files an agent leaves in a
  workbench beside its copies are work too: the whole workbench is looked at before anything goes, the question names them,
  and without an answer all of it stays. For a workbench of links only (plain folders) the question speaks of the files the
  agent left, not of a copy, and says the linked folders stay: only the links are ever removed. An agent's settings folder
  there (`.claude`, `.codex`, `.gemini`) that holds nothing but its settings files is the agent's, not the person's (Claude
  Code writes `.claude/settings.local.json` where it starts when a tool is allowed for good): nobody is asked about it and it
  goes with the workbench. Anything else in that folder is asked about with the rest. Who needs a copy is asked in one place, `AgentFolderUse`: chats in windows, and
  chats, threads and projects whose Undo still shows. Tests: `AgentCopyEndUnitTests`. Only folders under the copies folder are ever
  removed. The copy is checked only after the agent's program has ended (at most ~3 s), so a tool still writing as it
  closes can't change it after it was found clean. Which project each copy was made of is remembered
  (`aere.agentPane.copyProjects`, paths only, newest 50): a chat reopened after its copy was removed ("Keep going" or
  the history) gets its copy made again at the same path, on its old `aere/…` branch when that still exists (Claude
  Code keeps a session under the folder it ran in; anywhere else it answers "Resource not found").
  (Beta 26 review) When the copy can't be made again the chat starts without it and the pane says why in one plain
  sentence per cause (`AgentWorktrees.remakeFailureMessage`): no developer tools, the project gone or without commits,
  the old place not one Aere can use (`Failure.cannotRemakeHere`), another chat remaking it (`Failure.remakeInProgress`),
  or "Aere couldn't make this chat's own copy again, so the chat starts without it." for anything git refused. Git's
  own words go to the log (`agent-copies`, private), never into the pane. Test:
  `AgentPaneE2ETests/testPlaytestACopyThatCantBeMadeAgainSaysSoPlainly` (the chat's branch checked out elsewhere).
- **Saved copies** (managing things, part 5; `AgentSavedCopies`, `AgentsCopiesSection`): Settings ▸ AI Agents ▸ More lists
  every copy (and a workbench that stayed for the files beside its copies) still in `~/.aere/copies` and `~/.aere/kept`, with Show in Finder and Remove…. Remove always asks
  and moves that one folder to the Trash; git's record stays, so a copy put back works again. The question says what is only
  in that folder (`AgentCopyContents`): each uncommitted file, also inside new folders, ignored files, commits on no branch,
  a folder that is a project of its own, committed (git then keeps only a pointer to it) or not. "Everything in it is committed" only when every check says so; else "Aere can't
  tell". After the answer git is asked again, and if something changed, so is the person. A copy an open chat uses, or that
  an Undo still needs, can't be removed; one that only may be in use says so. Tests: `AgentSavedCopiesUnitTests`.
- **Deleting a chat** (managing things, part 5; `AgentChatRemoval`): at once with 8 s to undo. It asks first when the agent is at
  work in it: a turn, a question, a message on its way (Undo can't bring that back), or a command in the background (it ends
  when the Undo is over).
  - During the Undo the chat is set aside (`AgentPaneChat.setAside`): its agent stays, also one that is still starting, but
    nothing is sent from it and nothing saves it. Undo doesn't send what waited either; the chat shows it with a line that it
    wasn't sent. Its folders are in use until then, so the launch sweep leaves them.
  - Its session ids are read when the delete is final: a chat deleted while it started has one only later.
  - A project's chat on the same session is never touched; it goes with its project or thread. The other way round too: a
    project's or thread's delete leaves a chat outside projects its row and its session.
  - When more would be lost by the time of the answer than the question said, it asks again (threads and the coordinator too).
  - The agents' own deletes wait in `AgentDeleteQueue` while Agents are off, and go when they are on again or at the next
    launch. An agent that can't start is asked at 3 launches in all (`AgentChatRemoval.startTries`), then the request is
    dropped and that is said once; for a profile that is gone there is one more try only. Agents switched off on the way
    count as no try: nothing more is asked, and what is left stays owed. The agent is started only to delete
    (`startForSessions`): Codex deletes its threads signed out, so it isn't asked whether anyone is signed in.
  Tests: `AgentChatSetAsideUnitTests`, `AgentChatRemovalUnitTests`, `AgentPaneE2ETests+CloseAndDeleteChats`.
- **Quitting Aere** ends every agent program and what it runs (its process group: SIGTERM, ½ s, then SIGKILL;
  `AgentChatProcess.endAllNow` from `prepareForTermination`). Windows get no `windowWillClose` on quit, so this is the
  only end their chats get; copies left behind are tidied at the next launch.
- **Plain words for trouble:** an agent that doesn't answer in time reads "Claude Code didn't answer in time. Try
  again, or check it's signed in." (`AgentChatError.timedOut`, no method names); internal states are plain sentences
  (`.notReady`). An agent that exits while starting is reported by the start itself (a timeout or sign-in wins over
  "The agent stopped"). Messages from the Lead waiting for a chat that fails are dropped with a notice.
- `AgentRunSlots` (app-wide) *(2026-12-29: no limit on how many work at once; the person or a coordinator decides how many to
  start. Before, 1–8 slots by the Mac's memory or a setting)*: every turn starts at once. While macOS reports memory pressure
  (a `DispatchSource` memory-pressure watcher that exists only while a chat is open, reading
  `kern.memorystatus_vm_pressure_level` on each event) chats take turns one at a time: a lone message still starts, a second
  waits ("waiting for memory", `AgentPaneChat.Phase.waiting`), oldest first; a running one is never stopped, and Stop takes a
  waiting message back. macOS sends "normal" only to apps it warned since its last 25 s re-warning round, so a tight reading is
  checked against the kernel's level on each new message and every 5 s while one waits for memory (`recheckKernel`); the same
  check finds memory that is tight before macOS told Aere (it warns its apps one by one).
  (2026-12-19: pressure used to stop every turn and a missed "normal" was never noticed, so a friend's beta 42 sat on "waiting
  for memory" with plenty free.) A project's threads load their agents' programs four at a time (`waitToStart`, each for 10 s
  at most, so one that hangs holds nobody up), and under pressure only while nothing works. What the person
  opens or writes to loads at once; under pressure their message then waits for its turn like any other, where Stop takes it back.
- **What many at once need:** 512 connections to the bridge (`AgentBridgeLimits.maxConnections`) and room for as many open files
  (`AgentOpenFiles.makeRoom`: macOS gives an app 256). Past eight idle agents in a window the ones used longest ago rest.
- **Resting** (`AgentPaneChat.rest()` / `wake()`): a finished or non-stuck reported project thread idle for 45 seconds
  (`threadRestAfter`) closes its agent's program and MCP key so it frees memory promptly; threads waiting on an
  unanswered local question (`ask_person` / open form), a stuck report, or an open agent handoff (`ask_coordinator` /
  `message_thread`, cleared only when that awaited sender replies or the thread resolves), as well as standalone chats
  and idle coordinators, wait 10 minutes (`restAfter`), and a coordinator
  defers resting while any open thread in its project is still working. Chats with background tasks running keep
  `restWithBackgroundAfter` (2 hours). Auto-rest expiry revalidates against the current policy and rearms if the wait
  grew longer. The transcript, browser session and agent tabs stay. Only agents that reopen sessions (`canLoadSessions`),
  and only once the session is on the agent's disk (Claude Code and Codex write it with the first prompt; until then the
  chat stays running). A message, or picking the chat in the sidebar, starts the program again and reopens the session
  with ACP `session/load` / codex `thread/resume`; the replayed transcript is dropped (the chat shows it already) and
  the chat's own picks (model, mode…) are set again. Events of a closed client are never handled (a client generation
  number).
- **A new version of its agent** (2026-12-27, `AgentNewVersions`, `AgentPaneChat.takeNewVersionSoon`): the agents say "please restart",
  and nobody can do that in Aere. Each open chat goes on with the new version by itself, by resting and waking.
  - Who updated it doesn't matter: Update here or on an iPhone, the agent itself, or Terminal. A chat keeps which files its agent was
    started from (`AgentProgramStamp`: the real path, inode, size and date) and compares them right after an update from Aere, and
    whenever it becomes idle.
  - **When nothing goes on in it.** A turn, a question, a permission, a command in the background (with eight seconds for what the agent
    says about it) and queued messages end first. Claude Code and Codex say what they left running. For the others Aere looks for programs
    they started since the chat's first message (`AgentLeftCommands`), but not a helper named after its parent (`opencode-pty`, which
    stays after OpenCode's first command).
    Any other helper that an agent starts late looks like a command, and that chat moves when it next rests. A server started with
    `nohup` is no longer the agent's: it goes on when the chat moves. The chat on
    screen then starts at once, and shows as ready meanwhile. Any other rests, and its next message starts it. A new chat that
    nobody wrote in starts again as it was set.
  - **A version that doesn't start** is found out before any chat closes: it is started once by itself (again after ten minutes, and at every
    Update). The chats keep the program they run, and Update says why. The person's own Claude Code has to open a chat too. For the others
    only the start is tried: a version that starts but can't reopen a chat leaves it resting, and that is said when it is written to.
  - Model, mode and what is typed stay. A pick or a message made meanwhile goes to the new program. A mode the new version doesn't have
    becomes "ask first", never a freer one, and the chat says so. It says so of a model too.
  - Known limit: an agent behind a launcher that stays the same file (Volta, asdf) isn't seen as updated. Its chats move when they next rest.
  - An OpenCode chat whose start makes macOS ask about a saved key never starts by itself: it rests until it is written to.
  - A chat that can't be reopened stays on the version it has ("New chats use it.").
- *(2026-12-16: gone with the chat strip.)* Memory per chat was shown in the chip's tooltip ("Uses about 180 MB").

## Known limits of removing copies

- A project of its own inside an ignored folder isn't seen: commits made there go with a copy that is clean otherwise.
- Commits made on no branch are lost when the agent then goes back to its branch: only git's log of the copy had them, and
  the copy counts as clean.
- Deleting a project runs several git commands for each copy, one copy after another: with many copies the sheet and the
  final delete take a while.

## Fitting steps 2 and 3

- A Project Space attaches a folder to a Space: its threads are chats whose `AgentChatWorkplace` comes from the Space
  instead of the picker. Nothing in `Agents/Pane/Chats/` knows about windows or the pane.
- The Lead's tools (step 3) start and message chats: `AgentPaneController.startChat(_:workplace:)` and
  `AgentPaneChat.send` are the entry points, and `AgentRunSlots` holds them back only while the Mac is short of memory.

## Tests

`AgentPaneE2ETests+SeveralChats.swift`: several chats side by side (the header naming the chat on screen, switching
from Recent, a background chat working, closing one), the pane's × keeping talked-in chats, waiting while memory is short (starting
when the others are done or memory eases, Stop on a waiting message), resting and waking (no
rest before the first message, the transcript not replayed twice, a fresh key for the same session, waking from
Recent), the folder line (none by itself, the menu, recent and gone folders, the search, a started chat's
menu), the agent's title, its own copy on a real git project
(worktree, branch, removal when unused, kept with changes, commits kept on the branch), and no git (Apple's installer
offered). `AgentPaneE2ETests+Playtest.swift`: a removed copy reopened in its copy (`--strict-cwd` fake), quitting
ending the agent's process group, plain timeout wording, closing waiting for the agent (`--slow-exit-write`), the
Lead's queued messages dropped on failure. Verified with fakes for the agents and the real `git`; the real-agent path (Claude Code in a copy) is listed
in the PR.
