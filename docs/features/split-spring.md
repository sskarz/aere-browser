# Ink spring: how Split View moves (2026-12-21)

The owner asked for "a more springy feeling to split view, like how the onboarding animations feel, just a small touch",
and picked **Ink spring** from three mockups: pages go about 5 % past their mark and settle in half a second, and the ink
line between them bends as it lands. Before this every split change was instant.

## What moves

| Change | Motion |
|---|---|
| A tab joins the page (drop, menu, Command Bar) | The page's edge springs back to make room; the new pane comes in from the edge it opens at (a pane between two others opens at their seam, a grid's third pane comes from below, its fourth from the right). The page's header slides down over it. |
| Another layout, a swap, a pane that closes | Every pane springs from where it is to its new place. In a swap the focused page crosses over the other. A closed pane leaves over its edge. |
| Unsplit, or the last partner closed | The page that stays grows from its pane to the whole card. |
| A tab dropped on a pane's middle | It fades in over the page it replaces (0.1 s). |
| The line between panes | A new one draws itself and its grip pops; every line bends as the split speeds up and stops, and rings a little. |
| Dragging a divider | 1:1, as before. Past a pane's smallest size it gives a little (at most 44 pt, less and less), and springs back when let go. The saved sizes are always the clamped ones (a grid's smallest column or row is also never under 15 %, the least that is saved). |
| The drop zone under a dragged tab | Pops up, and springs from one half to the next. |

A Space switch, the sidebar collapsing, a window resize, and a split none of whose tabs were on screen: no motion.
Reduce Motion: a new pane fades in (0.1 s); nothing else moves.

## How (`BrowserShell/SplitSpring.swift`, tokens in `AereMotion.Timing.SplitSpring`)

- **The model never waits.** `SplitContainerView.apply` gives the views their final frames as it always did. Only layers
  move: `SplitSpringRun` samples each edge's spring (damping ratio 0.70, 20 rad/s, closed form) at 120 Hz into keyframes of
  the pane layer's `position` and `bounds`. No timer or redraw per frame.
- **A pane is a window onto its page.** Its page is laid out once. A pane that gets larger has its new size at once and is
  uncovered. One that gets smaller keeps its page at the old size (`SplitPaneView.heldSize`) until its edge first reaches
  its mark (about 0.16 s, `crossing`), so there is no blank strip beside it; then the page takes its new size.
- **No paper along the card.** When a page passes its mark away from the card's edge, that edge stays and the page stretches
  the few points (`Path.shown`, `sublayerTransform`).
- **Interruptions** go on from the panes' places at the speed they have (`pose(of:)`, `handOver`). A refresh with the same
  layout leaves a run alone.
- **Leaving panes** are `SplitGhostView`s: a picture of the header over the live page while nothing else shows it (as the
  tab blend does). A closed tab's page is gone by then, so its ghost is a plain sheet.
- **The line stays under crossing pages.** In a swap or another layout, pages pass over where the line is; it is drawn below
  them until the last one has left it (`underKey`), so it never cuts through a page.
- **Layers from the start.** A new pane and a new line have their layers when they are made (`wantsLayer`): AppKit would
  make them at the next display, after the run has started, and the opening would not move.
- **Unsplit** plays on the card's `primaryPane` (`WebViewHostContainerView.springToPrimary`).
- Gates: `ToastMotion.plan(for:)`. Runs register as an `AereMotion.Choreography`, so `finishAll` / `advanceAll(toFraction: 1)`
  land them in tests.

## Tests

- `SplitSpringUnitTests`: overshoot and settling, hand-over without a jump, no paper at the card's edge, where panes come
  from, the rubber band, the bend.
- `SplitViewE2ETests.testSplitChangesSpring`: open / layout / swap / close, interruptions, the divider, Reduce Motion.
