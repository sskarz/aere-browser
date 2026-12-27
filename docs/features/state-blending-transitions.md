# State-blending transitions (lessons #480–#489)

Owner's report: "Many animations ... don't look smooth ... there's no animation that blends the two states together. I feel this is a common theme across the app. I want better motion smoothness and animations between states, and no website flickering." This round already blended the sidebar collapse, the Space swipe / switch and the Settings window; this doc covers the other state changes.

## Audit: where a state change snapped (at 94a2016)

| Change | Where | What happened | Value | Cost / risk | Decision |
|---|---|---|---|---|---|
| Tab switch | `WebViewHostContainerView.show(tab:)` -> `TabPaneView.show` (reparent live `WKWebView`) | Old page gone and new page there in one frame; an unloaded tab showed an empty card until its first paint | Highest: happens constantly, and it is the "website flicker" | A snapshot is async (36-60 ms) and would delay or arrive late; the page must never reload | **Done** (live-view crossfade, no snapshot) |
| Overlay cards in | `BrowserRootView.presentOverlay` (History, Space editor, profiles, archive drawer, rename, Downloads, Site Settings, Boosts, ...) | Card and scrim appeared at once | High: ~25 call sites, one place | Must stay findable / pressable at once | **Done** |
| Overlay cards out | `BrowserRootView.dismissOverlay` | Removed at once | High | Must leave clicks / lookups / accessibility at once and tell the card exactly once | **Done** (ghost) |
| Command Bar in / out | `CommandBarController.show` / `dismiss` (a borderless `NSPanel`) | Panel ordered in / out | High | A window, not a layer: fade the card's layer, keep the panel until the run lands | **Done** |
| Peek open / close | `showPeek` / `dismissOverlay` through `PeekCard` | Card at once | Medium-high | Same path as overlays, bigger scale | **Done** (overlay path, `peekIn` / `peekOut`) |
| Sidebar rows inserted / removed / reordered, folders expanding / collapsing | `SidebarView.apply` + `layoutList` (manual frames) | Rows jumped | High (every new tab, close, folder, drop) | Must not fight layout, hit testing, drag and drop, the Space swipe | **Done** (survivors slide, new rows fade) |
| Find bar show / hide | `BrowserRootView.showFindBar` / `hideFindBar` | Appeared / vanished | Medium, cheap | One reused view instance | **Done** |
| Split View add / remove pane, layout change | `SplitContainerView.apply`, `SplitLayoutCommands` | Panes jump | Medium | Panes are live web views: needs a picture cover per pane like the collapse plus pinned sizes; a lot of surface for a rare action | **Left** |
| Start page <-> page, Easel <-> page | `show(tab: nil)`, `show(easel:)` | Instant | Low-medium | The start page / Easel view is a reused single instance (cannot sit in a ghost and under the pane at once) | **Left**; the blend lands first, the change is instant |
| Toast (`aere.copiedToast`), page notices | `CopiedToastView`, `TabNoticeView` | Toast already fades | Low | | **Left** (toast already blends) |
| Little Arc panel, mini-player appearing | `LittleArcPanel`, `MediaControlsView` | Appear at once | Low | Separate window / a row in the sidebar list | **Left** |
| Removed sidebar rows | `apply` | Vanish | Low | A ghost row would overlap the rows sliding up | **Left** |

## The shared helper: `Design/AereMotion.swift`

- `AereMotion.plan(kind, window:) -> Plan?` decides: nil = change at once (no window, not visible, miniaturized, occluded, or the XCTest host without an override); `Plan.reduced` under Reduce Motion (`AereTheme.reduceMotion`): the duration is capped at `reducedMaximum` (0.1 s) and callers skip scaling.
- Kinds and real durations: `tabSwitch` 0.16, `overlayIn` 0.18, `overlayOut` 0.12, `commandBarIn` 0.16, `commandBarOut` 0.10, `peekIn` 0.22, `peekOut` 0.16, `sidebarRows` 0.20, `findBarIn` 0.14, `findBarOut` 0.10. Curves: ease-out for in, ease-in for out.
- `AereMotion.start(kind, plan:, steps:, timing:, onFinish:) -> Run`: each `Step` is (layer, key path, from, to). The model value is set to `to` first, then a `CABasicAnimation` from `from` is added (Core Animation: render server, display rate, 120 Hz included). A `Run` finishes exactly once: Core Animation's completion block, a safety timer (duration + 0.12 s), or an interrupting caller (`finish()`); it removes its animations and then calls `onFinish`.
- Test hooks: `AereMotion.durationOverride` (> 0 runs the animated path under the XCTest host; <= 0 forces instant), `holdsClock` (runs are paused with `speed = 0`, the clock is `advanceAll(toFraction:)`, `finishAll()`), counters `startedCount`, `finishedCount`, `startedByKind`, `activeCount`. Per-feature counters: `BrowserRootView.overlayBlendsStarted/Finished`, `outgoingOverlays`, `isFindBarFadingOut`, `findBarBlendsStarted/Finished`, `WebViewHostContainerView.tabBlendsStarted/Finished`, `hasTabBlend`, `tabBlendIsFading`, `blendGhostWebView`, `incomingPageLayer`, `CommandBarController.blendsStarted/Finished`, `isDismissing`, `SidebarView.rowBlendsStarted/Finished`.
- Not consolidated: `BrowserRootView.animationDuration()` and `SpaceSlideController`'s gate duplicate the same rules; they have their own tests and override variables (`sidebarAnimationOverride`, `animationOverride`), and unifying them would change those tests' setup for no behaviour gain. New code uses `AereMotion` only.

