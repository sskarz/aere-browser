# M14 Notes (Arc-style rich-text notes, drawn in Scribble)

A Note is a sidebar item (`SidebarItemKind.note`) like an Easel: created at the top of Today, pinnable, shown in the page card by an AppKit editor instead of a web view. Its row shows the first line of the text as the title, live.

## What the owner sees

- **New Note:** Command Bar ("New Note": new / note / notes / write / notepad / jot), File ▸ New Note, **⌃⌘N** (a rebindable `BrowserShortcut.newNote`, Tabs and Windows section; ⌘N / ⇧⌘N / ⌥⌘N / ⌘T are taken). No sidebar button (optional in the brief; skipped to keep the sidebar as it is).
- **Editor** (`aere.noteEditor`, `NoteEditorView`): toolbar buttons `aere.note.boldButton / italicButton / underlineButton / strikeButton / h1Button / h2Button / bulletButton / numberButton / checkButton / linkButton / undoButton / redoButton`; ⌘B ⌘I ⌘U, ⇧⌘X (strikethrough), ⌘K (link). Fonts are New York (serif), headings italic. List markers (bullet, number, checkbox) are drawn by `NoteLayoutManager`, not stored in the text.
- **Lists:** Return continues a list, Return on an empty item ends it, Delete at the start of a list item or heading makes it body text, a heading is followed by body text. A checklist box is a real click target (also when the window is not key: `acceptsFirstMouse`), ticking is undoable and greys the item.
- **Links:** ⌘K or the link button opens a one-line row (`aere.note.linkField`, Apply / Remove, `aere.note.linkNotice`). Only `http`, `https`, `mailto` are accepted anywhere (typing, paste, stored data). A plain click on a link opens a **new tab in the current Space** (mailto goes to the system); Option-click places the insertion point inside it.
- **Undo / redo** are in memory only (the toolbar tooltip says so); they are lost when the window closes.
- **Closing:** ⌘W / the × close whatever is selected. A Today note is archived (`archived_tabs.kind = 'note'`; the `notes` row stays so Restore brings the text back; 30-day expiry like tabs; clearing the archive deletes archived notes). A Pinned note is unloaded and deselected, its row stays. "Delete Note" (context menu, `aere.menu.deleteNote`) deletes for good. Context menu ids: `aere.menu.pin / unpin / archive / close / deleteNote`.
- **Page-only things do nothing to a note, by the same rule as for an Easel:** `BrowserWindowController.hasNoPageSelected` (an Easel or a note is selected and no Peek is open) drives everything: `BrowserShortcut.actsOnSelectedPage` keys are quiet no-ops (counted in `ignoredPageRequests`), `AppCommand.selectedPageCommands` are not offered and do nothing, and `PageMenuModel.pageActionsEnabled` disables the matching menu items (SwiftUI `.disabled` plus the live `NSMenuItem`s). The zoom keys do nothing on a note (they zoom the canvas on an Easel). Notes have no mechanism of their own; `NotesMenuModel` only carries `isIncognito` (New Note disabled in private windows).
- **Command Bar search:** up to 3 note rows (kind `.note`, action `.switchTab(id)`, so it switches Space like a tab) matched on title and body text through an FTS5 index.
- **Private windows refuse notes** (decision, see below): File ▸ New Note is disabled, the Command Bar does not offer the command, ⌃⌘N shows the in-window notice "Notes aren't available in private windows." and counts `refusedNoteRequests`.

## Storage (schema v17, one migration)

