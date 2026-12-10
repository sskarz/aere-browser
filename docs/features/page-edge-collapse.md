# Page edge follows the card (lessons #500–#502)

Owner's report: when the sidebar collapses the left part of the page "just pops into place instead of the page gracefully extending to the left continuously. Safari handles this really well."

## Before
`setSidebarCollapsed` waited up to 0.15 s for `takeSnapshot`, laid stretched pictures over the card, resized the web view once to its final size (pinned on the stationary edge), moved the card each frame and faded the pictures away. Stretch + fade = the pop; the wait = latency.

## What WebKit does (and what was verified)
- Confirmed in the test host: a frame-size change reaches the web process asynchronously and the page lays out again for each width it gets (`innerWidth` sampled by a page `requestAnimationFrame` loop saw 10–16 different widths in a 0.19 s move). Coalescing means it never sees every frame.
- Confirmed: `obscuredContentInsets` (public, coalesced) and the private `_setObscuredContentInsets:immediate:` (applied in order) only shrink the layout viewport; the content stays at the view's left edge, it is not displaced.
- Inferred from WebKit's source, not tested here: the web view's layers are not stretched while a size change is pending; the exposed area shows the view layer's background; Safari's own page view is full-window with the sidebar as a left inset (WebKit bug 314770); whether Safari animates that inset per frame is not confirmed.
- `_doAfterNextPresentationUpdate:` exists (guarded) and fires after the web process's next commit.

## Prototype comparison (Debug, 120 Hz display, 0.19 s move, 1,130 → 1,382 pt card)
| Approach | Distinct page widths, article / heavy | Lag of the page behind the card (mean / max ms), article / heavy | Main-thread cost per tick (mean / max ms) | What the user would see |
|---|---|---|---|---|
| Covers (old): picture stretched, one resize, fade | 2 / 2 | n/a | 0.2 / 0.4 | stretched picture, then a pop; 36–61 ms wait before the first move |
| Wide: web view at the final width on the stationary edge | 2 / 2 | n/a | 0.3 / 1.2 | the page reflows at frame 1, the visible part jumps |
| Live resize (chosen) | 16 / 10 | 10.2 / 19 and 21.0 / 29 | 0.4 / 1.4 | the page reflows with the card; a heavy page trails by about 2.5 frames at 120 Hz (1.3 at 60 Hz) |
| Obscured inset (private immediate) | 13 / 4 | 12.1 / 23 and 31.8 / 37 | 0.5 / 1.0 | same as resize, but on the heavy page only 4 widths and rAF gaps up to 88 ms |

The lag is the web process's own layout time; it is the same for any engine-driven live resize. At 60 Hz the article trails by about half a frame.

