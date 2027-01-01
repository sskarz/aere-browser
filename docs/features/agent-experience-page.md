# Agent experience PR A: the project page (2026-12-15)

The first of four PRs that build `docs/design/agent-experience/design.md` (mockups 01–09 and 16 in
`docs/design/agent-experience/mockups/`). This PR covers the page, the header, the right panel and what goes away. Delete
(PR B), artifacts (PR C) and comments (PR D) come later; the seams for them are noted below.

## The page

On the Agents side, a project's page fills the window to the right of Aere's sidebar. It has one 56 pt header across the
centre, the coordinator chat (the chat region never gets narrower than 420 pt), and the right panel.

(2026-12-16, `docs/design/project-page-claude/`) The chat and the panel are one connected page: the transcript's scroll
view is the whole chat side, so the wheel works in the margins and the scroller sits at the panel's edge, while the text
and the composer keep one centred column of at most 880 pt with 48 pt margins (`AgentPaneView.PageColumn`). The panel is
a sheet of card paper, and one rule runs under both headers.

### How a chat is drawn (the roomier page 2026-12-22, every chat 2026-12-23)

Every agent chat has the project page's look: the coordinator, threads, a plain chat in its own tab or beside a web page,
and a chat on another Mac. `AgentPaneStyle` holds every number, and only the measures differ with the room there is:
`page` (a chat that fills the page), `panel` (a thread in the panel) and `side` (beside a web page).
`AgentPaneView.refreshStyle` picks one, and a chat that moves is drawn anew in place. Change a number or a drawing there and
every chat gets it: don't add a look for one kind of chat.

- **Space says what belongs together**: 36 pt between the person's message and the next thing (30 in the panel, 28 beside a
  page), 8 pt between an answer and its own grey line, 12 to 24 inside a long answer.
- **Text**: 15 pt with 5 pt between lines, code 13 pt (14, 4 and 12.5 beside a page), and answers never wider than 760 pt,
  though the column may be 880.
- **One grey line per answer**: the steps next to a passing note open from the note's line ("Fix the footer · 2 steps").
  Steps without a note keep a line of their own.
- **Outlines** are for the message box and for a card that waits for the person. Everything that only says something (code,
  the plan, queued messages, files, artifact cards) is a soft field (`AgentPaneStyle.drawField`). The person's messages are a
  flat tint: the project's stamp colour, or neutral outside a project.
