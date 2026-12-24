# Aere Browser Architecture

This document explains the concrete technical architecture of Aere Browser, why specific macOS and WebKit APIs were chosen (and others rejected based on SDK header inspection), how data and views flow through the app, and how the non-intrusive App-Hosted E2E harness works.

---

## 1. Platform, SDK, and Security Model

- **Target OS:** `macOS 26.0+` (`MACOSX_DEPLOYMENT_TARGET = 26.0`), built on `Xcode 27.3` (`MacOSX27.3.sdk`).
  - Because `MacOSX27.3.sdk` exposes macOS 27.0+ symbols (such as `WKWebView.load(_ url: URL)` and `WKWebpagePreferences.alternateRequest`), code targeting 26.0 uses 26.0-compatible APIs (e.g., `load(URLRequest(url:))`) or wraps newer APIs in `if #available(macOS 27.0, *)`.
- **Distribution & Entitlements (`ENABLE_HARDENED_RUNTIME = YES`, `ENABLE_APP_SANDBOX = NO`):**
  - Aere Browser is distributed directly (not via the Mac App Store).
  - App Sandbox is disabled because MAS sandbox rules restrict default-browser registration (`http`/`https`), arbitrary user-chosen download destinations, native extension/unpacking flows, and loopback HTTP test traffic (`127.0.0.1`) unless finely entitlement-scoped.
  - **Security Isolation Still Intact:** Hardened Runtime remains enabled (`flags=0x10000(runtime)`) for Gatekeeper/notarization, and System WebKit automatically runs web content inside macOS's out-of-process sandboxed XPC services (`WebContent`, `Networking`, `GPU`).
  - `Aere Browser/Info.plist` (merged with `GENERATE_INFOPLIST_FILE = YES` and `INFOPLIST_KEY_NSPrincipalClass = NSApplication`) declares `CFBundleURLTypes` (`http`, `https`) for default-browser and external-link intake, TCC usage descriptions (`NSCameraUsageDescription`, `NSMicrophoneUsageDescription`, `NSLocationUsageDescription`) to prevent macOS privacy crashes on WebRTC/geolocation prompts, and `NSAppTransportSecurity` (`NSAllowsArbitraryLoadsInWebContent = true`).
  - `Aere Browser/Aere_Browser.entitlements` enables `com.apple.security.device.audio-input`, `com.apple.security.device.camera`, and `com.apple.security.personal-information.location`.
- **Two build identities (section 21):** the Release configuration builds "Aere Browser" (`com.sanskarthapa.Aere-Browser`), and the Debug configuration builds "Aere Browser Dev" (`com.sanskarthapa.Aere-Browser.dev`). They are two apps with separate data. Tests always run in the Dev app.

---

## 2. Engine Decision: System WebKit (`WKWebView`) vs. Chromium vs. SwiftUI `WebPage`

### Why System WebKit Instead of Chromium/CEF or Dual-Engine
- **Shared OS Footprint:** `WebKit.framework` resides in macOS's `dyld` shared cache, keeping the app bundle small (<25 MB vs. ~350–500 MB for Chromium/CEF), build times in seconds, and CVE patching automatic via macOS updates.
- **Power & Graphics:** JavaScriptCore (JSC), CoreAnimation/Metal/VideoToolbox integration, ProMotion 120Hz scrolling, and WebKit's background timer clamping + App Nap deliver Safari-grade battery and idle RAM.
- **Why Not Dual-Engine on Day 1:** Pairing WebKit + CEF splits cookies, logins, caches, ad-blockers, and extensions across two incompatible worlds and doubles every feature's surface area. Instead, we isolate WebKit behind a Swift `TabEngine` protocol seam.

### Why AppKit `WKWebView` Instead of macOS 26+ SwiftUI `WebView` / `WebPage`
Direct inspection of `WebKit.swiftinterface` and `_WebKit_SwiftUI.swiftinterface` in `MacOSX27.3.sdk` verified that macOS 26+'s SwiftUI `WebPage` / `WebView` API cannot power a full Arc-class browser due to the following concrete gaps:

| Capability Required by Aere Browser | AppKit `WKWebView` | SwiftUI `WebPage` / `WebView` |
|---|---|---|
| Tab hibernation & session restore | `interactionState` (`Data?`, preserves back/forward + scroll) + `fetchData(of: .sessionStorage)` | **Missing** (`interactionState` does not exist) |
| OAuth / `target="_blank"` / `window.open` popups | `WKUIDelegate.webView(_:createWebViewWith:for:windowFeatures:)` using WebKit's exact passed `WKWebViewConfiguration` | **Missing** from `WebPage.NavigationDeciding` |
| Web Extensions (`WKWebExtensionController`) | `WKWebExtensionTab.webView(for:)` returns `WKWebView?` | **Incompatible** (`WebPage` does not expose `WKWebView`) |
| Live reparenting (Split View, Peek -> Tab, window move) | Reparent `WKWebView` (`NSView`) directly in AppKit hierarchy with zero reload | Risk of SwiftUI structural identity teardown/reload |
| Find-in-Page (`⌘F`) | `WKWebView.find(_:configuration:)` + `NSTextFinderClient` | **Missing** |
| Downloads | `WKNavigationDelegate` (`didBecomeDownload`) + `WKDownloadDelegate` | **Missing** |
| Zoom & Viewport Insets | `pageZoom`, `magnification`, `obscuredContentInsets` | **Missing** |
| Independent Renderer Crash Recovery | `WKNavigationDelegate.webViewWebContentProcessDidTerminate(_:)` | Only surfaced on active `load()` `AsyncSequence` |

---

## 3. Core Layering & Data Flow

```text
+-------------------------------------------------------------------+
| 1. AppKit Outer Shell (BrowserShell/ & Aere_BrowserApp)           |
|    BrowserWindow (titled+fullSizeContentView, hidden titlebar,    |
|    Scribble traffic lights, Space bezel) + BrowserWindowController|
|    WebViewHostContainerView (reparents live WKWebView NSViews)    |
|    CommandBarPanel / LittleArcPanel (floating NSPanel)            |
|    Shortcuts intercepted in BrowserWindow.performKeyEquivalent    |
+---------------------------------+---------------------------------+
                                  | hosts SwiftUI via NSHostingView
                                  v
+-------------------------------------------------------------------+
| 2. SwiftUI Inner Chrome (Design/, Features/)                      |
|    Collapsible Sidebar (Spaces, Favorites, Pinned, Today, Archive)|
|    Command Bar UI, Peek Overlay UI, Split Dividers, Boosts Editor |
|    Scribble Theme (Paper/Ink/CheckerShadow/DotGrid/Window anim)   |
+---------------------------------+---------------------------------+
                                  | commands & isolated state
                                  v
+-------------------------------------------------------------------+
| 3. Engine Seam (Engine/)                                          |
|    protocol TabEngine  <--- implemented by ---> WebKitTabEngine   |
|    TabWebState (@Observable per tab: title, url, progress, etc.)  |
|    WKUIDelegate · WKNavigationDelegate · WKDownloadDelegate       |
+---------------------------------+---------------------------------+
                                  | per-Profile data stores & rules
                                  v
+-------------------------------------------------------------------+
| 4. Persistence & Isolation (Persistence/)                         |
|    SQLite + FTS5 (Profiles, Spaces, Tabs, History, Boosts, ATC)   |
|    WKWebsiteDataStore(forIdentifier:) + WKWebExtensionController  |
|    WKContentRuleListStore + WKUserContentController (Boosts)      |
+-------------------------------------------------------------------+
```

