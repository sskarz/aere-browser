# Instant Space switch (lessons #660-#666)

Owner's report: "When swapping between Spaces, the page takes half a second to render after the swap. Please make this smooth, like Zen, where it just switches seamlessly." (real MacBook, installed Release build; swipe, Space-dot click and Command Bar "Switch to Space" all count).

## Cause (measured, test host)
`INSTANT-SWITCH-METRIC` lines from `InstantSpaceSwitchE2ETests` (plain switch, ms from `switchToSpace` to the page loaded / the web view's first presentation update / a requestAnimationFrame in the page; fixture page on loopback):

| Target tab before the switch | loaded | presented | rendered |
|---|---|---|---|
| loaded, hidden 1 s | 9 | 28-32 | 29-33 |
| loaded, hidden 20 s | 5-10 | 14-23 | 15-24 |

(2026-12-06 test consolidation: the suite now measures this row after 6 s hidden, metric `loaded-hidden-6s`, not 20 s; no timer acts between 6 and 20 s with warming off. The numbers above are from the 20 s run.)
| hibernated | 167-177 | 178-182 | 178-182 |
| never woken this launch (restored) | 81-165 | 98-182 | 98-182 |

So the delay is the target tab not being loaded when the switch lands: `performSwitch` ran at the end of the slide and was the first thing to wake it. That is the normal state: every Space but the current one is unloaded after a launch, and a Space's selected tab is "displayed" nowhere, so the 30 min idle sweep unloads it again. On a real site the load is hundreds of ms to seconds; on top of that comes the tab crossfade's wait for an unpainted page (<= 0.08 s) and its 0.10 s fade. A loaded hidden tab is cheap here (14-33 ms); on the real app WebKit may also have throttled / suspended the hidden page's process (`_hiddenPageDOMTimerThrottlingAutoIncreases`, #261) which this host cannot show (occlusion detection is off under tests, #159).

## Zen
`zen-browser/desktop`, `src/zen/spaces/ZenSpaceManager.mjs` (read 2026-12-05; function names only, the fetch gave no line numbers): `#performWorkspaceChange` picks `lastSelectedWorkspaceTabs[workspace.uuid]` (the Space's remembered tab) and calls `gBrowser.warmupTab(tabToSelect)` before the animation starts; `#animateTabs` (spring transforms over `zen.workspaces.switch-animation-duration`) selects the tab when the strip lands. Other Spaces' tabs are ordinary background tabs (loaded unless discarded), and the page itself is not animated. Aere now does the same two things: warm the target at the start and keep the Spaces beside the current one loaded.

## Design
- `SpaceWarming.swift`: `warmSelectedTab(of:)` wakes a Space's selected tab (only a plain tab that is not an Easel, Note or Split View member); `neighbourWarmIDs` = the selected tabs of the Spaces +-1 (at most 2 per window); `scheduleNeighbourWarming()` (1.0 s after a switch / workspace change, so the shown page loads first) and `warmNeighboursNow()` (skipped while memory pressure is not normal).
- Hooks: `SpaceSwipeTracker.onClaim` wakes the target when a swipe is claimed; `SpaceSlideController.buildPreview` (swipe progress, click, command) calls `beginSpacePagePreview`.
- Live page: `WebViewHostContainerView.previewPane` (a `TabPaneView` above the page panes). `beginSpacePreview` reparents the target's web view into it, opacity 0, `beginBackdrop()` so an unpainted strip shows the page colour. `setSpacePreview(progress:)` (called from `SpaceSlideController.apply`) sets opacity = |p| and slides it in from the swipe side by `previewTravel` = min(96 pt, 10 % of the card) (a small offset, not the card's width: the sidebar's progress is 1:1 with the fingers over ~252 pt, a full page at that ratio would race ahead). Frames change origin only: no relayout.
- Landing: tear down the sidebar preview, `suppressNextTabBlend`, `performSwitch` (the web view moves from the preview pane into the card in the same turn), `endSpacePreview`. No reload, no second fade. Cancel / abort / deleted Space / window close: `endSpacePreview` (web view out of the window, backdrop given back).
- Memory: a warm neighbour is exempt from the idle hibernation sweep only (`Workspace.warmItemIDs`); it is not counted as shown, so `MemoryPressureUnloader` may drop it, and nothing warms while pressure lasts. Under the XCTest host nothing is warmed unless `SpaceWarming.enabledUnderTests`.
- Reduce Motion / non-animated switches: the switch is immediate, onto a neighbour that is already loaded.
- Unchanged: web views are never recreated; background tabs elsewhere keep timer back-off and hibernation.

## After (test host)
Animated slide (0.18 s token; `testMeasureSlideAfterWarming`), ms from `switchToSpace(animated:)`:

| Target before | landed | page loaded at landing | presented | rendered |
|---|---|---|---|---|
| never woken | 218 | yes | 221 | 221 |
| warm neighbour, hidden 1 s | 208 | yes | 217 | 218 |
| hibernated | 225 | yes | 228 | 229 |

(Before, the same cases were 0.18 s of slide plus the 98-182 ms above after landing, and longer for real sites.) A cold target still has the slide's 0.18 s to load; a real page slower than that shows its page colour / card face until it paints. The landing never waits for it.

Memory, 3 Spaces x 10 tabs, current Space's tab loaded: before 1 loaded tab / 22.4 MB WebContent; with both neighbours warm 3 loaded / 49.6 MB (+27 MB for two tiny fixture pages; a heavy page costs what it costs, up to two such tabs per window).

## Tests
`InstantSpaceSwitchE2ETests` (14): neighbour warming wakes at most the two sides; idle sweep spares warm neighbours but not a tab two Spaces away; memory pressure drops a warm neighbour and nothing re-warms; click slide at fractions 0.2 / 0.5 / 0.8 / 0.95 (live page in the preview, painted its own colour, opacity rising, no reload by request count and load token, moves into the card, no second fade); cancel / abort leaves nothing; deleting the target Space mid slide; `finishNow` lands cleanly; Reduce Motion; a Space of another profile; Easel target has no page preview; a real scroll-event swipe (claim wakes, preview follows, landing); three measurement tests. Re-run green: 23 classes touching slides, blends, hibernation, memory pressure, page fit, collapse (241 tests, 0 failed, 0 data stores left).

## Not verified on a real screen
Occlusion and process suspension of hidden pages in the Release app (whether a warm neighbour really paints in <= the slide time after WebKit throttled it for minutes); 120 Hz; real trackpad; a real slow site (the cold case still shows the card face until the page paints); the page's 96 pt slide-in look; Release build. Not covered: a Split View / Easel / Note target (no page preview), and two windows showing the same Space.


## QA findings (QA pass, `AdversarialInstantSwitchQAE2ETests`, 15 tests, lessons #667-#673)

Warming and the live page preview ON (`SpaceWarming.enabledUnderTests`), fixture server only.

| Concern | Finding | Test |
|---|---|---|
| Two windows, the neighbour is the other window's page | The preview never takes it (`web.window != nil`), at any fraction; after landing the page is in exactly one place and the other window keeps a valid state; the reverse (window 1 holds the page in its preview, window 2 slides to it) also takes nothing | `testPreviewNeverTakesAWebViewAnotherWindowIsShowing` |
| Warm set while tabs close / move / pin / unpin / archive and Spaces are deleted | No stale ids: after each change every warm id exists, is a plain tab, is its Space's selected tab, is in a neighbouring Space; at most 2; a tab that stopped being warm hibernates by the idle rule again | `testWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion` |
| Other profile; incognito | A neighbour of another profile warms in its own data store (different identifier) and deleting the profile while it is loaded works (needed the test not to hold a `WKWebsiteDataStore`, #670). Incognito: no warm ids, no wakes, no previews, main window never warms incognito tabs | `testANeighbourOfAnotherProfile...`, `testControlOtherProfileDeletionWithWarmingOff`, `testIncognitoWindowsNeverWarm...` |
| Memory pressure during a slide | **Bug, fixed (#667):** the page sliding in is neither "displayed" nor warm for a dot-click to a far Space, so `MemoryPressureUnloader` / the idle sweep could free it under the slide. New `WorkspaceObserver.previewedItemIDs` (the tab in the window's preview pane) is excluded from `memoryPressureCandidates`, `unloadForMemoryPressure` and `hibernationSweep`. Nothing re-warms while pressure lasts | `testMemoryPressureDuringASlide...` |
| Split View / Easel / Note / empty Space targets | No page preview, no page woken (`warmWakeCount` unchanged), slide lands cleanly | `testSlidesOntoSplitEaselNoteAndEmptySpace...` |
| Peek, Little Arc | A click slide closes an open Peek first (as before); a Peek opened mid-slide and Little Arc open both leave the preview and landing intact | `testPeekAndLittleArcOpenDuringASlide` |
| Target with a JS dialog / crash / download address / about:blank | The hidden tab's alert stays unanswered through the slide and shows as `aere.jsDialogSheet` in the card after landing; a crashed warm tab, a download address and a blank tab slide and land with nothing left in the pane | `testATargetWithADialogACrashADownloadOrABlankPage` |
| Auto PiP | A playing video in the outgoing tab pops out exactly once, at landing (not at the claim, not again after the neighbour warming) | `testAutoPictureInPictureFiresOnce...` |
| Interruptions of a live preview | Opposite request mid-settle (first lands, second shows the page it goes back to, one web view in the pane), key, collapse, overlay, swipe reversed through zero (preview changes sides, the other page leaves the window), cancelled gesture, window closed mid-slide: begin/end balanced, pane empty and hidden, backdrop given back, no display link | `testEveryInterruptionOfALivePreviewLeavesNothingInThePane` |
| Clicks and VoiceOver on the preview | **Bug, fixed (#668):** the preview pane was a normal `TabPaneView`: it took clicks (hit test reached the incoming page, which is still fading in) and was visible to accessibility, so VoiceOver would read two pages. `TabPaneView.isPassive` (hit test returns nil) and `setAccessibilityHidden(true)` on the preview pane | `testThePreviewTakesNoClicksAndIsHiddenFromAccessibility` |
| Hibernation / auto-archive otherwise | Two Spaces away: freed as before; the 12 h archive sweep archives an idle Today tab even when it is a warm neighbour (warming only exempts the idle hibernation sweep) | `testIdleSweepAndAutoArchive...` |
| Timer back-off and idle cost of warm hidden pages | `_hiddenPageDOMTimerThrottlingAutoIncreases` is on for warm pages; a hidden page running a 4 ms busy timer used 0.014 / 0.067 CPU-seconds over 4 s (neighbour pages share a web process). A visible page of that kind would use about a core. `PerformanceBudgetE2ETests` is unchanged and green (warming is off there) | `testWarmHiddenPagesKeepTheTimerBackOff...` |

Memory for 6 warm tabs in 3 windows: not measured with real sites; each warm tab is one loaded page (+13 MB per tiny fixture page, #665). Memory pressure drops them like any background tab.

### Open points for the owner
- The claiming event of a swipe costs ~40-50 ms with warming (see zen-space-swipe.md, QA findings). It could be split across two run-loop turns (sidebar preview first, page attach next) but the build agent's synchronous test hooks would need to await; not done.
- A neighbour is woken 1.0 s after a switch; a swipe right after a switch (< 1 s) wakes the target at the claim (21 ms).
- Still unverified on real hardware: whether the preview page really paints within the 0.18 s slide for a heavy real site, occlusion in the Release app, 120 Hz.


## Wrap-around and full-width push (round 3)

Owner's decisions after round 2: swiping past the last Space goes to the first (and back), like Zen; and the switch should be Zen's push: the whole page crosses the card instead of a short slide-and-fade. Lessons #680-#689.

### Wrap rules
`BrowserWindowController.swipeTarget(_:)` = `(index + direction) mod count`, nil for fewer than 2 Spaces. Everything that asks for a neighbour uses it.

| Spaces | swipe (real or recorded events) | Command Bar / keys | Space dot click | warm + prepared neighbours |
|---|---|---|---|---|
| 1 | rubber band (x0.25, snaps back), no preview, no push | n/a | n/a | none |
| 2 | both directions go to the other Space; sidebar preview, colour overlays and the page come in from the side the fingers move toward (swipe left: from the right; swipe right: from the left); reversing through zero flips the side without rebuilding | "Switch to Space <name>" (the only Space command; there is no next / previous command, menu item or key, none invented) slides by the Spaces' order | slides by order | 1 warm tab, 1 prepared stock (serves either side) |
| 3+ | last + fingers left = first, first + fingers right = last; preview from the fingers' side | as above | slides by order: last to first comes in from the left (direct, not wrapped; chosen because a dot is a place, not a direction) | 2 warm tabs, 2 stocks (the wrapped ones) |

### The push
- `WebViewHostContainerView`: `previewPane` (opaque card paper, passive, hidden from accessibility) sits one card width beside the leaving content and holds the target's live, warm page when it has one. A swipe or slide sets one progress p (0...1); `outgoing = -d*W*p`, `incoming = outgoing + d*W` on whole backing pixels (`pushOffsets`); the page pane, Split View and Easel / Note view move out by frame origin, the preview pane in. Sizes never change (no web view resized, laid out or reloaded; `contentFrameChangeCount` unchanged). The card's rounded clip and nine-sliced outline stay fixed; only contents move inside them.
- Travel (revised in the round 3 follow-up, #690): while the fingers are down the card's contents move exactly the finger travel in points, like the sidebar's contents (card progress = travel / card width, clamped at 1). On release the settle moves the sidebar's |p| and the card's progress together, each linearly from where the fingers left it to the end (or back to 0), so both land in the same frame (`SpaceSlideController.cardMap`). The first version of round 3 geared the card to p = travel / sidebar width (3-4x the fingers); the commit rules (28 % of the width, max 90 pt, flick) stay in points. A click / command slide runs p from 0 to 1 on the existing `AereMotion.Timing.spaceSlide` (0.18 s) fast-start curve; no new token. Reduce Motion: the switch is immediate as before.
- Targets: plain tab = its live page; Easel, Note, Split View, start page / empty Space, a tab not loaded or shown elsewhere = the paper face (card colour, never white). Leaving side: page, Split View, Easel, Note all move out. No second canvas / editor is built for an Easel / Note target (two live editors of one document would both save); a real-view push is not done.
- Landing: `coverCardForLanding()` (the target fills the card, the leaving content returns to rest behind it), `performSwitch`, `endSpacePreview` in one turn, `suppressNextTabBlend` (no second fade). Reversal through zero with two Spaces calls `flipSpacePush`. Interrupts (#510 key / click, a second swipe, collapse, overlay, Space deletion, window close) land or end the push through the same paths as before: pane hidden and empty, every offset 0, no display link.
- The swipe-start region is widened in the follow-up: zen-space-swipe.md, "Where a swipe may start (round 3)".

### Per-frame cost (test host, Debug, `SPACE-PUSH-METRIC`, 30 frames each, held clock)
| case | `apply` mean | `apply` max | panes resized |
|---|---|---|---|
| page target | 0.06 ms | 0.14 ms | 0 |
| Easel target | 0.06 ms | 0.08 ms | 0 |
| Easel leaving | 0.06 ms | 0.08 ms | 0 |

(Before round 3 `apply` was the same order: opacity + one frame.) This is the main-thread work of our tick; the compositor and WebKit's own work on a moving remote layer are not in it. `PerformanceBudgetE2ETests` green.

### Tests
New `SpaceWrapAndPushE2ETests` (16): wrap at both ends with the preview on the fingers' side; `swipeTarget` table (4 Spaces, then 2, then 1); two Spaces both directions x both gestures; reversal through zero flips without rebuilding or re-parenting; one Space rubber band; click / command slides follow the order (last to first from the left); warm and prepared neighbours are the wrapped ones (4 Spaces: 2 + 2; 2 Spaces: 1 wake, 1 stock used for both directions); push geometry at fractions 0.25 / 0.5 / 0.75 in both directions with composed-snapshot pixel checks (the leaving page holds one card edge, the target the other, no white anywhere in the card, panes never resized, request count unchanged, no second fade); swipe gearing (sidebar offset / width == card progress, same page instance after landing); `pushOffsets` rounding / one-width apart / NaN; paper face for split, Easel, Note, empty Space targets (no page woken); Easel, Note and Split View leaving; Reduce Motion; interrupts (opposite request, key, collapse, overlay, second swipe while settling, deleted target, window close); the metric.

Existing tests changed on purpose (each asserted something wrap-around or the push replaces):
| test | change | why |
|---|---|---|
| `InteractiveSpaceSwipeSmoke.testRubberBandAtTheEndsAnimatesBack` | runs in a one-Space window | three Spaces no longer have an end |
| `SpaceSwipeSmoke.testSwipeOverTheSidebarMoves...` | the "rubber band at the first Space" tail asserts a wrap to the last Space | wrap |
| `ZenSpaceSwipe.testEdgesResistAndSnapBack` -> `testEdgesWrapAndASingleSpaceResistsAndSnapsBack` | one-Space resist, then both wraps with three | wrap |
| `AdversarialSpaceSwipe.testRapidReversedMomentum...` | expected index is modulo 3 | wrap |
| `AdversarialSidebarLayout.testSwipeRefusalsMidSwipe...` | rapid-swipe expectations wrap | wrap |
| `SwipeClaimCost.testStockNeverStaleAfterSwitchingSpace` | `prepared[-1]` at the first Space is the last Space | wrap |
| `SwipeClaimCost.testNothingLeftBehindWhenTheWindowCloses` | 2 stocks at the first Space of three | wrap |
| `InstantSpaceSwitch.testNeighbourWarmingWakesAtMostTheTwoSpacesEitherSide` | the first Space's neighbours are the second and the last | wrap |
| `InstantSpaceSwitch.testClickSlideShowsTheTargetsLivePage...` | the 96 pt / opacity assertion is "incoming at (1-p) of the card width, outgoing at -p of it" | the push |
| `AdversarialInstantSwitchQA.testMemoryPressureDuringASlide...` | four Spaces so the target is not a (wrapped) neighbour | wrap |
| `AdversarialInstantSwitchQA.testMetricAttaching...` | `beginSpacePush` / `setSpacePush` | renamed API |

Run: SpaceWrapAndPush, ZenSpaceSwipe, AdversarialZenSwipeQA, SwipeClaimCost, InstantSpaceSwitch, AdversarialInstantSwitchQA, SpaceSwipeSmoke, InteractiveSpaceSwipeSmoke, AdversarialSpaceSwipe, StateBlendsSmoke, AdversarialStateBlends: 157 tests, 0 failed (`/tmp/aere-dd-slot1/Logs/e2e/e2e-20261205-175512.xcresult`). SidebarLayoutSmoke, AdversarialSidebarLayout (after its fix), MotionTokensSmoke, AdversarialFasterMotion, PerformanceBudget, OutlineCorners, AdversarialOutlineCorners, SplitViewSmoke, EaselsSmoke, NotesSmoke, CommandBarV2Smoke: 90 tests, 89 passed in the first run (`e2e-20261205-175909.xcresult`); the one failure was the rapid-swipe arithmetic above, fixed, class re-run 10/10 (`e2e-20261205-180256.xcresult`). 0 data stores left.

### Not verified on a real screen
Real trackpad feel of the 1:1 card (a 90 pt pull shows 90 pt of the page); how a heavy live page paints while WebKit's layer moves 1000 pt in 0.18 s at 60 / 120 Hz (the page is warm, but a cold target still shows paper until it paints); the compositor's cost of two full-card layers moving; the push under a real Release build; the real Space-dot click from the last Space to the first (by order, not wrapped).

### Test changes for the 1:1 gearing
`SpaceWrapAndPush.testSwipeGearsTheCardToTheSidebarsProgress` became `testSwipeMovesTheCardOneToOneWithTheFingersAndSettlesBothTogether`: it asserts card offset == sidebar contents' offset in points, no card progress above the old geared value, and, at settle fractions 0.3 / 0.6 / 0.9, that the card and the sidebar have covered the same share of what was left; plus a short pull that springs both back together. Click / command slide tests (`testPushAtQuarterHalfAndThreeQuarters` etc.) are unchanged (p from 0, card = p).



## QA findings (round 3)

See "QA findings (round 3)" in zen-space-swipe.md for the table. For the push itself:
- The settle is keyed by the animation's eased fraction: `cardMap = (c0, c1)`, sidebar p = from + (to - from) x e, card = c0 + (c1 - c0) x e, so the two land together even when p is already 1 (a pull past the sidebar's width). `remaining` includes the card's distance.
- `beginSpacePush(tab:direction:face:)`: the face is `AereTheme.Swatch.paper` for an Easel and an empty Space, `card` otherwise; a loading target's web view gets that face behind it (`beginBackdrop(fallback:)`).
- Cost: 0 root layout passes and 0 pane / web view resizes over 30 click-push frames and 30 swipe events; `SPACE-PUSH-METRIC` unchanged; `PerformanceBudgetE2ETests` green.
- Changed existing test: `SpaceWrapAndPush.testNonPageTargetsPushThePaperFace` expects the paper colour (F7F5EF) for the Easel and the empty Space.


## No pop-in at landing (2026-12-17)

Owner's report: switching Spaces "loads and pops some stuff in (the tidy tabs button, the bottom player thing, etc.)".

### What popped in (measured on main, `SPACE-POPIN-METRIC`, `SpaceSwitchE2ETests.testSpaceSwitchShowsNothingPoppingIn`)
The probe holds a click slide just before it lands, lists every identified view the slide's preview sidebar shows (and
where), lands, and lists what the real sidebar shows; the card and sidebar are also compared by pixels over that frame
boundary and again 0.4 s later.

| case | before (main) | after |
|---|---|---|
| any switch | Group Tabs mark appears (8/8 cases) | nothing |
| AI + Summarise on | Summarise glyph appears, the lock and Site Settings glyphs jump 25 pt left | nothing |
| a video left behind / playing in another Space | the whole mini-player (10 views) appears, the list shrinks above it; 31 sidebar samples change | nothing |
| empty Space | the start page appears on the blank face (34 card samples) | nothing |
| Sketchbook | its canvas appears on the blank face | nothing |
| Note | (not measured before) | nothing |

Nothing arrived later than the landing frame in either run (settled = landing).

### Cause
The preview sidebar (`SpaceSlideController.buildPreview`) is a second `SidebarView` filled with the target's rows
(`SidebarContent`) only. Everything the window sets on the real sidebar outside `apply(_:)` was missing from it: the
Group Tabs mark (`refreshTidyButton`), the mini-player (`updateMediaControls`), the update card, the extension buttons,
the developer bar and the pill's glyphs (page-tools binding), the Agent button's lit state. The card's push showed a
blank face for anything that isn't a live page.

### Fix
- `SidebarChrome` (Features/Sidebar/SidebarChrome.swift): the chrome as a value; `SidebarView.applyChrome(_:)`.
  `BrowserWindowController.sidebarChrome(for:selected:)` asks each part's own question of the target Space and its
  selection; the mini-player's pick is shared with `updateMediaControls` (`mediaCard(displayed:poppingOut:)`), and a
  video that will pop into the miniplayer at landing shows Close Miniplayer already
  (`AutoPictureInPicture.popsIntoMiniplayer(whenLeaving:)`). The update card is mirrored without its celebration.
- Applied at the claim (in `buildPreview`, while the preview is still hidden), not in the prepared stock: a hidden stock
  would keep the mini-player's clock ticking.
- Card: `beginSpacePush(..., borrowing:)` brings in the window's own view for a target that isn't a page (its Sketchbook
  canvas, its note editor, the start page), when nothing else shows it; landing moves the same view into the card
  (`show(easel:)` / the primary pane's placeholder), cancel takes it out again. Neighbour warming
  (`warmNeighboursNow`) makes those views for the Spaces either side, as it wakes their pages.
- Split View target: `beginSpacePush(..., split:)` lays the target's panes out live in a split of the push's own
  (`previewSplit`), panes woken as selecting the Space wakes them (`splitLayout(of:waking:)`; neighbour warming wakes them
  too, and they count as warm for the idle sweep). Landing's `showSplit` moves the same web views into the card's split:
  nothing reloads.
- Project Space on its Agents side: its page lives in the window's one desk (`ProjectDeskView`), which can't come in
  with the slide. A picture of the page is kept when its Space is left (`captureProjectPageForPush`, in `performSwitch`;
  last two project Spaces, only reused at the same card size, appearance and project) and the slide back brings that in;
  landing shows the page itself in the same frame (`showProjectPageNow`), not a turn later over the Space's selected tab.
  Covered by `AgentPaneE2ETests.testSlidingBackToAProjectPageShowsItWithNothingPoppingIn`.

- The preview sidebar also gets the target's Split View row marks (`content.splitIDs`) and the target's own project
  row (`ProjectSpaces.sectionModel` reads `openProject(in: space)`, not the current Space's); arriving at a project page
  predicts the Agent button lit.
- A video in the miniplayer that the target shows goes back into its page at the claim (`returnVideoForPush`; every
  auto picture-in-picture update counts `videoPushTarget` as shown until landing, cancel, abort or a turn to the other
  side), so the page lands with its video, not WebKit's "playing in picture in picture" placeholder.
- The start page stays attached, unseen, in the primary pane under a Sketchbook / note / chat; the push lends it from
  there too (it used to bring the plain face and the start page showed 50-90 ms after landing, on main as well), and
  a refresh during the slide leaves it in the push.
- `SplitContainerView.apply` lays its panes out before pages go in: a web view put into a new, zero-sized pane drew one
  frame without text at landing.

### Cost
Claim 6-15 ms and landing 2-5 ms in the probe, the same before and after (Debug, test host). The project page picture
takes ~5-6 ms, at the claim of the slide that leaves it.

### Checked in the real app (Mac mini, ScreenCaptureKit recording of Aere's windows, ~60 fps)
The probe compares pictures made with `cacheDisplay`, which draws everything on demand; a SwiftUI or WebKit view that
draws late on screen only shows in a recording. Recorded: Sketchbook to empty Space (start page slides in), Split View
(no reload, no text-less frame), back to a video's Space (no placeholder, no jump). Note whether the window was
covered: a covered window can skip drawing.

### Not covered
- A Split View pane that tab sleep unloaded reloads on arrival (panes aren't neighbour-warmed: two warm tabs per window).
- The miniplayer window shows one black frame as it closes (its own close path, not the slide).
