# Fix round 2026-12-08: the collapsed sidebar's hide (stream "floating-hide")

Owner's report (installed Release build 377): with the sidebar collapsed (⌘S), pointing at the window's edge slides the
floating sidebar in, "but when you hover it out, the sidebar doesn't go back into the left side, it just pops and
disappears ... there's still no animation". Commit `626e4df` was meant to fix this and did not.

## Root cause

**The hide did animate, but almost all of its visible motion happened in the first two frames, and the rest of the
animation ran off screen.** `626e4df` moved the slide to a `CABasicAnimation(keyPath: "transform.translation.x")` and
gave both directions the same curve:

- cce184a `Aere Browser/BrowserShell/BrowserRootView.swift:639`
  `let timing = AereMotion.Curve.fastStart.timingFunction` (used for the reveal **and** the hide), with
- cce184a `Aere Browser/Design/AereMotion.swift:121` `fastStart = Curve(x1: 0.2, y1: 0.9, x2: 0.25, y2: 1)`: an
  initial slope of 4.5, i.e. "most of the way at once, then a long soft landing".

The hide moves the sidebar 272 pt (from x = 8 to x = −264). With `floatingHide` = 0.15 s on that curve:

| time | fastStart (626e4df) sidebar.minX | visible width of the 252 pt sidebar | exit curve (this fix) visible width |
|---|---|---|---|
| 0 ms | 8 | 252 | 252 |
| 16 ms (one 60 Hz frame) | −112 | 140 (44 % already gone) | 252 |
| 32 ms | −189 | 63 | 242 |
| 48 ms | −227 | 25 | 224 |
| 72 ms | −251 | 1 | 189 |
| 80–150 ms | −255 … −264 | **0: the rest of the animation is off screen** | 176 … 0 at 150 ms |

At 60 Hz the owner saw two or three frames of motion (252 → 136 → 59 → 22 pt wide), the classic "pop". The reveal
uses the same curve but reads as a slide because its soft landing happens **on** screen (the sidebar decelerates into
place); the hide's soft landing happens past the window's edge, where nobody can see it. That asymmetry is why "slides
in fine, pops out".

