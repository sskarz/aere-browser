# Faster motion (#510–#519)

Owner's report (2026-12-05): some animations were a little too slow; they should never make the browser feel slow. This round put every UI transition length and curve in one place and shortened them.

## Where things live
- `Design/AereMotion.swift`: `AereMotion.Timing` (all lengths, seconds, plus `Timing.all` and `Timing.cap` = 0.25 s), `AereMotion.Curve` (`fastStart`, `exit`, `softStart`; `timingFunction` for Core Animation, `value(at:)` for hand-driven animations, `initialSlope`), `AereMotion.Kind` (duration and curve per blend kind; leaving kinds use `exit`).
- Sites keep their old names as aliases that read the token, so the test hooks and tests are unchanged: `BrowserRootView.sidebarAnimationSeconds`, `SpaceSlideController.slideSeconds / settleBase / settleRange`, `WebViewHostContainerView.blendPaintGrace`, `AereSettingsTabsView.defaultTransitionDuration`, `SpaceColorTransition.duration`, `CopiedToastView.fadeDuration`. Hooks unchanged: `sidebarAnimationOverride`, `SpaceSlideController.animationOverride`, `AereMotion.durationOverride`, `AereSettingsTabsView.transitionDuration`, `SpaceColorTransition.animatesUnderTests`.
- Reduce Motion is unchanged: instant or a fade of at most `AereMotion.reducedMaximum` (0.1 s).

## Values
| Transition | Token | Old | New | Curve | Why |
|---|---|---|---|---|---|
| Sidebar collapse / expand | `sidebarCollapse` | 0.26 s, ease-out cubic | 0.19 s | fastStart | The biggest move on screen; 0.19 s still shows 3 clear in-between frames at 60 fps |
| Collapse covers fading off | `sidebarCoverFade` | 0.12 s | 0.08 s | exit | A cover is the old page's picture; it should be gone as soon as the move lands |
| Wait for the page picture before a collapse | `sidebarCoverCapture` | 0.15 s | 0.15 s (token only) | n/a | A timeout, not a transition; unchanged |
| Floating sidebar in / out | `floatingReveal` / `floatingHide` | 0.18 s both, (0.3, 0, 0.2, 1) | 0.15 s both | fastStart / exit | Hover reveal must not lag the pointer; leaving can be quicker |
| Sidebar rows moving | `sidebarRows` | 0.20 s | 0.15 s | fastStart | |
| Page tools over the address pill | `pageTools` | 0.12 s | 0.10 s | fastStart | |
| Space slide (dot click, Command Bar) | `spaceSlide` | 0.26 s ease-out cubic | 0.18 s | fastStart | |
| Space swipe settle | `spaceSettleBase` + `spaceSettleRange` × distance left | 0.20 + 0.15 × d (0.20–0.35 s) | 0.12 + 0.13 × d (0.12–0.25 s) | fastStart | Shortened further by release speed, floor `spaceSettleFloor` 0.10 s (was 0.16 s), using the new curve's start slope |
| Space colour fade | `spaceColorFade` | 0.4 s, in-out, 30 fps | 0.20 s | softStart | Hand-drawn at 30 fps, so ~6 frames; see lesson 512 |
| Tab switch crossfade | `tabSwitch` | 0.16 s | 0.10 s | fastStart | |
| Wait for an unpainted new page | `tabPaintGrace` | 0.15 s | 0.08 s | n/a | The old page stays up at most this long before the fade starts |
| Overlay cards in / out | `overlayIn` / `overlayOut` | 0.18 / 0.12 s | 0.14 / 0.10 s | fastStart / exit | |
| Command Bar in / out | `commandBarIn` / `commandBarOut` | 0.16 / 0.10 s | 0.12 / 0.08 s | fastStart / exit | |
| Peek in / out | `peekIn` / `peekOut` | 0.22 / 0.16 s | 0.16 / 0.10 s | fastStart / exit | The scale 0.94 → 1 needs a little more room than a card |
| Find bar in / out | `findBarIn` / `findBarOut` | 0.14 / 0.10 s | 0.12 / 0.08 s | fastStart / exit | |
| Settings tab switch | `settingsTab` | 0.25 s ease-out | 0.18 s | fastStart | Crossfade plus window resize |
| "Copied" toast fade | `toastFade` | 0.3 s | 0.20 s | system default | The toast still stays 1.6 s (reading time, not motion) |
| Safety timers | `safetyMargin` | 0.10–0.12 s added | 0.10 s added | n/a | Only lands a run that never ticks (occluded window) |

Not changed on purpose: the Scribble boil / loading mark / onboarding tour (drawn motion, not UI transitions; ≤ 30 fps rule), the floating sidebar's hide delay (0.35 s, a hover grace period, not an animation), the toast's 1.6 s dwell, and the Space swipe's follow (1:1 then, Zen's damped curve since 2026-12-07, [zen-space-swipe.md](zen-space-swipe.md)).

