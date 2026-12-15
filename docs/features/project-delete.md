# Deleting a project or a thread

Design: `docs/design/agent-experience/design.md`, "Deleting a project" (mockups 10 and 11).
Code: `Agents/Projects/ProjectDeletion.swift`, `ProjectDeleteSheet.swift`, `BrowserWindowController+ProjectDelete.swift`.

## What the person sees

1. **Delete Project…** is last in the project menu (header ▾, sidebar `···`, right-click), in the Archived list, and in
   the Command Bar ("delete project", or "delete" and part of its name).
2. The sheet (`aere.projectDelete`) lists what goes and what stays, with exact counts. When it applies it also says how
   many threads are working, and lists the copies with uncommitted changes under "Keep these copies" (on).
3. The project leaves the sidebar at once. A toast offers **Undo** for 8 s.

**Delete Thread…** in a thread's menu asks in a small popover, then offers the same Undo.

## What happens underneath

| When | What changes |
|---|---|
| Delete is pressed | Its chats stop. The project is hidden in memory (`AereProjects.hidden`). The store, saved chats and settings are untouched |
| Undo | The project shows again. Threads that were working come back idle |
| Aere crashes within 8 s | Nothing was deleted; the project is back at the next launch |
| 8 s pass, its window closes, or Aere quits | `ProjectDeletion.finish`: the store row, saved chats, inbox, "without asking" rules, and the open-in and muted settings go |

Threads' own copies (`~/.aere/copies`):

- A copy with nothing uncommitted is removed when its chat stops, as when any chat closes. Its branch stays in the repo.
- Copies listed in the sheet move to `~/.aere/kept/<project>-<date>/` when the delete is final, and git's worktree
  record follows them. With the box off they are removed.
- A copy that git can't read is left where it is.

Artifacts are a hook until they exist: `ProjectDeletion.artifactSummary` and `deleteArtifacts`.

## Tests

`AgentPaneE2ETests+ProjectDelete.swift` (sheet, Undo, the final delete, a crash during Undo, window close and quit,
threads, Command Bar) and `AgentPaneUnitTests+ProjectDelete.swift` (the sheet's words; kept and removed copies, on a real
git worktree).
