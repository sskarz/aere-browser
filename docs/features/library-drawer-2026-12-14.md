# Library drawer (2026-12-14)

The owner approved this design from the mockups in the project thread. The floating M14 Library card (720 × 600, centred) became a drawer over the sidebar's column. Downloads and Archived Tabs came back to the footer, in one always-visible **Library** button. There are now five sections: Downloads, History, Notes, Sketchbooks and Captures.

(2026-12-27) It stands at the window's edge now and pushes the sidebar and the page aside ([library-push.md](library-push.md)), and the footer's
button opens the [recent downloads](downloads-menu.md), whose last row is the Library. Below is what it lists.

## Footer

The footer keeps its one-line layout: Ask mark | Spaces | Library | +.

- The **Library** button (`aere.sidebar.libraryButton`, label "Library") is a hand-drawn shelf mark: three spines, the third leaning, on a baseline (`ScribbleGlyph.library`).
- It is always there. It replaced the Downloads button, which only showed while a download was active.
- It still wears the download activity (`DownloadsActivityButton`, `DownloadActivity`):
  - while a download runs, the red progress ring;
  - for a finished download not yet seen, the red dot. The dot goes once the drawer's Downloads have shown it.
- A started download's flying slip lands on it and the button gulps.
- The tooltip and the accessibility help say what the downloads are doing ("1 new download"). The label is "Downloads and Library".
- In a private window, which has no +, the button takes the +'s place.
- A click opens the [recent downloads](downloads-menu.md), a second click closes them, and while the Library is open it closes that.

The + card's **Archived Tabs** and **Downloads**, and the Command Bar's Downloads and Archived Tabs, open the drawer on that section (History opens filtered to "Tabs put away"). Asked for a section while the drawer is open, it switches to that section instead of closing. The download tag opens the recent downloads.

## Drawer (`Features/Library/LibraryCard.swift`)

`aere.libraryCard`, in overlay `aere.libraryOverlay`, uses `OverlayView.Placement.drawer(trailing:)`.

- **Size and look:** 428 pt wide and as tall as the window, on the window's paper, at its edge on the sidebar's side. There is no scrim and no border: the sidebar and the page stand beside it.
- **Rail:** 84 pt wide, on slightly darker paper (clipped to the rounded face) with a hairline on its right.
  - Five sections, stacked and centred: `aere.library.section.downloads|history|notes|easels|captures` (Sketchbooks keeps the raw value `easels`). Each is a 22 pt glyph over a small label: download arrow, clock, page with lines, easel with a squiggle, and brackets with a circle.
  - The chosen section has a red hand-drawn loop round its icon.
  - The back arrow at the bottom (`aere.library.close`) closes the drawer.
- **Pane, from the top:**
  - the title (21 pt heavy) with a short red ink wave under it;
  - in Notes, Sketchbooks and Captures, a small pill on the title row, right-aligned: **＋ New Note**, **＋ New Sketchbook**, **＋ New Capture** (`aere.library.new.notes|easels|captures`). See "New buttons";
  - a one-line subtitle;
  - History's filter (`aere.library.historyFilter.everything|away|visited`);
  - the search field, "Search <Section>…" (`aere.librarySearchField`). It filters every section, and each rail item's value is its count of matches;
  - the list (`aere.libraryList`, rows `aere.libraryRow.<section>.<id>`, headings `aere.library.header.<slug>`);
  - Captures' detail pane;
  - a footer line (`aere.libraryNotice`) with links.
- **Removed from the UI:** Spaces. Reading List and Highlights were removed too and came back on 2026-12-16: nothing else listed them (see "Managing things").

