# Keeping a project's threads from overwriting each other

2026-12-18, thread "Keep project threads from overwriting each other". Walk-through and plan:
https://claude.ai/artifact/1usRnpkPr129QwoJydmQRt (today vs with the fix, on an example project with threads t1 and t2).

A git folder already gives each thread its own copy (a git worktree on its own `aere/…` branch, `AgentWorktrees`), so
threads can't overwrite each other's files there. What else can go wrong, and what Aere does about it. Everything is
Aere's own text and Aere's own tools (`ProjectThreadSafety`); nothing changes how a harness works.

## PR 1: say it, and catch it early

| Gap | What Aere does |
| --- | --- |
| Threads that share one folder (a plain folder, a git folder set to "Work right in it", a repo with no commits, `workplace: project_folder`) | `start_thread` adds "It works right in ~/Code/recipes, as t1 and you do, so they can overwrite each other's files: give each thread its own files." `list_threads` adds "(shared with t1 and you)" after the thread's place. The Context tab's folder row says "Threads share this folder". The skill: give each thread its own files. |
| A project with no folder | Each thread works in a scratch folder of its own, `<scratch>/project-<id>/thread-<6 hex>`, made only when the thread starts (a new chat box starts too: if it ends with nothing said, its folder is removed again while still empty, `AereProjects.removeEmptyThreadScratch`); the coordinator stays in the project's scratch folder and can read them. `AereProjects.threadScratch` / `isThreadScratch` (no folder line in the pane). |
| A thread edits the real folder instead of its copy | The thread's role line (MCP instructions, after the fixed `threadRole`) names its copy: "You work in your own copy of <folder> at <copy> on branch <b>: when your task names a file in <folder>, change the same file in your copy, and commit your work there before you report done." Workbenches and shared folders get their own sentence (`placeSentence`). The skill asks the coordinator to name files by their path in the project. |
| Uncommitted work hidden in a kept copy | `report` with `done: true` from a copy with uncommitted changes records the report but answers "Reported, but not marked done: your copy has 1 changed file nobody committed (README.md). Commit them on your branch and report done again, or report done again saying why they should stay uncommitted." Once per done: a second done goes through (and a done after a reopen is asked again). A later report from a copy that is clean again clears the row. While the copy holds such work the row reads "Uncommitted changes · …"; once the thread ended with its copy kept for it (`AgentCopyEnd` kept: changes, off branch, loose files, changed since), the row reads "Resolved · … · uncommitted changes kept", `list_threads` lists "t2 (uncommitted changes kept in ~/…)", and the coordinator gets one note ("ended with changes nobody committed, kept in its copy"). Known for this run of Aere only. |
| A thread starts from an old version | When the real folder has uncommitted changes a new copy won't have, `start_thread` adds "~/Code/recipes has 4 uncommitted changes (a, b, c, …) that the thread's copy doesn't have: commit them first, or tell the thread about them." and the project page shows a notice. Aere never commits for the person. |
| Things every copy shares | The skill's "Working beside other threads": no `git stash` (one stash list per repo), no switching branches, pushing or editing outside your folder unless asked, servers on a free port, check `list_threads` before using a shared machine. |

## PR 2 (planned)

Edited-files list per thread from the agents' own edit steps (ACP `locations`), overlap alerts in shared folders and
alerts for edits outside the copy, a read-only `git merge-tree` conflict check when a thread reports done, **Bring
In…** / **Ask t1 to Fix Conflicts** on a thread, and a launch tidy of merged `aere/…` branches.

## Tests

`AgentPaneE2ETests+ThreadSafety` (shared plain folder, own copy named + stale start + done waits for a commit, second
done goes through and the kept copy is said, scratch per thread) and `ProjectThreadSafetyUnitTests`.
