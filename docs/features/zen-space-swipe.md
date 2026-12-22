# Zen-style Space swipe (lessons #620-#625)

Owner's report: "The two-finger swipe between Spaces just got even worse. It's literally harder to do now and I can't do it consistently. I think this is something Zen Browser does really well, if we can find a way to replicate their behaviour." (real MacBook trackpad, installed Release build).

## What Zen does
Sources: `zen-browser/desktop` (GitHub, default branch, read 2026-12-05) and Firefox's `widget/SwipeTracker.cpp` (`mozilla-firefox/firefox`, `main`). Line numbers are of the files as read then.

**Zen does not read raw scroll deltas.** It listens for Gecko's swipe events and lets Gecko's own `SwipeTracker` turn the scroll gesture into them.
- `src/zen/spaces/ZenSpacesSwipe.mjs:32-38,52-54,79-83`: `MozSwipeGestureMayStart / Start / Update / MozSwipeGesture / End`, registered in the capture phase on `gNavToolbox` (the sidebar + toolbars column). Nothing is attached to the page, so over the page the same gesture stays history navigation.
- `:113-139` `MayStart`: refused inside the floating urlbar, the Spaces button and the downloads list; otherwise, for a left/right gesture, `preventDefault()` and `allowedDirections |= LEFT | RIGHT`. Every horizontal gesture starting over the column is therefore Zen's, with no "is there a Space that way" test (`zen.workspaces.wrap-around-navigation` is true by default in `prefs/zen/workspaces.yaml`, so there is no end of the list).
- `:155-192` `Start`: finishes the previous switch animation (`finishSwitchAnimations`), resets state, reads `zen.workspaces.swipe-actions.delta-multiplier` (100).
- `:194-243` `Update`: `event.delta` (Gecko's cumulative gesture amount) x 100 translates the Space strip, damped near the strip's ends (`forceMultiplier = 1 - |translateX| / (stripWidth x 4.5)`, applied only when above 0.5). So Zen's strip moves **less** than the fingers (gesture amount 1.0 = 550 pt of travel is a ~100 px translate before damping); it is not a 1:1 follow.
- `:269-294` `MozSwipeGesture` fires **only on success** (Gecko decides); Zen then calls `changeWorkspaceShortcut(±1)`, a 250 ms animation (`zen.workspaces.switch-animation-duration`, 250).
- `:29-30,62-71`: Zen overrides Gecko's thresholds per event: `SUCCESS_THRESHOLD = 0.25`, `SUCCESS_VELOCITY_CONTRIBUTION = 0.5` (Gecko's default contribution is 0.05).
- `src/widget/SwipeTracker-cpp.patch:9-36` and `src/zen/spaces/nsZenSwipeOverrides.cpp:14-32`: with a consumer threshold set, the amount is not clamped to the gesture's direction, the "fingers moved away at lift-off" abort is skipped, and success is `amount x target + velocity x target x contribution >= threshold`.
- `prefs/zen/macos.yaml:35-37` + `src/widget/cocoa/nsCocoaUtils-mm.patch:5-12`: `zen.widget.macos.override-system-swipe-gestures` (true) makes Gecko consider a swipe even when macOS "Swipe between pages" (`isSwipeTrackingFromScrollEventsEnabled`) is off.

**Gecko's `SwipeTracker`** (what actually measures the gesture):
- `widget/cocoa/nsCocoaUtils.mm:1621-1635`: a swipe is only considered for a scroll event with phase `.began`, precise deltas and `isSwipeTrackingFromScrollEventsEnabled`. Gecko does **not** use `-[NSEvent trackSwipeEventWithOptions:...]`; it tracks the scroll events itself.
- `SwipeTracker.cpp:283-303` `CanTriggerSwipe`: only on the gesture's START event, and only if |x| > 8 x |y| for a touchpad (about 7 degrees from the horizontal). Decided once on the first movement.
- `:128-136`: `delta = -displacement.x / scale / widget.swipe.pixel-size`; the pref is **550** on macOS (`modules/libpref/init/StaticPrefList.yaml:22226-22232`). Gesture amount 1.0 = 550 pt of finger travel. Success amount: `kSwipeSuccessThreshold = 0.25` (`:22`) = **137.5 pt**.
- `:139-143` velocity = the last event's delta / its elapsed time (at least 8 ms): one event, not a window. The END event does not update it (a pause before lifting keeps the last velocity). `:94-97` success = `amount + velocity x contribution >= 0.25`; `widget.swipe.success-velocity-contribution` 0.05, `velocity-twitch-tolerance` 1e-7 (Gecko aborts on any lift-off reversal; Zen's patch removes that).
- `:158-165`: an unsuccessful gesture is shown no further than 0.999 x threshold; `:189-250`: the rest is a spring (`kSpringForce = 250`) from the release speed.
- Momentum: Gecko's END is the fingers lifting; the momentum events that follow do not belong to the swipe (`mEventsHaveStartedNewGesture` ignores a new gesture's events, `:110-121`).

