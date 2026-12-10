# Smooth sidebar collapse (lessons #460–#465)

> **Superseded in part (round 2, 2026-12-05):** the snapshot covers, pinned panes and picture wait described below were replaced by a live resize every frame with the page's own colour behind unpainted strips; durations moved to `AereMotion.Timing` (collapse 0.19 s). See `page-edge-collapse.md` and `faster-motion.md`. The rest (display-link transition, frozen edge strips, interruptions, hooks) still holds.

Owner's report: collapsing and showing the sidebar (⌘S, by hand) flashes the page and isn't smooth.

## Root cause
`BrowserRootView.setSidebarCollapsed(animated:)` wrapped a layout in `NSAnimationContext` (`allowsImplicitAnimation`). `WebViewHostContainerView.layoutCard()` deliberately sets the page pane's frame with implicit animation off (#380), so the page was resized to its final width on the first frame while the card's layer animated for 0.22 s. WebKit relaid the page out at once (new area blank/stale until the next commit) and the card chrome and the page were out of step during the move.

## What changed
- `BrowserShell/BrowserRootView.swift`: `Transition` (fraction 0…1, ease-out cubic, `CADisplayLink`, wall-clock based, safety timer). `layout()` has a transition branch interpolating the card frame and the sidebar offset (from locals, #430). `applyFloatingState` keeps floating z-order during the change; `finishTransition()` lands an unfinished change (new toggle, window resize, slide, no picture within 0.15 s). `animationDuration()`: nil (instant) for Reduce Motion, windows not visible/miniaturized/occluded, and the XCTest host unless the override is set. `setSidebarRevealed` (floating reveal / hide, 0.18 s, Core Animation) uses the same gate; `slidesInFlight` counts running slides.
- `BrowserShell/WebViewHostContainerView.swift`: `captureCovers` (`takeSnapshot` per shown web view, 0.15 s timeout), `beginTransition` (pins the panes at the final content size on the stationary edge, adds one stretched picture layer per web view), `endTransition` (unpin after the card landed, fade pictures 0.12 s). Only size changes of a pane count as relayouts (`contentFrameChangeCount`). `TabPaneView.hostedWebView`. The start page and Easels need no picture and just follow the card.
- `BrowserWindowController.toggleSidebar()` always asks for the animation (the root decides); the resize handle's fold-away / return passes `animated: true`.

## Hooks, ids, flags
`BrowserRootView.sidebarAnimationOverride`, `holdsTransitionClock`, `advanceTransition(toFraction:)`, counters listed in lesson #465. No launch flag, no new accessibility ids, no keys.

## Tests (`SmoothSidebarSmokeE2ETests`, 7)
- ShortcutCollapseAndExpand…LayItOutOnce: ⌘S, picture cover, page pixels at 0/25/60/90 %, red bar top-down, one pane size change, no reload (`loadToken`, request count), fill + cover removed after.
- PressingTheShortcutAgainMidway…: lands then reverses, one cover, consistent end.
- ResizingTheWindowMidway…: resize lands the change, no stuck cover.
- SplitViewPanes…: 2 covers, one layout of the split.
- StartPageAndEaselNeedNoCover: no picture, canvas fills the card.
- FloatingSidebarSlides…: reveal and hide animate and settle.
- ReduceMotionChangesAtOnce.

## Untested
Real on-screen smoothness at 60/120 Hz, the display-link driven path (tests hold the clock), real occlusion, dragging the resize handle through a fold-away with a real pointer while the animation runs, a stretched picture's look on very different widths, hidden-window behavior beyond the gate. A web view not yet painted at the end of the change could still show a brief stale frame under the fade.

## QA (lessons #466–#468)
`AdversarialSmoothSidebarE2ETests` (21 tests, all green): step cost and picture latency, 10 rapid ⌘S (held and running clock, several gaps), collapse during a Space swipe and swipe during a collapse, overlays (History, Space editor), Command Bar, find bar, Peek open, repeated window resizes, window closed (moving / waiting for the picture / running link), miniaturized, tab switch / navigation / close / crash mid-change, Split View pane added / removed mid-change, Easel and start page mid-change, Reduce Motion, Light / Dark × left / right sidebar with composed snapshots at 0 / 50 / 95 %, floating slide toggled mid-slide and hover reveal during a change, resize-handle drag back and forth through the fold-away (held and running), busy page (snapshot timeout) and a hung load.
- Measured (Debug, 10 tabs + Split View): one step's layout 0.16 ms mean / 0.5 ms max, layout + display 0.19 ms; the picture arrives in 36–41 ms on average (max 61 ms), always on the cover path, i.e. 2–4 frames at 60 Hz before the motion starts. Not changed (a start with the card's current layer contents would show a flash risk the snapshot avoids).
- Bugs: window closed mid-change (#466), card edge artwork redrawn per frame (#467).
- Checked and fine: no display link or cover after any interruption, #380 / #430 invariants (every settle asserts the web view fills its pane and the page fills the card, and that layers sit at their model positions), pinned side mirrors for a right sidebar, Dark cover colour.
- Untested: real display-link motion at 120 Hz, real occlusion, a real trackpad.
