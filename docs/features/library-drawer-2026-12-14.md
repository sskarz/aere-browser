# Library drawer (2026-12-14)

The owner approved this design from the mockups in the project thread. The floating M14 Library card (720 × 600, centred) became a drawer over the sidebar's column. Downloads and Archived Tabs came back to the footer, in one always-visible **Library** button. There are now five sections: Downloads, History, Notes, Sketchbooks and Captures.

## Footer

The footer keeps its one-line layout: Ask mark | Spaces | Library | +.

- The **Library** button (`aere.sidebar.libraryButton`, label "Library") is a hand-drawn shelf mark: three spines, the third leaning, on a baseline (`ScribbleGlyph.library`).
- It is always there. It replaced the Downloads button, which only showed while a download was active.
- It still wears the download activity (`DownloadsActivityButton`, `DownloadActivity`):
  - while a download runs, the red progress ring;
  - for a finished download not yet seen, the red dot. The dot goes once the drawer's Downloads have shown it.
- A started download's flying slip lands on it and the button gulps.
- The tooltip and the accessibility help say what the downloads are doing ("Library — 1 new download"). The label stays "Library".
- In a private window, which has no +, the button takes the +'s place.
- A click opens the drawer and a second click closes it.

The + card's **Archived Tabs** and **Downloads**, and the Command Bar's Downloads and Archived Tabs, open the drawer on that section (History opens filtered to "Tabs put away"). Asked for a section while the drawer is open, it switches to that section instead of closing. The download tag's Open goes to Downloads.

## Drawer (`Features/Library/LibraryCard.swift`)

`aere.libraryCard`, in overlay `aere.libraryOverlay`, uses `OverlayView.Placement.drawer(trailing:inset:)`.

- **Size and look:** 470 pt wide and the window's full height, 8 pt in from the edges. It sits on the sidebar's side (on the right for a sidebar on the right). There is no scrim, so the page stays in view beside it. A 2.5 pt ink border, the checker shadow and paper.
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
- **Removed from the UI:** Reading List, Highlights and Spaces. Their stores are untouched. Highlights keep their own card. Reading List items are added and opened as before (`ReadingList.open`), but have no list view now (see "Not done").

| Section | Rows | Click | Other |
|---|---|---|---|
| Downloads | File-type tag (dog-eared page with the extension), name, "size · Done · time", grouped Today / Earlier | A finished row opens the file with its app (`DownloadCenter.open`, recorded in `openedURLs` under tests), like Chrome. The drawer stays open. | Folder button = Show in Finder (`revealedURLs`). Running rows keep Pause / Cancel and a red progress line, and aren't clickable. Right-click: Open, Show in Finder, Copy Download Link, Remove from List. A finished row drags out to Finder as the file. Footer: "Click to open · drag a file anywhere", **Open folder** (`aere.library.openDownloadsFolder`, `DownloadCenter.openFolder`, counted in `folderOpenCount` under tests) and **Clear** (`aere.library.clearDownloads`). |
| History | "Tabs you put away · kept N days" first: favicon with a tiny archive box, title, host (plus "expires in N days" near the end), the Space on the right, and a **Restore** pill shown on hover (`aere.library.restore.<id>`). Then the pages visited, by day (Today, Yesterday, date), with the time on the right (`aere.libraryRow.history.visit.<seed>`). | A tab put away is restored to the Space it came from and selected (`Workspace.restoreArchived`). A visited page opens in a new tab. Both close the drawer. | The filter: Everything / Tabs put away / Pages visited. Footer link **Clear put-away tabs** (`aere.library.clearArchive`) clears only the put-away tabs; put-away Sketchbooks and Notes stay until deleted one at a time. The archive's tabs, Sketchbooks and Notes are all listed. |
| Notes | Cards: bold title, first line, "Space · date" | Open (a live Note is selected; an archived one is restored) | Two-press delete (`aere.libraryDeleteButton.notes.<id>`) |
| Sketchbooks | Two columns of tiles: the drawing (vector `EaselPreview`), name, "Space · date" | Open / restore | Two-press delete |
| Captures | Three columns of thumbnails | Select: the detail pane | Copy, Add to Sketchbook, Show in Finder, Open Page, Delete (two presses) |
| Artifacts (agent experience PR C) | What agents made, grouped by project with Chats last | Opens the artifact's tab | See `artifacts.md` |

