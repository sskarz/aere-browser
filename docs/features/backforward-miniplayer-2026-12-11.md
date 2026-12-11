# Back / forward cache, miniplayer when the window leaves the screen, miniplayer corners and pinch (2026-12-11)

Owner's report 2026-12-11, four items. Lessons #1600–#1602. No schema, defaults key or stored format changed.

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
- `windowIsAwayFromScreen` = minimised, app hidden, or visible but not on the active Space (`NSWindow.isOnActiveSpace`). Under the XCTest host it is false unless a test sets `BrowserWindowController.awayFromScreenOverride[ObjectIdentifier(controller)]`.
- `startFollowingScreenPresence()` (in `init`) observes `NSWorkspace.activeSpaceDidChangeNotification`, `NSApplication.didHide/didUnhide`; `windowDidMiniaturize/Deminiaturize` also call `screenPresenceMayHaveChanged()`. `stopFollowingScreenPresence()` runs in `windowWillClose`.
- While away, `refreshSelection` passes an empty displayed set to `AutoPictureInPicture`, so a playing unmuted video pops out exactly as on a tab switch; the page card lets go of that tab (`itemsPoppingOutWhileAway` → `container.show(tab: nil)`) because `MiniplayerController.enter` refuses a web view its pane still shows in a window.
- Back on screen: `container.show(tab: nil)` first, then `refreshSelection()`, so the card re-attaches the web view the miniplayer gave back (#1600's second half, below), and auto PiP closes the miniplayer as it does on returning to a tab.
- Paused or muted video never pops out; the Settings switch (`aere.media.autoPictureInPicture`) still governs it. Logged at `.notice` (category `media`): "window left the screen" / "window is back on the screen".

## 3. Miniplayer corners (#1601)

The panel had no resize from its corners. Now the HUD (`MiniplayerHUDView`) treats a 14 pt square in each corner as a grab zone (`cornerGrabSize`; none when the card is under 56 pt): the pointer shows `NSCursor.frameResize(position:directions: .all)`, small L brackets (`MiniplayerResizeGripsView`, black under white, the hovered one red) mark the corners, and a drag resizes with the opposite corner fixed.

`MiniplayerPanel.beginCornerResize / updateCornerResize / endCornerResize`: width = max(|dx|, |dy| × aspect) between `minViewportWidth` (240) and 0.65 of the screen, height from the video's aspect ratio, clamped to the visible frame. A docked panel stays docked when the fixed corner is its dock corner, otherwise it snaps to the nearest corner at the end. Pinch, scroll and aspect-ratio updates are ignored while a corner drag runs. Buttons keep their own clicks (the close button's centre is not a corner).

## 4. Pinch to resize (#1602, unverified on real hardware)

Pinch was handled only by `MiniplayerEventRouter`'s local event monitor. The miniplayer is a nonactivating panel that floats while Aere is in the background (e.g. after a Space switch); magnify events then go to the app in front, so a local monitor never sees them, while scroll events still reach the window under the pointer (which is why two-finger moves worked). The router now also adds a global `.magnify` monitor and routes events over the panel to `handleMagnify` (`routeFromOtherApp`). Not installed under the XCTest host.

This is the best explanation found, not a confirmed cause: the suite cannot send a real trackpad pinch. `handleMagnify` logs at `.notice` (category `miniplayer`) on each pinch's `.began`, naming where the event was addressed ("to panel", "other window", "other app"), and corner drags log their start and end:

```
log stream --predicate 'subsystem == "com.sanskarthapa.Aere-Browser" AND category == "miniplayer"'
```

If no "pinch began" line appears while pinching over the panel, the events aren't reaching Aere at all and the next step is a different capture (an `NSGestureRecognizer` / `CGEventTap`).

## Tests

- `BrowserShellE2ETests+BackForwardCache.swift`: fixture A → B → C, back twice, forward once; same document, `pageshow` persisted, 0 new requests.
- `RealSitesE2ETests+BackForward.swift` (opt-in `--real-sites`): Wikipedia, Google search, MDN, Apple; 4 of 4 from the cache on 2026-12-11.
- `MediaE2ETests+MiniplayerAwayAndCorners.swift`: the window leaves the screen (override) → the playing video is hosted by the miniplayer and keeps playing; back → the web view is in the window's pane again, still playing; a paused video doesn't pop out. Corner drags with real mouse events through the HUD: top-left grows (right and bottom edges stay, aspect kept, still docked bottom-right), bottom-left shrinks to the minimum; the middle and the close button aren't corners.

**Real vs fakes:** back / forward cache verified on real sites. The Space switch is fakes only (the override; a test can't move the owner's windows between Spaces). Corner resize ran with real `NSEvent`s through the panel, not a real pointer. Pinch: not verified; needs a real trackpad.
