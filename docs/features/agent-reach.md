# Agents do more with fewer calls (2026-12-22)

Asked for by Sanskar: agents driving Aere should do at least as well as in other AI browsers. In the benchmark of 2026-12-22 (the same eight graded tasks, Claude Code) Aere passed 5 of 8 and used about twice the calls Ardia did. The recordings showed why: things on the page that had no ref, looking a ref up before every click, actions that didn't exist, and replies that made the agent ask again. Aere changes only its own tools and page view, never how an agent works.

## What a read reaches

| Was missing | Now |
|---|---|
| Buttons and links inside a heading | listed under the heading with their refs (a heading's link to itself is left out) |
| Cards and rows that are only draggable, spreadsheet cells, focusable tiles | a ref each (`e12`), marked `draggable` when they are |
| A page still saying "Loading…", or loaded but still empty or changing | the read waits for the content, once per address (`awaitContent`, below) |
| A list's options behind "+9 more" | all of them when they are short (40 options, 600 characters), when the list itself is read, or in full mode |
| `find` with words that aren't side by side | lines with all of the words, else some of them; the header says "0 exact matches" |
| Folded lists when everything is needed | `read --mode full` folds and cuts nothing; a short page isn't folded at all ("What a script reads") |

## The first read of a page

(2026-12-23) Apps load, then fetch. A read taken the moment the load ended had an empty page, or only its frame, in at least 10 of 16 benchmark runs, and the agent read again or wrote its own fixed sleeps. Before the first read at an address the driver now asks the page every 25 ms (`contentPending` in `AgentSnapshotScript.swift`) until

- nothing has changed for 120 ms and no fetch of the page's own ended in that time (at most 600 ms, so a ticking page doesn't hold it up),
- the main part (or the whole page without one) and the first heading have something in them (at most 1 s), and
- nothing says it is loading: a loading word, also on a button that is off, a busy region, a spinner, a skeleton (at most 1.5 s).

A page that finished a while ago answers at once. The app keeps the time, because WebKit slows the timers of a tab that isn't on screen to one a second.

## Naming an element

Where a ref goes, what the element is called works too: `Save`, `button "Save"`, `"Edit" in "Order 1042"`, and for a field its label. `AgentDriver+Naming.swift` matches it against the same tree a read shows (`locate` in `AgentSnapshotScript.swift`).

