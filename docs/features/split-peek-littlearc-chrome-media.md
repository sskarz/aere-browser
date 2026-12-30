# M5: Split View, Peek, Little Arc, Daily-Driver Chrome and Media

M5 adds five features on top of the M4 workspace. All five follow one rule: a live `WKWebView` is moved between hosts (the page card, split panes, the Peek card, the Little Arc panel) and is never rebuilt. As a result, JS state, form input, scroll position and playing media all survive the move.

| Feature | Main files |
|---|---|
| Split View | `BrowserShell/SplitContainerView.swift`, `BrowserShell/WebViewHostContainerView.swift` (`TabPaneView`), `Features/Workspace/Workspace.swift` (`SplitGroup`), `Persistence/AereStore.swift` (v2) |
| Peek | `Features/Peek/PeekCard.swift` (`PeekCard`, `PeekSession`), `Engine/AereWebView.swift`, `Engine/WebKitTab.swift` (`isPeekClick`, `decorateContextMenu`) |
| Little Arc | `Features/LittleArc/LittleArcWindowController.swift`, `Aere_BrowserApp.swift` (`openLittleArc`, `handleExternalURLs`, `ExternalURLRoute`) |
| Daily-driver chrome | `Features/PageTools/FindBar.swift`, `ReaderMode.swift`, `PageToolCards.swift`, `Engine/DownloadCenter.swift`, `Workspace.swift` (site settings), `AereStore.swift` (v3) |
| Media and PiP | `Features/Media/MediaControlsView.swift`, `Engine/AereWebView.swift` (`window.__aereMedia`), `BrowserWindowController` (mini-player) |

Tests: `Aere BrowserE2ETests/Smoke/{SplitView,Peek,LittleArc,DailyChrome,Media}SmokeE2ETests.swift`. Snapshots go to `/tmp/aere-e2e-snapshots/m5-*.png`, with light mode pinned.

---

## 1. Data model and migrations

The store schema goes from v1 to **v3**. Each step is a closure appended to `AereStore.migrations`; none of the shipped ones were edited.

### v2: `split_groups`
```sql
CREATE TABLE split_groups (
    id TEXT PRIMARY KEY,
    space_id TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
    item_ids TEXT NOT NULL,      -- comma-separated item UUIDs, in pane order
    fractions TEXT NOT NULL,     -- comma-separated pane widths (sum to 1)
    created_at REAL NOT NULL
);
CREATE INDEX split_groups_space ON split_groups(space_id);
```
- In memory this is `SplitGroup`, a `@MainActor` class in `Workspace.swift` with `id`, `spaceID`, `itemIDs` and `fractions`. A group holds 2 to `maxPanes` = 4 tabs of one Space, and an item belongs to at most one group.
- `normalizeFractions()` resets the widths to equal ones when the stored count doesn't match the panes or a value is invalid.
- `Workspace` is the only place splits change. Its mutators are `addToSplit(_:joining:in:)` (throws `.splitFull` / `.alreadyInSplit`), `removeFromSplit`, `unsplit`, `swapPanes` and `setSplitFractions`. Each one updates memory, then calls `store.saveSplitGroup` / `deleteSplitGroup`, then notifies observers.
- `pruneSplitGroups()` runs at load and after closes and archives. It drops ids that no longer exist and deletes any group left with fewer than 2 tabs.
- Item ids are stored as text rather than as a join table. Deleting a tab doesn't cascade into a group; pruning handles it.

