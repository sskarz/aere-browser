# UI fixes: Space colour on a Space switch, and the start page's paper

Owner report: "The first Space has a white background but has the second Space's colourful gradient as the outer
layer, and when I swap to the second Space it reverses." Screenshots (installed Release build): Space 1 a preset theme,
Space 2 a custom purple-to-pink colour; the window's outer edge (root view and bezel ring) showed the other Space's look,
one switch behind the sidebar. The start page also had pale strips at the top and bottom of the page card.

## Status

- **Start-page strip: reproduced and fixed** (below).
- **Outer edge showing the other Space: FIXED (#422)**, on the owner's second report. It was first put down to the
  wallpaper; it was the Space bezel's 8 pt ring, which never repainted on a Space switch. See "The outer edge (fixed)"
  at the end; the "not reproduced" section below is kept as the record of what the test host cannot see.

## The start-page strip (fixed)

`BrowserWindowController` hosts the start page in an `NSHostingView` inside the page card. The window uses
`.fullSizeContentView` with a hidden title bar, so the hosting view reported a top safe-area inset and SwiftUI kept the
`ScribblePaperBackground` out of it: a pale (card-colour) band about 18 pt tall at the top of the card, over the paper.
Fix: `startPage.safeAreaRegions = []` (all regions off) so the paper fills the whole card. The bottom strip the owner saw
did not appear in the test host (no bottom inset there); with every region off any inset, top or bottom, is gone.
Test: `SpaceColorSwitchSmokeE2ETests.testStartPagePaperReachesTheCardEdges` samples the paper 10, 14 and 18 pt inside the
card's top and bottom edges and compares with the middle; it fails without the line (top sample at 1.0 / 0.99 / 0.97 vs
paper 0.97 / 0.96 / 0.94) and passes with it.

## The outer edge (first attempt, not reproduced in the test host)

How a Space's look is painted: `BrowserWindowController.reloadSidebar` calls `BrowserRootView.showSpaceLook`, which sets
`bezel.theme` and `spaceColor` (didSet pushes the colour to the sidebar and bezel) and starts `SpaceColorTransition`
(0.4 s, 30 fps timer, old look painted over the new at alpha 1 to 0 by the root, sidebar and bezel strips; instant under
Reduce Motion, in an occluded window and in the test host unless `animatesUnderTests`). A preset Space: root paper, bezel
ring in the theme face. A custom Space: root blend, bezel ring transparent (the root shows through).

`SpaceColorSwitchSmokeE2ETests` (8 tests) switches Spaces with the REAL fade (`animatesUnderTests = true`, asserts the
fade runs), waits for it to end, and compares eight sample points (left / top / bottom / right edge, sidebar top and
bottom, the gap above and below the page card) with the same Space shown instantly, in Light and Dark. It reads the
window's layer tree (`layer.render(in:)` after the window's own display cycles ran, which I checked: layers have
`contents` after one run-loop turn and `needsDisplay` is false) rather than `cacheDisplay`, so a view whose backing store
was never invalidated would show its old pixels. Covered, all passing:

- preset to custom, preset to preset, custom to custom, twice round each way, Light and Dark;
- custom colour modes auto, dark and light;
- rapid switching (hand-over of a running fade), three patterns, and real presses on the Space dots;
- two windows on different Spaces, the second switching with a fade without repainting the first;
- the colour picker: preview a preset on Space 1 with the fade, Esc back to paper, the other window untouched;
- sidebar collapsed, sidebar on the right, both;
- a window restored on its saved Space from persisted storage, then switched.

Also tried and ruled out: an optimised build as host (a Release-configuration test host never connects to the test
bundle: no `get-task-allow`), `screencapture` of the window (no screen recording permission here).

## Open

The real window server composite of a visible, key window on the owner's display is the one thing the test host cannot
show. Needed from the owner: which build (git hash / date), how they switch (dot click, two-finger swipe, Command Bar),
whether a second window, collapsed sidebar or Reduce Motion is on, and whether it still happens after relaunch.

## The outer edge (fixed, #422)

The owner reported it again after the Release reinstall: macOS switched to Dark and the ring kept its colour, so it was
not the wallpaper. Measuring the first screenshots' pixels settled it: the ring around the purple Space was `#FEFDF9`
(the paper face `#FFFDF8`), the ring around the paper Space was the purple blend, and everything inside was right.

Cause: `SpaceBezelView` draws nothing itself (its ring is in `EdgeStripsView` strips, M17 pass 2) and forwarded redraws
with `override var needsDisplay { didSet { if needsDisplay { strips?.redraw() } } }`. AppKit reads `needsDisplay` back as
false on a layer-backed view without `draw(_:)`, so the strips were never asked to redraw on a Space switch; they
repainted only on a resize or an appearance change of their own. Fix: `SpaceBezelView.repaint()` redraws the strips
directly from every look change and from `viewDidChangeEffectiveAppearance`.

Test: `testBezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange` (paper, custom in auto mode, green; instant and faded;
Light and Dark; a Light ↔ Dark change) asserts the strips were asked to redraw on every switch and the ring has the
current Space's colour. In the test host the pixel half passes even with the old code (the ordered-back windows' layers
come out fresh), so the redraw count is what fails on the old code. Confirmed by the owner in their own window on build 1.0.0 (147): the frame matches each Space.
