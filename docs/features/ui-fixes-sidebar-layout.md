# UI fixes: Arc-style collapsed sidebar and a resizable sidebar width

Two layout features from the owner's list:

1. **Collapsing the sidebar is Arc's.** No strip across the top: the page card fills the window inside a thin even edge, the edge drags the window, and the sidebar (with the traffic lights, toggle and back / forward / reload) floats back in at the window's edge.
2. **The sidebar's width is resizable, copying Zen.** A handle on the sidebar's inner edge, a minimum and a maximum, fold-away below a threshold, double click to reset, one saved width every window follows.

No schema change. The width is an `AereSettings` key (`aere.layout.sidebarWidth`).

New files:
- `Aere Browser/Features/Sidebar/SidebarResize.swift` (`SidebarWidth`, the settings key, `SidebarResizeHandle`)
- `Aere Browser/BrowserShell/WindowEdgeDrag.swift` (edge drag, double-click action, live width helpers)
- `Aere BrowserE2ETests/Smoke/SidebarResizeCollapseSmokeE2ETests.swift` (7 tests)

Changed: `BrowserRootView.swift` (layout, floating state, handle, edge mouse events), `CompactMode.swift` renamed `FloatingSidebar.swift` (`FloatingSidebarController`, follows `floatsSidebar`), `SidebarView.swift` (`SidebarView.width` became `defaultWidth`; header buttons tighten below 200 pt; Space dots may shrink to 10 pt), `SidebarLayoutCommands.swift` (applies the width setting), `SpaceSwipe.swift`, `BrowserWindowController.swift` (`anchor(for:)`).

## 1. The collapsed sidebar

### What it was

`setSidebarCollapsed` hid the sidebar and put the header (traffic lights, toggle, back / forward / reload) in a 30 pt strip above a shorter page card: about 45 pt of strip. Compact mode (M13a) was a separate path that already hid the header and floated the sidebar in at the edge.

### What it is now

