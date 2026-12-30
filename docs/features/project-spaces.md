# Project Spaces: a Space with a folder (Project Spaces, step 2)

> **Superseded (2026-12-14, Agents redesign PR 3).** Projects are no longer Spaces: they are labels of a profile,
> listed on every Space's Agents side, with any number of folders. Project Spaces were moved over once. See
> `agents-redesign.md`, "PR 3: Projects as labels". The rest of this page describes the old model.

2026-12-13. Step 2 of direction B (see `agent-chats-and-folders.md` for step 1). A Space can be given a folder and
becomes a **project**: its sidebar shows the agents working on it ("threads"), what each is doing, and the tabs they
opened; "Needs you" collects what's waiting on the person; `@agent` in the Command Bar starts a thread. Step 3 adds the
optional Lead (an ordinary agent session with Aere's project MCP tools and skill) and "Hand to…" (see
`project-lead.md`).

Rules this follows (owner): Aere provides only UI, skill and MCP and never changes how a harness behaves (one
owner-approved exception: a Codex project chat gets a fixed two-sentence role note as developer instructions, ahead of
the person's own, and any Codex chat a line about the person's other Macs while one lets agents in; `ProjectMCPTools.roleNote`); no model names in code; plain-language UI in the Notebook style, light and dark.

## What people see

- **Space menu ▸ "Make This a Project…"** picks a folder (NSOpenPanel). Then: "Change Project Folder…", "Mute
  This Project" / "Unmute This Project", "Stop Being a Project" (the Space and its tabs stay; running chats go on). Not offered in
  a private window.
- **Project section** at the top of the Space's sidebar (`ProjectSectionView`, above Pinned):
  - header with the Space's name, the folder line (a click shows it in Finder; "folder not found" when it's gone),
    a **Needs you · N** pill and **+** (new thread). The pill shows **only while something waits** (N > 0), in the
    red accent; with nothing waiting there is no pill at all (a new project, a Lead with no threads, an idle Lead).
    It comes and goes live as questions arrive and are answered, with a short fade (`AereMotion`, `.sidebarRows`);
    it sits in the header row, so nothing below moves and only the project's name gets its room back (#1960);
  - **THREADS · N WORKING**: one row per thread with the agent's logo, its name (first message) and a status line
    ("Working · 3 min", "Needs you · Run npm test", "Ready to review", "own copy · aere/claude-code-3f2a",
    "Waiting for memory to free up", "Resting", "Stopped"), and a mark (red dot working or unseen finish, `!` needs you,
    `…` waiting, `z` resting, `×` stopped). A click opens the thread in the pane; right-click: Open Thread, Show Its
    Folder in Finder, End Thread.
  - under each thread, **the tabs that agent opened** (agent nib glyph, ×). Those tabs leave Today so they're listed
    once.
  - empty state: "No threads yet. Press + or type @claude in the Command Bar."
- **Threads** are the chats started on the project's page (the Agents side with the project open), or by its coordinator.
  Beside a web page the pane's + starts plain chats, although the Space remembers its open project (2026-12-22,
  `AgentPaneController.currentProject`), and so does `@agent` with the Tabs side in front (`projectInFront`). Threads work in the project folder:
  a git project gets **its own copy** (a git worktree, step 1) unless the picker says "In this folder"; a plain folder
  is worked in directly. A finished turn the person hasn't looked at shows "Ready to review" until they open it.
- **Needs you** (inbox menu): permission requests ("Needs you: …"), finished work not yet seen ("Ready to review: …"),
  stopped threads ("Stopped: …") and, from step 3, reports. Picking one opens that thread. Mute is at the bottom.
- **Mute** silences this project's system notifications (Needs you still counts). It's in the Space's menu (always
  there, pill or not) and at the bottom of the pill's menu. Key `aere.projects.muted` (Space ids).
- **`@agent` in the Command Bar**: `@claude fix the login test` shows "New thread · Claude Code" (or "New chat" away
  from a project's page); Return starts that agent with the task as its first message. Aliases: claude/cc, codex,
  antigravity/agy/gemini, copilot. `@claude` alone offers "New thread with Claude Code".

## How it works

- Storage: schema v30 adds `spaces.project_folder` (a path). `Workspace.setProjectFolder(_:folder:)` saves it and posts
  `aere.workspace.projectsDidChange`; `Space.projectFolder` is loaded with the Space icons.
- `AgentPaneChat` gained `projectSpaceID`, `isLead`, `startedByLead`, `hasUnseenFinish` (set when a turn ends while the
  chat isn't on screen; cleared by `markSeen()`), and `deliver(_:from:)`, which queues up to 5 messages while the chat
  is busy and sends them in order when it's ready (used by `@agent` now, by the Lead in step 3).
- `AgentPaneController.startChat(... project:shows:)`: in a project Space with no workplace given, it works out the
  workplace (`ProjectSpaces.workplace(for:ownCopy:)`) first. `shows: false` starts a chat without bringing it on screen
  (for the Lead's threads). `show(_:)` opens a chat from anywhere (sidebar, inbox).
- `ProjectSpaces` (Agents/Projects) is the read side: threads of a Space across all windows, their status words, the
  inbox, reports, mute, and `sectionModel(for:in:)` for the sidebar. `changed()` posts one coalesced
  `aere.projects.didChange`; windows showing a project reload their sidebar on it.
- The workplace picker follows the Space: entering a project Space points "Work in" at the project folder for the next
  chat (without changing the remembered folder); leaving it goes back to the remembered one.

## Step 1 follow-ups fixed here

- **A chat waiting for your answer doesn't count as working** while memory is short: `AgentRunSlots.setWaitingForPerson`. Its
  turn goes on when you answer, even if another one started meanwhile.
- **Leftover copies are swept at launch** (8 s after start, never in tests): `AgentWorktrees.sweepLeftoverCopies`
  removes copies with no changes, and their `aere/*` branch only when it has no commits of its own (`git branch -d`).
  Copies with changes stay. The last chat's copy (reopened on launch) is kept.

## Tests

`AgentPaneE2ETests+ProjectSpaces.swift`: making a Space a project (stored, section shown, threads listed with their
status; light/dark snapshots), a git project's thread getting its own copy, the inbox (needs you, ready to review,
picking an item opens the thread; snapshot), the pill showing only while something waits
(`testTheNeedsYouPillShowsOnlyWhileSomethingWaits`: none for a new project or an idle Lead, "Needs you · 1" on a
question, gone once it's answered, Mute in the Space menu, the fade; light/dark snapshots), `@agent` rows and starting a thread with its task, another chat working while
one waits for an answer, and the launch sweep (clean copy removed, changed copy kept).
