# Project Spaces: front door and flip side

> **Superseded (2026-12-14, Agents redesign PR 3).** Projects are no longer Spaces: they are labels of a profile,
> listed on every Space's Agents side, with any number of folders. Project Spaces were moved over once. See
> `agents-redesign.md`, "PR 3: Projects as labels". The rest of this page describes the old model.

2026-12-13. Follows `project-spaces.md` (step 2) and `project-lead.md` (step 3). The owner found projects hard to find
("Make This a Project…" lived only in the Space menu) and feared agent chats and their tabs would clutter the sidebar.
He picked two fixes from the design canvas: a **front door** (more obvious ways to start a project) and a **flip
side** (a project Space has a Tabs side and an Agents side). Aere stays the UI layer: nothing here changes how a
harness runs; it only organizes chats.

## Front door

- **New Project from a Folder…**: File menu, the sidebar's **+** menu (`aere.menu.newProject`) and the Command Bar
  ("New Project from a Folder"). Picks a folder, makes a new Space named after it (unique name, an unused colour),
  gives it the folder and switches to it, on its Agents side. If a Space in this profile already has that folder (symlinks resolved), Aere
  goes there instead and says so; making a second Space the project of the same folder is refused the same way. Not offered in a private window.
- **Make This Space a Project** is also a Command Bar command (hidden when the Space already is one).
- **Command Bar project rows**: typing "project", "projects" or "Go to project" lists up to 4 project Spaces.
  Outside a project, `@claude fix the login test` adds a second row, **"Start a project for this task…"**, which picks
  a folder, makes the project and starts the thread there.
- **Drop a folder** on the sidebar: a dashed hint card shows ("Drop to make a project"), and the drop makes a new
  project Space. Dropping a folder on a Space's dot makes **that** Space a project (undo with Stop Being a Project).
  Packages (.app etc.) and several items are refused.
- **First-run card** on the Agents side of an empty project: "Start a thread" buttons, one per installed agent
  (`ProjectSpaces.availableKinds`, read live, no hard-coded agents). *(Agents redesign PR 2: with none ready it shows
  one quiet line, "No agent is ready yet. Add one in Settings ▸ AI Agents." (`aere.project.noAgent`), which opens
  Settings; the "Set Up an Agent…" button is gone.)*
- **Quieter section**: the Needs you pill shows only when something waits; LEAD and THREADS headings only when
  non-empty; the Lead is a plain "Add a Lead" link ("Want one agent to split the work?").
- A git project with no commits yet (a fresh `git init`) has nothing to copy, so its threads work in the folder
  itself instead of stopping, and a notice says so ("This folder has no saved versions yet, so this thread works right
  in it."); a thread the Lead starts there reports the same in its answer.
- Not built yet: the optional onboarding step that lists folders agents already worked in.

## Flip side

- A **Tabs | Agents** switch (`ProjectSideSwitch`, `aere.project.side`) sits at the top of a project Space's sidebar.
  **⌘J** flips it (View ▸ "Show Tabs or Agents", rebindable). The side is
  remembered per Space (`aere.projects.side`, `ProjectSides`); a new project (or an empty Space made one) opens on Agents, a Space that already has tabs keeps
  showing them when it becomes a project, and
  a project made before this change (no entry) shows Tabs, so an update never hides anyone's tabs. Outside a project
  ⌘J isn't taken: the key goes on to the page or the text field.
- **Agents side**: the project section (threads, Lead, inbox) and no tab lists.
- **Tabs side**: the person's own tabs. Tabs agents opened sit in one virtual **"Agent tabs"** folder ("3 tabs"), collapsed unless an agent tab is selected. (2026-12-22) Every tab an agent opened is listed once: in this folder, also when it uses the person's own sign-ins, or where the person put it (Pinned, Favorites, a folder of theirs). Opening an own tab (new tab, ⌘1-9, next/previous, Command Bar
  jump) flips to Tabs.
- **A thread fills the window** on the Agents side (`ProjectDeskView`, `aere.project.desk`): the chat in the middle
  and a **"Pages it opened"** column on the right. This reuses chat-as-tab without saving that placement; leaving the Agents
  side or the Space puts the view away (chats keep running).
- **When something needs you** while on Tabs: a red count on the Agents half of the switch and an answer card
  (`aere.project.answerCard`) naming the first item, with a button that opens that thread.

## Tests

`AgentPaneE2ETests+ProjectFlipSide.swift`: new project from a folder opens on Agents with the first-run card;
Command Bar project rows; folder dropped on a Space dot; switching sides and per-Space memory; a thread filling the
window with its tabs, and the Tabs side folding agent tabs away; the red count and answer card. Snapshots
`project-front-door-first-run-*`, `project-flip-*` (light and dark).