**In practice (Zen's numbers as a rule of thumb):** `travel + 0.5 x speed >= 137.5` (points, points per second). 30 pt needs 215 pt/s; 100 pt needs 75 pt/s; 137.5 pt always switches. Zen's own swipe is therefore mostly a velocity gesture, and it starts from a 7-degree window but reliably, because Gecko hands a mis-shaped start back to the page instead of anything breaking.

## What it did before (56142a4) and why it was "harder / inconsistent"
`SpaceSwipeTracker` rules: claim after 8 pt on the larger axis if |x| >= 1.15 |y|, **otherwise the gesture is the list's for its whole length**; commit at 28 % of the width (max 90 pt) or a flick of 10 % of the width inside the last 0.12 s with >= 5 % travelled; events are only taken when the gesture's `.began` is over the sidebar.

I could not measure a real trackpad. These are the mechanisms found in the code, each reproduced with a recorded sequence (`ZenSpaceSwipeE2ETests`):
1. **A noisy start was final.** Fingers settle with a few points of vertical drift. A start of (x 3, y 9) after 8 pt was rejected for the whole gesture, however sideways the rest was (`testAWanderingStartStaysOpenAndBecomesASwipe`). Synthetic population (400 sideways swipes, 90-200 pt, 0.15-0.4 s, 0-7 pt of vertical noise in the first three events, fixed seed): old rules claimed 369 (92 %), new rules 400. The real distribution is unknown; the point is the shape of the failure: identical hand motions randomly do or don't work.
2. **Medium-pace swipes cancelled.** 66 pt (26 %) in 0.4 s: not past 28 %, and the last 0.12 s moved 20 pt (< 25 pt): cancelled by the old rules, switches under Zen's rule (66 + 0.5 x 165 = 148). Same for 45 pt in 0.2 s.
3. **The flick window measured against the END event's time**, so fingers that rest 0.12 s before lifting counted for nothing (kept, correctly: a rest is not a flick) but also a slow-ish last 0.12 s (decelerating hand) had to carry 25 pt.
4. **Averaging hid a lift-off reversal** (new code, found while testing: #623).

"Even worse after the last round": the smoothness round (#470, #510) tightened nothing in the thresholds (8 pt / 1.15 x is more lenient than the 6 pt / 1.5 x before), so I found no regression in the decision code itself; the symptoms owner describes are what 1 and 2 produce on a noisy start. This is an inference from code and synthetic data, not a measurement. Checked and ruled out: `SidebarView.press` / `dragState` staying set after a click (rows select on mouse-up, `endPress` clears it), `rootView.overlay` left behind, the sidebar `NSScrollView` taking the event first (the window's `pointerEventInterceptor` runs before any view).

## What changed
`Features/Sidebar/SpaceSwipe.swift` is now two layers:
- **`SpaceSwipeModel`** (struct, no AppKit): `feed(SwipeSample) -> Result(consumed, progress, finish, claimedDirection)`. `SwipeSample` = (dx, dy in the fingers' direction, phase `began / changed / ended / cancelled / momentum / momentumEnded`, time). Tests feed recorded sequences straight in.
- **`SpaceSwipeTracker`** (same public surface as before): `SpaceSwipeTracker.sample(for: NSEvent)` maps a scroll event (inverted direction, line deltas x10, phase vs momentum phase, `mayBegin` / plain wheel -> nil) and the tracker drives `SpaceSlideController` from the model's answers. New hook `onClaim(direction)` (before the first progress).
- `SpaceSlideController.onTargetChosen(UUID)`: called whenever a preview for a target Space is built (swipe, click or command), before anything is shown. Stream D can start preparing there. The model/tracker/slide split is otherwise unchanged; `SpaceSlide.swift` keeps its one-progress structure.

### Before / after
| | Before | After |
|---|---|---|
| Where it starts | `.began` over the sidebar frame, nothing else open | unchanged (Zen: the sidebar column only; the page keeps its back / forward swipe: WebKit's until 2026-12-13, Aere's `HistorySwipeController` since). A gesture that began over the page is never ours, even if it later crosses the sidebar |
| Claim | after 8 pt, |x| >= 1.15 |y| | same test at any event up to the budget |
| Rejected (list's) | any gesture not claimed at the first 8 pt | clearly vertical: |y| >= 10 pt and |y| > 2 |x|; or the larger axis reached 24 pt without a claim. Ambiguous starts stay open and the list keeps getting the events meanwhile |
| Commit | 28 % of the width (<= 90 pt), or 10 % of the width in the last 0.12 s (>= 5 % travelled) | 28 % (<= 90 pt) at any speed, **or** Zen's `travel/550 + 0.5 x speed/550 >= 0.25` with at least 20 pt of travel |
| Speed | sum over the last 0.12 s before the END event | the same window, divided by the time actually covered (>= 40 ms); plus a 0.05 s window for a lift-off pull-back |
| Lift-off reversal | ignored | fingers moving back at more than 250 pt/s in the last 0.05 s cancel (Gecko cancels on any reversal; Zen removes it; this is the middle) |
| Momentum | swallowed until its end event | same, and a momentum event later than 2 s after the gesture ended is not swallowed (a lost end can no longer eat a later gesture's events) |
| Edges | x0.25 rubber band, snap back | same (Zen wraps around instead: owner decision below) |
| Follow | 1:1 | 1:1 (Zen follows less than 1:1; kept, it is the smoothness round's look) |
| Settle | `AereMotion.Timing` tokens, release-speed based | unchanged |

Why not AppKit's `trackSwipeEvent(options:dampenAmountThresholdMin:max:usingHandler:)`: it must be started from the `.began` event, which usually carries (almost) no movement, i.e. before the direction can be known; it works only while the system setting "Swipe between pages" is on (Zen and Gecko both bypass that); its thresholds and rubber band are the OS's and cannot be set; a handler cannot be driven with synthetic events (nothing about it could be tested). Gecko, which has a team on this, tracks the scroll events itself for the same reasons. (From Apple's documentation as remembered and Gecko's source; not tried here.)

Why 20 pt minimum for a switch by speed (Zen has none): the existing Reduce Motion test brushes 18 pt in a few events (> 500 pt/s); Zen's formula would switch there. 20 pt is 8 % of a default sidebar (the old floor was 5 % = 12.6 pt together with 25 pt in 0.12 s).

## Tests
`ZenSpaceSwipeE2ETests` (21, `Suite/`): recorded sequences are data (`swipe(travel:seconds:hz:curve:driftY:startY:rest:pullBack:)`, `momentum(after:speed:...)`, 120 Hz of 1-15 pt events; event times set explicitly so speeds are exact).
- Model: slow drags past / short of the distance; speed helping distance (30 pt in 60 ms, 66 pt in 0.4 s switch; 16 pt twitch does not; 24 pt in 50 ms does); resting before the lift; pull-back at lift-off vs a small twitch; `.cancelled`; both directions and both edges (rubber band 0.25, release progress); vertical = list's with not one event taken; 3:1 claimed in the first events; wandering start claimed late; 45 degrees rejected at the budget; momentum swallowed exactly once, one finish, expiry after 2 s; a list's momentum left alone; lost end then fresh gesture.
- Metrics (printed, `ZEN-SWIPE-METRIC`): start-noise population old vs new (400: claimed 369 -> 400); outcome table of eight paces old vs new (only 66 pt in 0.4 s differs: cancelled -> next; the others agree).
- Real `NSEvent`s through `window.sendEvent` with controlled timestamps: a recorded flick (hooks `onClaim` / `onTargetChosen`, 1:1 follow, settle, one switch, its momentum tail, a late tail), distance / speed / spring back, where it may start (page card, vertical over the sidebar, the same swipe over the sidebar), wandering start, inverted direction, both edges with the snap back, a key landing the settling slide once (#510), a lost end, two swipes in a row.
- Old tests: none changed (the brush of 18 pt in `AdversarialSpaceSwipeE2ETests.testReduceMotion...` is why the 20 pt floor exists). Re-run green: `SpaceSwipeSmokeE2ETests` (4), `InteractiveSpaceSwipeSmokeE2ETests` (14), `AdversarialSpaceSwipeE2ETests` (17), `SidebarLayoutSmokeE2ETests` (7), `AdversarialSidebarLayoutE2ETests` (10), `MotionTokensSmokeE2ETests` (8), `AdversarialFasterMotionE2ETests` (17), `AdversarialSmoothSidebarE2ETests` (21).

## Not verified on a real trackpad
Everything about feel: the real event rate and size, how often a real start is outside the 41 degree claim but inside the budget, whether events that go to the sidebar list during an open start scroll it noticeably (the list sees them; a few points at most), real momentum sequences and their timing relative to `.ended`, 120 Hz settle, Magic Mouse. The claim / budget numbers (8 / 1.15, 10 / 2, 24 pt) and the 250 pt/s retreat speed are my choices, not Zen's. Nothing was run on the owner's desktop.

## Owner decisions
- Wrap around at the ends like Zen (`zen.workspaces.wrap-around-navigation` default true) instead of the rubber band? Not done.
- Start the swipe over the page too (when WebKit has no history to go back/forward)? Not done: it would fight WebKit's own gesture.
- Zen follows the fingers about 1:3 and animates a fixed 250 ms switch on success; Aere follows 1:1 and continues from the fingers' speed. Kept.


## QA findings (QA pass, `AdversarialZenSwipeQAE2ETests`, 6 tests, lessons #626-#631)

Checked against the review concerns; every number below is from the test host (no GPU compositing, no real trackpad).

| Concern | Finding | Evidence |
|---|---|---|
| Does a swipe start at all in every layout? | Yes for every visible part of the sidebar frame. The window's `sendEvent` hands the scroll event to `handlePointerEvent` before any view, so what is under the pointer (list, favorites grid, Space dots, address pill, header buttons, mini-player, new-tab button, profile selector, a scrolled list, the right-hand sidebar) is irrelevant. Collapsed: a hidden sidebar cannot start one (its frame is past the window edge); a revealed floating sidebar can, and stays revealed while it runs and after it lands | `testASwipeStartsOverEveryKindOfSidebarSubview` (8+ regions), `testAScrolledLongListAndTheRightHandSidebarStillSwipe`, `testSwipeOnTheFloatingSidebarKeepsItRevealed` |
| `.mayBegin` or `.began` decides? | `.began` (position and the gate). `.mayBegin` returns no sample and is never consumed; a `mayBegin` over the page followed by a `began` over the sidebar is decided by the `began` | `testMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar` |
| Zero-delta `began`, small real-shaped steps | Claimed after the first ~8 pt of real movement (4 pt per 120 Hz event, 2 pt of drift in the first three) | same test |
| New swipe over a slide that is still settling | The settling slide lands first (`finishNow` at `began`), the new gesture is claimed from rest at fractions 0.1 / 0.5 / 0.9 and takes the next Space; the fingers may be on the preview sidebar | `testANewSwipeOverASettlingSlideLandsItAndStartsFromRest` |
| Did the smoothness round add a gate that makes it harder? | No. `git show b77a085` (M13a) vs now: the start gate (`overSidebar`, no overlay, no Command Bar, `press == nil`, `dragState == nil`, not single-Space incognito) is identical; the smoothness round added only `finishNow()` / `finishTransition()` at `began`. What it did change for the hand: a swipe that does not pass the commit now visibly drags the sidebar and springs back, where M13a switched or did nothing. That, together with the old claim rule (#620) and commit rule (#621), is the likely feel of "harder" |
| Cost of the claiming event (main thread) | 30 pinned + 30 Today tabs in the target Space: first claimed event 28.5 ms with warming off (sidebar preview + colour overlays, the same as before D); with D's warming on 48-52 ms when the neighbour had not been woken (the `onClaim` wake 21 ms + preview 31 ms) and 39.5 ms when it was already warm (preview 28 ms + attaching the loaded page ~11 ms). All other events 0.03-0.07 ms. About 2-3 frames at 60 Hz at the start of the gesture | `testMetricClaimEventCostWithThirtyPinnedTabs`, `ZEN-SWIPE-QA-METRIC` lines; the attach itself is 0.7 ms (`testMetricAttachingTheLivePageToTheCard`), the rest is layout of the loaded page |

Nothing in the decision model needed changing. Left alone on purpose: starting a swipe from the collapsed sidebar's edge strip, from the header or over the page (see owner decisions).

### Not verified on a real trackpad (adds to the list above)
A stale `SidebarView.press` (a mouse-up lost for a row press) would refuse every swipe until the next click; nothing in the code leaves one behind (`beginPress` is paired with `endPress` in every row's `mouseUp`, `startSystemDrag` clears it), but a real mouse-up lost to a menu or an app switch was not tried. If the owner still cannot start swipes, the first thing to check is a swipe right after clicking a row. Real event spacing and size, 120 Hz settle, the 40-50 ms claim stall as a felt jump (the first progress is accumulated over the stalled events, so the slide may start a few points in), momentum shapes.


## Claim cost (follow-up, lessons #632-#634, #674)

Owner: the swipe is still "harder to do, inconsistent" on the real MacBook (Release build). The QA run above measured the one scroll event that claims a swipe at 28-52 ms of main thread; every other event is < 0.1 ms. A stall of two or three frames exactly when the fingers start moving shows as a sidebar that is late and then jumps. I could not measure the Release build on hardware, so this removes the one cost found, not a proven cause of the owner's report.

### What the claim did
`SpaceSlideController.buildPreview` built, inside the event: the next Space's `SidebarView` (all visible rows, favorites, dots, address pill), two `SpaceLookOverlayView`s, then added them to the window, then (warming on) put the woken page in the card. Broken down (test host, Debug, `lastBuild` / `SWIPE-CLAIM-METRIC`):

| rows in the target | inputs + key | make (rows + overlays) | attach to window | page into card |
|---|---|---|---|---|
| 10 (5 + 5) | 0.1 ms | 9-11 ms | 1.5-1.8 ms | 0.6 ms |
| 60 (30 + 30) | 0.2 ms | 26-37 ms | 5.5-5.9 ms | 0.6 ms (0.8 loaded fixture page) |

(The 21 ms page `wake()` of the QA numbers only happens when the neighbour was not warmed; the 1.0 s neighbour warming covers the common case and was kept unchanged. The QA's 11 ms for the loaded page's attach did not reproduce with a fixture page: 0.8-2.5 ms here.)

### What changed
- `BrowserShell/SpacePreviewPreparation.swift`: a stock of at most two previews per window (the Space before / after the current one). Built by `SpaceSlideController.prepareNeighbours()` 0.3 s (`SpaceWarming.previewPrepareDelay`) after the last `reloadSidebar` (workspace change, Space switch, colour preview), layout change of the sidebar frame / window size (`BrowserRootView.onPreviewInputsChanged`), appearance change, layout setting change, or an aborted / cancelled slide; debounced, so a burst builds once and nothing runs while idle. Not built with one Space, in a hidden or miniaturized window, under memory pressure, or while a slide runs.
- The stock's views are already in the window, hidden (`SlideClipView.isHidden`), because attaching ~500 row views was 5.5 ms alone. The claim (`buildPreview`) validates the stock, sets the clip frame, unhides it and adds the two overlays to the sidebar and bezel. A swipe that lands switches Space; the switch's `reloadSidebar` schedules the next stock, so a second swipe soon after finds both sides ready.
- Never stale: the stock carries a `PreviewKey` (everything it was built from, rows as an Equatable snapshot). At the claim the key of a build made at that moment is compared; if different, the stock is discarded and the preview built on the spot (old path). A missed invalidation can therefore only cost speed, not correctness. Click / command slides (`start(to:)`, any Space) use the same lookup, so a dot click to a neighbour uses the stock too.
- Window close: `discardPrepared()` (also cancels the pending build); the views are freed with the window (`testNothingLeftBehindWhenTheWindowCloses`).
- Under the XCTest host it is off unless `SpaceWarming.preparesPreviewsUnderTests` (like warming); the 132 tests of the swipe / layout classes also passed with it forced on by default (temporary run, reverted).

### Before / after (test host, Debug; `SWIPE-CLAIM-METRIC`)
| claim event | before | after |
|---|---|---|
| 10 rows | 10.0-11.8 ms | 0.4 ms (1.1 with a warm page) |
| 60 rows | 31.4-37.6 ms | 0.9 ms (1.4-1.6 with a warm page) |
| 60 rows, real loaded neighbour page | 56.1 ms | 7.4 ms (attach 3.3, page 2.5, the rest the hook that wakes the tab) |
| every other event | 0.06 ms | 0.06 ms |

Test budget: stock claim < 8 ms (60 rows, no page), < 14 ms with a loaded page (one 60 Hz frame is 16.7 ms); measured 0.9 and 7.4, so 8x and 2x headroom for a loaded machine. Debug numbers; a Release build is faster for the row building but I did not measure it.

### Idle cost of the stock (60 rows each)
Both previews: 1062 views, malloc heap +7.6 MB, built in ~35-70 ms total (once per change, 0.3 s after the last one, off the gesture). No timer is pending afterwards, no display link, no rebuild while idle (`testAtMostTwoStocksNoneWithOneSpaceAndNothingWhileIdle`: 1.5 s quiet, builds unchanged, `prepareWork == nil`). `PerformanceBudgetE2ETests` passes (preparation is off in it, as in all tests by default; the budgets it covers don't involve a second Space).

### Tests (`SwipeClaimCostE2ETests`, 13)
Claim cost before / after (10 and 60 rows, with and without a warm page, budget asserted), loaded-page claim, stock used when nothing changed, stale-never for 9 content changes (tab opened / closed / pinned, selection, folder, Space renamed, Space colour, Space added, a dot's name) and 4 layout changes (sidebar width, sidebar on the right, window resized, Easel button): in each the stock is discarded and what is shown equals a fresh build's views, ids, labels, values and look; Space switch moves the stock to the new neighbours; at most two stocks, none with one Space, no work while idle, a burst builds once; hidden / click-through / ids prefixed `preview.` until shown; real-event swipe switches from the stock, the next stock is built after landing, the second swipe uses it; a spring back keeps the next swipe ready; Reduce Motion uses the stock; nothing left after the window closes.

### Not verified on real hardware
Whether the 30-50 ms claim stall was what the owner feels (this removes it from the test host; the real Release timing of row building, view attach and CA commit was not measured, nor the real trackpad event stream). Real idle memory per window in the Release build. A collapsed (floating) sidebar: its frame origin differs hidden vs revealed, so a stock built while it was hidden has another `sidebarOrigin` and is rebuilt at the claim (old speed) until the next build 0.3 s after it is revealed; not fixed. The loaded-page claim still costs ~7 ms (page attach + the claim hook waking an unwarmed tab, 21 ms when not warm); deferring the page's attach one run-loop turn was not done because the #660 tests expect it in the same turn. If "harder to start" persists after this, the next suspects are the decision thresholds, not the claim.

### Wrapping (round 3)
Like Zen, the Spaces form a loop: fingers left at the last Space go to the first, fingers right at the first go to the last. With two Spaces both directions lead to the other one and it comes in from the side the fingers move toward. Only a window with a single Space still rubber-bands (x0.25, snaps back). The decision model is unchanged (`hasTarget` is now true for any window with 2+ Spaces); see "Wrap-around and full-width push (round 3)" in instant-space-switch.md.

## Where a swipe may start (round 3)

Owner's decision: a Space swipe may also start from the header, the outer edge round the page card and, with the sidebar collapsed, the edge on its side; a two-finger swipe over the page card itself stays WebKit's back / forward swipe (and the page's horizontal scrolling). Lessons #690-#694.

### Regions
`BrowserWindowController.swipeStartRegion(at:)` takes the event's place in the root view at `.began` (never `.mayBegin`). The gate around it is unchanged: no overlay card (a Peek counts), no Command Bar, no row press, no drag, not a one-Space incognito window.

| region | where | docked left / right | collapsed left / right |
|---|---|---|---|
| `header` | the header (traffic lights, toggle, back / forward / reload) while shown. It lies inside the sidebar column in every layout, so it is never outside the sidebar | yes | yes, while the floating sidebar is revealed |
| `sidebar` | the sidebar column; the floating sidebar while revealed | yes | yes, while revealed |
| `outerEdge` | everything of the window outside the page card's settled rect (except the docked Agent pane): the Space bezel's 8 pt ring and the gap, on all four sides, including the card's checker-shadow strip (right and bottom) | yes, 4 sides | yes, 3 sides |
| `edgeStrip` | the outer edge on the sidebar's side (`floatingEdgeZone`, 8 pt: as wide as the reveal strip) with the sidebar collapsed and not yet shown | n/a | yes |
| `agentPane` | the docked Agent pane (2026-12-22): its gestures scroll the chat, never a Space swipe, and never the page's back / forward | **no** | **no** |
| the page card | web page, Split View panes, Easel canvas, Note editor, find bar / zoom indicator / notices on the card, the card's margins | **no** | **no** |

- Strip width: 8 pt, the outer edge, not more. A wider strip would take part of the card's left (or right) margin, where a back swipe over the page may start; the owner's rule is "over the card: no swipe". On a trackpad an 8 pt target is small; in the real app the pointer at the edge also reveals the sidebar within 0.15 s, after which the whole sidebar is the region. If the owner wants the strip wider, the cost is a few points of page margin that would no longer do back / forward.
- A click-drag on the edge still drags the window (`WindowEdgeDrag` takes mouse events, the swipe takes scroll events with phases); a double click and resizing are untouched.
- Ownership: a gesture that began over the page card is the page's for its whole life, even when the fingers wander over the sidebar or the edge (`spaceSwipe.reset()` leaves the tracker idle, later events are not used). A gesture that began in a region stays the swipe's wherever the fingers go, as before. Momentum belongs to the swipe that owned the gesture.

### What the floating sidebar does
- Swipe from the edge strip, sidebar hidden: nothing is revealed. The card pushes with the fingers, the bezel ring blends, the sidebar's preview slides off-screen (it is where the hidden sidebar is). A mouse-moved event into the strip mid-swipe does not reveal (it would land the swipe through `onWillChangeSidebar`). After the switch the sidebar is still hidden.
- Swipe from the revealed floating sidebar (or its header): works as docked. The hide timer cannot take the sidebar away while the swipe is tracking or settling (it re-arms every 0.35 s), and it slides out 0.35 s after the swipe has settled if the pointer is not over it.

### Card travel
The card follows the fingers 1:1 (instant-space-switch.md, "Wrap-around and full-width push"): its contents move the finger travel in points, the same as the sidebar's contents, up to one card width; a 90 pt commit pull shows the page 90 pt across.

### Claim cost from the edge (`SWIPE-CLAIM-METRIC`, test host, Debug, 3 Spaces x 60 rows)
| case | before | after |
|---|---|---|
| stock built with the sidebar hidden, claimed from the edge strip (hidden) | 0.44 ms, stock | 0.34 ms, stock |
| stock built hidden, pointer reveals the sidebar, claimed from the sidebar | **34.66 ms, rebuilt** (stock refused: key held the sidebar's origin) | 0.34 ms, stock, nothing built |
| revealed then hidden again | two new stocks scheduled per move | none (geometry holds no position) |

Cause and fix: lesson #692. The overlay realignment is two assignments at the claim; `testAStockBuiltForTheHiddenSidebarIsRealignedToTheRevealedOne` proves the realigned overlay equals a fresh build's, and `SwipeClaimCost` checks it for every layout change.

### Tests (`SpaceSwipeStartRegionsE2ETests`, 11)
Real phased scroll events through `window.sendEvent` (mayBegin, began, changed, ended, momentum).
- The outer edge on all four sides in docked left / right and collapsed left / right switches the Space; the strip's region is reported as `edgeStrip`; nothing is revealed.
- Header and sidebar in all four layouts (the collapsed ones after a pointer move to the edge revealed the sidebar), plus the edge with the sidebar shown.
- An edge swipe with momentum: all events used, one Space not two.
- Web page docked and collapsed-right: no region, tracker used 0 events, no switch, and the page received the events (JS `wheel` deltaX sum and `scrollX` grew, then a rightward gesture reached it too). A page with history: the swipe used 0 events of a rightward gesture and the page saw it; WebKit's own back swipe cannot be driven by synthetic events in the test host, so the history change itself is not asserted.
- Split View panes (both), an Easel (it panned), a Note: no swipe. A Peek and the profile switcher: no swipe from the card, the edge or the sidebar.
- Ownership both ways (page-then-sidebar / page-then-edge never switches; edge-then-page does).
- Floating sidebar: no reveal mid-swipe, held while the swipe is down and gone after it.
- Claim cost from the edge strip hidden and from the revealed sidebar (stock used, nothing built); stock realignment.

### Not verified on real hardware
Real trackpad feel of 8 pt as a target; whether WebKit's real back / forward swipe (which needs the real gesture stream, `NSEventTypeSwipe` / `trackSwipeEvent`) behaves as before next to the new regions (Aere's tracker does not look at gestures that start over the card, and the card margins are page), including near the card's edge where the swipe now starts one pixel outside it; a pointer resting at the edge in the real app (the tracking area reveals the sidebar before the swipe); real compositor cost of a card pushed 1:1 by the fingers (smaller moves than before, so not worse).



## QA findings (round 3)

`AdversarialSpacePushQAE2ETests` (19 tests), lessons #695-#698. Real faults fixed, each with a test:

| # | finding | before | after |
|---|---|---|---|
| 695 | card froze at the sidebar's width while the fingers went on, then jumped to full width on release | 490 pt pull: card at 252 pt; release landed in one turn | card at 490 pt (`SpaceSwipeTracker.travel`); release settles over the card's whole remaining distance, both ways (release / cancel) |
| 696 | a loading target page sat on WebKit's default (30, 30, 30) in Light and Dark | dark band on a light card until first paint | the face colour stands behind it (255,253,248 / 29,29,27) |
| 697 | blank face was always the card colour; an Easel and the start page are on the paper | step of 8-9 levels at landing | face per target: paper for Easel / empty Space, card otherwise; 0 levels |

Checked and fine (tests): Dark has no bright pixel at 0.05 ... 0.99 of a click push, held, settle fractions and landing; a Space's own colour (opposite mode) does not tint the card; reversals through zero with 3 Spaces (four in a row) put the first target's page back and place the other; a pull of 4 x the card width is clamped to the card; momentum after release switches once; deleting the wrapped neighbour mid swipe ends cleanly (and 2 Spaces left still push); a Space added mid push does not redirect it; two Spaces in different profiles push and switch the profile; a page shown in another window is never taken (the face comes in, the other window keeps it); an incognito window with two Spaces wraps; a swipe starts over the traffic lights, the address pill and the header; the notice and find bar over the card start nothing; Little Arc's panel is not a `BrowserWindow`; a 30-frame click push and 30 swipe events run 0 root layout passes and resize no web view.

### Split View and Easel targets: why the real view is not pushed
Not done, on purpose. (1) Split View: `previewableItem` excludes split members, so none of the group's tabs is warmed; to push real panes up to four tabs would be woken per swipe (cost and memory the owner's M17 budgets don't have), and a second `SplitContainerView` would have to own the tabs' notices, focus and dividers and hand them back at landing without a reload. Today the panes appear at landing over the paper face (`PUSH-QA-LANDING` Light split: (255,253,247) then page green). (2) Easel / Note: a second canvas or editor of the same document would be two live editors that both save, and building a canvas per swipe costs the lazy-card build. The blank face now has the target's own base colour, so only the content pops in. If the owner wants Split View panes pushed, warm the group's tabs and add a read-only picture of the panes (snapshot) rather than a second live container.

### Not verified on real hardware
How the 8 pt edge strip feels with a real pointer (the tracking area reveals the sidebar on the pointer's move into the strip; from then on the whole sidebar is the region, tested with synthetic events); real compositor cost of two full-card layers moving 1:1 with a long pull; a mini-player over the sidebar (covered by `AdversarialZenSwipeQA`; not visible in this class's fixtures); real WebKit back / forward swipe next to the new regions.

---

## Zen parity round (2026-12-07)

Owner report: *"The swipe behavior from sidebar to move from one profile to the next is still inconsistent, and I have a sneaky suspicion that when a two finger swipe goes through, if it has any vertical motion it doesn't get recognized as a real swipe to a profile"* — and confirmed switching to **Zen's full approach** (recognition, commit physics, damped ~1:3 drag preview + fixed 250 ms commit animation + haptic threshold tick, and non-phased mouse wheel switching).

### Root causes diagnosed & fixed
1. **Scroll-blind hair-trigger vertical rejection:** `SpaceSwipeModel.decide()` previously rejected permanently at `ay >= 10 && ay > 2 * ax` or `max(ax, ay) >= 24`, even over non-scrollable sidebar areas (`header`, `outerEdge`, `edgeStrip`, outside `scrollView`, a short non-overflowing tab list, or a list already pinned at its top/bottom scroll boundary).
   - Added `SidebarView.canScrollVertically(deltaY:)` and `SidebarView.clampScrollPositionIfNeeded()` (plus `scrollView.horizontalScrollElasticity = .none`).
   - Non-scrollable regions never reject for vertical motion (45–60° wrist-arc diagonals and early vertical settle noise claim cleanly once meaningful horizontal motion appears).
   - Over a genuinely scrollable list, vertical rejection is widened (`verticalDistance = 48`, `decisionBudget = 56`) with a recent-window recovery (`24 pt` / `0.12 s`) so early vertical drift followed by horizontal motion recovers cleanly while sustained vertical scrolls stay the list's.
2. **Zen commit physics (`SpaceSwipe.swift`):**
   - Ignored `.stationary` scroll events (previously fell into `.changed` with `dx = 0`, diluting speed).
   - Stopped appending zero-`dx` samples (including `.ended`) to `recent`, computing velocity over the last moving samples (`lastMove - oldest.time`, while still returning 0 after a genuine `>= 0.12 s` pause) so 30–50 ms trackpad lift-off lag no longer cuts velocity by 2–3×.
   - Removed the `retreatSpeed` lift-off abort (matching Zen's `SwipeTracker-cpp.patch`).
   - Lowered `minimumTravel` from `20 pt` to `5 pt` so quick momentum-heavy flicks trigger on Zen's formula (`travel/550 + 0.5 × speed/550 >= 0.25`).
   - Emits `thresholdCrossed` on state flip and fires `NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)` (skipped under `isXCTestHost`, testable via `onThresholdCrossed`).
3. **Zen damped ~1:3 drag preview & fixed 250 ms switch animation (`SpaceSwipe.swift`, `SpaceSlide.swift`):**
   - `SpaceSwipeModel.dampedPreviewProgress(travel:width:)` maps finger travel through a smooth, odd-symmetric, asymptotically bounded ~1:3 preview curve (`previewMaxFraction = 0.65`, overflow-safe via `previewMaxFraction / (1 + maxShift / rawShift)`), with tighter `rubberBand = 0.25` resistance on single-Space windows.
   - Both sidebar and page card shift by that damped preview during dragging; on commit, `SpaceSlideController` runs a fixed `0.25 s` (`commitSwitchSeconds`, matching Zen's `zen.workspaces.switch-animation-duration = 250`) settle animation (instant under Reduce Motion, testable via `animatesUnderTests` / `lastAnimationDuration`); on cancel, springs back smoothly to `0`.
4. **Zen non-phased mouse wheel switching (`SidebarLayoutCommands.swift`):**
   - Non-phased horizontal mouse wheel (`phase.isEmpty && momentumPhase.isEmpty`, `|dx| >= |dy|`) and `Ctrl`+vertical mouse wheel over any valid `swipeStartRegion` switch Spaces with a `200 ms` cooldown (`SpaceSwipeTracker.wheelCooldown`), landing any in-flight slide first so consecutive switches step cleanly.
5. **Lockout & edge-case fixes + opt-in logging:**
   - Added `SidebarView.clearPress()` on `windowDidResignKey`, `reloadSidebar`, and `performSwitch` so a lost `mouseUp` cannot permanently lock out swipes.
   - `rootView.isSpaceSwipeActive` checks `spaceSwipe.isActive` (includes `.undecided`), preventing a revealed floating sidebar from hiding mid-gesture.
   - Missing-`.began` `.changed` events over valid regions recover cleanly via `recoverChangedWithoutBegan(_:)`, while page-originated gestures call `rejectGesture()` so crossing onto the sidebar never hijacks a page scroll.
   - Opt-in diagnostic logging via `AERE_LOG_SWIPE=1` (`SwipeLog`).

### Not verified on real hardware
Real MacBook trackpad HID event stream and tactile feel, physical mouse horizontal / `Ctrl`+vertical wheel feel, physical Taptic Engine actuation (`NSHapticFeedbackManager` is skipped under `isXCTestHost`), and live 120 Hz GPU compositor frames. Launch with `AERE_LOG_SWIPE=1` to inspect raw trackpad streams if further tuning is desired.