**Compact mode is gone** (owner's decision, follow-up). Removed: the `aere.layout.compactMode` setting and `AereSettings.compactMode` / `setCompactMode`, the Settings switch, the View ▸ Compact Mode item, the `AppCommand.compactMode` Command Bar entry, `BrowserRootView.setCompactMode` / `isCompact`, the held-reveal ⌘S branch (`toggleFromKeyboard`), and the `compact` layout labels. Collapsed is the one floating layout; `BrowserRootView.floatsSidebar` is just `isSidebarCollapsed`. The machinery was kept and renamed: `CompactModeController` is `FloatingSidebarController` (`FloatingSidebar.swift`).

**Migration.** `AereSettings.init` reads the old key into `legacyCompactModeWasOn` and removes it at once. `applyLayoutSettings` collapses a window when that flag is set, so a user who had compact mode on gets windows that open collapsed, once per launch; afterwards the key is gone and collapsing is per window (and saved with the window, as before).

`applyFloatingState()` does what `setCompactMode` used to: the sidebar becomes `isFloating` (rounded ink outline, checker shadow `aere.compactSidebarShadow`), moves above the page card, and the header travels with it. Reveal: 8 pt edge strip, 0.35 s delayed hide, holds for a press, a drag, a resize and for overlay cards opened from it.

- **Outer edge = Zen's gap, 8 pt.** `BrowserRootView.outerEdge = 8`. Zen's `zen.theme.content-element-separation` (default 8, `prefs/zen/theme.yaml`, used as the gap between the window edge / sidebar and the content card in `src/zen/common/styles/zen-browser-ui.css`; read only from https://github.com/zen-browser/desktop). It replaces the earlier 12 pt (bezel + 4). The card is inset 8 pt on all four sides when collapsed; its 4 pt checker shadow is drawn inside the container, which is `shadowOffset` bigger at right and bottom, so the shadow stays inside the window and ends at the edge (card at left / top 8, shadow ends 8 from right / bottom minus nothing: container = window minus `outerEdge` on each side plus the offset).
- **Docked gaps match.** The docked page card is inset 8 pt at top, right and bottom as well (before: the bezel). The gap beside the sidebar is the sidebar's own edge.
- **Edge drag area.** `FloatingSidebarController.edgeWidth = outerEdge`, so the reveal strip is exactly as wide as the gap, and `BrowserRootView.hitTest` returns the root for the container's shadow strip while collapsed: pressing anywhere in the 8 pt gap (shadow included) drags the window.
- **Hidden while collapsed:** sidebar, header (traffic lights, toggle, back / forward / reload), the resize handle.
- **Revealed:** the pointer reaching the sidebar's window edge slides in the floating sidebar at `compactSidebarFrame` (same width as the docked one), with the header. The page does not reflow. Leaving hides it after 0.35 s. The toggle button in the revealed header docks it again.
- **Keyboard.** ⌘S / Toggle Sidebar collapses and expands (`BrowserWindowController.toggleSidebar`). A collapsed sidebar slides in first when a command needs it.
- **Layout label** (`aere.rootContent` value): `left` / `left collapsed` / `left collapsed revealed`, `right …` mirrored.
- **Saved.** `WindowRecord.isSidebarCollapsed` is unchanged; a restored collapsed window starts floating.

### Narrow windows

`SidebarWidth.clamp` limits the sidebar to `windowWidth - chrome - minimumPageWidth` (300). When even the 196 pt minimum does not leave the page its room (a window narrower than the real 560 pt `minSize`, only reachable programmatically), the sidebar gives way down to nothing instead of keeping its minimum, so the card keeps a usable width and Split View's divider and fraction invariants (`SplitContainerView`) hold. Fixes `AdversarialM15aE2ETests.testDividersAndFractionsAtTheExtremesInATinyWindow`. The saved width is never overwritten.

### The outer edge holds the window

`BrowserRootView.mouseDownCanMoveWindow` is false while the sidebar floats, so the root gets the press:
- **Drag** → `window.performDrag(with:)` (macOS tiling and snapping work).
- **Double click** → `TitleBarDoubleClickAction.current()`: `AppleActionOnDoubleClick` = "Maximize" / "Fill" → `window.zoom`, "Minimize" → `miniaturize`, "None" → nothing; absent falls back to the older `AppleMiniaturizeOnDoubleClick`.
- `acceptsFirstMouse` is true, so the first press works while Aere is in the background (lesson #390).
- The very edge of the window is the system's resize border and never reaches the view, so resizing still works.
- Docked, nothing changed: the whole background moves the window through `mouseDownCanMoveWindow`.

Under the XCTest host `performDrag` (a modal tracking loop) is replaced by tracking the drag from the events' window coordinates, and the double-click action goes through `edgeDrag.perform` so a test records it instead of minimizing the window (lesson #391).

## 2. The resizable sidebar

### Zen's rules (read from https://github.com/zen-browser/desktop, `main`, read only, not built or run)

| Rule | Zen | Where |
|---|---|---|
| Default width | 230 px on macOS (186 elsewhere) | `src/zen/common/sys/ZenCustomizableUI.sys.mjs`, `kDefaultSidebarWidth` in `#addSidebarButtons` |
| Minimum | 169 px on macOS (a computed value elsewhere, from the window buttons), set as `--zen-toolbox-min-width` | `src/zen/common/modules/ZenVerticalTabsManager.mjs`, `getSidebarMinWidth`, `_updateMaxWidth` |
| Maximum | pref `zen.view.sidebar-expanded.max-width`, default 500, as the toolbox's `max-width` (not applied in compact mode) | `prefs/zen/view.yaml`, `ZenVerticalTabsManager.mjs` `_updateMaxWidth` |
| The handle | `#zen-sidebar-splitter`, a transparent strip on the sidebar's inner edge (`--zen-toolbox-padding` wide), `cursor: ew-resize`, an accent-coloured bar fades in on hover (after 0.2 s) and while resizing | `ZenCustomizableUI.sys.mjs` `#addSidebarButtons`; `src/zen/common/styles/zen-browser-ui.css` (`#zen-sidebar-splitter`) |
| Dragging | Pointer events with pointer capture; width = start width ± (pointer − start), the sign flips for a right-hand sidebar (`zen-right-side`); one `requestAnimationFrame` per frame; clamped to min..max | `#initSidebarResizer` in `ZenCustomizableUI.sys.mjs` |
| Below the minimum | The width clamps at the minimum until the drag goes below **60 px** (`kCollapseSidebarWidth`); then the width goes back to the start width, the sidebar folds into compact mode (a one-time toast says how to get it back) and the same drag can bring it back by going past 60 again (`drag.reveal`). Not done when compact mode is already on | `applyDrag` / `#collapseSidebarIntoCompactMode` |
| Double click on the splitter | Resets to the default width | `splitter.addEventListener("dblclick", …)` |
| Persistence | The toolbox's `width` attribute is persisted (`<toolbox id="navigator-toolbox" persist="width style">`) and re-read at window start as `max(minWidth, saved)`. It is one XULStore entry for the toolbar, so every window starts at the last saved width; it is not synced live between open windows | `src/browser/base/content/navigator-toolbox-inc-xhtml.patch`; `ZenCustomizableUI.sys.mjs` |
| In compact mode | The floating sidebar's width is the same width (minus the element separation) | `ZenCompactMode.mjs`, `sidebar.inc.css` |

### What Aere copied

- A handle on the inner edge (`aere.sidebarResizeHandle`, role splitter, value = the width in points), 10 pt wide, straddling the edge, with a `resizeLeftRight` cursor rect.
- Width = start ± pointer travel (flipped for a right-hand sidebar), clamped; live relayout while dragging (the page card follows; no reload, proven by `loadToken` and the fixture's request count).
- **Minimum 196 pt** (Zen: 169, 0.73 of its default; Aere: 0.78 of 252). It is set by the header: traffic lights (58) + toggle + back / forward / reload need 172 pt of header at 24 pt buttons.
- **Maximum 500 pt** (Zen's default).
- **Fold-away below 60 pt**, including the way back in the same drag. Zen folds into compact mode; Aere folds into collapsed. Not done when the sidebar already floats.
- **Double click resets** to the default, and **View ▸ Reset Sidebar Width** (also in the Command Bar as "Reset Sidebar Width", `AppCommand.resetSidebarWidth`) does the same; the menu item is disabled while the width is the default (`LayoutMenuModel.sidebarWidthIsDefault`), and the command is a no-op then.
- **Persistence**: one `AereSettings` value, `aere.layout.sidebarWidth` (absent = the default 252). Zen restores per launch from one shared value; Aere applies a change **live to every open window** as well (`AereSettings.didChangeNotification`), like Aere's other layout settings. During a drag only the dragged window follows; the others follow at the release.
- The **floating** (revealed) sidebar uses the same width, and can be resized with its handle too (it stays in while dragging: `FloatingSidebarController.fireHide` waits for `resizeHandle.isDragging`).
- **Mirrored** on the right: the handle is on the sidebar's left edge, dragging left widens.

### What Aere did differently

- Default stays Aere's 252 pt (Zen: 230).
- The window limits the sidebar so the page keeps 300 pt (`SidebarWidth.minimumPageWidth`): `effectiveSidebarWidth` = the saved width clamped to `windowWidth − 2·bezel − 6 − 300` (never below the minimum). The saved value is not overwritten by a small window. Zen has no such rule.
- No toast on fold-away.
- The hover bar is a short hand-drawn ink stroke (`ScribblePen.linePoints`), red (`AereTheme.Swatch.accent`) only while pressed, like a text cursor. Zen's is a full-height accent bar.
- No command or Settings control for resetting: the double click is the only way (a Command Bar command would be easy to add).

### Contents at both widths

The test checks every sidebar subview stays inside the sidebar and that the header buttons, logo / Space dots / "+", and profile / downloads / archive don't overlap, docked and floating, at 196 and 500 pt, with six Spaces:
- `ChromeHeaderView.layout` tightens below 200 pt of header width (24 pt buttons, 0 gap, 6 pt after the lights).
- The Space dots' minimum size went from 18 to 10 pt so six Spaces fit at 196.
- Everything else (address pill, favorites grid, rows, profile selector) already laid out from the width.

## Tests

`SidebarResizeCollapseSmokeE2ETests` (7, real events through `window.sendEvent`):
1. `testCollapsedSidebarFillsTheWindowAndFloatsBackAtTheEdge`: ⌘S; header, lights, toggle, back and handle hidden; card inset 8 pt (Zen's gap) on all four sides; web view fills the card; edge reveal shows the floating sidebar with the traffic lights, no reflow, same width; hide delay and cancel; the revealed toggle docks; ⌘S twice restores the docked frame exactly.
2. `testTheOuterEdgeDragsTheWindowAndDoubleClickFollowsTheSystemSetting`: all four edges are the root's; a real drag on each moves `window.frame.origin` by the pointer's motion; double click zoom / minimize / none; the setting's parser; the card itself doesn't move the window.
3. `testDraggingTheHandleResizesClampsAndPersists`: live width mid-drag, saved on release, card follows, no reload, max and min clamp, double click resets, survives `relaunchSession(storageID:)`.
4. `testDraggingBelowTheThresholdFoldsTheSidebarAwayAndBack`: Zen's fold-away and way back in one drag; ending folded keeps the old width.
5. `testSmallWindowLimitsTheWidthAndOtherWindowsFollowTheSetting`: a setting change reaches the window; a 640 pt window limits without forgetting; clamp of damaged values.
6. `testSidebarContentsLayOutAtTheMinimumAndMaximumWidth`.
7. `testSidebarOnTheRightResizesAndCollapsesMirrored`.

Updated existing tests deliberately (the layout they asserted changed):
- `SidebarLayoutSmokeE2ETests`: the compact-mode tests now collapse every window (`setCollapsedEverywhere`) and the migration test checks that a stored `aere.layout.compactMode` collapses windows once and the key is removed; card width is `bounds.width − 2·outerEdge + shadowOffset`.
- `AdversarialM15aE2ETests.testDividersAndFractionsAtTheExtremesInATinyWindow`: unchanged; the layout (`SidebarWidth.clamp`) was fixed.
- Compact-mode checks in `PageFitSmokeE2ETests` and the audits were switched to collapse.
- `SidebarLayoutSmokeE2ETests.testSidebarOnTheRightMirrorsTheLayout`: "the collapsed header strip sits on the right" became "no header while collapsed; the revealed header is on the right".
- `AdversarialSidebarLayoutE2ETests.testCompactFloatingSidebarIsAboveTheFindBarAndEasels`: the edge strip must be clear of the page *card* (before: of the container, whose shadow now reaches 2 pt into the strip).

Proof screenshots (Light; `B2-collapsed-zen-edge.png`, `B2-collapsed-revealed.png`; `B2-view-menu.png` could not be captured: the test host never shows a menu, so the item is covered by the `LayoutMenuModel.sidebarWidthIsDefault` assertion): `a scratch folder: proof/B-sidebar-layout/`.

## Not tested

- Real `performDrag` (tiling, snapping), the real macOS double-click setting, real trackpad / mouse hardware.
- The cursor rect itself and the hover bar (the test host never installs tracking areas; the cursor is asserted as `handle.cursor`, the bar was not captured).
- The 0.18 s / 0.22 s slide animations (the test host never animates).
- A window that is moved between displays while the sidebar is wide.
