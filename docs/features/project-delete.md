# Deleting a project or a thread

Design: `docs/design/agent-experience/design.md`, "Deleting a project" (mockups 10 and 11).
Code: `Agents/Projects/ProjectDeletion.swift`, `ProjectDeleteSheet.swift`, `BrowserWindowController+ProjectDelete.swift`.

## What the person sees

1. **Delete Project…** is last in the project menu (header ▾, sidebar `···`, right-click), in the Archived list, and in
   the Command Bar ("delete project", or "delete" and part of its name).
2. (Managing things, part 5) The sheet comes only when Undo can't bring everything back: an agent is at work, a chat has no
   saved session, or a copy has files nobody committed. Otherwise the project goes at once. The sheet (`aere.projectDelete`) lists what goes and what stays, with exact counts. When it applies it also says how
   many threads are working, and lists the copies with uncommitted changes under "Keep these copies" (on). Who works is
   looked at again after the answer; when more would be lost than the sheet said, it comes again. At work includes a command
   in the background, also a coordinator's, and a thread's after its 15 minutes.
3. The project leaves the sidebar at once. A toast offers **Undo** for 8 s. A second delete within the 8 s gets its own
   toast above the first.

**Delete Thread** in a thread's menu (or ⌫) follows the same rule: at once with Undo, or a small popover first (the title then
ends in "…"). Uncommitted files in its copy are always kept. Its reports and cards leave the coordinator's chat, and Undo
brings them back; a card or a note for the coordinator that comes during the Undo waits with them. **Start a New Coordinator Chat** in the project menu deletes the coordinator's chat in the same way; the
threads stay, and the first message in the new chat makes the delete final. Undo keeps what was typed and the files added in
the new one.

When the Undo is over, each agent is asked to delete its own copy of those sessions (`AgentChatRemoval`). The toast names the
agents that can't and keep theirs. A chat's earlier sessions go too: those of a coordinator before its agent was switched, and
one its agent couldn't open again (`ProjectChatRecord.earlierSessions`). They are kept from this version on; a coordinator
switched before that left its earlier session with the agent, and Aere doesn't know its id.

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
| Changed since the sheet: any uncommitted file came, went or has another size or time of change, or HEAD, the branch or the index moved (`AgentCopyContents`) | Kept, whatever the box says; a notice says where and why |
| Holds commits that would go with it (on no branch, a merge or rebase half-done, a git project inside), or more than Aere can read | Kept, whatever the box says, and its line in the sheet says "always kept". One with no changed file isn't in the sheet: the notice says it. A submodule nobody fetched is no reason to keep a copy |
| Got its changes after the sheet or the toast, which didn't list it | Kept; the notice says where, also when a thread was deleted |
| Nothing uncommitted | Removed, as when any chat closes. A branch with commits stays in the repo |
| git can't read it, or another chat works in it, one whose own Undo still shows included (`AgentFolderUse`) | Left where it is. For one git can't read, or that couldn't be moved or removed, the notice says so |

While an Undo shows, the folders of closed threads are in use too, a whole workbench included.

At quit nothing can wait for git, so only the listed copies are handled, and each is kept (moved), even with the box off: nothing can tell whether it changed since the sheet. The sweep at the next launch does the rest.

**A copy's own `.git` file is never trusted.** The agent that works there can rewrite it to name any folder. The record is
looked up from the project's repository instead (`AgentWorktrees.entry(of:in:)`): it must point back at the copy, or the
copy is neither moved nor removed. A copy that is removed first leaves the copies folder in one step (to `copies/.removing`, which no list shows), then its
files go in the background; what a quit cut short there is finished by the next launch's sweep, so a half-deleted copy is
never listed in Saved copies as one with changes.

The pane's recent chats and its last chat (`AgentPaneRecentChats`, `AgentPaneLastChat`) forget the project's or thread's
rows too. During the Undo those rows are only hidden. The agent's own session history (Claude Code's, Codex's…) is the
agent's and stays.

Its artifacts are hidden with the project, come back with Undo, and go with their files when the delete is final (`AereArtifacts.deleteAll(inProject:)`). The sheet gives their number and size.

## Tests

`AgentChatSetAsideUnitTests` (earlier sessions, held notes, looking again), `AgentPaneE2ETests+ProjectDelete.swift` (sheet, Undo, the final delete, a crash during Undo, window close and quit,
threads, copies, two deletes at once, the coordinator, Command Bar) and `AgentPaneUnitTests+ProjectDelete.swift` (the sheet's words; kept, removed and tampered-with copies,
on a real git worktree).
