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
| **Open it** | Click (or Return on the selected row). |
| **Rename it** (if it has a name) | Right-click ▸ Rename…, Return on the selected row, or double-click the name. Renaming happens in place where the name is shown. |
| **Close it** (if it can be open) | ⌘W when it is in front closes *that* thing, never its parent. Closing never deletes. ⇧⌘T brings back what this window closed. |
| **Remove it** | Right-click ▸ Delete… (last in the menu, after a separator), ⌫ or ⌘⌫ on the selected row, and a visible control (× on hover or a Delete button). |
| **Undo** | Removing is instant, with the shared 8 s Undo toast. |
| **Confirm** | Only where Undo is impossible: something leaves Aere for good (a file outside Aere, an agent's own history, Remove All). The confirm says in plain words what goes and what stays. Passwords ask for Touch ID instead. |
| **Agent's own copy** | Deleting agent work also asks the agent to delete it from its own history when the agent supports it (ACP `session/delete`, Codex `thread/delete`). If it can't, the confirm says the agent keeps its copy. Aere never removes an agent's files itself. |
| **Nothing left behind** | Removing deletes its rows, files, Keychain items and website data. A thing that is soft-deleted for Undo is finished at the end of the toast, at window close and at quit. |
| **Lists that grow** | Long lists get search, multi-select and "Remove All" (confirmed). |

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
| Item kinds and their actions | `ManagedItems` (`Aere Browser/Design/ManagedItems.swift`) |
| Right-click menu in the standard order | `ItemMenu` (same file) |
| ⌫ / Return / double-click on rows | `ItemRowKeys` (same file) |
| 8 s Undo toast | `BrowserWindowController.showUndoToast(_:undo:)`, built on `UndoToastView` |
| Confirm when Undo is impossible | `ItemDeleteConfirm` (popover next to the item) |
| Rename in place | the row's inline rename, or `showRename` for things without a row |

## The checks that keep this true

- **`ManagedItems` lists every item kind** with how it is found, made, opened, renamed, closed and removed, or a written
  reason why it is not something a person manages (for example an internal cache).
- **`tools/check-managed-items.sh`** runs in `tools/unit.sh --quick`. It fails when a new stored table, sidebar row
  kind, Library row kind or Settings list appears with no `ManagedItems` entry.
- **`ManagedItemsUnitTests`** checks each entry's menu has the standard order, a Delete or Close, a Rename when the
  item has a name, and a removal that is undoable or confirmed.
- **`ManagedItemsE2ETests`** makes one of every kind in the real app, right-clicks it, presses ⌫, checks the Undo toast,
  presses Undo, deletes again and checks the data is really gone.

## Checklist for every new feature

Copy this into the PR description and tick it:

- [ ] Every new thing a person (or an agent) can make is in `ManagedItems`.
- [ ] It can be found, opened, renamed (if named), closed (if it opens) and removed from right-click, keyboard and a visible control.
- [ ] Removing has the 8 s Undo, or a confirm that says what goes when Undo is impossible.
- [ ] Agent work is also deleted from the agent's own history when the agent supports it.
- [ ] Nothing is left in the store, on disk, in the Keychain or in website data after removing it.
- [ ] Play-tested: made, renamed, removed and undone with real input.
