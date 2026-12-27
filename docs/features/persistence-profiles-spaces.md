# M4 — Persistence, Profiles, Spaces, Hibernation & Command Bar v2

M4 replaces the SwiftData template with a SQLite + FTS5 store and builds the workspace model on top of it:
Profiles with isolated website data, Spaces with the Favorites / Pinned / Today sidebar, lazy session restore,
tab hibernation, auto-archive and a Command Bar that searches history.

| Area | Files |
|---|---|
| Store | `Aere Browser/Persistence/AereStore.swift`, `SQLiteConnection.swift`, `StoreRecords.swift` |
| Live model | `Aere Browser/Features/Workspace/Workspace.swift` (`Profile`, `Space`, `SidebarItem`, `Workspace`, `WorkspaceObserver`) |
| Overlays | `Aere Browser/Features/Workspace/WorkspaceCards.swift`, `BrowserShell/OverlayView.swift`, `Design/ScribbleCards.swift` |
| Sidebar | `Features/Sidebar/SidebarView.swift` (`SidebarContent`), `SidebarComponents.swift` |
| Window | `BrowserShell/BrowserWindowController.swift` (Space/selection, context menus, overlays) |
| Engine | `Engine/WebKitTabEngine.swift` (per-profile data stores, removal), `Engine/WebKitTab.swift` (`wake` / `hibernate` / `checkCanHibernate`) |
| Command Bar | `Features/CommandBar/CommandBarController.swift` |

---

## 1. Store (`AereStore`)

### File and lifetime
- Path: `~/Library/Group Containers/<team>.com.sanskarthapa.Aere-Browser/Storage/aere.sqlite`, with a link in `~/Library/Application Support/Aere Browser/`, where it was until beta 53 ([architecture, section 21](../architecture.md)). Under `--ui-testing` it is `/tmp/aere-uitest-<id>/aere.sqlite` (`AereLaunchOptions.databaseURL`).
- Real launch: `AereAppController.launch()` calls `AereStore.open(at:) async`. The open, migration and initial load all run on the store queue. The first window opens once the `Workspace` exists. URLs that arrive before then (for example a default-browser open) are queued in `pendingURLs`.
- If the open fails, the browser still runs with a store-less `Workspace`. Nothing is saved, and the error is logged under the `store` category.
- The test host uses `AereStore.openWaiting(at:)` because `startSession` is synchronous.
- `close()` is the only call that blocks (`queue.sync`). It drains pending writes and runs `sqlite3_close_v2`. It is called from `applicationWillTerminate` and at test teardown, before the temp directory is deleted. Closing first avoids M1 lesson 8 (the "vnode unlinked while in use" error).

### Threading
- `AereStore` is a `nonisolated final class` that is `@unchecked Sendable`. It owns one `SQLiteConnection`, which is touched only on a private serial `DispatchQueue` (`com.sanskarthapa.AereBrowser.store`, QoS `.userInitiated`).
- **Writes** (`saveItems`, `recordVisit`, `archive`, …) use `queue.async` and never block the main actor.
- **Reads** (`searchHistory`, `archivedTabs`, `historyCount`, `diagnostics`) are `async` and resume once the queue has run them.
- Because the queue is serial, a read always sees every write that was enqueued before it.
- Records crossing the boundary (`ProfileRecord`, `SpaceRecord`, `SidebarItemRecord`, `HistoryHit`, `ArchivedTabRecord`) are `nonisolated` `Sendable` structs. The main-actor model never hands a class instance to the queue.

### Pragmas and migrations
- Pragmas: `journal_mode=WAL`, `synchronous=NORMAL`, `foreign_keys=ON`, `temp_store=MEMORY`.
- Migrations form an ordered array of closures. `PRAGMA user_version` records how many have run, and each one runs in a transaction. `schemaVersion` was 1 in M4; M5 appended v2 (`split_groups`) and v3 (`site_settings`) — see `docs/features/split-peek-littlearc-chrome-media.md`.
- New columns or tables are added by appending a closure. Never edit a shipped one.

