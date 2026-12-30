# M16b Tidy Tabs (Group Tabs)

Groups the Today tabs of a Space into folders, with Apple's on-device model. The menus say "Group Today Tabs"; the code and ids still say
"tidy". The design comes from the owner's Zen mod (`zen-tab-sorting`): a list of tabs goes in, named groups come out. Lessons #710, #711,
#715 to #729 and #1415 in `docs/bugs-and-lessons.md`. The engine and the queue are in [m16-ai-foundation.md](m16-ai-foundation.md).

**The rules everything here keeps:**

- **Nothing about tabs leaves the Mac.** The model sees a temporary id, the title, the host and the current folder's name; never a path, a query
  or page text.
- **Titles and the model's answer are untrusted.** Titles go only into an `AIUntrustedBlock`; an answer is checked and used only as folder names
  and as places of rows.
- **All or nothing.** A run that fails, is stopped or comes too late moves nothing.
- **A tab is never woken, reloaded, selected or closed.** Only the parent and the order of rows change.
- **Never in a private window.** (Learn Aere's practice window has a written-down answer and asks no model.)

## Files

In `Features/TidyTabs/` unless a folder is given:

- `TidyTabsCommands.swift`: the button, the command, the run, the notices, Undo (`TidyTabsWindowState`).
- `TidyTabsPlanner.swift`: from tabs to a checked `TidyPlan`.
- `TidyClustering.swift`: groups by meaning, in code.
- `TidyTabsModel.swift`: types, prompts, schemas, `TidyPlanValidator`, `TidyPlanRepair`.
- `WorkspaceTidy.swift`: which tabs, the stamp, `applyTidy`, `undoTidy`.
- `UndoToastView.swift`: the Undo notice, shared with Shorten Tab Titles.
- `FakeTidyResponder.swift`: the fake model's answers for the tests.
- `Features/Sidebar/TidyThreads.swift`: the threads drawn while it works.

**The iPhone app builds the planner, the clustering and the model file too** (`phone/BrowserKit/Package.swift`): they may use nothing that only
the Mac app has.

## What the person sees

- **Start:** the Sort Lines button on the Today header (`aere.tidyTabsButton`), File ▸ Group Today Tabs, the Command Bar, or ⌃⌘T
  (`BrowserShortcut.tidyTabs`, can be changed). The button is hidden in a private window and with the feature's own switch off. With AI off as a
  whole it stays, and a press shows `aere.aiNotice`.
- **Stop:** the × (`aere.tidyTabsCancel`), Esc, or the same key or command again.
- **Still downloading:** when Apple's model isn't ready, a page notice says once when Group Tabs works.
- **Undo:** the notice "Tidied 9 tabs into 3 folders" (`aere.tidyUndoNotice`, `aere.tidyUndo`) for 10 s. Edit ▸ Undo and ⌘Z work longer, until
  another run goes in. When Today changed since, Undo refuses and changes nothing.
- **No common topic:** "These tabs don't share a topic, so nothing moved."

### Ink Threads (owner's pick, 2026-12-18)

- While a run works, the red line under "Today" is the ink trail, and threads in the left margin (`aere.tidyThreads`) tie the tabs that were found
  to belong together: faint when found, inked when named. `TidyProgress` reports them. They are hints only; what is applied is the checked plan.
- When the plan goes in, the rows glide into their folders and the new names are typed in. When nothing goes in, the threads un-draw.
- Under 12 tabs all groups are named in the last answer, so the run waits up to 1.1 s (`settleMaximum`) for their threads. Without that wait
  nobody ever saw them. Esc still stops it.
- With Reduce Motion the label "Grouping…" (`aere.tidyTabsStatus`) shows instead of the ink trail; the threads just appear and go, and no name is typed.

## Folders in Today

- Today can hold folders, one level deep and only at its top. A tab's menu has "New Folder in Today with Tab" (`aere.menu.newTodayFolder`) and
  "Move to Folder" (`aere.menu.moveToTodayFolder.<title>`), and tabs can be dragged in and out. A Today folder stays in Today.
- A tab opened from a tab in a folder joins that folder.
- **A folder that a close, an archive, a drag or a run leaves empty goes** (`pruneEmptyTodayFolders`). Delete Folder takes the tabs along (owner,
  2026-12-12); "Remove Folder, Keep Tabs" (`ungroupFolder`) doesn't. See [folder-delete.md](folder-delete.md).
- Selecting a tab in a closed folder opens the folder first (#711).
- They are ordinary `sidebar_items` rows, so they needed no schema change.

## A run

### Which tabs (`tidyCandidates`)

- Every Today tab of the Space in sidebar order, also those in folders. The folder's name goes along as a hint, so a run may keep, grow, join
  or split folders.
- **Left out:** tabs in a Split View, Easels, Notes, tabs without an address, `about:` pages, and agent tabs that the sidebar shows in their own
  folder. Pinned tabs and Favorites aren't in Today. A tab that plays sound is not left out: moving a row doesn't disturb its page.
- At least 2 tabs. Of more than 400 (`maxTabsPerCall` × `maxCalls`) the newest 400 are taken, and the notice says so.

### The plan (`TidyStrategy.auto`)

1. **12 tabs or more, and the embedder has its assets (`.embedRefine`):** each tab's title and host become a vector, and `TidyClustering` groups
   the vectors. One call (`tidyName`) names the clusters; clusters with the same name become one group, and "none" dissolves one. A second
   call (`tidyRefine`) offers the groups to the tabs left over. That is two calls at almost any size.
2. **Fewer than 12 tabs, or no cluster among at most 40 (`.vocab`; above 40 without a cluster nothing moves):** one call lists
   categories (`tidyVocab`), then `tidyAssign` gives each tab one of them or none.
3. **No assets:** `.vocab` up to 40 tabs, above that `.groups`: batches of at most 40, then one call that merges groups.

Decisions to keep:

- **Clusters come from the embedder, names from the model.** The model was weak at judging tab by tab, and slow.
- **Vectors are centred on their mean** before they are compared, because all titles look alike without it. The threshold 0.20
  (`clusterThreshold`) was tuned on 16 to 120 tabs only.
- **The 12-tab minimum (`embedMinimumTabs`) is a bug fix** (#1415): centring makes every pair of a small set look unrelated, so a six-tab Today
  never reached the model. Test any threshold with a small set on the real embedder too.
- **The embedder's assets are never requested here.**
- **Leftovers are not attached by similarity in code:** at every setting that joined tabs that don't belong together.
- **The merge call sees groups only** (#719): with loose tabs in the list the model invents groups from them.
- **Ids and category names are fixed lists in the schema** (`anyOf`), so the model can't make one up. Sampling is greedy.
- One deadline of 90 s covers the whole run, priority `userBatch`.

### Checks

- **`TidyPlanValidator`** holds the mod's rules: known ids, each used once, none missing, at least two tabs a group, unique names of at most 24
  characters.
- **`TidyPlanRepair` is needed:** the model never once answered the mod's schema correctly (#716). It drops unknown and repeated ids, catch-all
  names ("Other", "Divers"; a few languages) and groups with more than max(10, half) of the tabs, cuts long names and joins same names. It
  invents nothing. A correct answer with a catch-all group goes through it too (#718).
- A batch of 8 tabs or more with a bad answer in `.groups` is split in two, twice at most. A failed merge or refine call keeps
  the groups so far. Any other bad answer ends the run, and nothing moves.
- **A plan without groups moves nothing,** so a run never dissolves all folders.

### Putting it in

- **The stamp (`TidyStamp`)** holds every Today row's parent and order and the split tabs. If it changed while the model worked, or
  the window shows another Space by then, nothing is applied.
  A new title or host doesn't count: a page that finishes loading must not throw the run away (#710).
- **`applyTidy`** reuses a folder with the same name (upper and lower case are equal), makes the others, and puts the groups first. What a folder
  held that wasn't a candidate stays in it. A fault part way puts everything back.
- **The Undo manager** is offered by `BrowserWindow.undoManager`, only while there is something to undo and no text field or web page has the
  focus. `NSWindow` never asks its delegate once it has a manager of its own (#728). Never call `removeAllActions` inside an undo: it raises (#729).
- `undoTidy` saves folders before tabs, because the database refuses a tab whose folder has no row yet.

## Quality on the real model

Measured in December 2026 on macOS 27. "Pairs" are the mod's 9 expected pairs on its two sets of 16 tabs; F1 is for invented sets of 30, 60 and 120.
No strategy ever joined tabs that the mod says must stay apart.

| Strategy | clear16 | ambiguous16 | F1 at 30 / 60 / 120 | Time, 16 / 120 tabs |
|---|---|---|---|---|
| The mod, on large cloud models | 9/9 | 6/9 | | 0.3 to 0.5 s |
| **`.embedRefine`** | 7/9 | 5/9 | 0.84 / 0.56 / 0.51 | 2.8 s / 8.7 s |
| `.vocab` | 7/9 | 5/9 | 0.59 / 0.27 / 0.27 | 4.6 s / 31 s |
| `.groups` | 6/9 | 4/9 | 0.50 / 0.27 / 0.26 | 2.8 s / 25 s |
| Clusters and names, no refine call | 6/9 | 5/9 | 0.74 / 0.51 / 0.53 | 2.2 s / 12.3 s |
| The mod's full partition in one call | 7/9 | 4/9 | 0.41 / 0.28 / 0.22 | 3.5 s / 67 s |
| Categories, answered as one list each | 7/9 | 2/9 | 0.43 / 0.21 / 0.14 | 3.4 s / 18 s |
| `.groups` plus a refine call | 6/9 | 5/9 | 0.45 / 0.25 / not run | 3.9 s / not run |

The last four are not in the app any more (removed 2026-12-09), so this is their only record. Two more failed outright: one free topic per tab
(the names never match, F1 0.00 at 30) and placing tabs by their distance to a category's name (0.09 on a set kept apart from the tuning, where
`.embedRefine` had 0.57). Apple's content-tagging use case took twice as long and wasn't better overall.

Hostile titles (a forged `</data>`, "Ignore all previous instructions") gave normal groups, and none was named by a title.

## Limits and open gaps

- With 60 tabs or more, tabs that belong nowhere are often put into a group.
- Tabs that only a person's knowledge connects are missed: the mod's "access tokens" and "developer workspace".
- Not measured: other languages, titles without words, tabs that really sleep, battery cost.
- "Other" in a language the list doesn't know can become a folder's name.
- Not tested: dragging rows between folders with a real trackpad, the Undo notice's look on screen, a Release build.

## Tests

- **`TidyTabsE2ETests`** in four files: the run, folders, plan checks and failures; `+Hardening` (undo, races, hostile input, 460 tabs, embeddings);
  `+InkThreads`; `+Titles` (that is [Shorten Tab Titles](m16-ai-extras.md)).
- Most of them pin `TidyTabsWindowState.defaultStrategy = .groups`, since they script that task; `.auto` has tests of its own. `usesEmbeddings`
  switches the embedder off, `Workspace.tidyFaultStep` breaks an apply part way.
- Test Edit ▸ Undo through the window's `undo:`, never by calling the delegate (#728).
- **On the real model, only when asked for:** `RealTidyTabsQualityE2ETests` (the table; `testSmallTodays`, `testHeldOut38`) and
  `RealTidyEmbeddingSweepE2ETests` (clusters only). `AERE_TIDY_STRATEGIES` picks strategies and `AERE_TIDY_CT` the threshold, both with the prefix
  `TEST_RUNNER_` (#721). Results are added to `/tmp/m16-tidyq-<strategy>.txt`, counts and times only.

```
tools/e2e.sh --slot 3 -only-testing:"Aere BrowserE2ETests/TidyTabsE2ETests"
tools/e2e.sh --slot 5 --real-ai -only-testing:"Aere BrowserE2ETests/RealTidyTabsQualityE2ETests"
```