## What Aere does now
- `BrowserRootView.setSidebarCollapsed` starts the move at once: `container.beginTransition()`, layout at fraction 0, display link. Nothing waits for a picture.
- `WebViewHostContainerView.layoutCard` gives the page panes the card's content frame on every tick (full card and Split View alike: the outer pane edges are the card's edges, the divider fractions scale). The page's moving edge is the card's moving edge, left or right sidebar, in both directions. At the end `endTransition()` lays out the final card; the page already has its size, so nothing jumps and nothing fades.
- While moving, each shown web view's private `_backgroundColor` is the page's `underPageBackgroundColor` (so a not-yet-painted strip is the page's colour, not white). It is restored after the next presentation update.
- Unchanged: Reduce Motion, hidden / occluded / miniaturized windows and the XCTest host (without `sidebarAnimationOverride`) change instantly; an interrupted change lands at its final state (`finishTransition`); the card's edge artwork is frozen while moving; Easels and the start page follow the card as before. Tab switches mid-move get the card too (panes always fill it). Peek, Little Arc and the floating sidebar's slide do not change the card.
- Removed: picture covers, `captureCovers`, pinned panes, `AereMotion.Timing.sidebarCoverFade` / `sidebarCoverCapture`, the `lastTransitionUsedCover`, `coverCount`, `fadingCoverCount`, `isPinned` hooks (tests now assert `isTransitioning`, `backdropCount`, and the page rect equal to the card at every step).
- Known small thing: a notice or banner inside a pane is centred / right-aligned on the live pane width, so it moves with the card (it used to be laid out at the final width).

## Private API
`_backgroundColor` / `_setBackgroundColor:` and `_doAfterNextPresentationUpdate:` on `WKWebView`, each behind `responds(to:)` (`WKWebView` extension at the end of `WebViewHostContainerView.swift`). Without them: no backdrop colour, the colour is restored at once. The inset path was only used in the prototype and is not in the product.

## Tests
- `PageEdgeCollapseSmokeE2ETests`: collapse and expand with the sidebar on the left and on the right (held clock, 7 steps each): moves in the same turn as ⌘S; web view = pane = card rect at every step; the page's own coloured left gutter is at the card's left edge in composed pictures (sidebar on the left); the moving edge is monotone; no animation left on the web view, no reload (`loadToken`, request count), backdrop released, no display link. Real clock: the web view had many different widths and only grew. Split View outer edges on the card at every step. Tab switch, navigation and window resize mid-move. Reduce Motion.
- Updated: `SmoothSidebarSmokeE2ETests`, `AdversarialSmoothSidebarE2ETests` (cover and picture assertions became card-fill / backdrop assertions; the busy-page test now checks the move is not held back), `SmoothnessDemoVideoE2ETests` (the demo page has a striped gutter at its left edge so the page edge is easy to follow).

Reruns (slot 1, all green, 0 data stores left): PageEdgeCollapse + SmoothSidebar + AdversarialSmoothSidebar + PageFit + SidebarResizeCollapse = 48; SidebarLayout, SplitView, SplitLayouts, Easels, Peek, MotionTokens, StateBlends, BrowserShell, CrossFeatureLayout = 65. The demo video test compiles but was not recorded. A composed frame at 44 % of a collapse shows the page's blue gutter on the card's moving edge.

## Not verified
Real on-screen 60 / 120 Hz feel, the colour of a lagging strip (remote layers do not render in process, so only the colour setting is asserted), a heavy page's lag at 60 Hz (extrapolated from the 120 Hz run), WebKit versions without the private hooks, Release build.

## QA findings
Adversarial tests: `Suite/AdversarialPageEdgeE2ETests.swift` (15 tests).

- Bug (lesson 503): overlapping collapses took the page colour for the original background and left it on the web view for good. Fixed by keeping the true original on the web view (`beginBackdrop` / `endBackdrop`, hold count + token).
- Bug (504): restore depended only on `_doAfterNextPresentationUpdate:`, which never fires for web views that left the window, crashed or were closed; a 0.5 s fallback restore now covers them.
- Bug (505): web views shown mid-move (tab switch, split pane) got no backdrop; `show(tab:)` / `showSplit` paint it.
- Verified, no bug: page panes equal the card at every step (full card, Split View 2-4 panes in horizontal / vertical / grid, both sidebar sides, both directions, Easel, start page); window resizes, Space switch, find bar, JS prompt, floating reveal mid-move; first tick moves the card (no wait, also with a page stuck in `while (true) {}`); ten rapid toggles (held and real clock): same web view, no reload, no request, counters balanced, no display link, `AereMotion.activeCount` unchanged; Reduce Motion, a miniaturized window and the plain test host apply no backdrop; transparent / dark / empty pages and a non-persistent store (the incognito configuration) show their `underPageBackgroundColor` and restore.
- Cost (Debug): tick body mean 0.41 ms, max 1.13 ms; whole run-loop turns with a tick on a heavy page median 4.4 ms, p90 38 ms, max 72 ms (WebKit applying layer trees).
- Not checked: Peek / Little Arc adopting a web view mid-move (they do not take part in the card's move), an incognito *window* (its store configuration was exercised, not the window), real display-link pacing on screen.
