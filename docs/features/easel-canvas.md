# Easel canvas: continuous, scrollable, zoomable (stream B)

Branch `easel-canvas`, base `2320a06`. No schema change: everything new lives in the Easel document JSON.

## What changed

| File | Change |
|---|---|
| `Persistence/StoreRecords.swift` | `EaselDocument.view: ViewState?` (x, y, width, height, scrollX, scrollY, zoom?), `sameContent(as:)`, `bounds(ofPoints:)`. |
| `Features/Easels/EaselViews.swift` | Rewritten around a virtual viewport (below). New `EaselScrollIndicator`, `EaselTextField`, zoom label, auto-scroll. |
| `Features/Easels/EaselMenu.swift` (new) | `PageMenuModel` (menu items disabled on an Easel) and `BrowserWindowController.updatePageMenu()`. |
| `Features/Workspace/ClosedItems.swift` (new) | `ClosedItem` / `ClosedItemsStack`. |
| `BrowserShell/BrowserWindowController.swift` | `closedItems`, `reopenClosedTab()` over the stack, page-shortcut ignore rule, zoom routing, view-state flush on close. |
| `BrowserShell/BrowserWindow.swift` | `actsOnSelectedPage` (zoom keys removed); scroll / pinch over an Easel card go to the canvas even with a field editor under the pointer. |
| `Features/Shortcuts/ShortcutBindings.swift`, `Features/CommandBar/CommandBarController.swift`, `Aere_BrowserApp.swift` | "Reopen Closed Tab" is now "Reopen Closed Item" (id `reopenClosedTab` unchanged); `AppCommand.selectedPageCommands`; disabled page menu items. |
| `Design/AereMotion.swift` | `Timing.easelZoom` = 0.12 s (in `Timing.all`). |

## Model