| Section | Rows | Click | Other |
|---|---|---|---|
| Downloads | File-type tag (dog-eared page with the extension), name, "size · Done · time", grouped Today / Earlier | A finished row opens the file with its app (`DownloadCenter.open`, recorded in `openedURLs` under tests), like Chrome. The drawer stays open. | Folder button = Show in Finder (`revealedURLs`). Running rows keep Pause / Cancel and a red progress line, and aren't clickable. Right-click: see "Managing things". A finished row drags out to Finder as the file. Footer: **Open folder** (`aere.library.openDownloadsFolder`, `DownloadCenter.openFolder`, counted in `folderOpenCount` under tests) and **Clear** (`aere.library.clearDownloads`). |
| History | "Tabs you put away · kept N days" first: favicon with a tiny archive box, title, host (plus "expires in N days" near the end), the Space on the right, and a **Restore** pill shown on hover (`aere.library.restore.<id>`). Then the pages visited, by day (Today, Yesterday, date), with the time on the right (`aere.libraryRow.history.visit.<seed>`). | A tab put away is restored to the Space it came from and selected (`Workspace.restoreArchived`). A visited page opens in a new tab. Both close the drawer. | The filter: Everything / Tabs put away / Pages visited. Footer link **Clear put-away tabs** (`aere.library.clearArchive`) clears only the put-away tabs; put-away Sketchbooks and Notes stay until deleted one at a time. The archive's tabs, Sketchbooks and Notes are all listed, but not the notes sync brought: nobody put those away, so they are only under Notes (`LibraryPlace.elsewhere`). |
| Reading List | Icon, title, "Unread · site", the day added | Opens the page, or its saved copy when the site can't be reached (`ReadingList.open`) | |
| Highlights | Colour, the words, page and note, the day | Shows it on its page (`openHighlight`) | The highlights of every page, newest first |
| Notes | Cards: bold title, first line, "Space · date" | Open (a live Note is selected; an archived one is restored) | Delete, with Undo (`aere.libraryDeleteButton.notes.<id>`) |
| Sketchbooks | Two columns of tiles: the drawing (vector `EaselPreview`), name, "Space · date" | Open / restore | Delete, with Undo |
| Captures | Three columns of thumbnails | Select: the detail pane | On the picture: Add to Sketchbook, ⋯ (the right-click menu: Open Page, Show in Finder, Rename, Delete with Undo) and Copy |
| Artifacts (agent experience PR C) | What agents made, grouped by project with Chats last | Opens the artifact's tab | See `artifacts.md` |

A private window lists Downloads only (its own): the rail has one item and the archive routes stay on Downloads.

The tabs put away appear in History because the owner asked whether archived tabs and history should be separate. Zen keeps them as separate Library sections; we merged them because both answer "where did that page go?".

## Search, data and pictures

- **Search** splits the text into words. An entry matches when every word is in its title, detail, host or Space name (case,
  accents and character width ignored). For Notes that is the title and the first 400 characters of the text. One text filters
  every section, so the counts on the rail say where "invoice" is; that is why there is no "All" section.
- **Data** (`LibraryCommands.swift`, no tables of its own): the drawer opens at once with what is in memory, then one task reads
  the stored lists together (`Workspace.archivedTabs`, `AereStore.noteSummaries`, `CaptureStore.list`, the last 400 visits). An
  older answer is dropped by generation, and what the drawer already removed stays out (`removedIDs`).