## What was implemented

- **Tab switch** (`WebViewHostContainerView`, "Tab switch blend"): tab to tab in the full card. The old tab's live web view moves into `blendGhost` (a click-through, accessibility-hidden view under the page pane) and the pane's layer fades 0 -> 1 over it in 0.16 s. No snapshot: the old page keeps painting, the new web view is in the window from the first frame (never delayed, never reloaded). If the new page is not painted yet (hibernated tab waking, still loading below 50 %), the old page stays up until it is, or 0.15 s at most (`blendPaintGrace`), then the fade runs. One ghost at a time: a switch during a blend lands it, and the new blend starts from the page that was coming in (holding ⌃Tab leaves one ghost and one run). A sidebar collapse, Split View, Easel or a closed window lands the blend first. Same tab again (a model refresh) is a no-op that does not disturb a blend. (2026-12-22) A tab with no page yet (just opened, not waking) doesn't fade: the old page covers the card until the new one has painted, or 0.08 s at most (`tabPaintGrace`), and then goes in one step. Measured, the fade kept a new page from being fully there for about 29 ms, and landing with no cover at all showed the empty card for about 31 ms before every page. A page slower than the grace still shows the empty card until it paints. A page that was in a window before fades in at once, because WebKit itself waits for its picture when it comes back. A page loaded in the background, and a tab waking from sleep, have no picture: the old page covers the card until WebKit says the new one is on screen (`_doAfterNextPresentationUpdate:`, after the commit for a waking tab), or 0.5 s at most (`tabFirstPaintWait`). `isLoading` and the load progress say nothing about that. Switching on meanwhile leaves from the page still on screen. Clicks and swipes wait with the fade, since they would reach a page nobody sees. A page that arrives while its tab is out of the window counts as never painted. Known limit: with no old page to keep (the tab before it was closed with ⌘W, or its video went to the miniplayer, an Easel or the start page was in the card), a first view can still start with the empty card.
- **Overlay cards** (`BrowserRootView.presentOverlay` / `dismissOverlay`, `OverlayView`, `OverlayCardView.blendsAsPeek`/`entryScale`): the whole overlay (scrim and card, so the checker shadow goes with the card) fades 0 -> 1 and the card scales 0.96 -> 1 about its centre in 0.18 s; out in 0.12 s fading and shrinking to 0.98. Findable and pressable at once; on dismissal the card is told exactly once at once and the view stays as an accessibility-hidden, click-through ghost until the run lands; a card dismissed while coming in fades out from where it is; a new card while another fades is a crossfade.
- **Peek**: the same path with `peekIn` 0.22 s from scale 0.94 and `peekOut` 0.16 s. It grows from the centre (the link's rect is not known at the presentation point). The Peek's web view is detached when the card is told it is gone, so the ghost is an empty card for 0.16 s (left as is; a snapshot would delay the close).
- **Command Bar** (`CommandBarController`): the content card fades and grows from 0.97 (0.16 s); a dismissal keeps the panel for 0.10 s with `ignoresMouseEvents`, `isVisible` false, `onDismiss` called at once, and orders it out when the run lands; a new `show` lands the fade first. The panel is as high as the fullest card and clear under a shorter one (`panelHeight`), because a new window height can cost a key 0.2 s. A window whose `ignoresMouseEvents` was ever set, also to false, takes clicks in its clear parts, so each fade out leaves a new panel behind.
- **Sidebar rows** (`SidebarView.apply`, `blendRows`): rows that stayed slide (layer transform) from their old y to the new one, the Today section does the same for its own move, new rows fade in; model frames are final throughout. Skipped when the Space changed (a switch rebuilds every row, the slide already blended it), during a swipe offset, and for removed rows (they vanish).
- **Find bar** (`BrowserRootView.showFindBar` / `hideFindBar`): fade + scale 0.97 -> 1 in (0.14 s), out (0.10 s) as an accessibility-hidden ghost of the reused bar; ⌘F again lands it first.
- **Reduce Motion**: every kind becomes an opacity fade of at most 0.1 s; no scale, no row sliding (rows only fade in).
- **Hidden / occluded / miniaturized windows, the XCTest host by default**: instant, no run created (`startedCount` unchanged).

## Tests (`Smoke/StateBlendsSmokeE2ETests`, 18)

All use `AereMotion.durationOverride = 0.4` and the held clock and read layers' presentation values.
- `testOverlayCardFadesAndGrowsInThenOutAndIsDismissedOnce`: findable at once; opacity 0, scale 0.96 at the start, between at 50 %, 1 / identity after, no animation keys, `activeCount` 0; out: root.overlay nil, card told once, driver lookup nil, accessibility hidden, no hit, fade starts from 1, mid values, second dismissal tells nothing, ghost removed.
- `testReplacingAndInterruptingOverlaysLeavesNothingBehind`: new card mid-in (old fades from where it is), dismissal mid-in, third card; `finishAll` leaves one overlay at opacity 1, scale 1; each card told once.
- `testClosingTheWindowMidBlendLeavesNoGhost`: root removed from the window lands every run.
- `testRealCardsBlendToo`: the History card.
- `testOverlayIsInstantByDefaultUnderTheTestHost`; Reduce Motion for every blend is in `testRealClockCostAndReduceMotionForEveryBlend`.
- `testCommandBarFadesInAndOutAndTakesNoClicksWhileLeaving` (isVisible / ignoresMouseEvents / one fade for two dismissals / reopen while leaving / reset to opacity 1), `testCommandBarIsInstantByDefault`.
- `testPeekGrowsInAndFadesOutOnceWithItsTabClosed`: Peek kinds counted, scale 0.94 start, session told at once.
- `testTabSwitchCrossfadesFromTheOldPageWithoutReloading`: ghost is the old web view, still in the window; new web view in the window; pane opacity 0 -> mid -> 1; driver lookup returns the new page; composed frames at 0 / 50 / 99 % are never white; after: ghost web view out of the window, no tokens or fixture request counts changed.
- `testRapidSwitchingNeverPilesUpGhosts`: ten switches, at most one run and one ghost at any time, background pages out of the window afterwards.
- `testAWakingTabKeepsTheOldPageUpUntilItPaintsButNotLong`: hibernated tab; old page up, pane at 0, fade starts within 1 s.
- `testTabSwitchBlendLandsWhenSomethingElseNeedsThePage`: sidebar toggle, closing the incoming and the outgoing tab mid-blend.
- `testTabSwitchReduceMotionAndInstantDefault`.
- `testSidebarRowsSlideAndFadeToTheirNewPlaces`: a new row (fade from 0), the rows below (model frame already moved, transform animation from about a row height), mid values, closes, no animation keys left.
- `testFindBarFadesInAndOutAndReopensCleanly`.
- `testTabSwitchCostWithTheBlend` and `testARealClockRunLandsByItself` (real clock: the run lands without an advance, no link, nothing active).

## Performance

`M17-METRIC state-blends tab-switch` (Debug, 12 loaded tabs, `selectTab` + layout + display, median of 30): instant 4.0-6.3 ms, blended 6.9-7.6 ms (max 9.3 ms). The extra ~1-3 ms is the layer backing, the ghost reparent and the animation setup; `PerformanceBudgetE2ETests.testTabSwitchLatency` (the default instant path, 20 tabs, 40 switches) printed a median of 1.97-2.12 ms (max 8-10 ms) with this change; the instant path only adds a plan lookup and an early-out, and no pre-change run was made for a side-by-side number. The budget (median < 250 ms) is far away. Per-frame work is zero on the main thread (Core Animation runs the fades); nothing runs when idle (`activeCount` 0, no link, no timer beyond the 0.12 s safety timers of a live run).

## Untested / limits

Real on-screen feel at 60 / 120 Hz (the tests read the animations' presentation values with a paused clock), the real compositing of two live web views during the tab crossfade (composed snapshots ignore layer opacity, #484), how long a real cold page takes to paint inside the 0.15 s grace, Peek's empty-card ghost, scrolling a page during the 0.16 s fade, real occlusion. Not done: Split View pane / layout blends, start page and Easel switches, removed-row ghosts, Little Arc, mini-player.

## QA (adversarial pass)

`Suite/AdversarialStateBlendsE2ETests` (19 tests, same held-clock setup as the smoke class, every hook reset in tearDown).

| Concern | Result | Test |
|---|---|---|
| Ghost leaves the old page with a changed `autoresizingMask` | Not a bug in practice (attach always sets `[.width, .height]`), mask now restored anyway; the page fills its pane exactly after the ghost, a resize during the ghost, sidebar collapse, Split View | `testAPageThatWasInTheGhostFillsEveryHostAfterwards` |
| Outgoing tab closed mid-blend | Bug: blend kept fading over an empty ghost and held the closed web view; fixed (lands at once, web view released) | `testClosingTheOutgoingTabMidBlendLandsTheBlendAndReleasesItsWebView` |
| Outgoing tab hibernated by hand / unloaded under (simulated) memory pressure mid-blend | Same bug and fix; the page is not unloaded while shown, the blend lands first | `testUnloadingTheOutgoingTabMidBlendByHibernationAndByMemoryPressureLandsTheBlend` |
| Outgoing page crashes (SIGKILL) mid-blend | Fine: blend lands, tab selectable again | `testTheOutgoingPageCrashingMidBlendDoesNotWedgeAnything` |
| Page taken by another window / Peek host, Split View mid-blend | Bug (empty ghost, then fixed); Split View already landed the blend | `testTheOutgoingPageTakenByAnotherHostOrASplitMidBlendLandsTheBlend` |
| Space switch, Easel, window closed mid-blend | Fine | `testSpaceSwitchEaselAndWindowCloseMidBlendLeaveNoGhost` |
| Media, hidden-tab throttling, auto PiP | The ghost keeps the old page in the window for at most one 0.16 s run; `displayed` sets come from the model (selection, Split View), not from the window, so they are unaffected; after every switch exactly one web view is in the window. Real audio during the 0.16 s not measured | `testNothingStaysInTheWindowAfterTheBlendAndOnlyTheGhostJoinsTheSelectedPage`, PerformanceBudget and auto PiP classes rerun |
| 16 real card types: Esc mid-fade-in, one ghost, keyboard, exactly-once | Fine for the cards that take focus; a card dismissed before its delayed focus ran stole the keyboard into its ghost (bug, fixed) | `testEveryRealCardPresentsFocusedAndDismissesOnceEvenWithEscMidFadeIn`, `testACardDismissedBeforeItsDelayedFocusRunsNeverTakesTheKeyboard` |
| Typing right after opening History | Fine (after the one-turn focus) | `testTypingRightAfterOpeningHistoryReachesItsSearchField` |
| Card B while A fades, outside click | Fine, the ghost never hears a click | `testReplacingAFadingCardAndClickingOutsideNeverHitsTheGhost` |
| Space colour preview + Esc mid-fade | Fine (#109 / #110 hold) | `testTheSpaceColourPreviewStillRevertsOnEscWhileTheCardFades` |
| Command Bar: type + Return mid-fade-in, ⌘T twice, Esc mid-fade-in, reopen while leaving, row click | Bug: the fading bar stayed key (keyboard to an invisible field); fixed | `testCommandBarTakesTypingAndReturn...`, `testCommandBarOpenTwiceFastEscMidFadeInAndReopenWhileLeaving` |
| Rows: 20 rapid changes, hit testing, drag reorder mid-slide, folders, swipe offset, sweep of 8 rows | Fine for frames and hit testing; bugs: a second change jumped, and a recycled view address could make a new row slide | `testTwentyRapid...`, `testASecondChangeSlidesFromWhereTheRowIsDrawn...`, `testAChangeDuringASwipeOffset...`, `testAnAutoArchiveSweep...` |
| Reduce Motion, Light and Dark | Overlay, Command Bar, find bar, tab switch, rows: fade <= 0.1 s, no transform animation | `testReduceMotionEveryBlendIsAShortFadeWithNoScaleOrSlide` |

Lessons: extended entries #480, #484, #486, #487 (the #480-#489 block was fully used, #489 already existed).

Still untested: real on-screen feel, the real key window / app activation behaviour of the Command Bar hand-back (the test host's app is inactive, so `panel.isKeyWindow` is false; the parent `makeKey()` branch is untested), audio during the ghost, a page dragged by a real `NSDraggingSession`.