- `EaselBoardView` is only viewport sized. `EaselCanvasView` owns `scroll` (canvas point at the board's top-left) and `zoom`. Coordinates are canvas points, negatives allowed, so growth in any direction moves nothing on screen.
- Card frame is in board points, card bounds in canvas points: text, the field editor and ink scale and stay sharp. Card views are built lazily (below). Below zoom 0.3 notes and clips are plain boxes drawn by the board itself, with no view.
- Extent = first screen (0,0,viewport) union content (plus a live drag / ink rect), outset by half the visible size. It never shrinks below content and visible rect. If the view is larger than the extent the content is centred. `desiredScroll` survives a briefly smaller viewport during layout.
- Ink is vector, cached per stroke with zoom-level thinning, culled by cached bounds, minimum line width 1/zoom. No canvas-sized bitmap.
- Auto-scroll: a `CADisplayLink` exists only while a move / resize / ink drag is held within 32 pt of an edge (max 900 pt/s). Test hook `holdsAutoScrollClock` + `autoScrollTick(dt:)`.
- Zoom: steps 10, 25, 33, 50, 67, 75, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400 %. Pinch and keys keep the canvas point under the pointer (keys: the centre). Key steps animate with `Timing.easelZoom`; instant under Reduce Motion, hidden windows and tests unless `AereMotion.durationOverride` / `holdsClock` is set (`advanceZoomAnimation(toFraction:)`).
- Saved state `EaselDocument.view` is nil while scroll is 0, zoom 1 and the content fits the first screen, so old documents decode and re-save unchanged. Saved debounced 0.4 s and flushed when the canvas leaves the window, on `windowWillClose` and on closing an Easel tab. Undo history stores content only (`view = nil`); undo keeps the current view; `commit` / `adopt` compare with `sameContent(as:)`, so scrolling alone never creates an undo step. There is no redo in Easels.
- Ids: `aere.easelZoomLabel` (value = percent), `aere.easelScrollIndicator.horizontal|vertical` (hidden when everything fits, click-through, Scribble swatches).

## Shortcut rules

- ⌘W closes the selected tab or Easel. ⌘T opens a new tab only. ⇧⌘T reopens the most recently closed item of any kind, in close order (rebindable, id `reopenClosedTab`).
- "Reopen Closed Easel" was dropped: no BrowserShortcut, AppCommand or menu item. ⇧⌘T covers it and an unbound extra was not worth the surface.
- Zoom: ⌘+ / ⌘− / ⌘0 zoom the Easel while one is shown (and no Peek), page zoom otherwise (still rebindable).
- Page-only shortcuts are ignored quietly on an Easel (`ignoredPageRequests` counts them, no beep); the menu items are disabled and the matching AppCommands are not offered and do nothing.

Audit (Easel selected): Back ⌘[, Forward ⌘], Reload ⌘R, Stop ⌘., Copy URL ⇧⌘C, Print ⌘P, Save Page As ⇧⌘S, Reader ⇧⌘R, Web Inspector ⌥⌘I, Find ⌘F, Find Next ⌘G, Find Previous ⇧⌘G, Add / Remove Split Pane ⌃⇧= / ⌃⇧-: all ignored. ⌘+ ⌘− ⌘0: rerouted to the Easel. AppCommands not offered and quiet: Clip to Easel, Boost This Site, Print Page, Export PDF, Save Page As, Translate Page, Copy URL, Back to Pinned URL, Mute Tab, Split Side by Side / Stacked / Grid. With a Peek open the page rules apply to the Peek.

## ClosedItemsStack API (for Notes)

`ClosedItem`: `.tab(url:)`, `.archivedEasel(id:)`, `.pinnedEasel(id:)`. `ClosedItemsStack` (per window, memory only, limit 50): `push`, `pop`, `removeAll(where:)`, `tabURLs`, `isEmpty`, `count`, `items`, `limit`. `BrowserWindowController`: `closedItems`, `reopenClosedTab()` (pops synchronously, chains async work so quick repeats keep order, a stale entry is skipped and the next tried), `waitForReopens()` (test hook), `recentlyClosedURLs` (computed, tabs only). To add Notes: add a `case note(id: UUID)` to `ClosedItem`, push it where a note is closed, handle it in `BrowserWindowController.reopen(_:)`. Incognito pushes nothing for Easels.

## Performance (`EaselCanvasPerformanceE2ETests`)

### Lazy cards and incremental commits (performance round)

Problem found by QA: every commit rebuilt a view for every card, 5,000 items (2,500 notes + 2,500 strokes) cost load 505 ms, a frame at 10 % 99 ms, one card move 702 ms, +172 MB, 1,617 card views attached.

- The document is the model. `EaselCanvasView` keeps `textIndex` / `clipIndex` (id -> position) and `textRects` / `clipRects` (canvas rectangles), rebuilt only when elements are added, removed or reordered and patched per changed element otherwise. Visibility, hit tests, the extent (`contentBounds`) and the plain-box drawing read these, not views.
- `documentChanged(from:)` (commit, undo, adopt) diffs old and new lists by id (`delta`: same array storage costs nothing, same ids in the same places costs one pass, anything else one dictionary pass) and refreshes only the views of elements that changed (`configure`), recycles views of removed ones, and renumbers accessibility ids (`aere.easelTextCard.<index>` follows the position in the document) only after an add / delete / undo.
- `layoutCards()` builds a view only for an element intersecting the visible rect plus 10 % of the viewport on each side (min 16 pt), recycles views that left it into a pool (48 per kind; `EaselTextCardView.configure` / `EaselClipCardView.configure` re-point a pooled view) and keeps those being edited, dragged or pressed. A card nobody sees has no view and so is not in the accessibility tree (`board.cards` lists existing views only; `canvas.cardViews[id]`; `canvas.modelFrame(of:)` answers for any element). Before the first layout up to 64 items attach all (so small Easels are found at once), a big one attaches the first 1,600 x 1,200 points.
- Below zoom 0.3 (`detailZoom`) no view exists for a plain box. `EaselBoardView.drawPlainBoxes` draws the visible ones (visible rect only, one fill and one stroke for all of them, the selected one in the accent colour). A press on a box (`canvas.elementID(atCanvas:)`) builds a view for that card, pins it (`pinnedCardID`) and forwards mouse down / drag / up to it (select, drag, click to edit, #545 holds); at the release the pin goes and the view is recycled unless the note is being edited. Adding a note at a low zoom builds its view and starts editing.
- Ink: strokes keep per-stroke cached boxes (`strokeBounds`) and cached prepared paths; the board draws only strokes whose box meets the dirty rect, in batches of 96 paths per `strokePath`. Zoomed out (level >= 1) a stroke is a polyline of points thinned to about 1.5 px instead of a Bezier curve (the curve stroke was the cost: 260 ms for 1,500 strokes in one call, now about 20 ms).
- `ScribbleTexture.checker` memoizes its last answers (the string key, with a colour conversion, was built on every card draw).

Before / after, 5,000 items (2,500 notes + 2,500 strokes in 13,000 x 7,000 pt), this Mac, Debug host:

| | before (QA run) | after |
|---|---|---|
| load (select the Easel, layout, first draw) | 505 ms | 22 ms (24 card views) |
| single card move, commit | 702 ms | 0.14 ms at 100 / 400 %, 1.9 ms at 10 % (the extent / box refresh) |
| add a note / delete one | not measured | 18 ms (field editor) / 4.8 ms |
| full redraw of the viewport at 10 % (`cacheDisplay`) | 99 ms (1,617 views) | median 5-7 ms, p95 18-35 ms, 0 views |
| full redraw at 100 % / 400 % | not measured | median 17.5 ms (23 views, each redrawn) / 7.8 ms (4 views) |
| frame as a layer-backed window pays it (board `draw` + placing cards) | not measured | 10 %: median 6-8 ms, p95 18-33 ms; 100 %: 3.1 ms; 400 %: 2.2 ms |
| footprint growth over the whole run | +172 MB | +62 MB (includes ink path caches and the bitmaps of the test) |
| card views at 10 % | 1,617 | 0 |

Undo of a change in a 600-item Easel (`testUndoOfOneChangeInALargeEaselTouchesOnlyThatCard`): 1.2 / 1.0 ms. Documents over the 512 KB undo bound (a 5,000-item one is about 700 KB) keep no history, as before.

Budgets asserted (5,000 items): load < 300 ms; open delta < 80 MB; growth < 80 MB; card move median < 16 ms at 10 / 100 / 400 %; add < 33.4 ms, delete < 16.7 ms; frame (board draw) median < 16.7 ms and p95 < 40 ms at every zoom; full `cacheDisplay` redraw (an upper bound: card views are layer-backed in the window, so a scroll step moves them and redraws only the board; the test host draws them all) median < 33.4 ms and p95 < 60 ms. The 10 % p95 is the first frames with every ink stroke and note visible at once.

### 20,000 x 20,000 Easel, 520 items

| | |
|---|---|
| open | extent 20688 x 20690, board 830 x 658, footprint delta +2.3 MB (was +15.1 MB) |
| zoom 10 % | 0 card views, scroll step median 3.4 ms, p95 10.8 ms (was 41 cards, 4.76 / 19.58 ms) |
| zoom 100 % | 2 cards, median 2.0 ms, p95 5.3 ms |
| zoom 400 % | 0 cards, median 1.8 ms, p95 2.0 ms |

Each step is a full `cacheDisplay` of the board, an upper bound of a screen frame. Budget asserted: open delta < 80 MB, median < 16.7 ms (one 60 Hz frame), p95 < 40 ms, footprint growth < 120 MB. Justification: one 20,000 x 20,000 bitmap would be 1.6 GB; a frame must fit 16.7 ms at the median. Sharpness: at 400 % the backing scale is 2.0, 18 solid / 2 soft pixels on a stroke edge; at 100 % 0 soft.

## Tests

`EaselCanvasSmokeE2ETests` (15), `EaselShortcutRulesE2ETests` (5), `EaselCanvasPerformanceE2ETests` (3: 520 items, 5,000 items, undo in a large Easel), `EaselLazyCardsE2ETests` (3). Edited: `AdversarialEaselCanvasQAE2ETests` (the 5,000-item test and #545 test use the new model: boxes have no view, a click gives one). Edited: `ShortcutsAuditE2ETests` (title), `ArchiveRetentionSmokeE2ETests` (⇧⌘T now reopens Easels too).

## Not verified

Real trackpad momentum and real pinch delivery (momentum events are fed to the view directly, pinch centring through `pinch(magnification:atWindow:)`), real on-screen animation feel at 60 / 120 Hz, a Release build, Notes (not built).

## Decisions for the owner

Whether Easels need redo; whether a note case should share the stack limit of 50.

## QA findings

Class `AdversarialEaselCanvasQAE2ETests` (25 tests), lessons #544-#548.

| Bug | Fix | Test |
|---|---|---|
| A drag / resize / stroke interrupted by a tab switch or window close left the card at the dragged place on the canvas (document unchanged) and a phantom live rectangle in the extent (#544) | `cancelGesture()`, `cancelInk()` | testATabSwitchInTheMiddleOfADrag... |
| Zooming below 30 % ended a note's edit; a note could not be edited below 30 % (#545) | edited field stays visible, click on a plain box starts editing | testPinchWhileATextCardIsBeingEdited..., testAPlainClickOnATextCard... |
| Page menu items stayed disabled with a Peek open over an Easel (#546) | `updatePageMenu()` on Peek open / expand / dismiss | testZoomKeysFollowACustomBinding... |
| Coordinates at the limits of Double made the view state infinite, unsaveable (#547) | `currentViewState()` nil when not finite | testHostileDocumentsNeverBreakTheCanvas |

Attacked and held: 12 hostile / old documents (zoom outside 10-400 %, huge or negative view blocks, content at +-1e7 / 1e300, card sizes 1e12, odd stroke arrays), a document at +-10 million points through the real store and a relaunch, twelve left/up drags (positions on the 0.1 grid, anchors never move, extent never shrinks under the card), delete everything and undo, drag released far outside the window, Esc in the middle of a drag (Esc does not cancel a drag; the drag ends at its mouse-up), rapid zoom keys during the animation (steps are taken from the target; nothing runs afterwards; leaving the window ends the animation), custom zoom binding, zoom keys with a Peek over an Easel, ink at 400 % (stored in canvas points, unchanged by zoom), 8 left/up moves undone one by one and 3 more undone after a relaunch, sidebar collapse (animated, stepped) and window resize while scrolled to the far end at 200 % (the view comes back exactly: `desiredScroll`), two windows on one Easel (own scroll and zoom, content shared, no stale overwrite), Easels cannot join a Split View, 5,000 items, closed-items stack (stale archived Easel after clearing the archive, limit 50, ten quick reopens in order without duplicates, incognito, two windows, other profile, deleted Space, Peek over an Easel for ⌘W), page-only actions on an Easel (offered commands, row menu, enabled menu items).

Behaviour to know (not bugs, listed for the owner):
- Two windows on one Easel: content is shared; each keeps its own scroll and zoom; the saved view is that of the window that saved last (a relaunch shows that one).
- An Easel archived under one profile is not restored by ⇧⌘T while another profile's Space is current: the entry is consumed (skipped) and the next older entry reopens; the Easel stays in its archive drawer. Same for a pinned Easel closed in a Space that is deleted.
- Incognito has no Easels (New Easel beeps), so nothing is ever pushed there.
- A coordinate at +-1.7e308 gives an infinite extent; the canvas stays usable and saves no view.
- Esc does not cancel a drag.
- Cost of many items: was a full rebuild of every card view per commit; fixed in the performance round (above, #549).

Not verified: real trackpad momentum / pinch delivery, on-screen animation feel, Release build, archive expiry by the retention clock (same path as clearing the archive: the stored Easel is gone, the stack entry is skipped).


## Pageless clips (play-test 2026-12-13)

A capture of the window (sidebar included) added to a Sketchbook has no page behind it and is stored with the address `about:blank`. Its card shows no address line or tooltip, and clicking it opens nothing (it used to open or focus a blank tab). Test: `EaselsE2ETests.testAPagelessCaptureClipOpensNoBlankTab`.
