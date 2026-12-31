# M16 AI extras

Small AI features beside [Group Tabs](m16-tidy-tabs.md) and [Summarise and Ask](m16-summarise-ask.md): shorter tab titles, readable
download names, Command Bar answers about the person's own tabs and History, and the summary inside a Peek. The deadlines of the AI queue
are here too. The engine, the queue and the notices are in [m16-ai-foundation.md](m16-ai-foundation.md). Lessons #830 to #859, #1416
and #2412 in `docs/bugs-and-lessons.md`.

**The rules everything here keeps:**

- **Apple's on-device model only,** off until AI is switched on, with a switch for each feature in Settings ▸ AI.
- **Work the person starts always runs.** Automatic work follows the battery rule (`AIPolicy`).
- **Never in a private window.** A command there shows `aere.aiNotice` (its value is `AIService.code(failure)`, for example
  `unavailable.incognito`).
- **Titles, names and addresses are untrusted data:** they go to the model only in `AIUntrustedBlock`s, and every answer is checked in code.
- **AI never wakes a tab or keeps one loaded.** A sleeping tab gives only its saved title and address.
- Under the tests `FakeAIEngine` and `FakePageEmbedder` stand in.

| Switch (`AIFeature`) | Kind | With AI on |
|---|---|---|
| `tidyTitles` "Shorten tab titles" | the person starts it | on |
| `tidyTitlesAutomatic` "Shorten new tab titles automatically" | automatic | off |
| `tidyDownloads` "Give downloads readable names" | automatic | off |
| `askTabsHistory` "Find tabs and History from the Command Bar" | the person starts it | on |

The key is `aere.ai.feature.<case>`. Two later automatic features are on with AI: `awaySummary` ([coordinator-inbox.md](coordinator-inbox.md))
and `chatTitles` ([agent-chats-and-folders.md](agent-chats-and-folders.md)).

## Shorter tab titles

The menus say "Shorten Tab Titles"; the code and ids still say "tidy titles". Files in `Features/AIExtras/`:

- `TabTitleTidier.swift`: the rules, the prompt and schema, the check of the model's answers. Pure.
- `TidyTitlesModel.swift`: `TabTitleCenter`, one per Workspace: saved titles, pruning, the model call, the automatic mode.
- `TabTitleStore.swift`: `TabTitleFile`, one JSON file per profile.
- `TidyTitlesCommands.swift`: a window's commands, notices and Undo.

### What it changes

