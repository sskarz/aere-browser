# Miniplayer and media controls

A playing video whose tab you leave pops out into Aere's own floating panel, the miniplayer. The panel shows only the
video, never the page around it, and Aere never changes the page's DOM or styles. The sidebar's media card, the
miniplayer and macOS Now Playing share one set of controls.

Lessons **#950 to #981 are written only on this page** (search for the number). #910 to #924, #1080 to #1083, #1600 to
#1608, #1900 to #1903 and #2345 are in full in [`bugs-and-lessons.md`](../bugs-and-lessons.md).

| File (`Aere Browser/`) | What it does |
|---|---|
| `Features/Media/AutoPictureInPicture.swift` | Decides when a video pops out and goes back; one per window |
| `Features/Media/MiniplayerController.swift` | One session: probe, presentation, polling, every ending |
| `Features/Media/VideoOnlyPresentation.swift` | WebKit's video-only view in our panel (A), the fallback style sheet (B) |
| `Features/Media/MiniplayerPanel.swift` | The panel, its lens, resize and snap, the hover controls (HUD) |
| `Features/Media/MiniplayerPointer.swift` | Gesture routing by screen location, pointer hiding, gesture mode |
| `Features/Media/MiniplayerGestures.swift` | Pure maths: throw speed, corner snap, rubber band, size limits |
| `Features/Media/MediaTransport.swift`, `MediaControlsView.swift`, `NowPlaying.swift` | Skip, seek and track calls; the sidebar card; Control Center and media keys |
| `BrowserShell/BrowserWindowController+ScreenPresence.swift` | A window that leaves the screen |
| `Engine/AereWebView.swift` (`AerePageScript`) | `window.__aereMedia` and the media report, in the isolated `aere` world |

## When it opens and closes

