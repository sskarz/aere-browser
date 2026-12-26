# Sidebar: collapse, floating, width, side

⌘S hides the sidebar and the page takes the window; pointing at the edge floats it back in. Its width can be dragged, and it can sit on the right. Lessons: #206-#208, #390-#391, #430, #460-#468, #500-#507, #635-#644, #880-#889.

Related: [Space swipe](zen-space-swipe.md), [why the hide looked like a pop](fixround-2026-12-08-sidebar.md), [outline corners](outline-corners.md), [motion lengths](faster-motion.md), [pinned tabs and mute](pinned-tabs-and-mute.md).

## Files

| File | What |
|---|---|
| `BrowserShell/BrowserRootView.swift` | Layout, the collapse transition, the floating slide, mirroring |
| `BrowserShell/FloatingSidebar.swift` | When the floating sidebar comes and goes; its shadow and outline |
| `BrowserShell/WebViewHostContainerView.swift` | The page following the card; the backdrop colour |
| `BrowserShell/WindowEdgeDrag.swift` | The outer edge moves the window |
| `Features/Sidebar/SidebarResize.swift` | `SidebarWidth`, the saved width, the drag handle |
| `BrowserShell/SidebarLayoutCommands.swift` | Settings and commands for side and width |

## Settings

| Key | Default | Where |
|---|---|---|
| `aere.layout.sidebarOnRight` | false | Settings (`aere.settings.tabsPlace`), View ▸ Tabs, Command Bar "Move Sidebar to the Other Side" |
| `aere.layout.sidebarWidth` | absent = 252 | The handle; a double click on it, View ▸ Reset Sidebar Width, the Command Bar and Settings reset it |

(2026-12-26) The tabs can also lie across the top: `tabs-on-top.md`.

Every open window follows both at once. Collapsed is per window and saved with it (`WindowRecord.isSidebarCollapsed`).

**Compact mode is gone.** Collapsed is the one floating layout (`floatsSidebar` is `isSidebarCollapsed`). An old `aere.layout.compactMode` that was on opens the windows collapsed once, and the key is removed at launch.

The value of `aere.rootContent` reads `left`, `left collapsed`, `left collapsed revealed`, or the same with `right`.

## Collapsed