- **The page's own title is never touched.** `TabWebState.title` stays as the page gave it (History and the saved sidebar title use it). Only
  `titleOverride` (`TabTitleOverride`: `title`, `source`, `isName`) is set, and it shows only while the page's title still equals `source`.
  So a new page title wins by itself. The source must always be `tab.state.title` (#830).
- `displayTitle` also names print jobs, captures, clips on an Easel and the window, so those show the short title.
- **A name the person gave** (Rename Tab…) uses the same field and file with `isName`. It shows over every page title, through navigation,
  relaunch, closing, archiving and Undo, and shortening never touches it. At most 300 characters; a longer one is cut, never refused. An empty
  name or Restore Original Title gives the page's title back. In a private window it is only in memory.

### Where it starts

- **Command Bar or Tools ▸ Shorten Tab Titles** (`AppCommand.tidyTabTitles`): the website tabs of the current Space, Pinned and Today, folders
  included, at most 400. Not Favorites, Easels, Notes, tabs without an address, or `about:` pages.
- **A tab's menu:** "Shorten Title" (`aere.menu.tidyTitle`), or "Restore Original Title" (`aere.menu.restoreTitle`) while a short title or a
  name shows. "Shorten Title" is hidden in private windows and with AI or the feature off; the command stays listed and shows the notice.
- **Without Apple's model** (still downloading, Apple Intelligence off) the rules still run and the model's part is skipped without a word.
- Group Tabs does not shorten titles at its end: the two stay apart.

### The rules (`TabTitleTidier.rules`)

They drop control characters, a count at the start or the end of a part ("(3) ", "Inbox (3)"), the site's name at the start or end, a
leading "Site: " and an e-mail address part. The file's header has the exact order. They never give an empty title, never only the site's
name, never cut words and never add an ellipsis. Only an exact site name goes: "Dashboard | Acme Corp" on acme.com stays.

### The model

- Asked only about titles still over 40 characters (`maxLength`). It sees `t0 | title | host`, nothing else of the address.
- **10 tabs a call** (`maxTabsPerCall`). Batches of 20 made it drop only the site's name, and two thirds of the answers were too long (#859).
- **`accepts` is strict on purpose:** shorter than the rules' result, at most 40 characters, not only the site's name, and every word from the
  *original* title in the same order. Symbols must come from it too. A hostile title or a hijacked model therefore can't put new words in the
  sidebar. The cost: a good rewording is refused, and then the rules' result stays.
- An answer for a tab that closed or changed its title meanwhile is dropped (`staleDiscards`).

### Run and Undo

- The rules show at once, the model's titles as they come. `aere.tidyTitlesUndoNotice` with `aere.tidyTitlesUndo` stays 10 s. Undo puts back
  what each tab had before and stops a run that is still going. There is no Edit ▸ Undo for it.
- A run that changes nothing leaves the last run's Undo alone (#831). A press during a run does nothing.
- A title shortened before is asked about again only when it is still over 40 characters (#833).

### Automatic mode

Needs `tidyTitles` on too. One `ObservationLoop` per tab watches the title of loaded tabs. The rules apply at once; what is still too long goes
to the model 1 s after the last change, if the battery rule allows it (else `automaticModelSkips`). Tabs that were loaded before the switch
went on are left alone until their title changes.

### Saved titles

- `<storage root>/TabTitles/<profile uuid>.json`, folder 0700, file 0600, at most 4 MB and 5,000 entries, written 0.4 s after a change. Reading
  and writing happen off the main actor in one serial queue.
- **A damaged file must not reach the sidebar** (#855): entries are bounded and free of control and direction characters, and a linked
  folder is never written through. A file that can't be read is copied to `<uuid>.unreadable`, and a `<uuid>.lost` recovery state (listing
  any names explicitly cleared during recovery) persists until Sync finishes applying iCloud's names and the recovered JSON file has been
  durably written (`TabTitleFile.write(...) -> Bool`, #2412, #2640). Startup orphan cleanup checks `.json`, `.unreadable`, and `.lost` files.
- Nothing is written for a profile before its file was read (#832). A tab that moves to another profile takes its title along, and a file's
  entries for another profile's tabs are ignored (#856).
- **Pruned:** entries of tabs that are gone, titles the page replaced (not while it loads or sleeps), and files of deleted profiles. A *name*
  waits for its tab, which may be archived or come back with Undo.
- Switching the feature off keeps the saved titles showing.

## Readable download names

Off by default. While it or AI is off, nothing is looked at or recorded, and downloads that finished then are never renamed later. Files:
`Features/AIExtras/DownloadNaming.swift` (pure rules; its header defines "readable"), `DownloadTidier.swift` (owned by
`DownloadCenter.tidier`, called when a download has finished), and `renameFinished`, `restoreOriginalName` and `fileIsUnchanged` in
`Engine/DownloadCenter.swift`.

- **What it reads:** the file name, the page's title (first 200 characters), the site's label and the last two useful parts of the address.
  Never the file, the query or the fragment.
- **A readable name stays** (`report`, `invoice_83747382`). Names like `f8a1c3e9`, `IMG_20261207_8841` or `download (3)` are changed.
- **The order (`plan`):** page title, by rule → a real title that is too long goes to the model → words of the address, by rule, at least two →
  the model when the address has words but no name → else nothing. A too-long title must not fall through to the address (#837).
- **The model** is automatic work with a 20 s limit, at most 8 jobs at once (`maxPendingModelJobs`, #840). When the battery rule says no,
  only the rules work.
- **Every name is checked (`validate`),** also the rules' own: letters, numbers, spaces and a few signs, at most 80 characters, readable, and only
  words of the inputs (a plural "s" may differ).
- **The extension is never changed, cut or added,** `.tar.gz` counts as one. Names are limited by bytes and the base gives way (#839).
- **The rename is proven against the file that finished** (#838): size, date and inode are compared right before `renamex_np(RENAME_EXCL)`
  in the same folder. It never replaces a file and never follows a link; a taken name gets a number.
- **Left alone:** private downloads, a place the person chose, a file that was moved, changed, opened or shown in Finder, and a row taken off the
  list. `DownloadTidier.outcomes` says why, as a code and never a name.
- **Keep Original Name** is on the row in Library ▸ Downloads (`aere.library.download.keepOriginal.<id>`) and in its menu. It renames back under
  the same checks. The old name is saved with the finished downloads, so it survives a relaunch.

## Command Bar answers

"which tab had the flight booking?" shows the tab; "the recipe I read yesterday" shows the page. **Retrieval only, no generative call:** there is
no prompt to attack, and nothing leaves the Mac. Files: `Features/AIExtras/TabsHistoryAnswers.swift` (`AnswerQuestion`,
`AnswerVectorCache`, `TabsHistoryAnswerEngine`), `TimePhrase.swift`, `Features/HistoryIndex/MeaningMatch.swift`, and `startAnswers` in
`CommandBarController.swift`.

- **Needs** `askTabsHistory`; History answers also need `historySearch`. A private window has no answer engine at all.
- **What is asked:** a question's shape or a time phrase, in English only. One word, or a text without a space, is never a question.
- **Time phrases** become a window of visit dates. "N days ago" counts calendar days, because 86,400 s steps give the wrong day when the
  clocks change (#857). History knows only a page's latest visit, so a page read yesterday and again today isn't found by "yesterday".
- **Tabs:** those of every Space of the current profile (for a split pane, only of this Space and not what is on screen; with ⌘L not the
  tab in front), scored by the shared embedder. A tab that shares a word with the question needs no minimum score and
  gets up to 0.2 more. For the others `MeaningMatch` decides which scores count: a fixed floor dropped most right answers on the real
  embedder (#1416). Only rows within 0.12 of the best are shown. Assets are never requested; without them there are no tab answers.
- **History:** full text plus meaning. The open tabs' own pages are taken out first, or they push out the rest (#842). With a time phrase, the
  newest 5,000 matching rows are read. Without one, a page found only by meaning must share a word of the subject.
- **At most 3 rows** (`answer.tab`, `answer.history`): two tabs, then History, then more tabs. Titles are one safe line of 200 characters.
- **Never above the search (owner, 2026-12-21).** "do i need to pay for …" has a question's shape too, and Return once opened a tab that shared one
  word. A confident answer to a question comes right under the Search and Ask rows; others just above History. A row that is shown already
  isn't shown twice.
- **Typing never waits.** The pass starts 40 ms after a key (`answerDebounce`) and must be done 150 ms after it (`answerBudget`), else it is
  skipped. It still fills the vector cache for the next key (#844). Every key clears the answers and cancels the pass.
- With the switches off, typing must not touch `workspace.historyIndex`: looking at it builds it (#765, #857).

## Summary in a Peek

Summarise (⌥⌘S, the menu, the Command Bar or `aere.peekSummaryButton`) puts an embedded `SummaryCard` into the Peek itself: `PeekSummaryPanel`
(`aere.peekSummary`, `aere.peekSummaryClose`) in `Features/Peek/PeekCard.swift`, wired in `Features/AI/SummaryCommands.swift`.

- **The Peek owns the panel.** An overlay of its own above the Peek had to agree with it on who closes first (#848).
- **A fixed band under the page,** 200 pt and at most 45 % of the room. A band that grew with the text would resize the page at every line (#849).
- Esc closes the panel before the Peek; a second press closes it too. Closing the Peek, navigating in it, or switching AI off ends the
  request. **Expand to Tab cancels the summary** on purpose (#851). `validatePageAI` ends a summary whose tab isn't the one in front.
- The button is hidden in a private window and with AI or Summarise off. A Peek has no Ask.

## Deadlines in the AI queue (`Features/AI/AIQueue.swift`)

- A request ends as `.timedOut` at its deadline, waiting or running. Before, a waiting job was checked only when its turn came (#852).
- **One timer at most,** for the earliest deadline of the waiting jobs, and none when no waiting job has one.
- A job that was pushed back by a more urgent one keeps its first deadline (#853).

## Limits and open gaps

- Command Bar questions and time phrases work in English only.
- On the real model a few short titles are too terse ("loop skip"); the strict check can't judge that.
- Not tested: the real look of the Peek panel and the answer rows on screen, Summarise from Little Arc, titles in a Release build, tidying downloads
  into a folder on another disk.

## Tests

- `TidyTabsE2ETests+Titles.swift` (class `TidyTabsE2ETests`): the title rules as a table, the answer checks, Undo, relaunch, damaged files,
  profiles, the automatic mode. A sidebar label changes one main-actor turn later: read it with `waitForRow` (#835).
- `AIExtrasE2ETests`, with `+QA` for the answers and `+Downloads` for real WebKit downloads. "Now" is `TabsHistoryAnswerEngine.nowOverride`.
- `PageAIE2ETests.testSummaryInsideThePeekCard` and the three `testPeekSummary…` tests in `PageAIE2ETests+Hardening.swift`. Wait for the model
  request before you test that it is cancelled (#850, #858).
- `AIFoundationE2ETests.testQueuedRequestsTimeOutAtTheirDeadline`.
- Real model, only when asked for: `RealAIExtrasE2ETests` (answers, download names) and
  `RealTidyTabsQualityE2ETests.testRealTidyTitlesAnswerAcceptance`.

```
tools/e2e.sh --slot 3 -only-testing:"Aere BrowserE2ETests/AIExtrasE2ETests"
tools/e2e.sh --slot 6 --real-ai -only-testing:"Aere BrowserE2ETests/RealAIExtrasE2ETests"
```
