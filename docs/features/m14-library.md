# M14: Library

> **2026-12-14:** the card described below became the **Library drawer**: a drawer over the sidebar's column with an icon rail of five sections (Downloads, History, Notes, Sketchbooks, Captures), opened from the footer's always-visible Library button. Reading List, Highlights and Spaces left it. What changed is in [library-drawer-2026-12-14.md](library-drawer-2026-12-14.md); the search, the thumbnails and the lazy list below still hold. Since 2026-12-16 Reading List and Highlights are back, and one press deletes, with Undo.

Arc's Library, drawn in Scribble: one card that lists what the person has collected, in five sections. No SQLite schema change (the next free version stays v19): it reads what is already stored.

## Opening

| What | Where |
|---|---|
| Show Library | ⇧⌘L (`BrowserShortcut.showLibrary`, rebindable in Settings ▸ Shortcuts, section Tabs and Windows; ⇧⌘L is not a reserved key and had no owner) |
| Menu | Window ▸ Library (shows the live shortcut), above the window list |
| Command Bar | `AppCommand.showLibrary` ("Library"; kept out of the Tools menu; offered in incognito) |

Asking again while the card is open closes it. Esc and a click outside the card close it (the same `OverlayView` path as the History card). The card uses the overlay `AereMotion` tokens (`overlayIn` / `overlayOut`) through `presentOverlay` / `dismissOverlay`; nothing in the Library has its own duration.

## The card (`Features/Library/`)

`aere.libraryCard` (720 x 600, centred, `aere.libraryOverlay` is its overlay). From the top: title, search field `aere.librarySearchField`, the section strip, a notice line (`aere.libraryNotice`), the list (`aere.libraryList`) and, for Captures, a detail pane (`aere.libraryCaptureDetail`).

- Sections: `aere.library.section.downloads|easels|notes|captures|spaces` (Scribble tab buttons; the chosen one is drawn with the red underline, the number of matches is drawn next to the title). The last chosen section is remembered in `AereSettings` (`aere.library.section`, not written from incognito).
- Search: one text filters all five sections at once. It is split into words and an entry matches when every word occurs in its folded search key (case, diacritics and width ignored): Downloads = file name + source host, Easels = title + Space name + place, Notes = title + whole text + Space name, Captures = title + host + "region" / "whole page", Spaces = name. Each tab shows its own count of matches, so "invoice" tells which sections have one. There is no "All" section on purpose. Return in the field opens the first match of the chosen section (selects the first capture).
- Rows: `aere.libraryRow.<section>.<id>`; a click on the row runs its primary action. Row height 56, built lazily by `LibraryListView` (an `NSScrollView` that builds only the visible rows plus a few, rows are reused by index, never a stack of 1,000 views). Captures are a grid of 124 x 104 cells of the same list view.

### Section content

| Section | Row | Actions |
|---|---|---|
| Downloads | name, size (finished), date, state | row = open the file (recorded in `DownloadCenter.openedURLs` under tests); `aere.libraryRevealButton.downloads.<id>` (recorded in `revealedURLs`); `aere.libraryRemoveButton.downloads.<id>` (remove from the list, the file stays); `aere.libraryCancelButton.downloads.<id>` while downloading. The rows follow the live `DownloadItem`s (ObservationLoop), so progress and finishing update in place. |
| Easels | vector thumbnail, title, Space, "Edited <date>" / "Archived <date>", place (Today / Pinned / Archived) | row = open: a live Easel in another Space switches to that Space and selects it; an archived one is restored into the current Space through `Workspace.restoreArchived` (the existing path, drawing and pictures come back). `aere.libraryDeleteButton.easels.<id>` |
| Notes | title, one-line snippet, place, date | same as Easels (`restoreArchivedNote` path); `aere.libraryDeleteButton.notes.<id>` |
| Captures | thumbnail cell; selecting shows the detail pane | `aere.libraryCaptureCopyButton` (the capture's PNG + TIFF to `CapturePasteboard`, private pasteboard under tests), `…EaselButton` (the existing `addCaptureToEasel(.lastUsed)` path), `…RevealButton` (recorded in `browser.library.revealedFiles` under tests), `…PageButton` (http / https source only), `…DeleteButton` |
| Spaces | colour dot, name, "N pinned · N in Today", "Current" | row = switch to that Space (`switchToSpace`) |

### Delete

(**2026-12-16:** one press with an 8 s Undo, as everywhere else; see "Managing things" in `library-drawer-2026-12-14.md`. Below is how it was.) The sidebar's Delete Easel / Delete Note has no confirmation, and the Library sits one click from a list of dozens, so deletion takes two presses on the same button: the first arms (the row says "Delete “title”? Press × again."; the detail button says "Delete? Press again"), the second deletes. Changing section, searching or pressing anything else disarms. Easels and Notes go through the existing Workspace paths (`deleteEasel`, `deleteNote`); an archived one goes through `Workspace.deletions` (`ItemDeletions`) (takes the archive record, then the same delete, and removes an Easel's picture folder). A capture's PNG and sidecar are deleted through `CaptureStore.delete`.

