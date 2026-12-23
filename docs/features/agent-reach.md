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
| Folded lists when everything is needed | `read --mode full` folds and cuts nothing |

## The first read of a page

(2026-12-23) Apps load, then fetch. A read taken the moment the load ended had an empty page, or only its frame, in at least 10 of 16 benchmark runs, and the agent read again or wrote its own fixed sleeps. Before the first read at an address the driver now asks the page every 25 ms (`contentPending` in `AgentSnapshotScript.swift`) until

- nothing has changed for 120 ms and no fetch of the page's own ended in that time (at most 600 ms, so a ticking page doesn't hold it up),
- the main part (or the whole page without one) and the first heading have something in them (at most 1 s), and
- nothing says it is loading: a loading word, also on a button that is off, a busy region, a spinner, a skeleton (at most 1.5 s).

A page that finished a while ago answers at once. The app keeps the time, because WebKit slows the timers of a tab that isn't on screen to one a second.

## Naming an element

Where a ref goes, what the element is called works too: `Save`, `button "Save"`, `"Edit" in "Order 1042"`, and for a field its label. `AgentDriver+Naming.swift` matches it against the same tree a read shows (`locate` in `AgentSnapshotScript.swift`).

- **One match or nothing happens.** Only the whole name counts (`Send` isn't "Don't send"), and the words after `in` must stand in the thing's own row, card or section, as whole words, never in a neighbour's. Several matches are an error that lists them with their refs; none is an error with the closest ones. Nothing is guessed.
- **As a read writes it** (2026-12-23). A name copied from a read where it was cut (`button "Lena Vogt Nov 4 Re: …"`, at least 20 characters), one without the count behind it (`Load more` for "Load more (10 remaining)"; only a count, and never for Delete, Send, Pay and the like), and `text "…"` as `find` lists words that belong to no control. Each only when exactly one thing has it.
- **Parts of the page** (2026-12-23), for `read`, `screenshot` and `inspect`: `main`, `navigation "Folders"`, `region "Results"`. `main` is the whole page (or the open dialog) where there is none. An action never takes one.
- **Safety is unchanged.** The session turns the name into a ref *before* it checks anything (`AgentSession+Naming.swift`), so grants, frame checks, password / card / code fields and the audit log see a ref as always. The page itself is authorized first (blocked pages, watch mode, the site's card), since the answer to a wrong name quotes the page. Only frames the session may already read are looked at. The audit log never keeps a name (page text): a call refused before its name became a ref is logged as "(by name)".
- **In a batch** every name is looked up first. One that nothing has yet (an earlier step opens the dialog) stays a name, and is looked up when its step runs, in the page's own frame only. By then the page may be another one (a click opened the checkout), so the session runs all its checks again: before the search and with the element that was found. The driver's own check still refuses a secret field.

## Refs on pages that redraw

(2026-12-23) Some pages build a list or a form anew on every change. The ref of a field, a choice or a suggestion from the last read was then gone in the middle of a script, though it was still there. Such a ref now goes on to the new element (`follow` in `AgentSnapshotScript.swift`), only when there is no doubt:

- it is something that is filled in or picked: a text field, combobox, slider, radio button, checkbox or option. **Never a button, link or menu item**: those do something at once, and the one drawn next may belong to another row, message or question. Their refs go stale as before.
- it was the only one on the page with its role and name when the page was last read, exactly one has them now, and
- what stands around it reads the same (`placeOf`): the address, everything an open dialog says, the last heading before it, and all of the nearest part around it that has words of its own (in a list or table the whole row), with the pictures, links and field values in it.

Everything that takes a ref looks its element up this way, the safety checks included, so they judge the element that is acted on. A page with more than 500 such controls isn't remembered, and refs still end with their document: a name works across loads and redraws.

## Suggestions

(2026-12-23) After `type` into a combobox or a search field (`suggests` in `AgentActionScript.swift`) the page gets up to 350 ms to begin to change, and as long as it says it is loading, at most 1.2 s. These lists follow a pause in the typing, so the reply used to show what the list had held before.

## New actions

- `click --double`, `hover`, and `drag <ref> <onto ref> [--before|--after]` (level: act, both ends checked). An element with HTML5 drag and drop gets the page's own drag events; anything else a real press, small moves and a release (`AgentDriver+Mouse.swift`); a list that makes its items draggable only when pressed (SortableJS) gets the page's own events after that. The button always comes up again, also when the person takes over halfway.
- `type --append` adds at the end; `type --replace "old words"` changes only those words, which must be in the field exactly once.

## Fewer round trips

- `browser_act navigate` answers with the page, unless reading it would take a second question to the person. A call before there is a tab answers `noSuchTab` with what the person has open.
- (2026-12-23) The first `read` of a session means the page the person has in front: all 16 benchmark runs began that way, were refused, and sent the address right back to `navigate`; two asked to read the person's own tab instead and waited two minutes for an answer. That address now opens in a tab of the session's own (`AgentSession.openUsersAddress`), only where the agent could have opened it without a question, and only once per session. A redirect that would need one (the agent's tab isn't signed in where the person's is) is refused without a card, and the tab closes again. Not on a checkout, a page agents don't touch, a watched site (bank, health, government), a private window, or an address with a query, which agents aren't told. The person's tab isn't touched or read; the answer says what may differ. `page` still asks for the tab itself.
- An action that changed most of a small page (up to 8,000 characters) answers with the whole page instead of no change list.
- `browser_act screenshot` puts the picture in the answer (`inline: false` for the link).
- Opening an address that is a file answers at once and says whether the download needs the person's OK (it ran out a 30 s wait). The download question itself is as before, except for text files (below).
- `aere script` takes the shapes agents write: `read("--mode", "text")`, `aere.act("click", ["b7"])`, `sleep(ms)`, `setTimeout`, `.catch` on an answer. `fetch` stays unavailable and says what to use.

- (2026-12-23) `read full` is the mode, as agents write it; something called that is `read '"full"'`.
- `wait time` takes `2`, `2s` or `500ms`. A plain number of 100 or more is milliseconds, and the reply says so (it was 30 s, silently).
- A `select` with a name the list doesn't have answers with the options that share the most words first. None is picked for the agent: 12/11 isn't 11/12, and "No insurance" isn't insurance.
- `click`, `type` and `fill` on a file field say how a file gets in (`select` with its full path). Which files may be used is unchanged.

## Text files on allowed sites

(Sanskar's call, 2026-12-22.) `navigate` to a CSV, TSV, plain text, Markdown or JSON address the site sends as a download shows it in the tab as text, when the session may read that site (`AgentSafety.showsAsText`, asked by `WebKitTab`'s response policy). WebKit locks an attachment it displays (no script runs in it, the agent's included), so `AgentTextFile` takes the bytes of the same request and loads them as plain text under the file's address. They pass through a temporary file that is deleted at once; nothing reaches Downloads and no card comes up. At most 10 MB; when the tab goes somewhere else or the person takes over first, the file is dropped. Reloading the address (also when a sleeping tab wakes) is a download again, which asks. Everything else is a download as before and asks: files a page starts itself (the reply names the address to open instead), other file types, and HTML, XML or SVG sent as a file, which would run as one of the site's pages.

A text file is read line by line: the first 100 lines (6,000 characters), then `401 lines, showing 100 (more: x1)`; `read x1` or `--mode text` gives all of it (up to 200,000 characters), and `find` searches its lines (`filePre` in `AgentSnapshotScript.swift`).

## Checkouts

(Sanskar's call, 2026-12-22.) A shop's checkout asks the person for every order; see `m18-agent-safety.md` "Checkouts". Uploading a file asks for each file; see "Uploads" there.

## Tests

`AgentDriverE2ETests+Reach` (`testReadWaitsForAPageThatFillsInAfterItLoaded`, `testLongListsShowTheirOptionsAndNameTheClosest` `testARefStaysWithItsControlWhenThePageDrawsItAgain`, `testNamesAsAReadWritesThem`, `testTypingWaitsForSuggestions` for the 2026-12-23 changes), `AgentBridgeE2ETests.testTheFirstReadOpensTheUsersAddress`, `AgentDriverUnitTests.testWaitTimeReadsMillisecondsToo`, `AgentSafetyE2ETests.testNavigatingToAFileAnswersAtOnceAndStillAsks`, `testATextFileIsReadWithoutADownload`, `testEveryCheckoutAsksAndTheAnswerEndsWithIt`, `testACheckoutIsAskedAboutAgainAndRefused`, `testAnAppThatLeavesItsCheckoutEndsTheAllow`, `testCheckoutFramesAndPopups`, `testASlowOrderIsNotAskedAboutTwice`, `testAnUploadAsksForEachFileAndEachTime`, `testUploadsFromASharedFolderAndIntoAFrame`, `testAnUploadIsForTheFileAndThePageOnTheCard`, `AgentBridgeE2ETests.testNavigateReadsACSVExport`, `testABatchCantNameItsWayIntoACheckout`, `AgentBridgeE2ETests.testBrowserActNeedsFewerCalls`, `testScriptsTakeTheShapesAgentsWrite`, `AgentBridgeUnitTests+Commands`, `ContextBudgetUnitTests` (the two listed tools and the instructions stay under 650 tokens).

## Limits

- A request that is still running isn't seen: a page that has its title and some words, and gets its data more than 120 ms later without saying so, is read without the data.
- A drag between two frames works only for pages that follow the mouse, not for HTML5 drag and drop.
- An element that needs more than one row of context to be told apart still needs a ref.
