# Sidebar and Layout (M13a)

Five pieces of Arc's and Zen's sidebar behaviour, drawn in Aere's Scribble style:

1. A pinned tab's **home URL**, with a "/" marker once it has left it, and Back to Pinned URL / Set Pinned URL to This Page.
2. **Muting a tab** from its sidebar row.
3. Zen's **compact mode**: the sidebar and header hide and slide in at the window's edge.
4. The **sidebar on the right**.
5. **Swiping between Spaces** with two fingers over the sidebar.

There is no schema change. The two layout switches are `AereSettings` keys, and the pinned URL is the existing `sidebar_items.url`.

There are no new keyboard shortcuts, because M13b is rebuilding the shortcut system. Every action is a Command Bar command (`AppCommand.windowCommands`) and a View-menu item. Suggested shortcuts for M13b are listed at the end.

New files:
- `Aere Browser/Engine/PageAudio.swift`
- `Aere Browser/Features/Sidebar/PinnedHome.swift`
- `Aere Browser/Features/Sidebar/SpaceSwipe.swift`
- `Aere Browser/BrowserShell/CompactMode.swift`
- `Aere Browser/BrowserShell/SidebarLayoutCommands.swift`

Tests:
- `Aere BrowserE2ETests/Smoke/SidebarLayoutSmokeE2ETests.swift` (7 tests)
- `Aere BrowserE2ETests/Smoke/SpaceSwipeSmokeE2ETests.swift` (4 tests)

## 1. Pinned tab home URL

A pinned tab or favorite keeps the URL it was pinned with (`SidebarItem.url`). `Workspace.pin` already sets it from the tab's page when you pin.

### What counts as "away"

`PinnedHome.isAway(current:initial:home:)` decides. URLs are compared in a normalized form (`PinnedHome.normalized`):
- scheme and host, lower-cased;
- the port, with 80 and 443 dropped;
- the percent-encoded path, where an empty path counts as "/" and one trailing "/" is ignored;
- the query.

The fragment, the user name and the password are ignored. So `https://Example.com:443/inbox/?a=1#top` equals `https://example.com/inbox?a=1`.

