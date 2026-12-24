# Ink Nudge: Aere's own back / forward swipe (2026-12-13)

Owner's report (2026-12-13): the swipe away from and back to a page "feels so slow"; rethink it in Aere's design language
with a focus on speed. Five motion mock-ups were made; the owner picked **C · Ink Nudge**: the page barely moves, an ink
arrow badge rides in from the edge and is circled in red once the swipe passes the commit point, and the new page swaps
in 90 ms.

WebKit's slide (`allowsBackForwardNavigationGestures`) is off inside the page card and Split View panes; Aere tracks the
two-finger swipe itself, the way it tracks the Space swipe.

## Where things live
- `Features/HistorySwipe/HistorySwipeModel.swift`: the pure decision model (no AppKit). Who owns a gesture, how long
  to wait for the page, travel, progress, nudge, arming and the release decision.
- `Features/HistorySwipe/HistorySwipeController.swift`: one per window. Passes events on while it decides, asks the page what
  scrolls under the fingers, drives the badge, the nudge and the commit cover. `HistorySwipeOverlayView` (click-through,
  laid over the pane) holds the cover and the badge.
- `Features/HistorySwipe/HistorySwipeBadgeView.swift`: the 44 pt paper badge (checker shadow, rough ink outline), the ink
  fill, the arrow (`ScribblePen.arrow`, stroke drawn in with progress) and the red loop (`ScribblePen.loop`).
- `BrowserShell/BrowserWindowController+HistorySwipe.swift`: the glue: when a swipe may start and which page is under
  the pointer.
- `BrowserShell/SidebarLayoutCommands.swift` `scrollWheel`: a gesture that begins over the page card (the Space swipe's
  start region is nil) goes to `historySwipe.begin`; events of a gesture it owns go to `historySwipe.handle`.
- `TabPaneView` (`WebViewHostContainerView.swift`): a card pane (`TabPaneView.cardPane()`: the full-card pane and Split
  View panes) turns WebKit's gesture off for the web view it hosts (after adding it, so a move between two card panes
  ends off) and back on when the web view leaves; every other host (Paper Plane, Peek, Web App windows, the Agent pane)
  keeps WebKit's swipe. It also tells the swipe its page is leaving (`onContentWillLeave`).
