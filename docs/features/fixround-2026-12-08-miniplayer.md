# Fix round 2026-12-08: the miniplayer shows a crop of the live page

Owner's report: a video popped out into the floating miniplayer often doesn't play there, and the page is broken
after Back to Tab. Owner's decision for this round: keep the custom floating `MiniplayerPanel` (not native PiP), but
never change the page: no style or attribute writes, no class changes, no inserted elements, no scrolling, no
page-world globals. Reading the page in the `"aere"` content world, keeping aere-world JS state, and media calls
(play / pause / seek / mute / volume) are allowed.

Lessons #910–#919 (block #910–#929).

## Root causes (old code at `cce184a`)

1. **The old design rewrote the page's DOM to isolate the video** (`MiniplayerController.swift` `isolateScript`,
   lines 539–716, run at line 114 before the web view moved). It wrote `!important` inline styles on the video
   (`position: fixed; inset: 0; width: 100vw; height: 100vh; z-index: 2147483647 …`, lines 652–680), on **every
   ancestor** (`position: static`, `transform: none`, `overflow: visible`, … lines 607–638; `html` / `body` got
   `overflow: hidden; background: #000`, line 635), and on **every ancestor's siblings** (`visibility: hidden;
   opacity: 0; z-index: -1`, lines 640–650). `restoreScript` (lines 718–725) put the style attributes back and
   called `window.scrollTo` (line 696).
   - Players that lay themselves out from their own box fight this. YouTube's `#movie_player` (and the test's
     YouTube-like fixture) sits in a padding-top aspect box with absolutely positioned children; with every
     ancestor forced to `position: static` the box collapsed to height 0, and the player's own resize / timer
     handler then wrote `height: 0px` over the video. Measured: fixture video box during the pop-out
     `(0, 0, 628, 0)` instead of `(24, 56, 498, 280)`; real YouTube `#movie_player` `(0, 56, 960, 0)`. A video of
     height 0 shows nothing (black panel).
   - The page's MutationObserver saw hundreds of foreign writes (`player:style` 79, `video-container` 56,
     `fw-video` 49, `primary` / `player-outer` / `columns` 44 each in one pop-out).
   - Restoration is guesswork for a framework page: the old inline styles came back, but whatever the page's own
     scripts did in reaction (collapsed boxes, re-laid-out controls, scroll handlers) did not.
2. **The web view was resized to a 960 pt "reference" viewport** (`MiniplayerPanel.swift` line 20
   `referenceWidth = 960`, line 247 `webView.frame = … referenceSize`), so the page re-laid out twice (2 `resize`
   events in, 2 out; `innerWidth` 830 → 960 → 830 in the test host, 1230 → 960 → 1230 in a desktop-sized window).
   Responsive pages flip layout at such a change (YouTube's watch page goes from two columns to one below
   ~1,017 px).
3. **The scale was a Core Animation layer transform** (`MiniplayerPanel.swift` line 270,
   `CATransform3DMakeScale`). AppKit doesn't see layer transforms: `webView.visibleRect` was `(0, 0, 360, 202.5)`
   while the layer drew `(0, 0, 960, 540)`, so the view geometry WebKit reads (what is on screen) covered 16 % of
   what the panel showed (real YouTube: visible area 72,900 pt² vs 466,560 pt² for the video).
