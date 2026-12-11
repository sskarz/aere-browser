# Back / forward cache, miniplayer when the window leaves the screen, miniplayer corners and pinch (2026-12-11)

Owner's report 2026-12-11, four items. Lessons #1600–#1603. No schema, defaults key or stored format changed.

## 1. Back / forward: is the page re-rendered?

**No, in the measured cases.** WebKit's back-forward cache (bfcache) is on for every Aere tab (WebKit's default; Aere never turns it off). Going back restores the same live document: no new request, no new parse, `pageshow` fires with `persisted = true`, and the page's JavaScript state is kept. Caching "the line of tabs" again in Aere would duplicate what WebKit already does, at the cost of more memory per tab.

Measured:

| Where | Back | From cache | Test |
|---|---|---|---|
| Fixture pages A → B → C (loopback) | 26–27 ms (forward 26 ms) | yes, same document, 0 new requests | `BrowserShellE2ETests.testBackAndForwardRestoreTheLivePageFromTheBackForwardCache` (`BFCACHE-METRIC`) |
| en.wikipedia.org article → linked article → back | 96 ms | yes | `RealSitesE2ETests.testBackForwardCacheOnRealSites` (`--real-sites`, `BFCACHE-REAL`) |
| google.com search results → result → back | 361 ms | yes | same |
| developer.mozilla.org | 58–65 ms | yes | same |
| apple.com | 65–82 ms | yes | same |

"Back" on real sites is from the `goBack()` call until the test's polling sees the first page's title again with loading finished, so it includes the poll interval and is an upper bound; "from cache" means a marker the test wrote into the first page's JavaScript was still there (same document). Google's longer time is not a reload (its marker survived); it was not broken down further.

What can still look like a re-render:
- **Pages that opt out of the cache.** WebKit refuses to cache a page that is served with `Cache-Control: no-store`, has an `unload` handler, holds an open connection (WebSocket, WebRTC, some `BroadcastChannel` / `IndexedDB` cases), or was evicted for memory (WebKit keeps a small number of pages, fewer under memory pressure). Those load again. Nothing in Aere can keep them without breaking the page's own rules.
- **The slide.** The two-finger swipe is WebKit's own (`allowsBackForwardNavigationGestures`), which shows a snapshot while the finger moves and swaps in the live page at the end. That swap is a frame change, not a reload.
- **A sleeping tab.** A tab put to sleep by hibernation, the background-tab budget or memory pressure loses its live pages; its back list comes back through `interactionState`, so going back after a wake loads the page again.

The animation stays WebKit's slide (owner 2026-12-11, after comparing six mock-ups: slide, nudge, sheets, hop, ink sweep, cursor tick).

## 2. Video pops into the miniplayer when the window leaves the screen (#1600)

Before: auto PiP (`AutoPictureInPicture.update(displayed:…)`) fired only when a playing tab left the window's displayed set, i.e. on a tab switch. Switching macOS Spaces (or hiding / minimising) changed nothing in that set.