## Input never waits for a transition
- Audited: ⌘S repeated (existing tests), ⌃Tab during a tab crossfade (the selection changes at once, the ghost is click-through), the Command Bar and cards take typing while fading in (existing tests), Return while the bar fades in, a second dot click mid-slide, a swipe over a collapse.
- Found and fixed: a shortcut or click while a Space slide was settling acted on the Space that was leaving (lesson 510). Both now land the slide first.

## Tests
- `MotionTokensSmokeE2ETests` (8): all lengths positive and ≤ cap; every alias equals its token; curve properties (monotone, fast start, the Core Animation function matches); a running overlay's animation carries the token's length and curve (in and out); Reduce Motion plans ≤ 0.1 s for every kind; ⌘T and a mouse click during a settling Space slide land it first; ⌃Tab twice during a tab crossfade switches at once both times.
- Updated (read the tokens / the curve instead of cubic ease-out): `InteractiveSpaceSwipeSmokeE2ETests`, `AdversarialSpaceSwipeE2ETests` (their `easeOut` helper), `SmoothnessDemoVideoE2ETests` (settle formula, floating duration), `SpaceColorExtrasSmokeE2ETests` (frames recorded through `onFrame`, no polling).

## Checked by eye
`tools` demo recorder (`TEST_RUNNER_AERE_RECORD_SMOOTHNESS_DEMO=1 tools/e2e.sh --slot 2 -only-testing:"Aere BrowserE2ETests/SmoothnessDemoVideoE2ETests"`), frames extracted with ffmpeg: collapse (4x: header → landed over about 7 frames at 10 fps), Space dot click at 4x (old sidebar slides out, green look blends in), tab crossfade at 4x (old page dissolves into the new one). All read as motion, not a jump.

## Not verified
Real on-screen feel at 60 / 120 Hz, real trackpad and keyboard timing, the colour fade at 30 fps on a real display (6 frames), Release build.

## QA findings
Class `AdversarialFasterMotionE2ETests` (17 tests; see the file header). No product bug turned up; the findings are hardening and test lessons (#513–#516).

### Hard-coded timings grep (`Aere Browser/`, by hand)
`grep -rnE "setAnimationDuration|context\.duration|\.duration = [0-9]|CAMediaTimingFunction\(|asyncAfter\(deadline: \.now\(\) \+ [0-9]|withDuration|scheduledTimer|Timer\(timeInterval|Task\.sleep"`. Every remaining match is a token read, a timeout or a dwell, none a UI transition:
- `WebViewHostContainerView` `context.duration = 0` (an instant frame change); `SidebarView`, `BrowserRootView`, `AereSettingsTabs`, `CopyURL` read tokens (the toast fade has no explicit curve on purpose: system default, listed in the table).
- Dwell / hover: `FloatingSidebar.hideDelay` 0.35, the toast's `visibleDuration` 1.6, the zoom indicator's 1.5 s (`PageToolCards`), notices 4 / 6 s (`PageOutputCommands`).
- Timeouts, retries, polls: `WebKitTabEngine` data-store removal retry 0.25, `AutoPictureInPicture` 0.6 s settle before popping out, `ExtensionCards` 0.2 s poll, translation / password delays, `captureCovers` timeout (token `sidebarCoverCapture`), restore wake delay, memory-pressure and archive timers.
- Drawn motion left alone on purpose: Onboarding tour, loading marks, boil (≤ 30 fps rule).
The Settings tab file header still says "~0.25 s ease-out" (comment only; the length is the 0.18 s token).

### What was attacked and held
- Curve maths: dense inverse, control points, NaN / ±inf / out-of-range, x1 = 0 (#513, #514).
- Input in the first frame: ⌘S then ⌘T, ⌘S ×3 (one net toggle, counters balanced, no clock), ⌃Tab ×3 during crossfades, Esc right after a card / Peek / Command Bar opens, a click on a sidebar row while rows slide.
- #510: a key landing a settling slide switches exactly once and leaves no preview, overlay, blend alpha, clip, link or layout hook; ⌘1 then picks a tab of the Space it landed on; a click lands the slide and is hit-tested against the new layout (a row that exists only in the next Space is hit); a second switch lands the first then slides to the second; a switch to the Space already shown starts nothing; a key while the fingers hold the swipe never lands it (⌘T ends the gesture without switching).
- A tab switch during a Space slide leaves one page and no ghost; a card leaving while the Command Bar arrives; Peek opened during a collapse.
- Colour fade: first tick not already ≥ 65 % faded, 3–9 frames, monotone, lands exactly at alpha 0, a second change restarts from 1, no timer left.
- Reduce Motion with every override set: collapse and slide instant, colour change instant, every blend plan ≤ 0.1 s.

### Not verified
Occluded / hidden windows landing instantly (the real branch only runs outside the test host), real display links (tests hold the clocks), real 60 / 120 Hz feel, the Settings window's resize animation (covered by its own suites).