### v3: `site_settings`
```sql
CREATE TABLE site_settings (
    profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    origin TEXT NOT NULL,        -- scheme://host[:port], http/https only
    zoom REAL,                   -- NULL = 100 %
    camera INTEGER, microphone INTEGER, location INTEGER,   -- NULL ask, 1 allow, 0 deny
    PRIMARY KEY (profile_id, origin)
);
```
- On the store side: `SiteSettingsRecord` (`isEmpty`), `SitePermission` (`camera`, `microphone`, `location`), `readSiteSettings`, and `saveSiteSettings`, which deletes the row once every field is back to default. Settings load into `WorkspaceSnapshot.siteSettings`.
- `Workspace.siteSettings` is keyed by `SiteKey(profileID, origin)`. `Workspace.origin(of:)` normalises a URL to its origin.
- Zoom steps are `[0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]`. `setPageZoom` applies the new value to every open tab of that origin in that profile.
- Incognito workspaces have no store. Their zoom and permission decisions last only for the window's lifetime.

---

## 2. View hierarchy and the reparenting flow

```text
BrowserRootView
├── SidebarView ── SidebarContent (rows; split partners drawn outlined, help "split")
│                  MediaControlsView  (aere.mediaControlsBar, above the footer, hidden by default)
│                  footer: profile pill · downloads (aere.downloadsButton) · archive
├── WebViewHostContainerView (the page card)
│   ├── primaryPane: TabPaneView ── tab.contentView (the AereWebView) + TabNoticeView
│   └── splitView:  SplitContainerView (aere.splitContainer)
│        ├── SplitPaneView ×2–4 (aere.splitPane.<i>) ── header + TabPaneView
│        └── SplitDividerView ×1–3 (aere.splitDivider.<i>)
├── FindBarView (aere.findBar)  ·  ZoomIndicatorView (aere.zoomIndicator)
└── OverlayView backdrop ── OverlayCardView (PeekCard / ReaderCard / DownloadsCard / SitePermissionsCard / M4 cards)

LittleArcPanel (NSPanel, aere.littleArcPanel) ── toolbar + TabPaneView
```

- **`TabPaneView`** is the single host for a tab's web view: page, crash, error and dialog notices, and retry/reload. The primary pane, every split pane, the Peek card and Little Arc all embed one. `show(tab:)` takes `tab.contentView` out of its previous superview and adds it with `addSubview`. AppKit reparents a view as part of `addSubview`, so WebKit keeps the same `WKWebView` and its web process.
- **Entering a split.** `WebViewHostContainerView.show(layout:)` swaps `primaryPane` for `splitView`. Panes are cached per tab id, so a swap or resize moves pane views rather than web views. Leaving the split hands the focused tab back to `primaryPane`.
- **Peek → tab.** `expandPeek()` calls `PeekSession.releaseTab()`, which detaches the web view from the card. `Workspace.adoptTab(_:in:after:)` then wraps the same handle in a new Today `SidebarItem` placed after the source tab, and the selection shows it.
- **Little Arc → Space.** `promote()` does the same through `adoptTab` when the target Space uses the panel tab's profile. A Space on another profile has a different `WKWebsiteDataStore`, so the live page can't move: the URL is reopened there instead (see Known gaps).
- **Proof of "no reload".** Every fixture page writes a random `#load-token` at load. Tests read it before and after a move (`loadToken(of:)`) and also compare `LocalHTTPFixtureServer.requestCount(matchingPath:)`.

### Focus in a split
- The focused pane is the window's selected tab. It shows the one red accent, a cursor-red underline under its title, and has accessibility value `"focused"`.
- ⌘L, ⌘F, zoom, reload and the Command Bar act on the focused pane.
- A mouse-down in another pane focuses it. `BrowserWindow.sendEvent` → `noteMouseDown` → `paneIndex(atWindowPoint:)`.
- Selecting a tab that is in a split shows the whole split. (2026-12-11) The split's tabs share one card in the sidebar (`split-staples.md`); a partner outside that card (another folder or section) is still drawn as an outlined, unshadowed card.

---

## 3. Features

### Split View (F3.1)
- **Entry points:**
  - ⌃⇧= opens the Command Bar in `.splitPane` mode ("Open beside this tab"). Picking a tab or URL adds it as a pane.
  - The sidebar context menu item `aere.menu.addToSplit` adds a pane. It is disabled at 4 panes.