- **Redirects.** A page reached by server redirects from home is still home. `WebKitTab.syncState` copies the current back/forward item's `initialURL` (the URL that was requested) into `TabWebState.currentItemInitialURL`, and that URL is compared too. So a pinned `https://mail.example` that lands on `https://mail.example/u/0/inbox` shows no marker.
- **Other schemes.** Only http, https and file URLs are compared. `about:` pages (an `about:blank` while loading) never show the marker. Any other non-web page (`data:`, `blob:`) counts as away, so the "/" and Back to Pinned URL lead out of it (M13a QA, #198).
- **History API.** `pushState` makes a new back/forward item whose `initialURL` is the pushed URL, so it reads as away. `replaceState` keeps the item's `initialURL` (home), so a page that replaces its URL still reads as home. That is a known gap, accepted because the same field is what keeps redirects home.
- **Which rows.** Today tabs never show the marker, because their row has no `homeURL`. Unloaded tabs don't either, because there is no current URL.

### The marker

`PinnedHomeButton` (`aere.tabHomeButton.<tab id>`, label "Back to Pinned URL", value `away`) is an `NSButton`:
- It covers the row's icon and a hand-drawn "/" in secondary ink (not the accent) after the icon.
- Hovering draws a faint ink loop around the icon.
- It is hidden while the tab is at home. While it shows, the title moves from x = 36 to x = 46.
- Clicking the icon (Arc's behaviour) calls `BrowserWindowController.backToPinnedURL(id)`. That selects the tab if it is in the current Space, then runs `tab.load(home)` in the same tab. No new tab or item is made.
- `TabRowView.hitTest` lets a visible mute or close button take its own clicks. The home button does not: a press on the icon goes to the row, which remembers it began over the icon (`pressBeganOnHome`). A click there goes home; a drag from there moves the row like any other drag (M13a QA, #200). VoiceOver still presses the button itself.

The row binds `state.url` and `state.currentItemInitialURL` in its `ObservationLoop`, so the marker follows navigation. Tests wait for the bound view (`TabRowView.isAwayFromHome`), not the state (#166).

### Other ways in

- **Row menu** (pinned tabs and favorites):
  - **Back to Pinned URL** (`aere.menu.backToPinnedURL`).
  - **Set Pinned URL to This Page** (`aere.menu.setPinnedURL`). It calls `Workspace.setPinnedURLToCurrent(id)`, which sets the item's `url` and `title` from the tab, saves it and notifies. The URL is the page on screen (`Workspace.pageOnScreenURL`: the back/forward list's current item, `TabWebState.currentItemURL`), not `WKWebView.url`, which already holds the requested URL during a provisional load (M13a QA, #199). It refuses non-web pages (`data:`, `blob:`, `about:`).
  - Both items are disabled while the tab is at home; Set Pinned URL is also disabled on a non-web page.
- **Command Bar:** "Back to Pinned URL" (`AppCommand.backToPinnedURL`) for the selected tab. On a Today tab, or with no tab, it shows the page notice "Back to Pinned URL works on pinned tabs." and counts `refusedLayoutRequests`.
- **View ▸ Back to Pinned URL.**

## 2. Muting a tab

### The speaker button

`TabRowView.muteButton` (`aere.tabMuteButton.<tab id>`) is a `ScribbleIconButton` just before the close button's slot, so it doesn't move when × appears on hover.
- It shows while the tab is audible or muted.
- Its glyph is `speaker` or `speakerMuted`.
- Its value is `playing` / `muted`, and its label and tooltip read "Mute Tab" / "Unmute Tab".
- It is drawn in full ink and larger than the other row glyphs (`glyphOutset`), so it is easy to find.
- A favorite's tile has the same speaker on a small card at its bottom right corner (`FavoriteSoundButton`, same id; `ScribbleIconButton.showSound` is shared). A click on it doesn't select the tile.
- When it shows, the title's trailing room grows from 34 to 58 pt.
- `TabWebState.isAudible` is false when muted. Otherwise it uses WebKit's `_isPlayingAudio` when the web view reports it (`reportsPlayingAudio`), and otherwise falls back to the page script's "media playing and not muted".

### How muting works

WebKit has no public mute API. `PageAudio` uses Safari's private WKWebView methods. Each is looked up with `responds(to:)` / `class_getInstanceMethod` first and called through its IMP:
- `_setPageMuted:` and `_mediaMutedState`. These mute every frame, including Web Audio, and the page can't see or undo the mute: `audio.muted` stays false and playback continues.
- The setter takes the whole `_WKMediaMutedState` bitmask. Only bit 1 (audio) is changed; the capture bits are kept (#194).

`_isPlayingAudio` is observed by KVO in `PlayingAudioObserver`. The observer is only made if the property exists, because KVO on a missing key throws.

Without the private API, `WebKitTab.applyAudioMute` falls back to the page script, `window.__aereMedia.setMuted(muted)` in the `aere` world. That only covers main-frame media elements. Media the page restarts unmuted is muted again when the page reports it. The suite ran on the private API (`M13A-METRIC mute path: WebKit page mute, _isPlayingAudio reported: true`).

### Lifetime

- A mute is per tab and lives in `TabWebState.isAudioMuted`.
- It is re-applied whenever the tab gets a web view: a reload keeps it (the page mute lives on the web view), and a new web view after hibernation or a crash gets it in `installWebView`.
- It is not saved across a relaunch.

### Other ways in

- **Row menu:** **Mute Tab** / **Unmute Tab** (`aere.menu.muteTab`) on every tab row, including Today tabs.
- **Command Bar:** "Mute or Unmute Tab" (keywords include "mute", "unmute", "silence tab").
- **View ▸ Mute or Unmute Tab.** With a Peek open it mutes the peeked page, not the tab under it (M13a QA, #202).
- **Incognito:** works the same.

### The mini-player and the row mute agree (M13a QA, #201)

The mini-player's mute (`aere.mediaMuteButton`), the miniplayer's and the row's are one: the tab's page mute (`setAudioMuted`; since 2026-12-22, #2345. The first two set the DOM `muted` before, which players such as YouTube's undo).
- `BrowserWindowController.updateMediaControls` shows the mini-player as muted while the tab is page-muted, and every window refreshes its mini-player after a row / menu / Command Bar mute.
- The mini-player's button on a page-muted tab lifts the page mute (and a DOM mute, if one is also set), so one press unmutes.
- A tab muted from the mini-player or the miniplayer shows the crossed-out speaker on its row or tile, to unmute it there.
- `BrowserWindowController.muteDidChange()` refreshes every window's mini-player after any of them.

## 3. Compact mode

### Turning it on

- **View ▸ Compact Mode** (a toggle with a check mark, from `LayoutMenuModel`).
- **Command Bar:** "Compact Mode" (keywords "compact", "auto-hide sidebar", "zen mode").
- **Settings:** "Compact mode (the sidebar slides in at the window's edge)" (`aere.settings.compactModeToggle`).

It is stored in `AereSettings` as `aere.layout.compactMode` and applies to every window: `AereSettings.didChangeNotification` → `BrowserWindowController.applyLayoutSettings`.

### What changes (`BrowserRootView.setCompactMode`)

- The sidebar and the header (traffic lights, back / forward / reload) hide.
- The page card takes the whole window inside the Space bezel.
- The bezel stays, so the Space colour still frames the page.
- Split View fills the same card.
- The sidebar view becomes `isFloating`: it is no longer opaque, is clipped to a rough rounded rect (radius 14), and has an ink outline. It moves above the page card, with `CompactSidebarShadowView` (`aere.compactSidebarShadow`, a checker shadow) between them.
- **Z-order (M13a QA, #208).** The shadow goes just below the bezel, the sidebar above the shadow and the header above the sidebar, so the floating chrome is above everything in the page area. The find bar is added below the shadow in compact mode (below the bezel otherwise). Before, a find bar opened in compact mode sat above the floating sidebar and took the clicks meant for the traffic lights, Back and Forward.
- **Focus in Split View (#206).** `BrowserWindowController.noteMouseDown` moves the focused pane only when the click really lands in the split view (`rootView.hitTest(point)` is inside `container.splitView`). Before, a click on the floating header over a pane focused that pane first, so Back went to the wrong pane.
- The root's accessibility value (`layoutDescription`) reads `left compact` / `left compact revealed`, and `right …` for a right sidebar.

### Showing and hiding (`CompactModeController`)

- **Revealing.** The pointer entering a 10 pt strip along the sidebar's edge of the window (`compactEdgeZone`) reveals the sidebar at `compactSidebarFrame`: 4 pt inside the bezel, full height, `SidebarView.width` wide. The header sits inside it. The page doesn't reflow.
- **Hiding.** Leaving the sidebar (with a 6 pt margin) schedules a hide 0.35 s later (`hideDelay`). Coming back cancels it.
- **What keeps it out:**
  - a press or drag in the sidebar;
  - an overlay card anchored in the sidebar or header. `BrowserWindowController.anchor(for:)` calls `holdForOverlay()`, and `dismissOverlay` lets it go;
  - in the real app only, a pointer resting over it when the timer fires (`mouseLocationOutsideOfEventStream`).
- **What keeps it from revealing (#207):** any open overlay (`root.overlay != nil`). A centered card's backdrop covers the window, so a sidebar revealed under it can't be clicked anyway, and revealing it drew the sidebar over the backdrop's edge.
- **⌘S / Toggle Sidebar** in compact mode is a held reveal. It stays until the pointer has been in and out, or until the next toggle hides it at once. `setSidebarCollapsed` does nothing in compact mode.

### Motion

The slide is 0.18 s with `allowsImplicitAnimation` on the frames. It starts from the off-edge frame.

With Reduce Motion (`AereTheme.reduceMotion`), the sidebar appears and goes without sliding. The XCTest host never animates, but records what it would have done in `lastCompactSlideAnimated` and counts slides in `compactSlideCount`.

### Pointer delivery

- **`BrowserWindow.pointerEventInterceptor`** (first line of `sendEvent`) hands every `.mouseMoved` to `BrowserWindowController.handlePointerEvent`. This is what tests drive with real `NSEvent`s.
- **The real app** also gets a root-view tracking area (`.mouseMoved`, `.mouseEnteredAndExited`, `.activeAlways`, `.inVisibleRect`). Compact mode therefore works while Aere is in the background and the window doesn't accept mouse-moved events. The tracking area is not installed under the XCTest host, where only synthesized events may move the sidebar.

## 4. Sidebar on the right

### Turning it on

- **Settings:** "Show the sidebar on the right" (`aere.settings.sidebarOnRightToggle`).
- **View ▸ Sidebar on the Right.**
- **Command Bar:** "Move Sidebar to the Other Side".

It is stored as `aere.layout.sidebarOnRight` (`BrowserRootView.isSidebarOnRight`).

### What mirrors (`BrowserRootView.mirrored(_:)`)

- **Sidebar and page card:** they swap sides.
- **Header and traffic lights:** they travel with the sidebar. The traffic lights end up top-right.
  - Decision: they are Aere's own Scribble buttons inside the sidebar header (the standard ones are hidden), and Zen also keeps the window controls with the sidebar.
  - Keeping them top-left would leave a lone header strip over the page.
- **Collapsed header (⌘S):** the strip sits top-right.
- **Compact mode:** uses the right edge.
- **Overlay cards anchored in the sidebar:** when their control is in the right half of the window, they line up with the control's right edge (`OverlayView.layout`), so they open toward the page.
- **Drag and drop:** works unchanged. The sidebar's own coordinates don't change, only its frame.
- **Swipe hint:** comes in from the side the next Space comes from.

### What doesn't mirror

- The Space bezel is a frame around the whole window.
- The checker shadows stay below-right, which is Scribble's light direction everywhere.
- Peek and the other centred cards stay centred.

## 5. Swiping between Spaces

`SpaceSwipeTracker` gets every scroll-wheel event before the view under the pointer does: `BrowserWindow.pointerEventInterceptor` → `handlePointerEvent`.

### Which gestures count

- **Where it starts.** A gesture is offered only if its `.began` event is over the visible sidebar, with no overlay, press or drag, and not in a single-Space incognito window. The rest of that gesture (and its momentum) always goes to the tracker, so it can end anywhere.
- **Phases only.** Only gestures with phases count (trackpads, Magic Mouse). A mouse wheel (no phase) and `mayBegin` are ignored.
- **Direction.** It is decided once per gesture. The first 6 pt must be at least 1.5× more horizontal than vertical, or the whole gesture is left to the sidebar list to scroll.
- **Over the page.** The gesture is never claimed there, so WebKit's back/forward swipe is untouched.

### While claimed

Every event is swallowed:
- The sidebar's contents follow the fingers (`SidebarView.swipeOffset` shifts every subview except the drop indicator and the hint).
- `SpaceSwipeHintView` (`aere.spaceSwipeHint`, value = the target Space's name) slides in from that edge. It is a small Scribble card with the Space's disc and its name. It moves 2.2× as fast as the fingers, so it is whole by the time letting go would switch, then stops 10 pt inside the edge.
- The Space bezel fills with the target's colour from the same side (`SpaceBezelView.swipePreview`), with an ink tick where the two colours meet.

### Letting go

- Past 30 % of the sidebar's width, or after a quick flick (12 % in the last 0.12 s, in the same direction), it switches Space through `switchToSpace`. Otherwise everything springs back.
- With no Space that way, the contents move a quarter as far (a rubber band) and nothing switches.
- The momentum after a claimed gesture is swallowed too, so it can't carry on to the Space after.
- Fingers moving left go to the next Space, as in Arc. The finger direction is `SpaceSwipeTracker.fingerDeltaX`: `-scrollingDeltaX` with natural scrolling (`isDirectionInvertedFromDevice`), `scrollingDeltaX` without it. Before QA the raw delta was used, so with natural scrolling off the swipe went the wrong way (#203).
- A Space switch from anywhere else while a swipe is tracking (⌘1…9, a dot click, the Command Bar) cancels the swipe first (`cancelIfTracking`), so letting go can't jump a second time (#204). A swipe never starts while the Command Bar is open.
- A new `.began` while the old gesture is still tracking (its `.ended` was lost) puts the old one back first: offset, hint and bezel preview are cleared (#205).

### Testing

The tests make real trackpad-like events:
- `CGEvent(scrollWheelEvent2Source:units:.pixel…)` with these fields: `scrollWheelEventIsContinuous`, the point deltas, `scrollWheelEventScrollPhase`, `scrollWheelEventMomentumPhase`, and the window under the pointer.
- `NSEvent(cgEvent:)` turns that into an `NSEvent`, which is sent through `window.sendEvent`.

What this can and can't show:
- **Event shape.** `testSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation` checks the result: precise deltas, phase, momentum phase, and the time.
- **No window.** Made in-process, such an event has no window (the window server sets it on real delivery), so its `locationInWindow` is in screen coordinates. `handlePointerEvent` converts it when `event.window` is nil (#190).
- **Time.** CGEvent leaves the time at 0; the tests stamp it (#191).
- **Not driven:**
  - the trackpad's own gesture recognition;
  - macOS's "Swipe between pages" setting;
  - whether WebKit actually navigates back on a swipe over the page. The tests only check that the gesture isn't claimed there.

## Settings keys

| Key | Type | Default |
|---|---|---|
| `aere.layout.compactMode` | Bool | false |
| `aere.layout.sidebarOnRight` | Bool | false |

Both are in the launch's defaults suite (`AereSettings.defaults`), so tests get them per storage id and they survive `relaunchSession(storageID:)`.

## Tests

**`SidebarLayoutSmokeE2ETests`**

| Test | What it checks |
|---|---|
| `testPinnedTabShowsSlashWhenAwayAndGoesHomeInTheSameTab` | Pin, then fragment (not away), then another page (marker). A real click on the icon goes home in the same tab: one request, no new tab or item. Row menu enabled/disabled, Back to Pinned URL from the menu and the Command Bar, Set Pinned URL (kept across a relaunch). A Today tab has no marker or home items, and the command is refused. |
| `testRedirectFromThePinnedURLIsStillHome` | A home URL that 302s twice lands on `/redirect-final` with no marker (`currentItemInitialURL` = `/redirect-1`), plus the comparison rules. |
| `testMuteButtonOnAPlayingTabMutesTheWholePage` | The inaudible audio fixture (#131) shows the speaker. A real click mutes: `_mediaMutedState` audio bit set, page still playing, DOM `muted` untouched. Muted after a reload; unmuted by a click; the row menu (title flips) and the Command Bar ("unmute"). The speaker goes on pause. Incognito row mute only mutes that tab. |
| `testCompactModeHidesTheChromeAndRevealsItAtTheEdge` | Command Bar on, then page card / web view full width, bezel kept. Edge reveal (no reflow, traffic lights shown), a click on a tab in it, hide after the delay, coming back cancels. ⌘S held reveal, overlay hold, Split View in the full card. Kept across a relaunch; the Settings switch turns it off; View ▸ Compact Mode turns it on (the test host has the menu). |
| `testCompactModeUnderReduceMotionDoesNotSlide` | `--reduce-motion`: `lastCompactSlideAnimated == false` both ways. |
| `testSidebarOnTheRightMirrorsTheLayout` | Settings switch, then the sidebar / page / header / traffic lights mirror. The profile switcher card is right-aligned to its control. A real drag reorders with the indicator inside the right-hand sidebar. Compact mode uses only the right edge; the collapsed header is on the right. Kept across a relaunch; the Command Bar moves it back. |
| `testLookInLightAndDark` | Snapshots in Light and Dark. |

**`SpaceSwipeSmokeE2ETests`**

| Test | What it checks |
|---|---|
| `testSynthesizedTrackpadEventsCarryPhasesDeltasAndLocation` | Event shape: phases, momentum, precise deltas, time, location. |
| `testSwipeOverTheSidebarMovesBetweenSpacesWithTheBezelFollowing` | Mid-swipe offset, hint and bezel preview. Next on release, bezel value updated, momentum swallowed, back with fingers right, rubber band and no switch at the first Space. |
| `testGesturesThatAreNotSpaceSwipes` | Vertical, vertical-then-sideways, over the page, mouse wheel, `mayBegin`, short slow release, cancelled, overlay up, incognito: none switches. A short quick flick does. |
| `testMidSwipeLookInLightAndDark` | Snapshots in Light and Dark. |

**`AdversarialSidebarLayoutE2ETests`** (QA, `Suite/`)

| Test | What it attacks |
|---|---|
| `testPinnedHomeOnNonWebPagesHistoryAPIAndPendingLoads` | `data:` pages away (#198), Set Pinned URL refused there; `pushState` away, `history.back()` home, `replaceState` printed (`M13A-QA replaceState away=false`); Set Pinned URL during a 1.5 s delayed load keeps the page on screen and its title (#199); ports, case, IPv6, trailing slashes, file URLs. |
| `testPinnedHomeAcrossHibernationFoldersFavoritesSplitAndDrags` | A redirect-landed home stays home through hibernate/wake and a relaunch; a hibernated away tab keeps "/" and goes home in the same tab; folders; favorites (menu only); a pinned tab in a split pane; incognito pins; a real drag of an away row from its icon reorders it (#200). |
| `testMuteCoversEverySoundAndSurvivesNavigationCrashAndHibernation` | A cross-origin iframe's audio and Web Audio show the speaker; muted, the page can't undo it (`muted = false`, `volume = 1`, a new `Audio`, `resume()`); the mute survives a cross-site navigation (new web process), reload, SIGKILL of the web process and hibernation; a paused `<video>` shows nothing; a background speaker click doesn't select the row; closing a muted tab. |
| `testMiniPlayerPeekAndManyAudibleTabs` | Mini-player shows a row mute and lifts it (#201); View ▸ Mute with a Peek open mutes the Peek's page, not the tab under it (#202); eight tabs, seven audible, each with its own speaker. |
| `testCompactModeAtEverySizeWithJitterOverlaysAndDrags` | Edge reveal at the minimum, a mid and a large window size, from the top / middle / bottom of the edge; jitter slides once; a centered card (History) keeps the sidebar out (#207); the Command Bar leaves it hidden; Space editor and colour picker cards stay inside the window beside their control; a drag out of the sidebar holds it. |
| `testCompactModeSplitQuickTogglesWindowsAndRightEdge` | Back on the floating header over a split pane acts on the focused pane and doesn't move the focus (#206); 10 quick toggles (also with a card held) leave a clean layout; several windows and incognito follow the setting and reveal independently; a tiny right-hand compact window. |
| `testCompactFloatingSidebarIsAboveTheFindBarAndEasels` | With the find bar open, real clicks on close / Back reach the floating chrome, left and right (#208); the edge strip never overlaps the page card; ⌘L with the sidebar hidden; an Easel fills the card with the sidebar floating over it. |
| `testRightSidebarCardsTrafficLightsLittleArcAndRestore` | Right sidebar at the minimum and a normal size (and left at the minimum): every sidebar-anchored card stays inside the window beside its control; real clicks on the drawn zoom / close buttons work; Little Arc is unchanged; two windows restore on the right after a relaunch. |
| `testSwipeRefusalsMidSwipeSwitchLostEndAndRapidSwipes` | No switch for a gesture that starts over the page, a diagonal, a swipe during a sidebar drag or with the Command Bar open (#204); ⌘-switch mid-swipe ends it, no second jump (#204); a lost `.ended` leaves nothing behind (#205); rapid swipes land right; a page gesture's momentum isn't swallowed. |
| `testSwipeFollowsTheFingersWithNaturalScrollingOnOrOffAndOneSpace` | Natural scrolling on and off (CGEvent field 137 = `isDirectionInvertedFromDevice`): fingers left = next Space and the contents move left (#203), sidebar left and right; one Space rubber-bands both ways. |

`SpaceSwipeSmokeE2ETests`' scroll helper now sets natural scrolling explicitly (field 137), as the real default, and asserts it.

**Snapshots** (in `/tmp/aere-e2e-snapshots-slot1/`):
- `m13a-pinned-row-away`, `m13a-mute-button-playing`, `m13a-mute-button-muted`
- `m13a-sidebar-home-and-mute-{light,dark}`, `m13a-window-{light,dark}`
- `m13a-compact-hidden(-light/-dark)`, `m13a-compact-revealed(-light/-dark)`, `m13a-compact-split`
- `m13a-right-sidebar(-light/-dark)`, `m13a-right-sidebar-overlay`, `m13a-right-compact-revealed`
- `m13a-swipe-mid(-light/-dark)`
- QA: `m13a-qa-many-audible`, `m13a-qa-compact-mid-size`, `m13a-qa-right-compact-tiny`, `m13a-qa-right-space-editor`, `m13a-qa-compact-find-{left,right}`, `m13a-qa-compact-easel`

`PrintSaveSmokeE2ETests` now expects incognito's commands to be `pageCommands + windowCommands`.

## Suggested shortcuts (for M13b)

| Action | Suggestion | Why |
|---|---|---|
| Compact Mode | ⌃⌘S | Zen uses ⌃⌥S; ⌘S is Toggle Sidebar here. |
| Previous / next Space | ⌃⌘← / ⌃⌘→ (or ⌃1…9) | Arc uses ⌘⌥← / →, which may clash with tab switching. |
| Mute or Unmute Tab | ⌃M or ⇧⌘M | Chrome extensions and Arc commonly use these. |
| Back to Pinned URL | ⌥⌘H | Arc has no default. |
| Sidebar on the Right | none (a setting) | |

## QA findings (adversarial pass)

Eleven bugs, each fixed with a regression test in `AdversarialSidebarLayoutE2ETests` that failed with the fix reverted:

| # | Bug | Fix |
|---|---|---|
| 198 | A pinned tab on a `data:` / `blob:` page showed no "/" and Back to Pinned URL was disabled, so there was no way home from the row; Set Pinned URL would pin the `data:` URL. | `PinnedHome.isAway` (non-web, non-`about:` = away); `SidebarLayoutCommands` disables Set Pinned URL off the web; `Workspace.setPinnedURLToCurrent` refuses. |
| 199 | Set Pinned URL during a provisional load pinned the requested URL with the old page's title. | `TabWebState.currentItemURL` (synced in `WebKitTab.syncState`), `Workspace.pageOnScreenURL`. |
| 200 | The home button covered the icon, so an away pinned row couldn't be dragged by its icon. | `TabRowView`: home no longer wins `hitTest`; `pressBeganOnHome` + `clicked()`. |
| 201 | The mini-player said "Mute" on a row-muted (silent) tab and couldn't unmute it. | `BrowserWindowController.updateMediaControls` / `media.onMute`; `toggleMute` refreshes every window. |
| 202 | View ▸ Mute or Unmute Tab with a Peek open muted the tab under the Peek. | `SidebarLayoutCommands.toggleMute` targets `peek.tab`. |
| 203 | The swipe ignored `isDirectionInvertedFromDevice`: with natural scrolling off it went the wrong way and the contents moved against the fingers. | `SpaceSwipeTracker.fingerDeltaX`. |
| 204 | A swipe with the Command Bar open switched Space (and closed the bar); a Space switch mid-swipe let the release jump again. | Began-guard `!commandBar.isVisible`; `switchToSpace` → `spaceSwipe.cancelIfTracking()`. |
| 205 | A gesture whose `.ended` never came left the offset, hint and bezel preview on screen until the next swipe ended. | `.began` while tracking resets the old gesture first. |
| 206 | Compact + Split View: a click on the floating header/sidebar over a pane focused that pane first, so Back acted on it. | `noteMouseDown` hit-tests the root view. |
| 207 | The edge revealed the sidebar under a centered card's backdrop. | `CompactModeController` reveals only with no overlay. |
| 208 | The find bar sat above the floating sidebar and took clicks meant for the traffic lights / Back / Forward. | `BrowserRootView.setCompactMode` / `showFindBar` z-order. |

Checked and fine: a redirect-landed home through hibernate/wake and relaunch; mute bit across a cross-site process swap, a crash and hibernation; `_isPlayingAudio` for Web Audio and cross-origin iframes (and it stays true while muted, which is why `isAudible` checks the mute first); the page can't undo a page mute; right-hand cards stay inside the window; the drawn traffic lights match the real hit areas; window restore on the right.

## Gaps and risks

- **Private WebKit API.** Page mute and `_isPlayingAudio` are private API, guarded and with a fallback. The fallback (DOM `muted`, main frame only) is not exercised by the suite, because the private API is present.
- **One mute.** The row, the tile, the mini-player and the miniplayer all set the tab's page mute (#2345). A page that mutes its own video is separate: it shows no row speaker, and Aere's Unmute lifts it.
- **QA did not test (and why):**
  - Muting a tab whose video is in Picture in Picture: a PiP window would appear on the owner's desktop.
  - Little Arc isn't a mute target (it has no row, and View ▸ Mute targets the main window's tab); not built.
  - The page-script fallback mute path (the private API is always present on this WebKit).
  - Real `NSMenu` context menus (run with `chooseMenuItem`), and a real `NSDraggingSession` (file or tab dragged from another app) into a hidden compact sidebar: there is no reveal on drag-enter, so such a drag can't reach it.
  - Real trackpads and full-screen windows (no real hardware under the test host; full screen would take over the desktop).
  - Onboarding: it has no `BrowserRootView`, so none of these layouts apply.
- **Minor, left as is:**
  - `replaceState` away from home still counts as home (see 1).
  - An overlay open while the layout setting changes stays at its old anchor until it is reopened.
  - ⌘S in compact mode with an anchored card open hides the sidebar under the card's anchor.
- **Mute isn't saved** across a relaunch, matching Safari and Chrome.
- **Real trackpads** and the real-app compact tracking area are untested by the suite; synthesized `NSEvent`s go through the same handler. On a real trackpad, check that a Space swipe over the sidebar doesn't also trigger the system's "swipe between full-screen apps" (three or four fingers aren't scroll events, so it shouldn't).
- **Shared code (merge with M13b):**
  - `BrowserWindow.sendEvent` gained a first line (the pointer interceptor).
  - New `AppCommand` cases and `windowCommands`.
  - Four View-menu items in `Aere_BrowserApp.swift`.
  - `BrowserWindowController.toggleSidebar` branches in compact mode.
- **Not done:**
  - compact mode doesn't hide the sidebar while the Command Bar is open, so the pointer can't reach it then;
  - the swipe has no spring animation back (it snaps), because frames jump under the test host.