- **Opens** when a tab leaves the set its window shows (tab, Space or split change), or when the window leaves the
  screen, if the video plays with sound and allows picture in picture (`shouldPopOut`; muted hero loops never pop out,
  #232). Only the page's own mute counts: a video in a tab the
  person muted still pops out and stays muted, because the page cannot see that mute. The basic rules are in [m13b](m13b-shortcuts-search-pip.md). The media card's Picture in Picture button opens it by hand.
- **Off screen** (#1600) means minimised or not on the active macOS Space. ⌘H does not count: it hides the panel too
  (#1606). While away the page card lets go of the tab, because the miniplayer never takes a web view its pane still
  shows. On return the card is shown again only if it let go of a page (`cardLetGoWhileAway`); otherwise every Space
  switch would take the keyboard focus out of the page.
- **Not** for a page in element fullscreen: WebKit moves it to its own Space, which looks like "off screen", and popping
  out threw the video straight out of fullscreen. Not for a tab that another window's card shows (#2343).
- A video in an iframe is never offered: the media report follows the main frame only.
- A tab in the miniplayer never sleeps (`isHostedInMiniplayer`).
- `aere.media.useNativePiP` (default off, no switch in Settings) sends pop-outs to Apple's window instead.

**Leaving a tab again right after Back to Tab.** The page still reports "in picture in picture" until WebKit's leave
event arrives, and a person's own picture in picture must never be closed or replaced (#232). So:

- (#965) While our presentation is still closing, the tab is remembered and asked again when WebKit has ended it
  (`retryAfterOwnClose`). After that a stale flag counts as ours for at most 2 s (`pictureInPictureIsOurs`). A new
  request waits until WebKit has left the old presentation (at most 1.5 s), or WebKit drops it.
- (#979, #981) A tab refused only because of that flag is followed until the page reports leaving, and then pops out. There
  is no timer: the first version gave up after 1.5 s, and a report later than that on a busy Mac meant no miniplayer at all.
- The card's own check while the window is away ignores the flag. Sharing `pictureInPictureIsOurs` with it was tried: the
  card kept a page the miniplayer then took, and the return showed a blank card (#1606).

**Space slide.** When the slide's target shows the video, the panel goes clear before the video is given back, so
WebKit's black hand-over frame is not seen. See [zen-space-swipe.md](zen-space-swipe.md).

## Endings

| Ending | What happens |
|---|---|
| Back to Tab, double-click | The window comes forward, the tab is selected first, then the presentation ends |
| × | Pauses the video, then closes (`closeAndPause`) |
| Minimize | Closes, the video keeps playing in its tab. WebKit can pause it on the way back inline, so play is sent again at 0, 0.35, 0.8 and 1.6 s if it was playing (#1083) |
| Media card's "Close Miniplayer", tab shown again | The video goes back into its page, still playing |
| The page leaves picture in picture, navigates, its process ends, the video goes | The panel closes |
| Tab closed, replaced by another video, window closed, app quits | Ends at once (`immediate`) |

- In the slow endings the panel stays up until WebKit has put the video back, at most 1.5 s (`closeCap`). A drag, resize
  or scrub ends when the closing starts, not when the panel goes (`endInteraction`): a scrub left running kept
  `isScrubbing` set for the next video (#970).
- (#957) Closing a tab does not end WebKit's presentation within 2 s, so the controller ends it before the web view goes.
- (#958) If our host view goes first, WebKit still thinks the video is in picture in picture:
  `closeAllMediaPresentations` brings it back.
- (#968) `orderOut` and `close` themselves remove the event monitor and give the pointer back, because the panel can be
  ordered out by something other than `dismiss`.
- (#975) A page that asks for picture in picture itself gets Apple's window, and Aere does not pop that tab out (#232).

## A: WebKit's own video-only view in our panel

(#950) WebKit's macOS picture in picture already builds a view with nothing but the video: `WebVideoViewContainer`, holding
`WebAVPlayerLayer`, the video's remote layer (`CALayerHost`) and captions. Aere asks for the normal mode
(`webkitSetPresentationMode('picture-in-picture')` from the `aere` world, no user gesture needed for a playing video),
intercepts the hand-over to PIP.framework, and puts that view into the panel's `VideoOnlyHostView`. The web view stays in
its tab. Page content cannot appear, because no web view is in the panel.

Order in `enter`: the panel appears at once, black; a read-only probe finds the video; then
`VideoOnlyPresentation.enter` claims WebKit's next presentation, with a 1.5 s time-out (`videoOnlyTimeout`). Only one claim
can be open in the app; a second one at that moment gets `busy` and uses the fallback.

Rules, each learned from a failure:

- (#951) `dismissViewController:` is inherited from `NSViewController` and throws for a controller AppKit never presented.
  Every controller we took is remembered (weakly), and all its dismissals are ours, even after the session.
- (#952) Answer WebKit in the next turn, never inside its call. It sets its state after `present…` and
  `dismissViewController:` return. The first `resizeWithOldSuperviewSize:` completes the entry; a synchronous
  `pipDidClose:` pauses the video.
- (#953) WebKit moves the remote view's **layer** into the player layer, not the view. Look for it in the layer tree
  (`contextId` ≠ 0).
- (#954) Install the interception, read the implementations back, and only then let anything ask for picture in picture.
  Uninstall only with no live session. Under the XCTest host an unclaimed presentation is swallowed into a holder outside
  any window, so no Apple window opens on the desktop. In the app it goes to Apple's window (the page's own button).
- (#969) A presentation can arrive after the claim timed out or was withdrawn. For 4 s (`lateClaimWindow`) it is swallowed
  in the app too, and the video goes back inline. `install()` installs before it reports a test's forced failure, so
  swallowing works then as well.
- (#976) A claim is open until its time-out has **run**, not until its deadline. On a busy main thread a presentation in
  that gap counted as unclaimed and opened Apple's window.

**Private names** (listed in `tools/private-api.txt`): `PIPViewController` (`presentViewControllerAsPictureInPicture:`, with and
without a completion handler, `dismissViewController:`), `WebVideoPresentationInterfaceMacObjC` (`pipDidClose:`,
`boundsDidChangeForVideoViewContainer:`, `superviewDidChangeForVideoViewContainer:`), `WebVideoViewContainer`. For B:
`_WKUserStyleSheet`, `_addUserStyleSheet:`, `_removeUserStyleSheet:`. Every name is checked at run time. PIP.framework changes between
releases, so the fallback is automatic, never a version list. Run `testVideoOnlySpikeRuntimeNamesAndInstall` on each new macOS.

**What the page sees:** the standard events and mode of picture in picture, `visibilitychange`, and a `pause` then `play` for a
silent video, which goes on playing while its tab is hidden (#955). Its `pictureInPictureWindow` always reads
360 × 203 and never fires `resize` (#962), so a page cannot fit anything to our panel. YouTube toggles a few classes on its
player when it notices picture in picture; Aere writes nothing.

## B: the fallback, a crop of the live page

Used when a name is missing, the check fails, WebKit answers with an error or the claim times out (`lastFallbackReason` says which).
The live web view moves into the panel's `MiniplayerLensView`: the lens's bounds are the video's visible picture, its frame
is that rectangle fitted into the panel, and AppKit does the scaling. The web view keeps the exact size it had in its pane.

- A user style sheet scoped to that one web view hides everything but the video (`visibility`, never `display`), and is
  removed exactly on return. Its selector is an `nth-child` path checked against a list of allowed characters. (#963) Test such a
  list with real generated input: it once lacked `c`, and refused every selector.
- (#966) After B's hide, compare computed styles in tests without `visibility`; after the return they must match in full.
- (#959) B has side effects: the focused field loses focus, and the page's own `visibility` transitions run. (#974) A page in no
  window runs no frames, so an element with such a transition stays hidden until its tab is shown.
- When A is unavailable from the start, the web view is taken in the same turn as the tab switch (#915), so the page is never without a
  visible window. (#923) AppKit can keep a stale "hidden ancestor" flag on a web view taken from the tab blend's ghost, which
  leaves the page `hidden`; the blend now hides its ghost a turn later, and `repairStaleHiddenFlag` hides and shows the web view once.
- A video scrolled fully out of the page is black in the panel (the page is never scrolled); the sound goes on.
  `object-position` with `calc()` counts as centred; a rotated video is cropped to its bounding box. No selector can be built inside a
  shadow root, so there the crop shows what the page draws over its video.

## The probe

`probeScript` runs in the `aere` world every 0.25 s and only reads. It chooses the audible video first, then a playing one, then
any, and keeps it as a `WeakRef` the page cannot see. In A it follows the element that is in picture in picture; in B it changes to
another video when the chosen one is paused and the other plays with sound (#922). It returns
the picture's rectangle (with `object-fit`), the aspect ratio (kept within 0.4 to 3), the selector for B and the playback state.

## Gestures and pointer

- **Two-finger move:** moves the panel; a flick throws it to the nearest corner of any screen (speed over the last 50 ms, projected
  0.18 s ahead, 20 pt from the edges, rubber band past a screen's edge). Trackpad momentum is ignored. A click-drag does the same.
- **Mouse wheel:** the video's volume. Scrolling up also lifts the tab's mute.
- **Pinch, smart zoom, rotate, swipe:** nothing, and the page behind does not zoom or navigate either.

**Routing** (#964). The window server sends a gesture to the window it last saw under the pointer. A panel that appears under a
still pointer is not that window, so the first gestures went to the page behind, and a panel's own `sendEvent` cannot fix that.
`MiniplayerEventRouter` is an app-local monitor that decides by **screen** location, only while the panel is shown:

- Whoever owned a gesture's beginning keeps it to the end, momentum included. A page scroll that drifts over the panel
  stays the page's. A gesture whose beginning was not seen is left alone.
- (#973) An event for a window of ours above the panel (Little Arc, a menu) is left alone. Browser windows give theirs up.
- A scroll `.mayBegin` alone starts nothing (#1081). Events addressed to the panel go straight to its handlers, because the
  video under the pointer returns nil from `hitTest` (#1082).

**Pointer** (#2458). It stays while it hovers, while two fingers rest on the trackpad and through a click. It is hidden once two fingers
have travelled 3 pt (`twoFingerMoveThreshold`; until then the panel stays too, and the travel is not lost), and comes back when the panel has
settled in its corner. Dragging with the button never hides it (#972: a drag sends no `mouseMoved`). A click, leaving, closing and the app losing focus always give it back,
and so does a mouse move from 0.3 s after the last two-finger one, should a gesture's end never come. One Bool keeps hide and show
balanced. `CGSSetConnectionProperty` (`SetsCursorInBackground`, guarded) is set when
the panel is shown, so it can hide and set the resize cursors while another app is in front.

**Gesture mode** (#1080). While the pointer is hidden, every frame change carries it along inside the card
(`CGWarpMouseCursorPosition`), so the rest of the gesture still reaches the panel. Without
`CGAssociateMouseAndMouseCursorPosition(1)` after it, macOS freezes the mouse for about 0.25 s.

## Size, resize, layout

- A borderless, non-activating panel at floating level on every Space. It starts 360 pt wide at the bottom right and keeps the video's
  aspect ratio. 240 pt to 65 % of the screen's width, less when the height would not fit.
- Drag a corner (26 pt square) or an edge (12 pt band); both zones shrink on a small card. The opposite corner or edge stays, and the
  card keeps its distance from the pointer. A docked panel stays docked if its dock corner did not move, else it snaps to the nearest one.
- **A control under a zone keeps its click** (#1902). Before, the zones were 14 pt and won over the buttons, so they had to stay small.
- Top row: Minimize, Back to Tab, Close (30 pt; the older 22 to 24 pt were too small to hit). Bottom bar: 58 pt tall, 32 pt buttons, the
  timeline above them. Two smaller layouts keep everything inside a very small or very wide card. Times show beside the timeline when it is at
  least 200 pt wide.
- In tests, compute each drag event's window location from the panel's current frame: the panel moves under the drag (#1601).

## Media controls

| Control | Shown when |
|---|---|
| Previous / next track | The page set Media Session metadata (`offersTrackChange && supportsSessionActions`) |
| Skip back / forward, 10 s everywhere | Finite duration or a seekable window (`canSeek`) |
| Timeline and times | Not live, duration known, seekable (`hasTimeline`; the miniplayer hides its timeline only for a live stream) |
| "Live" | Duration infinite, or `NaN` once metadata loaded |
| Picture in Picture (card) | A video that allows it and is in neither the miniplayer nor Apple's window |
| Close Miniplayer (card) | The miniplayer shows this video |
| Exit Picture in Picture (card) | The page is in Apple's own window |

- **Track buttons are a guess** (#1900). WebKit has no getter for the page's handlers, and `callActionHandler` resolves whether one ran
  or not. A page with metadata but no track handlers gets buttons that do nothing. To know, a page-world script would have to wrap
  `setActionHandler`; that needs the owner's approval and is not built.
- **Play and pause** ask the Media Session first, as a media key does (#432). It does not throw without a handler, so a video still paused
  120 ms later is played directly (#912). That wait is cancelled by a pause or a second press (#921). The miniplayer passes the element
  it shows, so a muted loop on the page is left alone (#920).
- **Seeks** are clamped to the seekable window whenever there is one: a live player that reports a large finite duration cannot be skipped past its
  live edge. Skips stop there silently. The miniplayer's own timeline seeks to a share of the duration and leaves the clamping to WebKit (`seekFractionScript`). `skip` and `seekTo` report the new time at once, because a paused video in a hidden tab does not finish its seek
  (no `seeked`) until it is shown.
- **Elapsed time** between reports is `MediaState.elapsed()`: the reported time plus the time since, times the rate (#1903). A buffering video
  reports rate 0. The card's 0.5 s clock runs only while the card is shown and playing. After a seek the card shows the new time until the page reports.
- **Mute** is the tab's own page mute, one for the card, the miniplayer and the sidebar row (#2345). The element's `muted` belongs to the page:
  YouTube's player sets it back.
- **Who owns the picture in picture flag** (#1901). The page reports "in picture in picture" while our panel shows its video, so every button that reads the flag
  asks the miniplayer first. The card's button used to hand the video to Apple's window; since 2026-12-14 it opens Aere's panel.
- **Now Playing** publishes the last player that started, never an incognito tab. Skips are on with `canSeek`, the slider with `hasTimeline`.
  A live stream is marked live, without duration or elapsed time.

Accessibility ids: `aere.miniplayer…` and `aere.media…` (`grep -rho 'aere\.\(media\|miniplayer\)[A-Za-z]*' "Aere Browser"`).

## Tried and dropped

| Approach | Why not |
|---|---|
| Restyling the page so only the video fills it (first version) | Players that size themselves collapse: YouTube's went to height 0, a black panel. The page's own reactions cannot be undone (#910, #911) |
| A fixed 960 pt web view | Two `resize` events each way; YouTube flips from two columns to one below about 1,017 pt (#914) |
| Scaling with a layer transform | AppKit does not see it: `visibleRect` covered 16 % of what was drawn (#913) |
| The crop alone | Shows whatever the page draws over the video, such as YouTube's search suggestions. Cropping cannot fix it |
| Apple's picture in picture window | It cannot take our gestures or controls (Orion [stops there too](https://orionfeedback.org/d/10963-allow-moveresize-picture-in-picture-pip-with-gestures)) |
| Pinch to resize | Removed 2026-12-12: it never felt right. With another app in front macOS sends raw touches only if a global `.gesture` monitor asked for them, and stops after 0.1 to 0.3 s. A full pinch would need an event tap (Input Monitoring) or the private MultitouchSupport. Read #1602 to #1608 before trying again |
| × that keeps the sound | Nobody found it; Minimize does that now (#1083) |

Firefox and Zen draw the video into a [window of their own](https://firefox-source-docs.mozilla.org/toolkit/components/pictureinpicture/pictureinpicture/index.html);
Chromium and Arc embed the video's compositor surface. A is the WebKit form of the same idea.

## Measurements

Debug build, macOS 27.3, 2026-12-08. Fixture: a 480 × 270 video under a red overlay and an open green dropdown.

| | Crop alone | A | B |
|---|---|---|---|
| Page pixels in the panel | red 4.6 %, green 39.4 % | none possible (no web view) | 0 % |
| Time | | WebKit presents 26 to 34 ms after the request | sheet applied in 108 to 114 ms |
| Page mutations, resizes | 0 | 0 | 0 |
| Focus lost, transitions run | | 0, 0 | 1, 2 |

Real sites with A: pop-out 88 to 96 ms and Back to Tab 102 to 103 ms on YouTube and Vimeo, time from the switch until the
panel is up and until the video is inline again. Player boxes, `innerWidth` and scroll position were the same before and after.

## Tests

All in `MediaE2ETests` (`Aere BrowserE2ETests/Features/Media/`), one file per area:

| File (`MediaE2ETests+…`) | Covers |
|---|---|
| `MiniplayerVideoOnly`, `MiniplayerVideoOnlyQA` | A: every ending, time-outs, late presentations, two windows, pointer balance, the router |
| `VideoOnlySpike` | The private names exist, the interception installs |
| `MiniplayerLens`, `MiniplayerLensQA`, most of `MiniplayerPanel` | B, forced with `forceMiniplayerFallback()` |
| `MiniplayerFirstContact` | First gestures addressed to the window behind; only the video shows |
| `MiniplayerGestureMode`, `MiniplayerGesturesHUD` | Pointer carrying, Minimize and ×, throw and snap maths, HUD layouts |
| `MiniplayerAwayAndCorners`, `VideoFullscreen` | Window off screen, corner resize; fullscreen stays |
| `MediaControls`, and `MediaE2ETests.swift` | Card, timeline, tracks, live, Now Playing, edge resize; mute |

Also `ShortcutsE2ETests.testAutoPictureInPictureOnSwitchesAndEdgeCases` (when a video pops out, with Apple's window as a dry run) and the
opt-in `RealMiniplayerE2ETests` (YouTube, Vimeo; its first YouTube test is one of the release checks):

```
tools/e2e.sh --real-sites -only-testing:"Aere BrowserE2ETests/RealMiniplayerE2ETests"
log stream --predicate 'subsystem == "com.sanskarthapa.Aere-Browser" AND category == "miniplayer"'
```

`tools/e2e-expectations.txt` lists the tests that need the pointer or the screen to themselves.

Writing such tests:

- Assert what a person sees (frames through `requestVideoFrameCallback`, boxes, `visibleRect`), not the mechanism: the first tests passed with a black panel
  (#916). `paused == false` is not playing (#924), and `play()` is not frames: wait until frames come (#977). On a loaded machine allow up to 3 s
  for a steady window of them (#980).
- (#967) To address an event as the window server does: `CGEvent` field 51 is the window number, the private
  `CGEventSetWindowLocation` sets the place (top-left origin). Fields from 55 up crash the conversion of scroll events. Send it
  with `NSApp.sendEvent`; `window.sendEvent` skips local monitors and hides the bug.
- (#971, #978) After moving a browser window, WebKit can drop the first wheel event. Use `primePageWheel`, which retries.
- (#956) Page counters armed with `requestAnimationFrame` never arm in a hidden page. Wait for `armed` while it is shown, or "0 mutations" means nothing.
- (#961) A focused text field makes an invisible `TUINSWindow`. "No new window" checks compare windows on screen only.
- (#960) Without Screen Recording access the remote layer's pixels cannot be read: snapshots see page pixels only.
  Never ask for access; capture only when `CGPreflightScreenCaptureAccess()` is already true.
- The test host never hides, moves or reads the real pointer: use `MiniplayerPointer.locationProvider` and `warpHandler`, then `resetForTests()`.
  Transitions are instant there, so the tab blend's path runs only when a test turns the blend on (#919).

## Never tried for real

- The panel's pixels on screen with A.
- A real trackpad on the panel in a test; the real pointer hiding, its leave monitor and the warp.
- In a test, the slide to a corner (it is instant there), so also the pointer coming back at its end, and fingers catching a sliding panel.
- A real move between macOS Spaces (tests use `awayFromScreenOverride`), real fullscreen (`elementFullscreenOverride`), Apple's own window (dry
  run), Control Center, and a real live stream (faked by `duration = Infinity`).
- ⌘H while the miniplayer is up: macOS hides the panel without `orderOut`.
- macOS 26 (the names were checked on 27.3 only), and the measurements in a Release build.
- Once in a while `testMiniplayerFirstTwoFingerScrollOverThePanelMovesItNotThePage` ended with the corner changed but the panel back at its start
  (2 of 24 class runs, never alone). The cause is not known; the test then prints `MINIPLAYER-ROUTING-MOVES` (#980).
