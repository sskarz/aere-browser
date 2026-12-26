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

## PR 2: notice it, and bring the work back

Aere only watches and checks: nothing an agent does is stopped, and nothing is merged without the person.

| Gap | What Aere does |
| --- | --- |
| Two threads in one shared folder change the same file | `ProjectThreadEdits` reads each thread's own edit steps (ACP `tool_call` kinds edit / delete / move, with their `locations` and diffs; Codex `fileChange` maps to edit), counted once the step completed (a failed one changed nothing; a reopened session's replay isn't counted). When a thread changes a file another thread in the same shared folder changed in the last two hours, both rows say "Also changed by t1: Header.tsx" and the coordinator is told once per pair of threads ("changed a file t1 also changed"). A warning fades two hours after it was last seen, goes when the thread's work is brought in, and isn't shown on a resolved thread. Files changed by shell commands aren't seen (only the agent's own edit steps). `list_threads` lists each thread's last five changed files ("changed src/App.tsx, …") and the warnings. Known for this run of Aere only. |
| A thread with its own copy edits the real folder | An edit inside one of the project's folders but outside the thread's copy (a workbench's linked folders don't count): its row says "Changed the real folder, not its copy: README.md", and the coordinator is told once per thread. |
| Nobody knows whether a thread's branch fits | After each report from a thread with its own copy, `ProjectThreadMerge` asks git, read only (`git merge-tree --write-tree`, which changes no working file, branch or index), whether its branch merges into the branch the project's folder is on, and into each other open thread's branch; every other open copy thread of the project is checked again then too, and after each Bring In. The row and `list_threads` say "Merges cleanly into main", "Conflicts with main in README.md" or "Merges cleanly into main; conflicts with t2 in README.md" (first on the row: a conflict always, a clean merge once the thread stopped working); the coordinator gets the line only when it changes (a new commit alone doesn't). Workbench threads (several folders) aren't checked yet. |
| Bringing the work in | The thread's menu (row, ⋯): **Bring In…** when the last check merges cleanly. It asks first ("Bring t1's work into main? Its branch aere/claude-3f2a (2 commits) is merged into main in ~/Code/recipes with a merge commit. Nothing is pushed."), refuses when the folder has uncommitted changes to tracked files or git now expects a conflict, refuses too when the branch adds a file that is in the folder already without git knowing it (`inTheWay`: git replaces an ignored `.env` without a word, whatever `--no-overwrite-ignore` says, and deletes it when the merge then fails), runs `git merge --no-ff`, and `git merge --abort`s if git fails; it says "Nothing was changed" only when HEAD is where it was and no merge is left half-done, and otherwise asks the person to look at the folder. The coordinator has no merge tool: what is merged is the person's call. |
| A branch that conflicts | **Ask t2 to Fix Conflicts** (an open thread) puts "Your branch … conflicts with main in README.md. Merge main into your branch, fix the conflicts, commit, and report when it merges cleanly." in the thread's box for the person to read and send (`AgentPaneChat.suggestInBox`); a resolved thread is reopened. Aere sends nothing itself. |
| `aere/…` branches pile up | At launch (after the copies sweep), `aere/…` branches that no copy is on and that are merged into the folder's branch are deleted with `git branch -d` (which refuses anything not merged). Squash-merged branches look unmerged to git and stay. |

## Tests

`AgentPaneE2ETests+ThreadSafety` (shared plain folder, own copy named + stale start + done waits for a commit, second
done goes through and the kept copy is said, scratch per thread), `AgentPaneE2ETests+ThreadMerge` (overlap in a shared
folder, edit of the real folder, merge check + Bring In, conflicts + Ask to Fix, launch tidy), `ProjectThreadSafetyUnitTests`
and `ProjectThreadMergeUnitTests`.