4. **There was a hidden gap**: the web view left its pane at the tab switch and only moved into the panel when the
   isolate script answered (line 114 → line 147). In the real app the leaving page sits in the tab-blend ghost for
   0.10 s (#484) and then leaves the window; under the test host it left the window at once. Out of a window, WebKit
   treats the page as hidden (silent videos pause, timers throttle).
5. **HUD / Now Playing play did nothing for a video without an audio track** (`AereWebView.swift` lines 291 and
   309): `navigator.mediaSession.callActionHandler({ action: 'play' })` doesn't throw when the page registered no
   handler, so `viaSession` returned true and `el.play()` was never called; WebKit's own fallback only covers an
   element with an audio session. The silent video stayed paused after HUD play (and after the return).

## Why the old tests passed

- They asserted the implementation, not what the user sees: `position: fixed`, `z-index: 2147483647`,
  `rect.width == 960`, `innerWidth == 960`, `layer.transform.m11 == viewport / 960`
  (`MediaE2ETests+MiniplayerPanel.swift` at `cce184a`, lines 62–81 and 196–212), and that the inline styles
  came back afterwards.
- "Still playing" was `!video.paused` (line 61). A video of height 0 or one AppKit thinks is mostly off screen still
  reports `paused == false` while time advances; no test counted presented frames or looked at what the panel
  shows.
- The fixtures had fixed-size videos in static boxes: no page that lays itself out, no padding-top box, no
  `resize` handler, no MutationObserver.
- No test played a video without an audio track and pressed the HUD's play.
- Under the test host transitions are instant, so the tab-blend ghost of the real app never ran.

## What changed

- **`MiniplayerPanel`**: `referenceWidth` / `referenceSize` / `updateWebViewScale` are gone. The viewport holds a
  `MiniplayerLensView` (`aere.miniplayerLens`, flipped, clips, never hit-tested). `attach(webView:aspectRatio:
  fallbackSize:)` moves the web view into the lens at the frame size it had in its pane (origin 0, no autoresizing,
  no transform). `setCrop(_:)` stores the crop (web view frame space, points, top-left); `layoutLens()` sets the
  lens's frame to the crop fitted aspect-fit and centred in the viewport and its **bounds to the crop**, so AppKit
  scales the coordinate space (black letterbox around it). No crop yet → the lens is transparent (black viewport).
  Pinch / resize / snap / drag call `layoutLens()`; `adoptVideoAspectRatio(_:)` re-sizes the panel when the video's
  aspect changes (not during a gesture). `detachWebView()` takes the web view out of the lens (a web view its pane
  already took back is left alone) and gives it `[.width, .height]` again.
- **`MiniplayerController`**: `isolateScript`, `restoreScript` and `pollStateScript` are gone. `probeScript` is the
  only look at the page: it picks the video (`pipCandidate` priority) when asked fresh or when the chosen one left
  the document, keeps it as a `WeakRef` in the aere world (`window.__aereMiniplayer`, invisible to the page), records
  `__aereMedia.lastPiPCandidate`, and answers `{ status, visible, innerWidth, innerHeight, aspect, media }` where
  `visible` is the video's picture (content box with `object-fit` / `object-position` applied) clipped to the
  element and to the viewport, in CSS px. Points = CSS px × `webView.bounds.width / innerWidth`.
  - `enter` stages at once: when the tab isn't shown by its pane in a window, the web view moves into the lens and the
    panel is presented in the same turn as the tab switch (taken from the blend ghost in the real app, which lands
    the blend), then the probe answers and the crop appears. A failed probe (no video, tab shown again, navigated,
    closed) puts the staged web view back out of the panel and reports as before (`no-video`,
    `error:InvalidStateError`, `error:navigated`).
  - The 0.25 s poll runs the probe: the crop follows a player that moves or resizes, a partly scrolled-off video
    shows its visible part, a fully scrolled-off or hidden one shows black (audio keeps playing), a video that is
    gone closes the panel keeping the audio. The page is never scrolled.
  - `restoreAndDetach` covers hosted and staged sessions and restores nothing in the page (nothing was changed).
    Hooks and API unchanged: `onJumpToTab`, `onRestoreTabView`, `hostWindowProvider`, `enterManual`, `exitManual`,
    `update(displayed:…)`, `tearDownAll`, `forget`; `AutoPictureInPicture` (incl. the native PiP fallback) is
    untouched.
- **`AereWebView.swift`** (`__aereMedia.play` / `toggle`): after asking the Media Session, the element is played
  directly if it is still paused 120 ms later (#912).
- **Tests**: old implementation assertions replaced (see below); the gesture test checks the web view keeps its
  pane size instead of 960 pt; `MediaE2ETests.tearDownWithError` resets the `AereMotion` hooks.

## Tests

New (`Aere BrowserE2ETests/Features/Media/MediaE2ETests+MiniplayerLens.swift`):

| Test | Checks |
|---|---|
| `testMiniplayerNeverTouchesThePageAndReturnsItUnchanged` | Page with a MutationObserver (attributes, childList, characterData, subtree), resize / scroll / visibilitychange counters armed two animation frames after the test's own scroll; rVFC frames ≥ 10 in 0.9 s in the panel; web view frame == pane size; `innerWidth` / `innerHeight` / video box unchanged; no mutation, resize, scroll or hidden state; after return same video / control boxes, scroll, `elementFromPoint` at the control is the control, a real click lands on it; no scaled ancestor, identity transform |
| `testMiniplayerFrameworkPlayerKeepsItsLayoutAndControls` | YouTube-like player (padding-top box, absolute player, script sizing the video and controls on resize and every 250 ms, foreign writes separated with `takeRecords()`): video keeps its box while popped out, no foreign writes, AppKit and Core Animation agree on the shown area and it covers the video, layout identical after return, a real click on the player's own button works |
| `testMiniplayerPlaysLiveInThePanelAndContinuesAfterReturn` | Twice (video with an inaudible audio track; video with no audio track): `currentTime` +1 s in 1.7 s, not paused, `visibilityState` visible, ≥ 15 rVFC frames, the panel shows the video's box; HUD pause / play / skip ±15 s / mute / unmute act on the element; after return time didn't jump back, still playing, frames keep coming, same box |
| `testMiniplayerCropFollowsTheVideoWithoutResizingTheWebView` | `visibleRect` == the video (CSS px, 1.5 px), aspect-fit and centred in the viewport, pane size kept; panel resize re-maps only; the page moving its player is followed within 0.8 s; the page scrolling the video partly off shows only the visible part; after return frame == pane bounds, no scaled ancestor, the whole page visible |
| `testMiniplayerTakesTheLeavingPageFromTheTabBlendInTheSameTurn` | Real app's tab switch (blend hook on): in the same turn the web view is in the panel's lens (never out of a window), nothing left in the ghost, blend landed, pane size kept; then the crop is the video and it plays; clean return |

Opt-in (`Aere BrowserE2ETests/Suite/RealMiniplayerE2ETests.swift`, `--real-sites`): a YouTube watch page in a
desktop-sized window (1230 pt pane), muted at the WebKit level, one load, consent wall = skip. Prints
`MINIPLAYER-REAL` lines.

Rewritten (old assertions were the old design): `testMiniplayerPanelReparentingScalingAndHibernationGuard` (pane
size, lens, identity transform, crop, resize keeps `innerWidth`), `testMiniplayerTransformedAncestorsAreLeftAloneAndScrollIsKept`
(was `testMiniplayerDOMIsolationAndFullRestorationOnReturn`: every style / box / scroll of the video and its
transformed / filtered / contained ancestors is identical before, during and after, and the panel shows only the
video's box), `testMiniplayerCSSLevel2TransformsContainerOverflowAndSiblingOverlayQA` (nothing in the page changes,
the lens shows the rotated video's box), `testMiniplayerDirectUpdateExitManualAndRapidSwitchQA` and
`testMiniplayerReplacementNavigationIdempotencyAndAspectClampingQA` (lens instead of viewport, a refused manual
enter never takes the shown web view, aspect clamping never resizes the web view, crop maps aspect-fit),
`testMiniplayerRealEventTrackpadPanWheelPinchDragAndDoubleClick` (pinch keeps the pane size).

### Evidence

Old code (`cce184a` app files, new tests), `tools/e2e.sh --slot 2 --wait -only-testing:…` the five new tests:
**0 of 5 pass**. Failure messages, abbreviated:

- NeverTouches: `(960.0, 540.0) is not equal to (830.0, 702.0) - The web view keeps its pane size`;
  `innerWidth 960 ≠ 830`; `innerHeight 540 ≠ 702`; `video (0, 0, 960, 540) ≠ (40, 100, 480, 270)`; mutations
  `["attributes:player:style", …, "attributes:mp-video:style", …]`; `2 ≠ 0 - The page got resize events`.
- FrameworkPlayer: `(0.0, 0.0, 628.0, 0.0) ≠ (24.0, 56.0, 498.0, 280.0) - The player's video keeps its box`;
  foreign writes `["attributes:video-container:style", …]`; `AppKit and Core Animation disagree on the shown page
  area: (0, 0, 360, 202.5) vs (0, 0, 960, 540)`; `2 ≠ 0 - The player saw resize events`.
- PlaysLive (both variants): `The video has its box ((0.0, 0.0, 628.0, 0.0))`; the panel doesn't show the video;
  silent variant also `HUD play resumes the page's video` failed, then `Time did not jump back` (2.28 = 2.28),
  `Still playing after the return`, `Frames keep coming` (72 = 72).
- CropFollows: `visibleRect is the video (visible (0, 0, 360, 202.5), video (0, 0, 960, 540))`; pane size
  `(960, 540) ≠ (830, 702)`; aspect-fit / centring failed; resize, move and partly-scrolled cases failed.
- TakesTheLeavingPage: `Taken into the panel in the same turn`, `Never out of a window on the way`, the web view
  still in the ghost, blend not landed.

Real YouTube, old code: web view `(960, 540)` vs pane `(1230, 922)`, `innerWidth` 960 in the panel,
`#movie_player` `(0, 56, 960, 0)`, `visibleRect (0, 0, 360, 202.5)` → `The page is not resized in the panel` and
`What the panel shows is the video: 72900 not > 466560` failed. (Playback itself advanced in the test host, and the
watch page's boxes came back after the return there.)

New code (`9cd3559` + `3f3c4cc`):

- `tools/e2e.sh --slot 2 --wait -only-testing:"Aere BrowserE2ETests/MediaE2ETests"`: 24 / 24 pass, 0 data stores
  left (23 / 23 before the blend test was added). One earlier full run had 23 / 24: the favicon scenario
  `FaviconsSmokeE2ETests.testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc` saw `diskHits` 2
  instead of 1 after a relaunch (no video, no miniplayer involved); it passed 2 / 2 alone and in the next full run.
- Cross-feature: `ShortcutsE2ETests/testAutoPictureInPictureOnSwitchesAndEdgeCases`,
  `SpaceSwitchE2ETests/testMemoryPressureSplitEaselPeekDialogsAndAutoPiPDuringSlides`,
  `WindowsE2ETests/testDragsBetweenWindowsEdgeCasesAndTheCrossProfileBanner`,
  `CrossFeatureE2ETests/testSplitHibernationCollapseInspectorAndReduceMotion`: 4 / 4 pass.
- Real YouTube (`--real-sites`): pass. Before / in panel / after: player `(16, 68, 843.75, 474.6)`, video
  `(16, 68, 844, 475)`, controls `(28, 483.6, 820, 59)` identical in all three; `innerWidth` 1230 throughout; web
  view `(1230, 922)` == pane; `visibleRect (16, 68, 844, 475)` == the video; frames 59 → 179 in 2 s in the panel;
  still playing after the return.

## Not tested / limits

- The owner's real desktop: the panel at `.floating` level with WebKit's occlusion detection on (the test host
  switches it off, #159), real trackpads, the real compositor's look of a bounds-scaled web view.
- A video entirely scrolled out of the page's viewport shows black (the page is never scrolled; the web view only
  draws its viewport). Audio keeps playing; scrolling the tab back into view and popping out again fixes it.
- Whatever the page draws over its video (YouTube's control bar on hover, overlays, captions) is shown in the panel
  too: the crop shows the page as it is.
- `object-position` with keywords or `calc()` falls back to centre; a rotated video is cropped to its bounding box.
- Release build untested.

## Lessons

- **#910** Never present a page's video by rewriting the page (inline `!important` styles on the video, its
  ancestors and their siblings): crop the live web view instead — the web view keeps its pane size inside a
  clipping view whose bounds are the video's rect. The page can't notice.
- **#911** Players that lay themselves out from their own box (padding-top aspect boxes, absolute children,
  resize / timer handlers writing `style="width; height; left; top"`) collapse when an ancestor is forced to
  `position: static`, and then overwrite the forced video size: YouTube's `#movie_player` went to height 0.
- **#912** `navigator.mediaSession.callActionHandler({ action: 'play' })` doesn't throw when the page has no play
  handler, and WebKit's fallback only plays an element with an audio session: a video without an audio track
  stayed paused. Play the element directly when it is still paused shortly after.
- **#913** A layer transform scale is invisible to AppKit: `visibleRect` and `convert` reported 360 × 202.5 of a
  layer drawing 960 × 540. Use bounds scaling on a superview when a web view must be shown scaled, and test with
  both AppKit and Core Animation geometry.
- **#914** Resizing a web view to a fixed "reference" width fires `resize` twice per round trip and flips
  responsive layouts (YouTube's two columns become one below ~1,017 px). Keep the pane size.
- **#915** Take the web view in the same turn as the tab switch (from the tab-blend ghost in the real app; the
  blend lands when its ghost loses the view) so the page never leaves a visible window; probe the page afterwards.
- **#916** Assert what the user sees, not the mechanism: presented frames (`requestVideoFrameCallback`), the
  video's box, `visibleRect` against the video, page geometry before / during / after, and every mutation the page
  didn't make itself. The old tests asserted `position: fixed` and `transform.m11` and passed with a black panel.
- **#917** A `window.scrollTo` dispatches its `scroll` event at the next rendering update: arm page-side counters
  two animation frames later or the test's own scroll is counted (a flaky "1 scroll event").
- **#918** A fixture that holds the motion clock (`AereMotion.durationOverride` / `holdsClock`) must reset it in
  the class's `tearDownWithError`: an assertion with `continueAfterFailure = false` skips `defer`.
- **#919** Under the test host transitions are instant, so the real app's tab-blend path (web view in a ghost for
  0.10 s) is only covered when a test turns the blend on.

## QA round (adversarial tests of the redesign)

Tests in `Aere BrowserE2ETests/Features/Media/MediaE2ETests+MiniplayerLensQA.swift` (lessons #920–#929 block; used
#920–#923). Their page fixtures watch themselves (`__fx`: MutationObserver, resize / scroll / visibility counters,
`requestVideoFrameCallback` frame counts) and are built by `registerLensQARoutes()`.

| Test | Checks |
|---|---|
| `testMiniplayerQAEveryExitLeavesThePageUntouched` | HUD play / pause / skip / seek / mute / wheel volume, then every exit: close keeping audio, tab closed while popped, navigation away, replacement by another video tab, window teardown. Zero mutations / resizes / scrolls; web view back in its pane at the pane's size; nothing left in the lens |
| `testMiniplayerQARacesRapidSwitchesAndWindowResize` | Tab shown again before the probe answers (4 rounds, stale answers never take a shown tab), A→B→A→B ×6, two video tabs swapping ×5, window resized while popped (page gets exactly the one resize on return) |
| `testMiniplayerQATabBlendInterruptions` | Real blend path (held `AereMotion` clock): return mid-fade, a third tab mid-fade, popped tab closed mid-fade; ghost empty, every blend landed, page visible |
| `testMiniplayerQAHUDActsOnTheChosenVideo` | A muted hero loop before / after the video in the miniplayer: HUD pause / play act on that video only (#920) |
| `testMiniplayerQARapidHUDTogglesKeepTheLastIntent` | Play then pause within 120 ms on a video without an audio track stays paused (#921); a page that refuses play (ad gate) gets a bounded number of attempts, no loop |
| `testMiniplayerQAGeometryAdversaries` | `object-fit` cover / contain / fill with keyword, percent and px `object-position`, page zoom 1.5 / 0.67, a 3200×1800 video in an 830×702 viewport, 32:9 and 9:16, `display: none`, 0×0, video removed mid-session (panel closes), the playing video changing between two elements (#922) |
| `testMiniplayerQASilentVideoFramesIframesAndPageVisibility` | Muted silent autoplaying video keeps presenting frames in the panel, `visibilityState` visible, no visibilitychange; video in a same-origin and a cross-origin iframe: no pop-out, a manual enter answers `no-video`, web view not stranded, page untouched |

### Bugs found

- **#920 HUD play / pause acted on the wrong element.** `__aereMedia.toggle()` chose "the first playing element, else
  the last that played" and paused *every* playing element; the miniplayer shows the element chosen by the probe.
  With a muted hero loop on the page, HUD pause also paused the hero, and HUD play could resume the hero instead of the
  video in the panel. `play` / `pause` / `toggle` take an optional element; the HUD passes the one it shows. Failed
  before the fix: `testMiniplayerQAHUDActsOnTheChosenVideo` ("leaves the muted hero loop alone": paused).
- **#921 A pending play resumed a paused video.** The 120 ms fallback (#912) was fire-and-forget: pressing play and then
  pause within 120 ms on a video without an audio track left it playing (the second press saw `paused` still true and
  played again, and the timer played it once more). Pending plays are now a cancellable intent: a pause, or a second
  toggle while one is pending, cancels it and pauses. Failed before the fix:
  `testMiniplayerQARapidHUDTogglesKeepTheLastIntent` ("The last press was pause": playing).
- **#922 The panel stayed on a paused video while another one played with sound.** The poll kept the chosen video as
  long as it was connected. When it is paused and another video plays audibly (a playlist's next element, an ad in its
  own element) the probe now chooses that one. A muted loop next to a video the person paused doesn't take over. Failed
  before the fix: `testMiniplayerQAGeometryAdversaries` (the crop stayed on the paused video).
- **#923 The page stayed `visibilityState == "hidden"` after a pop-out from the real tab-blend path.** The blend ghost
  hides itself while the web view is being taken out of it; AppKit then kept `isHiddenOrHasHiddenAncestor == true` on
  the web view although no ancestor was hidden, and WebKit goes by it: the page was hidden (timers throttled, silent
  video paused) in a visible window, also after Back to Tab. Hiding and unhiding the web view makes AppKit recompute
  (`MiniplayerPanel.repairStaleHiddenFlag`, called when the web view enters the lens and when a session ends, again one
  turn later). Only seen with the blend on (`AereMotion` held clock): instant switches and non-miniplayer blends were
  fine. Failed before the fix: `testMiniplayerQATabBlendInterruptions` ("the page went hidden").

### Findings that are not bugs

- `<video>`'s default `object-fit` is `contain` (UA stylesheet): a video box that is not 16:9 shows the picture
  letterboxed inside it; the probe is right to crop to the picture, not the box.
- `object-position` keywords come back from `getComputedStyle` as percentages in WebKit, so the keyword fallback to
  centre never triggers (`left top`, `right bottom`, `right` are placed correctly); `calc()` positions still fall back
  to centre.
- A video in an iframe (same- or cross-origin) is not offered for pop-out: the shell's media state only follows the
  main frame; a manual enter answers `no-video`. The staged web view is put back; the page is untouched.
- A tab closed with "close keeping audio" is a background tab again: its page is hidden like any other hidden tab.

### Not tested

- The real compositor look, real WebKit occlusion detection, real trackpads (unchanged from the main round).
- Split View pane removed while popped, Space slide and Peek while popped: covered by the cross-feature tests named in
  the first round, not repeated here.

## Real-site runs

`Aere BrowserE2ETests/Suite/RealMiniplayerE2ETests.swift` (opt-in, `--real-sites`, read-only, no sign-in, no consent
accepted, audio muted at the WebKit level, ≤ 2 loads per site per run). One helper (`runRealPopOut(_:blend:hud:)`,
a `Site` = player / video / control / play-button selectors + wall hints) runs three tests:

| Test | Page | Extra |
|---|---|---|
| `testYouTubeVideoPlaysInTheMiniplayerAndThePlayerIsIntactAfterReturn` | youtube.com watch page | instant tab switch |
| `testVimeoVideoPlaysInTheMiniplayerAndThePlayerIsIntactAfterReturn` | vimeo.com/76979871 (public staff pick, main-frame player) | a video in an iframe or behind a wall = skip |
| `testYouTubeThroughTheRealTabBlendAndTheHUDPlayPause` | youtube.com watch page | `AereMotion.durationOverride = 0.1` on the real clock (the 0.10 s blend with the page in a ghost), then HUD pause (clock holds still for 1 s) and play (clock moves on) on the real player |

Checks in each: boxes of player / video / control before, in the panel and after Back to Tab (±2 px); `innerWidth`
unchanged; web view frame == pane size; `visibleRect` covers ≥ 90 % of the video's picture; ≥ 15 rVFC frames in 2 s in
the panel; `currentTime` advancing, `visibilityState` visible, still playing, time not jumping back after the return.
A page-world MutationObserver (installed by the test) time-stamps every attribute write on the video or an element
containing it; the pop-out window (≈ 3.1 s) is compared with a quiet window of the same length just before it (≈ 3.5 s)
and must not exceed twice it + 5 (the site's own autohide / progress writes appear in both). The test also waits until
the video's clock passes 1 s before popping out (skip otherwise).

Run 1 (2026-12-08, `tools/e2e.sh --slot 2 --wait --real-sites -only-testing:"Aere BrowserE2ETests/RealMiniplayerE2ETests"`):
3 tests, 2 pass, 1 fail. Vimeo failed because its stream was still buffering: `currentTime` 0, `paused == false`,
0 frames **before** the pop-out too (and the clock moved right after the return) — not the miniplayer; the test now
gates on a moving clock (#924).

Run 2 (same command): **3 / 3 pass, 0 skipped**, 0 data stores left on the next run (the first run's listing showed
1, swept by the next run's `setUp`).

`MINIPLAYER-REAL` numbers, run 2 (pane 1230 × 922 pt in every row; `innerWidth` 1230 throughout):

| | player (before = in panel = after) | video | controls | visibleRect in panel | frames in 2 s in panel | time in panel | after return | ancestor writes quiet / pop-out |
|---|---|---|---|---|---|---|---|---|
| YouTube | (16, 68, 843.75, 474.6) | (16, 68, 844, 475) | (28, 483.6, 820, 59) | (16, 68, 844, 475) = video | 120 (272 → 392) | 7.67 → 9.67 | playing, 11.18, 483 frames total, visible | 0 / 0 |
| YouTube + blend | same | same | same | same | 120 | 7.64 → 9.64 | playing, 12.68; HUD pause held 9.66, play 9.68 → 11.17 | 0 / 0 |
| Vimeo | (0, 88, 1230, 625) | (0, 88, 1230, 625) | (72, 673, 1150, 32) | (59.4, 88, 1111, 625) = the 16:9 picture inside the video element | 49 (110 → 159) | 7.77 → 9.77 | playing, 11.28, 195 frames total, visible | 0 / 0 |

Run 1's YouTube rows were the same except ancestor writes quiet 5 / pop-out 0 (YouTube's autohide churn while idle;
the pop-out window had none).

No miniplayer bug found by the real sites. Default suite: the same command without `--real-sites` → 3 / 3 skipped.

Lesson **#924** "Playing" is the page's claim: a buffering stream has `paused == false`, a clock stuck at 0 and no
frames. A real-site pop-out test must first wait for the clock to move, or it measures the network.

Not tested here: Vimeo / YouTube behind a login or consent wall (skip), the real compositor on the owner's desktop,
sites whose player lives in an iframe (not offered for pop-out, see above).