### Schema (v1)
| Table | Purpose / notable columns |
|---|---|
| `meta` | key/value (`last_space_id`) |
| `profiles` | `id`, `name`, `data_store_id` (the `WKWebsiteDataStore` identifier), `sort_order` |
| `spaces` | `profile_id` → profiles (cascade), `theme` (`SpaceTheme.rawValue`), `selected_item_id`, `sort_order` |
| `sidebar_items` | One table for favorites, pinned tabs, pinned folders and Today tabs. Columns: `section ∈ {favorite, pinned, today}`, `kind ∈ {tab, folder}`, `parent_id` (folder nesting, cascade), `space_id` (NULL for favorites, which are per profile), `url`, `title`, `interaction_state` BLOB, `is_expanded`, `last_active_at`. Indexed on `(space_id, section, parent_id, sort_order)`. |
| `history` | One row per `(profile_id, url)`, with `visit_count`, `last_visit_at` and `frecency`. Indexed on `(profile_id, frecency DESC)`. |
| `history_fts` | An FTS5 **external-content** table over `history(title, url)`, using `unicode61 remove_diacritics 2` with `prefix='2 3'`. It is kept in sync by `AFTER INSERT/DELETE/UPDATE OF title, url` triggers. |
| `archived_tabs` | Archived Today tabs, including their `interaction_state`. Indexed on `(profile_id, archived_at DESC)`. |
| `boosts`, `atc_rules`, `easels` | Created empty and reserved for M6, so M6 needs no migration for its first version. |

- Deleting a profile is a single `DELETE FROM profiles`. Its Spaces, items, history and archive go with it through `ON DELETE CASCADE`.
- External-content FTS rows are removed by the `history_ad` trigger.

### History and frecency
- `Workspace.tabDidFinishNavigation` calls `recordVisit` for main-frame `http`/`https`/`file` loads. It is never called for incognito.
- `tabDidChangeTitle` calls `updateHistoryTitle`, because titles often arrive after `didFinish`.
- Frecency is "visits decayed with a one-week half-life". Storing the raw score would mean re-decaying every row at query time. Instead the row stores a key: `key = log2(score) + t / halfLife`.
  - On a visit at time `t` the update is `key' = log2(2^(key − t/halfLife) + 1) + t/halfLife`. This is `AereStore.frecencyKey(previous:at:)`.
  - Ordering by the key is the same as ordering by the current decayed score, so `ORDER BY frecency DESC` works with a plain index.
- Search: `searchHistory(profileID:text:limit:)` runs `history_fts MATCH ?` joined to `history` and filtered by profile, then `ORDER BY h.frecency DESC LIMIT 8`.
- Typed text is converted by `ftsQuery(for:)`. Only letters and digits survive, and each term becomes a quoted prefix term: `aere fre` becomes `"aere"* "fre"*`. Users can therefore never inject FTS5 syntax such as `NEAR`, `-` or `:`.

---

## 2. Workspace model

- **Ownership.** `Workspace` (`@MainActor`) owns `profiles`, `spaces`, `items: [UUID: SidebarItem]`, `lastSpaceID` and the sweep timers.
  - There is one persistent workspace per app (`AereAppController.workspace`), and one throwaway workspace per incognito window.
  - Every mutation follows the same four steps: update memory, enqueue a store write, then `notify()` the `WorkspaceObserver`s (the `BrowserWindowController`s), which rebuild their `SidebarContent`.
- **Tabs are sidebar items.** A tab id is the `SidebarItem` id. `Workspace.tab(for:)` creates the `BrowserTabHandle` lazily and **unloaded**: it holds the URL, title and saved `interactionState`, but has no `WKWebView`. Only `wake()` (called on selection) or `load(_:)` creates the web view.
- **`TabHost`.** `Workspace` is the `TabHost` for every tab it creates.
  - Popups land after their opener.
  - `window.close()` goes to the window that shows the tab.
  - Title and URL changes update the item and the history.
- **Sections.**
  - **Favorites** belong to a profile (`space_id` NULL). They are shared by every Space of that profile and shown as a 4-column tile grid.
  - **Pinned** belongs to one Space and holds tabs plus nested folders. `pinnedTree(in:)` walks the folders depth-first and skips the children of collapsed folders.
  - **Today** belongs to one Space. New tabs go on top, and a tab opened from another tab goes right after its opener.
- **Close semantics.**
  - Closing a Today tab removes it.
  - Closing a pinned tab or a favorite only **unloads** it: the web view is freed, the saved state is cleared, and it stays in the sidebar and reloads its pinned URL when next selected.
  - Closing a folder deletes it, and its contents move up to the folder's parent.
  - Closing the selected item (`WindowTabs.close`, called by `BrowserWindowController.closeTab`) selects the opener if it is still visible, otherwise the next Today neighbour.