### Thumbnails

- Easels: `EaselPreview` (`LibraryModel.swift`) reduces the document to at most 150 strokes of at most 24 points and 60 boxes (text cards and clips), in canvas points. `EaselThumbView` draws them as vector paths scaled to fit (hand-drawn box outlines through `ScribblePen`, no bitmap of the canvas). Built off the main actor, cached per Easel and `updatedAt` (revision) in `LibraryThumbnails`; a live Easel's document is in memory, an archived one's is read with one single-row query (`AereStore.storedEaselDocument`).
- Captures: ImageIO thumbnail decode (`CGImageSourceCreateThumbnailAtIndex`, max 220 px for cells, a larger one for the detail pane) on a background queue, `NSCache` (160 pictures), requested only for visible cells, completion applied to the cell if it still shows that capture.

## What it reads (no schema change)

`BrowserWindowController.showLibrary()` (`LibraryCommands.swift`): the card opens at once with what is in memory (downloads, the live Easels and Notes by title, Spaces with counts). Then one `Task` reads, concurrently: `Workspace.archivedTabs(for:limit:)` (archived Easels and Notes), `AereStore.noteSummaries(profileID:)` (one SQL over `notes`, `substr(plain_text, 1, 400)`, no JSON decode) and `CaptureStore.list` (detached, off the main actor). The answers replace the card's content minus anything the card already deleted (`removedIDs`); an older answer (generation) is dropped. Nothing ticks while the card is open: no timers, no display link.

Scope: the profile of the current Space. Other profiles' Easels, Notes and captures are not listed (their Spaces aren't either).

## Incognito (decision)