Measured, not only computed: the new `SidebarCollapseE2ETests+FloatingHide` test samples the composited position
(the sidebar layer's `presentation().frame`, which includes the layer transform) on the real clock with a 1.2 s
override. On cce184a's app code it recorded:

```
t=0.00 x=8, t=0.03 x=-34, t=0.07 x=-75, t=0.11 x=-112, t=0.14 x=-143, t=0.18 x=-169, t=0.21 x=-189,
t=0.25 x=-205, ... t=0.46 x=-248, t=0.51 x=-253 (4 pt visible) ... t=0.87 x=-264
```

Before `626e4df` the hide used `NSAnimationContext` + `allowsImplicitAnimation` with `AereMotion.Curve.exit` over 0.12 s.
A diagnostic run of that old code in the test host shows the implicit `position` animation was attached and moved
(`presPos` 8 → −0.3 → −18 → −43 → −74 → −110 → −154 → −210 → −264 at 1.2 s), and survived a forced layout +
`displayIfNeeded` mid-flight. So that version moved too; 0.12 s of an accelerating curve puts half of its travel in its
last ~35 ms, which also reads as abrupt. `626e4df` replaced the mechanism but swapped the leaving curve for an even more
front-loaded one and lengthened the duration by only 30 ms, so the visible part got shorter, not longer.

Hypotheses ruled out with evidence:

- *AppKit drops or overwrites the layer animation* (layer-backed views own `transform`/`position`): the diagnostic
  sampled the same `CALayer` object throughout, the `aere.floatingSlide` key stayed attached for the whole duration,
  `presentation().transform.m41` went 272 → 0 smoothly, and a forced layout pass + `displayIfNeeded()` + `CATransaction.flush()`
  mid-hide did not remove it. Not the cause.
- *Something re-adds the sidebar as a subview / calls `applyFloatingState` mid-hide*: nothing in the hide path does
  (`applyFloatingState` runs only from `setSidebarCollapsed` / `finishTransition`; `fireHide` calls only
  `setSidebarRevealed(false)`); the layer identity was unchanged across samples.
- *The completion block / safety net finishes early*: `isHidden` flipped only at t ≈ 1.0 in the diagnostic.
- *`animationDuration()` returns nil in the real app*: in the real app it returns `sidebarAnimationSeconds` whenever
  the window is visible and not miniaturized (`window.occlusionState.contains(.visible)`), which holds while the owner
  is pointing at it, and the reveal (same function) animated. Not the cause.
- Latent hazard, not the observed cause: 626e4df committed the model jump (layout to the off-edge frame) and the
  animation in two separate outermost `CATransaction`s, so a compositor frame could in principle land between them
  and show the sidebar gone for one frame. The new design has no such gap (one frame value per tick).

## Why the old tests passed

1. **Proxies, not positions.** `scenarioFloatingSidebarSlidesWithTheRealAnimation` (SmoothSmoke) checked that
   `layer.animation(forKey: "aere.floatingSlide")` existed, `slidesInFlight == 1` and the `isHidden` flags. Nothing
   asked where the sidebar was on screen mid-hide, so "attached an animation that is invisible after 2 frames" passed.
2. **`lastSlideAnimated` lied.** cce184a `BrowserRootView.swift:596-597` set it to `!AereTheme.reduceMotion`, even when
   `animationDuration()` was nil and the slide changed at once. `SidebarLayoutE2ETests+Smoke` asserted
   `lastSlideAnimated == true` "Slides without Reduce Motion" in the bare test host, where nothing slid at all.
3. **Instant under the test host.** Without `sidebarAnimationOverride`, `animationDuration()` returns nil under the XCTest
   host (`BrowserRootView.swift:417`), so every SidebarLayout floating test exercised the instant path.
4. **Direct calls.** The animated test called `root.setSidebarRevealed(false)` directly, bypassing
   `FloatingSidebarController` (pointer events, the 0.35 s `scheduleHide` / `fireHide` timer). The real app also reaches
   it through the root view's tracking area (`mouseMoved` / `mouseExited`, not installed under the test host) and
   `BrowserWindow.pointerEventInterceptor`; the new tests use real mouse-moved `NSEvent`s through `window.sendEvent`
   (the interceptor) and the controller's own timer.
5. **Short override.** 0.25 s with a 25 ms polling `waitUntil` never sampled the middle of the slide.

## What changed

`Aere Browser/BrowserShell/BrowserRootView.swift` (floating slide section, ~line 560-710):

- The slide no longer uses a layer transform. A `FloatingSlide` (from / to shown fraction, duration, curve, generation)
  is driven by a `CADisplayLink` from the root view (as the collapse `Transition` already is) and sets
  `floatingShownFraction` (0 = just past the edge, 1 = in place) per tick; `layout()`'s floating branch (line ~776)
  places the sidebar, header, shadow and resize handle from it, rounded to backing pixels. What AppKit lays out is
  what is on screen at every tick; there is no model/presentation split to drift.
- `floatingSlideCurve(revealing:)` (line 592): in = `AereMotion.Curve.fastStart`, out = `AereMotion.Curve.exit`
  (speeds up, so the sidebar is seen leaving through the whole `AereMotion.Timing.floatingHide`, and is gone exactly at
  the end). Durations are unchanged tokens (`floatingReveal` / `floatingHide`); AereMotion.swift is untouched.
- The views stay visible while a slide moves (`applyChromeVisibility`, line 700) and hide only when a hide has finished.
- A change of mind mid-slide starts from the current `floatingShownFraction` and covers only the distance left, at the
  same pace (duration × distance, at least a third of the full length): no jump.
- Landing at once: `finishFloatingSlide()` when the window goes away; `applyFloatingState()` (collapse / expand) stops
  the slide; a safety-net `asyncAfter(duration + safetyMargin)` ends it if the display link never ticks.
- ⌘S mid-hide: the expand transition starts the sidebar from where the slide had it (`h0 = 1 - floatingShownFraction`,
  line 429/438) instead of from the window's edge.
- `lastSlideAnimated` now says what happened (an animation duration exists and there is distance to cover; a reversal
  before the first tick is already in place and changes at once).
- Test hooks: `holdsFloatingSlideClock` / `advanceFloatingSlide(toFraction:)`, `isFloatingSlideActive`,
  `hasFloatingSlideClock`, `floatingSlideDuration` (`floatingSlideTimeFraction` was never read and was removed on 2026-12-09). (`holdsFloatingSlideClock` is reset in
  `SidebarCollapseE2ETests.tearDownWithError`.)

`Aere Browser/BrowserShell/FloatingSidebar.swift` (`pointerMoved`, line 64): while a hide is moving, pointing at the part
of the sidebar still on screen brings it back from where it is (before, only the 8 pt edge strip did).

Not changed: `FloatingSidebarController`'s 0.35 s delay, the tracking area, the real-app
`mouseLocationOutsideOfEventStream` check.

## Verification

New `Aere BrowserE2ETests/Features/SidebarCollapseE2ETests+FloatingHide.swift` (real ⌘S collapse, real mouse-moved
events through the window, the controller's real hide timer, `sidebarAnimationOverride` 1.2-1.5 s on the real clock):

- `testFloatingSidebarHideIsSeenLeavingThroughTheRealPointerPath` (left and right): sidebar / header / shadow visible
  at every mid-flight sample; the composited position moves monotonically toward the edge; ≥ 25 % of the sidebar on
  screen for the first 40 % of the slide; strictly between shown and hidden at half time; the window's layer tree
  rendered with `CALayer.render(in:)` of the presentation tree has sidebar ink in the sidebar's band at half time whose
  inner edge matches the sampled frame (± 16 pt), and none at the end.
- `testFloatingSidebarReversalsCollapseToggleAndReduceMotion`: the reveal is seen arriving; pointer back at the edge
  at 40 % of a hide continues from the same place (≤ 12 pt) and moves only inward; pointer back over the leaving part
  at 30 % brings it back; ⌘S at 30 % of a hide starts the expand from the sidebar's place and moves only inward to
  docked; Reduce Motion reveals and hides at once (`lastSlideAnimated == false`).

Run on the fix: `tools/e2e.sh --slot 1 --wait -only-testing:"Aere BrowserE2ETests/SidebarCollapseE2ETests/testFloatingSidebarHideIsSeenLeavingThroughTheRealPointerPath" -only-testing:"…/testFloatingSidebarReversalsCollapseToggleAndReduceMotion"`
→ 2 passed. Sampled hide on the fix (left, 1.2 s): `t=0.00 x=8, t=0.22 x=-11, t=0.46 x=-58, t=0.70 x=-122,
t=0.87 x=-186, t=0.98 x=-241`; ink columns 8…196 at t = 0.46 (sidebar −58…194 + 4 pt shadow).

**Fail on cce184a:** `git stash push` of the app code (BrowserRootView.swift, FloatingSidebar.swift) plus the two test
files that use the new hooks (SmoothSmoke, the class tearDown), leaving the new test file, then the same command:
2 run, 2 failed (`continueAfterFailure = false` stops at the first failure):

- `…FloatingHide.swift:87 [FloatingHide: left sidebar, real pointer and hide timer] XCTAssertGreaterThanOrEqual failed:
  ("62.78634262084961") is less than ("63.0") - at t 0.21 at least a quarter of the sidebar is still on screen (62 pt of
  252): the hide is seen, not a pop` (at t 0.46 only 4 pt were left on screen).
- `…FloatingHide.swift:182 [FloatingHide: pointer back over the leaving sidebar brings it back] XCTAssertGreaterThan failed:
  ("28.436899185180664") is not greater than ("60.0") - a good part of it is still on screen at 30 % (right edge 28.4)`.

Then `git stash pop`.

Area runs (`tools/e2e.sh --slot 1 --wait -only-testing:"Aere BrowserE2ETests/SidebarCollapseE2ETests" -only-testing:"Aere BrowserE2ETests/SidebarLayoutE2ETests"`):
run 1: 26 / 27 (the SmoothSmoke reversal right after `setSidebarRevealed(false)` expected a slide, but before the first
tick the sidebar is still in place: the scenario now waits for the hide to move first); run 2: 26 / 27, an unrelated
failure in `testCollapsingDuringASwipeAndWithOverlaysCommandBarFindBarOrPeekOpen` ("command bar open:
WebViewHostContainerView layer is where the model says", 260 vs 8: a leftover implicit `position` animation on the page
container after a collapse with the Command Bar open; that path does not touch the floating slide) which passed 2 / 2
alone; run 3: **27 / 27 passed**, 0 WebKit data stores left.

Changed old tests: `scenarioFloatingSidebarSlidesWithTheRealAnimation` now checks the display link and frames (no
`aere.floatingSlide` layer animation exists any more); `SidebarLayoutE2ETests+Smoke` asserts
`lastSlideAnimated == false` in the bare test host (it changes at once there).

QA round (`testFloatingSlideSurvivesReversalsRepeatsInterruptionsAndClicks`, 28 tests in the area, all pass): the held clock
reversed at 0.01 / 0.5 / 0.99 / 0 (left and right) starts within 0.5 pt of where it was and lands exactly; 14 rapid
edge / page repeats at 20-380 ms with a 0.4 s override end consistent (flag == visibility == frame, no link, no slide,
largest jump between 10 ms samples well under the sidebar width); mid-hide resize, narrow window (520 pt), sidebar
width change, side flip, a sidebar-anchored card (`anchor(for:)`: comes back from where it is, stays, goes after
`overlayDidDismiss`), the History card, ⌘S twice, window ordered out (safety net ends it) and window closed (no link, no
slide) all end consistent; a point on the leaving sidebar hit-tests to the sidebar and a press there does not reach
the page. No app bug found. Note (not a bug): a press with no preceding mouse-moved over a leaving sidebar reaches the
sidebar but does not reveal it; real pointers always move first, and the move brings it back.

Flake (#889): `testCollapsingDuringASwipeAndWithOverlays...` passed 5 / 5 run alone on this branch (and 3 / 3 earlier);
it only failed inside a full area run, never with the Command Bar path touching the floating slide (the container is
not moved by it), so it is not caused by the new slide. `presentation()` showing the pre-collapse value (260 = the
docked frame, no partial value) is a stale committed layer tree in the ordered-back window, not a running animation (a
real one would have moved some in 60 ms). Hardened: `assertSettled` calls `CATransaction.flush()` before reading the
presentation layers. Not reproduced on cce184a either (not run: no repro to compare).

Untested: the real compositor on screen (the test host's windows are ordered back; positions are read from the layer
tree), a real trackpad / pointer, the real-app tracking area path (not installed under the test host; it calls the same
`pointerMoved` / `pointerLeftWindow`), Release build. Out of area: the opt-in `SmoothnessDemoVideoE2ETests` scrubs the
floating slide by setting `layer.speed = 0` / `timeOffset` on the root's sublayers, which no longer drives a
display-link slide; it should use `BrowserRootView.holdsFloatingSlideClock` + `advanceFloatingSlide(toFraction:)`.

## Lessons (#880–#889)

- **#880** A slide-out must spend its visible time on screen. `fastStart` (0.2, 0.9, 0.25, 1) on a 272 pt hide put 44 %
  of the sidebar past the window's edge in the first 60 Hz frame and finished the motion off screen after ~75 ms of
  150 ms: it read as a pop, while the same curve read as a slide on the way in (its soft landing is on screen). Leaving
  uses `AereMotion.Curve.exit`; check the visible width per frame, not just the duration.
- **#881** "An animation is attached" is not "the user sees motion". `layer.animation(forKey:) != nil`, `slidesInFlight == 1`
  and `isHidden == false` all held for an animation that was invisible after two frames. Test the composited position
  mid-flight (presentation frame or real frames) with a long override on the real clock, and pixels in the window.
- **#882** A flag named "animated" must be computed from what happened. `lastSlideAnimated = !reduceMotion` was true in
  the bare test host where every slide was instant, and a test asserted it as proof of sliding.
- **#883** A collapse change taking over a floating slide must start from the slide's current place: expand mid-hide
  used `wasRevealed ? 0 : 1` and jumped a half-visible sidebar to the edge. `h0 = 1 - floatingShownFraction`.
- **#884** Reversals continue from the current value. With a hand-driven slide the state is one number
  (`floatingShownFraction`); the reverse covers the distance left at the same pace. Pointing at the still-visible part
  of a leaving sidebar brings it back (the 8 pt edge strip alone was a small target while it leaves). QA: a reversal within 0.001 of its target snaps to it (frame change < 1 pt).
- **#885** Drive the real path in tests: ⌘S through the window, mouse-moved `NSEvent`s through `window.sendEvent`
  (`pointerEventInterceptor`), the controller's own hide timer. Calling `setSidebarRevealed(false)` directly skipped the
  0.35 s timer and every hold rule.
- **#886** For a moving AppKit view, move the view's frame from a display link rather than animate the backing layer's
  transform: the layout is then the truth at every tick (hit testing, accessibility, tests reading `frame`), there is no
  model jump committed before the animation, and landing / reversing / window close are plain assignments.
  Follow-up (full suite on main 1fa019b): moving the frame changes what `sidebar.frame` means while a slide moves, so
  every caller outside the view that reads it must land the slide first. `SpaceSwipeE2ETests` /
  `testAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne` failed (hidden canvas == fresh canvas == (264,-8,…)):
  under its `.slideSidebar` hooks (`sidebarAnimationOverride = 0.4`) the reveal now really slides, and the scenario read
  the frame at once; with the old transform animation the model frame jumped at once. Not the instant path (it sets
  `floatingShownFraction` and lays out; Reduce Motion and bare-host scenarios now check the real frame both ways). The real
  gap it exposed: a swipe's start lands a collapse transition (`rootView.finishTransition()`, #480) before realigning the
  prepared preview to `sidebar.frame`, but not a floating slide, so a swipe begun during a reveal realigned the preview to
  the mid-slide frame and the slide kept moving the sidebar under the fingers. Fix: the public `finishTransition()` (swipe
  starts, window close, tests) lands both; the view's own callers (`setSidebarRevealed`, `setSidebarCollapsed`, resize, the
  collapse clock) use the private `landCollapseTransition()` so reversals still start from the current place. Tests:
  `SpaceSwipeE2ETests/testASwipeStartedMidRevealLandsTheFloatingSlide` (fails without the fix), the StartRegions scenarios
  wait for / land the reveal before reading the frame (also `testASwipeStartsInTheSidebarAndTheHeaderInEveryLayout`, which
  started failing once the header swipe's start landed the slide under it), `scenarioFloatingInstantPathMovesTheRealFrame`.
  Shown failing without the app change (BrowserRootView.swift reverted from a saved patch, no stash): "the swipe's start
  landed the reveal slide" and "the swipe's landing ends the reveal slide". With it: `tools/e2e.sh --slot 1 --wait
  -only-testing:SpaceSwipeE2ETests -only-testing:SidebarCollapseE2ETests -only-testing:SidebarLayoutE2ETests` 53 / 53, 0 data stores left.
- **#887** Diagnosing "no animation" reports: sample `layer.presentation()` (position and `transform.m41`) every
  ~40-150 ms with a 1.2 s override and print it. It separated "nothing moves" (would show a jump) from "moves, but
  invisibly" (this bug) in one run, and showed the pre-626e4df implicit animation also survived a forced layout pass.
- **#888** `CALayer.render(in:)` of the root's presentation layer draws AppKit views' layer contents in the test host
  (flipped in y, x unchanged), enough to check where ink is. Limit the compared band to where the moving view travels:
  the start page's animated mark changes between captures. QA (extends #886-#888, block full): interruptions mid-slide (resize, width, side flip, anchored card, history card, ⌘S twice, window ordered out / closed) are cheap to test on the real clock with a 1 s override and one `assertFloatingConsistent` (no slide, no link, flag == visibility == frame); all held.
- **#889** `SidebarCollapseE2ETests/testCollapsingDuringASwipeAndWithOverlaysCommandBarFindBarOrPeekOpen` failed once in
  three area runs (presentation x 260 vs model 8 for the page container after a held collapse with the Command Bar open)
  and passed 2 / 2 alone: some implicit animation context can still catch the container's frame change (#430 / #460
  family). Not caused by the floating slide (it never touches the container); left for the area owner. QA: 5 / 5 alone; see Verification.
