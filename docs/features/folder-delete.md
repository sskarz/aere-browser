# Delete Folder deletes what is inside (2026-12-12)

Owner's call (2026-12-12): deleting a sidebar folder deletes everything in it. Before, Delete Folder moved the
contents up to the folder's parent, so a Tidy Tabs folder's tabs stayed behind after the folder went.

## Behaviour

- **Delete Folder** (context menu `aere.menu.deleteFolder`, or `closeTab` on a Today folder's id) deletes the folder,
  every folder inside it (any depth) and their contents. Pinned folders and Today (Tidy Tabs) folders alike.
  - Tabs close (their back/forward lists are kept in memory for Undo).
  - Easels and notes go to the **archive** with their drawing or text, as closing a Today one does: never lost, even
    after Undo is gone (Library ▸ Archive).
  - A live folder's feed rows go as before (they come from the feed). A tree holding a live folder gets no Undo.
- **Undo:** the notice "Deleted “Trips” and 4 items" (`aere.folderDeletedNotice`, button `aere.folderDeletedUndo`,
  8 s, `BrowserWindowController.folderDeletedNoticeSeconds`) at the bottom of the page card puts it all back
  (`Workspace.restoreFolder`): the folder at its old place among what is there now, children in their old order,
  Easels and notes taken back out of the archive. Something restored from the archive meanwhile stays where it is.
- **⇧⌘T (Reopen Closed Item)** brings a deleted folder back too: `ClosedItem.folder(DeletedFolder)`, per window and
  per profile like every closed item (in memory only).
- **Remove Folder, Keep Tabs** (`aere.menu.ungroupFolder`, `Workspace.ungroupFolder`) is the old behaviour: only the
  folder goes, its contents move up in its place. Not offered on live folders.
- No confirmation dialog: the app has none for sidebar deletes; Undo and ⇧⌘T are the safety net.

## Code

- `Workspace.deleteFolder(_:) -> DeletedFolder?` and `restoreFolder(_:)`; `itemsInside(folder:)` lets the window save
  open Easel canvases and note editors inside first (`BrowserWindowController.deleteFolder(_:)`).
- `DeletedFolder` (ClosedItems.swift): the rows (folder first, parents before children) with each tab's interaction
  state, and which rows went to the archive.

## Tests

`FolderDeleteE2ETests` (nested pinned folders with a tab, note and Sketchbook: delete, Undo, delete, ⇧⌘T, relaunch,
Remove Folder Keep Tabs; a Today folder via the menu and `closeTab`; notice wording and timeout). Updated:
`TidyTabsE2ETests.testTodayFolderLifecycleAndRelaunch`, `NotesE2ETests+QA` (folder delete archives the note).
