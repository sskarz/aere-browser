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
  8 s, `ItemUndo.seconds`) at the bottom of the page card puts it all back
  (`Workspace.restoreDeleted`): the folder at its old place among what is there now, children in their old order,
  Easels and notes taken back out of the archive. Something restored from the archive meanwhile stays where it is.
- **⇧⌘T (Reopen Closed Item)** brings a deleted folder back too: `ClosedItem.deleted(DeletedItem)`, per window and
  per profile like every closed item (in memory only).
- **Remove Folder, Keep Tabs** (`aere.menu.ungroupFolder`, `Workspace.ungroupFolder`) is the old behaviour: only the
  folder goes, its contents move up in its place. Not offered on live folders.
- A page inside with unsaved typing asks "Leave this page?" first, one after the other, as ⌘W does (2026-12-16, `deleteItem`,
  `LeavePageGate`); Stay on any of them keeps the whole folder. Delete Tab on a pinned tab or a favorite asks the same way.
- A feed's row that is deleted stays away at the next refresh, and Undo brings it back as the feed's; a Feed Folder comes back
  with its feed (`m14-live-folders.md`).
- A change made while it asks ends the Delete and keeps everything: the item was moved or unpinned, something was put in the
  folder, a page closed some other way (`LeaveAnswer.gone`), the window closed. A notice says "“Trips” changed, so it was
  kept." (A feed's own new rows don't count.) A page that asks once more after its Leave, or was typed in since, is asked
  again. Archive Tab asks as well.
- Its Space is gone: a pinned tab, note or Sketchbook comes back (Undo, ⇧⌘T) in the Space in front, or, when that is another
  profile's, in a Space of its own profile, and a notice says which (`WindowTabs.undoDelete`). Without a Space of its profile
  it stays in Tabs put away, and the notice says so. A folder doesn't come back then: its pinned tabs, notes and Sketchbooks
  are in Tabs put away, its Today tabs are gone with it.
- No confirmation dialog: the app has none for sidebar deletes; Undo and ⇧⌘T are the safety net.

## One pinned tab, favorite, note or Sketchbook (2026-12-16)

Delete Note and Delete Sketchbook used to be final at once. Everything in the sidebar is now deleted the way a folder
is: at once, with "Deleted “Recipe”  [Undo · 8]", and ⇧⌘T. It comes back in its place, folder and Space, with its text or
drawing, and in front if it was in front and nothing else was chosen since. If its Space went meanwhile, it comes back in the
Space in front.

- **A pinned tab or a favorite** stays in Tabs put away afterwards, as one deleted with its folder does.
- **A note or a Sketchbook** is gone for good once its Undo is over (`ItemDeletions`, `Features/Workspace/ItemDeletions.swift`):

| When | What is written |
| --- | --- |
| Delete | The open editor saves. The row moves to the archive (one transaction); text, drawing and pictures stay where they are. It is in no list while it waits: the Library, Tabs put away, note search. |
| Undo, ⇧⌘T | The row goes back from the archive to the sidebar. |
| 8 s over, its window closes, Aere quits | One transaction deletes the archive row and the text or drawing; then the Sketchbook's picture folder goes. Nothing is done for one that isn't in the archive any more. |
| A crash in the 8 s | It is in Tabs put away: nothing is lost, and it can be restored or deleted there. |

The Library deletes through the same path (`deleteFromLibrary`); one that was put away already just waits there, and Undo
lists it again. A note or Sketchbook deleted *with its folder* stays in the archive for 30 days, as before.

**Archive Tab** is on the ⇧⌘T stack too (`ClosedItem.archivedTab`): the tab comes back out of the archive, selected, in the
Today folder it sat in or at the top of Today.

## Code

- `Workspace.delete(_:) -> DeletedItem?` and `restoreDeleted(_:)`; `itemsInside(folder:)` lets every window on
  the workspace save open Easel canvases and note editors inside first (`BrowserWindowController.deleteItem(_:)`,
  `flushEditors(of:)`). A selection inside the folder moves to the Today neighbour that stays and is saved, as
  `closeTab` does.
- `restoreDeleted` reads everything it needs from the store first, then puts all rows back in one synchronous step, so
  a quit or `pruneEmptyTodayFolders` can't run halfway through.
- `DeletedItem` (ClosedItems.swift): the rows (folder first, parents before children) with each tab's interaction
  state, and which rows went to the archive.

## Tests

`FolderDeleteE2ETests` (nested pinned folders with a tab, note and Sketchbook: delete, Undo, delete, ⇧⌘T, relaunch,
Remove Folder Keep Tabs, with the pinned tabs archived and taken back out; a pinned tab restored from the archive
before ⇧⌘T; a Today folder via the menu and `closeTab`, with the selection moved and saved; a live folder
holding a user tab, alone and nested in a normal folder; notice wording and timeout). Updated:
`TidyTabsE2ETests.testTodayFolderLifecycleAndRelaunch`, `NotesE2ETests+QA` (folder delete archives the note). One item by itself:
`ItemDeletionUnitTests` (place, text, the end of the 8 s, a quit, a crash, a closing window, Archive Tab),
`NotesE2ETests.testDeletedNoteComesBackWithUndoAndIsGoneAfterIt`, `EaselsE2ETests`, `LibraryE2ETests`; the random workspace
test deletes, undoes and ends the time too.
