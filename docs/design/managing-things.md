# Managing things: make, open, rename, remove

**Rule (Sanskar, 2026-12-16).** Anything a person can make in Aere, or that Aere or an agent makes for them, can be
found, opened, renamed (when it has a name) and closed or removed, in a proper Aere way. No feature ships with a thing
the person can create but not get rid of. This applies to everything we build and everything we integrate (agent
harnesses, extensions, imports).

The audit that led to this rule, with every gap found on 2026-12-16, is in
[`managing-things-audit.md`](managing-things-audit.md).

## What every item needs

| Need | How Aere does it |
| --- | --- |
| **Find it** | It shows somewhere the person can see without knowing it exists: the sidebar, the Library, Settings or the item's own page. A thing that is only in a database or on disk is not findable. |
| **Open it** | Click, or ⌘↓ on the selected row. Return opens it only when it has no name to change. |
| **Rename it** (if it has a name) | Right-click ▸ Rename…, Return on the selected row (as in Finder), or double-click the name. Renaming happens in place where the name is shown. A form that Return opens (a rename, an edit) is left with Esc as with Cancel, in a card or a Settings page, and what it said ("… is already taken.") goes with it. |
| **Close it** (if it can be open) | ⌘W when it is in front closes *that* thing, never its parent. Closing never deletes. ⇧⌘T brings back what this window closed. |
| **Remove it** | Right-click ▸ Delete… (last in the menu, after a separator), ⌫ or ⌘⌫ on the selected row, and a visible control (× on hover or a Delete button). |
| **Undo** | Removing is instant, with the shared 8 s Undo toast. |
| **Confirm** | Only where Undo is impossible: something leaves Aere for good (a file outside Aere, an agent's own history, Remove All). The confirm says in plain words what goes and what stays. Passwords ask for Touch ID instead: copying, changing and deleting one. A deleted password still has Undo (it is kept in memory, for its Undo alone). |
| **Agent's own copy** | Deleting agent work also asks the agent to delete it from its own history when the agent supports it (ACP `session/delete`, Codex `thread/delete`). If it can't, the toast says the agent keeps its copy. The agent is asked only when the Undo is over, and never while Agents are off. Aere never removes an agent's files itself. |
| **Clearing beats Undo** | See below: what was cleared can't come back through an Undo that was still offered. |
| **Nothing left behind** | Removing deletes its rows, files, Keychain items and website data. A thing that is soft-deleted for Undo is finished at the end of the toast, at window close and at quit. |
| **Lists that grow** | Long lists get search, multi-select and "Remove All" (confirmed). |

### Clearing beats Undo

Clear Browsing Data, Forget This Site, Delete History Index… and deleting a profile mean "gone". An Undo still on screen must
not bring any of it back, in memory, on disk or in a list. Whoever keeps something for an Undo therefore:

1. keeps it where the clearing can reach it, not inside the Undo's closure; or asks the list of what was cleared since
   (`ClearedLog`) before it puts anything back;
2. is told **before** the store clears, so an Undo pressed while that runs finds nothing either;
3. drops exactly what the clearing covers (its range, site and profile). Undo gives back the rest and says what happened: where
   the rest is ("… stays in Tabs put away."), that the clearing took it ("The history was cleared, so … stays deleted."), or,
   when it went some other way, "Already deleted";
4. counts an Undo that still waits for something as not done yet: the clearing applies to it too. It asks again after
   every wait, and what it took out of a list for the Undo goes back there unchanged when the answer is no.

A file on its way to the Trash still goes there, and Undo can still save the file, but it isn't listed again.

| Undo of | What can clear it | How (checked 2026-12-16) |
| --- | --- | --- |
| A page or site of History | Clear Browsing Data, Forget This Site, Delete History Index… (its place in the index) | `TakenPages`, `Workspace.forgetTakenPages` |
| A deleted pinned tab, Favorite or folder, and what ⇧⌘T reopens (tabs, archived tabs, folders) | Clear Browsing Data with the history (closed in its range, in its profile, every window). Notes and Sketchbooks stay, also those in a deleted folder, and a Feed Folder they are in keeps its feed but not its rows or what was read; agent chats stay. A page belongs to the history of the profile it was closed in | `ClosedItemsStack.clear`, `Workspace.afterClearing`, `restoreArchived(unlessCleared:)`, `ClearedLog` |
| A download off the list | Clear Browsing Data, Forget This Site, its profile | `DownloadCenter.forgetTakenOff` |
| Reading List page, capture, tab put away, note, Sketchbook | Its profile only: Clear Browsing Data and Forget This Site leave these alone, on screen or not | The row stays in the store until the Undo is over (`ItemDeletions`) and goes with the profile |
| Highlight | Its profile, a private window's end | Undo asks for the profile first |
| What a site may do (Settings ▸ Websites & Extensions ▸ All websites, the site card) | Forget This Site, its profile; Clear Browsing Data with site data for a notifications answer (its range) | `ClearedLog`, `WebsiteAnswers.putBack` |
| Site whose passwords are never saved | Forget This Site, its profile | `ClearedLog`, `PasswordManager.putBackException` |
| Password | Its profile only: Forget This Site and Clear Browsing Data leave saved passwords alone | Undo asks for the profile first |
| Agent chat, thread, coordinator chat, project | Its window closing, Agents turned off, quitting: the delete is then final | `AgentChatRemoval.finishSetAside`, `ProjectDeletion.finishAll` |
| Folder of a project, what its agents may do without asking | The project's own delete | Undo asks for the project first |
| Feed item, Feed Folder | Its profile. Only hashes of closed items outlive the rows, and the GitHub token is never part of an Undo | `LiveFolderBackup`, `pruneStale` |

### Menu order

Right-click menus on any item use the same order:

1. Open (and Open in New Tab / in a Tab where it applies)
2. The item's own actions
3. Rename…
4. separator
5. Close (if it can be open)
6. Delete… (always last)

### Wording

Plain words, Aere's own names: "Delete", "Remove from List", "Move to Trash", "Close". Never "Destroy", "Purge" or
developer terms. Say what goes: "Delete "Trip notes"? It goes to the Trash for 8 seconds." Not "Are you sure?".

## Shared building blocks (use these, don't write new ones)

| Need | Use |
| --- | --- |
| Item kinds and how each is managed | `ManagedItems` (`Aere Browser/Design/ManagedItems.swift`; the entries are in `ManagedItems+Sidebar`, `+Library`, `+Settings`, `+Agents` and `+NotManaged.swift`) |
| Right-click menu in the standard order | `ItemMenu` (`Aere Browser/Design/ItemMenu.swift`); `ItemMenuRule` (same file) says what is wrong with any menu |
| ⌫, Return, ⌘↓ and double-click on rows | `ItemRowKeys` (`ItemMenu.swift`): ⌫ and ⌘⌫ delete; Return renames an item with a name the person can change and opens any other; ⌘↓ always opens; a held key counts once |
| The row the keys act on | `ItemFocusMark` (the accent line round it). In the sidebar `SidebarKeyboard` holds the keyboard: ⌃⌘S goes there, a click never does, so ⌫ in a page or a note can't reach a row. In a card's list the row itself takes it (`TouchUpRowView`) |
| A list in Settings or on a card | `KeyedItemView` and `KeyedItemList` (`Aere Browser/Design/KeyedItemList.swift`): click and arrows, ⌫, Return, Space, the menu, the focus line, and where the line goes after a removal. `RemovedPlaces` for Undo in an ordered list |
| The keyboard in a long list of the Library, History or Highlights | `LibraryListKeyboard` (part of `LibraryListView`; give the list `entryID` and `keysForEntry`): only ↓ or Tab from the search field, or a press that selects, puts it there, so ⌫ in a search is about the text. Return opens here, so Rename… is in the menu |
| A removal that is final after the Undo | `ItemDeletions` (`workspace.deletions`): one item or a batch; final when the time is over, its window closes or Aere quits; after a crash the thing is still there |
| Which hosts belong to a site | `SiteIdentity.host(_:isWithin:)` (the Public Suffix List), for everything that lists, deletes or forgets by site |
| History's Undo | `Workspace.takeHistory` / `putBack(_:)` (`TakenPages`): clearing reaches the pages until the toast goes |
| 8 s Undo toast | `BrowserWindowController.showUndoToast(_:identifier:link:undo:)` (`Aere Browser/Design/ItemRemoval.swift`); the time is `ItemUndo.seconds`. `ItemUndoToast.show(_:in:undo:)` in any window, Settings included |
| Confirm when Undo is impossible | `ItemDeleteConfirm` (`ItemRemoval.swift`; a popover next to the item) |
| Deleting agent work | `AgentChatRemoval` (chats, and the queue that asks the agents), `ProjectDeletion` (threads, projects): a question first only when it ends something the agent is doing, or Undo can't bring it all back. `AgentDeletedChats` keeps a deleted chat out of every list, also when the agent still has it |
| Rename in place | the row's inline rename, or `showRename` for things without a row |

## The checks that keep this true

- **`ManagedItems` lists every item kind** with how it is found, made, opened, renamed, closed and removed today, or a
  written reason why it is not something a person manages (for example an internal cache). What the rule asks for and
  isn't there yet is a `ManagedGap` that names its row in the audit.
- **`tools/check-managed-items.sh`** runs at the start of every `tools/unit.sh`. It fails when a stored table, a sidebar
  row kind, a Library section or a list row type has no `ManagedItems` entry, when an entry's source is gone, when
  two entries claim the same one, and when it can't read a `CREATE TABLE`'s name. A table a migration drops for good needs
  no entry. It can't see things kept only in files, UserDefaults or the Keychain: add those by hand.
- **`ManagedItemsUnitTests`** checks the shared menu and keys, that each entry's removal can be undone, is confirmed with
  a reason or loses nothing, that each entry has the right-click menu and the row keys, a gap for them or a written
  reason why they make no sense (`noRow`), that every gap is a row of the audit, and that the list of open gaps only shrinks.
- **`ManagedItemsE2ETests`** makes one of each thing in the sidebar in the real app and reads its real right-click menu
  against the rule, with today's problems written down exactly. Each later part adds its own items: press ⌫, check the
  Undo toast, press Undo, delete again and check the data is really gone.

## Checklist for every new feature

Copy this into the PR description and tick it:

- [ ] Every new thing a person (or an agent) can make is in `ManagedItems`.
- [ ] It can be found, opened, renamed (if named), closed (if it opens) and removed from right-click, keyboard and a visible control.
- [ ] Esc leaves a rename or edit form as Cancel does, and its error goes with it.
- [ ] Removing has the 8 s Undo, or a confirm that says what goes when Undo is impossible.
- [ ] Clearing beats Undo: delete it, clear or forget what it belongs to, press Undo. It stays gone.
- [ ] Agent work is also deleted from the agent's own history when the agent supports it.
- [ ] Nothing is left in the store, on disk, in the Keychain or in website data after removing it.
- [ ] Play-tested: made, renamed, removed and undone with real input.