- **Moving between profiles.** A tab moved to a Space of a different profile (`moveToSpace`, or changing a Space's profile) cannot keep its web view, because the data store is different. `rebind` keeps its back/forward list and recreates it under the new profile.
- **Selection.** Each Space persists `selected_item_id`. Switching Space shows that Space's selection, or its first Today item if it is gone (`WindowTabs.switchToSpace`). The app reopens on `last_space_id`.

### Session restore
- On launch every item is restored **unloaded**. The window wakes only the selected tab of the current Space. That one tab gets a `WKWebView`, and `interactionState` restores its back/forward list and its current page.
- Every other tab makes no network request until it is selected. The test checks this with the fixture server's request log.
- The handle keeps the restored title while the URL is unchanged. Without that, the sidebar row would go blank until the page reloaded. See lessons #30.
- `saveSession()` writes the URL, title and `interactionState` of every loaded tab. It runs at quit, when the last persistent window closes (via `hibernateAll()`), and at test teardown.

---

## 3. Profiles and website-data isolation

- **Data stores.** Each persistent profile has a `data_store_id`. `WebKitTabEngine.dataStore(for:)` builds `WKWebsiteDataStore(forIdentifier:)` once per profile and caches it.
  - Every tab of a profile uses the same store, so cookies, `localStorage`, IndexedDB and the HTTP cache are shared within the profile and isolated between profiles. The fixture `/storage-test` route checks both the server-side cookie and `document.cookie`/`localStorage`.
  - The all-zero UUID is refused, because `forIdentifier:` raises an Objective-C exception for it.
- **Private windows (⇧⌘N, or "New Private Window" in the switcher, manager, File menu and Command Bar; called "Incognito" in the code).** Its profile and Space are named "Private"; Paper Plane's button there reads "Open in Private Window".
  - Creates `Workspace.incognito(engine:hibernationThreshold:)`. It has no `AereStore`, one profile marked `isIncognito`, a `.nonPersistent()` data store, no history and no archive.
  - The window id is `aere.incognitoWindow`, so `aere.mainWindow` stays with the persistent window, and its start page has its own text.
  - Closing the window calls `shutdown()`, which drops every tab and releases the store.
- **Create and rename.** Names are trimmed. Names must be unique ignoring case, and "Private" and "Incognito" are reserved (a profile already named "Private" keeps its name). Errors appear inline (`aere.profileManagerError`).
- **Delete** (`Workspace.deleteProfile`). `aere.deleteProfileButton.<name>` asks first (`ItemDeleteConfirm`, `aere.profileDeleteAsk`). The last profile cannot be deleted. Deletion runs in this order:
  1. If every Space belonged to the profile, create a "Home" Space for another profile.
  2. Close every tab of the profile and drop its items.
  3. Remove its Spaces and the profile, then `store.deleteProfile`. The cascade removes the rows, history and archive.
  4. Call `notify()`. Windows move off the deleted Spaces and drop the closed web views.
  5. Call `engine.removeWebsiteData(for:)`. This releases the cached `WKWebsiteDataStore` and calls `WKWebsiteDataStore.remove(forIdentifier:)`.
- **Removal retries.** WebKit refuses with "Data store is in use" while any `WKWebView` or the store object is still alive. Web views are deallocated a moment after `close()`, so removal retries every 0.25 s, up to 20 times, before reporting an error. Lessons #27 and #28 cover the in-use and first-call crash cases.
- **Switching profiles.** The profile selector (`aere.profileSelector`, at the bottom of the sidebar) opens the switcher card. Choosing a profile switches to that profile's first Space, creating a Home Space if it has none.

---

## 4. Spaces and the sidebar

- **Footer.**
  - `aere.spaceButton.<name>` dots: the theme is in `accessibilityHelp`, and the value is "selected".
  - `aere.newSpaceButton` opens the Space editor.
  - Right-click on a dot gives Edit Space…, Change Icon…, Edit Theme Colour…, Share Space…, Rename Space… and Delete Space….
  - New Space, Edit Space and Delete Space are in the Command Bar and the Tools menu too; they act on the Space in front. The last Space stays, and a line says so.
- **Space editor** (`aere.spaceEditorPopover`) is an in-window `OverlayCardView`, not an NSPopover, so the test driver can find it.
  - Name field: `aere.spaceNameInput`.
  - Theme chips: `aere.spaceThemeOption.<raw>`.
  - Profile chips: `aere.spaceProfileOption.<name>`.
  - Buttons: Save, Cancel and (when editing) Delete.
  - A duplicate name is shown in `aere.spaceEditorError`.
  - Switching Space swaps the sidebar contents and retints the window bezel with the Space theme.
- **The keyboard in the sidebar** (2026-12-16, `SidebarKeyboard`): ⌃⌘S (Go to Sidebar; View menu, Command Bar) puts the keyboard on a marked row. Nothing else does, not even Tab: with the Mac's Keyboard navigation on, AppKit would pick it by itself when a window opens. ↑ ↓ walk the Favorites, Pinned, Today and the Space dots, ← → fold and unfold a folder (or go along the tiles and dots), Return renames, ⌫ or ⌘⌫ does what Delete (or Close, for a Today tab) does on right-click, ⌘↓ or Space opens, Esc or ⌃⌘S goes back to the page, note or Sketchbook (with nothing in front, nobody has the keyboard). ⌃⌘S always starts at the selected tab. After ⌫ the mark goes to the next row, never by itself to a Space's dot: when the last row went, nothing is marked until an arrow key is pressed. ⌫ does nothing on a feed's row. A click never brings the keyboard there: the page, note or field has it, so ⌫ while typing can't touch a row.
- **Context menus** are built by `BrowserWindowController.menu(for:)` from `itemMenu(for:)` (`BrowserWindowController+SidebarMenus.swift`), so every one is an `ItemMenu` in the standard order. Every `NSMenuItem` carries an `aere.menu.*` identifier, which lets tests run them (`chooseMenuItem`). By target:
  - **Today tab:** pin, addToFavorites, newFolder (puts the tab in a new pinned folder), copyURL, moveToSpace.<name>, renameTab, archive, close.
  - **Pinned tab:** unpin, addToFavorites, copyURL, moveToFolder.<title> or moveToFolder.top, moveToSpace.<name> (stays pinned), renameTab, close (Unload Tab), deleteTab (to Tabs put away, with Undo).
  - **Favorite:** removeFromFavorites, renameTab (in a small card: a tile shows no name), close, deleteTab.
  - **Folder:** renameFolder (typed over in its row, as a double-click on the name does), newSubfolder, ungroupFolder ("Remove Folder, Keep Tabs"), deleteFolder (deletes the contents too; `docs/features/folder-delete.md`).
  - **Space dot:** editSpace, deleteSpace (asks first unless the Space is empty).
- **Folders.**
  - `aere.newFolderButton` sits in the Pinned header.
  - `aere.folderRow.<name>` toggles expansion. Its value is "expanded" or "collapsed", and the state is persisted in `is_expanded`.
  - Rows are indented by depth.
- **Archive drawer** (`aere.archivedTabsButton` → `aere.archiveDrawer`).
  - It loads asynchronously from the store and lists rows `aere.archivedRow.<i>` (title, host and relative time) with `aere.archivedRestoreButton.<i>`.
  - Restore puts the tab at the top of the current Space's Today and selects it. It keeps its back/forward list if the profile matches.
  - `aere.archiveClearButton` empties the profile's archive.
  - Empty, it says so in one sentence (`aere.archiveEmptyLabel`), wrapped onto as many lines as it needs; the card grows to fit (the math holds at any width; tested at 240 pt) (Polish 2026-12-13, #1925; it was capped at two lines and cut). Opened from + ▸ Archived Tabs or the Command Bar. Test: `SpacesSidebarE2ETests.testEmptyArchivedTabsCardShowsItsWholeSentence` (Light, Dark, narrow).
  - Archived rows expire 30 days after `archived_at` (`ArchivePolicy.retention`, `--archive-retention-seconds=N`): `AereStore.expireArchive(before:)` runs at launch and every 3 hours; archived Easels lose their document and picture folder too (see `docs/features/ui-fixes-easels-sidebar.md`).
- **Not done:** drag-and-drop reordering. `Workspace.move(_:to:parentID:index:in:)` supports any reorder or reparent, but only menu commands call it so far.
- **Playtest fixes (2026-12-12, area A).** Tests: `SpacesSidebarE2ETests+Playtest.swift`.
  - **Delete Space always asks first** (tabs, pinned tabs, folders, notes, Sketchbooks all go for good, and so do its name, colour, blocking settings and link rules): `BrowserWindowController.confirmDeleteSpace` shows `SpaceDeleteCard` (`aere.spaceDeleteCard`, `aere.spaceDeleteConfirm` / `aere.spaceDeleteCancel`) from the dot's `aere.menu.deleteSpace` and the editor's `aere.spaceDeleteButton`. An empty Space asks too (2026-12-16; it was deleted at once before).
  - **⇧⌘T keeps the back / forward list:** `ClosedItem.tab` carries the tab's WebKit interaction state (`history`), read in `closeTab` before the web view goes, and `Workspace.reopenTab(url:at:in:interactionState:)` restores it (loose or back in its Today folder), as Duplicate Tab and the archive do. The list holds committed pages only, so a tab closed while a navigation is pending (or before anything committed) reopens on the address it was going to, loaded plainly without the list. The list only comes back into the profile the tab was closed in, and only the newest 10 closed tabs keep one (`ClosedItemsStack.historyLimit`).
  - **Move to Space keeps a pinned tab pinned:** it lands at the top of the target Space's Pinned, top level (its folder stays behind). A Today tab still goes to the top of Today. Favorites have no Move to Space item (they show in every Space of their profile); one dropped on a Space dot becomes a Today tab there, as before.
  - **A Today folder emptied by a move goes:** Pin, Add to Favorites, Move to Space, Move to Folder and drags (`Workspace.pin` / `addToFavorites` / `move`) prune the Today folder the item left when it is now empty (`pruneTodayFolderIfEmpty`), as close and archive did. Only that folder: an empty folder made on purpose elsewhere stays. ⇧⌘T can still bring a closed tab back into it (`prunedTodayFolders`).
  - **Tab row Copy URL** (`aere.menu.copyURL`, web tabs): the row's tab's page (an unloaded tab's saved address, without waking it), through the same `URLCopier` path, cleaning and toast as ⇧⌘C.
  - **Folder names are cleaned like Space and profile names:** `renameFolder` uses `Workspace.cleanedName` and `maxNameLength` (60). A Live Folder's feed title is cleaned and cut to 60 instead of being refused.
  - **Archive Tab from the row menu** (`BrowserWindowController.archiveTab`) moves the selection as Close Tab does (opener, else Today neighbour) and saves it; it used to fall to the first Today row unsaved.

---

## 5. Hibernation and auto-archive

Both sweeps are repeating `Timer`s on the main run loop in `.common` mode, with 20 % tolerance. They are started by the workspace and stopped by `shutdown()`.

| | Hibernation | Auto-archive |
|---|---|---|
| Threshold flag | `--hibernation-threshold-seconds=N` (default 1800 s) | `--archive-threshold-seconds=N` (default 43 200 s = 12 h) |
| Sweep interval | `min(60, max(0.25, threshold / 4))` | `min(300, max(0.25, threshold / 4))` |
| Applies to | Every loaded tab in any section | Today tabs and (since 2026-12-04, owner's decision) Today Easels. Never pinned, favorites or folders, and never in incognito. |
| Idle clock | `SidebarItem.lastActiveAt`, bumped by `noteActivity` when a tab is selected and again when you leave it (selecting another tab, switching Space, closing the window) | Same |
| Never when | The tab is selected in any window, has a `pendingPrompt`, has camera or microphone capture active, or `requestMediaPlaybackState` is `.playing` | Same as hibernation (it asks `checkCanHibernate` when the tab is loaded) |
| Action | `hibernate()`: save `interactionState`, tear down the `WKWebView` (`stopLoading`, clear delegates, `removeFromSuperview`), set `state.isHibernated`, and save the state to the store | `archive(id)`: write an `archived_tabs` row with the interaction state, close the tab and delete the item |

- **Waking.** Selecting a hibernated tab calls `wake()`. It creates a new web view on the same profile configuration and sets `interactionState`, which restores the back/forward list and current page. `WebViewHostContainerView` watches `isHibernated` and re-hosts the new view.
- A `load(_:)` on a hibernated tab uses `wakeForNavigation()`. That keeps the saved back/forward list underneath the new navigation.
- **Last window closed.** When the last persistent window closes, `hibernateAll()` saves the session and frees every web view. Nothing keeps running unseen while the app stays open with no windows.
- **Sidebar look.** Hibernated rows keep their title and are drawn quieter. They are still pressable, and pressing one wakes it.

---

## 6. Command Bar v2

`CommandBarController` builds rows in two passes.

1. **Synchronous, on every keystroke.** `CommandBarSuggestion.suggestions(for:entries:spaces:history:searchTemplate:)` uses the current history list (empty at first). It produces rows in this order:
   1. address (if the text resolves to a URL);
   2. search;
   3. up to 3 open-tab matches (Today);
   4. up to 3 pinned or favorite matches;
   5. up to 2 Space matches;
   6. then history.

   The total is capped at `maxRows = 9`. Matching requires every whitespace-separated word to appear in title + URL, ignoring case. History rows whose URL is already offered as a tab, pinned item or favorite are skipped. URLs are compared without the fragment or trailing slash, ignoring case.

   With empty text the bar lists up to 6 open tabs.
2. **Asynchronous history.**
   - Each text change bumps `generation`, cancels the previous `historyTask`, and starts a task that calls `historyProvider`. That provider is `AereStore.searchHistory` for the Space's profile, ordered by frecency.
   - When the answer arrives it is used only if `ticket == generation`; otherwise `discardedHistoryResults` is incremented and it is dropped.
   - The rows are rebuilt with `render(_:keepingSelection: true)`, so history merging in does not move the user's highlighted row. A new keystroke resets the selection to row 0.
   - `historyDelayForTesting` lets a test hold the answer back, to prove stale answers are dropped.
- **Actions.**
  - `.open(url)` opens a new tab (or navigates the current one for ⌘L).
  - `.switchTab(id)` selects the item and wakes it if it is unloaded. Entries come only from the current Space: its Today tabs, every pinned tab (including those inside collapsed folders) and the profile's favorites. Other Spaces appear only as Space rows, and the current Space is left out of those.
  - `.switchSpace(id)` switches Space.
- **Incognito.** The bar has no history provider, so incognito windows only show address, search, tab and Space rows.

---

## 7. Launch flags (new in M4)

| Flag | Effect |
|---|---|
| `--hibernation-threshold-seconds=N` | Idle seconds before a background tab is hibernated. A missing value, non-positive N, or non-finite N falls back to the default (1800). |
| `--archive-threshold-seconds=N` | Idle seconds before a Today tab is archived (default 43 200). |
| `--ui-testing-storage-id=<uuid>` | (M1) Reuses `/tmp/aere-uitest-<uuid>/`, so `relaunchSession(storageID:)` reopens the same `aere.sqlite`. |

---

## 8. E2E tests

All tests run in the app-hosted `Aere BrowserE2ETests` target against `LocalHTTPFixtureServer`. New fixture routes:
- `/storage-test?set=<name>` sets a cookie and `localStorage`, and reports them in `#server-cookie`, `#doc-cookie` and `#local-storage`.
- `/media` is a page with an `<audio id=player>` element.
- `/media/tone.wav` is a generated 2 s WAV.

| Test | Proves |
|---|---|
| `FoundationSmoke.testEphemeralTestStorageIsolationAndSimulatedRelaunch` | Store diagnostics: WAL, `user_version` 1, foreign keys on, and the core tables plus `history_fts` present. A tab (same id and title), a "Work" Space and history survive a relaunch with the same storage id. A fresh id starts empty: only Home and Personal exist, with no history. |
| `ProfilesSmoke.testProfilesIsolateCookiesAndLocalStorage` | Two profiles see only their own cookie and `localStorage` on the same origin. Each Space uses its profile's store. |
| `ProfilesSmoke.testProfilesManagerCreatesRenamesAndDeletesProfileWithItsWebsiteData` | The switcher lists profiles, and the manager replaces it. The manager rejects a duplicate name (ignoring case), creates and renames a profile, and hides Delete for the last profile. Switching to a profile with no Space creates one. Delete asks first, and Cancel deletes nothing. Deleting a profile removes its Spaces, unloads its tabs and removes its `WebsiteDataStore/<id>` directory from disk. |
| `ProfilesSmoke.testIncognitoWindowUsesThrowawayStoreAndRecordsNothing` | ⇧⌘N opens a second window with a non-persistent store; `aere.mainWindow` stays on the normal window. Incognito doesn't see Personal's cookie and Personal doesn't see incognito's. No history is recorded. Closing the window unloads its tabs and none of them reach the persistent sidebar. |
| `SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel` | The editor suggests a free name, creates a Space with a theme, and rejects a duplicate name. Switching Space swaps the Today list and the bezel colour, and the new Space opens on the start page. Edit (rename and retheme) through the dot's context menu doesn't switch Space. |
| `SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus` | Pin and unpin, favorites (grid tiles), nested folders (new, subfolder, rename, collapse, delete), move to folder and move to Space all work through `aere.menu.*`. The tree survives a relaunch. |
| `SpacesSidebarSmoke.testSessionRestoreLoadsLazilyAndKeepsBackForwardHistory` | After a relaunch the tab order and selection are kept and only the selected tab loads. A background tab keeps its title and URL, and the fixture request log shows no request for it until it is pressed. It then comes back with its back/forward list. |
| `HibernationArchiveSmoke.testIdleBackgroundTabHibernatesAndRehydratesWithBackForward` | With a threshold of 1 s, a background tab drops its web view but keeps its title, makes no requests while asleep, and wakes on press with working back/forward. |
| `HibernationArchiveSmoke.testPlayingMediaKeepsATabAwake` | A tab playing audio is not hibernated, and it hibernates after it is paused. It skips itself if WebKit can't play under the host; it played in every run so far. |
| `HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem` | With a threshold of 2 s, a stale Today tab is archived. Pinned and selected tabs are not. The drawer lists it, Restore brings it back selected with its page, and Clear empties the archive. |
| `CommandBarV2Smoke.testHistoryRankedByFrecencyWithPinnedSpaceAndTabRows` | The row order is search, tab, pinned, space, then history (3 visits before 1). Return on a Space row switches Space, on a pinned row wakes the pinned tab, and on a history row opens a tab. |
| `CommandBarV2Smoke.testSlowHistoryAnswersForOldTextAreDiscarded` | With history delayed 0.4 s, synchronous rows follow each keystroke immediately. The answer for "quo" is dropped and only "Quoll Facts" is shown for "quoll". |

Snapshots are written to `/tmp/aere-e2e-snapshots/m4-*.png`:
- `sidebar-sections`, `sidebar-restored`, `space-editor`, `space-research`
- `profile-switcher`, `profiles-manager`, `profiles-home`, `incognito-window`
- `archive-drawer`, `command-bar-v2`

### Test-host cleanup
- `WKWebsiteDataStore(forIdentifier:)` writes under `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/<id>` even under `--ui-testing`. That path is outside `/tmp`.
- Session teardown therefore runs `workspace.shutdown()` and `store.close()`, then removes every data store **this process instantiated** (`WebKitTabEngine.instantiatedDataStoreIDs`). It spins the run loop for up to 5 s per store.
- Stores that are still "in use" are kept in `pendingTestDataStoreRemovals`. `AereE2ETestCase.tearDown()` (the class-level teardown) retries them for 5 s.
- After a passing full run the directory is empty. A test that **fails mid-way** can still leave a store behind (see Known issues).

---

## 9. Known issues and deferred work

- ~~**Drag-and-drop reordering** is not implemented.~~ **Resolved in M9** (`docs/features/deferred-features.md` §2).
- ~~**Multi-window session restore.** One window is restored, on `last_space_id`.~~ **Resolved in M9:** every window is restored (schema v8 `windows`; `docs/features/deferred-features.md` §4).
- ~~**Favicons.** Favicon fetching and caching is not built.~~ **Resolved in M9** (`docs/features/deferred-features.md` §3). The letter glyph remains the fallback.
- **History management UI** (clear history, per-site delete) is not built. `ON DELETE CASCADE` only covers deleting a whole profile.
- **Leaked test data stores.** If a test fails or crashes before teardown, a `WebsiteDataStore/<uuid>` directory and `/tmp/aere-uitest-*` can remain. They are harmless but should be deleted by hand.
- **Hibernation timing** uses wall-clock `Date()`. A sleeping Mac wakes with every background tab past the threshold, so they hibernate on the first sweep. This is intended.
