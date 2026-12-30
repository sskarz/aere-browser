# M3 — Browser Shell, Tab Engine, Command Bar v1, Sidebar

M3 turns the M2 start page into a working browser. The app now has:

- an AppKit window drawn in the Scribble style,
- a WebKit tab engine behind a protocol,
- web-compatibility delegates (popups, dialogs, downloads, crashes, errors, file inputs, permissions),
- a floating Command Bar,
- a collapsible vertical sidebar.

All of it is covered by in-process E2E tests (`BrowserShellSmokeE2ETests`, 13 tests).

```text
Aere_BrowserApp.swift      AereAppController ─ owns WebKitTabEngine + [BrowserWindowController]
BrowserShell/
  BrowserWindowController  tabs, selection, Space, recently closed, TabHost, shortcut handling
  BrowserWindow            NSWindow subclass: shortcut interception, test-host zoom
  BrowserRootView          sidebar | header | WebViewHostContainerView | SpaceBezelView
  WebViewHostContainerView card that reparents the selected tab's WKWebView + notices
  TabNoticeView            crash / error / JS dialog / permission cards
  TrafficLightsView        Scribble close / minimise / zoom
  StartPageView            SwiftUI start page (hero mark) shown with no tabs
  ObservationLoop          withObservationTracking → AppKit binding
Engine/
  TabEngine                protocols: TabEngine, BrowserTabHandle, TabHost
  WebKitTabEngine          WKWebView factory, shared data store, Safari UA, external URL handoff
  WebKitTab                one tab: WKWebView + navigation/UI/download delegates + KVO → TabWebState
  TabWebState              @Observable per-tab state, NavigationFailure, TabPrompt
  DownloadCenter           WKDownloadDelegate, unique filenames in ~/Downloads
  AddressResolver          typed text → URL or search URL
Features/
  Sidebar/                 SidebarView, ChromeHeaderView, AddressPillView, TabRowView, SpaceDotButton
  CommandBar/              CommandBarController, CommandBarPanel, suggestions
Design/ScribbleIcons.swift hand-drawn glyphs (back, forward, reload, stop, sidebar, close, plus, lock)
```

---

## 1. Window (`BrowserWindow`, `BrowserWindowController`)

**Not truly borderless.** The window is `[.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]` with:

- `titlebarAppearsTransparent = true`
- `titleVisibility = .hidden`
- the three standard buttons hidden

A `.borderless` window would lose rounded corners, the system shadow, edge resizing, native full screen and (without overrides) key-window status. Keeping `.titled` keeps all of those, and the chrome still looks custom.

