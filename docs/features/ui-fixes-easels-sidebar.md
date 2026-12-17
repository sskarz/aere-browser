# UI fixes: Easels in the sidebar

The owner's report: the New Easel glyph sat on the Pinned header and put the Easel in Pinned (unclear if intended), Easel rows had no × (a pinned site has one), and the glyph wasn't optional. Decisions made by the overseer, all implemented here.

## Behaviour

| | Site (tab) | Easel |
|---|---|---|
| New | Today, top, selected (⌘T) | Today, top, selected: glyph beside the Today header (`aere.newEaselButton`), Command Bar "New Easel" |
| Pin / Unpin | Context menu `aere.menu.pin` / `aere.menu.unpin`, drag between sections | The same ids and drag rules (never Favorites, never another Space) |
| × shown | on hover or while selected | on hover or while selected (`aere.easelCloseButton.<id>`, same glyph and size) |
| × / ⌘W / middle click in Pinned | unloads the page; the row stays pinned | closes the canvas in this window (frees it) and deselects; the row stays pinned and its document is untouched |
| × / ⌘W / middle click in Today | closes the tab (removed; ⇧⌘T reopens) | archives the Easel: its drawing is never lost; the archive drawer (`aere.archivedTabsButton`) lists it as "Easel" and Restore brings it back to the top of Today with the same document, pictures and undo history |
| Auto-archive after idle | Today tabs | done (owner's decision, 2026-12-04): a Today Easel not looked at for 12 h is archived by the same sweep; Restore brings the drawing back; it then expires with the archive after 30 days |
| Archive expiry | 30 days after archiving | 30 days after archiving (document and picture folder deleted) |

Existing pinned Easels stay pinned (no migration of placement). "Delete Easel" in the context menu is still the only way to destroy an Easel; "Clear" in the archive drawer also ends archived Easels (their documents and pictures go).

## Archive retention (30 days)

Archived tabs and Easels stay restorable from the drawer, then expire so they don't take disk or memory.

- **Rule.** `ArchivePolicy.retention` = 30 days after `archived_at`, for both kinds. `--archive-retention-seconds=N` overrides it (tests; `AereLaunchOptions.archiveRetention` -> `Workspace.archiveRetention`).
- **When it runs.** `Workspace.expireArchive()` at launch (from `startSweeps`, after the store opens) and then on a slow timer every 3 hours (`ArchivePolicy.sweepInterval`; with a short test retention, retention / 4, minimum 0.25 s). One timer fire is one indexed SQL pass; no per-item timers, no work on the main actor beyond removing picture folders.
- **What it deletes.** `AereStore.expireArchive(before:)`, one transaction on the store queue: the `easels` documents of `kind = 'easel'` archive rows older than the cutoff, then every archive row older than the cutoff. Returned (profile, easel) pairs let the main actor call `EaselImageStore.removeEasel`, the same call "Clear" uses. Easels in the sidebar (Today or Pinned) have no archive row and are never touched. Incognito has no store, so nothing runs there.
- **Drawer.** Within the last 3 days the detail line adds "expires in 2 days" / "expires in 1 day" / "expires today" / "expires soon" (`ArchiveDrawerCard.expiryNote`, `aere.archivedDetail.<i>`, same small secondary label).
- **⇧⌘T** reopens website tabs only: `recentlyClosedURLs` is filled only for `kind == .tab`; an Easel is never in it (tested).
- Tests: `ArchiveRetentionSmokeE2ETests` (4). Its `draw(in:)` lays the window out before computing stroke points (a new Easel's board is 0 × 0 until then; lesson #459), which fixed a failure that only showed after some classes ran first.

## Settings

Settings ▸ General: "Show New Easel button in the sidebar" (`aere.settings.showEaselButtonToggle`, key `aere.sidebar.showEaselButton`, default on). Applied live to every window; off hides the glyph and the Today header takes its room. New Easel remains in the Command Bar.

## Code

- `Workspace.newEasel` → `placeToday`; `pin`/`unpin`/`move`/`resolveDrop` accept Easels; `closeItem`: Today Easel → `archive`, Pinned Easel → notify only; `archive` / `restoreArchived` / `ItemDeletions.begin(_:kind:profileID:in:)` handle `kind == "easel"`.
- `AereStore` schema v16 `archived_tabs.kind`; `storedEasel(id)`; deleting an archived Easel (`deleteArchivedItems`) also deletes its `easels` row. `ArchivedTabRecord.kind`.
- `SidebarContent.today: [PinnedRow]`, `SidebarView.todayRows`, `EaselRowView` (`onClose`, `closeButton`, hover wash, `configure(isPinned:)`), `BrowserWindowController.closeTab` (tabs and Easels), easel context menu (Pin/Unpin, Archive, Close/Unload, Delete).
- `AereSettings.showsEaselButton`, `AereSettingsPaneView.showEaselButtonToggle`.

## Tests

`EaselSidebarSmokeE2ETests` (7): button beside Today and Command Bar create in Today; pin/unpin menu and drag rules; × archives a Today Easel and restore (same session and after a relaunch) keeps the drawn strokes, Clear ends it; × on a pinned site and a pinned Easel behave the same; ⌘W in both sections; the Settings switch hides the glyph in two windows, keeps the header gap-free, survives a relaunch and the Command Bar still creates Easels; hover / selected × on Easel rows (screenshots).
Updated: `EaselsSmokeE2ETests` (new Easel is a Today item), `SidebarDragDropSmokeE2ETests` (an Easel may be dropped in Today, not in Favorites).

## Untested / open

- A real mouse hover (tracking areas) isn't exercised: the tests send `mouseEntered` directly.
- Restoring an archived Easel into another profile's Space is refused (pictures are per profile); the drawer only lists the current profile's archive, so it can't happen from the UI.
- Auto-archive of idle Today Easels is tested by calling the sweep with a shifted clock (`EaselSidebarSmokeE2ETests.testIdleTodayEaselIsAutoArchivedLikeATabAndRestoresItsDrawing`), not by waiting 12 h.
- Flaky (seen 2 of 5 runs of the Easel/archive classes on 2026-12-04): `ArchiveRetentionSmokeE2ETests.draw` sometimes records no stroke when that class runs first in a run; the class passes alone and on reruns. Not investigated yet.