An incognito window opens the same card with only the Downloads section (this private window's own downloads). Easels, Notes, Captures and Spaces are not listed: a private window keeps none of them, and listing the normal profile's collection inside a private window would show it to whoever is looking at that window. The section isn't remembered from incognito.

## Other changes outside `Features/Library/`

- `AereStore.noteSummaries`, `storedEaselDocument`; `NoteSummary` in `StoreRecords.swift`.
- `DownloadItem.startedAt`, `DownloadCenter.open(_:)` (recorded under tests), `remove(_:)`.
- `Workspace.archivedTabs(for:limit:)`, `Workspace.deleteArchived(_:)`.
- `CaptureState.libraryNotice` (the capture code reports "Copied" / "Added to Easel" to the Library notice line while the card is open instead of the page notice).
- `BrowserShortcut.showLibrary`, `AppCommand.showLibrary`, Window-menu item, `AereSettings.librarySection`.

## Tests

`LibrarySmokeE2ETests` (11) and `LibraryPerformanceE2ETests` (1): open by ⇧⌘L / menu / Command Bar / Esc / outside click / asking again; every section's items and tab counts; search with real typing across sections; an Easel in another Space switches Space; archived Easel and Note restored with title and text; delete needs two presses (live and archived, section change disarms); captures copy (private pasteboard), reveal (recorded), add to Easel, delete removes both files; downloads open / reveal / remove; incognito lists only Downloads; a rebound shortcut and the chosen section survive a relaunch; animated open / close through the `AereMotion` hooks; every section in Light and Dark (snapshots `/tmp/aere-e2e-snapshots-slot2/m14-library-<section>-<light|dark>.png`, layout walk for clipped labels / buttons).

### LIBRARY-METRIC (1,000 Easels + 1,000 Notes + 1,000 captures, one profile, Debug build, slot 2)

| Section | Card on screen with rows | Stored lists merged | Listed | Rows built |
|---|---|---|---|---|
| Easels | 18 ms | 4.5 s (waits for 1,000 pending Easel writes on the store queue; 100 ms once they are done) | 1,000 | 24 |
| Notes | 15 ms | 0.14 s | 1,000 | 24 |
| Captures | 10 ms | 0.10 s | 1,000 | 35 |

The card is on screen in under 20 ms in every case (limit: 200 ms); the stored lists follow without blocking the main actor.

## Not verified

- Real Finder reveal / open of downloads and captures (recorded under tests), real clipboard (a private pasteboard under tests), real trackpad scrolling of the list, on-screen feel of the open / close animation at 60 / 120 Hz.
- A profile with more than 100,000 archived items (the archive read is capped at that).
- Captures are capped at 200 per profile by the capture store itself, so the 1,000-capture measurement raises that cap in the test (`CaptureStore.setLimits`).

## QA findings

Class: `AdversarialLibraryQAE2ETests` (19 tests; run on slot 2). One real bug family (lesson #597); everything else held.

| Found | Fix | Test |
|---|---|---|
| The open card never followed the workspace. An Easel / Note archived elsewhere and then deleted from its (stale "live") row reported "Deleted" but stayed in the archive; an archived row restored elsewhere was "deleted" without deleting the live item and said "That item is gone" when opened; a live row whose item was archived did nothing on click; items created, renamed or deleted in another window and Spaces created / renamed / deleted never appeared or vanished. | `libraryWorkspaceDidChange()` (called from `workspaceDidChange`) compares a signature of the live lists with the card's and refreshes: live lists at once, stored lists through the generation-guarded reload, Spaces alone for counts / colour. Delete and open decide by `workspace.items[id]` at press time. | the four state-change tests |

Held (no change needed), each with a test: an armed delete still targets the same item when a newcomer re-sorts the list (armed key is the id); a row of an item deleted elsewhere does nothing; deleting the card's profile closes the card and its capture pictures go; hostile search text (diacritics, RTL, full width, regex / SQL characters, 500,000-character query, whitespace) is plain text; Return with no match leaves the card, the filter survives a section change, typing 21 keys over 1,000 Easels takes 0.18 s; incognito never lists the normal collection (not by remembered section, search, Return, section picks or later workspace changes) and the normal card never lists private downloads; another profile's Easels / Notes / captures / Spaces are not listed; corrupt, truncated, 16,384 x 8 and 8 x 16,384 pictures, a sidecar with no picture, a picture with no sidecar and an Easel with 5,000 strokes and 5,000 cards at `greatestFiniteMagnitude` coordinates leave the card alive with a bounded preview (150 strokes x 25 points, 60 boxes); Esc in the focused search field closes the card (the typed text goes with it); the Library over the Command Bar closes the bar, the Command Bar over the Library closes the card; ⇧⌘L repeated while the card animates in / out leaves no overlay and no active motion; a 560 x 420 window with 480-character titles keeps the card inside the window with unique, labelled ids (Dark, Reduce Motion); downloads follow start / cancel / remove (a running one can't be removed); deletes survive a relaunch and a closed card is released.

Decisions for the owner (behaviour left as built):
- A Peek or the Command Bar is replaced by the Library (one overlay at a time, as every card); the capture picker is cancelled by Esc and the Library together leave no veil (checked), but ⇧⌘L while the picker is up is not refused.
- A drawing edited in another window while the card is open keeps its old thumbnail until the list changes (the revision is the Easel's save time at the last list refresh).
- A picture that fails to decode shows a blank cell and is retried each time the cell is rebuilt (not cached as a failure).
- The 400-character limit on what a Note's text searches (the snippet read) is unchanged.