- **It follows the workspace while open** (`libraryWorkspaceDidChange`, #597): opening and deleting look at where the item is at
  the press, not where it was when the drawer opened.
- **Only the current Space's profile** is listed. The section is remembered (`aere.library.section`), not from a private window.
- **Rows** are built only for what is in view (`LibraryListView`). Measured 2026-12-05 with 1,000 Sketchbooks, 1,000 Notes and 1,000
  captures (Debug build, the old card): on screen in under 20 ms, at most 35 rows built.
- **Pictures:** a Sketchbook is drawn from at most 150 strokes of 24 points and 60 boxes (`EaselPreview`), never a bitmap of the
  canvas. Captures are decoded off the main actor at 220 px (440 px in the detail pane), 160 kept.

Limits: at most 100,000 archived items are read; the capture store keeps 200 captures or 500 MB per profile. A drawing edited in
another window keeps its old thumbnail until the list changes. A capture that can't be decoded shows an empty cell.

## New buttons

- **New Note** and **New Sketchbook** close the drawer with its exit motion, make the item in the current Space and select it. A new note has the insertion point.
- **New Capture** closes the drawer and starts Capture Region.
- A section with nothing in it shows one line ("No notes yet.") with the same pill centred under it. Until the stored lists have arrived (`LibraryCard.hasStoredContent`) the pill stays on the title row and no line shows. A search that matches nothing keeps the pill on the title row.
- Downloads, History and private windows have no pill.

## Motion

(2026-12-27) It pushes the sidebar and the page aside: [library-push.md](library-push.md). The page turn of 2026-12-14 is gone.

## Managing things (2026-12-16)

The rule is [`managing-things.md`](../design/managing-things.md). Every row has a right-click menu in the standard order (ids
`aere.library.menu.<action>`) and the same keys: ↓ or Tab in the search field goes to the list, the arrows move, Return opens,
⌫ removes with an 8 s Undo, ↑ on the first row or Tab goes back, Esc closes. While the search field has the keyboard ⌫ is about
the text. There is one marked row and no multiple selection.

| Section | Menu besides Open / Restore | What removing does |
|---|---|---|
| Downloads | Show in Finder, Copy Download Link, Pause / Resume / Try Again / Cancel / Keep Original Name where they apply, Remove from List Only, Move to Trash | (2026-12-29) ×, ⌫ and **Move to Trash** take the file along. It goes to the Trash when the Undo is over, because Aere may not be let into the Trash to bring it back. A file that isn't the one that was saved any more (changed, or another one under its name) stays, one that is gone is let go, and the notice says which; the menu then has only Remove from List. One that changes during the Undo, or that the Trash refuses (a disk without one), is listed again with a notice. Only the newest three notices stay up: a file whose Undo made room for others still goes to the Trash. **Remove from List Only** and **Clear** leave the files alone |
| History | Copy Link, Delete All from This Site, Delete from History; a tab put away: Copy Link, Delete | Pages leave the store at once; Undo writes them back with title, visits, time, search words and index entry. Tabs put away wait in `ItemDeletions` |
| Reading List | Open Saved Copy, Mark as Read / Unread, Copy Link, Remove from Reading List | Row and saved copy go when the Undo is over. Adding the page again cancels the removal |
| Highlights | Edit Highlight…, Send to Note, Add to Sketchbook, Copy Link, Remove Highlight | Gone from the page and the store at once; Undo puts the same record back |
| Notes | Delete Note | As in the sidebar. No Rename: the name is the first line |
| Sketchbooks | Rename Sketchbook…, Delete Sketchbook | As in the sidebar; the name is typed over in the tile, also for one put away |
| Captures | Open Page, Copy, Add to Sketchbook, Show in Finder, Rename Capture…, Delete Capture | Picture and sidecar go when the Undo is over |

- **The list of finished downloads outlives a quit:** `Finished Downloads.json` in the storage folder, owner-only, the newest 200,
  without private windows and deleted profiles. Clear Browsing Data (History) and Forget This Site take theirs off it, also
  one whose Undo is still offered: Undo doesn't list it again. A file on its way to the Trash still goes there; Undo keeps the
  file and says that the list was cleared. When the database can't be opened the saved lists (this one and the paused
  downloads) are neither read nor written, so the next launch has them. A damaged list is set aside as
  `Finished Downloads.json.bad` (owner-only, the last one only), and any Clear Browsing Data (History), Forget This Site or
  deleted profile removes it: nobody can tell whose history is in it. One that can't be read just now is left alone,
  and what is new waits beside it. Details, also for the paused ones: see `download-pause-retry-2026-12-13.md`.
- **Commands:** Reading List and All Highlights (Command Bar and Tools menu) open their places.
- **A crash during the 8 s** leaves everything in its list, also a download that was to go to the Trash. Gone are History pages
  and highlights, and a download taken only off the list is off it, with its file untouched.

## Tests

- `LibraryE2ETests+Managing.swift`: one of each kind: its menu, ⌫, Undo, the menu's removal and a relaunch; keys only in the list;
  rename; Move to Trash, Clear and the list after a quit; the Reading List's and Highlights' places. Unit: `LibraryUndoUnitTests`,
  `DownloadListUnitTests`.
- `LibraryE2ETests+Drawer.swift`:
  - the way in through the shelf button, the rail, titles and placeholders;
  - every close method animating before the drawer goes;
  - section switching and Reduce Motion;
  - a finished download opening with a real click, Show in Finder, the right-click menu, drag-out and Open folder;
  - a running download being inert with its progress line;
  - History's archive and visits, the filter, search, and Restore with a real press;
  - + ▸ Archived Tabs and Downloads opening their sections, and a private window listing Downloads only;
  - Dark snapshots.
- `LibraryE2ETests+Create.swift`: each New button with the section empty and not, the current Space, the exit motion, selection, the capture picker and cancelling it, the pill's place before the stored lists arrive, Light and Dark empty states, and a private window with none.
- Archive tests moved to the drawer through `Harness/LibraryDrawerTestSupport.swift`: `archivedRow(i)`, `pressArchivedRestore(i)`, and `downloadID(.row, "<file name>")` for the old name-based Downloads card ids.

## Not done / for the owner

- **Two History UIs.** ⌘Y still opens the History card; the drawer's History is the browsing view.
