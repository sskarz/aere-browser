# Smoothness demo video

An opt-in test that records this round's motion work (sidebar collapse, floating sidebar, Space swipe and switch, state blends, Settings tabs) to `dist/smoothness-demo.mp4`: 1920 x 1180, H.264, 60 fps, about 61 s, each transition once at real speed and once 4x slower. `dist/` is gitignored; never commit the file.

## Record it
```bash
TEST_RUNNER_AERE_RECORD_SMOOTHNESS_DEMO=1 tools/e2e.sh --slot 2 \
  -only-testing:"Aere BrowserE2ETests/SmoothnessDemoVideoE2ETests"
```
(`tools/e2e.sh` passes the environment through; xcodebuild hands `TEST_RUNNER_*` to the host as `AERE_RECORD_SMOOTHNESS_DEMO=1`.) Without the variable the test skips. `TEST_RUNNER_AERE_DEMO_SECTIONS=a,c` records only some sections (letters below). A full run takes about 3 minutes. Nothing is shown on the desktop; the host windows stay ordered back and no screen recording permission is needed.

Code: `Aere BrowserE2ETests/Smoke/SmoothnessDemoVideoE2ETests.swift` (script, fixture pages, sections) and `Aere BrowserE2ETests/Harness/SmoothnessDemoRecorder.swift` (frame composition, caption strip, AVAssetWriter). No production code was added or changed.