Now (`BrowserShell/BrowserWindowController+ScreenPresence.swift`):
- `windowIsAwayFromScreen` = minimised, or visible but not on the active Space (app hidden no longer counts, #1606) (`NSWindow.isOnActiveSpace`). Under the XCTest host it is false unless a test sets `BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(controller)]`.
- `startFollowingScreenPresence()` (in `init`) observes `NSWorkspace.activeSpaceDidChangeNotification`, `NSApplication.didHide/didUnhide`; `windowDidMiniaturize/Deminiaturize` also call `screenPresenceMayHaveChanged()`. `stopFollowingScreenPresence()` runs in `windowWillClose`.
- While away, `refreshSelection` passes an empty displayed set to `AutoPictureInPicture`, so a playing unmuted video pops out exactly as on a tab switch; the page card lets go of that tab (`itemsPoppingOutWhileAway` → `container.show(tab: nil)`) because `MiniplayerController.enter` refuses a web view its pane still shows in a window.
- Back on screen: `container.show(tab: nil)` first, then `refreshSelection()`, so the card re-attaches the web view the miniplayer gave back (#1600's second half, below), and auto PiP closes the miniplayer as it does on returning to a tab.
- Paused or muted video never pops out; the Settings switch (`aere.media.autoPictureInPicture`) still governs it. Logged at `.notice` (category `media`): "window left the screen" / "window is back on the screen".

## 3. Miniplayer corners (#1601)

The panel had no resize from its corners. Now the HUD (`MiniplayerHUDView`) treats a 14 pt square in each corner as a grab zone (`cornerGrabSize`; none when the card is under 56 pt): the pointer shows `NSCursor.frameResize(position:directions: .all)`, small L brackets (`MiniplayerResizeGripsView`, black under white, the hovered one red) mark the corners, and a drag resizes with the opposite corner fixed.

`MiniplayerPanel.beginCornerResize / updateCornerResize / endCornerResize`: width = max(|dx|, |dy| × aspect) between `minViewportWidth` (240) and 0.65 of the screen, height from the video's aspect ratio, clamped to the visible frame. A docked panel stays docked when the fixed corner is its dock corner, otherwise it snaps to the nearest corner at the end. Pinch, scroll and aspect-ratio updates are ignored while a corner drag runs. Buttons keep their own clicks (the close button's centre is not a corner).

## 4. Pinch to resize (#1602 wrong guess, #1603 fix)

**Beta 11's guess (#1602) was wrong.** It added a global `.magnify` monitor on the theory that pinches over the panel go to the front app. The owner's real session on build 603 logged corner drags and window presence but not one "pinch began": no pinch reached Aere at all.

**What a probe showed (owner's real trackpad, 2026-12-11).** A standalone app with two nonactivating floating panels (one never key, one made key on hover, as Aere's and a candidate fix) logged every event it received, with Finder in front:
- Over either panel, even after clicking it (a nonactivating panel never brings its app forward, Finder stayed in front): only raw touch events (`NSEventType.gesture`, type 29) arrive, phase `mayBegin` → … → `cancelled`. AppKit never turns them into `.magnify`; it does that only for the active app.
- A global monitor for `.magnify` / `.gesture` saw nothing while pinching over another app's window. Global monitors don't get gesture events, so #1602's monitor could never fire (removed).
- The raw events carry both touches: `event.touches(matching: .touching, in:)` on a view with `allowedTouchTypes = [.indirect]` gave the fingers' spacing on the trackpad (`normalizedPosition` × `deviceSize`), e.g. 35 → 62 pt spreading and 201 → 193 pt pinching in. The stream stops 0.1–0.3 s into a pinch (when the system hands the pinch to the front app), so a pinch from the background resizes for that first stretch.

**Fix (#1603).** `MiniplayerPanel.sendEvent` passes `.gesture` events to `handleRawTouches`; `touchPinchUpdate(distance:anchorInScreen:)` starts a pinch once the two fingers' spacing changes by more than 8 % (`touchPinchThreshold`; a two-finger pan keeps its spacing and never resizes), then sets the video width to start width × spacing / start spacing around the pinch's centre (`applyPinch`, shared with `.magnify`). When Aere is in front AppKit's `.magnify` arrives and drives the pinch (`isMagnifyDriven`), the touch reading steps aside. Logs: "miniplayer pinch began (raw touches)" / "ended", category `miniplayer`.

**Beta 12 still did nothing (#1604).** It asked for the touches of the card view, but AppKit gives them to the view under the fingers (the HUD), so it found none. Beta 13: every miniplayer view except the web view accepts indirect touches, the panel reads all touches of the event (`in: nil`), and each touch-down logs "miniplayer touches arrived: N on the trackpad, M on the card, under the pointer <view>".

**Beta 13 still did nothing (#1605): the touches were never sent.** Beta 13 logged no "touches arrived" line at all, so #1604's explanation was not the cause (kept as harmless). A third probe found that macOS sends an app raw `.gesture` touches only after the app asks for them with a global `.gesture` monitor (the callback itself never runs). Without one, no panel got touches (plain, transparent, pointer hidden or not); with one, all did. Probes 1–2 had such monitors for their own logging. Beta 14: `MiniplayerEventRouter.install()` adds `NSEvent.addGlobalMonitorForEvents(matching: .gesture) { _ in }` (removed with the panel; `asksForTouches` in tests), and `.gesture` is a routed type, so touches addressed to a browser window under the card reach `handleRawTouches` too. An independent read by Antigravity (agy, plan mode) named the same cause first.

**Review fixes (#1606).** An independent code review of this round found, and beta 14 fixes:
- Every return to the screen re-showed the page card (the web view was taken out and put back), so a focused field or Note editor lost the keyboard on each Space switch back. The card is now re-shown only if it let go of a page while away (`cardLetGoWhileAway`).
- ⌘H no longer counts as leaving the screen: hiding Aere hides the miniplayer too, so the video moved into a panel nobody could see. Minimise and another desktop still count, and a window moved to another desktop is noticed through `windowDidChangeOcclusionState`.
- A touch pinch could stay "on" when its last touches never reached the panel (the card moved away from the pointer): once a pinch starts, every touch event goes to the panel until the fingers lift, and a pinch with no touches for 0.5 s ends (`touchPinchSilence`).
- A two-finger pan whose fingers drift apart is still a pan: the spacing must change more than the fingers' midpoint travels.
- Touch events are checked cheaply first; the window-order lookup runs only for touches over the card. `present()` / `detachWebView()` clear a corner resize, and the test teardown resets `awayFromScreenOverride`.
- Left as it was: the card's pop-out check still ignores the page's "in picture in picture" flag (sharing `pictureInPictureIsOurs` with AutoPictureInPicture made the return keep a page the miniplayer had taken; the away test caught it).

Still open: with another app in front the touches stop 0.1–0.3 s into a pinch (macOS gives the pinch to that app, which may also zoom its own page). A full-length pinch from the background would need a CGEventTap (Input Monitoring permission; it could also keep the pinch from the front app) or the private MultitouchSupport framework.

```
log stream --predicate 'subsystem == "com.sanskarthapa.Aere-Browser" AND category == "miniplayer"'
```


## Tests

- `BrowserShellE2ETests+BackForwardCache.swift`: fixture A → B → C, back twice, forward once; same document, `pageshow` persisted, 0 new requests.
- `RealSitesE2ETests+BackForward.swift` (opt-in `--real-sites`): Wikipedia, Google search, MDN, Apple; 4 of 4 from the cache on 2026-12-11.
- `MediaE2ETests+MiniplayerAwayAndCorners.swift` (also a scenario feeding the probe's real finger spacings through `touchPinchUpdate`: a pan doesn't resize, a spread follows the fingers, pinching in stops at the minimum): the window leaves the screen (override) → the playing video is hosted by the miniplayer and keeps playing; back → the web view is in the window's pane again, still playing; a paused video doesn't pop out. Corner drags with real mouse events through the HUD: top-left grows (right and bottom edges stay, aspect kept, still docked bottom-right), bottom-left shrinks to the minimum; the middle and the close button aren't corners.

**Real vs fakes:** back / forward cache verified on real sites. The Space switch is fakes only (the override; a test can't move the owner's windows between Spaces). Corner resize ran with real `NSEvent`s through the panel, not a real pointer. Pinch: the raw-touch reading was checked on the owner's real trackpad with the probe; Aere's own panel with it is fakes only until the owner tries the build.