- `sidebar_items` is rebuilt (SQLite cannot change a CHECK in place) so `kind` may be `'note'`; `migrate` runs pending migrations with `PRAGMA foreign_keys=OFF` (restored afterwards) so dropping the old table cannot cascade into `windows` and friends (#551).
- `notes(seq INTEGER PRIMARY KEY AUTOINCREMENT, id UNIQUE, profile_id → profiles ON DELETE CASCADE, title, body BLOB (JSON), plain_text, created_at, updated_at)` and `notes_fts` (FTS5 over title + plain text, rowid = `seq`) kept by insert / update / delete triggers, so deleting a note, a profile or an expired archive row cannot leave index rows behind (`AereStore.noteIndexRowCount()` for tests). Searches only match notes that are in `sidebar_items` (archived ones are not offered).
- Writes: the editor debounces 0.5 s (`NoteEditorView.saveDelay`) and also flushes on deselect, close, window close, Command Bar open and quit (`prepareForTermination`). JSON and plain text are made on the store queue.
- The body is JSON (`NoteDocument`: blocks of runs), never HTML or RTF.

## Sanitizing (what a paste or drop can bring in)

Pasted / dropped content is reduced to `NoteDocument` before it touches the text: HTML by the note's own tokenizer (`NoteHTMLImporter`, no web view, no loading; script/style/iframe/object/video/svg/img content is dropped, only `<a href>` with an accepted scheme survives), RTF through `NSAttributedString` then `NoteDocument.fromAttributed` (attachments, colours, fonts, sizes dropped), else plain text. Control and bidi characters are removed. Fonts, colours and paragraph styles come from `NoteStyle` only. Caps: 4 MB per pasteboard type, 1,000,000 characters per note.
**Images: not supported** (decision). A picture or file on the pasteboard adds nothing; drag types are html / rtf / string only. Reason: no remote loads, no new file store, and the Easel already holds pictures.

## Limits and decisions

- Damaged stored text opens as an empty note with `aere.noteUnreadableNotice`; the bytes stay in the database until the first edit (no backup file, unlike Easels).
- **Sync** (2026-12-26): a note's text goes to the person's other devices, its place in the sidebar doesn't. While sync is on, notes that were put away don't expire ([sync](sync-design.md)).
- Two windows showing the same note reconcile when the selection returns (`reloadIfStale`), not live.
- **⌘W / ⌘T / ⇧⌘T:** ⌘W closes whatever is selected (`closeTab(id:)` is the one place that pushes onto `closedItems`, so ⌘W, the row's ×, Close / Archive / Unload Note all push exactly one entry). ⌘T opens a new tab only. ⇧⌘T ("Reopen Closed Item") pops the ONE shared `ClosedItemsStack` in close order. Notes add two cases mirroring the Easel's: `archivedNote(id:)` (a Today note, archived on close; reopen calls `Workspace.restoreArchivedNote(_:into:)`, which returns the note with its text to the top of Today and selects it; false and skipped when it was deleted, cleared or expired, or in incognito) and `pinnedNote(id:)` (a Pinned note is only unloaded; reopen reselects it; false when the row is gone or not in this Space). Incognito never pushes notes (they are refused there). Tests: `NotesClosedItemsE2ETests` (4): one entry per ⌘W, the mixed sequence tab A, Today note, Today Easel, Pinned note, tab B comes back as B, P, E (with its drawing), N (with its text), A, a note whose archive was cleared is skipped, page-only keys / commands / menu items quiet on a note.

## Tests

`NotesSmokeE2ETests` (create by Command Bar / ⌃⌘N / menu action, live title, ⌘B ⌘U ⇧⌘X and toolbar formatting, undo / redo, lists, checklist real clicks, link insert + click opens a new tab, relaunch persistence, Command Bar body search, ⌘W archive + restore, Pinned ⌘W, tab-only shortcuts, profile delete, private windows, rebinding, Light / Dark snapshots `notes-light.png` / `notes-dark.png`) and `AdversarialNotesE2ETests` (hostile HTML paste with zero requests to the fixture server, RTF with attachment and bidi characters, picture / file / 1.5 M-character paste, damaged stored note, 200 KB note `NOTES-METRIC`, upgrade from the v16 file with data kept, menu model, page commands as no-ops, Command Bar matching).
Measured (200 KB note, test host): open 30 ms, key press avg 2 ms / worst 12 ms, collecting the text to save 18 ms.

## QA findings

`AdversarialNotesQAE2ETests` (30 tests, all pass). Two real bugs found and fixed; the rest held.

| Bug | Fix | Test |
|---|---|---|
| The tool row did not fit a narrow card: with the page at its 300 pt minimum checklist / link / undo / redo were cut off (#557) | `NoteEditorView.layout` shrinks pitch (down to 20 pt) and gaps together | `testNarrowWindowToolbarFitsAndLightDarkLayoutWalk` |
| Live row title kept bidi overrides and zero-width-only first lines; live and saved titles used two different filters (#558) | one rule `NoteDocument.titleLine` for both | `testTitleFromOddFirstLinesIsOneCleanLine` |

Attacked and held: ⌘W / relaunch / window close straight after the last key with a 30 s debounce (nothing lost); two notes edited in quick succession; pin / unpin with a save pending; Space and profile switch with a pending save (right note, right profile, search scoped to the profile); two windows on one note (no cross write, reconciles on return); idle archive sweep; Space delete, profile delete (Today, Pinned, archived), expiry sweep, launch sweep and Clear Archive all remove `notes` and `notes_fts` rows; selected note restored after relaunch; v16 file with 40 tabs, nested folders, 5 Easels, an archived tab and a saved window migrates with every row kept, `PRAGMA foreign_key_check` empty, `integrity_check` ok, indexes present, cascades still work, live store has foreign keys on; a file from a newer version is untouched; hostile search text (quotes, `*`, `NEAR`, `-`, `title:`, unbalanced, injection, 100 KB, NUL) never errors, diacritics and CJK match; 10,000 notes search quickly; `javascript:` / `file:` / `data:` / custom schemes refused through ⌘K; link click opens a tab in the current Space and profile; RTF `HYPERLINK "javascript:"`, RTFD attachments, file URLs, srcset / CSS `url()` / preload / embed / audio / ping / form / base / refresh cause zero fixture requests and no attachments; 5 MB paste and a 100,000-line note stay bounded; RTL / emoji round trip; ⌘B/I/U never trigger browser shortcuts while ⌘L / ⌘T still work from the editor; page-only shortcuts and commands are silent (no beep, card or notice); every route to a new note is refused in a private window and nothing is written; Reduce Motion + held motion clock.

Not bugs, noted: deleting a folder sends its notes to the archive with their text (since 2026-12-12 Delete Folder deletes contents; Undo brings them back, `docs/features/folder-delete.md`); RTFD without a plain-text type pastes nothing; two windows are reconciled when the selection returns, not live (documented); a dirty editor in a second window is dropped without a flush if the first window archives the note (the archived text is the first window's last save).
