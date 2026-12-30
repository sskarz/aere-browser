# Recent downloads (2026-12-27)

Sanskar: a click on a download should open a small menu with the newest ones, not the whole Library. Of two ways to get to it they
picked "One button": the sidebar's shelf button opens this menu, and the Library is its last row.

## What it does

- **The shelf button** (`aere.sidebar.libraryButton`, "Downloads and Library") opens and closes it. While the Library is open it closes
  that. The [note about a download](download-notice-2026-12-11.md) opens it too. ⇧⌘L, Window ▸ Library and the Command Bar go straight to the
  Library, and + ▸ Downloads to its Downloads.
- **Five downloads**, the newest first. Those still on their way are always among them, however many came after
  (`RecentDownloadsCard.recent`). The rows are the Library's (`Features/Library/DownloadRows.swift`): open, Show in Finder, pause, go on,
  try again, take off (its file goes to the Trash) with Undo, the same right-click menu, dragging the file out.
- **Below them** "Library" (`aere.downloadsMenu.library`) and the downloads folder (`aere.downloadsMenu.openFolder`).
- Opening a file, Finder or the Library closes it. So do Esc, a click beside it, taking off its last row and folding the sidebar away.
  ↓ goes into the rows.
- The red dot goes for the files it has shown.

## Where it stands, and how it moves

- Over the shelf button with its tail on it, wider than a narrow sidebar; with the sidebar away, at the page's corner, where the
  note is then. `BrowserRootView.placeDownloadsMenu` says where in every layout pass.
- From the button it opens out of its tail (`InkSettle.grow`). From the note, **the note grows into it**: its edges go to the menu's on a
  spring, its words fade, the rows fade in (`takeDownloadNote`, `SpringClock`).
- A row that goes slides off while the others close up and the card gets smaller. It closes back towards its tail.
- Reduce Motion: it fades.

## iPhone

"Show" on "Getting …" opens a short sheet (`NewestDownloads`, `BrowserModel.Sheet.downloads`) as high as what is in it, with the same
five (`PhoneFiles.newest`) and "Library" below them, which goes on to the Library's Downloads. It closes with its last file.
On a phone on its side iOS gives the sheet the whole screen and no handle: there it has a close button.

## Tests

`BrowserShellE2ETests+DownloadsMenu`; the iPhone's choice of five in `FileTests.theNewestFew`.