- **Traffic lights** (`TrafficLightsView`) are Scribble circles that show their glyphs on group hover. The ids are `aere.closeWindowButton`, `aere.minimizeWindowButton` and `aere.zoomWindowButton`.
  - Each button calls the window directly: `windowShouldClose` then `close()`, `miniaturize`, `zoom`, or `toggleFullScreen` with ⌥.
  - It does *not* use `performClose:` / `performMiniaturize:` / `performZoom:`, which beep when the standard buttons are hidden (see `docs/bugs-and-lessons.md` #16).
- **Layout** (`BrowserRootView`, flipped):
  - The window is wrapped in an 8 pt `SpaceBezelView` (`aere.spaceBezel`).
  - With the sidebar expanded, the sidebar is 252 pt wide and the header strip sits on top of it (traffic lights, sidebar toggle, back/forward/reload).
  - With the sidebar collapsed, the header stays at the top-left and the web card takes the whole width below it.
  - The paper background uses `ScribbleTexture.fillPaper(…phase:)` so the dot grid lines up across views.
- **Minimum size:** 560 × 420.
- **Under the XCTest host:**
  - `animationBehavior = .none`.
  - `BrowserWindow.zoom(_:)` switches instantly between the saved frame and `screen.visibleFrame`, because occluded windows run AppKit animations very slowly (`docs/bugs-and-lessons.md` #18).
- **Closing:** `windowWillClose` closes every tab (stops loading, removes KVO, clears delegates) and tells `AereAppController.browserWindowWillClose`.

### Tabs

`BrowserWindowController` owns `tabs: [BrowserTabHandle]`, `selectedTabID` and `recentlyClosedURLs`.

| Action | Behaviour |
|---|---|
| `openTab(url:inBackground:)` | New tabs go to the top of Today (index 0). A popup or ⌘-click tab goes right after its opener. |
| `selectTab(id:)` | `WebViewHostContainerView.show(tab:)` reparents the tab's existing `WKWebView`. Nothing is recreated or reloaded (the test checks a JS counter and the server's request count). |
| `closeTab(id:)` | Selects the opener if it is still open, otherwise the neighbour. Pushes the URL onto `recentlyClosedURLs`. |
| `reopenClosedTab` (⇧⌘T) | Reopens the last closed URL. |
| `closeAllTabs` | Called when the window closes. |

The window title, header buttons and address pill follow the selected tab through `ObservationLoop`s that are rebound in `refreshSelection()`.

---

## 2. Engine seam (`Engine/`)

```swift
protocol TabEngine { func makeTab(url: URL?) -> BrowserTabHandle; var downloads: DownloadCenter { get } }
protocol BrowserTabHandle: AnyObject { id, state: TabWebState, contentView: NSView, openerID, host,
                                       load, goBack, goForward, reload, stopLoading, recoverFromCrash, close }
protocol TabHost: AnyObject { tab(_:didOpen:inBackground:), tabDidRequestClose(_:) }
```

The shell only knows these protocols. `WebKitTabEngine` and `WebKitTab` are the only types that import WebKit in their logic. A different engine could be added later without touching the shell.

### `TabWebState` (per-tab `@Observable`)

- **Fields:**
  - `url`, `title`, `isLoading`, `estimatedProgress`, `canGoBack`, `canGoForward`, `hasOnlySecureContent`
  - `isCrashed`, `navigationFailure`, `pendingPrompt`
- **Derived:**
  - `displayTitle`: the title, else the host, else "New Tab".
  - `displayHost`.
  - `security`: `.secure` / `.notSecure` / `.none`.
- **How KVO writes to it:** `WebKitTab` observes the WebView's KVO properties and writes a value **only if it changed**. `@Observable` notifies on every `set`, even for an equal value, so unguarded writes would re-render the sidebar row at progress-tick frequency (`docs/bugs-and-lessons.md` #20).
- **Who observes it:** only views that belong to one tab (its row, the header, the address pill, the notices). There is no app-wide observable array of tab state.

### `ObservationLoop`

`ObservationLoop(track:apply:)` runs `apply()` once inside `withObservationTracking`. In `onChange` it schedules a main-actor re-run, which re-tracks whatever `apply` read. Calling `cancel()` (or deinit) stops it.

This is how AppKit views bind to `@Observable` state without SwiftUI and without a Combine dependency.

### `WebKitTabEngine`

- **One shared `WKWebsiteDataStore`:** `.nonPersistent()` under `--ui-testing`, `.default()` otherwise. Per-Profile stores come in M4. *(Superseded in M4: one `WKWebsiteDataStore(forIdentifier:)` per profile, `.nonPersistent()` for incognito. See `persistence-profiles-spaces.md`.)*
- **`makeConfiguration()`:**
  - `applicationNameForUserAgent = "Version/<major>.<minor> Safari/605.1.15"`. The major and minor come from the running macOS (26.x → `Version/26.x`). Sites then see a Safari UA instead of a bare `AppleWebKit` one, which some sites treat as an outdated browser.
  - `allowsAirPlayForMediaPlayback`.
  - Element fullscreen enabled.
  - `preferences.isFraudulentWebsiteWarningEnabled`.
- **`makeRelatedTab(configuration:opener:)`:** builds a popup tab on **the exact configuration WebKit passes to `createWebViewWith`**. This is required so `window.opener` works, which OAuth flows depend on.
- **`openExternally(url)`:**
  - Hands `mailto:`, `tel:`, app schemes and so on to `NSWorkspace`. It returns `false` when no app handles the scheme, and the tab then shows an "unsupported address" failure.
  - Under tests, URLs are recorded in `externallyOpenedURLs` instead of being opened.
- **`presentOpenPanel`:** an `NSOpenPanel` sheet for `<input type=file>`. Under tests it uses `openPanelResponder` (the test hook) or returns `nil`, so a modal panel never blocks the test host.

### `WebKitTab` delegates

| Delegate callback | Behaviour |
|---|---|
| `decidePolicyFor navigationAction` | Web schemes (`http`, `https`, `about`, `data`, `blob`, `file`, `javascript`) are allowed. Other schemes go to `openExternally` only if the navigation was user-initiated (a click or typed URL); otherwise they are cancelled quietly, so a page can't launch apps on its own. ⌘-click opens a background tab. `shouldPerformDownload` becomes `.download`. |
| `decidePolicyFor navigationResponse` | `!canShowMIMEType` or an attachment becomes `.download`. |
| `didBecome download` | `DownloadCenter.track(_:sourceURL:)`. |
| `didFail*` | `NavigationFailure.from(error, url)`. It ignores `NSURLErrorCancelled` and WebKit 102 ("frame load interrupted", which happens on downloads) and 204 (plug-in handled load). Otherwise it maps to friendly text: "Can't reach this page", "No internet connection", "Secure connection failed", and so on. |
| `webViewWebContentProcessDidTerminate` | Resolves any open prompt (so WebKit's completion handler isn't leaked) and sets `isCrashed`. The tab keeps its URL. `recoverFromCrash()` reloads it. |
| `createWebViewWith` | Creates a related tab through `TabHost.tab(_:didOpen:inBackground:)` and returns its WebView. |
| `webViewDidClose` | `TabHost.tabDidRequestClose`, which runs when the page calls `window.close()`. |
| JS `alert` / `confirm` / `prompt` | Set `pendingPrompt` (a `TabPrompt` whose completion runs once). The card is shown **inside that tab**, not as an app-modal alert, so other tabs and windows keep working. |
| `requestMediaCapturePermissionFor` | A `.permission` prompt: "Allow 127.0.0.1 to use your camera?". |
| `runOpenPanelWith` | `WebKitTabEngine.presentOpenPanel`. |

### `DownloadCenter`

- Each `DownloadItem` is `@Observable`, with `filename`, `destination`, `status` (`inProgress`, `finished`, `failed(String)`) and `sourceURL`.
- `decideDestinationUsing` writes to `~/Downloads` (or `/tmp/aere-uitest-<uuid>/Downloads` in tests).
- `uniqueDestination` sanitises the suggested name (removes `/` and `:`; an empty name becomes "download") and adds " (2)", " (3)", … before the extension.

### `AddressResolver`

`url(from:)` turns typed text into a URL, or returns `nil` when the text should be searched:

| Input | Result |
|---|---|
| `scheme://…` | As typed. |
| An opaque scheme: `mailto:`, `tel:`, `about:`, `data:`, `javascript:` … | As typed. |
| `localhost[:port]`, IPv4, `[ipv6]` | `http://` prefixed. |
| `host.tld[/…]` with an alphabetic TLD of 2+ letters, no spaces | `https://` prefixed. |
| (2026-12-13) A bare `name.word` (no path, port, query, fragment or `www.`) whose last word isn't a real top-level domain (`node.js`, `notes.txt`, `foo.unknownword`) | `nil` (search); `searchFirstAddress(from:)` gives `https://name.word` for an "Open" row under the search. |
| (2026-12-13) The same, ending in a TLD that is mostly a file type: `.md` `.py` `.rs` `.sh` `.zip` `.mov` `.java` (`readme.md`, `setup.py`) | Search first, "Open" one row down (lower-case: `README.MD` → `https://readme.md`); a visited site of that exact name opens first (History's top site; a site it merely starts, `deploy.shop` for `deploy.sh`, doesn't). |
| Anything else (`swift concurrency`, `foo`) | `nil`, which means search. |

- **Real top-level domain** (`isRealTopLevelDomain`): the public suffix list's ICANN section (the `PublicSuffixList` package, also used by the content blocker converter; linked to the app directly since 2026-12-13), directly or by a wildcard rule (`*.mm`). Names that only mean something locally stay addresses: `localhost`, `test`, `local`, `lan`, `internal`, `intranet`, `corp`, `home`, `private`, `example`, `invalid`. A non-ASCII TLD is left as before (address). `foo.bar` opens: `.bar` is a real TLD.
- **Why a file-type list on top of the list:** `.md` (Moldova), `.py` (Paraguay), `.rs` (Serbia), `.sh` (Saint Helena), `.zip`, `.mov` and `.java` are real, so the suffix list alone would open `readme.md`. Typed bare they are almost always file names. The list is kept short on purpose: TLDs with many everyday sites (`.pl`, `.ai`, `.so`, `.cc`, `.io`, `.app`, `.dev`) aren't in it, so `allegro.pl`, `x.ai`, `notion.so` open. The cost: a first visit to a real site such as `docs.rs` or `bun.sh` is one ↓ away; after that, History makes it the first row. Anything that says "address" (a scheme, `www.`, a path, a port, a query) opens as before.
- History arrives a few milliseconds after the keystroke (off the main thread), so a visited `readme.md` becomes the first row only then; Return pressed before that searches.
- **(Decisions 2026-12-13) A last word with digits** (`grafana.k8s`, starting with a letter) is never a public top-level domain: typed bare it is searched with "Open" one row down like `jira.acme`; with a path or port, or a last word starting with a digit (`1.5x`), it stays a plain search as before.
- **(Decisions 2026-12-13) Opened names open first, at once.** Once the person opens such a name (`jira.acme`, `grafana.k8s`, also `readme.md`): chooses its "Open" row, or a page there loads as a tab's main page (not an agent's tab), its origin (`http://jira.acme` stays http; never with a port) is remembered for the profile (`OpenedNameAddresses`, defaults key `aere.commandBar.openedNames`, at most 200 per profile). Typing exactly that name again makes "Open" the first row straight away (no History wait), with the search one row down. Private windows never record or use it; Clear Browsing Data with History forgets the range, Forget This Site the site's names, deleting a profile its list. Tests: `CommandBarCommandsE2ETests+OpenedNames.swift`.
- The "Open" row's address goes into `SchemelessAddresses` (http fallback) only when it is chosen, not on every keystroke.
- The Paper Plane (Little Arc) window's field has no rows: there these words are simply searched.
- Trade-off: an intranet name on a made-up ending outside the local list (`git.mycorp`) is now searched on Return; it is one ↓ away, or type it with `http://` or a trailing `/`.
- Search suggestions while typing treat a searched-first word exactly as before (an address: never sent), so a private host like `wiki.myteam` is never sent to the suggestion service just because it's now searched on Return.