- The page card fills the window inside an even 8 pt edge (`BrowserRootView.outerEdge`, Zen's `zen.theme.content-element-separation`). The docked card has the same gap at the top, the bottom and its outer side. The card's shadow lies inside that edge.
- Sidebar, header (traffic lights, toggle, navigation) and resize handle are hidden.
- **The edge holds the window.** A drag moves it (`performDrag`, so macOS tiling works). A double click does what the system's title bar setting says (`TitleBarDoubleClickAction`). The first press works while Aere is in the background (#390). Resizing at the very edge stays the system's. Docked, the whole background moves the window.

### Floating in and out

- **In:** the pointer in the 8 pt strip on the sidebar's side. The strip is as wide as the gap, so it never covers the page. The page does not reflow, and the width is the docked one.
- **Out:** 0.35 s after the pointer leaves it (6 pt of margin). Coming back cancels that, also over the part still on screen during the slide (#884).
- **Stays while:** a row is pressed or dragged, a row's name is being typed, the sidebar has the keyboard (Go to Sidebar), the handle is dragged, a card opened from it is up (`anchor(for:)` calls `holdForOverlay`), the update card shows after a check the person asked for, a Space swipe runs, or the pointer rests on it.
- **Never comes in** under an open card (#207) or during a Space swipe (#693).
- The toggle in its header, or ⌘S, docks it.
- **Order, bottom to top:** page, find bar, shadow, sidebar, outline, header. A find bar above it took the clicks meant for the traffic lights (#208).
- In Split View, a click on the floating header must not move the focus to the pane under it (`noteMouseDown` hit-tests the root, #206).
- **Paint:** the backdrop is painted as if the sidebar were at rest (`backdropShift`). Moving a view does not repaint it, so paint made mid-slide used to leave a see-through band. The ink outline is its own view above, so nothing sliding inside covers it.
- Pointer moves come from a tracking area that works in the background. Under tests there is none, and the real pointer is not read (#196): only sent `mouseMoved` events count.

**The slide** moves real frames from a display link (`floatingShownFraction`, 0 to 1), 0.15 s each way. In starts fast and lands softly; out speeds up (`Curve.exit`), because the in-curve put half the sidebar off screen in one frame (#880). A change of mind goes on from where it is (#883, #884). So `sidebar.frame` is the true place at each moment: code outside the view that reads it calls `finishTransition()` first (#886).

## The collapse move

`setSidebarCollapsed` starts in the same turn as the key press and takes 0.19 s. A display link moves a fraction from 0 to 1; `layout()` has its own branch that places card and sidebar for it (#461), from local values, never read back from the views (#430).

- **The page's edge is the card's edge.** The web view gets the card's size on every tick, in Split View too. WebKit lays the page out for each width it receives. Nothing is reloaded.
- **Unpainted strips** show the page's own colour, not white (#502): during the move the web view's private `_backgroundColor` is its `underPageBackgroundColor`. The original comes back after the next presentation update, or after 0.5 s (#504). It is kept once on the web view, with a hold count, so overlapping moves never take the page's colour for it (#503). Web views shown during the move get it too (#505). Both private calls are guarded; without them a strip can be white.
- The card's outline keeps its picture during the move; the shadow is redrawn per size.
- **At once:** Reduce Motion, a hidden, miniaturized or covered window, the test host without a hook.
- **Interruptions** land it at its end state: ⌘S again, a window resize, a reveal, a new Space swipe, the window closing. A Space slide or a tab blend lands before the move starts. A safety timer ends a move whose link never ticks.
- A notice inside a page pane is placed for the live width, so it moves with the card.

### Why live resize

Prototypes, Debug, 120 Hz, 1,130 to 1,382 pt in 0.19 s (#501). Lag is how far the page's layout trails the card.

| Way | Page widths, article / heavy page | Mean lag | What one sees |
|---|---|---|---|
| Stretched picture, one resize, fade (old) | 2 / 2 | none | 36 to 61 ms of waiting, then a pop |
| Web view at its final width from the start | 2 / 2 | none | The page jumps on the first frame |
| **Live resize** | 16 / 10 | 10 / 21 ms | The page flows with the card |
| Private obscured insets | 13 / 4 | 12 / 32 ms | The same, with gaps up to 88 ms on the heavy page |

The lag is the page's own layout time. A tick costs 0.4 ms on the main thread; on a heavy page a whole run-loop turn can take 72 ms, which is WebKit applying layers (#506). Before all this, an implicit AppKit animation moved the card while the page jumped to its final width on frame one (#460).

## Width

| Rule | Aere | Zen |
|---|---|---|
| Default | 252 pt | 230 |
| Narrowest | 196 pt: the header's buttons just fit | 169 |
| Widest | 500 pt | 500 |
| Folds away | Dragged below 60 pt; back past 60 in the same drag brings it back | The same, into its compact mode |
| Page keeps | 300 pt (`minimumPageWidth`) | No rule |
| Reset | Double click on the handle, or a command | Double click |

Zen's rules, from `zen-browser/desktop`: `ZenCustomizableUI.sys.mjs` (`#initSidebarResizer`, `kDefaultSidebarWidth`, `kCollapseSidebarWidth`), `ZenVerticalTabsManager.mjs` (`getSidebarMinWidth`), `prefs/zen/view.yaml` (`zen.view.sidebar-expanded.max-width`). Zen applies a new width to other windows only when they open.

- The handle (`aere.sidebarResizeHandle`, 10 pt, role splitter, value = the width) straddles the inner edge. It shows a short ink stroke under the pointer, red while pressed.
- During a drag only that window follows, live and without a reload. The width is saved, and other windows follow, at the release. A drag that folds the sidebar away keeps the old width.
- A small window limits the width it uses (`effectiveSidebarWidth`), never the saved one. Too narrow for both minimums (below the real 560 pt), the sidebar gives way.
- The width in use is whole points. A fraction made WebKit's back / forward snapshot not fit, and the swipe showed a blank page (#1760).
- Below 200 pt of header the buttons tighten to 24 pt. Space dots shrink to fit the row.
- The floating sidebar has the same width and handle.

## On the right

`mirrored(_:)` flips the sidebar, the header with the traffic lights, the reveal strip and the handle (dragging left widens). The lights go along because they are Aere's own buttons in the sidebar's header, as in Zen; left alone they would need a strip above the page. A card opened from a control in the right half lines up with that control's right edge.

Not mirrored: the bezel, the shadows (always below right), centred cards. Swipe directions stay the fingers'.

## Limits

- A drag from another app can't reach a hidden sidebar: nothing reveals it on drag.
- Never tested by the suite: `performDrag` (it runs its own event loop, so tests follow the events instead, #391), real pointer tracking, 120 Hz on screen, the colour of a lagging strip (only that it is set), a window moved between displays.

## Tests

- **`SidebarCollapseE2ETests`:** page equals card at every step, both sides and directions, Split View, Sketchbook, start page; backdrop put back; interruptions; a page that hangs; rapid ⌘S; cost per tick; the floating slide seen on screen (`+FloatingHide`).
- **`SidebarLayoutE2ETests`:** reveal and hold rules, the old compact setting, outer edge, find bar, cards at each size, right side, resizing and folding, contents at 196 and 500 pt.
- **`FloatingSidebarPaintE2ETests`:** backdrop and outline during a slide. **`MotionE2ETests`:** lengths and curves.
- Hooks on `BrowserRootView`: `sidebarAnimationOverride` (without it changes are instant in tests), `holdsTransitionClock` with `advanceTransition(toFraction:)`, `holdsFloatingSlideClock` with `advanceFloatingSlide(toFraction:)`. Check where the sidebar is, not that an animation exists (#881).