## How a frame is made
1. The transition runs on its injectable clock, held (`BrowserRootView.holdsTransitionClock`, `SpaceSlideController.holdsClock`, `AereMotion.holdsClock`; the sidebar slide's layers are paused by hand, see b). The test steps it one 60 fps frame at a time: real speed is `duration x 60` frames, 4x slower is four times as many frames over the same curve (t = i / N). Durations are the production values, read from `AereMotion.Timing` since round 2 (collapse 0.19 s, floating slide 0.15 / 0.12 s, click switch 0.18 s, settle 0.12-0.25 s from the production formula and the recorded release speed, AereMotion kinds 0.08-0.16 s, Settings 0.18 s). A 0.4 s still comes before and after each transition.
2. `capture(window:)` composes the window from its Core Animation layer tree (`CALayer.render(in:)`), with every visible web view replaced by a `takeSnapshot` picture drawn by a small `PictureView` stood above it inside the same pane, so pane opacity, ghosts, covers and card transforms act on it (lesson #63: remote web layers do not render in process). The Command Bar's panel is rendered the same way at its screen offset.
3. The caption strip (dotted paper, a Scribble card with the title in New York italic and one red marker underline, a smaller card with the speed) is drawn above the 1920 x 1080 window picture, 100 px tall.
4. Window: 1536 x 864 points content, scaled 1.25 to 1920 x 1080. Light appearance. Three Spaces (Studio / Garden / Harbor) with a red, green and blue custom colour; fixture pages (`/demo/page?n=<name>&h=<hue>`, registered by the test) with a header, a striped picture, a colour strip, three gradient cards and a footer, so a flash, a blank strip or a stretched picture shows. Pages are loaded in every Space before recording so landing on a Space never shows a loading page.

### Why the model tree with presentation values (read before touching the recorder)
- AppKit's root layer is geometry flipped (y down). `render(in:)` ignores the receiver's own flag, so the whole window came out upside down (pill at the bottom, page mirrored) until the context was flipped for it.
- Rendering a presentation layer (`layer.presentation()?.render(in:)`) mirrors things under flipped views; the model tree renders correctly. So the model tree is rendered with every attached `CABasicAnimation`'s key path set to its presentation value for the render and put back right after, with no commit in between (the animations are untouched, so a held clock keeps scrubbing).
- `render(in:)` also ignores the receiver's own opacity and transform; the recorder applies them (the Command Bar card fades and scales on its own layer).

## Sections (video time) and how each is driven
| | Clips (start time) | Driven by |
|---|---|---|
| intro | 0.0 | still |
| a. Sidebar collapse / expand | real: collapse 1.6, expand 2.7; 4x: collapse (header button) 3.7, expand 5.6 | real ⌘S key equivalent and the real header button; `advanceTransition(toFraction:)` over 0.19 s |
| b. Floating sidebar | reveal 7.4, hide 8.4; 4x: reveal 9.4, hide 10.9 | `setSidebarRevealed`; layers of the root's subviews paused before the call, `timeOffset` scrubbed over 0.18 s |
| c. Interactive Space swipe | real: short drag springs back 12.4, drag + land 14.1, flick 15.8; 4x: 17.0, 21.4, 25.9 | real phased scroll events through `window.sendEvent` with synthetic timestamps (gesture time = frame time / slowdown, so the tracker sees the real speed); the settle through `spaceSlide.advance(toFraction:)` |
| d. Click / Command Bar Space switch | real: dot click 28.3, Command Bar switches 29.4; 4x: 30.5, 32.4 | `sidebar.onSelectSpace`, `switchToSpace(_:animated: true)`, `spaceSlide.advance` over 0.18 s |
| e. State blends | real: tab switch 35.1 and 36.0, History card 36.8, Command Bar 38.3, Peek 39.8, sidebar rows 41.4, find bar 43.0; 4x: 44.4 to 57.2 | `AereMotion.durationOverride` per kind (the production duration), `advanceAll(toFraction:)` |
| f. Settings tabs | real: 59.4, 60.5, 61.6 (General to Privacy to Appearance to Browsing); 4x: 62.6, 64.5, 66.3 | see below |

Exact marks are printed by the run (`DEMO: mark <name> at <s>`); the times in this table are round 1's. Round 2 (shorter durations) moved them earlier: collapse 1.6 / 2.6 (real), 3.6 / 5.1 (4x); floating 6.7–10.0; swipe 11.4–23.9; Space click / command 25.9–29.5; blends 31.5–51.3; Settings 53.3–59.5; total 61.0 s.

## Frames that are composed approximations (not render-server output)
Every frame is composed in process, never captured from the screen. Specifically:
- **All sections:** web pages are `takeSnapshot` pictures, not live web layers; vibrancy, the window's own chrome and shadow, the Command Bar panel's shadow and the Settings window's frame are not drawn (Settings gets a drawn ink outline and checker shadow instead). Text and layers are rendered by `CALayer.render(in:)`, which is close to but not identical to the compositor (no backdrop filters, slightly different antialiasing).
- **a. Sidebar collapse:** layout is the real held transition and the web view is really resized every step (round 2: live resize, no covers). The page picture of each frame is a `takeSnapshot` taken after that step, which waits for WebKit's layout at that width, so the video shows the page already laid out at every width: the ~10–30 ms by which a real page trails the card (and the page-colour strip behind it) is not visible in the video. The demo page has a striped blue gutter at its left edge so the page edge can be followed.
- **b. Floating sidebar:** the real Core Animation slide, scrubbed by pausing the layers and moving their `timeOffset`; the frames are composed from presentation values.
- **c, d. Space swipe / switch:** the real tracker, controller and preview; layer overlays blend by opacity values composed in process. As in the app, the page card changes only at landing (the video shows that honestly).
- **e. State blends:** the real held `AereMotion` runs; opacity and scale come from presentation values (the true crossfade of two live web views is two snapshots composed with the pane's opacity). The Command Bar is a separate panel composed at its offset with its own opacity and scale.
- **f. Settings tabs: manual replay, the most approximate.** The real transition is an `NSAnimationContext` frame animation of the window plus a page crossfade, render-server driven and impossible to hold. The test selects the tab at once (as under the test host), then replays the same two motions by hand frame by frame on the real views: the window's height eases from the old to the new frame (CA ease-out curve, top-left fixed) and the old and new pages are alpha-blended. The pages, tab strip and sizes are real; the stepping is mine, not the app's.

## Not shown / limits
- No "before" clip (the old `NSAnimationContext` collapse that snapped the web view to its final width): reproducing main f2a6c4b's behaviour needs the old code, and a production flag just for a video was not worth it. Round 2 skipped a "previous (224270d) vs now" collapse clip for the same reason and because this recorder could not show the old covers honestly (`render(in:)` drew the clipped page instead of the stretched cover).
- No Reduce Motion section.
- Real trackpad feel, real 60/120 Hz display-link motion, real occlusion and the Release build are not shown; the clocks are held and stepped.
- The Space swipe drag is synthesized (steady or decelerating finger travel), not a recorded human gesture.
- The recorder's own checks: `failedCaptures` must be 0, the file is read back (size, duration), and no `AereMotion` run is left active. A frame check by eye is still the way to judge the result: extract frames with `ffmpeg -ss <t> -i dist/smoothness-demo.mp4 -frames:v 1 f.png`.

## Lessons (not numbered; no block was reserved)
- `CALayer.render(in:)` on AppKit's flipped root: flip the context for the receiver, render the model tree (not `presentation()`), and apply the receiver's opacity / transform yourself. A `PictureView` / image view stood above a web view must be an ordinary view in the same pane, so the pane's layer effects act on it.
- `layer.render` of the stand-ins needs `window.displayIfNeeded()` first (bitmaps are drawn lazily) and `CATransaction.flush()` before reading presentation values.
- A held NSAnimationContext slide (b) only holds if the layers are paused (`speed = 0`) before the animations are added, as `AereMotion` does; thaw with `removeAllAnimations()` + `speed = 1` + `timeOffset = 0`, then wait for `slidesInFlight == 0` (its completion still runs).
- Scroll gestures read the event's own timestamp: synthesize it from the frame clock, not wall time, or a slow frame loop turns a gentle drag into a flick (and the 250 ms rest into nothing).