- **Exit points:**
  - ⌃⇧− or `aere.menu.removeFromSplit` takes the focused tab out.
  - `aere.splitUnsplitButton` dissolves the split.
  - `aere.splitClosePaneButton.<i>` closes that pane's tab. A split left with one tab collapses. (M10) A pinned or favorite tab isn't closed by that (only unloaded), so its pane first leaves the split (#98).
- **Dividers** drag with plain `mouseDown`, `mouseDragged` and `mouseUp`. Every pane stays at least `minPaneWidth` = 180 pt wide. The fractions are persisted on mouse-up (`onFractionsChanged`).
- `aere.splitSwapButton` swaps the focused pane with the next one.
- Splits belong to a Space. They stay live across Space switches and are restored after a relaunch, unloaded until shown.

### Peek (F3.2)
- **Triggers:**
  - ⇧-click on a link, detected through `WKNavigationAction.modifierFlags == .shift`, `navigationType == .linkActivated` and not the middle button. It is checked in both `decidePolicyFor` and `createWebViewWith`, so `target=_blank` links Peek too.
  - The context menu item "Open Link in Peek" (`aere.menu.openLinkInPeek`). It is inserted after WebKit's `WKMenuItemIdentifierOpenLinkInNewWindow`, or at the top if WebKit renames that item. The link under the pointer is reported by the isolated-world `contextmenu` listener (`AerePageScript`).
- **The card** is `PeekCard` (`aere.peekOverlay`). It has back, forward, Expand to Tab and close buttons and hosts its own tab (`aere.peekContent`) on the **current Space's profile**, so it shares cookies with the page it came from.
- `PeekSession` is the tab's `TabHost`. Popups and `window.open` load in place (`opensNewWindowsInPlace`), and `window.close()` closes the card.
- **Dismissal:** Esc, a backdrop click (`aere.peekBackdrop`), ⌘W or the close button discard the tab. Opening a second Peek replaces the first.
- WebKit strips modifier flags from JS-synthesised clicks, so a page can't fake a ⇧-click into a Peek (lesson #37).

### Little Arc (F3.3)
- **Closing it:** ⌘W, ⇧⌘W, its × or File ▸ Close Tab. The panel answers the keys itself: it is never the main window, so the menu's Close Tab would close a tab behind it (lesson #2223).
- **Opening one:** `AereAppController.handleExternalURLs` routes http/https URLs from other apps (the default-browser open path) through `externalURLRouter`. That hook is reserved for M6 Air Traffic Control. Its default result is `.littleArc(spaceID: nil)`; `file:` URLs still open as tabs. ⌥⌘N ("New Little Arc Window") opens an empty one.
- **The panel** is `LittleArcPanel`, an `NSPanel` that can become key but never main. Its controls:
  - address field `aere.littleArcAddressInput`;
  - back and forward buttons;
  - Copy URL `aere.littleArcCopyURLButton`;
  - close button;
  - Space picker `aere.littleArcSpacePicker`, with menu items `aere.littleArcSpaceOption.<name>`;
  - "Open in <Space>" `aere.littleArcPromoteButton`.
- **Window behaviour:**
  - Normally the panel floats (`.floating`) and activates the app.
  - Under the test host it stays at `.normal`, is ordered back and never activates.
  - Copy URL writes to a private named pasteboard under tests.
- **Closing** the panel discards its tab unless it was promoted. If no browser window is open, promotion creates one.

### Daily-driver chrome (F3.4)
- **Find** (⌘F, ⌘G, ⇧⌘G, Esc):
  - The `FindBarView` sits over the top edge of the page card and acts on the focused pane.
  - Search uses `WKWebView.find(_:configuration:)` with `wraps`, `backwards` and `caseSensitive`.
  - `WKFindResult` has only `matchFound`, so the "N of M" count comes from a short script that counts occurrences in `document.body.innerText`. The script runs in the Aere world (lesson #39).
  - A generation counter drops stale results while you type.
- **Zoom** (⌘= / ⌘+ / ⇧⌘=, ⌘−, ⌘0; what they act on beside a page is in `zoom.md`):
  - Zoom is stored per origin and per profile, steps through `zoomSteps`, and is applied with `WKWebView.pageZoom`.
  - `ZoomIndicatorView` (`aere.zoomIndicator`, value like `"125 %"`) briefly shows the level.
  - A tab picks up its origin's zoom on each commit (`tabDidCommitNavigation`).
- **Reader** (⇧⌘R, `aere.readerModeButton` in the address pill):
  - After `didFinish`, a detection script in the Aere world enables the button when the page has an article root. That is an `<article>`, `<main>` or `[role=main]` with at least 400 characters of `<p>` text; failing that, the element whose `<p>` children add up to 400 or more.
  - The `ReaderCard` overlay (`aere.readerOverlay`) shows the extracted title, byline and paragraphs in New York (`nsReadingFont`). It is text only; no page markup is injected.
  - (M10) Only rendered text counts, both for "is this an article" and for what is extracted.
  - ARIA navigation, menus, dialogs and complementary content are skipped, and so is page furniture named by class or id (navbox, infobox, menu, dropdown, share, related, …) unless the name also says content. Found on Wikipedia; see #94.
- **Downloads** (`aere.downloadsButton` in the sidebar footer):
  - `DownloadsCard` (`aere.downloadsPopover`) lists `DownloadRowView`s with live progress.
  - Each row has Cancel (removes the partial file) and Reveal (`NSWorkspace.activateFileViewerSelecting`; recorded in `revealedURLs` under tests).
  - Clear (`aere.downloadsClearButton`) drops finished items.
  - `DownloadCenter` is `@Observable` and watches `Progress`.
- **Site permissions** (`aere.sitePermissionsButton` in the address pill):
  - Camera and microphone requests come through `requestMediaCapturePermissionFor`. Location comes through `requestGeolocationPermissionFor` on macOS 27, and through WebKit's older private question on macOS 26 ([what every browser has](browser-basics.md)).
  - A request first checks the remembered decision. If there is none, the tab shows the M3 prompt card, and only an answer the user actually gave is remembered (`TabPrompt.wasAnswered`). A prompt cancelled by a new navigation is not remembered.
  - `SitePermissionsCard` (`aere.sitePermissionsCard`) lists each remembered decision with a revoke button (`aere.sitePermissionRevoke.<perm>`) and the zoom with a reset button (`aere.sitePermissionReset.zoom`).
- **Web Inspector** (⌥⌘I): `WebKitTab.showWebInspector()` calls the private `_inspector` → `show`. Both selectors are checked with `responds(to:)`. Under tests nothing is opened; the request is recorded in `engine.inspectorRequests` (lesson #44).

### Media and Picture in Picture (F3.5)
- **Reporting.** `AerePageScript` listens to media events in the isolated world: play, pause, ended, volumechange, and PiP enter/leave. It reports `{playing, muted, pip, video, pipAllowed, title}` through the `aere` handler, but only when the state changed. The result is stored on the tab as `TabWebState.media` (`MediaState`). A commit clears it.
- **The mini-player.** `MediaControlsView` (`aere.mediaControlsBar`) appears above the sidebar footer for the most recent tab with media that this window **isn't showing**.
  - Playing tabs rank first, then recency (`mediaRecency`).
  - A paused tab keeps the bar if it played earlier, so you can resume it.
  - The bar is hidden while you look at that tab, and when the tab closes.
- **Controls:**
  - The title (`aere.mediaControlsTitle`) jumps to the tab, switching Space if needed.
  - Play/pause (`aere.mediaPlayPauseButton`, value `playing` / `paused`) and mute (`aere.mediaMuteButton`, value `muted` / `unmuted`). Mute is the tab's own (`setAudioMuted`, 2026-12-22, #2345; it set the DOM `muted` property before).
  - Enter PiP (`aere.mediaPiPButton`) is shown only for a video that allows PiP.
  - Exit PiP (`aere.mediaExitPiPButton`) is shown while in PiP and calls `closeAllMediaPresentations`.
- **How PiP is entered.** `enterPictureInPicture()` runs `window.__aereMedia.enterPiP()` through `callAsyncJavaScript` in the Aere world. WebKit treats that call as a user gesture, so `requestPictureInPicture()` is allowed.
  - Results: `ok`, `no-video`, or `error:<DOMException name>`. The result is kept in `lastPictureInPictureResult`.
  - A video marked `disablepictureinpicture` is skipped and refused with `error:InvalidStateError`. Its PiP button is hidden.
- **Enabling PiP on macOS.** PiP is off on macOS unless WKPreferences' private `_allowsPictureInPictureMediaPlayback` is set. The public `allowsPictureInPictureMediaPlayback` exists only on iOS. `WebKitTabEngine.enablePictureInPicture` sets it through KVC, after checking `responds(to: _setAllowsPictureInPictureMediaPlayback:)` (lesson #41).

---

## 4. Shortcuts

| Shortcut | Action | Notes |
|---|---|---|
| ⌃⇧= | Add a Split View pane (Command Bar in split mode) | keyCode 24 |
| ⌃⇧− | Take the focused tab out of its split | keyCode 27 |
| ⇧-click a link | Peek | ⇧⌘-click still opens a foreground tab |
| Esc | Close an overlay (Peek, reader, cards), then the find bar | `BrowserWindow.escapeHandler` in `sendEvent` |
| ⌥⌘N | New Little Arc window | keyCode 45 (⌥ changes the character) |
| ⌘F / ⌘G / ⇧⌘G | Find / next / previous | |
| ⌘= ⌘+ ⇧⌘= / ⌘− ⇧⌘− / ⌘0 | Zoom in / out / reset | per origin and profile; agent chats too (`zoom.md`) |
| ⇧⌘R | Reader | |
| ⌥⌘I | Web Inspector | keyCode 34 |

All of these are in `BrowserShortcut.match(_:)`, which is checked in `BrowserWindow.performKeyEquivalent` before a focused web field gets the key.

---

## 5. Accessibility ids (new in M5)

| Area | Ids |
|---|---|
| Split | `aere.splitContainer`, `aere.splitPane.<i>`, `aere.splitDivider.<i>`, `aere.splitClosePaneButton.<i>`, `aere.splitSwapButton`, `aere.splitUnsplitButton`, `aere.menu.addToSplit`, `aere.menu.removeFromSplit` |
| Peek | `aere.peekOverlay`, `aere.peekBackdrop`, `aere.peekContent`, `aere.peekBackButton`, `aere.peekForwardButton`, `aere.peekExpandButton`, `aere.peekCloseButton`, `aere.menu.openLinkInPeek` |
| Little Arc | `aere.littleArcPanel`, `aere.littleArcAddressInput`, `aere.littleArcBackButton`, `aere.littleArcForwardButton`, `aere.littleArcCopyURLButton`, `aere.littleArcCloseButton`, `aere.littleArcSpacePicker`, `aere.littleArcSpaceOption.<name>`, `aere.littleArcPromoteButton` |
| Find | `aere.findBar`, `aere.findInput`, `aere.findMatchLabel`, `aere.findPrevButton`, `aere.findNextButton`, `aere.findCaseSensitiveToggle` (value on/off), `aere.findCloseButton` |
| Zoom / Reader | `aere.zoomIndicator`, `aere.readerModeButton`, `aere.readerOverlay`, `aere.readerText`, `aere.readerCloseButton` |
| Downloads | `aere.downloadsButton`, `aere.downloadsPopover`, `aere.downloadRow.<name>`, `aere.downloadCancelButton.<name>`, `aere.downloadRevealButton.<name>`, `aere.downloadsClearButton` |
| Site settings | `aere.sitePermissionsButton`, `aere.sitePermissionsCard`, `aere.sitePermissionValue.<key>`, `aere.sitePermissionRevoke.<perm>`, `aere.sitePermissionReset.zoom` |
| Media | `aere.mediaControlsBar`, `aere.mediaControlsTitle`, `aere.mediaPlayPauseButton`, `aere.mediaMuteButton`, `aere.mediaPiPButton`, `aere.mediaExitPiPButton` |

---

## 6. Engine additions

- **`AereWebView`** is the `WKWebView` subclass. It holds a weak `tab` and decorates the context menu in `willOpenMenu`.
- **`AerePageScript`** is injected at document start into the main frame only, in `WKContentWorld.world(name: "aere")`. A single `ScriptMessageRouter` handler named `aere` is installed per configuration; it holds no state and forwards to `webView.tab`. Native code calls into the page with `WebKitTab.callInAereWorld(_:completion:)` (`callAsyncJavaScript(… in: nil, in: AerePageScript.world)`). Page scripts can't see `window.__aereMedia`.
- **New `TabHost` methods**, each with a default no-op: `tab(_:didRequestPeek:)`, `tabMediaDidChange`, `tabDidCommitNavigation`, `tab(_:rememberedDecisionFor:origin:)` and `tab(_:remember:for:origin:)`.
- **New `WorkspaceObserver` methods:** `workspace(_:peek:from:)` and `workspace(_:mediaDidChangeFor:)`.
- **New on `BrowserTabHandle`:** `pageZoom`.

---

## 7. Test fixtures

All fixtures are generated in code. No binary files are checked in.

- **`/media/audio`.** `toneWAV` is 2 s of a quiet 440 Hz tone (8 kHz, 8-bit mono PCM) built in memory. It is served with `Range` support (`ranged(_:for:)` → 206 + `Content-Range`), because WebKit's media loader asks for byte ranges.
- **`/media/video` and `/media/pip-disabled`.** `sampleMP4` is a 3 s, 10 fps, 160×120 **H.264** MP4 with a moving bar. `AVAssetWriter` writes it once per process.
  - H.264 was chosen because WebKit on macOS always decodes it in hardware or software, unlike VP9/AV1/WebM. A generated file keeps the repo free of binaries and licences.
  - The test asserts the data isn't empty.
- **`/download/slow-large.bin`** is trickled in 120 chunks over 12 s, so progress and cancel can be observed. **`/download/sample.txt`** finishes immediately.
- **New pages:** `/peek-source`, `/peek-target`, `/peek-step2`, `/cookie-set`, `/article`, `/zoom/measure`, `/find-target`, `/find/pane0`, `/permissions-cam-mic`, `/permissions-geo` and `/atc/unmatched`. They are deterministic HTML. The page-a/b/c family carries a random `#load-token` for the "no reload" checks.

**Playback in the occluded test host.** The test host is an accessory app whose windows are ordered back.
- Audio and video play normally there: `readyState` reaches 4, `currentTime` advances and `playing` fires.
- A background tab keeps playing.
- WebKit logs RunningBoard "WebKit Media Playback" assertion errors (missing `com.apple.runningboard.assertions.webkit` entitlement). Playback isn't affected.
- PiP works once the preference is enabled. It opens the system PiP window for about a second while the test runs, and the test closes it again.

---

## 8. Test coverage

| Class | Test | Covers |
|---|---|---|
| `SplitViewSmokeE2ETests` | `testSplitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting` | ⌃⇧= / Command Bar split mode, context-menu add, 4-pane limit, focus by click, ⌘L / ⌘R target the focused pane, typed input and load token survive, request counts, snapshot `m5-split-view-4-panes` |
| | `testDividerDragClampSwapCloseAndUnsplitKeepPagesLive` | real-event divider drag, 180 pt clamp, persisted fractions, swap, unsplit, close pane / ⌘W collapse — all without reload |
| | `testSplitStaysLiveAcrossSpaceSwitchAndIsRestoredAfterRelaunch` | Space switch keeps the split live (typed text intact), shown panes are never hibernated, relaunch restores the group |
| `PeekSmokeE2ETests` | `testShiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage` | ⇧-click → Peek on the profile's store (shared cookie), its own back/forward, `target=_blank` stays in Peek, Expand to Tab without reload, placement after the source, snapshot `m5-peek` |
| | `testEscBackdropCommandWAndCloseButtonDiscardPeekAndRapidPeeksReplace` | the four dismissals, replacement, no stray tabs |
| | `testRealShiftClickEventAndOpenLinkInPeekMenuItem` | real `NSEvent` ⇧-click (via `clickDirectly`), JS-synthetic ⇧-click does *not* Peek, context-menu item placement and action |
| `LittleArcSmokeE2ETests` | `testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage` | external URL → panel, app never activates, address/back/forward/Copy URL (private pasteboard), promote without reload, snapshot `m5-little-arc` |
| | `testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback` | ⌥⌘N, Space picker, promote into another Space, close discards, no-window fallback creates a browser window |
| `DailyChromeSmokeE2ETests` | `testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane` | counts, next/prev wrap, case toggle, no matches, Esc, focused split pane, snapshot `m5-find` |
| | `testZoomIsPerOriginShowsAnIndicatorAndPersists` | steps, indicator, same-origin tabs follow, other origins don't, relaunch keeps it, reset |
| | `testReaderShowsTheArticleOnlyAndIsDisabledElsewhere` | article extraction, disabled on non-article pages, snapshot `m5-reader` |
| | `testDownloadsPopoverShowsProgressCancelsRevealsAndClears` | progress, cancel removes the partial file, reveal recorded, clear, snapshot `m5-downloads` |
| | `testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested` | simulated camera/mic requests → prompt → remembered → no prompt next time; revoke; zoom reset; ⌥⌘I recorded; snapshot `m5-site-permissions` |
| `MediaSmokeE2ETests` | `testMiniPlayerFollowsABackgroundTabControlsItJumpsAndGoesAwayWithTheTab` | background audio keeps playing, bar shows only for undisplayed tabs, play/pause, mute (the tab's, shown on its row too), title jumps, closing the tab hides it, snapshot `m5-media-controls` |
| | `testPictureInPictureFromTheMiniPlayer` | PiP button only for video, enter (`ok`, page sees `enterpictureinpicture`), exit button, `disablepictureinpicture` hides the button and is refused |

---

## 9. Known gaps

- **Little Arc promotion across profiles reloads.** A live web view can't change `WKWebsiteDataStore`, so promoting into a Space with a different profile reopens the URL. Page state is lost; cookies come from the target profile.
- **A real location is untested in the suites.** The test host can't grant TCC location; the question itself is tested (`BrowserShellE2ETests+Basics`).
- **Real camera/microphone grants are untested.** A real grant raises a TCC prompt on the host, so tests drive `WebKitTab.handlePermissionRequest` directly (lesson #43).
- **The Web Inspector is not opened in tests.** It would open a window on the desktop, so tests check that the request was made, not that the inspector appeared.
- **PiP relies on a private preference.** If a future WebKit drops `_allowsPictureInPictureMediaPlayback`, the guard skips it, PiP requests return `error:NotSupportedError`, and the PiP test fails loudly instead of passing silently.
- **Split View is horizontal only.** There is no vertical or grid layout and no dragging tabs into panes; panes are added through the Command Bar and context menu.
- ~~**No hardware media keys or Now Playing integration.**~~ **Resolved in M9:** `NowPlayingController` publishes to `MPNowPlayingInfoCenter` and handles `MPRemoteCommandCenter` (`docs/features/deferred-features.md` §5).
- **Downloads have no per-site "ask where to save".** Everything goes to the Downloads folder (isolated under tests).