- **The message box**: the four choices are plain words, and stay on one line while they can. With less room they say less, in
  this order (`AgentPaneComposerView.barPlan`): the thinking level alone ("High", "Med"; "Think" for the agent's default),
  the agent's logo alone, the model without its provider ("MiMo-V2.6-Flash" for "OpenCode / MiMo-V2.6-Flash"), then
  less space between them, then the model's name cut with "…", down to 64 pt. Under that they take a second line, still in short words, never a third. The box
  keeps its height when Send appears beside Stop. The whole words are in the tooltips and for VoiceOver.
- **"Stopped."** stands right under the message it stopped, at its right edge.
- **A plain chat's header** (`AgentPaneView`): in a tab one 56 pt row like the project's (name, usage ring,
  history, to the side, +, ×), beside a page one of 50 pt. *(2026-12-25)* No folder and no state in it: the folder is under the message
  box ([agent-chats-and-folders.md](agent-chats-and-folders.md)), the working line and Cue say what the agent does.
- **A new chat** in a tab: the heading, a 640 pt box and Recent, centred.

The why, measured against another app's project page, is in the "roomier project page" canvas; the other chats are in
"New look for every agent chat".

`ProjectDeskView` (`ProjectSides.swift`) lays it out:

- **Header**: `ProjectPageHeaderView` (`ProjectPageHeader.swift`).
- **Panel**: `ProjectThreadsPanel` (`ProjectThreadsPanel.swift`), docked at the right edge.
- **Archived strip**: `ProjectArchivedStrip`, only while the project is archived.
- **Chat**: the Agent pane, below the header.

The window side lives in `BrowserWindowController+ProjectPage.swift`. It wires the header and panel, refreshes them from
the open project, and handles ⌥⌘P / ⌥⌘F and Esc / ⌘[.

### When it shows (2026-12-16)

A lit project row means this page is on screen:

- Pressing the row always shows the project's one coordinator chat: the live one, or the saved one with its history.
  Reopening the last conversation is only for plain chats.
- The page fills the window on the Agents side wherever the person keeps the agent pane elsewhere
  (`aere.agentPane.placement`, set by the pane's "Open as a tab"). Leaving the Agents side puts the pane back there,
  with the chat the person had in it (not the coordinator).
- Aere opening, a new window and a switch of Space show the page when that Space has a project open
  (`showAgentsPageSoon`), unless a tab is asked for by name (⌃Tab, a notification, a search result).
  With no project open the Agents side shows the chat that Space had last in this window, else a new one. ⌘J does too, but a
  chat opened, picked or written to beside the page in that Space goes over with it (one that only came along from another
  Space doesn't). ⌘W there shows another chat of the same Space, else a new one; × goes to the Tabs side.
- One coordinator, one window: a second window on the same project has the page too, says "The coordinator is open in
  another window" and starts no agent by itself (+ still starts a thread there).
- The sidebar follows the chat on screen (`agentsSideFollows`): a plain chat closes the project. The strip of chats over a plain
  chat never lists a project's chats.
- A thread that ends, or is deleted, on the page gives way to the coordinator. ⌘W closes the project; ⇧⌘A goes to the Tabs side.

### Header (`aere.project.header.*`)

- **Left side**: the stamp, then name ⌄ (`.menu`, opens the project menu). Double-click the name to rename it in place
  (`.rename`, Return keeps it, Esc cancels).
- **Right side**: "! Needs you · n" (`.needsYou`, only while a thread waits) and, only while the panel is hidden, the
  panel button (`.panel`, ⌥⌘P). While the panel shows, the button is in the panel's own band.
- **No ×** (2026-12-16): the sidebar and ⌘W leave the project.
- A thread never changes this row: it opens in the panel ("Threads open in the panel").
- **What the row no longer has**: "Coordinator · <agent>", folder chips, the mode chip, the status word, history, expand
  and +. When a project's page is on screen, the pane's own title row is hidden.

### Project menu

The menu has Rename… (`aere.menu.project.rename`, the name field in place), Change Icon… (`.icon`, the icon popover),
Folders… (`.folders`, the project's settings), Mute Notifications (`aere.menu.muteProject`) and Archive (`.archive`;
Unarchive `.unarchive` when archived).

These items are gone:

- Change coordinator agent… (the composer's agent chip does it).
- Show threads that finished (the panel's Resolved group).
- Things threads may do without asking… (the project's settings).

`BrowserWindowController+Projects.swift` marks where Delete project… goes (PR B).

### The right panel

- **Width**: 488 pt by default, 420 while the page is under 1,260 pt wide (a laptop with the sidebar open) and nobody has
  chosen a width. Drag its left edge to resize it from 320 to 600 pt. Each window keeps its own width and
  shown state. New windows start from `aere.projects.panelWidth` and `aere.projects.panelShown`.
- **Tab row**: 56 pt, in the header band. "Threads" (`aere.threads.tab.threads`) and "Context"
  (`aere.threads.tab.context`), with the selected one underlined in red. Then + (`aere.threads.newThread`),
  ⤢ (`aere.threads.expand`: the panel fills the page; ⤡ puts it back beside the chat) and the panel button
  (`aere.threads.panel`, hides it).
- **The New thread card** (`aere.threads.newThread.card`) opens from +. It has a task field (`.task`, "What should this
  thread do?"), the agent chip (`.agent`, last used) and Start (`.start`). Return starts, Shift-Return adds a line (the next
  number in a list, as in the composer), and Esc closes the card.
  - Start calls `ProjectMCPTools.startThread(…, byCoordinator: nil)`, the same path `start_thread` takes, from the
    person.
- **Search** (`aere.threads.search`, "Search threads and artifacts", ⌥⌘F).
  - **Matching**: case- and accent-insensitive, and every word must match. The fields searched are the title and id,
    the status line, the latest report, the first task, the agent name, PR numbers and the branch.
  - **Results**: one list ordered by last change, Resolved threads included. Matched words get a red underline.
  - **No match**: "Nothing matches “foo”." (`aere.threads.noMatch`) and Clear (`.noMatch.clear`).
  - **Esc**: the first Esc clears the field, the next returns focus to the composer.
  - **Index**: the search index is rebuilt when the rows change. Typing is debounced 120 ms and the match runs off the
    main thread (`ProjectThreadsSearch`).
- **Filter** (`aere.threads.filter`, beside the search, 2026-12-22): Everything, New Since You Looked, With a Pull Request,
  With an Artifact, then each agent when there are two or more. It looks through Resolved too, and a search looks only
  through what it keeps.
- **Groups**: Needs you, Ready for review, Working, Idle and Resolved (`aere.threads.group.<key>`). Empty groups are hidden.
  - **Ready for review** (2026-12-22): a thread at rest that finished since the person last looked at it, or whose pull
    request is still open or a draft (`ProjectThreadsModel.waitsForReview`). The 20 newest resting threads' pull requests are asked about at most
    every ten minutes (`askForPullStates`), so a row that isn't on screen moves too. A finish nobody looked at is kept with the
    thread (`ProjectChatRecord.isUnseen`), so it still waits here after a relaunch. Threads saved before that was kept count as seen.
  - **Resolved** starts folded, and opens by itself while it is the only group.
  - **Show more** (`aere.threads.more.<key>`): Ready for review, Idle and Resolved list six threads, then the rest on a
    press, or on ↓ from the last row. What needs the person or works now is always listed whole.
  With no threads at all, the panel shows "Threads the coordinator starts show up here." and a New
  thread button (`aere.threads.empty`).
- **Rows** (`aere.threads.row.N`): an `NSTableView` with row reuse (`ProjectThreadsRowView`).
  - **Line 1**: the status glyph, the title, a blue dot while it has something the person hasn't seen, the agent's logo and
    the time. Its id ("t3") shows only in a search for it, in the tooltip and to VoiceOver.
  - **Line 2**: the status line, up to two lines.
  - **Under it**, a line each on a small branch: PR "#110" (opens the link, or copies the number if there is none), the
    git branch (copies it) and "2 artifacts" (shows them on the shelf).
  - **Pictures** (2026-12-22): up to three of its newest artifacts that have one, side by side, as many as fit. A press opens it. When
    they show all it made, the "2 artifacts" line is left out.
  - **Right-click**: Open, Open in a Tab, Rename…, Resolve or Reopen. Delete thread… is PR B.
  - **Drag**: dragging a row carries its "t3".
- **Glyphs**: Working is the ink trail (still under Reduce Motion), Needs you is the red ring (played once per question),
  Ready for review is a green ring with a check, Idle is a dotted circle and Resolved is a filled circle with a check.
- **Status line**:
  - Active/working rows prefer live tool activity (including tools above later reply text and background work), then the active phase fallback (`"Starting…"`, `"Working in the background…"`, `"Working…"`), before any earlier report or reply.
  - Needs-you rows show the question (`"Needs you · …"`).
  - Idle rows show the first of: latest report, activity, last message's first line, fallback (`"Starting…"`).
  - Tool-to-tool changes coalesce via `ProjectSpaces.activityChanged(for:)` so both the Mac Threads panel and remote iPhone/Duo project lists refresh promptly.

### Threads open in the panel (2026-12-16)

The chat side is strictly the coordinator's. A thread opened from anywhere on the page (its row, its name in the
coordinator's chat, the Command Bar, the sidebar, a notification) takes the list's place in the panel:

- **Bar** (`ProjectThreadBar`, `aere.thread.header`): ‹ (`.back`), the agent's logo, "Fix export" (its id in the tooltip; double-click
  renames it, `.rename`), its usage meter (`.usage`) and ⋯ (`.menu`, the row's menu).
- **Its chat**: the thread's own transcript, cards, questions and a "Reply in thread…" composer. The coordinator's chat,
  its draft and its scroll position stay as they are. Opening a thread never wakes its agent; the next message does.
- **⤢** makes the thread fill the page (column of at most 760 pt), ⤡ puts it back.
- **‹, Esc and ⌘[** go back to the list. Esc in a thread that works stops that thread first, never the coordinator.
- A thread that ends gives way to the list. Drafts are kept per thread while the window is open.

How it works: the window's `AgentPaneController` has a second one, `threadPane`, bound to the thread's
`AgentPaneChat` (`setPanelThread`, `panelThread`). It is a guest: it owns no chats, starts none, and isn't in
`AgentPaneController.all`. `belongsInPanel` says which chats go there. Its views' identifiers start with
`aere.threadPane` instead of `aere.agentPane`.

### Passing notes (2026-12-16)

In the coordinator's chat, what goes between it and its threads is one quiet line each (`ProjectNoteLine`,
`ProjectNoteLineRow`, `aere.note.<entry>`), not a card of text:

| Entry | Line |
| --- | --- |
| A thread started | "Started t1 · Title", "Started 4 threads t1 t2 t3 t4" |
| `message_thread` from the coordinator | "Asked t3: Check the footer", "Asked t3 and t1" |
| A report | "t3 · Title reported back", "t3 and t4 reported back" |
| A turn that ended without one | "t2 · Title finished without a report", "t2 · Title failed: why" |
| A report that says it is stuck | "t2 · Title is stuck: why" |
| Aere's message with the updates | Nothing when the lines above already name its threads, else "Caught up on t2 and t3" |

On the page the line is shorter (`quietPieces`, 2026-12-22): threads by their names without "t3", and only the name for a
report, since the arrow before it says it came from there. VoiceOver reads the table's words.

A thread's own chat says "Reported back to the coordinator · 2:31 PM" where it reported.

- **Only the drawing.** The chat's entries, the saved chat and everything the agent gets are as before
  (`coordinator-inbox.md`). The two new entries, `.asked` and `.reportedBack`, are only drawn.
- **Merging**: notes of the same kind that follow each other share a line; an answer, a message or another card starts a
  new one (`ProjectNoteLine.lines`).
- **What the coordinator writes while other threads still work** (2026-12-29) is folded into the line, beside the steps:
  "· 2 steps, reply". A press opens and folds both. After a card it goes with the last line before the card. When it is
  folded: `coordinator-inbox.md`, 1.
- **A thread's name** opens it in the panel (`aere.card.<entry>.open`). Its tooltip has what it said.
- **Motion**: a new line writes itself from left to right, and a paper note flies between it and the thread's row
  (`ProjectNoteFlightView`). No flight when the panel is hidden, shows a thread or the row is scrolled away. Reduce
  Motion: the line fades in.
- **Reading**: while the coordinator reads the updates and hasn't written yet, the working mark says "Reading what t2
  found".
- Needs-you questions, plans and artifacts stay cards.
- **Ink Relay Capsule (`a19` Option A, 2026-12-31):** consecutive runs of 2+ coordinator↔thread handoffs (including a
  single pre-folded merged note row) collapse into one calm capsule (`CoordinatorRelay`, `ProjectRelayCapsuleRow` on
  Mac, `RelayCapsuleView` on iPhone/Duo). Live capsules show active/total counts, status dots, opposing-arrow motion
  (`AereMotion.Timing`, respecting Reduce Motion), and the latest handoff; settled capsules drop the shadow and motion.
  Opening the capsule reveals the Grouped Thread Drawer (`By thread` and `Timeline`), where each row expands inline to
  read full unclipped messages, folded replies, and steps, with a separate `Open` button that preserves cross-project
  routing. Mac also hosts a dockable `ProjectRelayDrawerView` on `ProjectDeskView`. Single isolated handoffs remain
  compact lines.

### Context tab (`ProjectContextView.swift`)

(Redesigned 2026-12-26: what the project has, as pictures and one list. Everything there is to set is in its settings, below.)

- **Instructions** (`aere.context.instructions`): the first lines of what the person wrote
  (`docs/features/project-instructions.md`). A click opens the project's settings.
- **+** (`aere.context.add`: Marketplace…, Folder…, Note, Your Own Tool…, Skill Folder…), **search** (`aere.context.search`, Esc
  ends it) and a **filter** (`aere.context.filter`: Everything, Tools, Skills, Folders, Notes).
- **Tools and skills**: a tile each, with the picture its marketplace shows. One that is off is faint; one that needs the person
  (a sign-in, a problem) has a red mark and leads to its row in the settings. The last tile is **Marketplace**
  (`aere.context.marketplace`), always there.
- **From your agents** (`aere.context.fromAgents`, 2026-12-29): a tile for each plugin, tool and skill the agents have for all of their chats, with
  their marks. A click has a switch for each agent, for this project only ([agent-plugins.md](agent-plugins.md)).
- **Folders and notes**: one list, by **Name** or by when they were **Edited** (`aere.context.sort.name`, `.edited`). A click opens
  one; the right-click menu and ⌫ do what they do everywhere.
- **Dropping a folder** on the tab adds it.

### A project's settings (`ProjectSettingsCard.swift`, `aere.projectSettings`)

Opened by the instructions, by a tile that needs the person, and by Folders… and "Things threads may do without asking…" in the
project's menu. Pages down the side, like Aere's own settings:

- **General**: icon, name, "Made Dec 13 · N threads" (`aere.context.about`), the instructions (saved with Save; closing with
  something unsaved asks once), the models (`aere.context.models.*`, [Project models](project-models.md)), Notifications, Archive
  and Delete….
- **Memory** (`docs/features/project-memory.md`): the notes, New Note, Tidy by itself with Tidy Now and Undo, and Forget….
- **Tools and skills**: Marketplace, a row for each plugin (`aere.context.plugins.N`), tool (`aere.context.tools.N`) and skill
  (`aere.context.skills.N`) with its switch, and under "From your agents" a switch for each plugin, tool and skill they have everywhere (`aere.context.shared`). Agents'
  settings are read when this page opens, never before.
- **Folders**: a row each (`aere.context.folder.N`) with "Own copy per thread" or "Threads share this folder"
  (`docs/features/thread-safety.md`), Locate… for one that is missing, and Add Folder….
- **Allowed**: PR 97's rules (`aere.context.allowed.<rule>`), with × to take one back. Empty: "Threads ask before they act."

A card that is opened from here (a tool, a note, the marketplace) takes its place; when it closes the settings are back at the same
page, with what was typed and not saved (`ProjectSettingsReturn`).

Aere adds no prompts of its own: the instructions are the person's words, unchanged.

### Empty project, narrow window, archived project

- **Never talked to**: the chat shows "What's next for <name>?" at 28 pt (`aere.project.empty*`; until 2026-12-24 a 56 pt stamp,
  the name and "Coordinator · <agent>"), and [Cue](cue-mascot.md) under it. He stands on a 640 pt composer with the placeholder "What should we work on in <name>?",
  and under it the folder line and "Change in Context".
- **Project composers**: a project's composer has no folder or own-copy chips.
- **Under 1,100 pt wide**: the panel lies over the chat from the right, with the hard checker shadow.
- **Archived**: the page on screen stays. "Archived · Unarchive" (`aere.project.archivedStrip`, `aere.project.unarchive`)
  sits under the header, and the composer is off.

### New project (`ProjectSheet.swift`, mockup 07)

- **Title**: "New project".
- **Icon and name**: the 44 pt icon button (`aere.projectSheet.icon`) and the name field (`aere.projectSheet.name`,
  focused).
  - The icon popover (`ProjectIconPicker`) is also used by Change Icon…. It holds the 12 stamps in a 6 × 2 grid
    (`aere.projectSheet.stamp.*`), 6 inks (`.color.*`) and "Use a picture…" (`.usePicture`).
  - A new project starts as a star in a random ink.
- **Folders (optional)**: a drop zone, "Drop folders here or Add folder…" (`.dropZone`, `.addFolder`). Folder rows are the
  project settings' rows, with the own-copy choice in their ···.
- **Buttons**: Cancel, and Create, which stays off until the name has a letter.
- **No coordinator menu**: the first message's agent chip picks the coordinator.

## Removed

- **Coordinator modes**: "Starts threads / Plans first" (`coordinatorModePressed`, `setCoordinatorMode`,
  `aere.coordinator.mode*`, `ProjectCoordinator.modeKey/plansFirst/setPlansFirst/modeName`).
- **Hearing about threads**: "Tell it when threads finish" (`ProjectInbox.hearsKey/coordinatorHears`). The coordinator
  always hears about its threads.
- **The `start_thread` filter in `ProjectMCPTools.names(for:)`**: the coordinator always has `start_thread` and
  `propose_threads`.
- **"Show threads that finished"**: the `projects.shows_finished` column stays but isn't read or written.
- **`changeCoordinatorAgent`**, `showThingsThreadsMayDo`, the coordinator header line and the sheet's subtitle, stamp
  grid and coordinator menu.

**One-time clean-up**: `ProjectSkill.migrateInstalled` rewrites installed
`aere-projects/SKILL.md` files to the new text.

## Shortcuts

`BrowserShortcut.toggleProjectPanel` (⌥⌘P, "Project Panel") and `.searchThreads` (⌥⌘F, "Search Threads") can be
rebound in Settings ▸ Shortcuts. Both do nothing (and let the key through) when no project page is on screen.

## Tests

- **Unit tests** (`AgentPaneUnitTests+ProjectPage.swift`): search over every field, word and accent rules, ordering,
  highlight ranges, a 500-thread search under 30 ms, the status line fallbacks, PR numbers, the migration, the name rule
  and the skill text.
- **E2E tests** (`AgentPaneE2ETests+ProjectPage.swift`): the empty page and header, the menu, + to Start then search,
  ⌥⌘P / ⌥⌘F / Esc, width clamping, 500 rows with reuse, Context, the narrow overlay, archived and the New project sheet.
- **2026-12-16**: `AgentPaneE2ETests+ThreadsInPanel.swift` (scrolling in the margins, a thread in the panel with the
  coordinator untouched, replies, ⤢, Esc, one line per report with the agent's text unchanged) and
  `ProjectNoteLineUnitTests`.
- **2026-12-22**: the panel's groups, filter, Show more and Resolved in `AgentPaneUnitTests+ProjectPage`, the page's
  spacing, steps in a note's line and the reading width in `ProjectNoteLineUnitTests`.
- **Rewritten tests**: `+ProjectCoordinator` (Esc back to the list, Allowed in Context, no Plans first),
  `+Projects` (the menu) and `+CoordinatorInbox`.