A private window lists Downloads only (its own): the rail has one item and the archive routes stay on Downloads.

The tabs put away appear in History because the owner asked whether archived tabs and history should be separate. Zen keeps them as separate Library sections; we merged them because both answer "where did that page go?".

## New buttons

- **New Note** and **New Sketchbook** close the drawer with its exit motion, make the item in the current Space and select it. A new note has the insertion point.
- **New Capture** closes the drawer and starts Capture Region.
- A section with nothing in it shows one line ("No notes yet.") with the same pill centred under it. Until the stored lists have arrived (`LibraryCard.hasStoredContent`) the pill stays on the title row and no line shows. A search that matches nothing keeps the pill on the title row.
- Downloads, History and private windows have no pill.

## Motion (`Features/Library/LibraryDrawerMotion.swift`)

All of it runs in Core Animation on the render server: `CABasicAnimation` with start offsets, and `strokeEnd` for the ink. There is no timer per frame, and an idle drawer ticks nothing. The timings are `AereMotion.Timing.LibraryDrawer`. It is a choreography of several steps, so it is not in the 0.25 s single-step token list. Each run is a `LibraryDrawerRun`, which registers with `AereMotion` (`Choreography`). That way `AereMotion.activeCount`, `finishAll()` and `advanceAll(toFraction: 1)` include it, and under `holdsClock` it waits for them.

- **Open (~0.5 s):**
  - a picture of the sidebar's tab list lifts and turns away like a notebook page (perspective rotateY to -88° about its hinge edge, fading, 460 ms ease-in-out). The real list hides under it while the drawer is open;
  - the drawer slides 18 pt in from its edge and fades in (380 ms, from 90 ms);
  - the rail icons draw stroke by stroke (strokeEnd 0→1, 35 ms apart from 120 ms) and their labels fade in;
  - the loop draws (420 ms) and the title wave draws (520 ms, from 160 ms);
  - the rows in view rise 8 pt and fade in (35 ms apart, from 200 ms).
- **Switch:** the loop draws round the new icon, the wave draws again and the new rows rise.
- **Close (~0.6 s):** the back arrow, Esc, ⇧⌘L, the Library button again or a click outside.
  - the rows sink 6 pt and fade (180 ms);
  - the loop and the wave un-ink (220 ms);
  - the drawer slides out and fades (280 ms, from 90 ms);
  - the page turns back in (420 ms, from 140 ms).

  `BrowserRootView.dismissOverlay` marks the overlay outgoing at once: it takes no clicks and is hidden from queries. The drawer leaves the window only when the exit ends (`OverlayChoreography.playExit`). It never vanishes.
- **Reduce Motion:** cross-fades only (the drawer and the tab list, 0.1 s); the ink is already drawn.
- **No motion:** without `AereMotion.plan` (a window that isn't on screen, or the test host without an override), everything changes at once.
- **Model values first:** the model values are set to the end state first. A run that is cut short (`finish`, or a window that went away through `landMotion`) lands on the final picture.

## Tests

- `LibraryE2ETests+Drawer.swift`:
  - the footer button (always there, left of +), the rail, titles and placeholders;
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

- **Reading List has no list view.** It left the Library as asked. Items can still be added (page menu, Command Bar) and are kept, but there is no place to browse them. Options: a sixth rail item, a filter inside History, or retire "Add to Reading List".
- **Two History UIs.** ⌘Y still opens the History card; the drawer's History is the browsing view.
- **The Library button is under the open drawer.** The drawer covers the sidebar column, so "click the Library button again" works by keyboard and accessibility. With the mouse, the back arrow sits about where the button was.