- **One match or nothing happens.** Only the whole name counts (`Send` isn't "Don't send"), and the words after `in` must stand in the thing's own row, card or section, as whole words, never in a neighbour's. Several matches are an error that lists them with their refs; none is an error with the closest ones. Nothing is guessed.
- **As a read writes it** (2026-12-23). A name copied from a read where it was cut (`button "Lena Vogt Nov 4 Re: …"`, at least 20 characters), one without the count behind it (`Load more` for "Load more (10 remaining)"; only a count, and only behind Load, Show, See, View or More: Delete isn't "Delete (3)"), and `text "…"` as `find` lists words that belong to no control. Each only when exactly one thing has it.
- **What only goes with a name** (2026-12-23) can be left out: a time (`Board prep` for "Board prep · 09:00"), a tab's count, and for an option, radio button or tree item the lines under its name (`option "Priya Raman"` for the one with an address below it). Only when nothing else on the page begins with that name. Never on a button, a link or a menu item, where the time says whose appointment it cancels; and never a count, a price, a sign or another word on the same line, also when only the first word is in bold.
- **Text in something that acts** (2026-12-23) counts only when it is all that the button, link or choice is called: `Cancel` isn't "Cancel **09:00**" with the time in bold. The first line of a link or a choice may stand for it when the rest is below. And the words after `in` that belong to one row of a list or table never stand for a button beside that list (both were possible before, found in review). This knows a row by its markup (list, table, article and their roles): rows made only of plain `<div>`s or links, and plain clickable elements without a role, can't be told from a title or a card. A card whose facts are a list or a small table needs its button's ref, or the error's.
- **Patterns** (2026-12-23), as in `find`: `button /load more/`. The agent says itself that this is only a part of the name. Several matches are an error that lists them.
- **In a part of the page** (2026-12-23): `button "Close" in dialog`, `Save in form "Address"`, with the kinds of parts below. Tried only when the words after `in` name nothing as they stand, and only a dialog goes without its name: "Delete in main" can mean the row called main (a review found it deleting another row).
- A shortened name or a pattern waits its turn: in a batch it is looked up when its step runs, and a whole name in one frame goes before it in another.
- **Parts of the page** (2026-12-23), for `read`, `screenshot` and `inspect`: `main`, `navigation "Folders"`, `region "Results"`. `main` is the whole page (or the open dialog) where there is none. An action never takes one.
- **Safety is unchanged.** The session turns the name into a ref *before* it checks anything (`AgentSession+Naming.swift`), so grants, frame checks, password / card / code fields and the audit log see a ref as always. The page itself is authorized first (blocked pages, watch mode, the site's card), since the answer to a wrong name quotes the page. Only frames the session may already read are looked at. The audit log never keeps a name (page text): a call refused before its name became a ref is logged as "(by name)".
- **In a batch** every name is looked up first. One that nothing has yet (an earlier step opens the dialog) stays a name, and is looked up when its step runs, in the page's own frame only. By then the page may be another one (a click opened the checkout), so the session runs all its checks again: before the search and with the element that was found. The driver's own check still refuses a secret field. A name that did have its element is looked for again just before its step (2026-12-24): when an earlier step gave that element another name (a list that reuses its rows shows another entry in it), the batch stops there and nothing is pressed.

## Refs on pages that redraw

(2026-12-23) Some pages build a list or a form anew on every change, and a ref from the last read is stale then, though the control seems to be still there. **It stays stale on purpose.** Carrying it over to the control drawn next was tried and taken out: in two reviews an old Delete deleted the next row, and an old Approve approved the next person's request, because what tells the two apart can stand anywhere on the page. It would have helped 1 of 16 benchmark runs. The error names the nearest match, and a name (`radio "Sam"`) works across redraws and reloads; since 2026-12-24 the tool's own description and the skill say so.

## Several tabs

(2026-12-23)

- A call without a tab goes to the tab the agent used or opened last. It was the newest one: an agent that opened a CSV in a second tab and went back to the first got the CSV again with its next script, in two benchmark rounds.
- The tabs of a session share one count for refs (`AgentDriver.refFloor(of:)`), so `b7` never means two things. A ref used on another tab than its own is an error that names its tab. (Two reads that run at the same moment in two tabs can still give the same number, and frames inside a page number their own.)
- When nothing has a name and there is more than one tab, the error says which tab and address were searched.
- (2026-12-24) `navigate … --new-tab` answers with the new tab's id and that of the tab before it. Agents listed their tabs after each one to find the way back.
- `tabs new <address>` opens a tab, as `navigate <address> --new-tab` does; any other word after `tabs` is an error.

## Long fields

(2026-12-23) A read of a field by itself (`read t61`) has all of its text, up to 20,000 characters, and a full read or `inspect` up to 2,000. Elsewhere it is cut at 120 characters, 400 where people write paragraphs (a text area, an editor). It was 120 everywhere, `full` was ignored behind a ref, and `read main text` was taken for a name. `find` looks in the whole text.

## Suggestions

(2026-12-23) After `type` into a combobox or a search field (`suggests` in `AgentActionScript.swift`) the page gets up to 350 ms to begin to change, and as long as it says it is loading, at most 1.2 s. These lists follow a pause in the typing, so the reply used to show what the list had held before.

## New actions

- `click --double`, `hover`, and `drag <ref> <onto ref> [--before|--after]` (level: act, both ends checked). An element with HTML5 drag and drop gets the page's own drag events; anything else a real press, small moves and a release (`AgentDriver+Mouse.swift`); a list that makes its items draggable only when pressed (SortableJS) gets the page's own events after that. The button always comes up again, also when the person takes over halfway.
- `type --append` adds at the end; `type --replace "old words"` changes only those words, which must be in the field exactly once.

## Fewer round trips

- `browser_act navigate` answers with the page, unless reading it would take a second question to the person. A call before there is a tab answers `noSuchTab` with what the person has open.
- (2026-12-23) The first `read` of a session means the page the person has in front: all 16 benchmark runs began that way, were refused, and sent the address right back to `navigate`; two asked to read the person's own tab instead and waited two minutes for an answer. That address now opens in a tab of the session's own (`AgentSession.openUsersAddress`), only where the agent could have opened it without a question, and only once per session. Whatever its page would ask about until the agent uses the tab again (a redirect or a script that goes to a sign-in on another site, since the agent's tab isn't signed in where the person's is) is refused without a card (`AgentSafety.quietTabs`); when the address can't be opened that way, the tab closes again. Not on a checkout, a page agents don't touch, a watched site (bank, health, government), a private window, or an address with a query, which agents aren't told. The person's tab isn't touched or read; the answer says what may differ. A first `page` (`browser_act`) does the same: its card stayed up for two minutes in both research runs, with nobody there. The answer says that a second `page` asks for the person's own tab. Not in a chat of Aere's own pane, where "this page" is the tab as the person sees it, nor when the address has something after a #.
- (2026-12-23) `tabs` and a call before there is a tab name `page` next to `navigate`. In a script the first `read` doesn't open the address in front, and Codex, asked to read "this page", heard only of `navigate` and asked the person for a link.
- An action that changed most of a small page (up to 8,000 characters) answers with the whole page instead of no change list.
- `browser_act screenshot` puts the picture in the answer (`inline: false` for the link).
- Opening an address that is a file answers at once and says whether the download needs the person's OK (it ran out a 30 s wait). The download question itself is as before, except for text files (below).
- `aere script` takes the shapes agents write: `read("--mode", "text")`, `aere.act("click", ["b7"])`, `sleep(ms)`, `setTimeout`, `.catch` on an answer. `fetch` stays unavailable and says what to use.

- (2026-12-23) `read full` is the mode, as agents write it; something called that is `read '"full"'`.
- `wait time` takes `2`, `2s` or `500ms`. A plain number of 100 or more is milliseconds, and the reply says so (it was 30 s, silently).
- A `select` with a name the list doesn't have answers with the options that share the most words first. None is picked for the agent: 12/11 isn't 11/12, and "No insurance" isn't insurance.
- `click`, `type` and `fill` on a file field say how a file gets in (`select` with its full path). Which files may be used is unchanged.

## What a script reads

(2026-12-23) Asked for by Sanskar after a look at Ardia's own code (Apache-2.0 command line; ideas only, nothing copied). Its agents weren't faster per step, they needed fewer steps: 95 against about 120 for the same eight tasks (measured on different nights). Four of Aere's own habits cost the difference, and one gave wrong answers.

- **A script gets the whole page.** `aere.read()` used to hand a script what a person-sized answer looks like: 8 of 41 rows, long text cut, or only what changed since the last read. A script that added up invoices added up nine of thirty-one. Now the bridge asks for the read whole (`AgentStep.whole`, `AgentDriver.readWhole`), and the helper gives the script that. Names, field values and addresses are uncut in it too. Printed as it is (also inside a longer string or an object) it comes out in the short form, so nothing gets longer for the agent. The next read outside a script is never told as changes from one the agent may not have seen (`readByScript`).
- **Rows.** `aere.rows()` (`read --mode rows`, `rows` in `browser_act`): a table as `[{Plan: "Pro", Seats: "10", url: …}]`, a list as `[{text, url}]`, a CSV, TSV or JSON page as its rows. Without a ref the page's only table, else its only list (not a menu's, not one inside another); several are an error that names them. Values are the page's words, never numbers it guessed. Cells keep their column: merged cells fill the rows below, headers in several rows are joined (`2024 Q1`), a hidden cell leaves an empty value, and the parts of a grid with pinned columns are put together by their row numbers, in that order. A row's own header ("9:00") names no column, search fields under the headers aren't a row, a table that is mostly buttons (a seat map) gives the names of those with only a letter or a mark on them too (`× (Seat 7C, aisle, occupied)`, 2026-12-24; a cell that shows a number keeps it alone), a cell with only a field in it is that field's value, and a header that is a table of its own (it stays in sight while the rows scroll) names the columns of the one right under it, when both have the same place and width. A table that is empty now answers with no rows, never with something else on the page. Printed as an object, columns named by a year come first: JavaScript puts number-like keys there. A footer's totals are told in a note, not as a row (a sum would count them twice). A table that says it has more rows than the page holds says so. When the page's own part has no table or list, the frames a read shows are looked at in order. A file's separator is the one that splits most of its first records evenly, and lines above the first of those are left out as a title; plain prose is an error. Ids of 16 digits and more keep their digits. At most 5,000 rows.
- **Text mode has the tables.** `--mode text` was the reading view's text, which keeps an article and drops the rest: a pricing page's "Limits by plan" came back as a heading with nothing under it. It is the page's own tree now, without refs: headings, lists, table rows, code line by line, field values (a password only as "(hidden)", and never in the name of something whose label it stands in), a page layout made with tables line by line, frames the session may read. What stands around the main part (banner, menus, footer) is left out when the main part has something in it, and a last line says so.
- **Short pages aren't cut.** Text over 280 characters is cut only when the page wouldn't fit in 8,000 characters without the cuts. Opening one e-mail took a second read before. (2026-12-24) Lists aren't folded there either: when a page (or the part that was asked for) hides at most 100 items, has no more than 10,000 elements and has room for them in those 8,000 characters, it is written once more without folds (`unfoldedWhenShort`). A calendar page of 800 characters said "23 items, showing 8", and every benchmark round spent reads on such lists. A read says so in its first line (`nothing folded or cut`): in the play-test agents looked at a list of 23 again to be sure that it was all of it. It never says so when a frame is missing, a dialog hides the page or a table holds only some of its rows; such a table (`aria-rowcount`) says `(the page holds 40 of 1000 rows now)` above them. A longer page folds as before, and so does a list that would take the room of a text shown whole (a mail beside 60 folders).
- **A script that ends on `navigate`** gets the page with it, as `browser_act navigate` does, unless reading it would ask the person something.
- **A script that fails** says what it had already done (`navigate, click b7`), so that an agent doesn't do it twice. Commands and refs only, never a name: the message isn't fenced. An error of Aere's that the script changed is fenced.
- What a script prints is fenced once, as a whole. The fences inside went.

Looked at and left out: running any code in the page or fetching with its cookies, as Ardia's scripts may. A person's signed-in pages are open in Aere, and the checks on every action would mean nothing.

## Text files on allowed sites

(Sanskar's call, 2026-12-22.) `navigate` to a CSV, TSV, plain text, Markdown or JSON address the site sends as a download shows it in the tab as text, when the session may read that site (`AgentSafety.showsAsText`, asked by `WebKitTab`'s response policy). WebKit locks an attachment it displays (no script runs in it, the agent's included), so `AgentTextFile` takes the bytes of the same request and loads them as plain text under the file's address. They pass through a temporary file that is deleted at once; nothing reaches Downloads and no card comes up. At most 10 MB; when the tab goes somewhere else or the person takes over first, the file is dropped. Reloading the address (also when a sleeping tab wakes) is a download again, which asks. Everything else is a download as before and asks: files a page starts itself (the reply names the address to open instead), other file types, and HTML, XML or SVG sent as a file, which would run as one of the site's pages.

A text file is read line by line: the first 100 lines (6,000 characters), then `401 lines, showing 100 (more: x1)`; `read x1` or `--mode text` gives all of it (up to 200,000 characters), and `find` searches its lines (`filePre` in `AgentSnapshotScript.swift`).

## Checkouts

(Sanskar's call, 2026-12-22.) A shop's checkout asks the person for every order; see `m18-agent-safety.md` "Checkouts". Uploading a file asks for each file; see "Uploads" there.

## Tests

`AgentDriverE2ETests+Reach` (`testReadWaitsForAPageThatFillsInAfterItLoaded`, `testLongListsShowTheirOptionsAndNameTheClosest` `testARefStaysWithItsControlWhenThePageDrawsItAgain`, `testNamesAsAReadWritesThem`, `testShorterNamesAndPartsOfThePage`, `testALongFieldIsReadInFull`, `testRefsBelongToTheirTab`, `testTypingWaitsForSuggestions`, `testAReadForAScriptIsWhole`, `testTextModeKeepsTables`, `testTextModeKeepsTheLinesOfCode`, `testAShortPageIsNotCut`, `testAShortPageDoesNotFold`, `testAListDoesNotCutTheTextBesideIt`, `testRowsNameTheButtonsOfAGrid`, `testRowsFromTablesListsAndFiles`, `testRowsOfTablesWithMergedCells`, `testRowsKeepTheirHeadersAndWordsApart`, `testRowsKeepTheirNames`, `testRowsOfAGridComeInItsOrder`, `testRowsInAFrame`, `testASecretFieldInsideALabelIsNotInItsName`, `testTheRestOfATextLeavesOutASecretEditor`, `testAScriptGetsLongAddresses` for the 2026-12-23 changes), `AgentBridgeE2ETests.testScriptsWorkWithTheWholePage`, `AgentBridgeE2ETests.testTheFirstReadOpensTheUsersAddress`, `testTheFirstPageOpensTheUsersAddress`, `testStoppingTheFirstPageAsksNothing`, `AgentDriverUnitTests.testWaitTimeReadsMillisecondsToo`, `AgentSafetyE2ETests.testNavigatingToAFileAnswersAtOnceAndStillAsks`, `testATextFileIsReadWithoutADownload`, `testEveryCheckoutAsksAndTheAnswerEndsWithIt`, `testACheckoutIsAskedAboutAgainAndRefused`, `testAnAppThatLeavesItsCheckoutEndsTheAllow`, `testCheckoutFramesAndPopups`, `testASlowOrderIsNotAskedAboutTwice`, `testAnUploadAsksForEachFileAndEachTime`, `testUploadsFromASharedFolderAndIntoAFrame`, `testAnUploadIsForTheFileAndThePageOnTheCard`, `AgentBridgeE2ETests.testNavigateReadsACSVExport`, `testABatchCantNameItsWayIntoACheckout`, `AgentBridgeE2ETests.testBrowserActNeedsFewerCalls`, `testScriptsTakeTheShapesAgentsWrite`, `AgentBridgeUnitTests+Commands`, `ContextBudgetUnitTests` (the two listed tools and the instructions stay under 650 tokens).

## Limits

- A request that is still running isn't seen: a page that has its title and some words, and gets its data more than 120 ms later without saying so, is read without the data.
- A drag between two frames works only for pages that follow the mouse, not for HTML5 drag and drop.
- An element that needs more than one row of context to be told apart still needs a ref.