- `searchURL(for:template:)` percent-encodes the query: spaces become `+`, and `& + = ? # /` are escaped.
- The default template is Google. `AERE_SEARCH_URL_TEMPLATE` (must contain `%s`) overrides it; tests point it at the fixture's `/search?q=%s`.

---

## 3. Web content area (`WebViewHostContainerView`, `TabNoticeView`)

- **The card:** a Scribble card (checker shadow + wobbly outline, `CardOutlineView`). Inside it, a `clipView` with `layer.cornerRadius` + `masksToBounds` holds exactly one tab's `WKWebView`, or the SwiftUI start page when there are no tabs.
- **`show(tab:)`:** removes the old WebView from the clip view (without destroying it) and adds the new one with autoresizing.
- **Notices:** bound per tab via `ObservationLoop`. When several apply, the highest priority wins: prompt > sign-in sheet > crash > navigation failure.

| Notice | Ids | Look |
|---|---|---|
| Crash | `aere.crashBanner`, `aere.crashReloadButton` | Paper covers the dead page; card "This page crashed" with a red underline and "Reload Page". |
| Navigation error | `aere.navigationErrorBanner`, `aere.navigationErrorRetryButton` | Paper cover; title, friendly message, the failed URL, "Try Again". |
| JS dialog | `aere.jsDialogSheet`, `aere.jsDialogMessage`, `aere.jsDialogConfirmButton`, `aere.jsDialogCancelButton`, `aere.jsDialogPromptInput` | A 0.78 paper scrim over the page (still visible); card with the page's host as the title. Return confirms, Esc cancels. |
| Permission | `aere.permissionPrompt`, `aere.permissionAllowButton`, `aere.permissionDenyButton` | Same scrim + card. |
| Sign-in (Pages 2026-12-13) | `aere.httpAuthSheet`, `aere.httpAuthUsername`, `aere.httpAuthPassword`, `aere.httpAuthRemember`, `aere.httpAuthLogInButton`, `aere.httpAuthCancelButton`, `aere.httpAuthWarning`, `aere.httpAuthFailedNote` | Same scrim + card: "Log in to <host>", fields, "Remember in Passwords". `docs/features/pages-2026-12-13.md`. |
| Leave this page? (Pages 2026-12-13) | `aere.leavePagePrompt`, `aere.leavePageLeaveButton`, `aere.leavePageStayButton` | Same scrim + card. Return leaves, Esc stays. |
| Certificate details (Pages 2026-12-13) | `aere.certificateDetailsButton`, `aere.certificateDetails`, `aere.certificateVisitAnywayButton` | On the navigation error card of a bad certificate: Show details, then "Visit anyway (not safe)". |