### Key Invariants
1. **High-Frequency KVO Isolation:** `WKWebView.estimatedProgress`, `isLoading`, `title`, and `URL` update rapidly during navigation. They are stored strictly on a per-tab `@Observable` `TabWebState` object observed only by that tab's row/header/progress bar—never on global observable arrays—preventing 60Hz sidebar-wide SwiftUI re-renders.
2. **Reparenting Over Reconstruction:** Moving a tab between active focus, Split View panes, Peek overlays, and Little Arc windows reparents the exact `WKWebView` `NSView` inside `WebViewHostContainerView` rather than recreating a `WKWebView` or losing `window.opener`/JS state.
3. **Profile Isolation:** Each persistent `Profile` owns a non-zero `UUID` mapped to `WKWebsiteDataStore(forIdentifier:)` and its own `WKWebExtensionController`. Incognito tabs use `WKWebsiteDataStore.nonPersistent()` and separate `WKUserContentController` instances. Deleting a Profile releases all associated `WKWebView`s and controllers before calling `removeDataStore(forIdentifier:)`.
4. **Actor Isolation Discipline:** With `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, AppKit/SwiftUI/WebKit UI classes are safely `@MainActor` by default, while SQLite/FTS5 queries, `NWListener` fixture traffic, `.crx` stripping, and filter-list prep are explicitly `nonisolated` or `actor`/`OSAllocatedUnfairLock`-isolated.

---

## 4. Non-Intrusive App-Hosted E2E Testing Architecture (`Aere BrowserE2ETests`)

- **App-Hosted Execution (`bundle.unit-test` + `TEST_HOST`):**
  - `Aere BrowserE2ETests` compiles as a `bundle.unit-test` hosted inside the Dev app, `Aere Browser Dev.app` (`TEST_HOST = $(BUILT_PRODUCTS_DIR)/$(AERE_APP_NAME).app/…/$(AERE_APP_NAME)`, `BUNDLE_LOADER`), driving the real application stack without launching `XCTRunner.app` or triggering macOS Automation Mode.
- **Zero Focus-Stealing & Session Lifecycle (`AereLaunchOptions`, `AereAppController`, `AereAppDelegate`):**
  - When `XCTestConfigurationFilePath` is present in the environment or `--ui-testing` / `--non-intrusive-testing` is passed, `AereAppDelegate` sets `NSApp.setActivationPolicy(.accessory)` (not `.prohibited`, which blocks GUI windows), disables window restoration (`applicationSupportsSecureRestorableState` -> `false`), orders windows via `orderBack(nil)`, and calls `NSApp.deactivate()` on activation/key-window notifications.
  - Ordered-back windows are usually fully occluded by the owner's apps, and WebKit treats a page in an occluded window as hidden (`visibilityState` "hidden", DOM timers throttled to about one per second, no `requestAnimationFrame`). In non-intrusive runs `WebKitTab.installWebView` therefore switches off WKWebView's private `_windowOcclusionDetectionEnabled` (`WebKitTab.ignoreWindowOcclusion`, `responds(to:)`-guarded), so a page in the test window behaves as it would on screen, whatever the desktop shows; a background tab (not in a window) stays hidden. The shipped app never changes it (lesson #159).
  - Since M3, `BrowserWindowController` creates the `BrowserWindow` itself and sets `identifier` / accessibility identifier `aere.mainWindow` (M1/M2 used a SwiftUI `WindowGroup` + `WindowAccessor` in the now-deleted `ContentView.swift`). Under the test host `startTestSession` builds the window at 1100 × 720, origin (120, 120), and orders it back; `teardownTestSession` closes every browser window (which closes every tab).
  - `AereE2ETestCase` supports `startSession(arguments:environment:)`, `teardownSession(removeStorage:)`, and `relaunchSession(storageID:arguments:environment:)` inside the single `TEST_HOST` process—recreating the `AereStore` (M4; `ModelContainer` before), `Workspace` and `NSWindow` cleanly against `/tmp/aere-uitest-<uuid>/` and isolated `UserDefaults` suites.
- **Harness Components (`Aere BrowserE2ETests/Harness/`):**
  - `LocalHTTPFixtureServer.swift`: Dual loopback `Network.NWListener` (`127.0.0.1:0` IPv4 and `[::1]:0`/`localhost` IPv6) guarded by `OSAllocatedUnfairLock` with `nonisolated` APIs, `Content-Length` body draining, request logging (`origin`, `method`, `path`, `query`, `headers`, `body`), and deterministic HTML/JS fixtures.
  - `TestDriver.swift`: Behavioral E2E seam providing `autoreleasepool`-scoped `NSWindow`/SwiftUI accessibility tree queries, real `NSEvent` keyboard (`performKeyEquivalent`) & mouse (`sendEvent`) dispatch, `openExternalURL(_:)` via `NSApplicationDelegate`, live `WKWebView` location + `evaluateJavaScript` + load waits, `NSBitmapImageRep` off-screen backing-store capture (`bitmapImageRepForCachingDisplay(in:)`), luminance/pixel-diff helpers, and `Task.sleep`-based `waitForCondition`.
  - `AereE2ETestCase.swift`: Synchronous `setUpWithError()` / `tearDownWithError()` managing fixture server, session lifecycle, and cleanup.

---

## 5. Design Layer (`Aere Browser/Design/`, M2)

Full write-up: `docs/features/logo-and-design-system.md`.

- **One geometry for icon and app:** `AereBrowserMarkGeometry.swift` (CoreGraphics only, `nonisolated`) is compiled into the app and into `tools/make-aere-browser-icon.swift`, which renders the 10 macOS `AppIcon` slots and `brand/*.svg|png`.
- **Tokens → three colour forms:** `AereTheme.Swatch` resolves to a dynamic `NSColor` (AppKit views follow `effectiveAppearance`), a SwiftUI `Color`, or a fixed `CGColor` for a known appearance (CoreGraphics drawing in `draw(_:)`).
- **Testable chrome is AppKit:** anything E2E tests find, press or capture (`AereBrowserMarkView`, `ScribbleNSButton`, `SpaceBezelView`, `AccessibilityAnchor`) is an `NSView` wrapped for SwiftUI with `NSViewRepresentable`. SwiftUI is used for layout, text and non-interactive decoration.
- **Motion budget:** SwiftUI motion goes through `ScribbleTimeline` (≤ 30 fps, paused off screen/background, static under Reduce Motion). AppKit motion (`AereBrowserMarkView`) uses an occlusion-aware `NSView.displayLink` capped at 24/30 fps that only invalidates; frame time is sampled in `draw(_:)`. Reduce Motion = `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || --reduce-motion`.
- **No UIKit:** textures are `CGContext` → cached `CGImage` (`ScribbleTexture`), fonts are `NSFont` descriptors with `.rounded` / `.serif` + italic designs.

---

## 6. Browser Shell & Engine Seam (M3)

Full write-up: `docs/features/browser-shell.md`.

- **Window choice:** `BrowserWindow` is a *titled* `NSWindow` with `.fullSizeContentView`, a transparent hidden titlebar and hidden standard buttons, not `.borderless`. Titled windows keep the system rounded corners, shadow, edge resizing, native full screen and key status; the chrome is drawn by our own views (`TrafficLightsView`, `ChromeHeaderView`, `SpaceBezelView`). Because the standard buttons are hidden, our traffic lights call `close()` / `miniaturize` / `zoom` directly (`performClose:` & co. beep without a visible standard button).
- **Ownership:** `AereAppController` owns one `WebKitTabEngine` (shared data store + `DownloadCenter`) and an array of `BrowserWindowController`s. A controller owns its window, its `tabs: [BrowserTabHandle]` and its `CommandBarController`; its Space, selection and closed items, with every rule about them, are in its `WindowTabs` (`BrowserShell/WindowTabs.swift`, no views, so unit tests can drive it). The SwiftUI `App` only declares `Settings` and `.commands`; browser windows are created imperatively (`openBrowserWindow(urls:)`).
- **Engine seam:** the shell talks to `TabEngine` / `BrowserTabHandle` / `TabHost` (protocols in `Engine/TabEngine.swift`). `WebKitTab` wraps one `WKWebView`, implements `WKNavigationDelegate` + `WKUIDelegate`, and mirrors KVO into a per-tab `@Observable TabWebState`, writing only when a value changed. Downloads go through `DownloadCenter` (`WKDownloadDelegate`).
- **AppKit ↔ Observation:** AppKit views bind to `TabWebState` with `ObservationLoop` (`withObservationTracking`, re-armed on every change, cancelled on rebind/deinit). Only the selected tab's header/pill/notices and each row's own state are observed — no global observable tab array.
- **Reparenting:** `WebViewHostContainerView.show(tab:)` removes the previous tab's `WKWebView` from its clip view and inserts the next one. WebViews are never recreated on selection, so JS state, scroll position, `window.opener` and media survive (verified by a JS counter test).
- **Popups:** `createWebViewWith` must return a WebView built on the configuration WebKit passes in; `WebKitTabEngine.makeRelatedTab(configuration:opener:)` does that and the controller inserts the tab right after its opener, keeping `window.opener` working for OAuth.
- **Per-tab UI, not app-modal:** JS `alert`/`confirm`/`prompt`, media permission requests, crashes and navigation failures are stored on `TabWebState` (`pendingPrompt`, `isCrashed`, `navigationFailure`) and shown as Scribble cards inside that tab's web card. A dialog in one tab never blocks other tabs or windows.
- **Shortcuts:** `BrowserShortcut.match(_:)` is checked in `BrowserWindow.performKeyEquivalent` before the responder chain, so ⌘L/⌘T/⌘W work even when a focused web field would otherwise take them; ⌃⇥ is caught in `sendEvent` because AppKit consumes it for key-view looping.
- **Command Bar:** a non-activating `NSPanel` attached as a child window of the browser window, keyboard-driven through its `NSTextField` delegate. Under the test host it is ordered with `order(.above, relativeTo:)` + `makeKey()` so it never comes in front of the user's apps.
- **Web compatibility:** Safari-style UA suffix via `applicationNameForUserAgent`; non-web schemes are handed to `NSWorkspace` only for user-initiated navigations; `NavigationFailure` filters cancellations and WebKit 102/204; a WebContent crash is isolated to its tab and recovered with reload.

---

## 7. Persistence, Profiles & Spaces (M4)

Full write-up: `docs/features/persistence-profiles-spaces.md`.

- **Store.** `AereStore` (`Persistence/`) is a `nonisolated` class that owns one SQLite connection on a private serial queue.
  - Writes are fire-and-forget (`queue.async`). Reads are `async`. `close()` is the only blocking call.
  - Settings: WAL, `foreign_keys=ON`, migrations tracked by `PRAGMA user_version`.
  - History is indexed by an external-content FTS5 table kept in sync by triggers, and ranked by a precomputed frecency key with a one-week half-life.
  - The main actor never runs SQL.
- **Live model.** `Workspace` (`Features/Workspace/`, `@MainActor`) holds Profiles, Spaces and `SidebarItem`s (favorites, pinned tabs and folders, Today tabs).
  - It is the single place mutations happen. Each mutation updates memory, enqueues a store write, then notifies `WorkspaceObserver`s (the window controllers).
  - It replaces M3's per-window `tabs` array. A window (`WindowTabs`) only holds `currentSpaceID`, `selectedItemID` and what it closed, and `tabs` is derived from the current Space's Today list.
- **Tab id = item id.** Tab handles are created lazily and unloaded: there is no `WKWebView` until `wake()` or `load(_:)`. Session restore and hibernation both depend on this. A restored or hibernated tab is a handle holding a URL, a title and an `interactionState` blob.
- **`TabHost` moved.** The `Workspace` is now the `TabHost`. It handles popups, `window.close()`, history recording and title updates, and forwards window-level requests to the observing controller through `WorkspaceObserver`.
- **Data stores.**
  - `WebKitTabEngine` caches one `WKWebsiteDataStore(forIdentifier:)` per profile, and uses `.nonPersistent()` for incognito.
  - Deleting a profile closes its tabs, notifies the windows (so the web views are released), drops the cached store, then calls `WKWebsiteDataStore.remove(forIdentifier:)`. That call retries while WebKit reports the store "in use".
  - Under `--ui-testing`, persistent stores still live in `~/Library/WebKit/<bundle id>/WebsiteDataStore/`, so test teardown removes the ones this process created. The test host's bundle id is the Dev one (`com.sanskarthapa.Aere-Browser.dev[.slotN]`), so tests never touch the Release app's stores (section 21).
- **Incognito** is a separate store-less `Workspace` per window (`aere.incognitoWindow`). It records no history and has no archive, and the window's close shuts it down.
- **Sweeps.** The workspace runs hibernation and auto-archive `Timer`s (thresholds come from launch flags).
  - Both use `SidebarItem.lastActiveAt`, which is set when a tab is selected and again when it is left.
  - Both skip tabs that are selected, showing a prompt, capturing camera or microphone, or playing media (`requestMediaPlaybackState`).
- **Overlays.** The Space editor, profile switcher and manager, archive drawer and rename card are in-window `OverlayCardView`s (`BrowserShell/OverlayView.swift`) rather than `NSPopover` or sheets, so they stay inside the window `TestDriver` searches and never activate the app. A left click or a right-click on a card or beside it never reaches the page or the sidebar behind: a left click beside the card closes it, and a right-click or ⌃-click there or on it does nothing (no menu of what is behind; the card stays, with anything half typed). AppKit hands a right-click nothing has a menu for to the view beneath, so the card and the overlay keep it; a row or a field with a menu shows its own. Context menus are `NSMenu`s built by the controller, with an `aere.menu.*` identifier on every item.


---

## 8. Split View, Peek, Little Arc, Page Tools & Media (M5)

Full write-up: `docs/features/split-peek-littlearc-chrome-media.md`.

- **One host type for web views.** `TabPaneView` (in `WebViewHostContainerView.swift`) holds a tab's `AereWebView` plus its notices.
  - It is used by the primary pane, each Split View pane (`SplitContainerView`), the Peek card and the Little Arc panel.
  - Moving a tab between them is `addSubview` (reparenting). The `WKWebView` and its web process are never recreated.
  - Tests prove this with a per-load `#load-token` and fixture request counts.
- **Split groups are workspace data.** `SplitGroup` (2–4 item ids plus width fractions, per Space) lives in `Workspace` and is persisted in `split_groups` (schema v2). The window derives `displayedItemIDs` from the selected tab's group. The focused pane is the selected tab and carries the single red accent.
- **Transient tabs outside the sidebar.** Peek (`PeekSession`) and Little Arc (`LittleArcWindowController`) own a tab with no `SidebarItem` and act as its `TabHost`.
  - "Expand" and "Open in Space" hand the same handle to `Workspace.adoptTab(_:in:after:)`, which is still the single mutation point.
  - A cross-profile Little Arc promotion reloads, because a live web view can't change data store.
- **Aere's own script world.** `AerePageScript` runs in `WKContentWorld.world(name: "aere")` with one `aere` message handler (`ScriptMessageRouter`, stateless).
  - It reports context-menu links and media state.
  - Native code calls back with `callAsyncJavaScript(…, in: nil, in: world)`: find counts, reader extraction, media controls, PiP.
  - Page scripts can't see or spoof any of it.
  - Aere never injects into the page world, with **one exception** (M12e, approved by the owner 2026-12-03): the `Notification` shim (`NotificationPageScript`) and its one page-world handler `aereNotifications`. WKWebView has no public Web Notifications API, and a page only sees `window.Notification` in its own world. The shim holds nothing secret; `NotificationManager` treats every message as untrusted (§19).
- **Site settings** (zoom, camera, microphone, location) are per profile and per origin. They live in `Workspace.siteSettings` and are persisted in `site_settings` (schema v3). Tabs ask the `TabHost` for a remembered decision before prompting.
- **Window-level chrome** (find bar, zoom indicator, media mini-player) is AppKit inside the existing window. Downloads, reader, site permissions and Peek are in-window `OverlayCardView`s. The only new window type is `LittleArcPanel`, a non-main `NSPanel` that never activates the app under tests.
- **Private WebKit API in M5.** Both uses are guarded with `responds(to:)` and documented in `docs/bugs-and-lessons.md`:
  - `_inspector` / `show` for ⌥⌘I (#44). Skipped under tests.
  - `_allowsPictureInPictureMediaPlayback` on `WKPreferences`, set through KVC, so `<video>` can enter Picture in Picture on macOS (#41).

---

## 9. Air Traffic Control, Content Blocking, Boosts, Web Extensions & Easels (M6)

Full write-up: `docs/features/atc-blocking-boosts-extensions-easels.md`.

- **One place configures every web view.** `WebContentServices` (one per app session, owned by `AereAppController`) is the engine's `WebContentConfigurator`.
  - `WebKitTabEngine.makeConfiguration` calls `configure(_:for:)` for every web view: tabs, split panes, Peek, Little Arc and popups. It does three things:
    - sets `webExtensionController` for the tab's profile;
    - attaches the profile's compiled `WKContentRuleList`, unless blocking is off for the tab's Space;
    - adds the profile's Boost user scripts.
  - The engine keeps a weak list of open tabs (`openTabs`), so a settings change can be re-applied to live web views without reloading them.
  - Tabs get their Space at creation (`makeTab(…, spaceID:)`), so the first load already has the right list (`docs/bugs-and-lessons.md` #51).
- **Workspace-owned models, one per feature.**
  - `Workspace.airTraffic` (`AirTrafficControl`), `.contentBlocking` (`ContentBlockingSettings`), `.boosts` (`BoostLibrary`) and `.extensions` (`ExtensionRegistry`).
  - Easel records sit inside the `Workspace` itself.
  - Each change updates memory, enqueues a store write, then notifies: `onChange` closures for `WebContentServices`, `WorkspaceObserver` for windows.
  - Schema: v4 `atc_rules.is_enabled`, v5 `site_settings.content_blocking`, v6 `extensions`, v7 `sidebar_items` rebuilt to allow `kind = 'easel'` (#47).
- **Air Traffic Control** sits in front of M5's external-link path. `AereAppController.handleExternalURLs` asks `externalURLRouter` (a test hook), then `workspace.airTraffic.route(url)`.
  - Matching: ordered rules (host / prefix / regex); the first enabled match with a live target Space wins.
  - Otherwise the fallback Space, and failing that Little Arc.
- **Content blocking** compiles one list per persistent profile, plus a shared list for incognito.
  - A list is built-in rules + custom rules + one `ignore-previous-rules` rule (`if-top-url`) for the sites switched off (#50).
  - JSON is prepared and hashed off the main actor. Lists are cached in memory and in `WKContentRuleListStore(url: <storage root>/ContentRules)` under `aere-<hash>`, so unchanged rules are never recompiled (#52).
  - No filter list is downloaded.
- **Content worlds.**
  - The page world belongs to the site.
  - `aere` (M5) is Aere's own script.
  - `aere-boosts` holds the user's Boost CSS/JS and the Zap picker. It has no message handler, and every script is guarded by `location.origin` (#48).
  - Extension content scripts run in the worlds WebKit's extension controller manages.
  - User code (Boosts, extensions) never runs in the app process or the page world.
  - (M12e) The only Aere script in the page world is the `Notification` shim, with its own handler (`aereNotifications`, §19).
  - (2026-12-08) The ad blocker's vetted scriptlets (`ScriptletCatalog`, a fixed in-app set) are the second page-world exception.
  - (M18, owner-approved 2026-12-10) The agent console capture is the third: a page-world script added only to agent-controlled tabs, by `WebContentServices` from `AerePageFeature.agentPageWorldScripts(for:)` (§38). The driver's own scripts run in `aere-agent` (`AgentPageScripts.world`).
  - Rebuilding user scripts re-adds `AerePageScript` first (#49).
- **Web extensions** use WebKit's `WKWebExtension` API, no private API.
  - One controller per persistent profile (non-persistent under tests, #53) and one context per enabled extension (`uniqueIdentifier` = record id). Incognito gets no controller.
  - `BrowserWindowController` is the `WKWebExtensionWindow`, and `WebKitTab` is the `WKWebExtensionTab`.
  - Popups are `ExtensionPopupCard` overlays hosting `action.popupWebView`, and permission prompts are in-window cards.
  - `.zip` / `.crx` / folder unpacking (`ExtensionPackage`) runs in a detached task.
- **Easels** are a third sidebar item kind (`.easel`, Pinned section, selectable like a tab).
  - Selecting one swaps the page card's content for `EaselCanvasView` (`WebViewHostContainerView.show(easel:)`). The canvas is all AppKit: text cards, ink strokes drawn with `ScribblePen.curve`, and web-clip cards made from `WKWebView.takeSnapshot`.
  - The document is JSON in `easels.document`, encoded on the store queue. Undo is an in-memory stack of 50 steps.
- **UI rules held.**
  - Every M6 surface is an in-window `OverlayCardView` or an AppKit view with an `aere.*` id: the ATC editor, content-blocking card, Boost editor, extension manager / permission / popup cards and Easel canvas. M6 adds no new window types and no `NSPopover`s.
  - Shared form controls (`ScribbleToggle`, `ScribbleMenuButton`, `ScribbleCodeBox`, `ScribbleBanner`) live in `Design/ScribbleForms.swift`.
  - No new keyboard shortcuts: everything is reachable through Command Bar commands (`AppCommand`), which are listed first when the query starts one of their keywords.

## 10. E2E Suite & Hardening (M7)

The M7 suite (features crossed, journeys, hostile input) has since been merged by feature: `docs/features/test-consolidation.md`. What it hardened, with the root causes in lessons #61–#70:

- **Untrusted text is cleaned at the boundary.** `PageText` (in `TabWebState.swift`) makes page titles single-line, bidi-free and ≤ 300 characters before they reach any chrome, history or FTS; dialog messages are capped at 2 000. The address pill shows `URLComponents.encodedHost` (punycode) and never `user:password@`.
- **Untrusted input is refused early.** `AddressResolver` never resolves `javascript:`; `AereAppController` accepts only http/https with a host (≤ 2 MB) from Launch Services, and local web documents opened from Finder (#1710); `WebKitTab` refuses page-initiated top-level navigations to `file:`/`data:`, caps popup bursts (4 per 2 s), and offers "Block Dialogs" from a page's second dialog.
- **Files from outside stay inside their folder.** `DownloadCenter.sanitizedFilename` + reserved destinations for downloads; `SafeZip` (strict, size-limited, CRC-checked) for extension archives and the zips of Antigravity's plugins.
- **The store opens no matter what.** `AereStore.openRecovering` moves a damaged file aside, leaves a newer schema untouched, and runs unsaved when it must; `StoreIssueCard` tells the user.
- **Flight Paths (ATC) regexes are bounded.** Patterns are at most 512 characters, nested quantifiers are refused with an explanation, and a regex sees at most 2,048 characters of the address (#68).
- **Extension popups** size themselves from the page, between 120 × 40 and 800 × 600 (#65).
- **Accepted limits.**
  - The popup cap is per tab and by time: a page that opens one popup every 600 ms is not stopped. WebKit's need for a click is the main defence.
  - The nested-quantifier check also refuses some harmless patterns, such as `(ab+)+c`.
  - Punycode is shown for every international domain, also honest ones: there is no guessing about look-alike letters.
  - No test uses a real camera, microphone or location grant, so sleep sparing a tab that records was never driven end to end.


---

## 11. First-Run Onboarding & Import (M8)

Full write-up: `docs/features/onboarding.md`.

- **When it shows.** `AereAppController.launch()` records whether `aere.sqlite` existed *before* opening the store. Onboarding shows on a fresh install or after an interrupted first run (`aere.onboarding.pending`), never after `aere.onboarding.completed`, and never under the XCTest host unless `--show-onboarding` / `--onboarding-if-needed`.
- **A first run comes before any browser window.** URLs that arrive meanwhile (launch arguments, Launch Services) are queued on the controller, shown on a "link is waiting" card, and opened as tabs in the browser window that replaces onboarding in the same frame. A replay (Command Bar or Settings) opens over the current browser window and applies to its Space.
- **Separate window, AppKit only.** `OnboardingWindowController` owns an `OnboardingWindow` with a canvas (`OnboardingCanvasView`) and real control panels on top. There is no `WKWebView` and no SwiftUI, so tests can find and press everything (`aere.onboarding.*`).
- **One timeline, injectable clock.**
  - `OnboardingTimeline` keeps scene start times from an `OnboardingClock`. The canvas computes the frame time inside `draw(_:)`, as `AereBrowserMarkView` does (lesson #13).
  - `ManualOnboardingClock` (`--onboarding-manual-clock`) makes every frame reproducible for tests and the demo recorder.
  - A `Timer` ticks at 30 fps only while something moves, about 4 Hz at rest for the caret, and not at all when the window is occluded or Reduce Motion is at rest.
- **Import is a pure, off-main reader plus a main-actor writer.**
  - `BrowserImporter` / `BrowserImportFormats` are `nonisolated` and run in `Task.detached`. They read copies of locked SQLite databases from a temporary folder and return plain `Sendable` payloads.
  - The controller applies the payload on the main actor through `Workspace` (`importBookmarks` → one pinned "From <Browser>" folder of unloaded tabs; `importSpaces` → Arc Spaces) and `AereStore.importHistory` (one transaction on the store queue).
  - The browsers' data root is injectable (`--import-home=`). The test host never falls back to the real home folder.
- **Never read:** passwords, cookies, cards, autofill and sessions. Those files are not opened.
- **Settings.** `AereSettings` holds the search engine, "always reduce motion" and the onboarding flags in the launch's `UserDefaults` suite (isolated per test session) and posts `didChangeNotification`.
  - `AereTheme.reduceMotion` = system setting, `--reduce-motion`, or the stored toggle.
  - The Command Bar and Little Arc search with `AereSettings.searchTemplate`; `AERE_SEARCH_URL_TEMPLATE` still wins.
  - The Settings window hosts AppKit pages (`Features/Settings/`, section "Settings" below).
- **System side effects stay behind hooks.** "Open Privacy Settings" and "Make Aere your default browser" are recorded, not performed, under tests. The default browser is only ever set from an explicit button, through `NSWorkspace.setDefaultApplication(at:toOpenURLsWithScheme:)`, which macOS confirms with the user.
- **Demo video.** `OnboardingDemoRecorder` (in `Aere BrowserE2ETests/Harness/` since the overnight round) renders the manual-clock onboarding with `cacheDisplay` into a 2x sRGB bitmap per frame and encodes with `AVAssetWriter` (H.264). The opt-in `OnboardingDemoVideoE2ETests` writes `dist/onboarding-demo.mp4` (gitignored).

## 12. Deferred Features (M9)

Full write-up: `docs/features/deferred-features.md`.

- **Sidebar drag and drop.**
  - Rows and tiles are `SidebarDraggable` sources. `SidebarView` maps a point to a `SidebarDropTarget` (before or after a row, into a folder, a section slot, or a Space dot) and shows `SidebarDropIndicatorView`.
  - The drop goes through `Workspace.drop` / `canDrop`, which keeps the single mutation point. Same-profile moves keep the live `WKWebView`.
  - In the app a drag is a real `NSDraggingSession` with a private pasteboard type. Under the XCTest host the rows track it in-process, through the same target and drop code (lesson #77).
- **Favicons.**
  - `AerePageScript` reports `<link rel=icon>` candidates from the isolated world.
  - `FaviconStore` fetches them with a credential-less ephemeral `URLSession` (bounded size, http(s) only), then decodes and downscales off-main with ImageIO, using an allow-list of types (no SVG).
  - Icons are cached at 32 and 64 px per profile and origin under the storage root (memory only for incognito) and removed with the profile.
  - `TabWebState.favicon` feeds sidebar rows, Favorites, the Command Bar, Peek, Little Arc and Now Playing artwork.
- **Multi-window restore.**
  - Schema v8 `windows` holds Space, frame, selection, sidebar and full screen for every persistent window, front to back. Incognito windows are never saved.
  - `saveWindowSession(closing:)` follows Safari: a window closed while others stay open is dropped, and the last one closed is kept.
  - `restoreWindows` clamps frames to the current screens (`WindowRestore.clamped`) and orders windows so the first record ends up in front, with `orderBack` under tests (lesson #83).
- **Now Playing.**
  - `NowPlayingController` (owned by `AereAppController`, fed by `WebKitTabEngine.onMediaChange`) publishes the most recent non-incognito media tab through a `NowPlayingSink`.
  - The app sink writes `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`. The test host's `RecordingNowPlayingSink` only records (lesson #84).
  - Commands run `window.__aereMedia.*` in the `"aere"` world. Next and previous call the page's Media Session handlers through `navigator.mediaSession.callActionHandler`.
- **Filter lists.** There are three layers, each off the main actor where it matters:
  1. `FilterListManager` (main actor: state, schedule, status) downloads opted-in lists with conditional requests, a 24 MB cap and validation, and keeps `FilterLists/` plus `state.json` under the storage root.
  2. `FilterListConverter` (nonisolated, `Task.detached`) turns ABP into a WebKit-safe subset and plans shards of 50,000 rules or fewer (WebKit's limit is 150,000 per list; lesson #87).
     (2026-12-11, #1761–#1762) A network shard is: rules that may hit any type, `topLevelDocumentAllowance` (top-frame documents and popups ignore them), rules that name documents (`$document`, `$popup`), then the `@@` exceptions; `$generichide` / `$elemhide`-only exceptions keep only their advanced form and never become network exceptions.
  3. `WebContentServices.compileFilterLists` compiles the shards once, shared by every profile and incognito (per-site off is decided per navigation; the per-profile trailer path was unreachable and removed, #1016), through the `ContentBlocker` hash cache, bisects refused shards, and swaps them into the profile's content controllers only when every shard compiled.
- **Private extensions.**
  - Schema v9 adds `extensions.allow_private`, off by default.
  - Incognito web views use one lazily created, non-persistent `WKWebExtensionController`. It holds a second `WKWebExtensionContext` (with `hasAccessToPrivateData`) for each allowed extension and ends with the last incognito window.
  - WebKit itself won't inject content scripts into private web views without that flag (lesson #91).
- **New launch flags:** `--blocklist-urls=` (fixture sources; the XCTest host defaults to none, so tests never reach easylist.to) and `--blocklist-update-interval-seconds=`.

## 13. Real-Site QA + Settings Audit (M10)

Details: `docs/features/qa-coverage.md`. M10 changed no layers. It changed three behaviours worth knowing when touching the shell:
- **Stop is remembered until the policy decision.** `WebKitTab.stopLoading()` records `stopRequestedAt`, and the next main-frame `decidePolicyFor navigationAction` (not a link click or form submission) within 2 s is cancelled. WebKit drops a stop that arrives while a policy decision is pending (lesson #96). New navigations, finish and failure clear it.
- **The address pill owns the page tools' visibility.**
  - The four page tools (Clip to Easel, Boost, Reader, Site Settings) are still siblings laid over the pill by `SidebarView`.
  - `AddressPillView` decides whether they show: when the host fits beside them, or while the pointer is on the pill. It reports this through `onToolsVisibilityChange`, and the sidebar sets their alpha.
  - Hosts are shortened by whole labels from the front (`URLDisplay.shortened`, lessons #95, #97).
- **Reader reads only what the page shows.** The extraction and availability scripts skip non-rendered elements, ARIA navigation, menus and dialogs, and furniture classes (lesson #94).
- **Test layers.**
  - `RealSitesE2ETests` is opt-in (`TEST_RUNNER_AERE_REAL_SITES=1`, read-only, skips on network trouble or bot checks).
  - Every bug it found has a fixture test in `RealSiteRegressionsE2ETests`, so the default suite never needs the network.
  - `ShortcutsAuditE2ETests`, `SettingsAuditE2ETests` and `ControlsAuditE2ETests` drive controls with real key and mouse events, or `performClick` on the real control.

## 14. Space Colour (M11)

Details: `docs/features/space-colour.md`. No new layers.
- **Model.** `SpaceColor` (`Design/SpaceColor.swift`) is a nonisolated value: 1–3 pad stops (hue, saturation), an optional harmony that places stops 1–2 relative to the main one, intensity, grain and a light/auto/dark mode. `Space.color` is optional; nil keeps the preset `SpaceTheme`. It is stored as JSON in `spaces.color` (schema v10). `Workspace.updateSpaceColor` is the single mutation point; `updateSpace(…, clearsColor:)` lets the editor's theme chips replace it.
- **Painting.** `BrowserRootView.spaceColor` is set by `reloadSidebar()`, from the saved colour or the open picker's preview (`BrowserWindowController.spaceColorPreview`).
  - It propagates to the sidebar (which paints the same blend over the root view's bounds) and the bezel (only its ink edge).
  - It sets the colour's appearance on the sidebar, header and bezel. The page card keeps the window's appearance, so web content's `prefers-color-scheme` is untouched.
- **Picker.** `SpaceColorPickerCard` follows the layout of Zen's gradient generator (and Arc's theme picker): a dot pad whose views don't hit-test (the pad owns the mouse), AppKit icon buttons, a wave slider and a grain dial, all AppKit so tests can drive them with real events. It is a normal Scribble card (title, underline, ink outlines, checker shadows): the layout is Zen's, the look is Aere's.
- **Legibility.** Every tint is pulled back toward paper until sidebar text keeps 7 : 1 (`SpaceColor.minimumContrast`), so no pad position can make the sidebar unreadable.
- **Brand exception.** The design system's "no gradients" rule has one exception: the user's own Space colours. Ink, checker shadows and the dot grid stay on top of the window.


## 15. History and Clearing Browsing Data (M12a)

Details: `docs/features/history.md`. No new layers and no schema change.
- **Store.** `AereStore.historyEntries` (newest visit first, optional FTS5 match through the same `ftsQuery` sanitiser as the Command Bar) and three deletes: by URLs, by host (URLs parsed in Swift, host or subdomain, never `LIKE` on raw text) and by `last_visit_at >= since`. All run on the store queue; the `history_ad` trigger keeps `history_fts` in sync.
- **Workspace.** `Workspace.clearBrowsingData` and `forgetSite` are the mutation points: history through the store, website data through two new `TabEngine` requirements (`clearWebsiteData`, `forgetWebsiteData`) that `WebKitTabEngine` runs on the profile's cached `WKWebsiteDataStore` (`removeData(ofTypes:modifiedSince:)`; `dataRecords` → `displayName` match → `removeData(ofTypes:for:)`). Incognito workspaces have no store, so every wrapper is a no-op there.
- **Shell.** `HistoryCard` and `ClearBrowsingDataCard` (`Features/History/`) are centered overlay cards; `BrowserWindowController.showHistory()` / `showClearBrowsingData(returnToHistory:)` own them. ⌘Y is a `BrowserShortcut`; the History menu and two `AppCommand`s reach the same methods. Forget This Site lives in the site settings card and in Settings ▸ Websites & Extensions ▸ All websites.

## 16. Print, Export as PDF, Save Page As, Ask Where to Save (M12b)

Details: `docs/features/printing.md`. No new layers and no schema change.
- **Engine.** `Engine/PageOutput.swift` holds the page work as `WebKitTab` extensions (`makePrintOperation`, `makePDF` (whole-page `createPDF`, then line-aware slices joined with PDFKit), `makeWebArchive`, `pageOutputProblem`) and the two panels as `WebKitTabEngine` extensions: `presentSavePanel` (an `NSSavePanel` sheet, or the `savePanelResponder` test hook) and `runPrint` (window-modal `runModal(for:…)`, or the `printResponder` hook that saves the job as a PDF with no panels). Every request is recorded (`savePanelRequests`, `printRequests`).
- **Downloads.** `DownloadCenter.asksWhereToSave` (read per download from `AereSettings.askWhereToSaveDownloads`) and `savePanelPresenter` (the engine's `presentSavePanel`): the save panel decides the destination; Cancel cancels the `WKDownload` before it writes and drops its row. A file chosen to replace is set aside in a temporary folder until the download finishes and restored if it fails or is cancelled; a folder is never replaced (#123).
- **PDF slicing (QA).** `makePDF` measures the page from all of WebKit's PDF pages (a page over 14 400 pt comes back as several, #121), cuts in real gaps between line boxes (#124), and checks a per-document token in the `"aere"` world after every slice so a navigation stops the export with `.pageChanged` (#122). Test hook `savePanelDeferredResponder` answers a save panel later.
- **Shell.** `BrowserWindowController.printPage()` / `exportPDF()` / `savePageAs()` (`Features/PageTools/PageOutputCommands.swift`) pick the page in front (Peek, else the focused tab), refuse what can't be saved with a `PageNoticeView` (`aere.pageNotice`, at the bottom of the page card, never an alert) and record `lastPageOutput`. ⌘P and ⇧⌘S are `BrowserShortcut`s; File menu items and three `AppCommand`s (`AppCommand.pageCommands`, the only commands an incognito window offers) reach the same methods.

## 17. Passwords (M12c)

Details: `docs/features/passwords.md`. One schema change (v11 `password_exceptions`). No new content world and no new message handler.
- **Storage.** The `PasswordStore` protocol (`Features/Passwords/PasswordStore.swift`; `nonisolated`, async) has two backends:
  - `KeychainPasswordStore` in the app: login keychain (`kSecUseDataProtectionKeychain: false`), service `com.sanskarthapa.Aere-Browser.passwords.<profile>`, account `"<origin> <user>"`, JSON metadata in `kSecAttrGeneric`, on a private serial queue. It refuses to run under the test host, and **no test runs it**.
  - `InMemoryPasswordStore` under XCTest or `--ui-testing`: one per storage id for the life of the process, so `relaunchSession(storageID:)` keeps logins.
  - Passwords never go into SQLite. Only "never save" exceptions do, per profile, deleted by cascade with the profile. `Workspace.deleteProfile` also empties the profile's keychain namespace.
- **Page side.** `PasswordPageScript.source` is spliced into `AerePageScript`, so it runs in the isolated `"aere"` world, main frame only. It reports submitted logins and focused login fields through the one `aere` handler, and exposes `window.__aerePasswords.fill` to native code only. `WebKitTab.didReceivePageMessage` drops anything not from the main frame and takes the origin from `WKFrameInfo.securityOrigin` (`PasswordPolicy.origin`), never from the message. `callInAereWorld(_:arguments:)` passes the login as arguments.
- **Manager.** `PasswordManager` (`@MainActor`, owned by `AereAppController`, reachable as `engine.passwords` / `workspace.passwords`) decides offers and suggestions. It refuses incognito, origins that aren't https / loopback, and exceptions. It keeps a secret-free `events` log for tests, authenticates through LocalAuthentication (or `authenticationResponder` under tests), and copies through `PasswordPasteboard` (concealed type, cleared after 60 s if unchanged; a private named pasteboard under tests).
- **Shell.** The offer and the suggestions are per-tab state (`TabWebState.passwordOffer` / `passwordSuggestions`) that `TabPaneView` shows:
  - The offer is a `TabNoticeView` in banner mode: top of the page card, no scrim, clicks outside it pass through. Being on the tab, it survives the navigation after a submit.
  - The suggestions are a `PasswordSuggestionsLayer` (full-size, takes clicks only on its card). (QA) They appear only for a field the user can see (`onScreen` in the page script) on a page that has keyboard focus (`PasswordManager.pageHasKeyboardFocus`), and pointer clicks in the card's first 0.5 s after it is placed are ignored (`PasswordSuggestionsLayer.clickDelay`, #132–#134).
  - `BrowserWindow.keyDownInterceptor` (↓ / ↑ / Return), `handleEscape` and `noteMouseDown` drive the suggestions before the page sees them.
  - The Passwords card is an `OverlayCardView` opened by `AppCommand.passwords` (Tools ▸ Saved Passwords…) and from Settings ▸ Passwords & Addresses, refused in incognito. A deleted login waits in memory for Undo, never on disk.

## 18. Translate Pages on This Mac (M12d)

Details: `docs/features/translation.md`. No schema change, no new content world, no new message handler; two `AereSettings` keys (`aere.translation.target`, `aere.translation.alwaysTranslate`).
- **Page side.** `TranslationPageScript.source` is spliced into `AerePageScript` after the password script, so it runs in the isolated `"aere"` world, main frame only. `window.__aereTranslate` (`sample`, `begin`, `apply`, `restore`, `active`) is called by native code through `WebKitTab.evaluateInAereWorld(_:arguments:)` (callAsyncJavaScript in the aere world, values as arguments). Ids and originals live in a `Map` / `WeakMap` in that world, so nothing but the text itself is written to the DOM. While translated, a throttled `MutationObserver` posts `translateMore` / `translateLimit` through the one `aere` handler; `WebKitTab.didReceivePageMessage` hands them to the manager.
- **Manager.** `PageTranslationManager` (`@MainActor`, `Features/Translation/PageTranslationManager.swift`) is owned by `WebKitTabEngine.translation` (one for every window, incognito included). It detects the language after each `didFinish` (`<html lang>`, else `NLLanguageRecognizer` in a detached task), keeps one job per tab (session number, queue, counts), sends batches of ≤ 120 strings / 4000 characters to the translator, writes them back, and ends the job on every commit, crash or tear-down (`WebKitTab.documentSerial` guards late answers). State is per tab: `TabWebState.pageLanguage` and `TabWebState.translation` (`PageTranslationState`), never app-wide.
- **Translator seam.** `PageTranslator` (`Features/Translation/PageTranslator.swift`): `AppleTranslator` in the app (Translation framework: `LanguageAvailability`, `TranslationSession(installedSource:target:)`, and a hidden SwiftUI `.translationTask` host for `prepareTranslation()` downloads); `FakePageTranslator` under the XCTest host and `--ui-testing`. `AereAppController.makeEngine` picks one. **No E2E test runs `AppleTranslator`.**
- **Shell.** `SidebarView.translateButton` (page-tools group over the address pill, end slot while offered) follows the selected tab through the page-tools binding (`updateTranslateButton(for:)`). (QA, #144) `AddressPillView.toolsMode` adds a `compact` mode between M10's "all tools" and "none": when the host doesn't fit beside every tool but its registrable-domain form fits beside one slot (`compactInset`), only the glyph stays. `TranslateCard` / `TranslateCardSession` (`Features/Translation/TranslationCard.swift`, `TranslationCommands.swift`) are an anchored `OverlayCardView` bound to the tab with an `ObservationLoop`. `BrowserWindowController.toggleTranslation()` serves `AppCommand.translatePage` (one of `pageCommands`, so incognito has it) and View ▸ Translate Page / Show Original (`TranslationMenuModel`, renamed in place by `syncMenuBarItem()`). Refusals use the M12b `PageNoticeView`.

## 19. Website Notifications (M12e)

Details: `docs/features/notifications.md`. Schema v12 (`site_settings.notifications`, `notifications_at`), one `AereSettings` key (`aere.notifications.allowRequests`), and its own page-world script (the others: the vetted scriptlets, and the console capture in agent tabs).
- **Page side.** `NotificationPageScript` (`Features/Notifications/NotificationPageScript.swift`) is a `WKUserScript` at document start, in every frame, in `WKContentWorld.page`, added by `WebKitTabEngine.addPageScripts(to:for:)` after the aere-world scripts (so a Boost / rebuild keeps it). It defines `window.Notification` only in secure contexts (https, or http on 127.0.0.1 / [::1] / localhost) whose `window.origin` equals `location.origin` (not in documents the site sandboxes, #163); a same-origin iframe gets the top window's object, a cross-origin one gets none. It captures `window.webkit.messageHandlers.aereNotifications` in a closure and sets `window.webkit` to `undefined` for the page. Requests, shows and closes are `postMessage` calls answered through `WKScriptMessageHandlerWithReply`; one long-poll `sync` message per document carries permission changes and the click / close events of that document's origin back (events for another origin wait in the tab's queue, #162; a page back from the back-forward cache listens again, #164).
- **The baked permission.** `Notification.permission` is synchronous, so the shim starts from a value baked into its source (`NotificationBake`: origin + permission). `WebKitTab.prepareNotificationShim` runs in `decidePolicyFor navigationResponse` for the main frame and, when the bake for the response's origin differs from the installed one, rebuilds the tab's user scripts (`WebContentConfigurator.rebuildUserScripts(of:)`) before the document is created. A popup shares its opener's `WKUserContentController`, so it starts with the opener's bake and a rebuild updates the bake of every tab on that controller (#161). Incognito bakes `"*"` / denied once at configuration.
- **Manager.** `NotificationManager` (`Features/Notifications/NotificationManager.swift`, `@MainActor`, owned by `WebKitTabEngine.notifications`, created in `AereAppController.makeEngine`) validates every message (`NotificationPolicy.parse`: strict types, allowed keys, lengths), takes the origin from `WKScriptMessage.frameInfo.securityOrigin` (main frame only), checks the secure context, the user's gesture (`AereWebView.lastUserInputAt`, a real `NSEvent` other than Esc within 5 s, cleared when a new document commits, #160), the permission, rate limits (20 shown per origin per minute, 200 messages per tab per second), and one prompt per tab. It keeps a content-free `events` log for tests.
- **Permission.** `Workspace.setPermissionDecision(_:for: .notifications, …)` (only real answers are remembered; incognito never stores) notifies `NotificationManager.permissionDidChange`, which answers the waiting `sync` of every open document of that origin. Clear Browsing Data with site data, Forget This Site and profile deletion clear answers (`clearNotificationDecisions`, `forgetSite`, `profileWasDeleted`).
- **Delivery seam.** `NotificationSink` (`Features/Notifications/NotificationSink.swift`): `SystemNotificationSink` (UNUserNotificationCenter, its delegate, authorization the first time a site is allowed) in the app; `RecordingNotificationSink` under the XCTest host and `--ui-testing`, where UNUserNotificationCenter is never touched. **No E2E test runs `SystemNotificationSink`.** A click (`onActivate`) goes to `NotificationManager.activate(userInfo:)`: the tab is revealed (`AereAppController.revealTab` → `BrowserWindowController.reveal(itemID:)`) and `click` is queued for the page; if the tab is gone the origin opens in a new tab of that profile.
- **Shell.** The prompt is a `TabNoticeView` (`.notificationPermission` content, `guardsAnswers`: no Return / Esc, no focus, presses in the first 0.5 s ignored). The site settings card has a Notifications row (Allow / Block, Reset) through `SitePermissionsCard.Row.secondaryTitle`. Settings has `aere.settings.notificationRequestsToggle`.


## 20. Address Autofill (M12f)

Details: `docs/features/addresses.md`. The milestone adds schema v13 (the `addresses` table) and one `AereSettings` key (`aere.addresses.offer`). It adds no content world, no message handler and no page-world script. Credit cards are excluded by the owner's decision.
- **Page side.** `AddressPageScript.source` (`Features/Addresses/AddressPageScript.swift`) is spliced into `AerePageScript` before the translation script, so it runs in the isolated `"aere"` world, main frame only.
  - It classifies fields: `autocomplete` tokens first (any `cc-*` marks a card field, never touched), then English name / id / label / placeholder heuristics. It groups them by form, `section-*` and shipping / billing.
  - It posts `addressFieldFocused` / `addressFieldMoved` / `addressFieldBlur` / `addressFieldKey` and `addressSubmitted` through the one `aere` handler.
  - `window.__aereAddresses.fill(values, origin)` exists only in the aere world. Native code calls it through `WebKitTab.callInAereWorld` with the values as arguments, and only after the user chose an address.
  - The visibility rules (≥ 4 px, opaque, unclipped, on screen / on the page) are the M12c ones.
- **Tab.** `WebKitTab.didReceivePageMessage` validates every address message:
  - known field kinds only, ≤ 40 fields;
  - every value goes through `AddressPolicy.cleanLine` / `cleanStreet`;
  - the origin comes from `WKScriptMessage.frameInfo`, main frame only.
  - It hands the message to `engine.addresses`. State is per tab: `TabWebState.addressOffer` (the save / update banner, which survives the post-submit navigation) and `TabWebState.addressSuggestions` (the open card, cleared on commit, blur, lost focus and close).
- **Manager.** `AddressManager` (`Features/Addresses/AddressManager.swift`, `@MainActor`) is owned by `AereAppController.addresses`, created in `makeWorkspace` from `WorkspaceSnapshot.addresses`, and referenced weakly by `WebKitTabEngine.addresses` and `Workspace.addresses`.
  - It mirrors each profile's addresses in memory and writes through `AereStore.upsertAddress` / `deleteAddress` on the store queue.
  - It decides offers (build → match by name + first street line → merge), suggestions (setting on, not incognito, same origin as the tab, `PasswordManager.pageHasKeyboardFocus`) and fills.
  - `events` records outcomes only, never values.
- **Shell.** `TabPaneView` (`WebViewHostContainerView.swift`) shows the address banner (`TabNoticeView`, `aere.addressSavePrompt`) and the `AddressSuggestionsLayer` (`aere.addressSuggestions`, the M12c 0.5 s early-click guard). Password UI wins when both claim the tab.
  - `BrowserWindowController` routes keys to the address card through `keyDownInterceptor`, dismisses it on outside clicks and Esc, and opens `AddressesCard` (`aere.addressesCard`, an `OverlayCardView` with a list and an editor) for `AppCommand.addresses` (Tools ▸ Addresses…).
  - Incognito windows refuse the card (`refusedAddressRequests`).
  - Settings has `aere.settings.addressesToggle`.
- **Lifetime.** Clear Browsing Data and Forget This Site leave addresses alone. `Workspace.deleteProfile` calls `AddressManager.profileWasDeleted`, and the rows go by `ON DELETE CASCADE`.

---

## 21. Build Identities (Dev / Release) and Parallel Test Slots

Details: `docs/features/build-flavors-and-parallel-testing.md`.

- **Build settings.**
  - Project-level `AERE_FLAVOR` is `dev` for Debug and `release` for Release. Lookup settings `AERE_BUNDLE_ID_<flavor>`, `AERE_APP_NAME_<flavor>` and `AERE_APP_ICON_<flavor>` hang off it, plus `AERE_BUNDLE_SUFFIX` (empty, or `.slotN`).
  - The app target sets `PRODUCT_BUNDLE_IDENTIFIER`, `PRODUCT_NAME` (so the file, executable and `CFBundleName` follow), `INFOPLIST_KEY_CFBundleDisplayName` and `ASSETCATALOG_COMPILER_APPICON_NAME` from them. `PRODUCT_MODULE_NAME` is pinned to `Aere_Browser`.
  - The E2E target's `TEST_HOST` uses `$(AERE_APP_NAME)`, and its bundle id gets the same suffix.
  - `Info.plist` carries `AereBuildFlavor` and `AereBundleSuffix` for the app to read.
- **Runtime.** `AereBuildIdentity.current` (`Aere Browser/AereBuildIdentity.swift`, `nonisolated`, from `Bundle.main`) is the only place code asks which app it is. It names everything the bundle id doesn't already separate:

| Storage key | Release (unchanged) | Dev |
|---|---|---|
| Application Support folder (`AereLaunchOptions.isolatedStorageRoot` outside tests): database, `Extensions/`, `ContentRules/`, `Favicons/` | `Aere Browser` | `Aere Browser Dev` (`Aere Browser Dev slotN` for a slot) |
| Keychain service prefix (`KeychainPasswordStore.servicePrefix`) | `com.sanskarthapa.Aere-Browser.passwords.` | `com.sanskarthapa.Aere-Browser.dev.passwords.` |
| Keychain item description | `Aere Browser password` | `Aere Browser Dev password` |
| Test defaults suite / test pasteboards | — | `<bundle id>.uitest.<id>`, `<bundle id>.test-passwords.<id>`, `<bundle id>.test.<uuid>` |

  Separated by the bundle id alone: UserDefaults, `~/Library/WebKit/<bundle id>/` (data stores and WebKit's default rule lists), caches, saved window state, notification permission, TCC grants and Now Playing. Left shared on purpose: `os.Logger` subsystems (logs only), the sidebar drag type (it carries a UUID the other app can't resolve), `~/Downloads`, and the http/https URL types (macOS keeps one default browser).
- **Visible marks.** The `AppIconDev` icon set (a "DEV" sash, drawn by `tools/make-aere-browser-icon.swift`). "Aere Browser Dev" in the menu bar, About panel and Finder. `aere.settings.buildLabel` in Settings. Default-browser buttons that name "Aere Browser Dev".
- **Parallel test slots.** `tools/e2e.sh --slot N` builds with `AERE_BUNDLE_SUFFIX=.slotN` into `/tmp/aere-dd-slotN`. Each slot therefore has its own WebKit folder, defaults domain and ledger. Snapshots go to `/tmp/aere-e2e-snapshots-slotN/` (`E2EPaths`).
- **Ledger.** `TestDataStoreLedger` (`Engine/WebKitTabEngine.swift`) replaces the shared `/tmp/aere-test-datastores.txt` with `/tmp/aere-test-datastores-<bundle id>.txt`.
  - Each line is `<UUID> <pid>`, and every read-modify-write holds an exclusive `flock`.
  - `staleIDs(excluding:)` skips stores whose host process is still running. `compact()` runs at the start and end of every test class.
- **Scripts.** `tools/e2e.sh` (always `-only-testing:"Aere BrowserE2ETests…"`, per-slot lock, xcresult summary, data stores left). `tools/install-dev.sh` (Release configuration with `AERE_FLAVOR=dev`, copied to `~/Applications` or `--dest`, never launched). `tools/make-aere-browser-dmg.sh` (forces `AERE_FLAVOR=release` and checks the bundle id before packaging).

---

## 22. Sidebar and Layout (M13a)

Details: `docs/features/m13a-sidebar-and-layout.md`. No schema change and no new shortcuts. Every action is an `AppCommand` in `windowCommands` and a View-menu item (`SidebarLayoutCommands`, `LayoutMenuModel`).

- **Pinned home URL.** `SidebarItem.url` is the home. `PinnedHome.isAway(current:initial:home:)` compares normalized URLs against both `TabWebState.url` and `TabWebState.currentItemInitialURL` (the back/forward item's `initialURL`, synced in `WebKitTab.syncState`), so a server redirect from home still reads as home. `TabRowView` binds both in its `ObservationLoop` and shows `PinnedHomeButton` (`aere.tabHomeButton.<id>`). The row, not the button, wins `hitTest`, so a press on the icon can still start a drag. "Set Pinned URL to This Page" reads `Workspace.pageOnScreenURL` (`TabWebState.currentItemURL`), never `WKWebView.url`, which is already the requested URL during a provisional load.
- **Mute.** `Engine/PageAudio.swift` wraps two private WKWebView APIs, each found with `responds(to:)` / `class_getInstanceMethod` and called through its IMP: `_setPageMuted:` (changes only the audio bit of `_WKMediaMutedState`) and the KVO-observable `_isPlayingAudio`. The page can neither see nor undo the mute. `TabWebState.isAudioMuted` is re-applied in `installWebView` (after hibernation or a crash), and is not saved. Without the private API, `window.__aereMedia.setMuted` in the "aere" world is the fallback.
- **Compact mode** (removed in section 26; the floating sidebar lives on for the collapsed sidebar). `BrowserRootView.setCompactMode` hides the sidebar and header and makes the sidebar a floating card (`isFloating`, `CompactSidebarShadowView`). Its z-order is shadow < sidebar < header, all above the page and the find bar. `CompactModeController` reveals on a 10 pt edge strip and hides 0.35 s after the pointer leaves. It holds for presses, drags and sidebar-anchored cards, and never reveals under an overlay. Pointer moves arrive through `BrowserWindow.pointerEventInterceptor` (the first line of `sendEvent`). The real app also installs a root tracking area, which is never installed under the test host.
- **Sidebar on the right.** `BrowserRootView.mirrored(_:)` flips the sidebar, header (with the traffic lights) and collapsed strip. Overlay cards anchored in the right half line up with their control's right edge. The bezel and the checker shadows do not mirror.
- **Space swipe.** `SpaceSwipeTracker` sees every scroll-wheel event first, through the same interceptor. It only takes phased gestures that begin over the visible sidebar, with no overlay or Command Bar. The direction is decided once (1.5× horizontal over the first 6 pt) and the finger direction comes from `isDirectionInvertedFromDevice`. A new `.began` while tracking resets a gesture whose end never came. A Space switch from anywhere else cancels tracking.

## 23. Copy URL, Custom Shortcuts, Site Search, Auto Picture in Picture (M13b)

Details: `docs/features/m13b-shortcuts-search-pip.md`. No schema change. The keys `aere.shortcuts.custom`, `aere.siteSearch.engines` and `aere.media.autoPictureInPicture` live in the launch's defaults suite, and only overrides are stored.

- **Settings pages.** `AereSettingsTabsView` (`Features/Settings/AereSettingsTabs.swift`) hosts any `AereSettingsPage`: the plain sections (`AereSettingsPaneView`), Shortcuts, All Websites, On-Device AI and AI Agents. See [settings-tabs.md](features/settings-tabs.md).
- **Copy URL.** `BrowserShortcut.copyURL` (⇧⌘C) is intercepted in `BrowserWindow.performKeyEquivalent`. It is also on Edit ▸ Copy URL and the Command Bar. `BrowserWindowController.urlToCopy` takes the Peek's page, else the focused tab's. Little Arc copies its own page. `URLCopier.shareable` strips credentials. Under tests `URLCopier` writes to a private named pasteboard that is released at teardown.
- **Shortcut model.**
  - `KeyCombo` normalizes key events, which makes three things compare equal:
    - real presses and synthetic test events;
    - stored strings (`"<modifier bits>:<key>"`);
    - menu key equivalents.
  - `ShortcutBindings` (owned by `AereSettings.shortcuts`) replaced the static match table:
    - `BrowserShortcut.match` asks it, and only ⌘ or ⌃ combos match.
    - It refuses reserved macOS, Edit-menu and text-editing keys.
    - A conflict needs an explicit swap.
    - Stored values are re-validated entry by entry in `BrowserShortcut.all` order.
  - `ShortcutMenuModel` (`@Observable`) drives every SwiftUI `.keyboardShortcut`, and writes the live `NSMenuItem` key equivalents itself.
  - `BrowserWindow.sendEvent` catches a bound ⌃ key before WebKit can use it for focus navigation.
- **Site search.** `SiteSearchSettings` validates and stores engines.
  - Limits: at most 64 engines; templates must be http(s) and contain `%s` outside the host and credentials.
  - `url(for:)` percent-encodes everything except unreserved characters.
  - `CommandBarController` adds a "Press Tab" row for an exact keyword match. Tab enters the chip mode (`aere.commandBarSiteChip`), and ⌫ on an empty field leaves it.
- **Auto PiP.** `BrowserWindowController.refreshSelection` hands the displayed items to `AutoPictureInPicture.update`.
  - **Pop out:** a tab that leaves the displayed set while playing an unmuted video gets `window.__aereMedia.enterPiP()` ("aere" world).
  - **Close back:** when the tab is shown again, `closeAllMediaPresentations` closes it. The close is re-sent while PiP is still animating in.
  - **Under the XCTest host:**
    - the setting defaults off;
    - `recordsInsteadOfPresenting` turns the request into a dry run, `enterPiP(true)`, which picks the video and answers without opening a window;
    - `TEST_RUNNER_AERE_REAL_PIP=1` (as `AERE_REAL_PIP=1`) opts back into real PiP.

## 24. Performance and Code Size (M17)

Details and every number: `docs/features/m17-performance.md`. No schema change, no new user-facing feature.

- **Benchmark harness (`tools/bench/`).** Not part of the app or the E2E suite.
  - `bench_server.py` serves a generated page set on `127.0.0.1`; pages report through `sendBeacon`.
  - `bench.py` drives Aere (an isolated `.bench` Release copy, wiped before each run), Safari, Chrome and Zen (throwaway profiles) through `open` or each browser's command line.
  - `procstat.c` sums a browser's processes. WebKit's XPC services have parent pid 1, so a process counts when its *responsible* pid (`responsibility_get_pid_responsible_for_pid`) is the browser.
  - `summarize.py` turns the runs into median tables.
- **Injected scripts.**
  - Password and address detection share one prelude at the top of the `"aere"` script: visibility, viewport, focused-field tracking with sequence numbers, and submit watching. Each part still registers its own listeners at its old place, so the listener order is unchanged.
  - `AerePageScript.compact` strips indentation, blank lines and whole-line `//` comments once per launch, from both the `"aere"` script and the page-world notification shim. The aere script went from 54 KB to 39 KB and the shim from 10.6 KB to 8.2 KB.
- **One suggestion card.** `SuggestionsLayer`, `SuggestionsCard` and `SuggestionRowView` (`BrowserShell/SuggestionsLayer.swift`) are generic over a kind per feature: identifiers, sizes, and when the 0.5 s click guard re-arms. The old password and address names remain as typealiases.
- **Background tabs.**
  - A tab that isn't selected is not in any window, so WebKit treats it as a hidden page: no rendering, and DOM timers aligned to 1 s.
  - One exception: the page left last stays in its window for up to a minute, in a hidden view (`WebViewHostContainerView.keepReady`), so going back to it doesn't wait for WebKit. It is a hidden page to WebKit too. Ask `WKWebView.shownWindow`, not `window`, whether a page is on screen or free to be shown elsewhere.
  - `WebKitTabEngine.enableHiddenPageTimerBackoff` turns on the private `_hiddenPageDOMTimerThrottlingAutoIncreases` (Safari does too), so that alignment keeps growing while the tab stays hidden. It is guarded with `responds(to:)`.
- **Launch.**
  - `WebKitTabEngine.prewarmWebProcess()` runs in `applicationWillFinishLaunching` for real launches only. It starts a web process in a pool that only the first web view takes, because sharing one pool across all tabs changed process reuse after crashes (#263).
  - `BrowserWindowController(…, wakesSelection: false)` and `restoreWindows(_:wakesSelections:)` keep a launch from a link from loading the old selection before the link. Restored selections wake 0.5 s later (`deferredRestoreWakeDelay`).
  - Most of the remaining launch time is before Aere's code runs (dyld, AppKit, SwiftUI scene setup).
- **Release binary.** Dead-code stripping and symbol stripping are on for Release only, and the dSYM is still produced.
- **Pass 2: 120 Hz.** `WebKitTabEngine.setMatchesDisplayRefreshRate` turns off WebKit's internal feature `PreferPageRenderingUpdatesNear60FPSEnabled` for each new web view (looked up in `WKPreferences._features`, guarded). Pages then follow the window's display (120 Hz on ProMotion). WebKit reads the flag when a page's display link is set up, so a change reaches an open tab when it is next put in a window. Setting key `aere.rendering.matchDisplayRefreshRate` (default on).
- **Pass 2: memory pressure.** `MemoryPressureUnloader` listens to a `MemoryPressureSource` (`SystemMemoryPressureSource` = `DispatchSource.makeMemoryPressureSource` + `kern.memorystatus_vm_pressure_level`; `SimulatedMemoryPressureSource` under tests) and asks each open Workspace for `memoryPressureCandidates()` (hibernation's rules plus shown/split/Peek/Little Arc, save banners, PiP), unloading the least recently used through `unloadForMemoryPressure` (the hibernation path).
- **Pass 2: edge strips.** `EdgeStripsView` draws the bezel and the page card's checker shadow and outline as thin strips along each edge, and card faces as layer colours, instead of window-sized backing bitmaps.

## 25. Finishing Built Features (M15)

Details: `docs/features/m15a-split-dnd-colour-littlearc.md` and `docs/features/m15b-extensions-easels-atc.md`.

- Schema v14 `split_groups.layout` (`horizontal` / `vertical` / `grid`) + `grid_fractions`; v15 `easels.undo` (skipped if the column exists, #336). Bad stored values fall back (#310, #311).
- Split View: side by side, stacked, 2×2 grid (a 3rd pane spans the bottom row); `aere.splitDivider.column|row`; a sidebar tab dropped on the page card (`aere.splitDropZone`) becomes a pane at that edge, or, dropped on a pane's middle (half its width and height, value `pane:N:replace`), takes that pane's place (also at 4 panes; the replaced tab stays open in the sidebar; selection moves before the workspace notifies, #370); web views are reparented, never reloaded. The 2×2 grid stays (owner's decision, 2026-12-04).
- Drag between windows: same profile moves the live web view; another profile reopens the URL and shows `aere.profileReloadNotice` (as Little Arc's cross-profile promotion); incognito tabs carry no drag payload (#313); other apps get URL + title with credentials stripped.
- Space colour: eyedropper (`NSColorSampler`, hook under tests), hex field (ASCII hex only, #315), `SpaceColorTransition` crossfade; NaN components read as 0 (#314).
- Extensions: tab/window events per controller (a closing window lists no tabs, #351); site-access card `aere.extensionSiteAccessCard` (0.5 s press guard, queue of 8, 30 s cooldown, per-site answers; incognito answers never saved, #344–#345, #350); toolbar icons/badges (sanitized, wraps); `CRXVerifier` requires a developer-key proof (Google's publisher proof checked when present, not required); Web Store install by address (no cookies, ≤ 64 MB streamed, https redirects only; loopback only when the first address was loopback, #346). Never contact the real store in tests.
- Easels: rename (`aere.menu.renameEasel`), resize handles, undo saved with the Easel (50 steps / 512 KB), clip pictures as files (`EaselImageStore`, moved out of old documents at open, pruned when unreferenced and not reachable by undo), pressure ink; other windows' canvases follow each save (#349).
- ATC: optional routing of links clicked inside Aere (`aere.atcInAppLinksToggle`, meta `atc_route_in_app_links`, off by default): new-tab links to another site only; never script `window.open`, same-site links or incognito.
- `ContentBlocker` stops compiling after `WebContentServices.shutDown()` (#348).
- Follow-ups (#360–#364): private Little Arc from incognito windows; damaged Easel bytes kept and copied before the first edit; ATC leaves `rel="opener"` links alone; a "Resend the form?" tab prompt (`TabPrompt` kind, `aere.formResubmitPrompt`) before any user-started form resubmission.

## 26. UI Fixes From the Owner's Report (2026-12-04)

Details: `docs/features/ui-fixes-page-fit.md`, `docs/features/ui-fixes-sidebar-layout.md`, `docs/features/ui-fixes-easels-sidebar.md` and the box section of `docs/features/logo-and-design-system.md`.

- **Page fit (#380).** The real app collapses the sidebar with `layoutSubtreeIfNeeded()` inside an `NSAnimationContext` with `allowsImplicitAnimation`. `WebViewHostContainerView` set its inner frames there, so the page pane (and the `WKWebView`, the split view and the Easel canvas) stayed one layout behind: a blank strip when collapsed, a page wider than its card when expanded. `layoutCard()` now sets every inner frame in a group with implicit animation off, from both `layout()` and `setFrameSize`. The card itself still slides. `PageFitSmokeE2ETests` checks web view frame = card rect and `innerWidth` = web view width after an animated collapse, resizes, compact mode, Split View and an Easel.
- **Collapsed sidebar as in Arc.** The page card fills the window inside `BrowserRootView.outerEdge` (8 pt, Zen's `zen.theme.content-element-separation`) with no header strip; traffic lights, toggle and navigation float in with the sidebar from the window edge (`FloatingSidebarController` in `FloatingSidebar.swift`, formerly compact mode's controller). `WindowEdgeDrag` makes that edge a window-drag area (`performDrag`; double click follows `AppleActionOnDoubleClick`). Compact mode itself was removed (owner's decision, 2026-12-04); a stored compact setting opens windows collapsed once. `layout()` computes `sidebarFrame` / `containerFrame` as locals and never reads them back (#430: inside the animated collapse the views still report the old frames).
- **Resizable sidebar (Zen's rules).** `Features/Sidebar/SidebarResize.swift`: `aere.sidebarResizeHandle` on the inner edge, 196–500 pt, folds away below 60 pt (and comes back in the same drag), double click or View ▸ Reset Sidebar Width resets to 252 pt (`SidebarView.defaultWidth`), saved in `aere.layout.sidebarWidth` and applied to every window; the window keeps the page ≥ 300 pt without overwriting the saved width.
- **Easels in the sidebar.** New Easels go to the top of Today (button `aere.newEaselButton` on the Today header, hidden by Settings `aere.sidebar.showEaselButton`). Easel rows have the site × (`aere.easelCloseButton.<id>`), middle click and ⌘W: in Pinned it frees the canvas and keeps the item; in Today it archives the Easel (schema v16 `archived_tabs.kind = 'easel'`; the document stays in `easels`) and Restore brings back the drawing. Clearing the archive deletes archived Easels' documents and pictures.
- **Box outlines.** `ScribblePen.roughRoundedRect` outlines always close and stay ≤ 1.1 pt outside their rect (the old closing drift went 2–4 pt out on the left and was clipped by the 1 pt inset every caller uses). Per-seed variants: pen start anywhere, direction, overlap 4–12 %, tail in/out, corner radii ×0.82–1.18, side bows, a faint second pass on ~35 % of larger boxes. Paths are cached per (seed, size, radius, wobble).
- **Real-site rendering tests.** `RealSiteRenderingE2ETests` (opt-in, `tools/e2e.sh --real-sites`) loads GitHub, alone and in split view with a second site (12 sites before 2026-12-15), and checks fit (web view = card, `innerWidth` = view, no overflow) after animated collapse/expand, resizes, sidebar resize, Split View and a Space switch, plus pixels, fonts, images, scrolling and `prefers-color-scheme`; `M10-RENDER` lines. The default suite stays offline.
- **Space bezel ring (#422).** `SpaceBezelView` draws its ring only through `EdgeStripsView` strips and has no `draw(_:)`; AppKit reads `needsDisplay` back as false on such a view, so the old `didSet { if needsDisplay { strips.redraw() } }` never fired and the ring kept the Space shown at the last resize (the owner's "outer edge shows the other Space"). `repaint()` redraws the strips directly from every look change and appearance change. Any view that delegates drawing to subviews must invalidate them explicitly.
- **Start page (#420).** The start page's `NSHostingView` sets `safeAreaRegions = []`: in the full-size-content window with a hidden title bar it reported a top safe area and SwiftUI left a pale strip above the paper.
- **Media commands (#432).** `window.__aereMedia.play/pause/toggle` call `navigator.mediaSession.callActionHandler` first (as a hardware media key), then pause any element still playing; players such as YouTube's resume a video paused behind their back.

## 27. Versions and Auto-Update (2026-12-04)

Details and the owner's release steps: `docs/features/updates-and-releases.md`; lessons #450–#452.

- **Version numbers.** `VERSION` (repo root) is the marketing version; the build number is `git rev-list --count HEAD` (plus 576 when the history starts at the squashed public root commit, so public builds continue past build 575), so it only rises while releases are cut from `main`. `tools/make-aere-browser-dmg.sh` passes them as `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`, checks the built Info.plist, refuses uncommitted tracked changes (so a build number maps to one commit) and names the output `dist/Aere-Browser-<version>-<build>.dmg`. Dev and Debug builds keep the project defaults.
- **Sparkle 2.** A Swift package dependency (2.10.1, `Package.resolved` tracked) linked to the app target only; Xcode embeds and signs `Sparkle.framework` with Hardened Runtime. The app isn't sandboxed, so Sparkle's XPC installer services are not used. `Features/Updates/AereUpdater.swift` decides in the pure `status(identity:isTesting:info:)`: Release flavor, not under tests, https `SUFeedURL` and non-empty `SUPublicEDKey` → it creates one `SPUUpdater` whose user driver is `AereUpdateDriver` (2026-12-10, #1411: Sparkle's calls become `AereUpdateCenter` phases, drawn by the sidebar's `UpdateCardView`; before that an `SPUStandardUpdaterController` with Sparkle's windows); anything else → no Sparkle object at all. The Dev app therefore can never replace itself with a Release build, and tests never touch the network.
- **Feed.** `SUFeedURL` points at `appcast.xml` on the public repository's `main` (raw.githubusercontent.com), not the latest release (GitHub's "latest" skips pre-releases, #1409); each item's enclosure is that release's `.dmg`. Sparkle checks at launch and once a day, verifies each download's EdDSA signature against `SUPublicEDKey` (the owner's key since 2026-12-10), and with `SUAutomaticallyUpdate` downloads in the background and installs when the app quits. `tools/update-appcast.sh` signs the dmg and writes the item.
- **UI.** "Check for Updates…" after About in the app menu and `AppCommand.checkForUpdates`; Settings ▸ General "Check for updates automatically" bound to Sparkle's `automaticallyChecksForUpdates`, "Download and install updates automatically" bound to `automaticallyDownloadsUpdates`, and a version label. While inert both are disabled and say why.

## 28. Smoothness Round (2026-12-05)

Owner's report: the sidebar collapse flashed the page and wasn't smooth; the two-finger Space swipe was inconsistent, needed a long swipe and had no blend; state changes snapped across the app; Settings needed tabs of related settings. Details: `docs/features/smooth-sidebar-collapse.md`, `docs/features/interactive-space-swipe.md`, `docs/features/state-blending-transitions.md`, `docs/features/settings-tabs.md`, `docs/features/smoothness-demo-video.md`; lessons #459–#499.

- **Motion layer.** UI transitions run on the render server (Core Animation, `NSAnimationContext`) or a `CADisplayLink` at the display's rate; the 30 fps cap stays only for hand-drawn Scribble ticks. Three gates decide whether something animates, each with test hooks: `BrowserRootView` (sidebar collapse), `SpaceSlideController` (Space swipe / switch) and `Design/AereMotion.swift` (everything else). They were deliberately not merged (each has its own tests and override); all three say: Reduce Motion → instant or ≤ 0.1 s fade, window hidden / miniaturized / occluded or XCTest host without an override → instant. Every transition sets its end state on the model first and can be landed at once (`finishTransition`, `finishNow`, `finishAll`), which is what interruptions and window close do.
- **Sidebar collapse.** Cause (#460): the old implicit-animation layout animated the card while `layoutCard()` (#380) put the web view at its final width on the first frame, so WebKit re-laid the page out and the new area showed blank/stale tiles. Round 1 had `setSidebarCollapsed` snapshot each shown web view (`captureCovers`, ~40 ms), lay the pictures as stretched cover layers and resize each web view once to its final size pinned on the card's stationary edge (replaced in round 2, below); it interpolates the card and sidebar frames from a 0–1 fraction in `layout()` (ease-out cubic, 0.26 s, display link + safety timer), and fades the covers 0.12 s after landing. The card's edge strips stretch instead of redrawing per frame (`EdgeStripsView.isFrozen`; per-step cost 0.16 ms in Debug). Floating sidebar reveal / hide stays an `NSAnimationContext` slide (0.18 s) with the same gate.
- **Space swipe.** The tracker's direction rule (6 pt at 1.5×) handed most diagonal starts to the list, commit was 30 % of a width up to 500 pt, line deltas weren't scaled and release snapped. Now 8 pt at 1.15×, commit 28 % capped at 90 pt, flick 10 % in 0.12 s, ×10 line deltas, release velocity kept. `SpaceSlideController` drives one progress value: real sidebar contents offset 1:1, a preview `SidebarView` of the target Space (visible rows only, ~10 ms to build, ids prefixed and hidden from accessibility) beside them, and the target's look as pre-drawn overlays whose opacity is the progress; release settles on a display link and switches when it lands (no reload). Dot clicks and Command Bar "Switch to Space" use the same slide.
- **State blends.** Tab switch: the outgoing live web view sits in a hidden, click-through ghost under the incoming pane while the pane's layer fades 0 → 1 (0.16 s); an unpainted incoming page waits ≤ 0.15 s; the blend lands if the ghost's web view leaves (closed, hibernated, re-hosted). Overlay cards, Peek, Command Bar and find bar fade + scale; a dismissed card is gone for clicks, focus, lookups and VoiceOver at once, its ghost only draws. Sidebar rows slide from their presentation offsets with model frames final throughout. `TestDriver.findView` / `findWebView` skip accessibility-hidden subtrees. Tab switch costs ~7–8 ms with the blend vs 4–6 ms instant (Debug, 12 tabs); no per-frame main-thread work during the fade.
- **Settings.** (Redesigned 2026-12-21, [settings-tabs.md](features/settings-tabs.md).) Twelve sections in a sidebar, one window size for all of them, search over single settings, and on top of a page a small moving picture of what the row pointed at does (`Features/Settings/Pictures/`: Core Animation, taken off while nobody can see it, still under Reduce Motion). The plain sections are `AereSettingsPaneView(frame:group:)`; `.all` puts them on one page, for tests. The window is AppKit-owned (`AereSettingsWindowController`), because the SwiftUI `Settings` scene sized its window from the content (#497). `select(_:animated:)` crossfades pages; a replaced switch's late completion is ignored (#498).
- **Demo video.** `SmoothnessDemoVideoE2ETests` (opt-in) records every transition at real speed and 4× slower into `dist/smoothness-demo.mp4` by holding each clock and composing frames in process (layer tree with presentation values, web views as snapshots); it is an illustration, not render-server output.

- **Round 2 (same day): faster motion.** Owner: some animations felt slow. Every UI transition length and curve is now a token in `AereMotion.Timing` / `AereMotion.Curve` (`Design/AereMotion.swift`; cap 0.25 s, `Timing.all` lists them for tests); the three gates above read them, the old per-site names stay as aliases. Lengths dropped by roughly a third (collapse 0.26 → 0.19 s, Space slide 0.26 → 0.18, settle 0.20–0.35 → 0.12–0.25, tab crossfade 0.16 → 0.10, cards 0.18 / 0.12 → 0.14 / 0.10, Command Bar 0.16 / 0.10 → 0.12 / 0.08, Settings tab 0.25 → 0.18, colour fade 0.4 → 0.2) and moves use a fast-start curve, leaving fades a short `exit` curve. Input never waits: any shortcut (`BrowserWindowController.perform`) or mouse-down lands a settling Space slide first (#510). Table and reasons: `docs/features/faster-motion.md`.
- **Round 2: the page edge follows the card.** Owner: on collapse the page's left part popped into place; Safari extends the page continuously. Research (WebKit source): macOS "live resize" in WebKit only touches scrollbars; a frame change reaches the web process through one async `UpdateGeometry` at a time; layers are never stretched, unpainted area shows the view's private `_backgroundColor` (public `underPageBackgroundColor` does not fill it on macOS); public macOS 26 `obscuredContentInsets` relayouts the page like a width change and is sent fenced; WebKit bug 314770 confirms Safari expresses its sidebar as a left obscured inset (whether it animates it per frame is not public). Measured prototypes (0.19 s move, Debug, 120 Hz): old covers (stretch + fade, 36–61 ms wait), wide web view (reflow jump at frame 1), live resize (10–16 page widths per move, page 10–21 ms behind the card on average), `obscuredContentInsets` with the private `immediate:` (no better, 4 widths and rAF gaps to 88 ms on a heavy page). Chosen: live resize. `WebViewHostContainerView.layoutCard` always gives the panes the card's content frame (full card and Split View), `setSidebarCollapsed` starts the display link in the key press's turn, and each shown web view's `_backgroundColor` is its page colour during the move (`WKWebView.beginBackdrop` / `endBackdrop`, guarded with `responds(to:)`, restored after the next presentation update or 0.5 s). Covers, pinning and the picture wait were removed. Cost: tick body ~0.4 ms; on a heavy page some run-loop turns take 38–72 ms while WebKit's layer trees are applied (p90). Details: `docs/features/page-edge-collapse.md`, lessons #500–#509.

## 29. M14 Arc Extras, Easel Canvas and Importers (2026-12-05)

Owner's requests plus M14, built as six streams (each: build → review → adversarial QA), merged as a linear chain; details in `docs/features/importers-real-data.md`, `easel-canvas.md`, `m14-notes.md`, `m14-live-folders.md`, `m14-capture.md`, `library-drawer-2026-12-14.md`, lessons #520–#611.

- **Schema.** v17 Notes: `sidebar_items` rebuilt (new table, copy, drop, rename) so `kind` may be `note`, plus `notes` (integer `seq` key, JSON runs body, plain text) and `notes_fts` kept by triggers. `AereStore.migrate` now turns `PRAGMA foreign_keys` off around all pending migrations (a rebuild must not cascade into `windows` and others) and back on after. v18 Live Folders: `live_folders` and `live_folder_items`, both cascading from `sidebar_items`. Both use IF NOT EXISTS for objects they create, because the downgrade tests set `user_version` back without dropping tables (#560, #566). A later rename-old-first rebuild of `sidebar_items` would retarget these foreign keys to the old name: rebuild with new-table-then-rename.
- **Selected item kinds.** The page card shows a web page, an Easel (`EaselCanvasView`) or a Note (`NoteEditorView`). `BrowserWindowController.hasNoPageSelected` (an Easel or Note selected, no Peek) is the one switch for page-only actions: `BrowserShortcut.actsOnSelectedPage` keys are swallowed and counted, `AppCommand.selectedPageCommands` aren't offered, `PageMenuModel.pageActionsEnabled` disables the menu items. Zoom keys go to the Easel canvas instead.
- **Closed items.** `ClosedItemsStack` (per window, memory only, 50) replaces `recentlyClosedURLs` as the source of ⇧⌘T; `recentlyClosedURLs` is now computed from it (tabs only). Each case says how it comes back: a tab reopens its address, archived Easels / Notes restore through the archive, pinned ones are reselected. Reopening is asynchronous and ordered (a chain of tasks); a stale entry returns false and the next one is tried. Each entry has its profile and the time it was closed; Clear Browsing Data with the history takes the pages of that profile and range out of every window's stack (`WindowTabs.clearClosedPages`), and `ClearedLog` stops a reopen or an Undo that was under way.
- **Easel canvas.** The board is a virtual viewport over a document extent: model coordinates never change when the canvas grows left/up; the origin shift is a view offset. Card views exist only near the visible rect (recycled pool), commits and undo diff old vs new documents by id, ink strokes keep cached paths and bounds and are culled per dirty rect; below 30 % notes and clips are boxes drawn by the board. The view state (`EaselDocument.view`) is content-free in the undo history.
- **Network and parsing (Live Folders).** Same shape as the Web Store installer and filter lists: one ephemeral session per fetch, a streamed decoded-bytes cap, https-only redirects unless the first URL was loopback, cancellation through `withTaskCancellationHandler`. XMLParser never resolves entities; a document declaring any entity is refused before parsing (byte check in UTF-8 and UTF-16).
- **Capture.** `Engine/PageCapture.swift` snapshots a rect with `takeSnapshot` or renders the whole page with `createPDF` slices (each clipped to its own media box, #581) into one bitmap ≤ 16,384 px per side. Pictures go to the pasteboard, a save panel, an Easel (`EaselImageStore`) and `CaptureStore` (`Captures/<profile>/`, private file modes, capped, removed with the profile, never in incognito).
- **Library.** A read-mostly card over existing models (DownloadCenter, Workspace Easels / Notes / Spaces / archive, CaptureStore). It rebuilds its live lists when the workspace announces changes and decides live-vs-archived at press time; deletes go through `ItemDeletions` (final after the Undo) and the existing Workspace and store paths.
- **Importers.** `BrowserImporter.load` wraps each family's loader and re-throws permission errors with the right browser; detection and icons use `BrowserKind.bundleIdentifiers` (all channels) through an injectable app locator (`--import-installed-apps` in tests). The real-data check is test code only and never part of the default suite.

## 30. Round 2 of the Owner's Report: Swipe, Instant Switch, Outline Corners, Profiles (2026-12-05)

Owner's report after the smoothness rounds: the two-finger Space swipe got harder and inconsistent (copy Zen); the page outline drew "weird drawings" at the corners while the window resized or the sidebar toggled; only "Personal" could be made from the + (profiles must share nothing); the other Space's page appeared about half a second after a switch (Zen switches seamlessly). Four streams (build → review → adversarial QA → linear merge) plus one follow-up on the swipe's claim cost. Details: `docs/features/zen-space-swipe.md`, `instant-space-switch.md`, `outline-corners.md`, `separate-profiles.md`; lessons #620–#679.

- **Swipe = model + adapter.** `SpaceSwipeModel` (pure value type) decides from `SwipeSample`s (dx, dy, phase incl. momentum, time); `SpaceSwipeTracker` maps NSEvents to samples and drives `SpaceSlideController`, so recorded trackpad-shaped sequences test the same code the app runs. Rules come from Zen (`zen-browser/desktop`, which listens to Gecko's `MozSwipeGesture*` on the sidebar column) and Gecko's `widget/SwipeTracker.cpp` (550 pt full gesture; success when `travel/550 + 0.5 × speed/550 ≥ 0.25`); Aere keeps 1:1 follow, the 28 % / 90 pt distance rule, an open ambiguous start (the old rule refused a whole gesture whose first 8 pt weren't horizontal enough) and a 20 pt floor for speed commits. `NSEvent.trackSwipeEvent` was rejected (needs the direction at `.began`, tied to the "Swipe between pages" setting, fixed thresholds, untestable).
- **Prepared previews.** The swipe's claiming event used to build the target Space's preview sidebar and look overlays inside the event (31–37 ms with 60 rows, Debug) — a 2-frame stall exactly as the fingers start. `SpacePreviewPreparation.swift` builds ≤ 2 hidden previews per window ahead of time (0.3 s after the last relevant change, never while idle), and the claim shows one only if its `PreviewKey` matches a key computed at that moment; a missed invalidation costs speed, never staleness.
- **Warm neighbours and the live page slide.** `SpaceWarming` keeps the selected tab of each neighbouring Space loaded (≤ 2 per window; not in incognito, not under memory pressure); a slide's start wakes its target and parks the target's live web view in `WebViewHostContainerView.previewPane` (in the window, so WebKit paints it; passive and accessibility-hidden), and landing moves it into the card in one turn without the tab crossfade. Memory pressure still unloads warm neighbours; only the hibernation sweep spares them. Measured (test host): first presentation after landing went from slide + 98–182 ms (cold) to ~3–9 ms after landing; +27 MB WebContent for two small warm pages.
- **Edge strips own their pictures.** AppKit invalidates a layer-backed view on every size change regardless of `layerContentsRedrawPolicy`, so the outline was re-stroked at every intermediate size with its rough-pen landmarks (start, closing overlap, second pass) placed as fractions of the perimeter. `EdgeStripsView` now renders each strip into a `CGImage` in `updateLayer` (dirty flag; contents swapped with actions disabled), nine-slices the outline with fixed 120 pt corners (`cornerExtent`, `contentsCenter`), and redraws once when the size settles; the checker shadow is redrawn per size instead (slicing stretched the checker). Rough boxes that change size while visible use the anchored pen.
- **Profiles.** Arc's model is unchanged (a Space belongs to one profile; choosing another profile's Space switches the window's profile). New: the + menu card, the New Profile card, `Workspace.createProfileWithSpace`, `AppCommand.newProfile`, name cleaning (`Workspace.cleanedName`, 60 characters). Every per-profile kind is keyed by profile id (cookies / website data, history + FTS, passwords + exceptions, addresses, site settings, notifications, favicons, downloads list, Easels + pictures, Notes, Live Folders, captures, archive, closed items, extensions, Boosts); ATC rules, custom block rules, filter lists, Settings and shortcuts are app-wide on purpose. Profile deletion removes every kind (one test checks all tables with a second SQLite connection, folders, data store, logins, extension files).
- **Round 3 (same day): wrap, push, start regions.** Spaces wrap (`swipeTarget` modulo; one Space rubber-bands; with two, the preview side follows the gesture). The switch is Zen's full-width push: the card stays fixed and its contents move by frame origin (outgoing out, incoming in from the other side), the card 1:1 with the fingers' own travel during a swipe and on the eased fraction during the settle so card and sidebar land together; blank faces (paper / card colour) stand in for targets without a live page, never white. A Space swipe may start from the sidebar, header, outer edge around the card or the collapsed sidebar's edge strip; over the page card the gesture stays WebKit's (back/forward, horizontal scroll, Easel panning). Prepared previews hold no sidebar position, so a collapsed sidebar's stock is reused. Details: the round-3 sections of `docs/features/instant-space-switch.md` and `zen-space-swipe.md`; lessons #680–#699.

## 31. M16 On-Device AI (2026-12-05)

Owner's decisions of 2026-12-04 (draft `docs/features/m16-ai-draft.md`, now merged) plus the owner's request of 2026-12-05: Arc's Tidy Tabs on the on-device model, with the owner's Zen mod (`zen-tab-sorting`, Cerebras / OpenRouter) as the reference design. Four streams (foundation, Tidy Tabs, Summarise + Ask, previews + Ask rows + history index), each build → review → adversarial QA, plus a Tidy quality round; merged as a linear chain. Details: `docs/features/m16-ai-foundation.md`, `m16-tidy-tabs.md`, `m16-summarise-ask.md`, `m16-previews-ask-history.md`; lessons #700–#759.

- **One engine seam, one queue.** Features never touch FoundationModels: they build an `AIRequest` (feature, `AITask`, `AIPrompt`, priority, deadline) and call `AIService.stream` / `respond` / `generate`. The service checks consent, availability (Apple Intelligence off, model not ready — observed, no polling — device not eligible), incognito, language and `AIPolicy`, then runs the request through `AIQueue` (one at a time; the OS serializes requests anyway). `AppleFoundationEngine` uses `SystemLanguageModel` only, a fresh session per request (no transcript shared between pages), and maps both Apple error families (26 `GenerationError`, 27 `LanguageModelError` & co.) to `AIFailure`. Guided generation goes through `GeneratedContent`, so the XCTest fake can return any JSON, including malformed answers.
- **Untrusted input.** Page text, titles and hosts are always `AIUntrustedBlock`s rendered inside escaped `<data label=…>` delimiters with the browser's task after them. Model output is plain text, sanitized and capped; it never acts (buttons the user presses do), never becomes a link unless it is grounded in the page (Ask's quote chips).
- **Never off the Mac.** The build fails if the server model, `fm` or a plug-in model is named under `Aere Browser/` (`tools/ai-guard.sh` build phase). Link previews fetch with an ephemeral, credential-less session and refuse local / private targets (`LinkSafety`); "Ask <provider>" sends only the typed question, only when the user picks the row.
- **Context budget.** `AITokenBudget` sizes every call for 4096 tokens before macOS 27 and the model's `contextSize` on 27 (8192 here); long pages are chunked (Summarise map-reduce, Ask BM25 chunk choice), long tab lists are batched.
- **Tidy Tabs = embeddings + one naming call.** On Apple's ~3B model the mod's one-call complete partition was never strictly valid (0/5 on the mod's sets) and grouped poorly; "vocabulary then assign" was the best pure-model shape (clear16 7/9 pairs) but slow on large Spaces (120 tabs 25 s). The shipped default clusters `NLContextualEmbedding` vectors of "title — host" in code and spends exactly two model calls (name the clusters, offer leftovers to the named groups) at any size: clear16 7/9 pairs, ambiguous16 5/9, F1 0.84 / 0.56 / 0.51 on 30 / 60 / 120 invented tabs, 120 tabs in 8.7 s, zero unrelated merges. The mod's validation, staleness discard and rollback are kept unchanged.
- **Today folders.** `SidebarItemKind.folder` may now live in `.today` (one level; no schema change — the CHECK constraints already allowed it). Empty Today folders are removed; the archive sweep takes the tabs inside them.
- **History vectors.** Schema v19 `page_vectors` with a delete trigger on history rows, so every existing clear path (ranges, Forget This Site, row deletes, profile delete) also clears the meaning index; vectors are float16 512-d, searched by brute force off the main actor (5,000 vectors ≈ 80 ms, 6 ms main-thread gap with the fake embedder's 192-d vectors).
- **Merge note.** `AdversarialLiveFoldersQAE2ETests` stepped back to `AereStore.schemaVersion - 1` assuming Live Folders was the newest migration; with v19 appended it re-ran only v19 and failed ("no such table: live_folders"). Migration tests now name the version they step back to (v17). Any test that downgrades the schema must use a fixed number.

## 32. Performance Pass and Test Consolidation (2026-12-06)

- **AI off is zero work.** `AIService` takes engine and power-source factories and builds them, plus the availability watcher, only when the AI switch is on or something asks for the model (`isActive`). After `shutDown()` a late read builds the engine but never restarts the power source or watcher. `historyIndex` is built only with AI and history search on. Details: `docs/features/perf-and-dead-code-2026-12-06.md`.
- **Many-tab idle cost is WebKit's, not ours.** Hidden WebContent processes of pages shown once cost ~0.03 % CPU and 1.6 wakeups/s each (decaying over minutes); never-shown pages and the app process stay near zero. `tools/bench` now splits each idle window by process kind (app, front content, hidden content, GPU, networking).
- **E2E layout.** One class per feature in `Aere BrowserE2ETests/Features/` (`+Topic` extension files), whole-app classes in `Suite/`, demo videos in `Smoke/`. Old tests live on as named `scenario(…)` blocks; sessions leave their data stores to sweeps every 30 tests and at class end (#781), and the Networking process restarts every 30 tests (#780). Method and rules for merged tests: `docs/features/test-consolidation.md`.

## 33. Many-Tab Idle and AI Extras (2026-12-07)

- **Background-tab budget** (`Features/Workspace/BackgroundTabBudget.swift`): a hidden tab's cost is its WebContent process (~0.035 % CPU, ~0.6 wakeups/s idle each), so the app now keeps at most 10 loaded tabs that no window shows, across every Workspace. Eviction order: shown-once tabs before never-shown ones, least recently used first. Glanced-at tabs (shown < 15 s in total) sleep 120 s after they are hidden. Both use the existing hibernation path (interactionState restores scroll and back/forward); checks are debounced 1.5 s after a selection or load, with a 4 s watchdog per page check, and no polling timer. `WebKitTab.checkCanSleep` adds to `checkCanHibernate`: a running download the page started and typed form text (`dirtyFormScript` in the "aere" world, boolean only). The 30 min sweep uses the same set. Warm neighbours count toward the budget but are never evicted, so Space switches stay instant. Memory pressure is unchanged. Details and numbers: `docs/features/many-tab-idle.md`.
- **Display-title override:** `TabWebState.titleOverride` (`TabTitleOverride {title, source}`) replaces `displayTitle` only while `title == source`; `title` (history, saved sidebar title) stays the page's own. A name the person gave (Rename Tab…, `isName`) shows over any page title. Written only by `Features/AIExtras` (`TabTitleCenter`), saved per profile as JSON under `<root>/TabTitles/`. Note: print job names, capture titles and Easel clip titles read `displayTitle`, so they show the tidied title.
- **AI extras** (`Features/AIExtras/`): Tidy Tab Titles, Tidy Downloads (DownloadCenter `renameFinished` / `restoreOriginalName`, `renamex_np(RENAME_EXCL)`), Command Bar answers (retrieval only, no generation), Peek summary (in-card band), AIQueue pending-deadline timer. Same AI rules as section 31; AI features never wake or hold a tab. Details: `docs/features/m16-ai-extras.md`.

## 34. Overnight Optimization Round (2026-12-08/09)

Three areas (core, shell, features) looked for measured main-thread cost and dead or duplicated code; no default, id, key, schema or stored format changed. Details and numbers: `docs/features/overnight-perf-core.md`, `-shell.md`, `-features.md`; lessons #1000–#1052.

- **Core:** `FaviconStore` batches the disk lookups of one main-actor turn into one detached read-and-decode job, applied in one pass over the open tabs; origins with no icon file are remembered (`diskMisses`, cleared on store / `removeAll`); a per-profile generation drops stale batches and fetches (#1006); a file counts only if both PNGs decode (#1007). Main-thread CPU until 100 restored icons show: 39.6 → 11–14 ms. The per-profile filter-shard path was unreachable and is gone: shards compile once and are shared by every profile and incognito, per-site off is decided per navigation (#1016). `SQLiteConnection.rows` replaces ~30 row loops; `ContentBlocker` re-checks shutdown after its awaits (#1008).
- **Shell:** `EdgeStripsView` pictures are made in the window's colour space, BGRA (#1020); parked rows of the Space just left are reused on the switch back (#1023; 40-row Space switch 38.7 → ~16.8 ms); redraw value guards (#1033; draws per tab switch 17 → 5); title height cached per text (#1036; 100-tab launch delta ~47 → ~37 ms); shared bases `ScribbleDrawnView`, `PressableRowView`, `GlyphItemRowView`, `TransientCardView`, `presentCard`. AppKit redraws every sidebar row that moves (#1022): not fixed, proposal in the doc.
- **Features:** notification shim template cut once (104 → 1.8 µs per web view); shared extension loader; stale "unknown error" banner when removing a loading extension fixed (#1043); `UndoToastView` shared by Tidy Tabs and Tidy Tab Titles. `OnboardingDemoRecorder` moved into `Aere BrowserE2ETests/Harness/`.
- App code net about −1,660 lines including the recorder move (−381).

## 35. Miniplayer Gesture Mode, Removing Extensions, Quieter Address Pill (2026-12-09)

Owner's report 2026-12-09; details in `docs/features/miniplayer-extensions-pill-2026-12-09.md`, lessons #1080–#1086. No schema, defaults key or stored format changed.

- **Miniplayer gesture mode:** `MiniplayerCursorAutoHide.isInGestureMode` (pointer hidden over the panel, no button held). While it holds, `MiniplayerPanel.setFrame` / `setFrameOrigin` carry the hidden pointer to the same relative spot inside the card (`MiniplayerPointer.warp`, `CGWarpMouseCursorPosition` + `CGAssociateMouseAndMouseCursorPosition(1)`; counted, not performed, under the test host via `warpHandler`), so the window server keeps sending the gesture to the panel. `MiniplayerEventRouter.claimsNewGesture` claims new scroll / magnify gestures over the card or in gesture mode. A normal mouse move or click shows the pointer and ends the mode.
- **Pinch (resize removed 2026-12-12, see section 45):** a scroll `.mayBegin` no longer starts a pan; a pinch during a pan does nothing (the pan continues and snaps to a corner at its end); magnify / scroll events addressed to the panel go straight to its handlers.
- **Minimize vs ×:** `aere.miniplayerMinimizeButton` (`minimizeKeepingPlayback`: close keeping audio, then re-send play for 1.6 s if it was playing); × pauses (`closeAndPause`). Top row: Minimize, Back to Tab, Close; buttons 30 pt, bar buttons 32 pt.
- **Extensions removal:** `SidebarMenuTarget.extensionAction(UUID)` → `BrowserWindowController.extensionMenu(for:)` (Manage / Disable / Remove…), `ItemDeleteConfirm` at the toolbar button and in `ExtensionsManagerCard` (one press asks, 2026-12-16), Settings ▸ Websites & Extensions `aere.settings.manageExtensionsButton` → `AereAppController.showExtensionsManager()`.
- **Address pill:** only lock + Site Settings always; Reader only on readable pages; Translate / AI when offered. Clip to Easel and Boost left the pill: page right-click (`WebKitTab.pageMenuDecorator` → `decoratePageMenu`: `aere.menu.pageAddToEasel`, `aere.menu.boostSite`) and tab-row right-click (`aere.menu.addToEasel`), plus the Command Bar.
- **Store button (follow-up):** `ExtensionStorePageScript` draws the store install button in Scribble (paper, rough SVG outline, checker shadow, window mark; dark only on a dark page) and shows the install's state live (`adding` / `installed` / `failed` / `idle`). `ExtensionManager.notifyStorePages` and `syncStorePages` push it into the store world's `__aereStoreSetState` / `__aereStoreSync`.

## 36. Gap Round (2026-12-10)

Three areas (shell, privacy, system) built on extension points the Lead made first, so no area edited another's files. Details: `docs/features/shell-2026-12-10.md`, `privacy-2026-12-10.md`, `system-2026-12-10.md`; sync is a design only (`sync-design.md`). Lessons #1100–#1249.

- **Schema v21–v23** (append-only, Lead-owned): v21 `spaces.icon` (emoji or nil; read through `SpaceRecord`, so a prepared Space preview shows the new icon, #1116–#1117); v22 `site_settings.autoplay` and `force_dark`; v23 `site_settings.https_upgrade`, `link_cleaning`, `cookie_banners`. The Workspace's own `saveSiteSettings` no longer deletes the whole row when its generic record is empty (the privacy columns would be lost on a zoom reset); v24 is free.
- **`AereStore+<Area>.swift`:** `AereStore`'s `write` / `read` helpers are internal, so each area adds its SQL as an extension in `Persistence/` (`AereStore+Shell.swift`, `+Privacy.swift`, `+System.swift`, `Features/Backups/AereStore+Backup.swift`) instead of editing `AereStore.swift`. Migrations stay in the one list.
- **Settings rows:** a feature adds one `SettingsRowSpec` (`Features/Settings/SettingsRows.swift`) to a section in `AereSettingsPane.swift` and appears in Settings, and in its search, with its own `aere.*` id. (Until 2026-12-21: the `AereSettingsExtraRows` registry.)
- **`SystemServices` facade** (`Features/SystemIntegration/SystemServices.swift`): the one place the app calls system features. `Aere_BrowserApp.swift` calls `storeWillOpen` (before the store opens: applies a pending backup restore), `workspaceDidOpen` (after `makeContentServices`: Spotlight indexer, Focus controller, backup schedule, Space suggestions), `willClose` (before the store closes) and `application(_:continue:restorationHandler:)` (Spotlight results). Each call is idempotent per workspace (#1211, #1223 follow-up: the hooks ran twice once wired).
- **`PrivacyNavigation`** (`Features/Privacy/HTTPSUpgrade/`, one per `WebKitTab`): one rewrite per main-frame navigation, called from five hooks in `WebKitTab` (policy decision, typed load, response, commit, provisional failure). Order inside `decide`: 1. tracking parameters out (`LinkCleaner`, only if link cleaning is on for the destination site), then the ad blocker's `$removeparam`; 2. http → https when the host is eligible, the site allows it and the host has not fallen back this session. A changed request is cancelled and loaded once (Back / History only see the final address); the rewrite's own result is never rewritten; 3 rewrites of one address in 5 s are let through. HTTPS-First is Aere's own (3 s timer, any non-cancel failure or redirect back to http falls back once, host remembered per profile and session), not WebKit's `.automaticFallbackToHTTP`. When a `WKNavigationDelegate` implements the `preferences:` variant of `decidePolicyFor`, WebKit never calls the plain one, so the new variant forwards to it (#1196); auto-play and forced dark live there.
- **Cookie-banner scripts:** `Features/ContentBlocking/CookieBanners/CookieBannerScript.swift` is one fixed script injected into every frame of every web view in the isolated `aere` world (never the page world); it asks the native `CookieBannerManager` (`aereCookies` handler) for permission before every action, and per-site / global switches are read at that moment. Reject-only: no accept path exists in the script. The forced-dark script (`Features/Privacy/ForceDark/`) is an aere-world script too, and Use Strong Password extends the existing `PasswordPageScript`.
- **Shell:** `TabSwitcher` (⌃Tab recently-used list, an overlay session ended by ⌃ release), `Workspace/DuplicateTab.swift`, `Handoff/` (`NSUserActivity` with cleaned titles and http(s) public addresses only), `SpaceIcon` + picker, `SpaceSharing/` (a Space, folder or Split View exported as a web page with a hidden JSON payload, Markdown or copied links; opened again as "Add as Space", no server), `DevMode/` (local-page bar; automatic for loopback in the real app, off under the XCTest host unless a test opts in, #1142), Favorites previews + unread badges (`Sidebar/FavoritePreview.swift`, `UnreadBadge.swift`), privacy surfaces (View ▸ Dark Appearance for This Site, "Not secure" pill caption, `PrivacyHousekeeping` calls, cleaned shared links).
- **Privacy:** HTTPS-First with fallback, tracking-parameter stripping, reject-only cookie banners for twelve platforms (unknown banners untouched; no reject path → container hidden), per-site auto-play (`Autoplay/AutoplayApplier`), per-site forced dark, Use Strong Password in the suggestions card. `PrivacySiteSettings` (owned by `WebContentServices`) holds per profile + site answers; incognito answers stay in memory.
- **System:** App Intents / Shortcuts and the Focus filter (`SystemIntegration/`), Spotlight (`CoreSpotlightSink`, `RecordingSpotlightSink` under tests; off by default), local profile backups (`VACUUM INTO` on the store queue, 7 daily + 4 weekly, restore applied at the next launch, `Backups/`), Dia import (`BrowserKind.dia`), GitHub pull requests as Live Folders (`aere-github:owner/repo?state=…`, optional Keychain token never sent to another host, `GitHubPullFetcher`), on-device Space suggestions (`SpaceSuggest/`, `AIFeature.spaceSuggest`, off by default).
- Sync between Macs came later (2026-12-22): `docs/features/sync-design.md`.

## 37. Gap Round 2 (2026-12-10)

Three areas (security, reading, apps) built on extension points the Lead made first (Phase 0, commit 3c59b85), then wired by the Lead after the merge. Details: `docs/features/security-2026-12-10.md`, `reading-2026-12-10.md`, `apps-2026-12-10.md`. Lessons #1250–#1399.

- **Schema v24–v28** (append-only, Lead-owned, all created in Phase 0 so no area edited `AereStore.swift`): v24 `site_settings.popups` (NULL = Block and Notify, 1 = Allow, 0 = Block); v25 `reading_list` (per profile, address, title, excerpt, read time, copy file name and size); v26 `highlights` (per profile + page key: quote, prefix, suffix, colour, note, page title); v27 `privacy_report` (`profile_id` FK cascade, `day`, `site`, `tracker`, `count`; no addresses or times of day); v28 `web_apps` (per profile: name, start address, scope, theme colour, launcher path). The SQL of each area is an extension in `Persistence/`: `AereStore+Security.swift` (pop-up answers, privacy report counts, report prune), `AereStore+Reading.swift` (`// MARK: - Reading List` and `// MARK: - Highlights`), `AereStore+Apps.swift` (web apps).
- **`AerePageFeatures`** (`Features/WebContent/AerePageFeatures.swift`): a registry so a feature that lives outside `Engine/` can add its own aere-world page script and message handler to every web view. A feature implements `AerePageFeature` (`install(in:for:)` adds its handler, idempotent per controller; `userScripts(for:url:)` returns the same scripts for the same input; `pageDidCommit(tab:)` hears main-frame commits) and registers once at launch (`AerePageFeatures.register`). `WebContentServices` installs every registered feature's handler, adds its scripts on each configuration and rebuild, and calls `pageDidCommit`. Rules: aere world or a world of its own, never the page world; own handler name (never `aere`); every message untrusted. Used by Highlights (`aereHighlights`) and Listen to Page (commit hook only, no script).
- **Settings and commands:** the new switches are Settings rows as in section 36; new `AppCommand`s in `CommandBarController` (`privacyReport`, `importPasswords`, `checkPasswords`, `listenToPage`, `addToReadingList`, `showHighlights`, `highlightSelection`, `addToDock`, `manageWebApps`, `lockPrivateWindows`), the page-only ones in `AppCommand.selectedPageCommands`. Page right-click items come from chained `WebKitTab.pageMenuDecorator` closures (`ListenToPageFeature.install()`, `ReadingListFeature.install()`, `HighlightsFeature.install()`; each calls the previous closure first and is idempotent).
- **Security:**
  - Pop-ups (`Features/Popups/`): WebKit refused gesture-less `window.open` itself while `javaScriptCanOpenWindowsAutomatically` was false, so no notice was possible. Page web views now set it to true and `WebKitTab.createWebViewWith` decides (`PopupDecision`): an "Open It" allowance, then user-initiated (private `_isUserInitiated`, else a link activation or a press in the last 1.0 s), then the site's answer, then the burst limiter and the old routing path. The notice is a guarded `TabNoticeView` inside the page's own `AereWebView` (`setOverlayBanner`), so it follows the page into Split View, Peek and Little Arc. Answers per profile + site key (`PrivacySiteSettings.siteKey(for:)`), incognito in memory.
  - Privacy Report (`Features/PrivacyReport/`): `BlockedContentCounter.record` hands each counted blocked load to `PrivacyReportRecorder` (third-party only; incognito never); batched in memory, written in one transaction 2 s later and on `flush()`; a batch belongs to the store it was collected for (#1255, #1298). `PrivacyHousekeeping` drops rows for Forget This Site, Clear Browsing Data and a deleted profile.
  - Password health (`Features/Passwords/PasswordHealth.swift`): Reused and Weak are local rules computed when the card loads; Compromised uses Have I Been Pwned's range API (SHA-1 prefix of 5 characters, padding on, no cookies / redirects, ≤ 1 MiB, ≤ 3 requests at a time); only non-secret flags (a truncated SHA-256 of the login id → its `modified` time) are kept in defaults; `PasswordHealthScheduler` checks weekly on AC power. CSV import (`PasswordCSV.swift`, `PasswordImport.swift`): RFC 4180 parser, header detection for Safari / Chrome / Edge / Brave / Firefox / 1Password / Bitwarden, a plan (new / same / different / skipped with reasons), 20 MB / 50,000 row caps, never writes before the preview is accepted.
- **Reading:**
  - Listen to Page (`Features/ListenToPage/`): `ListenPlan` (Reader's extraction, else the AI page text's rendered-text walk; sentences) is built off the main actor; `ListenToPage.shared` is the one session; `ListenSpeechSynthesizer` seam with `SystemListenSynthesizer` (`AVSpeechSynthesizer`) and a recording one under tests. The player card is a view of the window's `BrowserRootView`. Nothing is stored (no SQL, files or defaults).
  - Reading List (`Features/ReadingList/`): copies are `WKWebView.createWebArchiveData` files at `<storage root>/ReadingList/<profile id>/<item id>.webarchive`, taken only after the tab finished loading the page (20 MB per item, 500 MB in all, oldest first); the viewer is a card with its own `.nonPersistent()` web view with JavaScript off and shows a copy only for network failures; a section of the Library card.
  - Highlights (`Features/Highlights/`): a page script in the aere world draws with the CSS Custom Highlight API (`CSS.highlights`, one constructed stylesheet, the DOM never changed); anchors are text quotes with 32 characters of prefix and suffix over the visible text; messages checked against the frame's own origin; incognito highlights live in memory only; a section of the Library card.
- **Apps:**
  - Web apps (`Features/WebApps/`): a launcher is a small `.app` whose executable is a `/bin/sh` script running `open -b <Aere bundle id> aere-webapp://open?id=<uuid>`, written to `~/Applications/Aere Web Apps/` (Dev: `Aere Web Apps (Dev)/`) and ad-hoc signed; `WebAppCenter.handle(url:)` opens the app's `WebAppWindowController` (a `TabHost` with its own window, no sidebar or address field, a title strip in the theme colour). Manifest and icon fetches are credential-less, capped and off the main actor (#1321). The Dock is never edited.
  - Search suggestions (`Features/SearchSuggestions/`): `SearchSuggestionPolicy` (pure) decides what may leave the Mac (addresses, emails, long digit runs, secret-like words, under 2 or over 200 characters never); one shared ephemeral `URLSession`; a 0.12 s debounce with a generation counter, work off the main actor; rows are `.searchSuggestion` in the Command Bar after every other row, never first; off in incognito and in site-search mode.
  - Private lock (`Features/PrivateLock/`): `PrivateLockController.shared` observes screen lock, screen saver and sleep (a private `NotificationCenter` under the XCTest host) and locks every registered incognito window by swapping `window.contentView` for `PrivateLockView`, so no page, title or address stays in the window, the accessibility tree or window pictures; media is paused and suspended, child windows and private Little Arc panels ordered out; one `LAContext` prompt for the app (`FakePrivateLockAuthenticator` under tests) unlocks all.
- **Cross-cutting decisions:** nothing a feature stores holds a password, its hash, or a page's text beyond what the feature is for; every network call is credential-less (ephemeral sessions, no cookies, no Referer) and capped in size and time; every new batch writer remembers its store; private windows write nothing to SQLite or disk for every new feature (pop-up answers, highlights, speech and suggestions are memory-only or absent, the report records nothing).
- **Optional hooks left unbuilt:** sidebar speaker indicator for Listen to Page, View menu Pause / Resume Listening title, Listen in the background-tab budget's never-sleep set, an Engine tab-closed callback (a 0.25 s timer runs while a Listen session exists), a Settings switch for the highlight button.

## 38. M18 Phase 0: Agent Groundwork (2026-12-10)

Details: `docs/features/m18-agents-groundwork.md`; plan: `docs/features/m18-agents-plan.md`. The skeleton the four M18 areas (driver, sessions and safety, bridge, settings and credentials) build on; nothing is usable yet and nothing runs while Settings ▸ Agents is off (`aere.agents.enabled`, default off).

- **Targets.** `AereAgentKit` (framework, `Aere AgentKit/`, embedded in `Contents/Frameworks/`) holds what the app and the helper share (`AgentSocketPath`). `aere` (command-line tool, `aere/`, embedded at `Contents/Helpers/aere`, linked to AereAgentKit through `@executable_path/../Frameworks`, hardened runtime, bundle id `<app bundle id>.helper`) is the MCP / CLI front door. Both are folder-synced and code-signed on copy (Xcode JSON copy phases "Embed Frameworks" and "Embed Helpers").
- **Code.** `Aere Browser/Agents/Core/` (types, protocols, `AgentServices.shared` slots, hooks, settings keys) and one folder per area (`Driver/`, `Sessions/`, `Bridge/`, `Settings/`) with an `install()` entry point each, called by `AgentsFeature.install()` from `AereAppController`'s init. Areas meet only through `AgentServices.shared` (`driver`, `sessions`, `connectors`, `policy`).
- **Agent tabs.** `TabWebState.agentControl` marks a tab as driven by an agent session. Every hook checks it first, so other tabs keep their old paths: marking slots (`AgentDecorationSlot`, click-through views in the sidebar row, page card and address pill, filled by sessions), the navigation gate (every frame's navigation, server redirects via WebKit's private `_isRedirect`, form posts, non-web schemes, downloads, pop-ups / new tabs / Peek answered synchronously; children inherit the session), user input and ⌘. (`AgentInputHooks`, the driver's own events excluded), uploads (`AgentDriverHooks.openPanel`), never sleep (hibernation, budget, memory pressure) and autofill off (passwords, strong passwords, addresses).
- **Hidden Agent profile.** A normal persistent profile named in meta `agent_profile_id`, left out of every people-facing list through `Workspace.visibleProfiles` / `visibleSpaces` (switcher, Space dots, swipe / switch targets, warming, Little Arc, App Intents, ATC, Move to Space, launch fallback). The last visible profile can't be deleted.
- **Scripts.** `AerePageFeature.userScripts(for:url:)` may answer per tab (agent tabs only, `aere-agent` world, all frames); `AerePageFeatures.refreshUserScripts(of:)` rebuilds a tab's scripts from the next document, and the driver handles the document already loaded itself. `agentPageWorldScripts(for:)` is the third page-world exception (console capture), added by `WebContentServices` to agent tabs only.
- **Storage and identity.** Schema v29 `agent_grants` (one per profile + origin, `read` / `act`, persistent `folder` scope only) and `agent_audit` (30 days, never typed text). Keychain prefix `….agents.` per build identity; socket `<storage root>/Agents/aere.sock` (per test session under `--ui-testing`), falling back to `<per-user temp dir>/aere-<FNV-1a 64 hex>.sock` past 103 bytes.
- **Separation from on-device AI.** `tools/ai-guard.sh` refuses `import AereAgentKit` and any `Agent…` name declared under `Agents/` inside `Features/AI/`; Settings ▸ Agents is its own (8th) tab, after AI.

## 39. M18 Phases 1–4: Agentic Browsing (2026-12-10)

Details: `docs/features/m18-agent-driver.md`, `m18-agent-safety.md`, `m18-agent-settings.md`, `m18-agent-bridge.md` (plan `m18-agents-plan.md`, groundwork section 38). A coding agent on the same Mac (Claude Code, Codex, Gemini CLI, Cursor…) drives Aere tabs through MCP or a command line; Aere's own safety decides what it may do. Off by default; nothing listens or runs while Settings ▸ Agents is off. Phases 5 (Agent pane over ACP) and 6 (benchmark) are not built.

```
agent ──stdio──▶ aere helper ──Unix socket (peer check)──▶ AgentBridgeServer
                                                            ├─ AgentMCPServer (JSON-RPC, 21 tools) ─┐
                                                            └─ AgentBridgeCLI (one line per command) ┤
                                                                                                     ▼
                       consent card (once / Always per client name) ──▶ AgentSessionManager.openSession
                                                                                                     ▼
       AgentSession.runSingle: session open → tab is the session's → not paused → arguments → AgentSafety.authorize
                       (hard blocks, grants read / act per frame origin, sensitive fields) → AgentDriver → audit row
```

- **Driver (Phase 1, `Agents/Driver/`).** Scripts in the isolated `aere-agent` world of agent tabs only. Perception is Playwright's aria tree (ported, Apache-2.0) rendered in Aere's compact format: one line per node, refs with a role letter (`b7` button, `a3` link, `t2` textbox, `L4` fold, `x9` more), long lists folded (15+ similar items show 8 and an L ref), three modes (`overview`, `interactive`, `text`), revisions and line diffs after every action, frames by origin. Actions are real `NSEvent`s into the web view at the element's probed point (visible, enabled, not covered), so pages see trusted input; waits settle on navigations, network quiet and paint. `<details>` summaries are buttons with `collapsed` / `expanded`, `find` names the closed `<details>` hiding a match, and a fold keeps the last touched item shown (#1550–#1552, #1557).
- **Sessions and safety (Phase 2, `Agents/Sessions/`).** A hidden persistent "Agent" profile (own data store) with an Agents Space in a window that opens behind and never activates Aere; optionally the user's own profile (`useSignedInSessions` + consent). Agent tabs are marked (row ring, card ring + chip, pill caption, cursor). Real input takes over a tab; Stop (chip, ⌘., Esc twice) pauses all of the session's tabs and ends every call in flight. Grants per origin, `read` < `act`, scopes once (its origin for 30 s), task, session, Always (30 days, schema v29); only from the Aere-drawn card or an address the user typed. The navigation gate covers every frame, redirect, form post, pop-up and download (downloads always ask). Hard blocks (non-web schemes, payment, OAuth consent, account security, extension stores) win over any grant; password / card / one-time-code fields refuse typing; `run` is off per session; audit log of every call and gate decision, 30 days, never typed text.
- **Bridge (Phase 3, `Agents/Bridge/`, `aere/`).** The helper relays stdio MCP to the app's socket (`<storage root>/Agents/aere.sock`, 0700), which reads nothing until the peer's audit token passes a code requirement for `<app id>.helper` (+ team). 21 tools within a token budget (core 12 ≤ 1,500, all ≤ 2,300; the last three, `browser` / `page` / `history`, read the user's own front window, page and history instead of the Agent pane sending them with a message, gated by the grant card); page-made text is wrapped in nonce-tagged untrusted blocks; big snapshots and screenshots become resources. A cancelled call (`notifications/cancelled`) now cancels the driver work too (#1556). The command line (`aere click b7`, `aere batch steps.json`) shares the tools and consent. One-click Connect writes each agent's MCP config (JSON / TOML editors that keep comments and unknown keys) and an `aere` skill file.
- **Settings and credentials (Phase 4, `Agents/Settings/`, `Aere AgentKit/`).** Settings ▸ Agents: installed agents (login-shell detection), Connect, Accounts (ChatGPT and OpenRouter sign-ins with PKCE over a loopback receiver, Anthropic / OpenAI / Gemini / OpenRouter keys, local models; stored under the `….agents.` Keychain prefix per profile and passed only to an agent's launch, never to pages; the live sign-in endpoints are unverified), Agent profile, Sites (stored grants), Active sessions, Allowed agents (#1555), Audit log, console capture; an onboarding row.
- **Tests.** `AgentsGroundworkE2ETests`, `AgentDriverE2ETests`, `AgentSafetyE2ETests`, `AgentSettingsE2ETests`, `AgentBridgeE2ETests` (incl. the real helper, sessions, safety and driver end to end) in the default suite; opt-in `RealAgentsE2ETests` runs the owner's real `claude` (haiku) and `codex` (gpt-6-luna) against fixture pages with temporary MCP configs only: `TEST_RUNNER_AERE_REAL_AGENTS=1 tools/e2e.sh --slot 3 --wait -only-testing:"Aere BrowserE2ETests/RealAgentsE2ETests"`, results in `AGENT-REAL` lines.

## 40. Back / Forward Cache, Miniplayer Away From the Screen, Corners and Pinch (2026-12-11)

Owner's report 2026-12-11; details in `docs/features/backforward-miniplayer-2026-12-11.md`, lessons #1600–#1602. No schema, defaults key or stored format changed.

- **Back / forward** is WebKit's back-forward cache, unchanged: the same live document comes back (`pageshow.persisted`), measured on fixtures and on Wikipedia, Google search, MDN and Apple. The swipe stayed WebKit's slide (owner's choice after mock-ups) until 2026-12-13; see section 46.
- **Swipe snapshots need whole points (#1760):** WebKit's `ViewGestureController` shows a back / forward snapshot only when the snapshot (a window capture of the web view, on whole points) has the web view's current size; otherwise the swipe shows just the target's background colour. Layout therefore keeps every page host whole-point sized: `BrowserRootView.effectiveSidebarWidth`, `SplitContainerView` pane lengths and grid geometry, `PeekCard`'s size and pane, all through `NSView.swipeAligned` (`BrowserShell/PixelAlignment.swift`). Mid-transition frames (collapse, Space push) may still be fractional; they settle on whole points.
- **Screen presence:** `BrowserWindowController+ScreenPresence.swift` keeps `isAwayFromScreen` (minimised or not on the active Space) from the active-Space notification and the window delegate (minimise, occlusion). While away, `refreshSelection` gives `AutoPictureInPicture` an empty displayed set and the page card lets go of the popping tab; on return the card re-attaches (`show(tab: nil)` then `refreshSelection()`) only if it let go of a page while away (`cardLetGoWhileAway`, #1606). Test hook: `BrowserWindowController.awayFromScreenOverride`.
- **Corner resize:** `MiniplayerHUDView` corner zones (14 pt) → `MiniplayerPanel.beginCornerResize / updateCornerResize / endCornerResize` (opposite corner fixed, aspect kept, `MiniplayerResizeMath` limits, dock kept or re-snapped). `MiniplayerResizeGripsView` draws the brackets and never takes clicks.
- **Pinch from the background (#1603; removed 2026-12-12, see section 45):** `MiniplayerPanel` reads the two touches of raw `.gesture` events (`allowedTouchTypes = [.indirect]`) and (since #1607) resizes by the change in their spacing, width = start × e^(Δspacing / 80 pt), after a 3 pt start; a real `.magnify` (Aere in front) takes precedence and is accumulated from the pinch's start (start width × the product of the magnifications), never from the card's read-back width. Both are clamped to [minimum, maximum] in a way that turns back at once at a limit; a new pair of touches starts a new reading. (#1608) Past a limit the card rubber-bands and settles back when the pinch ends; a background pinch whose touches stop mid-move coasts to rest; both run on the card's `CADisplayLink` with `AereMotion.Timing` lengths, land / stop on any new gesture, and are off under Reduce Motion. Every pinch frame comes from the latched start (frame, anchor, dock); a short pan just before a pinch is given back; raw touches are ignored while Aere is active. `MiniplayerEventRouter` asks macOS for those touches with a global `.gesture` monitor while the panel is shown (#1605) and routes `.gesture` events addressed to a browser window under the card to the panel.

## 41. M18b Agent Monitor (2026-12-11)

Details in `docs/features/m18-agent-monitor.md`, lessons #1590–#1598 and #1610–#1644. No schema change; one new defaults key, `aere.agents.showMonitor` (on).

- **Two halves meeting in one contract** (`Agents/Monitor/AgentMonitorContracts.swift`): attention (`AgentAttentionModel`, fed by `AgentSession` and `AgentGrantPresenter`) writes one `AgentMonitorEntry` per session into `AgentMonitorCenter`; `AgentMonitorController` renders the center and hosts attention's marks overlay. With no entry only the center's observer exists.
- **Panel and lens:** `AgentMonitorPanel` is a nonactivating, never-key panel; the agent tab's live `WKWebView` is lent into `AgentMonitorLensView` at its pane size and scaled by bounds (the miniplayer's crop-lens approach), never taken from a window a person looks at, and given back to its pane. The panel swallows people's input; the driver's own events go to the web view directly, so agents keep working while the page is in the panel.
- **Attention states:** working (boiling mark), needs you (red circle, note, caret, tab-row dot, Dock badge, one notification while Aere is in the background), done (tick, removed after 6 s), failed (cross + reason, 20 s). A session that ends while it needs the person waits for a look, row dot included (`AgentMarkingHooks.keepRowSlot`, a Core hook checked by `AgentDecorationSlot.sync`).
- **Buttons:** Take over, Pause / Resume, Stop and Expand call the real session API; after the session ended only Take over and Expand remain. Expand and Take over end in `AgentMonitorController.expandHandler`, the seam the Phase 5 Agent pane replaces (decided: docked on the right with a Watch tab).
- **Thumbnails:** with 2+ sessions, throttled stills (1 s per session, one pending work item, never a repeating timer); a flat-colour still is retried at most 3 times and then shows "No page", like a session whose tab closed (`AgentMarkingHooks.tabDidClose` from `WebKitTab.close`); same-name sessions are numbered in start order.

## 42. Local Web Documents From Finder (2026-12-11)

- Info.plist declares `CFBundleDocumentTypes` (role Viewer, rank Alternate): `public.html`, `public.xhtml`, `com.apple.webarchive`, `public.svg-image`, so Finder lists Aere under Open With and can make it the default for `.html`.
- Launch Services delivers those files to `AereAppDelegate.application(_:open:)` as `file:` URLs, the same path as web links. `AereAppController.handleExternalURLs` accepts a file only through `isOpenableLocalFile` (existing, regular, readable after resolving symlinks, extension in `openableLocalFileExtensions`) and opens it as a tab in the front window (also queued during first-run onboarding); it never goes to Little Arc or Air Traffic Control, which route by host. Every other `file:` URL stays refused (M7).
- `WebKitTab.load` already loads file URLs with `loadFileURL(_:allowingReadAccessTo:)` on the file's folder, so stylesheets, scripts and images beside the file load, as in Safari. The M7 navigation rule (a page can't move the top frame to a file) is unchanged.

## 43. M18 Phase 5: Agent Pane (2026-12-11)

Details in `docs/features/m18-agent-pane.md`, lessons #1711–#1724 and #1730–#1748. No schema change; new defaults keys `aere.agentPane.width` (removed at the default) and `aere.agentPane.history.<kind>` (off); one new rebindable shortcut, `BrowserShortcut.toggleAgentPane` (⇧⌘A).

- **Two sides meeting in contracts:** the launch side (`Aere AgentKit/AgentChatContracts.swift`: `AgentChatClient`, its events and permission requests) and the pane side (`Agents/Pane/AgentPaneContracts.swift`: `AgentPaneLaunching`, `AgentPaneSessionKeying`, slots in `AgentPaneServices.launcher` / `.keys`). Tests swap in an in-process fake client, launcher and keys through those slots, or run the real launcher with a fake agent script as a real child process.
- **Agents as child processes:** `AgentChatProcess` (`posix_spawn`, own process group, group kill on close and deinit, line reader with an 8 MiB cap, 16 KiB stderr ring) under `AgentRPCChannel`, which keeps answers and notifications in one ordered stream so a turn never ends before its last chunk. Two protocols on it: ACP (`ACPClient`; Claude Code through `claude-agent-acp`, `codex-acp`, `gemini --acp`, `copilot --acp --stdio`) and `codex app-server` (`CodexAppServerClient`, JSONL threads and turns). Everything an agent sends is untrusted: lines, numbers, paths, permission storms and floods are bounded in the client and again in the pane.
- **The agent reaches Aere only as an agent:** a chat opens an `AgentSession` of kind `.pane` first, and the agent gets Aere's MCP server as the built `aere` helper with a per-chat key in its environment (codex: in `thread/start`'s config over the pipe). A hello with that key joins the chat's session, so the same grants, hard blocks, marking, audit and Stop apply as for any MCP agent, with no consent card. Closing the chat (New Chat, ×, window close, Agents off) closes the client, revokes the key and closes the session. File access is offered only inside a picked project folder; terminal is never offered.
- **Docked beside the card:** `BrowserRootView` reserves `(width + 8) × shownFraction` from the card's frame on the side away from the sidebar, computed from locals like the rest of its layout (#430), so collapse, the floating sidebar, Split View and the Space push need no changes; the pane slides on the same display-link transition as the sidebar collapse.
- **Watch mode is lending, not copying:** the pane's `watchPane` borrows the agent tab's live `WKWebView` through `TabPaneView.borrow` (as the monitor's lens does; no reload, no transform); the lending pane skips the borrowed tab and moves its marking slot to the pane; the monitor's lens is released first; the web view goes back home on every exit path, and a second pane watching the same tab ends the first's watch so the home is never lost.
- **Context is opt-in per message:** only the tab's title + address goes by default; page text, selection and the Space's tab list are one-message chips, history is a per-agent Settings switch; page reads race a 3 s deadline; each send is one audit row with kinds and byte counts, never the text.
- **Monitor Expand lands in the pane:** `AgentPaneFeature.handleExpand` is tried first inside the monitor's default `expandHandler` (replacing the handler would be undone by the monitor's tests), opening the pane on the session's tab in the front window. Other agents' sessions show in the pane as condensed rows with Watch / Take over / Stop.

## 44. Content Blocking Never Stops a Page the User Opens (2026-12-11)

- A list entry for a host (`||t.co^`) blocks it as a subresource and as a child frame, not as the page the user opens:
  `FilterListConverter.plan` puts `topLevelDocumentAllowance` (`ignore-previous-rules` for `document` / `popup` loads in
  the top frame) after the type-less block rules of each network shard and before the rules that name documents
  (`namesDocuments`), which keep blocking pages. The built-in starter list has the same allowance before its hiding rule
  and the user's custom rules. Plan cache format 3. Lesson #1761.
- `@@…$generichide` / `$ghide` / `$elemhide` / `$ehide` filters (`isCosmeticOnlyException`) are converted in their own
  batch and only their advanced form (`documentExceptions`) is kept; as WebKit rules they had turned every network block
  off on their sites. Lesson #1762. Details: `docs/features/fixround-2026-12-08-adblock.md` (follow-up 2026-12-11).

## 45. Miniplayer Gestures Trimmed (2026-12-12)

Owner 2026-12-12: the two-finger pinch on the miniplayer never felt right, so every two-finger gesture except moving it
between corners is gone. Kept: the two-finger move and flick to a corner (`handleScrollWheel` → pan session →
`MiniplayerSnapper.snapTarget`, multi-monitor, rubber-banded at screen edges), gesture mode (the hidden pointer travels
with the panel), the corner-drag resize that keeps the docked corner (#1601), single-finger click-drag and the discrete
mouse-wheel volume.

Removed: pinch-to-resize from `.magnify` (#1607), the raw-touch pinch read while another app is in front (#1603, and the
global `.gesture` monitor that asked macOS for touches, #1605), the pinch rubber band / coast / settle and the pan
give-back (#1608), `MiniplayerResizeMath`'s band helpers and `clampsWidth`, `resizedFrame`'s cursor anchor (a floating
resize now keeps the card's centre) and the `AereMotion.Timing.miniplayerPinch*` / `miniplayerTouchGap` lengths.
A pinch, smart zoom, rotate or swipe over the card is still taken by the panel (`MiniplayerEventRouter`) and does
nothing, so the page behind never zooms.


## 46. Ink Nudge Back / Forward Swipe (2026-12-13)

Owner 2026-12-13: WebKit's back / forward slide felt slow. Aere now tracks the two-finger swipe over the page card
itself (`Features/HistorySwipe/`, see `docs/features/history-swipe.md`), the same shape as the Space swipe: a pure model
(`HistorySwipeModel`) fed `SwipeSample`s, an AppKit controller per window, a layer-backed badge.

Why not keep WebKit's gesture and restyle it: WebKit draws its own snapshot slide inside the web view and offers no hook
for the motion; its swap waits for the snapshot and the slide, which is the slowness the owner saw.

Ownership: WebKit decides internally whether a horizontal scroll belongs to the page; Aere has to decide before WebKit
sees the event. It asks two things: the main frame's `_pinnedState` (private, checked with `responds(to:)`; without it
the swipe only claims when the script says nothing scrolls) and a script in the `aere` content world that walks the
elements under the pointer. The answer usually arrives with `mayBegin`, before the first move; events are held at most
50 ms and replayed through `BrowserWindow.replayScrollEvent` when the gesture is the page's. A cross-origin frame is
opaque, so the swipe gives way there.

Commit: navigation starts at release (`goBack` / `goForward`); the old page's picture (`takeSnapshot`, taken at claim)
covers the pane until `WebKitTab.notifyOnNextCommit` fires and the next presentation update lands, then fades in 0.09 s.
Same-document history entries (no commit) are caught by the address changing; a 0.25 s timeout lands the fade anyway.

Pages that handle the wheel themselves (a map, a canvas app): WebKit's own swipe began only after WebCore reported the
wheel event unhandled. Aere's swipe asks the same question after the fact: `HistorySwipePageFeature` (a passive capture
listener in the isolated world, every frame) reports whether the page cancelled the gesture's first horizontal wheel
events. Until that report is in, even a claimed gesture's events go on to the page and a release waits for it (at most
0.15 s); a cancelled one gives the whole gesture to the page. The page world can't see or change the listener; a
passive listener never makes WebKit wait for the page before scrolling.
