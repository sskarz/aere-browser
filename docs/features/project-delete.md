# Deleting a project or a thread

Design: `docs/design/agent-experience/design.md`, "Deleting a project" (mockups 10 and 11).
Code: `Agents/Projects/ProjectDeletion.swift`, `ProjectDeleteSheet.swift`, `BrowserWindowController+ProjectDelete.swift`.

## What the person sees

1. **Delete Project…** is last in the project menu (header ▾, sidebar `···`, right-click), in the Archived list, and in
   the Command Bar ("delete project", or "delete" and part of its name).
2. The sheet (`aere.projectDelete`) lists what goes and what stays, with exact counts. When it applies it also says how
   many threads are working, and lists the copies with uncommitted changes under "Keep these copies" (on).
3. The project leaves the sidebar at once. A toast offers **Undo** for 8 s. A second delete within the 8 s gets its own
   toast above the first.

**Delete Thread…** in a thread's menu asks in a small popover, then offers the same Undo. If the thread's copy has
uncommitted files, the popover says they are kept.

## What happens underneath

| When | What changes |
|---|---|
| Delete is pressed | Its chats stop. The project is hidden in memory (`AereProjects.hidden`). The store, saved chats, settings and the threads' copies are untouched. The coordinator can't see or wake a thread being deleted |
| Undo | The project shows again. Threads that were working come back idle |
| Aere crashes within 8 s | Nothing was deleted; the project is back at the next launch |
| 8 s pass, its window closes, or Aere quits | `ProjectDeletion.finish`: the store row, saved chats, inbox, "without asking" rules, and the open-in and muted settings go |

Threads' own copies (`~/.aere/copies`) are settled only when the delete is final. git is asked again then, because the
sheet may be a while ago:

| The copy | What happens |
|---|---|
| Listed in the sheet, "Keep these copies" on | Moves to `~/.aere/kept/<project>-<date>/`; git's worktree record follows it |
| Listed, box off | Removed, with its record |
| Changed since the sheet (its uncommitted file count differs from what the sheet showed) | Kept, whatever the box says |
| Nothing uncommitted | Removed, as when any chat closes. A branch with commits stays in the repo |
| git can't read it, or another chat works in it | Left where it is |

At quit nothing can wait for git, so only the listed copies are handled, and each is kept (moved), even with the box off: nothing can tell whether it changed since the sheet. The sweep at the next launch does the rest.

**A copy's own `.git` file is never trusted.** The agent that works there can rewrite it to name any folder. The record is
looked up from the project's repository instead (`AgentWorktrees.entry(of:in:)`): it must point back at the copy, or the
copy is neither moved nor removed.

The pane's recent chats and its last chat (`AgentPaneRecentChats`, `AgentPaneLastChat`) forget the project's or thread's
rows too. During the Undo those rows are only hidden. The agent's own session history (Claude Code's, Codex's…) is the
agent's and stays.

Its artifacts are hidden with the project, come back with Undo, and go with their files when the delete is final (`AereArtifacts.deleteAll(inProject:)`). The sheet gives their number and size.

## Tests

`AgentPaneE2ETests+ProjectDelete.swift` (sheet, Undo, the final delete, a crash during Undo, window close and quit,
threads, copies, two deletes at once, the coordinator, Command Bar) and `AgentPaneUnitTests+ProjectDelete.swift` (the sheet's words; kept, removed and tampered-with copies,
on a real git worktree).