---

## 4. Sidebar (`Features/Sidebar/`)

- **`SidebarView` (`aere.sidebar`):**
  - Opaque. It draws its own phase-matched paper, so bitmap captures don't read the transparent hole as black (`docs/bugs-and-lessons.md` #22).
  - **Address pill** `AddressPillView` (`aere.addressDisplay`; `accessibilityValue` is the full URL):
    - A small `AereBrowserMarkView` loading indicator (`aere.loadingIndicator`). It uses `.working` mode while loading and `.still` when idle; value `loading` / `idle`.
    - The host, or "Search or enter address" when empty.
      - (M10) A long host loses whole labels from the front ("…mozilla.org", `URLDisplay.shortened`), never the registrable domain, and the tooltip has the whole host.
      - The page tools laid over the pill's end fade out when the host doesn't fit beside them, and come back while the pointer is on the pill. See `docs/bugs-and-lessons.md` #95, #97.
      - (2026-12-09, owner) Only the essentials sit there: Site Settings always, Reader only on a readable page (hidden, not greyed, #1086), Translate and AI only when offered; 25 pt each (`updateToolInsets`). Easel clips and Boosts are in the page's right-click menu (`aere.menu.pageAddToEasel`, `aere.menu.boostSite`, never in incognito), the tab row's (`aere.menu.addToEasel`, also on an unloaded tab, then without a picture) and the Command Bar. The engine does not know the shell: the page menu goes through `WebKitTab.pageMenuDecorator` (#1085). Tests call the decorator on an empty menu; WebKit's real menu was never driven.
    - A lock glyph (`aere.securityIndicator`; value `secure` / `not-secure` / `none`). An unsecured page shows an open lock in the warning colour.
    - A red progress line along the bottom edge.
    - Clicking the pill opens the Command Bar on the current tab (same as ⌘L).
  - **Today** (`aere.todaySection`): a "New Tab" row (`aere.newTabButton`) and a scrolling list of `TabRowView`s.
  - **Footer:** the logo mark (`aere.logoMark`) and the Space switcher (`aere.spaceSwitcher`, five `SpaceDotButton`s `aere.spaceButton.<theme>`; the current one is circled in red).
- **`TabRowView` (`aere.tabRow.<uuid>`):**
  - A letter badge (first letter of the host or title), or the working mark while loading.
  - The title (with " — crashed" when the tab crashed).
  - A close button (`aere.tabCloseButton.<uuid>`) shown on hover or when selected.
  - The selected row gets the raised card + checker shadow; `accessibilityValue` is `"selected"`.
- **`setTabs(_:selectedID:)`** reconciles rows by tab id. Existing rows are kept, so their `ObservationLoop`s aren't torn down on every change.
- **`ChromeHeaderView`:** the traffic lights, the sidebar toggle (`aere.sidebarToggleButton`), back/forward (`aere.navBackButton`, `aere.navForwardButton`) and reload/stop (`aere.navReloadStopButton`, value `reload` / `stop`). The glyphs are hand-drawn `ScribbleGlyph`s; disabled buttons use `inkFaint`.
- **Collapse (⌘S or the toggle):**
  - `BrowserRootView.setSidebarCollapsed(_:animated:)` hides the sidebar and widens the web card.
  - It animates with `NSAnimationContext` (0.22 s) except under the test host or Reduce Motion.
  - The header stays put, so the traffic lights don't jump.

---

## 5. Command Bar v1 (`Features/CommandBar/CommandBarController.swift`)

- **`CommandBarPanel` (`aere.commandBarPanel`)** is a borderless, **non-activating** `NSPanel` (`.nonactivatingPanel`, `becomesKeyOnlyIfNeeded = false`, `canBecomeKey = true`).
  - It is added as a **child window** of the browser window, so it moves with the window and never shows up on its own in Mission Control.
  - It is `min(640, max(360, anchor width − 80))` pt wide, centred over the web card, with its top `min(140, 18 % of the card height)` below the card's top.
- **Modes:**
  - `.newTab` (⌘T): empty field; commit opens a new tab.
  - `.currentTab` (⌘L or clicking the address pill): prefilled with the current URL and selected; commit loads the URL in the current tab.
- **`suggestions(for:tabs:searchTemplate:)`** returns at most 7 items, in this order:
  1. "Open" for a resolvable address.
  2. "Search <engine host>" for the text.
  3. Up to 5 open tabs whose title or URL contains the text, as "Switch to Tab".

  Each `CommandBarSuggestion` has a `kind` (`address`, `search`, `tab`) and an action (`open(URL)` or `switchTab(UUID)`).
- **Keyboard:** handled in `control(_:textView:doCommandBy:)`.
  - ↓ / ↑ / Tab move the selection.
  - Return commits.
  - Esc (`cancelOperation:`) dismisses.
  - Resigning key while the app is active dismisses too (clicking back into the page closes the bar, as in Arc).
- **UI:**
  - `CommandBarCardView`: a Scribble card, input `aere.commandBarInput` with a red cursor bar, and results `aere.commandBarResults`.
  - `CommandBarRowView` (`aere.commandBarResult.<i>`): the selected row has a red cursor bar and `accessibilityValue` `"selected"`; `accessibilityHelp` is the kind.
- **Under the test host:** the panel is shown with `order(.above, relativeTo: parent.windowNumber)` + `makeKey()`, never `orderFront`/`makeKeyAndOrderFront`, so it doesn't jump in front of the user's apps.

---

## 6. Keyboard shortcuts (`BrowserShortcut`)

Shortcuts are matched in `BrowserWindow.performKeyEquivalent(with:)` **before** the event reaches the first responder. They therefore work while a web text field has focus; WebKit would otherwise use ⌘L/⌘T/⌘W itself or swallow them.

| Keys | Action |
|---|---|
| ⌘T | Command Bar → new tab |
| ⌘L | Command Bar → current tab |
| ⌘W | Close the tab (the window if there are no tabs) |
| ⇧⌘T | Reopen the closed tab |
| ⌘S | Toggle the sidebar |
| ⌘R / ⌘. | Reload / stop. (M10) A stop pressed before WebKit has the navigation's policy answer cancels it at that answer (#96). |
| ⌥⌘R | Reload ignoring the cache |
| ⌘O | Open a file from the Mac |
| ⌘[ / ⌘], ⌘← / ⌘→ on a page | Back / forward |
| ⌥⌘↓ / ⌥⌘↑, ⌃⇥ / ⌃⇧⇥ | Next / previous tab. Also other browsers' keys: [what every browser has](browser-basics.md) |
| ⌘1…⌘8, ⌘9 | Tab N, last tab |

- ⌃⇥ never reaches `performKeyEquivalent` (AppKit uses it for key-view looping), so `BrowserWindow.sendEvent` catches it first.
- The SwiftUI `App` now has only a `Settings` scene. Its `.commands` (`BrowserCommands`) rebuild the File/View/History menus so the same actions show in the menu bar. They dispatch through `AereAppController.perform(_:)` to the active browser window.
- **App lifecycle:**
  - The app delegate opens a browser window at launch (except under the XCTest host).
  - Clicking the Dock icon with no windows opens one (`applicationShouldHandleReopen`).
  - URLs opened from outside (default-browser handoff) open as tabs in the current window.

---

## 7. Start page (`StartPageView`)

This is the SwiftUI view shown in the web card when the window has no tabs:

- the hero mark (`aere.heroMark`),
- "Untangle the web.",
- a hint line,
- a primary "New Tab" button (`aere.startNewTabButton`).

Under `--ui-testing` it also shows the M1 persistence probe: "Add Item" (`aere.addItemButton`) and "Items: N" (`aere.itemCountLabel`). These go away when M4 replaces SwiftData. *(Removed in M4 together with `Item.swift`.)* `ContentView.swift` (the M1/M2 SwiftUI root) was deleted.

---

## 8. Tests (`Aere BrowserE2ETests/Smoke/BrowserShellSmokeE2ETests.swift`)

### Run

```bash
xcodebuild test -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" \
  -only-testing:"Aere BrowserE2ETests" -derivedDataPath /tmp/aere-dd
```

Result: 22/22 pass (3 Foundation + 6 Design System + 13 Browser Shell).

### Helpers (`Harness/BrowserTestSupport.swift`)

- `browser` (the current `BrowserWindowController`), `fixtureURL(_:)`, `webView(of:)`
- `openTabAndWait`, `waitForLoad(of:title:)`, `waitUntilAsync`, `text(_:in:)` (DOM `textContent`)
- `commandBarPanel()`, `typeInCommandBar`, `commandBarCommand`
- `TestDriver.typeText` (sets the string and posts `textDidChange`), `performTextCommand`, `window(identifier:)`

### New fixture routes (`LocalHTTPFixtureServer`)

| Route | Purpose |
|---|---|
| `/user-agent` | Echoes the `User-Agent` header. |
| `/status/404`, `/status/500` | Error status pages. |
| `/hang` | Waits 60 s before answering. Cancelled on `stop()`. |
| `/crash-oom` | Page for the crash test. |
| `/search` | Search fixture for the Command Bar template. |
| `/dialogs` | `alert` / `confirm` / `prompt` buttons that write results to the DOM. |
| `/upload` | `<input type=file>` page. |
| `/oauth-start`, `/oauth-popup` | Popup with `window.opener.postMessage` + `window.close()`, plus a cookie. |
| `/peek-target` | `target=_blank` link target. |
| `/download/sample.txt` | 1024 bytes, `Content-Disposition: attachment`. |
| `/redirect-1` → `/redirect-2` → `/redirect-final` | Redirect chain. |

### What each test checks

| Test | Verifies |
|---|---|
| `testShellChromeIdentifiersAndScribbleTrafficLights` | Every `aere.*` shell id exists. The standard buttons are hidden. Zoom fills the visible frame. Minimise miniaturises. Close closes and the window leaves `NSApp.windows`' visible set. |
| `testCommandBarOpensURLInNewTabAndNavigationControlsWork` | ⌘T → type URL → Return opens a tab. Page A → link → B. Back/forward buttons. ⌘R increments the server count. Stop on `/hang`. The address pill value and security indicator update. |
| `testCommandBarSearchRoutingKeyboardSelectionAndEscape` | Words → fixture `/search?q=…`. ↓/↑ selection. Esc dismisses. ⌘L prefills the current URL. `AddressResolver` table assertions. |
| `testSidebarCollapseExpandsWebContainerAndRestores` | ⌘S hides the sidebar, the web card widens, the traffic lights stay put, and the sidebar is restored. Light-mode snapshots. |
| `testTabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen` | A JS counter survives switching tabs (same `WKWebView` instance, no new request). ⌘W, ⇧⌘T, tab close button. |
| `testSafariUserAgentOnTheWireAndInJavaScript` | The `User-Agent` header and `navigator.userAgent` contain `Version/` + `Safari/605.1.15`. |
| `testWebContentCrashShowsBannerOnlyInThatTabAndReloadRecovers` | Two tabs have different WebContent PIDs. SIGKILL one: its banner shows, the other tab still runs JS, "Reload Page" recovers. |
| `testNavigationErrorsForUnreachablePortAndUnknownScheme` | A closed port shows "Can't reach this page", and Try Again works after starting a listener. `aere-invalid://` shows unsupported. `mailto:` is handed off (recorded). 404 renders the page with no banner. |
| `testJavaScriptDialogsAppearInsideTheTab` | `alert`, `confirm` (OK and Cancel) and `prompt` (typed text) round-trip into the DOM. |
| `testPopupOpensAsRelatedTabWithOpenerAndClosesItself` | `window.open` becomes a related tab after its opener. `postMessage` to the opener works. `window.close()` removes the tab. A `target=_blank` link opens a tab. |
| `testAttachmentDownloadLandsInTheDownloadsFolder` | The 1024-byte file finishes in the test Downloads folder, and a second download is named "aere-sample (2).txt". |
| `testFileInputUsesOpenPanelHook` | The hook's file shows up in `input.files[0].name`. |
| `testBrowserShortcutsWinOverAFocusedWebField` | With a web `<input>` focused, ⌘L opens the Command Bar and ⌘T opens a new-tab bar. The typed text stays in the field. |

### Snapshots (`/tmp/aere-e2e-snapshots/`)

`command-bar-url`, `browser-shell-page`, `sidebar-expanded-light`, `sidebar-collapsed-light`, `crash-banner`, `navigation-error`, `js-alert`.

---

## 9. Not in M3 (planned)

- **M4:** SQLite + FTS5 history and frecency, so Command Bar v2 can suggest history; Profiles with `WKWebsiteDataStore(forIdentifier:)`; Spaces + sidebar hierarchy (Favorites/Pinned/Today); hibernation via `interactionState`; auto-archive.
- **M5:** a downloads popover UI (`DownloadCenter` already tracks items), find in page, page zoom, Split View, Peek, Little Arc.
