# Delete Folder deletes what is inside (2026-12-12)

Owner's call (2026-12-12): deleting a sidebar folder deletes everything in it. Before, Delete Folder moved the
contents up to the folder's parent, so a Tidy Tabs folder's tabs stayed behind after the folder went.

## Behaviour

- **Delete Folder** (context menu `aere.menu.deleteFolder`, or `closeTab` on a Today folder's id) deletes the folder,
  every folder inside it (any depth) and their contents. Pinned folders and Today (Tidy Tabs) folders alike.
  - Today tabs close (their back/forward lists are kept in memory for Undo).
  - Pinned tabs go to the **archive** (owner, 2026-12-12), at the page they showed and with their back/forward list,
    like Easels and notes below: after Undo and ⇧⌘T are gone they can still be restored from Library ▸ Archive
    (to the top of Today) for 30 days. Undo / ⇧⌘T take them back out of the archive, so no copy is left there; one
    already restored from the archive stays where it is and is not put back twice, and one archived again since
    stays in the archive. A pinned tab whose archive row is gone (archive cleared or expired) still comes back with
    Undo / ⇧⌘T from the snapshot; an Easel or note needs its archive row.
  - Easels and notes go to the **archive** with their drawing or text, as closing a Today one does (pinned ones too).
    The archive keeps them for 30 days (`ArchivePolicy.retention`) after Undo is gone; restore them from Library ▸
    Archive before then.
  - A live folder's feed rows go for good (they come from the feed). The user's own tabs, notes and Easels in or
    around a live folder are kept for Undo; the live folder comes back as a plain folder holding them.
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

- `Workspace.deleteFolder(_:) -> DeletedFolder?` and `restoreFolder(_:)`; `itemsInside(folder:)` lets every window on
  the workspace save open Easel canvases and note editors inside first (`BrowserWindowController.deleteFolder(_:)`,
  `flushEditors(of:)`). A selection inside the folder moves to the Today neighbour that stays and is saved, as
  `closeTab` does.
- `restoreFolder` reads everything it needs from the store first, then puts all rows back in one synchronous step, so
  a quit or `pruneEmptyTodayFolders` can't run halfway through.
- `DeletedFolder` (ClosedItems.swift): the rows (folder first, parents before children) with each tab's interaction
  state, and which rows went to the archive.

## Tests

`FolderDeleteE2ETests` (nested pinned folders with a tab, note and Sketchbook: delete, Undo, delete, ⇧⌘T, relaunch,
Remove Folder Keep Tabs, with the pinned tabs archived and taken back out; a pinned tab restored from the archive
before ⇧⌘T; a Today folder via the menu and `closeTab`, with the selection moved and saved; a live folder
holding a user tab, alone and nested in a normal folder; notice wording and timeout). Updated:
`TidyTabsE2ETests.testTodayFolderLifecycleAndRelaunch`, `NotesE2ETests+QA` (folder delete archives the note).