- `Features/HistorySwipe/HistorySwipePageFeature.swift`: a script in Aere's isolated world (every frame, document
  start; a passive capture `wheel` listener on `window`) that reports, after each event's dispatch, whether the page
  cancelled a trusted, horizontally dominant wheel event (every cancelled one, a not-cancelled one at most every
  40 ms, each with its time so an earlier gesture's report is ignored). Registered at launch.
- `Engine/WebKitTab.notifyOnNextCommit` tells the commit cover when the new page has committed.
- Lengths in `Design/AereMotion.swift`: `historySwipeArm` 0.08, `historySwipeCommitFade` 0.09 (linear),
  `historySwipeBadgeOut` 0.10, `historySwipeCancel` 0.12 (softStart), `historySwipeCommitWait` 0.25 (a safety net, not a
  transition).

## Who gets a gesture
A swipe is claimed only when all of these hold:
- A phased trackpad gesture (never a mouse wheel), with "Swipe between pages" on
  (`NSEvent.isSwipeTrackingFromScrollEventsEnabled`).
- It began over a page in this window's card (or a Split View pane: the pane under the pointer), not in full screen, at
  page zoom 1 (pinch zoom never swipes), with nothing open over it: no card, Command Bar, Peek, find bar, capture, ⌃Tab
  switcher, Space slide, sidebar transition, live resize, private lock, and a page (not an Easel or a note) selected.
- The first 6 pt of travel are horizontal (1.8 × the vertical travel).
- The tab can go that way: fingers right = back, fingers left = forward. With natural scrolling off the fingers still
  decide the direction; the edge check follows the way the content would scroll.
- Nothing under the fingers would scroll that way: the main frame is pinned at that edge (WebKit's `_pinnedState`) and a
  small script in Aere's isolated world (asked at `mayBegin`, at the latest at `began`) finds no horizontal scroller
  under the pointer (`overflow-x` auto / scroll / overlay, RTL aware, shadow DOM, same-origin frames). A cross-origin
  frame under the pointer can't be looked into, so the swipe never claims there.

- The page doesn't handle the wheel itself: none of the gesture's first horizontal wheel events was cancelled
  (`preventDefault()`). A map, a canvas app or a script carousel that pans on the wheel keeps the whole gesture, as it
  did with WebKit's own swipe (which waited for the page to leave the event unhandled).

Nothing is held back while the swipe decides (at most 50 ms after the first 6 pt of travel): the events go on to WebKit as they come. A
claimed gesture's events keep going to the page until the page's report is in (a few milliseconds: the first one or two
moves); then WebKit gets a zero-length end (so its scroll state ends with the gesture) and the rest of the gesture and
its momentum are swallowed. If the report says the page cancelled the wheel, the swipe's look goes at once, nothing
navigates and the page keeps the gesture. A release before the report waits for it, at most 0.15 s
(`wheelVerdictWait`), then commits. The page can see one or two of the swipe's first moves (as with WebKit's swipe);
at a pinned edge they may rubber-band the page a point or two before the swipe takes over (not measured on screen).

## Motion
| Phase | What moves | Length / curve |
|---|---|---|
| Tracking | the page follows at 8 % of finger travel; the badge rides in 50 pt from the edge (disc 12 pt in from the pane edge at rest), vertically centred; the arrow draws in with progress | 1:1 with the fingers |
| Arming (30 % of the width, or a release over 500 pt/s with ≥ 12 pt travel) | the badge fills with ink, the arrow turns paper, a red loop is drawn round it; `.alignment` haptic | 0.08 s fastStart |
| Commit | navigation starts at release; a picture of the old page covers the pane at the nudge offset while the web view snaps back; when the new page commits and paints (or after 0.25 s) the cover fades | 0.09 s linear |
| Badge out | the badge pops to 1.25 × and fades | 0.10 s fastStart |
| Cancel | page, badge, arrow and loop return | 0.12 s softStart |

Reduce Motion: nothing moves. The badge sits at rest and fades in with progress (0.25 → 1), arms at once, the commit
cover fades in 0.1 s, a cancel fades the badge in 0.1 s.

Esc, a tab switch, the page leaving its pane, an overlay opening, a private lock or closing the window mid-swipe cancel
cleanly: no badge, no cover, no transform left behind.

## Tests
`HistorySwipeE2ETests` (25): model rules (claiming, giving back, the 50 ms wait, natural / non-natural, progress and
commit by distance, by flick speed, momentum, a lost end); real gestures through the window (back and forward commit,
short swipe cancels, flick, non-natural scrolling, a carousel that scrolls keeps the gesture and gets the replayed events,
a page wider than the window, a cross-origin frame, a page that answers late, vertical scrolls and a mouse wheel, the
system setting off, no history, find bar open, Split View pane under the pointer, a Space swipe over the sidebar, only
card panes turn WebKit's swipe off (Peek keeps it), a canvas page that pans on the wheel keeps the gesture (also a quick
flick released before its answer), a wheel listener that doesn't cancel still swipes); the
look with a held clock (arm, commit cover and badge pop; cancel curve; Reduce Motion; Esc / tab switch / window close).
Updated: `BrowserShellE2ETests.testBackSwipeCoversTheSwapWithADraggedSidebarWidthAndInSplitPanes` (was
`…ShowsThePreviousPage…`: it read WebKit's snapshot layer; now it checks WebKit's gesture is off in card and split panes and
that Aere's commit cover is the old page's picture), `SpaceSwipeE2ETests` start regions (a swipe over a page with history
is Aere's history swipe, not the Space swipe), `MotionE2ETests` tokens.

`HistorySwipeRealSitesE2ETests` (opt-in, network): a play-test on real sites with paced real-time trackpad events
(Wikipedia chain: back, forward, cancel, flick, right after a load, Esc, tab switch; Google Maps; GitHub's wide code
view; Split View panes; Space swipe over the sidebar; pinch zoom; Paper Plane and Peek; dark mode; Reduce Motion). Run
it with `TEST_RUNNER_AERE_REAL_SITES=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/HistorySwipeRealSitesE2ETests"`;
each scenario prints a `PLAYTEST <name>: PASS / FAIL / SKIP` line. Google Maps (Dec 2026) never cancels a sideways
wheel event (it zooms on the vertical wheel and doesn't pan sideways), so a sideways swipe there goes back, as Safari's
own swipe does.

## What going back restores
Back and forward show the same live page from WebKit's back-forward cache: no request, no new parse, `pageshow` with
`persisted = true`, JavaScript state kept. Aere adds no cache of its own; it would only cost memory. Measured 2026-12-11: 26 ms
on local pages, 58 to 96 ms on Wikipedia, MDN and Apple, 361 ms on Google's results, all from the cache.

A page loads again when WebKit refuses to keep it (`Cache-Control: no-store`, an `unload` handler, an open connection), when it was
dropped for memory, or after its tab slept (only the list of addresses survives, through `interactionState`).
Test: `BrowserShellE2ETests.testBackAndForwardRestoreTheLivePageFromTheBackForwardCache`.

Page hosts stay on whole points (`NSView.swipeAligned`): WebKit's own swipe, still used in some places, slides in a blank page when
the web view's width is fractional (#1760).

## Demo
[`docs/media/history-swipe/ink-nudge.mp4`](../media/history-swipe/ink-nudge.mp4) (10.6 s): back, forward, a short swipe
let go, then back again at quarter speed. Recorded from the real app with invented local pages:
`TEST_RUNNER_AERE_RECORD_README=1 tools/e2e.sh -only-testing:"Aere BrowserE2ETests/ReadmeMediaE2ETests/testClipHistorySwipe"`
(writes `dist/readme-media/history-swipe.mp4`; compressed with ffmpeg to 1200 px, CRF 26). Real trackpad-shaped scroll
events go through the window; Aere's runs are held and stepped one 30 fps frame at a time, so the clip plays at the
app's real speeds. `SmoothnessDemoRecorder` now draws a web view's picture with the web view's layer transform (the
nudge).

## Known limits
- A page that pans something with passive wheel listeners (no `preventDefault()`) and no `overflow-x` scroller can't be
  told from a page that ignores the wheel; WebKit's own swipe couldn't tell either.
- Pinch-zoomed pages never swipe (zoom back to 1 first).
- WebKit's slide is kept in Paper Plane, Peek, Web App windows and the Agent pane (no Aere tracker there).
- The page sees a claimed gesture's first one or two moves (until its report is in), then a zero-length end; on Esc or
  an overlay in that time it gets the end at once and the rest is swallowed.
- A new gesture during the up-to-0.15 s wait for a released swipe's report commits the released swipe at once. A
  gesture that begins while the last swipe's page is still committing is the page's (its cover fades as usual).
- Checked with synthesized trackpad events, not on a real trackpad on screen.
