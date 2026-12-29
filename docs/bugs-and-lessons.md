# Bugs and Technical Lessons

Every significant bug, SDK quirk, build failure, or architectural pitfall encountered while building Aere Browser is documented here with exact root causes, affected files, fixes, and verification steps.

---

## Entry Template

```markdown
## [YYYY-MM-DD] Short Descriptive Title
- **Area:** (Repo / Xcode / WebKit / AppKit / SwiftUI / Persistence / E2E)
- **Symptom:** What failed or behaved unexpectedly (exact error message / observation).
- **Root Cause:** Why it happened at the code/SDK/system level.
- **Files / Symbols:** Exact paths, build settings, or APIs involved.
- **Fix / Mitigation:** What was changed or enforced to resolve it.
- **Verification:** Command or test confirming the fix.
```

---

## M1 Foundation Findings

### 1. Nested `.git` Repo + Identical Parent/Child Folder Name Collision (`Aere Browser/Aere Browser/`)
- **Area:** Repo / Git
- **Symptom:** Running `git status` at the repository root showed `Aere Browser/` as a single untracked directory (sub-repository boundary), while inside `Aere Browser/` existed a second `.git` repo (`269bcac`) and an inner source folder *also* named `Aere Browser/`. Naively moving `Aere Browser/Aere Browser` to `browser/` collides with the outer `Aere Browser/` wrapper. Additionally, the nested `.git` repo had already committed `Aere Browser.xcodeproj/xcuserdata/sanskarthapa.xcuserdatad/xcschemes/xcschememanagement.plist`.
- **Root Cause:** Xcode's "Create Git repository on my Mac" option created a nested `.git` inside the wrapper directory that shared the project name, and committed user-specific `xcuserdata/` before `.gitignore` rules applied.
- **Files:** `Aere Browser/.git/`, `Aere Browser/Aere Browser/`, `Aere Browser/Aere Browser.xcodeproj/`, `.gitignore`.
- **Fix:** Deleted `Aere Browser/.git`, moved the inner `Aere Browser` via a temporary name (`.tmp-aere-browser-src`), moved `Aere Browser.xcodeproj` up, `rmdir`-ed the empty wrapper, renamed `.tmp-aere-browser-src` back to `Aere Browser`, added `*.xcuserstate` alongside `xcuserdata/` in `.gitignore`, and committed cleanly on root `main` under the owner's identity.
- **Verification:** `git ls-files` lists zero `xcuserdata/`/`*.xcuserstate` paths; `find . -maxdepth 3 -name .git` returns only `./.git`; `xcodebuild -list -project "Aere Browser.xcodeproj"` succeeds.

### 2. Xcode `project.xcproj` JSON Format, `"membership-exceptions"`, Product Types & Shared Scheme
- **Area:** Xcode / Build System
- **Symptom:**
  1. Expecting a `project.pbxproj` fails (file does not exist); strict JSON parsers (`python3 -m json.tool`, `jq`) fail on `project.xcproj` due to trailing commas.
  2. Placing `Info.plist` and `Aere_Browser.entitlements` inside the folder-synchronized `Aere Browser/` directory without exclusions triggered `warning: The Copy Bundle Resources build phase contains this target's Info.plist file` and copied `Info.plist` into `Contents/Resources/`.
  3. Using `"ui-testing"` instead of `"bundle.ui-testing"` (or omitting `bundle.` on `"bundle.unit-test"`) fails product-type resolution; CLI `xcodebuild test` also requires a shared `.xcscheme` under `xcshareddata/xcschemes/`.
- **Root Cause:** Xcode 27.x defaults new projects to `project.xcproj` (JSON with trailing commas) using `"kind": "folder"` target membership, strips `"com.apple.product-type."` from `DarwinProductTypes.xcspec` (`"application"`, `"bundle.unit-test"`, `"bundle.ui-testing"`), and auto-bundles every file inside a `"kind": "folder"` directory unless excluded via `"membership-exceptions"`.
- **Files:** `Aere Browser.xcodeproj/project.xcproj`, `Aere Browser.xcodeproj/xcshareddata/xcschemes/Aere Browser.xcscheme`, `Aere Browser/Info.plist`, `Aere Browser/Aere_Browser.entitlements`.
- **Fix:** Added `"membership-exceptions"` excluding `Aere_Browser.entitlements` and `Info.plist` from target `Aere Browser`; used `"bundle.unit-test"` (`TEST_HOST` / `BUNDLE_LOADER`) for `Aere BrowserE2ETests` and `"bundle.ui-testing"` (`TEST_TARGET_NAME`) for `Aere BrowserUITests`; formatted with `xcprojformatter --update`; committed shared `Aere Browser.xcscheme` with `Aere BrowserE2ETests` enabled (`skipped = "NO"`) and `Aere BrowserUITests` skipped (`skipped = "YES"`).
- **Verification:** `xcodebuild build-for-testing` compiles all 3 targets with zero warnings; `Contents/Resources/` does not contain `Info.plist`.

### 3. `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` + `MEMBER_IMPORT_VISIBILITY` in Swift 5.0 Mode
- **Area:** Swift Concurrency / Build
- **Symptom:**
  1. Passing a non-escaping `condition: () -> Bool` into `@MainActor func waitUntil(...) async -> Bool` failed compilation with `error: escaping local function captures non-escaping value` under `-default-isolation=MainActor` + `NonisolatedNonsendingByDefault`.
  2. Stored `NWListener?` properties on `LocalHTTPFixtureServer` defaulted to `@MainActor`, triggering `main actor-isolated property can not be mutated/referenced from a nonisolated context` inside `nonisolated` start/stop/callback methods.
  3. Symbols previously available via transitive imports failed to resolve without explicit `import` statements.
- **Root Cause:** The project template sets `SWIFT_VERSION = 5.0` alongside `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, `SWIFT_APPROACHABLE_CONCURRENCY = YES`, and `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`.
- **Files:** `Aere Browser.xcodeproj/project.xcproj`, `Aere BrowserE2ETests/Harness/LocalHTTPFixtureServer.swift`, `Aere BrowserE2ETests/Harness/TestDriver.swift`, `Aere BrowserE2ETests/Harness/AereE2ETestCase.swift`.
- **Fix:** Marked async predicate parameters `@escaping` (`condition: @escaping () -> Bool`); moved all `LocalHTTPFixtureServer` mutable state inside a `private struct State: @unchecked Sendable` guarded by `OSAllocatedUnfairLock` with `nonisolated` methods and `@Sendable` `NWListener`/`NWConnection` callbacks; added explicit `import` declarations in every file.
- **Verification:** Clean `xcodebuild build-for-testing` with zero concurrency warnings or errors.

### 4. `async tearDown()` Deadlock on `continueAfterFailure = false` Under `MainActor` Isolation
- **Area:** E2E / XCTest
- **Symptom:** When a `@MainActor` `XCTestCase` used `override func tearDown() async throws` and `continueAfterFailure = false`, an intentional `XCTAssertEqual` failure inside an `async` test method caused the host process to hang indefinitely. Sampling the stalled process showed the main thread blocked in `-[XCTestCase _interruptTest] -> -[XCTestCase _performTearDownSequenceWithSelector:...] -> +[XCTWaiter _synchronouslyWaitForTimeInterval:]` waiting for the `async` `tearDown` Task to resume on `MainActor`, while `MainActor` was blocked inside the interrupted test frame.
- **Root Cause:** `XCTestCase` runs synchronous Objective-C tearDown dispatch (`_synchronouslyWaitForTimeInterval:`) when interrupting a failing test (`continueAfterFailure = false`), which deadlocks if `tearDown()` requires hopping back onto an already-occupied `MainActor`.
- **Files:** `Aere BrowserE2ETests/Harness/AereE2ETestCase.swift`, `Aere BrowserUITests/Harness/AereUITestCase.swift`.
- **Fix:** Switched `AereE2ETestCase` and `AereUITestCase` from `setUp() async throws` / `tearDown() async throws` to synchronous `setUpWithError() throws` / `tearDownWithError() throws`.
- **Verification:** Tests start, fail fast (when assertions fail), and tear down cleanly without hanging.

### 5. SwiftUI `WindowGroup` Pre-Populating `window.identifier` & `.accessory` vs `.prohibited` Activation Policy
- **Area:** AppKit / SwiftUI / E2E
- **Symptom:**
  1. Checking `if window.identifier == nil` inside `WindowAccessor` skipped setting `"aere.mainWindow"` because SwiftUI had already pre-populated `window.identifier` with `"SwiftUI.WindowGroup<Aere_Browser.ContentView>-1-AppWindow-1"`.
  2. Setting `NSApp.setActivationPolicy(.prohibited)` suppresses GUI window creation altogether, whereas default `.regular` shows a Dock icon and can steal foreground focus during test runs.
- **Root Cause:** SwiftUI assigns an internal `WindowGroup` identifier before `NSView.viewDidMoveToWindow()` fires, and AppKit forbids window display under `.prohibited`.
- **Files:** `Aere Browser/Aere_BrowserApp.swift`, `Aere Browser/ContentView.swift`.
- **Fix:** Unconditionally assigned `window.identifier = NSUserInterfaceItemIdentifier("aere.mainWindow")` and `window.setAccessibilityIdentifier("aere.mainWindow")` inside `AereAppController.configureMainWindow(_:)`. Used `NSApp.setActivationPolicy(.accessory)` paired with `window.orderBack(nil)`, `NSApp.deactivate()`, and `NSApplication.didBecomeActiveNotification` / `NSWindow.didBecomeKeyNotification` observers so `NSApp.isActive == false` and `window.isKeyWindow == false` while keeping a real live `NSWindow` backing store.
- **Verification:** `FoundationSmokeE2ETests` verifies `NSApp.activationPolicy() == .accessory`, `!NSApp.isActive`, `!mainWindow.isKeyWindow`, `mainWindow.identifier?.rawValue == "aere.mainWindow"`, and valid off-screen `NSBitmapImageRep` capture.

### 6. macOS 26+ SwiftUI `WebView`/`WebPage` API Gaps & `WKWebView` Platform Quirks
- **Area:** WebKit / SDK
- **Symptom / Finding:**
  1. SwiftUI `WebView`/`WebPage` (`_WebKit_SwiftUI`) lacks `interactionState`, `createWebViewWithConfiguration`, `find(_:configuration:)`, `WKDownloadDelegate`, `pageZoom`, `obscuredContentInsets`, and `WKWebExtensionTab.webView(for:)`.
  2. `MACOSX_DEPLOYMENT_TARGET` defaulted to `27.2` in the template while targeting `macOS 26.0+`; newer SDK methods like `WKWebView.load(_ url: URL)` are `@available(macOS 27.0, *)`.
  3. `WKWebViewConfiguration.allowsPictureInPictureMediaPlayback` is iOS-only (`#if TARGET_OS_IPHONE`), and macOS `WKWebView` has `closeAllMediaPresentations()` to exit PiP but no public `enterPictureInPicture()`.
  4. `WKUserContentController` provides `addUserScript(_:)` and `removeAllUserScripts()` with no single-script removal.
  5. `WKWebsiteDataStore(forIdentifier:)` throws an Objective-C `NSInvalidArgumentException` on an all-zero UUID, and `removeDataStore(forIdentifier:)` fails if any `WKWebView` still holds the store.
- **Root Cause:** Verified directly against `WebKit.framework/Headers/*.h`, `WebKit.swiftinterface`, and `_WebKit_SwiftUI.swiftinterface` in `MacOSX27.3.sdk`.
- **Fix:** Use AppKit `WKWebView` behind `TabEngine`; set `MACOSX_DEPLOYMENT_TARGET = 26.0` and use `load(URLRequest(url:))` (guarding 27.0+ APIs with `#available`); rebuild scripts or use an isolated `WKContentWorld` message bridge for Boosts; generate non-zero `UUID()`s and tear down `WKWebView`s before deleting Profiles; trigger PiP via JS (`requestPictureInPicture()`) on user gesture.

### 7. App Sandbox Blocking Loopback `NWListener` Tests & Host `XCUITest` Automation Mode Lockout
- **Area:** Entitlements / E2E
- **Symptom / Finding:**
  1. Template `project.xcproj` shipped with `ENABLE_APP_SANDBOX = YES` and no `.entitlements` / `com.apple.security.network.client`, blocking outbound network and `127.0.0.1` loopback HTTP fixtures in `WKWebView`.
  2. Running `XCUITest` (`Aere BrowserUITests`) invokes macOS Automation Mode (`xcrun automationmodetool` / `DevToolsSecurity`), locking out the user's desktop, mouse, and keyboard during test execution.
- **Root Cause:** Xcode's macOS app template enables App Sandbox without network entitlements by default, and `XCUITest` requires desktop-hijacking Automation Mode on macOS.
- **Fix:** Set `ENABLE_APP_SANDBOX = NO` and keep `ENABLE_HARDENED_RUNTIME = YES` with explicit TCC usage strings in `Info.plist`. Switched continuous automated E2E verification to non-intrusive App-Hosted `Aere BrowserE2ETests` (`TEST_HOST`), keeping `Aere BrowserUITests` strictly compile-only (`skipped = "YES"` in `Aere Browser.xcscheme`) unless explicitly authorized by the user.
- **Verification:** `xcodebuild test -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" -only-testing:"Aere BrowserE2ETests"` executes silently without triggering Automation Mode or stealing desktop focus.

### 8. `TEST_HOST` Multi-Session `NSWindow` Lifecycle, SQLite Teardown & In-Process `NSHostingView` Accessibility
- **Area:** AppKit / SwiftUI / SwiftData / E2E
- **Symptom:**
  1. Adding a `WKWebView` directly to `NSHostingController.view` logged `[SwiftUI] Adding 'WKWebView' as a subview of NSHostingController.view is not supported`.
  2. Wrapping `NSHostingController` inside a plain `containerVC.view = commonContainer` without `preferredContentSize` shrank `commonContainer.bounds` to `(0, 0)`, breaking `bitmapImageRepForCachingDisplay` and layout.
  3. Calling `orderBack(nil)` across all `NSApp.windows` revived previously closed/ordered-out windows (`contentView == nil`) from earlier tests in the same `TEST_HOST` process.
  4. Deleting `/tmp/aere-uitest-<uuid>/` while SwiftData/CoreData still held open SQLite/WAL descriptors or background persistent-history tasks logged `BUG IN CLIENT OF libsqlite3.dylib: database integrity compromised by API violation: vnode unlinked while in use`, `CoreData: error: (6922) I/O error ... SQLite error code:6922`, and `NSSQLPersistentHistoryChangeRequestContext ... unable to open database file`.
  5. In-process `accessibilityChildren()` on `NSHostingView` does not materialize pure SwiftUI `AccessibilityNode`s without an external Accessibility client (`AXEnhancedUserInterface`).
- **Root Cause:** AppKit retains closed windows in `NSApp.windows` briefly, `orderBack(nil)` makes an ordered-out window visible again, `NSViewController` sizes its window to `preferredContentSize` when `translatesAutoresizingMaskIntoConstraints` views have no constraints, `modelContainer.erase()` triggered CoreData persistent-history work against a store directory about to be deleted, and `TestDriver`'s `accessibilityChildren()` / `performClick` / `captureBitmap` traversals placed autoreleased `NSButton` -> `Coordinator` -> `ContentView` -> `ModelContext` -> `ModelContainer` references into `XCTest`'s outer autoreleasepool, preventing `ModelContainer` deallocation until after `teardownTestSession` unlinked the directory.
- **Files:** `Aere Browser/Aere_BrowserApp.swift`, `Aere Browser/ContentView.swift`, `Aere BrowserE2ETests/Harness/TestDriver.swift`.
- **Fix:**
  1. Host `NSHostingController` as a child of a plain `NSViewController` (`preferredContentSize = contentFrame.size`, `window.setContentSize(contentFrame.size)`) so `window.contentView` is a plain `NSView` common superview above `NSHostingController.view`.
  2. Track `activeMainWindow` explicitly on `AereAppController`, clear `identifier`/`accessibilityIdentifier` on `teardownTestSession`, and only call `orderBack(nil)` on windows where `window.isVisible` is already true.
  3. Wrap `startTestSession` and `TestDriver` AppKit/accessibility/bitmap traversals in `autoreleasepool`, evict `hostingController.rootView = AnyView(EmptyView())` + `layoutSubtreeIfNeeded()` and clear `firstResponder` before detaching windows, omit `modelContainer.erase()` before deleting `previousRoot`, swap `modelContainer = Self.makeInMemoryModelContainer()`, and drain `RunLoop.current` until `weakContainer == nil` before calling `FileManager.default.removeItem(at: previousRoot)`.
  4. Expose AppKit `NSView` controls (`NSButton`, `NSTextField`, or `NSViewRepresentable` anchors) for in-process `TestDriver` accessibility queries and clicks.
- **Verification:** `xcodebuild test -project "Aere Browser.xcodeproj" -scheme "Aere Browser" -destination "platform=macOS" -only-testing:"Aere BrowserE2ETests"` executes 3/3 `FoundationSmokeE2ETests` with zero `vnode unlinked`, zero `CoreData: error`, and zero `SQLite error` messages.

### 9. E2E Harness Isolation, `XCTestConfigurationFilePath` Preservation, HTTP `Content-Length` Framing & Loopback Binding
- **Area:** E2E Harness / Networking / Swift 6 Concurrency
- **Symptom / Finding:**
  1. `AereE2ETestCase.startSession` built `mergedEnv` without preserving `XCTestConfigurationFilePath`, flipping `AereLaunchOptions.isXCTestHost` from `true` to `false` inside `TEST_HOST`, invalidating `WindowGroup` and bypassing the `didBecomeKeyNotification` guard in `AereAppDelegate` (and leaving `WindowAccessor` callbacks unguarded).
  2. Two `/tmp/aere-uitest-*` directories and `~/Library/Preferences/com.sanskarthapa.Aere-Browser.uitest.*.plist` files leaked per `xcodebuild test` run: (a) `TEST_HOST` bootstrap created an initial `/tmp/aere-uitest-<UUID_0>/` store and plist before `startTestSession`, (b) `relaunchSession(storageID:)` skipped deleting the prior unrelated ephemeral directory whenever `storageID != nil`, and (c) `UserDefaults.removePersistentDomain(forName:)` left behind 42/74-byte `.plist` files on disk. Additionally, `--ui-testing-storage-id=` accepted unvalidated strings (`../../evil`) against unstandardized `previousRoot.path`.
  3. `LocalHTTPFixtureServer.receiveHTTPRequest` responded and cancelled `NWConnection` immediately after `\r\n\r\n` without draining `Content-Length` body bytes (causing `NSURLErrorDomain -1005` / `EPIPE` on multi-chunk `POST` bodies), and `.secondary` (`localhost`) omitted `requiredLocalEndpoint`, binding wildcard `*:port`.
  4. `TestDriver.waitForCondition` called `RunLoop.current.run(mode:before:)` inside a helper invoked from an `async` context (`NS_SWIFT_UNAVAILABLE_FROM_ASYNC`).
- **Files:** `Aere Browser/Aere_BrowserApp.swift`, `Aere BrowserE2ETests/Harness/AereE2ETestCase.swift`, `Aere BrowserE2ETests/Harness/TestDriver.swift`, `Aere BrowserE2ETests/Harness/LocalHTTPFixtureServer.swift`, `Aere BrowserUITests/Harness/LocalHTTPFixtureServer.swift`, `Aere BrowserE2ETests/Smoke/FoundationSmokeE2ETests.swift`.
- **Fix:**
  1. Preserve `XCTestConfigurationFilePath` in `AereE2ETestCase.startSession` and fall back to `ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"]` in `AereLaunchOptions.parse`; guard `configureMainWindow(_:)` with `guard !launchOptions.isXCTestHost || window === activeMainWindow else { return }`.
  2. Skip directory creation and `UserDefaults` writes during `TEST_HOST` bootstrap (`AereAppController.init()` uses `makeInMemoryModelContainer()` when `isXCTestHost`); in `relaunchSession(storageID:)`, only preserve storage when `activeSessionStorageRoot?.lastPathComponent == "aere-uitest-\(storageID!.uuidString)"`; clear suite keys via `CFPreferencesSetValue(..., nil, ...)` + `CFPreferencesSynchronize` and delete `~/Library/Preferences/<suite>.plist` (avoiding `removePersistentDomain(forName:)`, which writes an empty 42-byte `{}` plist via `cfprefsd`); validate `--ui-testing-storage-id=` against `[A-Za-z0-9_-]+` (rejecting `/` and `..`) and verify `previousRoot.standardizedFileURL.path.hasPrefix("/tmp/aere-uitest-")`.
  3. Parse `Content-Length` in `LocalHTTPFixtureServer` and accumulate bytes until `headerEndOffset + contentLength` before routing/responding/cancelling (recording `body: Data`), and bind `.secondary` to `.ipv6(.loopback)` (`[::1]:0`).
  4. Replace `pumpRunLoopOnce()` in `TestDriver.waitForCondition` with `await Task.yield()` + `try? await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))`.
- **Verification:** `FoundationSmokeE2ETests` verifies `isXCTestHost == true`, 1 MB multi-chunk `POST` on both `127.0.0.1` and `localhost`, and `storageID` sanitization; `lsof` confirms loopback-only `127.0.0.1` + `[::1]` listeners; post-test checks confirm 0 `/tmp/aere-uitest-*` directories and 0 `com.sanskarthapa.Aere-Browser.uitest.*.plist` files remain.


---

## M2 Logo & Design System Findings

### 10. `NSBitmapImageRep.colorAt(x:y:)` Mislabels Captured Pixels (Colours Read Back Desaturated)
- **Area:** E2E Harness / Colour Management
- **Symptom:** The logo's red cursor (`#C92A2A`) captured with `cacheDisplay(in:to:)` read back as roughly `#C74F42` (sRGB 0.78, 0.31, 0.26), so a "has red pixels" assertion found 0 %. Ink (neutral grey) passed, which hid the problem in M1's luminance checks.
- **Root Cause:** `bitmapImageRepForCachingDisplay(in:)` creates a rep in the display's colour space (here "Color LCD" / Display P3) and stores correct display values (0.725, 0.227, 0.200). But `colorAt(x:y:)` returns an `NSColor` tagged as *generic calibrated RGB*, not the rep's `colorSpace`, so `.usingColorSpace(.sRGB)` converts from the wrong profile. Reproduced outside the app with a 50 × 50 view filled with sRGB `#C92A2A`, layer-backed or not.
- **Files:** `Aere BrowserE2ETests/Harness/TestDriver.swift`, `Aere BrowserE2ETests/Smoke/DesignSystemSmokeE2ETests.swift`.
- **Fix:** `TestDriver.srgbColor(in:x:y:)` reads the raw components from `colorAt` and rebuilds the colour with `NSColor(colorSpace: bitmap.colorSpace, components:count:)` before converting to sRGB. `averageRelativeLuminance` and `pixelDiffRatio` use it too. Never call `colorAt(...)?.usingColorSpace(.sRGB)` directly in tests.
- **Verification:** Logo test finds ≥ 1 % `#C92A2A`-range pixels; bezel test reads the blue Space ring as blue.

### 11. Debug Builds Ship a Thinned `AppIcon.icns` (256 px Max)
- **History (2026-12-26):** The icon is an `.icon` file now, not a set of ten PNGs. Its `.icns` still stops at 256 px, in Release too, and `Assets.car` still has the 1024 px one, which is what the test looks for.
- **Area:** Asset Catalog / Packaging
- **Symptom:** A test loading `Contents/Resources/AppIcon.icns` found only 16–256 px images even though all 10 PNG slots (up to 1024 px) were in the asset catalog.
- **Root Cause:** In Debug, `actool` writes a reduced standalone `.icns`; the complete set lives in `Assets.car` (confirmed with `xcrun assetutil --info …/Assets.car`, which lists `icon_512x512@2x.png` at 1024 px).
- **Fix:** Tests check `NSImage(named: "AppIcon")` (backed by `Assets.car`) for 16, 32, 64, 128, 256, 512 and 1024 px representations and render the 1024 px rep to check brand colours.

### 12. Visual Tests Must Pin the Appearance
- **Area:** E2E Tests
- **Symptom:** The logo "has ink" assertion saw 0 % dark pixels on the developer's machine.
- **Root Cause:** The Mac was in Dark Mode, so the session inherited `darkAqua` and the ink was chalk (`#F2F0E8`). Tests passed or failed depending on the host's appearance.
- **Fix:** Any test that asserts on colours relaunches with `-AppleInterfaceStyle Light` (or `Dark`) via `relaunchSession(storageID: nil, arguments: [...])`. `startTestSession` resets `NSApp.appearance` to `nil` when no style is passed, so one test's choice can't leak into the next.

### 13. Animating Views Under the Test Host: Occlusion and When Time Is Sampled
- **Area:** Motion / E2E
- **Finding:** `AereBrowserMarkView` pauses its display link when its window is occluded (battery). Test-host windows are ordered *behind* the user's apps on purpose, so they are reported as occluded and would never animate; and a display link that renders frames into the layer is invisible to `cacheDisplay`, which calls `draw(_:)` directly.
- **Fix:** (1) The occlusion check is skipped when `AereLaunchOptions.current.isXCTestHost`. (2) The display link only sets `needsDisplay`; the animation time is computed inside `draw(_:)` from `CACurrentMediaTime() - startTime`, so each `cacheDisplay` call renders the frame for "now". Two captures 450 ms apart differ while animating and are identical under `--reduce-motion`.

### 14. Sharing One Swift File Between the App and a Command-Line Generator
- **Area:** Tooling / Swift Concurrency
- **Finding:** `swift tools/make-aere-browser-icon.swift` can only compile one file, but the icon generator must reuse the app's `AereBrowserMarkGeometry.swift` so the icon and in-app mark stay identical. With several files, top-level code is only allowed in `main.swift`.
- **Fix:** `tools/make-aere-browser-icon.sh` runs `xcrun swiftc -parse-as-library tools/make-aere-browser-icon.swift "Aere Browser/Design/AereBrowserMarkGeometry.swift"` and the generator uses `@main struct MakeAereBrowserIcon`. The shared file imports only CoreGraphics/Foundation and is declared `nonisolated enum`, which is required in the app (default `MainActor` isolation) and harmless in the standalone build. SourceKit in the editor shows "Cannot find type 'AereBrowserMarkGeometry'" / "'main' attribute cannot be used…" for the generator because it indexes the file alone; the real build is clean.

### 15. `Shape` Conformances Under Default `MainActor` Isolation
- **Area:** Swift Concurrency
- **Finding:** With `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, an unannotated `struct Foo: Shape` becomes a main-actor type. `Shape` is `Sendable` and SwiftUI may call `path(in:)` off the main actor during animation, so the ported Aere shapes (`ScribbleRoughRect`, `ScribbleZigzag`, `ScribbleWipeShape`, …) and the pure helpers (`ScribbleNoise`, `ScribblePen`, `ScribbleEase`, `AereTheme`, `SpaceTheme`) are declared `nonisolated`. Caches that mutate state (`ScribbleTexture.cache`) stay main-actor (default) and are only touched from views.

---

## M3 Browser Shell Findings

### 16. Hidden Standard Window Buttons Make `performClose:` / `performMiniaturize:` / `performZoom:` Beep
- **Area:** AppKit window chrome
- **Symptom:** Pressing the Scribble close button beeped, and the window stayed open. Minimise did the same.
- **Root Cause:** `NSWindow.perform*` simulates a click on the matching *standard* button. `BrowserWindow` hides those buttons (`standardWindowButton(_:)?.isHidden = true`) so it can draw its own. With no visible button there is nothing to click, so AppKit beeps and does nothing.
- **Fix:** `TrafficLightButton.performWindowAction` calls the real operations:
  - close: asks `window.delegate?.windowShouldClose(_:)`, then calls `close()`;
  - minimise: `miniaturize(nil)`;
  - zoom: `zoom(nil)`, or `toggleFullScreen(nil)` when ⌥ is held.
- **Rule:** never route custom traffic lights through `perform*` while the standard buttons are hidden.

### 17. `TestDriver.pressElement` Re-Showed a Window the Press Had Just Closed
- **Area:** E2E harness
- **Symptom:** After pressing `aere.closeWindowButton`, the window was still in `NSApp.windows` and was visible again.
- **Root Cause:** After every press, `TestDriver.enforceNonIntrusive` called `orderBack(nil)` on the window so it stayed behind the user's apps. `orderBack` on a window that is ordered out puts it back on screen.
- **Fix:** `enforceNonIntrusive` only calls `orderBack` when `window.isVisible`. This is the same rule as M1 lesson 8 in `AereAppController`, now applied in the driver.

### 18. Occluded Test-Host Windows Run AppKit Animations Extremely Slowly (Zoom Took ~73 s)
- **Area:** E2E / AppKit animation
- **Symptom:** `window.zoom(nil)` in the traffic-light test blocked for about 73 s.
- **Root Cause:** The test host keeps its windows behind other apps, so they are fully occluded. AppKit's synchronous frame animation (`zoom`, `setFrame(_:display:animate:true)`) is driven by display refreshes that an occluded window barely gets.
- **Fix:**
  - Under the XCTest host, `BrowserWindowController` sets `window.animationBehavior = .none`.
  - `BrowserWindow.zoom(_:)` is overridden to switch instantly between the saved frame and `screen.visibleFrame` (`setFrame(…, display: true, animate: false)`).
  - Outside tests the system zoom is used unchanged.
- **Remaining quirk:** once a window has been zoomed to screen size while occluded, the *next* synchronous display of a control on it stalls for about 8 s in WindowServer.
  - The traffic-light test restores the frame with `setFrame` before it presses anything else.
  - The test that runs next (sidebar) still takes about 8.7 s in the full suite, against 0.47 s on its own.
  - This only costs time; nothing fails. Avoid making test windows screen-sized.
- **Update (M4):** the real cause of both the ~73 s zoom and the ~8 s follow-up stall was the checker-shadow drawing, not the frame animation. See #25. With `fillChecker` drawing a tiled image, the traffic-light test takes 0.4 s and the sidebar test that follows takes 0.57 s in the full suite.

### 19. `_killWebContentProcess` Doesn't Exercise the Crash Path; SIGKILL Does
- **Area:** WebKit / E2E
- **Symptom:** `webViewWebContentProcessDidTerminate(_:)` was never called after the private `_killWebContentProcess` selector. WebKit logged the termination as "requested by client", so no crash UI appeared.
- **Root Cause:** WebKit treats a client-requested termination differently from a real crash. It is not reported as a crash to the navigation delegate in the same way.
- **Fix:**
  - The crash test reads each tab's WebContent PID with `value(forKey: "_webProcessIdentifier")`.
  - It asserts that two tabs have **different** PIDs (WebKit uses a process per site here, so killing one tab's process can't take down the other).
  - It then sends `kill(pid, SIGKILL)`.
  - The delegate fires, `TabWebState.isCrashed` becomes true, the banner shows in that tab only, the other tab still evaluates JS, and "Reload Page" recovers.
- **Scope:** private KVC keys are used in tests only, never in the app.

### 20. `@Observable` Setters Notify Even When the Value Is Unchanged
- **Area:** Observation / performance
- **Finding:** The Observation macro's generated setter calls `withMutation` on every assignment; it does not compare old and new values. KVO for `estimatedProgress` / `isLoading` / `title` repeats values often, so writing each callback straight into `TabWebState` would re-run every `ObservationLoop` watching that property — the tab row, header and address pill — at progress-tick rate.
- **Fix:** every KVO sync in `WebKitTab` goes through `assign(_ keyPath:_ value:)`, which writes only when `state[keyPath: keyPath] != value`.
- **Rule:** never assign unconditionally into an `@Observable` from a high-frequency source.

### 21. Driving Web Pages from Tests with `evaluateJavaScript`
- **Area:** E2E / WebKit
- **Findings:**
  1. **Blocking dialogs.** `evaluateJavaScript("button.click()")` on a button that calls `alert` / `confirm` / `prompt` doesn't return until the dialog is answered. The test would wait forever for a reply it is meant to send.
     - **Fix:** the dialog test clicks through `setTimeout(function () { el.click(); }, 0); 0`. The script returns at once, and the dialog then shows up as `TabWebState.pendingPrompt`.
  2. **User gesture.** Script run through `evaluateJavaScript` is treated as user-initiated. A `.click()` on a link arrives as a `.linkActivated` navigation, and `window.open` isn't blocked as an unrequested popup. Popup and `target=_blank` tests therefore follow the same path as a real click.
     - **Limit:** for the same reason these tests can't show that *script-initiated* navigations are refused. The rule that external schemes need a user action is tested with an address typed into the Command Bar (`userInitiatedURL`).
  3. **End scripts with `; 0`.** A script whose last value is `undefined` (e.g. `.click()` or `.focus()`) or not serialisable (a DOM element) makes Swift's async `evaluateJavaScript` throw ("unsupported type"), because its result is non-optional `Any`. Scripts used only for their side effects end with `; 0`.

### 22. A Transparent Sidebar Captured as Black
- **Area:** E2E bitmap capture / drawing
- **Symptom:** In light mode the sidebar's captured region had a luminance of about 0.05.
- **Root Cause:** `cacheDisplay(in:to:)` on a subview renders only that subview and its children into a fresh bitmap. A view that doesn't draw its own background leaves transparent pixels, and those read back as black. The paper was being drawn by the parent (`BrowserRootView`).
- **Fix:** `SidebarView` is opaque (`isOpaque = true`) and draws its own paper with `ScribbleTexture.fillPaper(…, phase:)`. The dot-grid phase is computed from its position in the root view, so the dots stay continuous across the boundary with no visible seam.

### 23. `MemberImportVisibility` and `ScribblePen` Paths
- **Area:** Build
- **Symptom:** "Property 'cgPath' is not available due to missing import of defining module 'SwiftUI'" in new AppKit shell files.
- **Root Cause:** `ScribblePen` returns SwiftUI `Path`. With `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY = YES`, a file can only use `Path.cgPath` if it imports SwiftUI itself, even when another file in the module already does.
- **Fix:** every AppKit file that draws with `ScribblePen` imports `SwiftUI` alongside `AppKit`.

### 24. Comparing Loaded URLs in Tests
- **Area:** E2E
- **Symptom:** The Foundation external-URL test failed: `http://127.0.0.1:PORT` ≠ `http://127.0.0.1:PORT/`.
- **Root Cause:** WebKit normalises an empty path to `/`.
- **Fix:** tests wait for the page title (`Aere Fixture Home`) or compare `url.path`, never raw URL strings.

---

## M4 Persistence, Profiles & Spaces Findings

### 25. Checker Shadows Drawn as Thousands of Rects Stalled Rendering for Over a Minute
- **Area:** CoreGraphics / CoreAnimation
- **Symptom:** After `zoom` made the test window screen-sized, the next display of the window blocked the main thread for about 76 s.
- **Root Cause:** `ScribbleTexture.fillChecker` added one `CGRect` per checker cell to a path and filled it. A card shadow the size of a zoomed window has tens of thousands of cells. When the layer's drawing is turned into a CoreAnimation shape, the rects are unioned, and that cost grows roughly quadratically with the number of rects.
- **Fix:**
  - `fillChecker` clips to the area and draws the cached 2×2-cell `checker` tile once, with `ctx.draw(tile, in:byTiling: true)`.
  - The tile origin snaps to the user-space grid (`floor(minX / 2cell) · 2cell`), so shadows don't crawl as their views move.
  - Cells smaller than 2 device pixels still fall back to a 50 % alpha fill.
- **Rule:** never build a path whose element count grows with the view's area. Tile an image instead.

### 26. `WKWebsiteDataStore(forIdentifier:)` Writes Outside the Test Sandbox
- **Area:** WebKit / E2E isolation
- **Symptom:** After a test run, `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/` held one directory per test profile. `--ui-testing` redirects only our own files to `/tmp`.
- **Root Cause:** WebKit chooses the location of identifier-based stores itself. No API lets the app place them under `/tmp`.
- **Fix:**
  - `WebKitTabEngine.instantiatedDataStoreIDs` records every identifier this process opened.
  - Session teardown runs `workspace.shutdown()` and `store.close()`, then removes exactly those stores with `WKWebsiteDataStore.remove(forIdentifier:)`. It spins the run loop for up to 5 s each.
  - Stores that can't be removed yet go into `pendingTestDataStoreRemovals`, which the class-level `AereE2ETestCase.tearDown()` retries.
- **Check:** after a full run, `ls ~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/` must be empty.

### 27. "Data Store Is in Use": Web Views and Autoreleased Store References Outlive `close()`
- **Area:** WebKit
- **Symptom:** `remove(forIdentifier:)` failed with "Data store is in use" right after the profile's tabs were closed.
- **Root Cause:** WebKit refuses while any `WKWebView` or `WKWebsiteDataStore` object for that identifier is alive. Several things kept one alive past `close()`:
  - a `WKWebView` is released a run-loop turn after it is removed from its superview;
  - the engine's per-profile cache held the store;
  - test helpers that read `webView.configuration.websiteDataStore` left autoreleased references in the current pool.
- **Fix:**
  - `deleteProfile` closes the tabs and notifies the windows first, so the views are unhosted.
  - `removeWebsiteData` drops the cached store (`releaseProfile`), then retries every 0.25 s up to 20 times.
  - Test helpers that touch a data store wrap the access in `autoreleasepool { }`.

### 28. `WKWebsiteDataStore.remove(forIdentifier:)` Crashes if It Is the First WebKit Call
- **Area:** WebKit
- **Symptom:** The test process crashed with SIGSEGV in `removeDataStoreWithIdentifierImpl` when teardown removed a profile's store before any `WKWebView` had been created in the process. For example, running a single test class whose first session never loaded a page.
- **Root Cause:** The removal path uses WebKit's main `RunLoop` singleton, which is set up when the first web view or process pool is created. Called first, it dereferences null.
- **Fix:** `WebKitTabEngine.ensureWebKitInitialized()` creates one throwaway `WKWebView` (with a non-persistent store) once per process before any removal. Teardown also only removes stores this process actually instantiated (#26), never ids it merely read from the database.

### 29. `NSView` Sections Without `isFlipped` Stacked Rows Bottom-Up
- **Area:** AppKit layout
- **Symptom:** After the sidebar was split into Favorites, Pinned and Today sections, the restored-sidebar snapshot showed each section's rows in the wrong vertical order and position.
- **Root Cause:** The section containers were plain `NSView`s. Their y-axis points up, but `layout()` placed rows from y = 0 downward, as in the flipped sidebar.
- **Fix:** every container that lays out top-to-bottom is a `FlippedView` (`isFlipped = true`). `aere.pinnedSection` and `aere.todaySection` are now `FlippedView`s.

### 30. Restored Tabs Lost Their Titles When the Web View Reported an Empty Title
- **Area:** Engine / session restore
- **Symptom:** A woken restored tab, or a rehydrated hibernated tab, briefly showed an empty sidebar row, and sometimes kept it.
- **Root Cause:** A new `WKWebView` reports `title == ""` until the restored page commits. `syncState` copied that empty title over the title saved in the database.
- **Fix:** `WebKitTab.syncState` keeps the known title while the web view has no URL yet or still shows the same URL (`sameDocument`). An empty title only replaces the saved one after a navigation to a different URL.

### 31. Command Bar Selection Carried Over Between Unrelated Result Lists
- **Area:** Command Bar
- **Symptom:** Typing after opening ⌘T with tabs listed left the highlight on row 1 instead of row 0, so Return opened the wrong row.
- **Root Cause:** `render` always kept `selectedIndex` (clamped) so that history merging in would not move the highlight. It also kept it when the text changed and the list was entirely different.
- **Fix:** `render(_:keepingSelection:)`. Only the asynchronous history merge passes `true`. Every keystroke resets the selection to 0.

### 32. Idle Clocks Must Start When You Leave a Tab
- **Area:** Hibernation / archive
- **Finding:** `lastActiveAt` was set only when a tab was selected. A tab read for 40 minutes therefore became eligible for hibernation (default 30 min) the moment you switched away, because its clock had started when you opened it.
- **Fix:** `WindowTabs.noteLeavingSelection()` bumps the outgoing tab's `lastActiveAt` when the selection moves: another tab, another Space, or the window being closed or detached.


## Logo ("Window") Findings

### 33. A Growing Loop Animation Collided With the Window Frame
- **Area:** `AereBrowserMark` loading / hero motion
- **Symptom:** The first ripple scaled each traffic-light loop up to 1.45×. The leftmost loop (radius 54, foot at x 262) then crossed the top edge of the frame, and the loops touched each other.
- **Fix:** `ripple(p, amount)` returns `1 − amount·max(0, sin(p − 0.9i))`, so the loops only shrink (down to 0.55× while loading, 0.6× in the hero). The geometry test checks that the loops clear the top edge, the left edge and each other at rest; at smaller scales they can only move further away.

### 34. Framing Must Not Depend on the Animated Shape
- **Area:** `AereBrowserMarkGeometry.drawingBounds(small:)`
- **Finding:** If the bounds are taken from the current frame's points, the mark rescales and jumps while the cursor slides or the loops change size.
- **Fix:** `drawingBounds` is a constant: the frame outset by half the stroke, joined with the cursor at both ends of its travel (0 and 1), plus the shadow offset for the display cut.

### 35. The Hero Animation Started on an Empty Card
- **Area:** Start page hero mark
- **Symptom:** The hero timeline began with the draw-on, so the first frames (and every E2E snapshot taken soon after launch) showed only the red cursor on blank paper.
- **Fix:** The hero clock is offset by +6.5 s (`local = (t + 6.5) mod 8.4`). The mark opens fully drawn, fades, and then redraws.

## M5 (Split View, Peek, Little Arc, Daily Chrome, Media)

### 36. Clicks Never Reached a `WKWebView` (or Divider) in the Test Host
- **Area:** E2E harness / AppKit event routing
- **Symptom:** A real `NSEvent` ⇧-click sent with `window.sendEvent` never reached the page. Divider drags did nothing, and backdrop clicks didn't dismiss the overlay. `window.makeKey()` made no difference.
- **Root Cause:** The test host is an accessory app that is never active, so AppKit treats every click as a *first click* on an inactive window. It only delivers that click to views whose `acceptsFirstMouse(for:)` returns true. `WKWebView` returns false; plain `NSView`s default to false.
- **Fix:**
  - Our own drag and dismiss surfaces (`SplitDividerView`, `OverlayView`) return `true` from `acceptsFirstMouse`. Clicking a divider or the dim backdrop of an inactive window should work in a real launch too.
  - For web content, the new helper `TestDriver.clickDirectly(_:at:modifiers:)` calls `view.mouseDown(with:)` / `mouseUp(with:)` on the hit view directly. These are real `NSEvent`s with real modifier flags, minus AppKit's activation gate.

### 37. WebKit Drops the Modifier Keys of Script-Dispatched Clicks
- **Area:** Peek / WebKit
- **Symptom:** A test that called `el.dispatchEvent(new MouseEvent('click', {shiftKey: true}))` got `WKNavigationAction.modifierFlags == []`, so the link navigated instead of opening Peek.
- **Root Cause:** WebKit only passes modifier flags from trusted (user-generated) events to the navigation action. A page can't forge ⇧, ⌘ or ⌥ on a click.
- **Fix:** Peek reads `modifierFlags`, which is safe: a page can't open a Peek by itself. The test now uses a real ⇧-click (`clickDirectly`, #36), and the synthetic click stays as a *negative* test (it must not Peek).

### 38. Overlay and Divider Hit-Testing Needs `acceptsFirstMouse` Too
- **Area:** AppKit
- **Symptom:** In a real window that was not key, the first click on the Peek backdrop or a split divider only activated the window. A second click was needed.
- **Root Cause:** Same mechanism as #36: the first click into an inactive window goes only to views that accept first mouse.
- **Fix:** `OverlayView` (backdrop) and `SplitDividerView` override `acceptsFirstMouse(for:) → true`.

### 39. `WKFindResult` Has No Match Count
- **Area:** Find in page
- **Symptom:** The find bar needed "N of M", but `WKWebView.find(_:configuration:)` only returns `matchFound`.
- **Root Cause:** WebKit's count API (`_countStringMatches`) is private. The public API finds and highlights one match at a time.
- **Fix:**
  - The total comes from a script in Aere's content world that counts non-overlapping occurrences in `document.body.innerText`, lower-cased unless "Match Case" is on.
  - The current index is tracked natively as next/previous wraps.
  - A generation counter discards results from earlier keystrokes.
  - Text hidden from `innerText` (`display:none`) isn't counted. That matches what `find` can highlight.

### 40. Failing Tests Leaked Website Data Stores
- **Area:** E2E isolation
- **Symptom:** After a run with failures, `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/` held up to nine UUID directories.
- **Root Cause:** A test that failed midway (with `continueAfterFailure = false`) could leave web views alive past `teardownSession`. For example, a Peek or Little Arc tab was still hosted, or a debug test left a video in PiP. `remove(forIdentifier:)` then reported "in use" (#27) and gave up after its retries.
- **Fix:**
  - Session teardown now closes every Little Arc panel.
  - `AereE2ETestCase.tearDown()` (class level) sweeps every id in `WebKitTabEngine.instantiatedDataStoreIDs` whose directory still exists, after all sessions are closed.
  - Directories left by earlier aborted runs have to be removed by hand; they are test stores only.
  - Green runs leave the directory empty.

### 41. Picture in Picture Is Off in macOS `WKWebView` Unless a Private Preference Is Set
- **Area:** Media / WebKit
- **Symptom:** `requestPictureInPicture()` rejected with `NotSupportedError` ("The video element does not support the Picture-in-Picture mode"). Yet `document.pictureInPictureEnabled` was true and the video was playing (`readyState` 4). `webkitSupportsPresentationMode('picture-in-picture')` was false, and `webkitSetPresentationMode` stayed `inline`.
- **Root Cause:** The switch is `WKPreferences._allowsPictureInPictureMediaPlayback`. On iOS it is public (`WKWebViewConfiguration.allowsPictureInPictureMediaPlayback`); on macOS it exists only as a private preference and defaults to off for apps (Safari sets it). It wasn't the occluded test host: with the preference on, the same test enters and leaves PiP.
- **Fix:** `WebKitTabEngine.enablePictureInPicture(_:)` sets it with KVC (`setValue(true, forKey: "allowsPictureInPictureMediaPlayback")`). This runs only if `preferences.responds(to: "_setAllowsPictureInPictureMediaPlayback:")`. If WebKit removes it, PiP degrades to the `NotSupportedError` result and `MediaSmokeE2ETests` fails, rather than crashing.
- **Also:** with the preference on, WebKit's `requestPictureInPicture` didn't reject a `disablepictureinpicture` video. The page script now skips such videos (`pipCandidate`) and reports `pipAllowed`, so the PiP button hides.

### 42. A Fixture Variable Named `status` Silently Did Nothing
- **Area:** Test fixtures
- **Symptom:** The media page's `#media-status` stayed `MEDIA-IDLE` while the audio was demonstrably playing (`currentTime` advancing, `paused == false`).
- **Root Cause:** The top-level `var status = document.getElementById('media-status')` in a classic script is a global, and so is `window.status` (the legacy status-bar string). The assignment coerced the element to a string, and the listeners then set `.textContent` on that string, which does nothing.
- **Fix:** Renamed it to `mediaStatus`. Avoid `status`, `name`, `length`, `top`, `parent`, `self`, `opener` and `origin` as global names in fixtures.

### 43. Permission Tests Use the Simulated Request Path
- **Area:** Site permissions / E2E
- **Symptom:** A real `getUserMedia` grant in the test host would raise the macOS camera/microphone TCC prompt on the user's desktop, and wait on it.
- **Root Cause:** WebKit asks TCC after `requestMediaCapturePermissionFor` resolves `.grant`. TCC can't be pre-authorised for an unsigned test host.
- **Fix:**
  - Tests call `WebKitTab.handlePermissionRequest(_:origin:displayHost:decision:)`, the function the WebKit delegate calls, with a recording decision handler. They check the prompt card, the remembered decision, the "no second prompt" path and revocation.
  - The delegate glue (WebKit type → `SitePermission`) is not exercised.
  - Geolocation (`requestGeolocationPermissionFor`) is macOS 27+ only and untested.

### 44. The Web Inspector Has No Public "Show" API
- **Area:** Daily chrome
- **Symptom:** ⌥⌘I needed to open the Web Inspector. `WKWebView.isInspectable` only allows Safari's Develop menu to attach.
- **Root Cause:** Opening the in-process inspector is only possible through the private `-[WKWebView _inspector]` → `-[_WKInspector show]`.
- **Fix:** `WebKitTab.showWebInspector()` checks `responds(to:)` for both selectors before `perform`. If they are missing it returns false, and the controller beeps. Under tests it only records `engine.inspectorRequests`, so no inspector window opens on the desktop.

### 45. Inserting "Open Link in Peek" Next to WebKit's Own Item
- **Area:** Peek / context menu
- **Symptom:** WebKit builds the link context menu itself. There is no delegate callback, and the menu doesn't say which link it is for.
- **Root Cause:** `WKWebView` exposes the menu only through `NSView.willOpenMenu(_:with:)`.
- **Fix:**
  - `AereWebView.willOpenMenu` adds the item after the entry whose identifier is `WKMenuItemIdentifierOpenLinkInNewWindow`, a string WebKit sets on its `NSMenuItem`. If WebKit renames it, the item goes to the top.
  - The link URL comes from Aere's isolated-world `contextmenu` listener, which posts `{kind: 'contextLink', href}` before the menu opens. With no link under the pointer, no item is added.

### 46. Media Playback in the Occluded, Inactive Test Host
- **Area:** Media / E2E
- **Symptom:** It wasn't known whether background or occluded playback would be throttled in the accessory test host.
- **Finding:**
  - Audio (WAV) and H.264 video play normally in a background tab of an ordered-back window: `readyState` 4, `currentTime` advances, `playing` fires.
  - The page keeps playing after the user switches tabs, which is what the mini-player relies on.
  - WebKit logs RunningBoard "WebKit Media Playback" assertion failures (missing `com.apple.runningboard.assertions.webkit` entitlement), but playback isn't affected.
  - PiP (#41) opens the real system PiP window for about a second during the test; the test closes it.

---

## M6 (Air Traffic Control, Content Blocking, Boosts, Web Extensions, Easels)

### 47. Rebuilding a Self-Referencing Table Cascaded Away Every Folder Child
- **Area:** Persistence / SQLite
- **Symptom:** In a sqlite3 CLI rehearsal of the v7 migration (it widens `sidebar_items.kind` to allow `'easel'`), the obvious rebuild lost every row nested in a folder. The steps were: create `sidebar_items_new`, copy the rows, drop `sidebar_items`, rename the new table. Top-level rows survived.
- **Root Cause:**
  - `sidebar_items.parent_id` is `REFERENCES sidebar_items(id) ON DELETE CASCADE`, and the store runs with `foreign_keys=ON`.
  - The new table's `parent_id` also referenced the name `sidebar_items`. `DROP TABLE sidebar_items` deletes the old rows first, and with foreign keys on that cascades into any table whose foreign key names `sidebar_items`.
  - After the rename, that is the new table.
- **Fix:**
  - Rename the old table first: `ALTER TABLE sidebar_items RENAME TO sidebar_items_v6`. SQLite rewrites the old table's self-reference to the new name.
  - Then create the new `sidebar_items`, copy the rows, `DROP TABLE sidebar_items_v6`, and recreate both indexes (the rename freed their names).
  - Verified in the CLI on a database with nested folders, before the migration was committed.
  - Rule: a CHECK change on a table with a self-referencing cascade is rename-old → create → copy → drop-old.

### 48. A WKUserScript Can't Be Scoped to an Origin
- **Area:** WebKit / Boosts
- **Symptom:** Boosts are per origin, but `WKUserScript` has no URL filter, and `WKUserContentController` belongs to the web view, not to an origin. A Boost for `127.0.0.1:port` would also run on `localhost:port`.
- **Root Cause:** Unlike extension content scripts, user scripts have no `matches` / include globs.
- **Fix:**
  - Every Boost script starts with `if (location.origin !== "<origin>") return;`.
  - The origin is written into the source with `JSONSerialization`, so quotes can't break out.
  - The user's JS is a separate `WKUserScript` wrapped in `try/catch`, so a syntax error loses only that script and a runtime error is logged.
  - `BoostsSmokeE2ETests` checks `127.0.0.1` vs `localhost` isolation and the malformed-JS cases.

### 49. `removeAllUserScripts()` Also Removes Aere's Own Page Script
- **Area:** WebKit / Boosts / Extensions
- **Symptom:** There is no API to remove a single user script, so rebuilding the Boost scripts means `removeAllUserScripts()`. Done naively, that also drops `AerePageScript`, which lives in the `aere` world. After the next navigation, Peek links, find, reader and media controls would stop working in every open tab of the profile.
- **Root Cause:** `WKUserContentController` holds all user scripts of every content world in one list.
- **Fix:**
  - `WebContentServices.rebuildUserScripts` always re-adds `AerePageScript.addScripts(in:)` before the Boosts.
  - `BoostsSmokeE2ETests` asserts `window.__aereInstalled` is still true in the `aere` world after a rebuild and reload.
  - Web extension content scripts are *not* user scripts: the `WKWebExtensionController` injects them, so a rebuild leaves them alone. `WebExtensionsSmokeE2ETests` saves a Boost and checks the content script's mark survives a reload.

### 50. Per-Site Blocking Exceptions Inside One Rule List
- **Area:** WebKit / Content blocking
- **Symptom:** The per-site switch needs blocking off for one origin only. Compiling one list per (profile, site) would mean a compile per site and a different list on every navigation.
- **Root Cause:** A web view's rule lists apply to every page it loads. Swapping lists on navigation races the load.
- **Fix:**
  - The profile's list ends with `{"trigger": {"url-filter": ".*", "if-top-url": [<escaped origins>]}, "action": {"type": "ignore-previous-rules"}}`.
  - The origins are regex-escaped and anchored as `^http://127\.0\.0\.1:8080/`, so `if-top-url` treats them as patterns.
  - The rule cancels every earlier rule for pages whose top URL is one of those origins.
  - The per-Space switch is different: it just adds or removes the list on that Space's web views, with no recompile.
  - Test fixture lesson: the built-in list must not match the path used for custom rules (`/custom/`), or the custom-rule test proves nothing.

### 51. A Tab Must Know Its Space Before Its Web View Exists
- **Area:** Engine / Content blocking
- **Symptom:** The rule list (or none, if blocking is off for the Space) is chosen in `configure(_:for:)`, while the web view is being created. Peek and Little Arc create their web view and load at once, so a Space assigned afterwards came too late for the first load.
- **Root Cause:** `makeTab` had no Space parameter. The tab's `spaceID` was set by the caller after the handle existed, so `isBlockingEnabled(for:)` saw no Space.
- **Fix:**
  - `TabEngine.makeTab(…, spaceID:, …)` takes the Space, and `WebKitTab.init` stores it before any web view exists. Popups inherit the opener's Space.
  - Changing `WebKitTab.spaceID` later calls `tabDidChangeSpace`, which re-applies the list.
  - `ContentBlockingSmokeE2ETests.testSpaceSwitchPeekAndLittleArc` covers both.

### 52. Content Rule Lists: Async Store API, a Hash-Keyed Cache, and WebKit's Own Folder
- **Area:** WebKit / Content blocking
- **Symptom:**
  - Recompiling the rule lists on every launch and every settings change is slow for large lists.
  - `~/Library/WebKit/com.sanskarthapa.Aere-Browser/ContentRuleLists/` held a list Aere never made.
- **Root Cause:**
  - `WKContentRuleListStore` is main-actor API; its async methods do the compile in WebKit's own processes.
  - The stray file is `ContentRuleList-com.apple.WebPrivacy.DefaultContentRuleList`. WebKit writes it itself, for Link Tracking Protection, and it predates M6.
- **Fix:**
  - The JSON work (`ContentRuleSource.prepare`: parse, validate, merge, `.sortedKeys`, SHA-256) runs in `Task.detached`.
  - The list is stored as `aere-<hash>` in `WKContentRuleListStore(url: <storage root>/ContentRules)`, inside the isolated test root under tests.
  - Lookup order: memory, then `contentRuleList(forIdentifier:)`, then compile. `ContentBlocker.compileCount` lets tests prove an unchanged rule set isn't recompiled.
  - Leave WebKit's own `DefaultContentRuleList` alone. It is not a test leak.

### 53. Extension Controllers Under Tests, and Unloading Before the Data Stores Go
- **Area:** WebKit / Web extensions / E2E
- **Symptom:** A `WKWebExtensionController(configuration: .init(identifier:))` keeps extension storage in WebKit's own location under `~/Library`. That breaks the rule that a test run leaves nothing behind. And the session's teardown removes data stores that loaded extension contexts may still be using.
- **Root Cause:**
  - A persistent controller configuration owns its own on-disk storage, outside the isolated test root.
  - Loaded contexts keep background and popup web views, and with them their data store, alive.
- **Fix:**
  - Under tests, `ExtensionManager` uses `WKWebExtensionController.Configuration.nonPersistent()` with `defaultWebsiteDataStore = .nonPersistent()`.
  - In the app, it uses `Configuration(identifier: profile.dataStoreID)` with the profile's own data store.
  - The unpacked extension files always live in `<storage root>/Extensions/`.
  - `WebContentServices.shutDown()` unloads every context before the session removes its data stores. After a full run, `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/` is empty.

### 54. `tabs.query` Needs Only the Window Delegate Methods; Match Patterns Ignore Ports
- **Area:** WebKit / Web extensions
- **Finding:**
  - `chrome.tabs.query({active: true, currentWindow: true})` from a popup returns the selected tab with no `didOpenTab` / `didActivateTab` calls. `webExtensionController(_:openWindowsFor:)` and `focusedWindowFor:` are enough, given that `BrowserWindowController` (`WKWebExtensionWindow`) returns the current Space's live `WebKitTab`s (`WKWebExtensionTab`).
  - A content-script pattern like `http://127.0.0.1/*` matches the fixture's random port, because match patterns have no port component.
  - Tab events are still not sent (a known gap). Extensions that track tabs through `tabs.onCreated` won't see them.

### 55. `XCTAssert*` Autoclosures Can't `await`
- **Area:** E2E / Swift concurrency
- **Symptom:** `XCTAssertEqual(try await text("#x", in: tab), "y")` fails to compile with "'async' call in an autoclosure that does not support concurrency". So does `XCTAssertTrue(a && await b())`.
- **Root Cause:** XCTest's assertion arguments are non-async `@autoclosure`s.
- **Fix:**
  - Evaluate into a local first, or use the async `assertEqual` / `assertNotEqual` helpers in `BoostsSmokeE2ETests`.
  - Split `&&` conditions whose right-hand side awaits.

### 56. Overlapping Easel Cards Swallowed Clicks Meant for the Card Below
- **Area:** Easels / AppKit hit testing
- **Symptom:** `testWebClipsOpenOrFocusTheirPage` clicked the centre of clip 0 and opened clip 1's page.
- **Root Cause:** New clips were cascaded 30 pt apart. Each card is 230×170, so clip 1 covered most of clip 0. AppKit hit testing returns the front-most subview, which was the later clip.
- **Fix:**
  - `BrowserWindowController.clipToEasel` lays clips out in a 3-column grid (`x = 260 + (n % 3)·250`, `y = 24 + (n / 3)·190`), to the right of the notes.
  - Tests click a card's centre through real `window.sendEvent` clicks (`clickInWindow`), so they hit the same view a user would.

### 57. App Commands Must Be the First Command Bar Suggestion
- **Area:** Command Bar
- **Symptom:** M6 features open through Command Bar commands ("Boost This Site", "Air Traffic Control" …), and Return runs the first suggestion. Listed after the address and search rows, typing `boost` + Return would search the web for "boost".
- **Root Cause:** In `CommandBarController.suggestions`, the address and search rows came first.
- **Fix:**
  - A command is listed first when the query starts one of its keywords, or one of its keywords starts the query.
  - Keywords are lower-case and specific (`atc`, `zap`, `easel`), so ordinary searches rarely match.
  - The `runCommand(_:in:)` test helper relies on this.

### 58. "Content Rule List compiling failed: Opening temporary file failed" at Test Start
- **Area:** E2E / Content blocking
- **Symptom:** Most test logs print four `[ContentRuleLists] Content Rule List compiling failed: Opening temporary file failed.` lines right after a test starts, and the tests still pass.
- **Root Cause:**
  - `setUp` starts a default session, whose `WebContentServices` immediately starts compiling the rule lists into `<test root>/ContentRules`.
  - Most tests call `relaunchSession(…)` at once. The default session is torn down and its isolated root deleted while WebKit is still compiling there. Both the profile list and its fallback then fail, for the shared and the default profile's list: four lines.
  - The new session compiles into its own root and succeeds. Content-blocking tests wait for `services.isBlockingReady`.
- **Fix:** None needed; it is log noise from a discarded session. If a test ever sees blocking missing, check that it waited for `isBlockingReady` in the *current* session.
- **Related:** a test that fails before its teardown (`continueAfterFailure = false`) can leave one profile store under `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/`. After a failed run, check that directory and clear test stores; a green run leaves it empty.

### 59. An Easel Card Drag Did Nothing Once in a Full Run (Intermittent)
- **Area:** E2E / Easels
- **Symptom:** In one full E2E run, `EaselsSmokeE2ETests.testTextCardsInkDeleteUndoAndPersistence` failed at "Dragged right": the card's stored x stayed 24 instead of 264. It never failed on its own: 20/20 iterations alone, and passed again after `DesignSystemSmokeE2ETests` in the same process.
- **Root Cause (not confirmed):**
  - The likeliest cause is hit testing against stale geometry. The canvas is shown and its cards added with no run-loop turn before the synthetic drag, and `NSView.hitTest` rejects a point outside an ancestor whose frame hasn't been laid out yet.
  - If the mouse-down misses the card, the drags and the mouse-up go nowhere, and the document doesn't change.
- **Mitigation:**
  - `TestDriver.dragPath` and `clickInWindow` call `window.layoutIfNeeded()` before sending events.
  - The test asserts that the grip point hit-tests to card 0 before dragging. If it recurs, the failure names the view that was hit instead of a bare coordinate mismatch.

### 60. A View Bound Through `ObservationLoop` Appears a Run-Loop Turn After Its State
- **Area:** E2E
- **Symptom:** In one full run, `BrowserShellSmokeE2ETests.testNavigationErrorsForUnreachablePortAndUnknownScheme` waited until `tab.state.navigationFailure` was set, and then still didn't find `aere.navigationErrorBanner`. The test had passed in every earlier run.
- **Root Cause:**
  - `ObservationLoop` re-runs its AppKit update when `withObservationTracking` fires. That happens on a later main-actor turn, not synchronously with the state write.
  - A `waitUntil` on the *state* can return between the write and the view update. Under the heavier load of M6's extra setup work in a full run, it occasionally did.
- **Fix:**
  - Wait for the *view*: `await waitUntil { driver.findView(identifier: "aere.navigationErrorBanner", in: window) != nil }`.
  - Rule for new tests: when asserting a view that reflects `@Observable` state, wait for the view, not just the state.

## M7 (Full E2E Suite & Adversarial Hardening)

### 61. Server-Suggested Download Names Could Leave the Downloads Folder or Hide Their Extension
- **Area:** Downloads
- **Symptom:** A `Content-Disposition` filename such as `../../x`, `a/b`, `a:b`, `.hidden`, or `invoice\u{202E}fdp.exe` went into `destination` almost unchanged. Two simultaneous downloads of the same name were both given `name.ext`.
- **Root Cause:**
  - `uniqueDestination` only appended ` (n)` and checked whether the file existed.
  - WebKit creates the file only once it starts writing, so an in-flight name wasn't "taken" yet.
- **Fix:**
  - `DownloadCenter.sanitizedFilename`: separators become `-`; control, line-separator and bidi characters are dropped; leading and trailing dots and spaces are trimmed; an empty name becomes `download`; names are capped at 255 UTF-8 bytes.
  - Destinations are reserved while their download runs.
  - The final URL must be a direct child of the downloads folder.

### 62. `URL.host()` Returns Unicode, So the Pill Could Show a Homograph
- **Area:** Address pill
- **Symptom:** `http://аpple.com` (Cyrillic а) showed as "apple.com", and `http://user:pass@host` showed the password in the accessibility value.
- **Root Cause:** `URL.host()` (and `host(percentEncoded:)`) can return the decoded IDN.
- **Fix:**
  - The pill uses `URLComponents.encodedHost`, which is always ASCII/punycode, and strips `user:password@` everywhere the chrome shows a URL.
  - It is a deliberate trade-off: legitimate non-Latin domains also show as punycode.

### 63. `cacheDisplay` Can Capture a Web View Blank
- **Area:** E2E snapshots
- **Symptom:** `m6-extension-popup.png` showed an empty popup card, although the popup page had run `tabs.query` and written the tab's title into its DOM.
- **Root Cause:**
  - `NSView.cacheDisplay(in:to:)` draws views in-process.
  - A `WKWebView`'s pixels live in remote layers from the GPU/WebContent processes. A web view that hasn't been composited into the window yet (a freshly created popup) comes out blank. A page that has been on screen longer usually captures.
  - So it was a capture problem, not a rendering bug.
- **Fix:** `saveComposedSnapshot(window:_:)` takes each visible web view's pixels with `takeSnapshot(with:)`. It stacks them in image views just above each web view while the window is captured, so overlays stay on top. `takeSnapshot` is given a timeout so a hung page can't stall the test.

### 64. Cleaning a Huge Title Was Quadratic: `UnicodeScalarView.count` Is O(n)
- **Area:** Page titles
- **Symptom:** The hostile-title test (a 100 KB `<title>`) spent far too long on the main thread cleaning the title.
- **Root Cause:** The first `PageText.singleLine` checked `scalars.count < limit` on every appended scalar. `String.UnicodeScalarView.count` walks the whole view, which made the loop quadratic.
- **Fix:**
  - Count kept scalars in a local integer, so the loop is linear.
  - Titles are capped at 300 characters before they reach the sidebar, window title, history and the FTS index.

### 65. A Popup `WKWebView` Lays Out at Its Own Content Size and Ignores a Larger Frame
- **Area:** Web Extensions
- **Symptom:** The 360×260 popup card showed the popup page wrapped into a narrow column.
- **Root Cause:** An extension action's `popupWebView` lays its page out at the page's min-content width (`intrinsicContentSize`), not at the frame it is given.
- **Fix:**
  - The card sizes itself from `intrinsicContentSize`, clamped to 120×40 … 800×600 (Chrome's maximum).
  - It polls while the popup is open: there is no content-size-changed signal outside Auto Layout.

### 66. `ditto -x -k` Has No Size Limit (Zip Bombs)
- **Area:** Web Extensions
- **Symptom:** A 100 KB archive unpacked to 100 MB on disk before the manifest was even read (measured).
- **Root Cause:**
  - `ditto` trusts the archive.
  - It did refuse `../` names, and in one check wrote symlink entries as plain files, but neither is a documented contract.
- **Fix:** `SafeZip` is a small strict extractor. It reads the central directory first. It allows only stored and deflate entries; no encryption, zip64, symlinks, absolute paths, `..`, backslashes or NUL. Limits are ≤ 5 000 entries, 64 MB per entry and 128 MB in total. Declared sizes are enforced while inflating, and CRC-32 is checked, all before anything is written.

### 67. A Damaged Database Made Every Later Launch Run Unsaved
- **Area:** Persistence
- **Symptom:**
  - Garbage bytes in `aere.sqlite` made `AereStore.open` throw. The app logged it, ran with no store, and the same failure repeated on every launch, without telling the user.
  - A file from a newer build was opened as if it were this build's.
- **Root Cause:** `open` had no recovery path, and `migrate` returned early for a `user_version` above the known count.
- **Fix:** `AereStore.openRecovering`:
  - `SQLITE_NOTADB`/`SQLITE_CORRUPT`: the file and its `-wal`/`-shm` are renamed to `aere.sqlite.corrupt-<timestamp>` (never deleted), and a fresh database starts.
  - A newer `user_version`: the file is not touched (not even the WAL switch), and the session runs unsaved.
  - Can't open or create: the session runs unsaved.
  - In every case the first window shows `aere.storeIssueCard`.

### 68. Regex ATC Rules: Catastrophic Backtracking and 10 000 Rows
- **Area:** Air Traffic Control
- **Symptom:**
  - A rule like `(a+)+$` against a long URL could block link routing.
  - With 10 000 rules, every link recompiled every pattern, and the card built 10 000 rows (slow to open, and it grew past the window, cutting off the fallback picker).
- **Root Cause:** `NSRegularExpression` has no time limit, and there was no cache or row virtualisation.
- **Fix:**
  - `hasNestedQuantifier` refuses quantified groups that contain a quantifier, with an explanation.
  - Patterns are capped at 512 characters, and regexes only see the first 2 048 characters of a URL.
  - Compiled patterns are cached.
  - The rule list scrolls inside the card and builds at most 200 rows.

### 69. A Woken Tab Came Back at the Top of the Page
- **Area:** Hibernation
- **Symptom:** Hibernate a scrolled tab, then select it: back/forward was restored, but the page sat at scroll 0 (found by T4-10).
- **Root Cause:**
  - `interactionState` restores the back/forward list, but not reliably the current page's offset.
  - WebKit's own scroll restore can also run with layout *after* `didFinish` and reset to the top.
- **Fix:**
  - The offset is read just before hibernation.
  - It is reapplied when the woken page finishes loading, and once more a moment later.
  - It is only reapplied if the URL is unchanged and the page is still at the top, so a scroll the user made is never undone.

### 70. "Loaded" Held Before the Navigation Even Started
- **Area:** E2E harness
- **Symptom:** Rare flakes right after `openTabAndWait` (assertions ran against an empty page).
- **Root Cause:** A new tab already has its URL and `isLoading == false` before WebKit starts the navigation, so "idle at a URL" was true immediately.
- **Fix:**
  - `openTabAndWait` also waits for a non-empty title (every fixture page has one).
  - Dialog tests wait for the prompt card itself before pressing it (the same rule as #60).

---

## M8 (First-Run Onboarding)

### 71. A `final` Shared Control and a Static Factory Name Blocked a Subclass
- **Area:** Design system / onboarding buttons
- **Symptom:**
  - `OnboardingButton: ScribbleNSButton` failed with "inheritance from a final class".
  - Once `final` was removed, its own `static func make(...)` clashed with the `ScribbleNSButton.make` extension: "overriding declaration requires an 'override' keyword", then an ambiguous call at every use.
- **Root Cause:** `ScribbleNSButton` was declared `final` (nothing subclassed it before M8). Static methods are inherited by subclasses, so a subclass method with the same base name and a compatible signature is an override, not a new overload.
- **Fix:**
  - `ScribbleNSButton` is now a plain `class`.
  - The onboarding factory is named `OnboardingButton.labelled(...)`.
  - Give a subclass's factories a distinct name rather than shadowing the base class's.

### 72. Tab Didn't Move Focus in a Window That Was Never Key
- **Area:** Onboarding keyboard navigation / E2E
- **Symptom:** In `testKeyboardOnlyTour` the first responder was `nil` instead of Next, and Tab (`selectNextKeyView`) left focus where it was.
- **Root Cause:**
  - `NSWindow.initialFirstResponder` is only applied when the window becomes key.
  - AppKit only builds the automatic key-view loop for a window that has been key.
  - Test-host windows are ordered back and never become key. A real onboarding window opened behind another app is in the same state until clicked.
- **Fix:**
  - The controller calls `makeFirstResponder(bar.nextButton)` itself.
  - `OnboardingWindow` routes Tab / ⇧Tab to `moveFocus(forward:)`. That walks `focusableViews()`, every visible view with `canBecomeKeyView`, ordered top-to-bottom then left-to-right in window coordinates, and maps a field editor back to its text field.
  - The order no longer depends on window state, and the test drives the real keyboard path.

### 73. Imported History Was "Missing" from the Command Bar Because It Was Also Pinned
- **Area:** Import / Command Bar / E2E fixtures
- **Symptom:** After a Chrome import the store held all history rows, but typing a visited page's name showed no history suggestion.
- **Root Cause:** In the fixture every visited page was also a bookmark. Bookmarks become pinned tabs, and the Command Bar offers a URL once: pinned suggestions come first, then history hits whose URL was already offered are skipped (`offered` set in `CommandBarController`). The import was right; the test looked for the wrong row.
- **Fix:**
  - The fixture history has a visit that is not bookmarked ("Bandicoot burrow guide").
  - The test asserts the store count and finds that page as a history suggestion.
  - Test imported history with URLs that aren't also imported as pinned items.

### 74. Hand-Drawn Outlines Curl into Glyphs at Icon Sizes
- **Area:** Onboarding art
- **Symptom:** In the scene snapshots, the tiny favicon squares in the sketched sidebar looked like "6"s and "0"s, and the Little Arc arrow started inside the chat card.
- **Root Cause:**
  - `ScribblePen.roughRoundedRect(outline: true)` keeps drawing past its start point and drifts at least 3 pt outward, the way a hand overshoots a loop.
  - On a 9 pt square that 3 pt drift is a third of the side, so the overlap reads as a curl, not a second line.
  - The arrow's start point was the link's centre, not the card's edge.
- **Fix:**
  - `OnboardingPainter.box(_:)` draws a plain rounded rectangle for anything under about 20 pt.
  - The arrow starts at `chat.maxX + 14` and ends short of the window it points at.
  - Look at every scene snapshot at 1x as well as zoomed in: what reads as texture at 300 pt reads as a glyph at 9 pt.

### 75. Simulating "No Full Disk Access" Without Touching TCC
- **Area:** Import / E2E
- **Finding:**
  - Safari's folder is protected by TCC. Without Full Disk Access, listing or reading `~/Library/Safari` fails with EPERM.
  - Tests can't revoke or grant TCC for the test host, and must never read the real folder anyway.
- **Fix:**
  - `BrowserImporter` maps EPERM, EACCES and Cocoa's `NSFileReadNoPermissionError` to `BrowserImportError.permissionDenied(.safari)`.
  - The fixture's `lockSafari()` does `chmod 000` on the fake Safari folder, which produces EACCES and so the same card. `unlockSafari()` restores 755 before "Try Again".
  - `FakeBrowserHome.remove()` unlocks before deleting, or the temporary folder would be left behind.
  - What this can't show: the real TCC prompt and grant (listed as untested in `docs/features/onboarding.md`).

### 76. "Invalid view geometry: x is infinity" on Every Onboarding Launch
- **Area:** Onboarding layout
- **Symptom:**
  - Every test that opened onboarding logged 16 `[AppKit] Invalid view geometry: x/y is infinity / too large` lines, plus "This NSLayoutConstraint is being configured with a constant that exceeds internal limits".
  - The full suite reported them as runtime warnings on 17 tests. Nothing failed.
- **Root Cause:**
  - `OnboardingNoticeCard.layout()` ran once at zero size, before the card was placed.
  - `CGRect.insetBy(dx: 20, dy: 0)` on a rect narrower than 40 pt returns `CGRect.null`, whose origin is `(+inf, +inf)`. The title, message and button frames were then built from `inner.minX = +inf`.
- **Fix:**
  - The layout returns early until the card is wider than 48 pt and has height.
  - The onboarding smoke run then logs no geometry warnings.
  - Never derive child frames from `insetBy` of a view's bounds without a size guard: an empty result is `.null`, not `.zero`.

## M9 (Deferred Features)

### 77. No AppKit Dragging Session Under the Test Host
- **Area:** Sidebar drag and drop / E2E
- **Symptom:** Starting `beginDraggingSession(with:event:source:)` from a synthetic `mouseDragged` in the XCTest host would put a drag image on the user's screen and wait for the real mouse button, which the test never presses. The drop never happens, and the user's cursor is taken over.
- **Root Cause:** An AppKit dragging session is run by the window server against the real cursor. Synthetic `NSEvent`s sent through `window.sendEvent` don't drive it.
- **Fix:**
  - `SidebarView.tracksDragsInProcess` is true when `XCTestConfigurationFilePath` is set. The rows then track the drag in-process: `mouseDragged` → `updateDrop(atWindowPoint:)`, `mouseUp` → `finishDrop`.
  - In-process tracking feeds the same `dropTarget(atWindowPoint:)`, `canDrop` and `Workspace.drop` code the `NSDraggingDestination` uses in the app.
  - What this can't show: AppKit's drag image and the pasteboard round trip (listed as a gap in `docs/features/deferred-features.md`).

### 78. Presses Landed on the Row's Label, Not the Row
- **Area:** Sidebar drag and drop
- **Symptom:**
  - Synthetic presses on a tab row's title never reached `SidebarTabRowView.mouseDown`, so no drag started.
  - Presses on an inactive window were swallowed as "first mouse".
- **Root Cause:**
  - `hitTest` returned the deepest view, the title `NSTextField`, which takes `mouseDown` itself.
  - Without `acceptsFirstMouse(for:) == true`, the first click on a non-key window only activates it. Test-host windows are never key.
- **Fix:**
  - Draggable rows and tiles override `hitTest` to return themselves (only the close button keeps its own clicks) and accept first mouse.
  - Rows now select on mouse-**up**, unless the press became a drag.

### 79. Reordering Inside One Container Undid Itself
- **Area:** `Workspace.move`
- **Symptom:** Moving a Today tab above another in the same list put it in the right place in memory, then the sort orders came out in the old order (and after a relaunch the old order was back).
- **Root Cause:**
  - `move` placed the item, then always called `renumber(oldSiblings)`, which is meant to close the gap in the container the item left.
  - When the old and new containers are the same, `oldSiblings` is the same list in the *old* order, so renumbering it wrote the old order back over the new one.
- **Fix:**
  - `move` compares the old and new container (section, parent, Space, profile) and renumbers the old siblings only when they differ.
  - A test asserts a clean `0…n` sequence after same-container drops.

### 80. Rows Jumped Under the Pointer When a Drag Started
- **Area:** Sidebar drag and drop (Favorites slot)
- **Symptom:** With no favorites, opening an empty Favorites drop slot as soon as any drag started pushed every row down about 40 pt. The row under the pointer changed, and an ordinary reorder dropped in the wrong place.
- **Root Cause:** Layout that changes when a drag *starts* moves the targets the user is aiming at.
- **Fix:**
  - The slot opens only when the pointer is aimed at the top of the sidebar (below the address pill, over the Pinned header), and only if the dragged item can become a favorite.
  - A test checks that a reorder leaves row frames untouched.

### 81. Autoscroll Went the Wrong Way
- **Area:** Sidebar drag and drop
- **Symptom:** Dragging near the bottom of the tab list scrolled it up, and near the top scrolled it down.
- **Root Cause:**
  - Edge distances were computed in a coordinate space whose y axis points up (the `NSScrollView` and window are not flipped).
  - The clip view, like the list it scrolls, is flipped: y grows downwards.
- **Fix:**
  - `autoscrollList` converts the point into the clip view's own coordinates (`clip.convert(point, from: nil)`) and works in its flipped bounds.
  - It scrolls 8 pt per event within 18 pt of an edge, clamped to the document height.

### 82. ATS Blocked Favicon Fetches From the Loopback Fixture
- **Area:** Favicons
- **Symptom:** The page loaded from `http://127.0.0.1:<port>`, but its icon fetch through `URLSession` failed with an App Transport Security error.
- **Root Cause:** `NSAllowsArbitraryLoadsInWebContent` only exempts `WKWebView` loads. The favicon fetch is the app's own `URLSession`, so ATS applies to it, and plain http is refused.
- **Fix:**
  - `Info.plist` adds `NSAllowsLocalNetworking`, which exempts loopback, `.local` and unqualified hosts only.
  - Plain-http icons on internet hosts stay blocked; those tabs keep the letter badge (a documented gap).

### 83. Restored Windows Came Back in Reverse Order Under Tests
- **Area:** Multi-window restore
- **Symptom:** In the test host the window saved at the back came back in front.
- **Root Cause:**
  - Restore iterated back to front, which is right for `makeKeyAndOrderFront`: the last window ordered front ends up in front.
  - Under tests windows are ordered with `orderBack(nil)` (never in front of the user's apps), and there the *last* one ordered ends up at the back.
- **Fix:**
  - `restoreWindows` iterates front to back when ordering back, and back to front when ordering front. Either way the first record ends up in front.
  - The test asserts the order of `app.browserControllers` after a relaunch.

### 84. Now Playing Must Not Touch the System Under Tests
- **Area:** Now Playing / E2E
- **Symptom:** Publishing to `MPNowPlayingInfoCenter.default()` and registering `MPRemoteCommandCenter` targets from the test host would replace whatever the user is listening to in Control Centre. It would also make the user's media keys pause test pages.
- **Root Cause:** Both centres are system-wide, per process, and visible to the user, including from an `.accessory` app.
- **Fix:**
  - `NowPlayingController` talks to a `NowPlayingSink`. The app uses `SystemNowPlayingSink`; the XCTest host uses `RecordingNowPlayingSink`, which only stores the info, playback state, enabled commands and the installed handler.
  - Tests call that handler (what a media key would call) and `perform(_:)`.
  - Hardware media keys themselves stay untested.

### 85. Media Reports Either Flooded the Bridge or Missed the Duration
- **Area:** Now Playing / `AerePageScript`
- **Symptom:**
  - Without `duration` in the key, a report sent before `loadedmetadata` was never repeated, so Now Playing had no duration.
  - Adding `currentTime` to the key instead would post a message on every `timeupdate` (several per second per playing tab).
- **Root Cause:** The dedupe key decided which changes are worth a message, and it held the wrong fields.
- **Fix:**
  - The key holds play state, media kind, Media Session metadata and `duration`.
  - `currentTime` rides along with every report but is not part of the key. A `seeked` event forces a report, so the elapsed time is fresh after a seek.
  - `MPNowPlayingInfoCenter` extrapolates elapsed time from the rate.

### 86. One Bad Rule Fails the Whole Content Rule List
- **Area:** Block lists / `WKContentRuleListStore`
- **Symptom:** Probing showed that one rule WebKit refuses, among 50,000, makes `compileContentRuleList` fail the whole list with `WKErrorDomain` 6. It doesn't skip the rule.
- **Root Cause:** WebKit's content-blocker compiler is all-or-nothing, and its error doesn't say which rule failed.
- **Fix:**
  - The converter emits only a known-good subset (see lessons #87 and #88 and the tables in `docs/features/deferred-features.md`) and skips the rest by reason.
  - As a safety net, `ContentBlocker.filterShard` **bisects** a refused shard with throwaway `aere-probe-<uuid>` compiles (at most 400), drops the refused rules (counted in `rejectedFilterRules`), and compiles the rest under the shard's real identifier.
  - Probe lists are removed afterwards.

### 87. WebKit Refuses More Than 150,000 Rules in One List
- **Area:** Block lists
- **Symptom:** EasyList and EasyPrivacy together can exceed what one `WKContentRuleList` accepts.
- **Root Cause:**
  - Probed on this SDK: 150,000 rules compile, and 150,001 fail with `WKErrorDomain` 6.
  - Compile time also grows with size: about 3.5 s for 50,000 varied rules and about 10.2 s for 150,000 in one list.
- **Fix:**
  - `FilterListConverter.plan` cuts rules into shards of at most 50,000 (`maxRulesPerShard`), counting each shard's copy of the exceptions.
  - Each shard is its own content rule list, compiled through the hash cache.
  - The 150,002-filter test makes 4 shards (149,007 rules) and compiles them in about 13–14 s on a Debug build, with the main thread never blocked more than about 0.06 s.

### 88. WebKit Validates CSS Selectors at Compile Time
- **Area:** Block lists (cosmetic filters)
- **Symptom:** One EasyList-style selector such as `div:-abp-has(...)`, a pseudo-element, or an unbalanced bracket in a `css-display-none` rule failed the whole list (lesson #86).
- **Root Cause:** WebKit parses every selector when it compiles the list, not when it applies it.
- **Fix:**
  - `FilterListConverter.isAcceptableSelector` accepts printable ASCII only, with balanced brackets, parentheses and quotes.
  - It rejects pseudo-elements and escapes, and allows only standard pseudo-classes (`not`, `is`, `where`, `has`, the `nth-*` family, and so on).
  - Everything else is skipped as `selector`. Generic selectors are batched 200 per rule, so a bad one would cost 199 good ones.

### 89. `ignore-previous-rules` Only Reaches Back Within Its Own List
- **Area:** Block lists (exceptions and per-site switches)
- **Symptom:**
  - An `@@` exception in one shard didn't undo a block rule in another shard.
  - The per-site "blocking off" exception in the base list didn't turn off the filter-list shards.
- **Root Cause:** Each `WKContentRuleList` is evaluated on its own. `ignore-previous-rules` cancels earlier rules *in the same list* only.
- **Fix:**
  - The `@@` exceptions are copied into every network shard, after its block rules.
  - Each profile's shards end with a **trailer**: one `ignore-previous-rules` rule with `if-top-url` for that profile's disabled sites.
  - The shard identifier includes the trailer's hash (`aere-f<plan>-<trailer8>`), so profiles with the same exceptions share compiled shards.

### 90. The Private Extension Controller Is Fixed When the Web View Is Built
- **Area:** Extensions in private windows
- **Symptom:** A test waited for the private controller before opening any incognito tab; it never appeared.
- **Root Cause:**
  - `WKWebViewConfiguration.webExtensionController` is read once, when the `WKWebView` is created. Changing it later has no effect on that view.
  - The private controller is created lazily by `ExtensionManager.controller(for:)` when the first incognito web view's configuration is built, so nothing exists before then.
- **Fix:**
  - The test opens the incognito tab first, then waits for the private contexts.
  - `endPrivateSession()` runs only when the last incognito window closes, never while a private web view could still be using the controller.

### 91. WebKit Gates Content Scripts in Private Web Views on `hasAccessToPrivateData`
- **Area:** Extensions in private windows
- **Finding:**
  - With an extension context loaded in the private controller but `hasAccessToPrivateData = false`, WebKit does not inject its content scripts into an ephemeral (`.nonPersistent()`) web view.
  - With the flag set to `true`, it does.
  - The test prints `injected without hasAccessToPrivateData = false, with = true`.
- **Consequence:**
  - Aere's private contexts set the flag, and the normal contexts never do.
  - The app's own gate (no private context unless "Allow in Private Windows") is the main control.
  - WebKit's gate is a second line: if a normal context were ever attached to a private web view, it still wouldn't inject.

### 92. A `$` Inside a Pattern Was Read as Options
- **Area:** Block lists (ABP parsing)
- **Symptom:** Filters like `||example.com/path$csp=script-src 'none'` and patterns containing a literal `$` were split at the last `$`. The pattern lost its tail, or the junk after the `$` was treated as unknown options.
- **Root Cause:** ABP options start after the last `$`, but only when what follows looks like an option list.
- **Fix:**
  - The text after the last `$` counts as options only if its first token, up to `,` or `=`, is ASCII letters, digits or `~_-`.
  - Recognised options are converted. Any other option (`csp`, `redirect`, `removeparam`, …) skips the filter as `option:<name>` rather than blocking more than the filter meant to.

### 93. "No Reload" Checks Need a `#load-token` on the Fixture Page
- **Area:** E2E (block lists)
- **Symptom:** The first block-list run failed in the reload helper, which waits for the page's load token to change.
- **Root Cause:** `loadToken(of:)` reads `#load-token`, which the shared fixture pages render with a fresh value per request. The new `/bl/page` route didn't render one, so "reloaded" could never be observed.
- **Fix:**
  - `/bl/page` renders `<div id="load-token">` with a per-request UUID.
  - Any new fixture page used with `loadToken`, or with a helper built on it, needs one.

## M10 (Real-Site QA + Settings Audit)

### 94. Reader Filled with Hidden Menus: `innerText` of a Hidden Element Is Its Whole Text
- **Area:** Reader (found on Wikipedia, `RealSitesE2ETests.testFindZoomAndReaderOnALongArticle`)
- **Symptom:** Reader on a Wikipedia article opened with a long run of language names ("Afrikaans", "Alemannisch", …) before the article (`m10-reader-wikipedia.png`).
- **Root Cause:**
  - Wikipedia's closed interlanguage dropdown is a `<ul>` of `<li>`s inside `<main>`, hidden with `display: none`.
  - The extractor took every `li` under the article root, and `innerText` of an element that isn't rendered returns its full text content (as `textContent` would), so hidden lists produced text.
  - The prose length that decides "is this an article" counted hidden `<p>` the same way.
- **Fix (`ReaderMode.swift`):**
  - A `shown(el)` helper (`getClientRects().length > 0` and not `visibility: hidden`) gates both the prose length and every extracted block.
  - The skip selector adds `[role="navigation"]`, `[role="complementary"]`, `[role="menu"]` and `[role="dialog"]`.
  - Page furniture by class or id (`navbox`, `infobox`, `hatnote`, `menu`, `dropdown`, `sidebar`, `share`, `related`, `catlinks`, …) is dropped unless the same name also says it is content (`article`, `body`, `content`, `main`, …), the usual reader heuristic.
- **Second pass:** after the fix the real run showed the infobox's list ("CERN (1989–1994)", …) ahead of the first paragraph, so `infobox` and `hatnote` joined the furniture names. Reader on the World Wide Web article went from 70,598 characters to 60,694 (hidden elements) and then 60,627 (infobox), and now starts at the first paragraph.
- **Test:** `RealSiteRegressionsE2ETests.testReaderSkipsHiddenListsAndPageFurniture` (a hidden dropdown, an infobox, a `visibility: hidden` list, a `.navbox`, a `role="navigation"` list and a menu inside `<main>`; and a page whose prose is all hidden, which must not offer Reader).

### 95. The Address Pill Hid Whose Site It Was ("de….org")
- **Area:** Address pill (found on MDN and Wikipedia)
- **Symptom:** The pill showed "de….org" for `developer.mozilla.org` and "en….org" for `en.wikipedia.org`.
- **Root Cause:** The label used `.byTruncatingMiddle`, which cuts characters out of the middle: exactly the registrable domain, the part that says whose site it is.
- **Fix:**
  - `URLDisplay.shortened(host:fits:)` drops whole labels from the front until the host fits ("…mozilla.org"), never below the registrable domain (two labels, or three under a two-letter country second level such as `bbc.co.uk`). IP addresses and bracketed IPv6 hosts are left whole.
  - The label truncates at its head if even that doesn't fit, so the end stays visible; the tooltip has the whole host.
- **Test:** `RealSiteRegressionsE2ETests.testShortenedHostsKeepTheRegistrableDomain` (pure cases) and `testAddressPillDropsLeadingLabelsInsteadOfTheMiddle`.

### 96. A Stop Sent While the Navigation Policy Is Pending Is Lost, and the Tab Spins Forever
- **Area:** Stop (⌘.)
- **Symptom:** ⌘. pressed right after a load started did nothing. The tab stayed loading (`isLoading` true, progress 0.1) for as long as the server held the response, and further ⌘. presses did nothing either.
- **Root Cause:**
  - Logging the delegate showed the order: `load` → `stopLoading()` → `decidePolicyFor navigationAction` → (allowed) → no `didStartProvisionalNavigation`, ever.
  - WebKit drops a `stopLoading()` that arrives while it is still waiting for the delegate's policy decision. The decision then allows the navigation, which ends up in a state that later `stopLoading()` calls don't touch.
  - A plain `WKWebView` with no Aere code behaves the same (the probe printed `stopped=false` for every case with no delay and `true` with 500 ms).
  - Repeating the stop for 1.5 s after the key press did not help.
- **Fix (`WebKitTab`):** `stopLoading()` remembers the request (`stopRequestedAt`) while the page is loading. The next main-frame policy decision within 2 s is answered `.cancel` (not for link clicks or form submissions, which are new requests). A new load, back, forward, reload, finish or failure forgets it.
- **Test:** `ShortcutsAuditE2ETests.testCommandPeriodStopsALoadingPage` (⌘. right after a `/hang` load begins).

### 97. Four Page Tools Left the Host 50 Points
- **Area:** Address pill (seen in every M10 snapshot after #95)
- **Symptom:** Even with #95 the pill showed "…lla.org": the label had about 50 pt.
- **Root Cause:** Clip to Easel, Boost, Reader and Site Settings sit over the pill's right end (`trailingInset = 100` of a 228 pt pill), and the lock and loading mark take another 74 pt.
- **Fix:**
  - When the host doesn't fit beside the tools, they fade out (alpha 0, never hidden, so accessibility and the shortcuts still reach them) and the host gets their room. Pointing at the pill (a tracking area) brings them back, as Arc does.
  - `AddressPillView.onToolsVisibilityChange` tells the sidebar. The fade is instant under the test host and Reduce Motion.
- **Test:** `testAddressPillDropsLeadingLabelsInsteadOfTheMiddle` checks the fade, the hover and that a short host keeps the tools.

### 98. A Pinned Tab's Split Pane × Looked Dead
- **Area:** Split View (controls audit)
- **Symptom:** In a split of a pinned tab and a Today tab, the pinned pane's × did nothing visible.
- **Root Cause:** The × calls `closeTab`, and closing a pinned tab only unloads it (the sidebar item stays). The item stayed in the `SplitGroup`, so the pane stayed, unloaded.
- **Fix:** `closePane` takes a pinned or favorite tab out of the split first (moving the selection to the pane that takes its place), then unloads it. Today tabs close as before.
- **Test:** `ControlsAuditE2ETests.testDeleteSpaceFolderMoveToTopAndSplitMenus`.

### 99. Wikipedia's Links Are Absolute
- **Area:** E2E (real sites)
- **Symptom:** A link selector for `a[href^="/wiki/"]` matched nothing on a Wikipedia article.
- **Root Cause:** Wikipedia's current renderer (Parsoid) writes absolute `href`s (`https://en.wikipedia.org/wiki/…`).
- **Fix:** The test picks the first visible article link in JavaScript, marks it with `data-aere-target`, and clicks that with a real mouse event.

### 100. Some Real Pages Have No `<title>`
- **Area:** E2E (real sites)
- **Symptom:** The WebGL test timed out waiting for a title.
- **Root Cause:** `get.webgl.org` has no `<title>` element, so `title` stays empty.
- **Fix:** The real-site wait settles on "not loading, has a URL, and was seen loading". The sidebar row then shows the host (`displayTitle`), which the test asserts.

### 101. Real Video Needs a Muted Page and the Watch Page
- **Area:** E2E (YouTube Now Playing)
- **Symptom:** The embedded player never started, and autoplay with sound is refused without a user gesture.
- **Root Cause:** YouTube's embed refuses playback without an acceptable referrer, and WebKit blocks unmuted autoplay.
- **Fix:**
  - The test loads the public watch page.
  - It mutes the page with WebKit's private `_setPageMuted:` (test code only; the app never calls it) and mutes the `<video>` element.
  - It clicks play if needed, and skips with a reason if playback still doesn't start.

### 102. Bot Checks Are Skips, After a Short Wait
- **Area:** E2E (real sites)
- **Symptom:** StackOverflow showed Cloudflare's "Just a moment…" page.
- **Fix:**
  - Titles such as "just a moment", "access denied" or "verify you are human" count as a bot wall.
  - The wait gives the check 20 s to clear on its own (it sometimes does), then skips with the title as the reason.
  - Nothing is clicked on such pages.

### 103. Esc and Async Overlays in Audits
- **Area:** E2E (settings and controls audits)
- **Findings:**
  - `driver.sendKeyEquivalent` with Esc returns false when the find field or Command Bar field has focus: the field editor's `cancelOperation` handles it, not `performKeyEquivalent`. The audits send Esc as a real key-down through `window.sendEvent` (`pressKey`) and then check the visible result (bar gone, card gone).
  - Reader and the archive drawer present their cards after an async step (page extraction, a store read). Wait for the card's identifier before reading it.
  - Search rows name the site without "www." ("Search google.com"), and spaces in a query become `+` while `+ & ?` are percent-encoded. Compare decoded values, never the raw query.

## Shipping

### 104. Apple Development Signing Injects get-task-allow, Even in Release
- **Area:** Packaging (`tools/make-aere-browser-dmg.sh`)
- **Symptom:** the first Release `.dmg` held an app whose entitlements included `com.apple.security.get-task-allow = true` (any debugger could attach to the browser process, which handles every page and the user's history), and its binary was arm64 only.
- **Root cause:**
  - With automatic signing and an "Apple Development" identity, Xcode adds the base entitlement `get-task-allow` to every configuration, Release included; `Aere_Browser.entitlements` never lists it.
  - `-destination "platform=macOS"` resolves to "My Mac" (arm64), so only the active architecture was built.
- **Fix:** the script builds with `-destination "generic/platform=macOS" ONLY_ACTIVE_ARCH=NO CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, then fails if `codesign -d --entitlements` still shows `get-task-allow`, and prints `lipo -info` (now `x86_64 arm64`). Hardened runtime (`flags=0x10000(runtime)`) is unchanged.
- **Lesson:** inspect the shipped bundle (`codesign -d --entitlements :-`, `lipo -info`, `spctl -a -vv`), not the project settings. `spctl` rejecting an Apple Development build is expected; it is not a packaging bug.

### 105. A Second Fake Home Leaked the First
- **Area:** E2E hygiene (`OnboardingSmokeE2ETests`)
- **Symptom:** every full run left one `/tmp/aere-import-home-<uuid>/` folder behind (16 after a night of runs), each holding the generated Chrome, Firefox, Safari and Arc profiles.
- **Root cause:** `testDetectsOnlyTheBrowsersThatArePresent` calls `makeHome` twice (all browsers, then an empty home). `makeHome` stored the home in a single optional, so the second call replaced the first and teardown removed only the empty one. `FakeBrowserHome.remove()` itself was fine; permissions were not the cause.
- **Fix:** the class keeps an array of every home it made and removes each one in `tearDownWithError`.
- **Lesson:** test fixtures that create disk state belong in a list owned by the test case, never in a single slot a helper can overwrite. After a run, check `/tmp/aere-*` as well as the WebsiteDataStore folder.

### 106. The Start Page Pill Read "…dress"
- **Area:** Sidebar (`AddressPillView.layout`)
- **Symptom:** with no page selected (the start page, and the first frame after onboarding hands over), the address pill showed "…dress" instead of "Search or enter address". Spotted in a frame of the re-recorded onboarding video, not by a test.
- **Root cause:** #97 kept the four page tools (Clip to Easel, Boost, Reader, Site Settings) visible whenever the host was empty, treating an empty host as one that "fits". The label then had the pill's width minus the tools' 100 pt and the security glyph's slot, about 55 pt; its head truncation (right for hosts, #95) cut the placeholder from the front.
- **Fix:** with no page the tools fade (they have nothing to act on; they stay in the accessibility tree), and the label also takes the security glyph's slot whenever the glyph is hidden. `AddressPillView.shownTextFits` lets tests check what AppKit would truncate; `RealSiteRegressionsE2ETests.testAddressPillPlaceholderFitsWithNoPage` covers it.
- **Lesson:** `stringValue` says nothing about on-screen truncation. Assert the measured width against the label's frame, and look at the empty state of anything that was tuned for content.

### 107. A Failing Async Test Leaked Its WebKit Data Store
- **Area:** E2E harness (`AereE2ETestCase`, `WebKitTabEngine`)
- **Symptom:** after some runs `~/Library/WebKit/com.sanskarthapa.Aere-Browser/WebsiteDataStore/` held one or more profile folders (20 after the M10 night, one after a focused run whose test failed). Re-running the same classes left nothing, so the leak looked random.
- **Root cause:** with `continueAfterFailure = false`, a failure inside an `async` test makes XCTest stop the host process ("Restarting after unexpected exit, crash, or test timeout") right after the failure is reported. Neither `tearDownWithError` (which removes the session's stores) nor the class `tearDown` sweep runs, so the stores that test opened stay on disk. Reproduced with a throwaway test that opened a tab and failed: one store left every time.
- **Fix:**
  - Under `--ui-testing`, `WebKitTabEngine.dataStore(for:)` appends each newly opened store id to `/tmp/aere-test-datastores.txt` (`testDataStoreLedger`, mode 0600).
  - `AereE2ETestCase.setUp()` (class) removes every listed store that is still on disk and not open in this process, then rewrites the ledger with the ids still present. XCTest's relaunch runs the class setUp again, so the leak is swept in the same `xcodebuild test` run; any later class run sweeps it too.
  - Verified: a deliberately failing test followed by a normal class leaves the folder empty.
- **Lesson:** cleanup in `tearDown` is not guaranteed for async tests. Record created resources somewhere that outlives the process, and sweep only what was recorded: this folder is shared with the real app, so it must never be emptied wholesale.

## Space Colour (M11)

### 108. A Naive Colour Mapping Made the Sidebar Unreadable
- **Area:** `SpaceColor.tint`
- **Symptom (caught while designing, before it shipped):** the first mapping (wheel colour at brightness 0.77–1, mixed over paper by intensity) gave about 2.6 : 1 between ink text and a full-intensity blue in light mode, and about 2.9 : 1 for red. Blue's luminance falls much faster than red's or green's at the same HSB brightness, so no single brightness curve is legible for every hue.
- **Fix:** after mixing, `tint` checks the contrast against ink (light) or chalk (dark). If it is below 7 : 1, a 14-step binary search finds the largest paper-to-colour mix that keeps it. Yellows and greens stay vivid; blues and purples stop where text still reads.
- **Test:** `testTintsHarmoniesPresetsAndStorage` sweeps 40 hues × 4 saturations × 5 intensities × both modes and asserts ≥ 7 : 1 (the worst case is exactly 7.00).
- **Lesson:** when users pick colours that text sits on, guarantee contrast in the model, per colour. Tuning curves by eye fails for some hue.

### 109. A Preview Must End However the Card Goes
- **Area:** `BrowserWindowController.showSpaceColorPicker`
- **Risk:** the picker previews on the window through `spaceColorPreview`, which `reloadSidebar()` prefers over the saved colour. Esc and a click outside each clear it (the first version also had Done and Cancel). But a Space switch or another card can remove the overlay without any of those callbacks; the stale preview would come back the next time that Space is shown.
- **Fix:** the card overrides `overlayDidDismiss()`, which `BrowserRootView.dismissOverlay` calls whenever the card leaves the window, and its `onClosed` clears the preview and reloads. `testPresetPagesEscapeRemoveAllEditorAndCommand` asserts `spaceColorPreview` is nil after Esc and after an outside click.
- **Lesson:** tie temporary window state to the view's lifetime hook, not only to the buttons that normally end it.

### 110. Without Done or Cancel, Esc Needs a Responder in the Card
- **Area:** `SpaceColorPickerCard`
- **Symptom:** the first picker had a Cancel button, and its test closed the card by calling `card.cancelOperation(nil)` directly, so nothing proved a real Esc reached it: the card has no text field, and the window's first responder stays wherever it was (often the web view), which never forwards `cancelOperation:` to an overlay. Copying Zen's and Arc's design removed the buttons, which made Esc the only way to revert.
- **Fix:** the card returns `acceptsFirstResponder = true` and calls `focus(self)` (an async `makeFirstResponder`) in `viewDidMoveToWindow`, so `NSWindow` sends Esc's `cancelOperation:` to it. `testPresetPagesEscapeRemoveAllEditorAndCommand` waits 100 ms, checks `window.firstResponder === card` and sends a real Esc with `driver.pressKey("\u{1b}", keyCode: 53, …)`.
- **Lesson:** a test that calls the action method directly proves the action, not the key path. When a card's only exit is a key, test it with a real key event (see #103).


## History and Clearing Browsing Data (M12a)

### 111. ScribbleToggle Reported "on" After a Click Turned It Off
- **Area:** `Design/ScribbleForms.swift` (`ScribbleToggle`)
- **Symptom:** in `HistorySmokeE2ETests`, after `performClick` on `aere.clearDataCache` the toggle's `isOn` was false but its accessibility value still read "on". VoiceOver would have announced the wrong state for every Scribble toggle the user clicked (Air Traffic Control rules, content blocking, extensions, the clear card).
- **Root cause:** the toggle set its accessibility value in the `state` property's `didSet`. A click flips the button cell's state inside AppKit without calling the overriding `state` setter, so the stored value went stale. Earlier tests only read the value after setting `isOn` in code, which does go through the setter.
- **Fix:** `accessibilityValue()` is overridden to read the live `state` ("on" / "off"); nothing is stored.
- **Lesson:** derive accessibility values from live state instead of caching them in a setter, and test them after a real click, not after a programmatic set.

### 112. History Rows Were Clickable Only After the Next Display Pass
- **Area:** `HistoryCard` (`Features/History/HistoryCards.swift`)
- **Symptom:** a real click on the second History row sometimes did nothing (one focused run in three). The list's scroll view was 44 pt tall, the height of the empty state.
- **Root cause:** the card is presented empty and its rows arrive from an async store read. `rebuild()` set `superview?.needsLayout = true`, so the overlay re-sized the card on the next layout pass. Under the test host the window is occluded and display passes are rare, so the click was hit-tested against the old 44-pt list and landed outside it. A person could hit the same gap by clicking right after pressing ⌘Y.
- **Fix:** `rebuild()` marks the card and calls `overlay.layoutSubtreeIfNeeded()` at once, so rows are where they are drawn as soon as they exist. The test also asserts the hit-tested view is the row before clicking.
- **Lesson:** a view whose size depends on async content must lay its container out when the content lands, not wait for the next pass. Assert `hitTest` before a synthetic click, so a miss fails with the reason.

### 113. Test Searches Matched the Fixture URLs, and visibleRect Lied for a Scrolled-Out Row
- **Area:** `HistorySmokeE2ETests` (test only)
- **Symptoms:**
  - "bulk 0" matched every page: FTS5 indexes the URL too, and `127.0.0.1` gives the token `0`, so the prefix term `"0"*` matched all fixture pages.
  - `title:quokka` was expected to match nothing, but fixture URLs carry `?title=…`, so the word `title` is a URL token and the query matched the Quokka page. The query was still harmless: `ftsQuery` makes `title` a plain term, never a column filter.
  - `NSView.visibleRect` of a row scrolled far out of an `NSScrollView` came back as a 44-pt rect at a negative origin, not empty.
- **Fix:** search assertions use words that occur only in titles ("walla", "wombat"). Scroll checks use `scrollView.documentVisibleRect` intersected with the row's frame. Scrolling is done with real `CGEvent` scroll-wheel events (pixel units), allowing for the clip view stopping a fraction of a point short of the end.
- **Lesson:** history search covers URLs, so fixture hosts and query keys are searchable text. Measure scroll position with `documentVisibleRect`, not `visibleRect`.

### 114. Return Right After Typing Opened the Newest Page, Not the Match
- **Area:** `HistoryCard` (`Features/History/HistoryCards.swift`)
- **Symptom:** in `AdversarialHistoryE2ETests.testReturnRightAfterTypingOpensTheMatchNotTheNewestPage`, typing "bilby" and pressing Return before the search had answered opened "Newest Page", the newest page in history, instead of "Bilby Burrow". A fast typist who presses Return as they finish the word gets the wrong page.
- **Root cause:** Return opened `entries.first`, and `entries` still answered the previous text (the empty search) because the answer for "bilby" arrives from an async store read. The smoke test always waited for the answer before pressing Return.
- **Fix:** the card remembers which search its rows answer (`loadedGeneration`). Return while a newer search is pending records `openFirstForGeneration = generation`, and `show(_:for:generation:)` opens the first match when that answer lands. Typing more starts a newer generation, so a Return pressed for an older text never fires; Return with no match still does nothing.
- **Lesson:** an action on async results must check the results answer the current input. Test keys pressed before the answer, not only after waiting.

### 115. A Search in Flight Brought a Deleted History Row Back
- **Area:** `HistoryCard`
- **Symptom:** pressing × on a row right after changing the search text removed the row, then the search answer arrived and put it back (`["Aardvark", …]` still listed after "Aardvark" was deleted). The store row was gone, so the card showed a page that wasn't in history any more.
- **Root cause:** the search read was queued on the store's serial queue before the delete, so it returned the row. `remove(_:)` changed `entries` but nothing stopped the older answer, which had the current generation, from replacing them.
- **Fix:** `remove(_:)` records the URL in `deletedURLs`, and `show(...)` filters answers through it for the life of the card.
- **Lesson:** an optimistic UI removal must also apply to answers that were already in flight when it happened.

### 116. Ticking a Box While Clearing Woke Clear Up for a Second Run
- **Area:** `ClearBrowsingDataCard`
- **Symptom:** after pressing Clear, ticking any toggle re-enabled the button (still titled "Clearing…"); pressing it started a second clear while the first was running, and the first one's end reset `isClearingBrowsingData` while the second still ran.
- **Root cause:** `setBusy(true)` disabled only Clear and Cancel; the toggles' action recomputed `clearButton.isEnabled` from the ticks alone.
- **Fix:** the card has `isBusy`. `setBusy` disables the three toggles and the range picker, `toggled()` and `clearClicked()` respect `isBusy`, and the controller's outside-click guard reads `card.isBusy` instead of the button title.
- **Lesson:** a busy state has to rest every control that feeds the busy action, not just the action's button.

### 117. WebKit Lists No Storage Record for an IPv6-Literal Origin
- **Area:** Forget This Site (`WebKitTabEngine.forgetWebsiteData`), WebKit behaviour
- **Symptom:** forgetting `http://[::1]:<port>` removed its history and cookie, but its localStorage survived. `dataRecords(ofTypes: allWebsiteDataTypes())` returned `::1: [Cookies]` only, while `127.0.0.1` and `localhost` records listed `LocalStorage` and `MemoryCache` too.
- **Root cause:** WebKit does not report storage records for IPv6-literal origins, so a record-based removal can't reach that storage. A time-based `removeData(ofTypes:modifiedSince:)` (Clear Browsing Data) does remove it.
- **Fix:** none in the app (no public API reaches it per site). `AdversarialHistoryE2ETests.testForgetThisSiteOnTheIPv6LoopbackKeepsTheOtherLoopbackSites` checks history and cookies go, the other loopback sites keep everything, prints what WebKit does with the storage, and checks Clear Browsing Data (Last Hour) removes it.
- **Lesson:** "every data record of the site" is only as complete as WebKit's record list; check each data type, not just the record names.

### 118. `NSPrintOperation.run()` Hangs on WebKit's Print Operation
- **Area:** Print (`WebKitTabEngine.runPrint`, `Engine/PageOutput.swift`), WebKit/AppKit behaviour
- **Symptom:** with the operation from `WKWebView.printOperation(with:)` run by `operation.run()` (no panels, saving to a PDF under tests), the test host stopped responding and the test never finished.
- **Root cause:** WebKit renders the printed pages in the web content process and delivers them to `WKPrintingView` asynchronously on the main thread. `run()` is synchronous and blocks the main thread, so the pages never arrive.
- **Fix:** run it window-modal, `runModal(for: window, delegate:didRun:contextInfo:)`, with a small `PrintRunner` object that keeps itself alive until AppKit's `didRun` callback. In the app that is also what shows the print panel as a sheet; under tests the same path saves the PDF with `showsPrintPanel = false`, `showsProgressPanel = false` and `jobDisposition = .save`.
- **Lesson:** never run WebKit's print operation synchronously; the main thread has to keep running while it prints. `WKPrintingView` starts with a zero frame and that is fine (setting a frame changes nothing).

### 119. `createPDF` Slices Cut Lines of Text in Half
- **Area:** Export as PDF (`WebKitTab.makePDF`, `PageOutput.pageSlices`)
- **Symptom:** the first version cut the whole-page render into paper-height slices at fixed heights. The line crossing each cut was split: its top half ended one page and its bottom half began the next, and PDFKit's text for the first page ended "…about ombats quokkas and bilbies long enough to rap" (glyphs cut through were lost).
- **Root cause:** `WKPDFConfiguration.rect` renders exactly the rectangle asked for, with no notion of lines or page breaks (unlike printing, which paginates with layout).
- **Fix:** before slicing, a script in Aere's content world lists every text line box (`Range.getClientRects` over text nodes) and small replaced elements; each cut moves up to the top of whatever it would cross (never above half a page). Short slices get blank paper below so every page keeps the paper's shape. The test checks every page holds only whole paragraphs and each paragraph appears once.
- **Lesson:** cutting a rendered page into pages needs the layout's line boxes; check the PDF's per-page text, not just that the markers exist somewhere.

### 120. A Test Kept the Old Window Across a Relaunch and Its Download Vanished
- **Area:** `PrintSaveSmokeE2ETests` (test only)
- **Symptom:** after `relaunchSession(storageID:)`, a download opened in the test never appeared in the new engine's `DownloadCenter.items`, though the fixture server saw the request and the tab loaded.
- **Root cause:** the test had bound `let browser = try browser` before the relaunch and kept using it. That old `BrowserWindowController` (and its old workspace and engine) stayed alive through the test's reference, so the tab and its download went to the old session's `DownloadCenter`.
- **Fix:** after a relaunch, read `self.browser` / `self.engine` again.
- **Lesson:** a relaunch makes new controllers; any controller, engine or workspace bound before it is a different, still-working session. Re-read them after every `relaunchSession`.

### 121. `createPDF` Splits a Page Taller Than 14 400 pt, and the Export Read Only the First
- **Area:** Export as PDF (`WebKitTab.makePDF`, `PageOutput.renderedPageSize`), WebKit behaviour
- **Symptom:** (M12b QA) a 320 000 px page exported 14 pages and a 36 000 px article lost everything after about 14 400 px, with "Saved" and no warning. The 160-paragraph smoke page was shorter than that, so nothing caught it.
- **Root cause:** `WKWebView.createPDF` without a rect returns a page taller than 14 400 pt (the PDF page-size limit) as several PDF pages of at most 14 400 pt each. `makePDF` took the page's height from the first PDF page only (`firstPageSize`), so the slices stopped there. Slices with `WKPDFConfiguration.rect` far below 14 400 still render fine.
- **Fix:** `PageOutput.renderedPageSize` adds up the heights of all the PDF's pages (width from the widest). The 200-page cap now says so in the notice ("Saved “x.pdf” (the first 200 pages)").
- **Lesson:** test exports with pages past every size limit (14 400 pt, the page cap), not just "several viewports"; read every page of WebKit's PDF.

### 122. A Navigation During an Export Mixed Two Pages Into One PDF
- **Area:** Export as PDF (`WebKitTab.makePDF`)
- **Symptom:** (M12b QA) loading another page into the tab right after Export as PDF saved a 12-page file with 38 of the old page's 240 paragraphs and blank pages (the old page's slices rendered from the new, short page).
- **Root cause:** the export renders the page once to measure it, reads line boxes, then renders each slice in turn; nothing checked that the document was still the same between those steps.
- **Fix:** before the first render a token is stored on the document in the `"aere"` content world (`window.__aereExportMark`); the line-box script and a check after every slice require it. A new document has a fresh world, so the token is gone and the export stops with `PageOutputError.pageChanged` ("The page changed while it was being exported as a PDF. Try again."). Checking after each slice (not before) means a slice that came back is known to be the marked page's. If the script world can't run, the old unchecked fixed-height cuts are used.
- **Lesson:** a multi-step capture of live content needs an identity check after each step; per-document isolated-world globals are a cheap document identity.

### 123. "Ask Where to Save" Deleted the File It Was Replacing Before the Download Finished
- **Area:** `DownloadCenter.askForDestination` (M12b)
- **Symptom:** (M12b QA) choosing an existing file in the save panel removed it at once (WebKit refuses an existing destination); when the download then failed mid-stream, the old file was gone and a 64 KB partial download sat in its place. Choosing an existing folder deleted the folder and its contents (`removeItem` is recursive).
- **Root cause:** "replace" was done up front with `FileManager.removeItem`; WebKit leaves the partial file at the destination when a download fails.
- **Fix:** the old file is moved into a temporary folder on the same volume (`url(for: .itemReplacementDirectory, …)`), deleted in `downloadDidFinish`, and put back in `didFailWithError` and after `cancel` (the partial file removed first). A folder, or a path another running download holds, gets a numbered name beside it instead. Tested with a fixture response whose Content-Length is larger than its body (new `HTTPResponse.declaredLength`).
- **Lesson:** "replace" should only become final when the new content is complete; and never pass a user-chosen path to a recursive delete without checking it's a file.

### 124. Page Breaks at a Line's Edge Duplicated or Split That Line in the PDF Text
- **Area:** Export as PDF (`PageOutput.pageSlices`, `WebKitTab.makePDF`)
- **Symptom:** (M12b QA) at 150 % zoom page 4 began with a stray "q" (the descender of the last line on page 3); at 75 % zoom, and at 100 % for paragraphs that wrap, a line touching a cut was in both pages' text, so the PDF's text had it twice (search and copy show it twice; visually it was clipped away).
- **Root cause:** cuts were placed exactly at the top of the next line. Where lines touch (wrapped text) or the CSS-to-PDF mapping is fractional (zoom), WebKit paints a line that touches a slice's rect into that slice (clipped) and PDFKit reads the clipped glyphs as text; a fractional rect edge also let a sliver of the line above through.
- **Fix:** `pageSlices` cuts in the middle of the lowest real gap (≥ 2 units no box covers) in the lower half of the sheet, and only falls back to the top of the crossing line when there is no gap (one paragraph longer than half a page). Slice edges are rounded up to whole units. Probes showed every cut inside a paragraph gap is clean at 75 %, 100 % and 150 %.
- **Lesson:** check exported PDF text for duplicates as well as losses, at more than one zoom, and with text that wraps; a visually clean cut can still put text on two pages.

### 125. Smaller Print / Save Findings
- **Area:** `PageOutputError.message`, `PageOutput.suggestedFilename`, `BrowserRootView.layout` (M12b QA)
- **Symptom / fix:**
  - The failure notice read "Couldn't export as a PDF this page: …"; each action now has a `failurePrefix` ("Couldn't export this page as a PDF").
  - A title of only zero-width characters or combining marks gave a file name that looked like ".pdf" (U+200D survives the sanitizer, which must keep ZWJ for emoji); a name with no visible character now becomes "Untitled.<ext>".
  - In a narrow window the find bar spilled out of the page card over the sidebar: its x came from its full width while its width was clamped. Fixed by computing x from the clamped width (pre-existing since M5, found by the notice layout test).
  - PDFKit reads some CJK glyphs back as Kangxi radicals (日 as U+2F47); compare PDF text NFKC-normalised in tests. Not an Aere bug.
- **Lesson:** look at snapshots of new UI in a small window: the neighbours of a new view are where layout bugs show.

### 126. Real Key Presses Ended Up in the Next Field: Keys and Clicks Travel in Separate Queues
- **Area:** E2E typing into web pages (`PasswordsSmokeE2ETests.type(_:into:…)`, M12c)
- **Symptom:** typing "alice" into `#user` and then "Fake-pass-1" into `#pass` with `driver.typeKeys` left `#pass` holding a single letter of the user name ("i"), and the password nowhere.
- **Root cause:** `WebPageProxy` keeps key events and mouse events in separate queues to the web process, and each key waits for the previous one's ack. The real click into `#pass` overtook the user name's last keys, which then landed in `#pass`. The test also read the value before the password's keys had arrived.
- **Fix:** after typing into a field, wait until the page reports that field's value is the whole text, and only then click the next field (`type(_:into:in:window:)`).
- **Lesson:** after real key events into a `WKWebView`, wait for the page to show their effect before sending a mouse event or reading state. Order between event kinds is not kept.

### 127. A Wrong Password Was Offered for Saving When the Page Was Left Later
- **Area:** `PasswordPageScript` (M12c)
- **Symptom:** a script login with a wrong password showed "Wrong password" and kept the form, so nothing was offered. When the user then went to another page, the wrong password was offered for saving.
- **Root cause:** a pending (watched) attempt was flushed on `pagehide`, however long ago it was made. That flush exists for script logins that navigate right after their fetch (the old page's script never sees the URL change).
- **Fix:** `pagehide` reports only an attempt made in the last 3 s. Typing into a password field again (a trusted `input` event) forgets the pending attempt.
- **Lesson:** "the page went away" is a success signal only shortly after the action. Tie heuristics to time and to the user retrying, and test the failure path followed by an unrelated navigation.

### 128. A Dismissed Suggestions Card Stayed On Screen Until the Next Run-Loop Turn
- **Area:** `PasswordSuggestionsLayer`, `TabPaneView` (M12c)
- **Symptom:** after Esc the suggestions card was still in the window (a test checking right after the key failed). A second Esc or Return in that moment would have reached a card on its way out. A test holding the card from before Esc then read a stale instance after the card came back.
- **Root cause:** dismissing clears `TabWebState.passwordSuggestions`. `ObservationLoop` delivers that change on a later main-actor task, and only then does `TabPaneView` remove the layer. Showing the card again builds a new layer and card.
- **Fix:** `dismiss()` and `choose(_:)` hide the layer at once (`isHidden`), and `update` shows it again if the same layer is reused. `PasswordSuggestionsLayer.visible(in:)` skips hidden layers. Tests look the card up again after it reappears.
- **Lesson:** UI driven by `@Observable` state through `ObservationLoop` changes one turn later. Anything that must vanish on a key press should also change its own view state at once.

### 129. Overlays Inside the Page Pane Must Be Full-Size Pass-Through Layers
- **Area:** `TabPaneView` (`WebViewHostContainerView.swift`), the password banner and suggestions (M12c)
- **Symptom:** (a design constraint found by reading the code while building, not a failure seen at run time) a suggestions card added as a small subview of the pane would be stretched over the whole page on the next layout and swallow every click.
- **Root cause:** `TabPaneView.layout` sets every subview's frame to its bounds (the web view, notices, the crash card).
- **Fix:** the banner (`TabNoticeView` in `isBanner` mode) and `PasswordSuggestionsLayer` are full-size views that draw their card inside and return `nil` from `hitTest` outside it. They are added below the modal notice view, so a crash or JS dialog card still covers them.
- **Lesson:** before adding a view to a container, read the container's `layout`. In this pane, "an overlay" means a full-size layer that lets clicks through.

### 130. Smaller Password Findings
- **Area:** M12c
- **Findings:**
  - `WKSecurityOrigin.port` is 0 for a default port. `PasswordPolicy.origin(scheme:host:port:)` drops 0, 80 and 443, so frame origins match URL origins (unit-tested).
  - A just-added card's rows have zero frames until the window lays out. A hit test or frame check right after showing it reads the wrong view: call `window.layoutIfNeeded()` first (test-only).
  - A Tools menu item titled "Passwords…" was found disabled by the menu audit (`ShortcutsAudit.testMenuBarItemsRunTheirActions`). The audit looks items up by title, and macOS adds its own Edit ▸ AutoFill ▸ Passwords… (it opens the system Passwords app and is disabled without a text field), which was found first. Two items with the same title would also confuse people. The Tools item is now "Saved Passwords…" (`AppCommand.menuTitle`).
  - Under the test host `NSPasteboard.general` must not be written: tests and the clipboard-clearing timer would race the user's own copies. A private `NSPasteboard(name:)`, released with `releaseGlobally()` on teardown, is used instead, and tests check that `NSPasteboard.general.changeCount` didn't move.

### 131. The E2E Suite Was Audible, and a Silent Fixture Video Paused in Hidden Tabs
- **Area:** test fixtures (`LocalHTTPFixtureServer.toneWAV`, `sampleMP4`), `AereSound`, every window's `noResponder(for:)`
- **Symptom:** the owner heard a looping "call beep" and random system beeps while the suite ran on their Mac. Separately, two video tests (`CrossFeatureContentE2ETests.testHibernationSparesTheTabPlayingVideo`, `ScenarioWorkflowsE2ETests.testLectureVideoNotesSplitMiniPlayerAndHibernation`) started failing on the same afternoon on an unchanged checkout: the video reported paused.
- **Root cause:**
  - The beep was the audio fixture: an 8-bit 440 Hz tone at about −27 dBFS, looped.
  - The other sounds were `NSSound.beep()` calls that only the M12a ones skipped under tests, plus AppKit's own beep when a test sends a key nothing handles (the shortcut and keyboard audits do that on purpose).
  - The video fixture had no audio track. A probe showed WebKit pausing it the moment its page became hidden (`visibilitychange` → `pause`), which is what a background tab is. It had kept playing in earlier runs that day, so the trigger is host state, not Aere code; a video with an audio track is not paused.
- **Fix:**
  - The tone is now 16-bit at one step of amplitude (about −90 dBFS), so WebKit still plays it but nobody hears it.
  - Every beep goes through `AereSound.beep()`, which counts instead of playing under the XCTest host or `--ui-testing`.
  - `BrowserWindow`, `LittleArcPanel`, `CommandBarPanel` and `OnboardingWindow` override `noResponder(for:)` to do the same for unhandled keys.
  - The fixture MP4 has an inaudible AAC track (two steps of amplitude). Each track is fed from its own queue with `requestMediaDataWhenReady`; feeding both from one loop deadlocked the writer, and the page load timed out.
- **Lesson:** tests run on the owner's working Mac, so fixtures must be silent and test-only beeps suppressed. Media fixtures should look like real media (a video with sound), or WebKit's power rules for silent video decide the result.

### 132. A Page Could Open the Suggestion Card Under a Click That Was Already Coming ("Click Twice" Bait)
- **Area:** `PasswordSuggestionsLayer` / `PasswordSuggestionRowView` (M12c QA)
- **Symptom:** `AdversarialPasswordsE2ETests.testNothingFillsWithoutAChoiceAndEarlyOrBackgroundClicksDont`: a page button ("Click twice to win") whose click handler focuses the user name field opened the card with its first row right under the pointer. The second click of a double click landed on the row and filled the saved login into the page (`fillCount` 1 without the fix). The page then reads the field, so a script on the site (an ad, an injected widget) gets a password the user never chose to fill.
- **Root cause:** a row filled on any mouse-up, however new the card was. A page decides when (programmatic `focus()`) and where (the field's position) the card appears.
- **Fix:** the layer remembers when the card was last placed (`placedAt`: shown, shown again, or moved by a scroll or resize) and ignores pointer clicks for `PasswordSuggestionsLayer.clickDelay` (0.5 s) after that (`ignoredEarlyClicks` counts them). Keys (↓ / ↑ + Return) and accessibility presses are not delayed: the page can't send those. Chrome ignores early clicks on its autofill popup the same way.
- **Lesson:** any browser UI that appears where and when a page chooses, and acts on one click, needs a short "not yet" window. Test it with a click that lands at the same point as the one that summoned it.

### 133. A Background Tab Could Prepare Suggestions Behind the User's Back
- **Area:** `PasswordManager.tab(_:didFocusLoginFieldAt:…)` (M12c QA)
- **Symptom:** a tab opened in the background ran `document.getElementById('user').focus()`; WebKit still fired `focusin`, and the tab's `passwordSuggestions` was set (`PasswordSuggestions(origin: …, focusSequence: 1)` in the failing assertion). Switching to the tab would show a card the user never asked for, at a moment the page chose.
- **Root cause:** suggestions checked the origin and incognito but not that the page had keyboard focus. Dismissal already happened on `resignFirstResponder` / leaving the window, but nothing stopped them from being set while the web view had no window.
- **Fix:** `PasswordManager.pageHasKeyboardFocus(_:)`: the web view is in a window and is (or contains) that window's first responder, checked when the focus message arrives and again after the logins are read.
- **Lesson:** "the user is looking at this page" is a separate condition from "this page is allowed". A page script runs in hidden tabs too; check visibility and focus natively.

### 134. Suggestions and Fills Went to Fields the User Couldn't See
- **Area:** `PasswordPageScript` (M12c QA)
- **Symptom:** `testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled`: focusing a login field inside an `opacity: 0` wrapper (also one at `left: -9999px`, or a 2 × 2 px one) by script showed the card. A login form a third-party script injects invisibly could then be filled by one stray click. A visible user name field with a transparent password field also got the password.
- **Root cause:** `visible()` only rejected `display: none`, `visibility: hidden` and boxes under 1 px. Opacity (on the field or any ancestor), the viewport and tiny sizes weren't considered.
- **Fix:** `seen(el)` = `visible` + no transparent ancestor + at least 4 × 4 px; `onScreen(el)` = `seen` + intersects the viewport. Focus is reported only for an `onScreen` field (also for the click that brings a dismissed card back). A field that scrolls out of view posts `loginFieldBlur`, so the card goes. `fill` refuses when the anchor isn't on screen (`'hidden-field'`) and puts the user name / password only into `seen` fields (a password field below the fold still fills). Detection of submits is unchanged.
- **Lesson:** "visible" for a password manager means "a person can see it": opacity, viewport and size, not only CSS display.

### 135. Reflection Printed the Password a Save Offer Holds
- **Area:** `PasswordSaveOffer` (M12c QA)
- **Symptom:** `dump(offer)` (and `Mirror(reflecting:)`) listed the stored `secret` property, so the password appeared in the dump even though `description` / `debugDescription` were redacted.
- **Fix:** `PasswordSaveOffer` is `CustomReflectable`; its mirror lists kind, origin, user name and `password: "<redacted>"`.
- **Lesson:** redacting `description` isn't enough for a type that holds a secret: `dump`, `Mirror` and SwiftUI/AppKit debug tools reflect over stored properties. Provide a custom mirror too, and test with `dump`.

### 136. Smaller Password QA Findings
- **Area:** M12c QA (`AdversarialPasswordsE2ETests`)
- **Findings:**
  - `WKWebView.url` names the new origin as soon as a navigation starts, while the old page is still on screen. A test that waited for `state.url` and then checked the card ran before the commit (the card was still up, correctly). Wait for the new document (`location.host` from the page) instead. A choice made in that window is refused natively (`fill refused`), so it is safe, just not useful.
  - A fixture form with `<button id="submit">` makes `form.submit` the button (DOM clobbering). Call `HTMLFormElement.prototype.submit.call(form)`.
  - The suggestion card shows at most 6 logins, sorted by user name. With more on one site, the rest can't be filled from the card (only copied from the Passwords card). Not changed; noted in the 12c limits.
  - The Passwords card rebuilds every row on each search keystroke: 530 logins open in about 0.38 s and each keystroke takes about 0.16 s. Usable, but a candidate for row reuse in M17.
  - A GET login form puts the password in the URL; History keeps that URL (as in Safari and Chrome). It is the site's leak; documented, not changed.

### 137. Nonisolated Async Work Still Ran on the Main Actor (Language Detection)
- **Area:** `PageTranslationManager.detect` / `FakePageTranslator` (M12d)
- **Symptom:** none shipped. Under `SWIFT_APPROACHABLE_CONCURRENCY = YES`, a `nonisolated async` function runs on the *caller's* actor (nonisolated(nonsending) by default). `NLLanguageRecognizer` called from a `nonisolated async` helper, awaited from `@MainActor` code, would run on the main thread. A first build also failed with "'async' call in an autoclosure that does not support concurrency" for `finished && (await status(...)) == .installed`.
- **Fix:** the recognizer (and the fake's word mapping) run in `Task.detached(priority: .utility) { … }.value`, with only the 4000-character sample passed in. The download result is read with `guard finished else { return false }; return await status(...) == .installed`.
- **Lesson:** in this project "nonisolated" does not mean "off the main thread" for async functions. Use `Task.detached` (or an actor) for CPU work, and keep `await` out of `&&` / `||` / `??` right-hand sides (they are autoclosures).

### 138. A Big Added Subtree Was Only Partly Translated
- **Area:** `TranslationPageScript` `flush` (M12d)
- **Symptom:** `TranslationSmokeE2ETests.testDynamicContent`: a page that appended one `div` holding 1000 paragraphs while translated got its first 400 translated; the rest stayed French ("1000 added paragraphs are all translated" failed after 15 s).
- **Root cause:** the observer records the added `div` once. `flush` removed it from the pending set, walked it with a 400-item budget, and stopped there. The rest of the subtree was never visited again.
- **Fix:** when `collect` stops because the budget is full, the node goes back on the pending list and the flush ends; the next flush (250 ms later) walks it again. Text already sent is skipped because its node still holds its original (`considerText` returns for a known, unchanged entry).
- **Lesson:** a bounded batch over a tree must remember where it stopped (or be able to resume by skipping finished work). Test dynamic content with one big insertion, not only many small ones.

### 139. Command Bar Keywords Matched the Start of Site Names
- **Area:** `CommandBarController` app-command matching (M12d)
- **Symptom:** typing "languagetool.org" (keyword "language") or "printables.com" (keyword "print") put the app command first, so Return ran Translate Page / Print instead of opening the site.
- **Root cause:** a keyword matched when the query started with it, whatever came next.
- **Fix:** a keyword matches the start of the query only when the query ends there or continues with whitespace ("translate this", "print"). Prefixes of a keyword ("transl") still match as before.
- **Lesson:** command keywords that are ordinary words are also the start of domain names. Test a few real host names against the command list.

### 140. Back Brought a Translated Page Out of the Back-Forward Cache
- **Area:** `TranslationPageScript` / `PageTranslationManager.tabDidCommit` (M12d)
- **Symptom:** after translating a page and following a link, Back restored the page from WebKit's back-forward cache with the translated text, while the native state (reset on every commit) said "original" and the glyph offered to translate.
- **Root cause:** a cached page keeps its DOM and its aere-world script state; native code treats each commit as a new document.
- **Fix:** the page script listens for `pageshow` with `event.persisted` and, if a session is active, restores the originals. `testNavigationEndsTheTranslation` checks `body.innerHTML` after Back is the untranslated original and that the page translates again normally.
- **Lesson:** per-document state kept natively must handle the back-forward cache: a "new" commit can bring back an old document, scripts and all.

### 141. SwiftUI `.commands` Titles Don't Follow an `@Observable` Until the Menu Is Rebuilt
- **Area:** View ▸ Translate Page / Show Original (`TranslationMenuModel`, M12d)
- **Symptom:** `testCommandBarAndMenuToggle` waited 5 s after a translation for a menu item titled "Show Original"; the item still read "Translate Page" (`NSMenu.update()` doesn't rebuild SwiftUI's commands).
- **Root cause:** SwiftUI re-reads `Button(TranslationMenuModel.shared.title)` when it rebuilds the menu (on opening it), not when the observable changes. Anything that reads the menu without opening it (VoiceOver's menu reading, Help ▸ search, tests) sees the old title.
- **Fix:** `TranslationMenuModel.syncMenuBarItem()` renames the `NSMenuItem` with the stale title when the state changes. SwiftUI's own rebuild gives the same title, so the two never disagree.
- **Lesson:** for a dynamic menu title in a SwiftUI `App`, don't rely on observation alone; update the `NSMenuItem` too, and test by reading `NSApp.mainMenu` without opening it.

### 142. Smaller Translation Findings
- **Area:** M12d (`TranslationSmokeE2ETests`)
- **Findings:**
  - Text without letters isn't sent (`2024 — 42 %`, " 2999."), so `<p>Le chat … <b>petit</b> 2999.</p>` is two strings, not three. The performance fixture's count was corrected to 6000 for 3000 paragraphs.
  - "Always translate" first translated only when the card had already checked the pair's status. Right after picking a new target that status is unknown, so turning it on did nothing. It now asks the manager to translate, which reports a download or an unsupported pair itself.
  - The card's Translate button is disabled until the pair's status is known (a few ms with the fake, longer with Apple's framework). Tests wait for `model.availability` before pressing.
  - Opening the card again makes a new `TranslateCard`; a test that kept the first instance read a dismissed card. Look the card up again after reopening it.
  - In the narrow test windows the page tools (and the glyph) fade because "127.0.0.1" doesn't fit next to them (M10 rule, #95/#97). The glyph is still hit-testable and pressed for real; the glyph snapshot sets its alpha for the picture only.

### 143. A Random Id on the Page Sometimes Decided Its Language
- **Area:** `TranslationLanguage.recognise` (M12d, found by the full suite)
- **Symptom:** `ShortcutsAuditE2ETests.testMenuBarItemsRunTheirActions` passed alone but failed in the full run: View ▸ Translate Page translated the audit's English field page (`XCTAssertEqual failed: ("1") is not equal to ("0") - An English page isn't translated`). The page shows a fresh UUID (its load token) above one short English line.
- **Root cause:** `NLLanguageRecognizer` reads hex ids as words. Measured over 2000 random UUIDs with that page's text: 1873 English, 76 below the confidence bar, and 51 confidently wrong (46 Portuguese, 2 Hungarian, 2 Dutch, 1 Indonesian). The recognizer path ran because the page has no `lang`.
- **Fix:** `recognise` drops every whitespace-separated word containing a digit (ids, hashes, versions, sizes) before counting letters and recognising. The same text is then English at 0.99. `testDetectionAndButtonVisibility` checks 500 random UUIDs with that text all come out English.
- **Lesson:** language detection on short pages is swayed by non-words. Clean the sample (codes, ids, numbers) before guessing, and expect flaky detection to show up only across many runs. A test that passes alone can still hide a 2 % failure.

### 144. The Translate Glyph Was Invisible Unless You Pointed at the Pill
- **Area:** `AddressPillView` / `SidebarView` page tools (M12d QA)
- **Symptom:** `AdversarialTranslationE2ETests.testTranslateGlyphShowsWithoutHoveringWheneverTheHostFits`: on a French page at "127.0.0.1", default window and sidebar, the glyph's alpha was 0. Lesson #142 had noted it as a test-window quirk; it was every window and every host.
- **Root cause:** the pill is 228 pt; the label starts at 42 pt and the lock takes 32, so the host had 154 pt minus the tools. Four M10 tools (100 pt) left 54 pt, five (125 pt) left 29 pt: no real host fits, so the M10 fade (#95/#97) hid every tool, the new glyph included. A feature that only shows on pages in another language was only discoverable by hovering.
- **Fix:** `AddressPillView.toolsMode` (`all` / `compact` / `none`). When the host doesn't fit beside all the tools but its shortened form (whole leading labels dropped, never past the registrable domain, M10) fits beside one 25 pt slot (`compactInset`, set only while translation is offered), the glyph stays at full ink and the other tools fade. The glyph now takes the end slot (Site Settings moves one left) so hovering, which brings the others back, doesn't move it under the pointer. Pages that don't offer translation keep the M10 layout exactly.
- **Lesson:** a "fade when crowded" rule needs a priority: decide which tool is the page's one contextual offer and keep it. Check a new tool's visibility at the default size with a pixel test, not only that it exists and can be pressed.

### 145. A Translated `<option>` Changed What the Form Submitted
- **Area:** `TranslationPageScript.blocked` (M12d QA)
- **Symptom:** found while writing `testShowOriginalRestoresFormsEditsAndSelection`: the M12d smoke test expected a value-less `<option>Le chat</option>` to read "The cat" while translated. In HTML an option without a `value` attribute submits its text, so a `<select name="couleur"><option>Rouge</option>…` would submit the translated word and the page's own `select.value` would change. (Fixed before the first QA run, so the bad `FormData` was reasoned from the spec, not captured; the test now checks `FormData` and `select.value` stay in the original.)
- **Root cause:** an `<option>` without a `value` attribute uses its text as its value. Translating the text translated the data.
- **Fix:** options without a `value` attribute are skipped (their dropdown labels stay in the original); options with one are translated. Datalist options follow the same rule.
- **Lesson:** in HTML some text *is* data: value-less options (and `<input type=submit value=…>`, which was already skipped). Check `FormData` before and after translating.

### 146. `lang="xx"` Made a Page "in xx"
- **Area:** `TranslationLanguage.normalized` (M12d QA)
- **Symptom:** a German page with `lang="xx"` (or `"qq-QQ"`) was detected as `xx`, offered for translation, and the card could only say the pair can't be translated. The recognizer, which would have said German, never ran.
- **Fix:** the primary subtag must pass `Locale.LanguageCode(_:).isISOLanguage`; withdrawn codes are mapped (`iw` → `he`, `in` → `id`, `ji` → `yi`, `jw` → `jv`, `mo` → `ro`). Anything else counts as no `lang`.
- **Lesson:** "two or three ASCII letters" isn't a language. Validate page-supplied codes against a real list before trusting them over the text.

### 147. A Page Mislabelled With Your Own Language Could Never Be Translated
- **Area:** `PageTranslationManager.detect` (M12d QA)
- **Symptom:** a long French page with `lang="en-US"` (a common CMS template mistake): no glyph, and Translate Page answered "This page is already in English." There was no way to translate it.
- **Fix:** only when the declared language is the preferred language or the target, the sample also goes through `NLLanguageRecognizer`; at least 200 letters at confidence ≥ 0.9 for another language overrides the declaration (`detected fr (recognizer over lang en)`). A declaration of any other language still wins (the smoke test's French-declared English page stays French), and short or uncertain text keeps the declaration.
- **Lesson:** trusting `lang` is right until it hides the feature entirely. Override it only in the case where trusting it makes the page untranslatable, and only on strong evidence.

### 148. An Empty Answer Blanked the Page's Text
- **Area:** `PageTranslationManager.drain` (M12d QA)
- **Symptom:** with a model answering `""` (or whitespace) for some strings, those texts disappeared from the page while translated.
- **Fix:** blank answers aren't written; that text keeps its original. Wrong counts still fail the whole translation and restore the page.
- **Lesson:** validate each answer, not only the batch's shape. A translation that removes visible text is worse than none.

### 149. A Page Cut at the Cap Said "Translated"
- **Area:** `PageTranslationManager.translatedMessage` (M12d QA)
- **Symptom:** a 50,000-node page: the first pass stops at 30,000 strings (`maxItems`), the rest stays French, and the status line said "Translated from French to English."
- **Fix:** the job remembers `truncated`; the message becomes "Translated the first 30,000 pieces of text from French to English. This page is too long to translate the rest."
- **Lesson:** when a bound silently leaves work undone, say so where the user looks.

### 150. Plurals Stopped Finding Commands After #139
- **Area:** `CommandBarSuggestion.suggestions` (M12d QA)
- **Symptom:** after keywords had to be whole words (#139), "boosts", "translations" and "easels" no longer offered Boost This Site, Translate Page or New Easel (they did before). Prefixes ("hist", "transl", "pass") still worked.
- **Fix:** a keyword followed by one "s" and then the end or a space still counts as the word. Site names stay addresses: "printables.com", "boost.org", "languages.example", "printing" and "boosted" aren't commands.
- **Lesson:** when tightening a matcher, test every prefix of every title and keyword and the obvious inflections, not only the false positive being fixed. `testCommandBarFindsCommandsByPrefixesButNotSiteNames` does that for all commands.

### 151. Smaller Translation QA Findings
- **Area:** M12d (`AdversarialTranslationE2ETests`)
- **Findings:**
  - WebKit's HTML parser splits long text into Text nodes of 65,536 characters: a 1 MB paragraph is 16 nodes. Each is over the 20,000-character item limit, so none is sent. Tests that read `firstChild.length` of big text see 65,536.
  - `evaluateJavaScript` scripts run at global scope: two `const r = …` in one test fail with "Can't create duplicate variable". Wrap test scripts in `{ … } 0` or an arrow function.
  - The page tools' "fade" is `alphaValue`, and `cacheDisplay` honours it: a faded glyph has 0 ink pixels in the sidebar capture, so a pixel check of visibility is meaningful (349 / 342 px when shown).
  - The glyph's alpha follows the pill's next layout after the language is known; tests wait for the accessibility value, then lay out, before reading it.
  - A 50,000-span single-block page translates in ~15 s even with the instant fake (~60 ms per batch: each write relays out the whole block before the next round trip); 6000 nodes in paragraphs take 63 ms. M17 candidate.
  - A page that reverts every translated change ping-pongs with the observer (~1100 strings a second for 300 nodes) until Show Original or the 20,000-string dynamic limit. Bounded; not changed.
  - Text the page makes editable after translation can be saved by the page in English (Chrome does the same); `translate="yes"` inside `translate="no"` isn't translated; an SPA's same-document language switch isn't re-detected. Documented in the 12d limits.

### 152. WKWebView Already Has an Inert `Notification`
- **Area:** `NotificationPageScript` (M12e)
- **Symptom:** before the shim, `typeof Notification` was already `"function"` in a WKWebView page: `Notification.permission` read `"default"`, `requestPermission()` resolved `"denied"` without asking, and `new Notification(…)` fired `error`. WebKit ships the interface but an app can't serve it through public API.
- **Fix:** the page-world shim replaces `window.Notification` (writable, configurable, non-enumerable, like the built-in) in secure contexts only. Where it doesn't run (insecure pages, cross-origin iframes, `about:blank` frames) WebKit's inert object stays, which is what Safari pages there see too.
- **Lesson:** feature-detecting with `'Notification' in window` says nothing in a WKWebView. Probe what the object does before deciding to shim or to remove it; removing it would make Aere differ from Safari.

### 153. `delete window.webkit` Does Nothing
- **Area:** `NotificationPageScript` (M12e)
- **Symptom:** the shim tried to hide its handler with `delete window.webkit`; it returned `false` and `window.webkit.messageHandlers.aereNotifications` stayed reachable. The property is non-configurable.
- **Fix:** `Reflect.set(window, 'webkit', undefined)` (the property is writable). Pages then read `typeof window.webkit === 'undefined'`; `'webkit' in window` stays true. The handler lives on only in the shim's closure, and the native side validates every message anyway (it is not a security boundary).
- **Lesson:** check property descriptors before relying on `delete`; in sloppy mode a failed delete is silent.

### 154. `Notification.permission` Is Read Before Any Round Trip
- **Area:** `WebKitTab.prepareNotificationShim`, `NotificationBake` (M12e)
- **Symptom:** a design problem, not a crash: `permission` is synchronous, and sites read it in an inline `<head>` script. An asked-for value (message → native → reply) arrives too late, so an allowed site would read `"default"` on load and ask again.
- **Fix:** the shim's source carries the permission for the origin being loaded (`NotificationBake`). In `decidePolicyFor navigationResponse` (main frame) the tab computes the bake for the response's origin and, if it changed, rebuilds its user scripts before WebKit creates the document; the shim uses the bake only when `location.origin` matches it. Later changes arrive over the long-poll `sync` message. Tests read `window.early` from an inline script after a relaunch and after a cross-site navigation.
- **Lesson:** user scripts changed during the response policy decision apply to the document that response creates. That is the last moment to give a page synchronous state.

### 155. A Permission Prompt Is a Clickjacking Target
- **Area:** `TabNoticeView.guardsAnswers` (M12e)
- **Symptom:** a design risk carried over from #132: a page asks during a click, so the prompt appears where the user is already clicking, and a Return the page provokes would hit the default button.
- **Fix:** the notification prompt has no key equivalents (no Return / Esc), never takes focus, and ignores presses in its first 0.5 s (`TabNoticeView.answerDelay`, counted in `ignoredEarlyPresses`). Only real answers are remembered; a prompt closed by navigation or tab close stores nothing.
- **Lesson:** any prompt a page can open on demand needs the same guards as a suggestion card.

### 156. A Gesture Must Be Seen Natively
- **Area:** `NotificationManager.request`, `AereWebView.lastUserInputAt` (M12e)
- **Symptom:** the shim checks `navigator.userActivation.isActive`, but a page can skip the shim and post `{t: "request"}` to the handler itself, so a page-side check proves nothing.
- **Fix:** `AereWebView` records the time of its last real `mouseDown` / `rightMouseDown` / `keyDown`; a request with no input in the last 5 s is answered `"default"` with no prompt (`refused no-gesture`). E2E tests click with `clickElement` (a real `NSEvent` through `mouseDown`).
- **Lesson:** a rule that guards the user must be enforced where the page can't reach.

### 157. A Future `modifiedSince` Aborts the Process
- **Area:** `WebKitTabEngine.clearWebsiteData` (M12e tests)
- **Symptom:** a test clearing site data "since a minute from now" crashed the test host with SIGABRT ("freed pointer was not the last allocation"). Probes: `WKWebsiteDataStore(forIdentifier:).removeData(ofTypes:modifiedSince:)` with a future date aborts in both the async and the completion-handler form (the process dies before the handler runs); the same call on `.nonPersistent()` returns normally, and "now" works.
- **Fix:** `clearWebsiteData` passes `min(since ?? .distantPast, Date())`. The UI only ever sends past dates (`ClearRange`), but a clock change or another caller could send a future one.
- **Lesson:** clamp dates handed to WebKit's data store; an argument that "can't happen" in the UI is one call away in code.

### 158. Smaller Notification Findings
- **Area:** M12e (`NotificationsSmokeE2ETests`)
- **Findings:**
  - An `about:blank` frame inherits its parent's origin but its `location.protocol` is `about:`. The shim's secure-context test therefore looks at `location.origin` (scheme + loopback host list), not the protocol, and `isSecureContext`.
  - `reloadPageAndWait` (M7 harness) compares the page's `#load-token`; a fixture without one never "reloads". The 12e page has one.
  - A message dropped by the flood limit is answered `nil` (the page's promise settles), not left pending; tests count `nil` replies, not missing ones.
  - The prompt shows the host with its port (`127.0.0.1:55345`) because `PasswordPolicy.displayHost` keeps non-default ports; sites on 443 show the bare host.

### 159. Pages in the Occluded Test Window Were Hidden, So Timers and Animation Frames Stalled
- **Area:** E2E / WebKit (`WebKitTab.installWebView`, `WebKitTab.ignoreWindowOcclusion`)
- **Symptom:** `TranslationSmokeE2ETests.testDynamicContent` ("A page adding text every 20 ms still gets all of it") and `AdversarialPasswordsE2ETests.testInvisibleOffscreenAndTinyFieldsGetNoSuggestionsAndAreNotFilled` ("The card goes when its field scrolls away") failed every time, alone or in the suite, in the 12e working tree and at d923399, which had been green.
- **Root Cause:** the test host orders its windows behind the user's apps (`orderBack`). When something covers the whole test window (here another app filled the 1728 × 1084 screen below the menu bar; a locked screen or a full-screen app does the same), `occlusionState` loses `.visible`, and WebKit's `isViewVisible` reports the page hidden. Probes in the failing tests: `document.visibilityState` "hidden", `window.occlusionState.contains(.visible)` false; the page's `setInterval(…, 20)` ran about once a second (8 → 13 paragraphs in 5 s, so 30 ticks need ~30 s against a 10 s wait); after `scrollTo` the `scroll` event fired about a second late and a `requestAnimationFrame` callback never ran, so `PasswordPageScript.moved` (which reports through `requestAnimationFrame`) never sent `loginFieldBlur`. Nothing in the app or WebKit changed: the earlier green run happened with part of the test window uncovered. Neither is an app bug: a person can't see an occluded page, and both features catch up once it is visible again.
- **Fix:** in non-intrusive runs (`AereLaunchOptions.isNonIntrusiveTesting`) every tab's web view gets WKWebView's private `_windowOcclusionDetectionEnabled = NO` (set through KVC after `responds(to: "_setWindowOcclusionDetectionEnabled:")`; WebKit's own API tests use the same switch). Visibility then depends only on the view being in a visible, unhidden window, so the test window's pages behave as on screen whatever the desktop shows, and a background tab (not in a window) is still hidden. The shipped app keeps occlusion detection (battery). Tests are unchanged.
- **Verification:** with the screen still covered (`occlusionState` not visible), the probes read `visibilityState` "visible", all 30 ticks arrived in about 1 s, and the `requestAnimationFrame` ran. The same one-line change at d923399 (in a temporary worktree) turned both failures into passes. Each test passed 3 runs alone; `TranslationSmokeE2ETests` + `AdversarialPasswordsE2ETests` 25 / 25.
- **Lesson:** the non-intrusive host must not let page behaviour depend on what covers the owner's screen. Anything driven by page timers, `requestAnimationFrame`, `visibilitychange` or rendering updates (scroll and resize events) is throttled or stopped in an occluded window.

### 160. A Click on One Page Let the Next Page Ask for Notifications
- **Area:** `AereWebView.lastUserInputAt`, `WebKitTab.webView(_:didCommit:)` (M12e QA)
- **Symptom:** a real click on a link on 127.0.0.1 opened a localhost page. That page, never touched, redefined `Navigator.prototype.userActivation` to read `{isActive: true}` and called `Notification.requestPermission()` while it loaded: "localhost:… wants to send notifications" appeared (`AdversarialNotificationsE2ETests.testGestureMustBeARealPressOnTheAskingDocument`, the promise never settled because the prompt was waiting). Esc also counted as a gesture.
- **Root Cause:** the shim's `navigator.userActivation` check runs in the page world, so a page can lie to it (the getter is configurable). The native check (#156) only asked whether the web view had a mouse or key press in the last 5 s, and that time belonged to the web view, not to the document: the press on the previous page kept counting for 5 s after the navigation. Esc (key code 53) set it too, though WebKit doesn't treat Esc as activation.
- **Fix:** `didCommit` calls `AereWebView.forgetUserInput()`, so a new document starts with no gesture; `keyDown` ignores Esc. The same test now gets `auto:default` with no prompt; a real letter key on the page still asks.
- **Lesson:** a native gesture record must be scoped like WebKit's transient activation, per document. Whatever the shim reads from the page world (`navigator`, prototypes, globals) is the page's to fake; only the native side decides.

### 161. A Popup Left Its Opener With Another Site's Baked Permission
- **Area:** `WebKitTab.prepareNotificationShim`, `WebKitTabEngine.makeRelatedTab` (M12e QA)
- **Symptom:** 127.0.0.1 allowed, localhost blocked. A 127.0.0.1 page opened a localhost popup (`window.open` after a real click). After that, reloading the opener gave its inline `<head>` script `Notification.permission === "default"` instead of `"granted"` (it was corrected only after the first `sync` round trip). A site that asks whenever it reads "default" asked again.
- **Root Cause:** the popup's web view is built on the configuration WebKit passes to `createWebViewWith`, and that copy shares the opener's `WKUserContentController` (the test prints `true`). The bake was remembered per tab (`notificationBake`) but installed per controller. The popup re-baked the shared controller for localhost; the opener's own record still said "127.0.0.1 granted", so its next response for 127.0.0.1 skipped the rebuild. Its new document then started with localhost's bake, which the shim ignores because the origin differs. Boost rebuilds hit the same split, because a popup started with no bake at all (an incognito popup too).
- **Fix:** a popup starts with its opener's bake (`makeRelatedTab`). When a rebuild changes the bake, every open tab whose web view uses the same controller gets the new value.
- **Lesson:** `WKWebViewConfiguration` copies share their user content controller. State that describes a shared WebKit object must be kept for every tab that uses it, not just the tab that changed it.

### 162. A Page's Notification Events Reached Another Site's Document in the Same Tab
- **Area:** `NotificationManager.queue`, `answerWatcher`, `sync` (M12e QA)
- **Symptom:** a 127.0.0.1 page showed a notification, then the same tab loaded a localhost page that hooks `Promise.prototype.then`. A click on the notification revealed the tab, and the localhost page's hook read `{"p":"default","ev":[{"id":"CB4E…","type":"click"}]}`. After Back (from the back-forward cache) the 127.0.0.1 page never got its `click`.
- **Root Cause:** click and close events were queued per tab and handed to whichever document listened next, whatever its origin. The shim ignores ids it doesn't know, but a page can still read the shim's replies: `.then` is looked up on `Promise.prototype` when the shim calls it. The event was then used up, so the page that owned it never got it.
- **Fix:** queued events carry the notification's origin. A listening document is answered only with events of its own origin, and only those make it answer at once; the others stay queued (at most 32 per tab) until a document of their origin listens, such as the page restored from the back-forward cache (see also #164).
- **Lesson:** anything native code sends "to the tab" really goes to whichever document is current. Address it by origin.

### 163. A Sandboxed Page Read Its Site's "granted"
- **Area:** `NotificationPageScript` (M12e QA)
- **Symptom:** a 127.0.0.1 page served with `Content-Security-Policy: sandbox allow-scripts` read `Notification.permission === "granted"` because 127.0.0.1 was allowed. Then `new Notification()` fired `error` (native code refused the opaque origin: `refused insecure opaque`). Sites sandbox untrusted content on their own origin like this; such content must not even learn the site's answer.
- **Root Cause:** in WebKit a sandboxed document's `location.origin` still reads the URL's origin ("http://127.0.0.1:56065"), while `window.origin` reads "null". The shim judged the page by `location.origin` and matched the bake. From reading the code, a same-URL-origin iframe with a `sandbox` attribute would also have taken the same-origin-frame path, whose getter reads `top.Notification`: a cross-origin access from an opaque frame, so the frame's own `Notification` would throw.
- **Fix:** the shim does nothing unless `window.origin === location.origin`. A sandboxed page now has WebKit's inert object ("default", `error`); a sandboxed iframe reports `null undefined default req:denied`. about:blank and srcdoc frames (where `location.origin` is "null" and `window.origin` is the parent's) already got no shim.
- **Lesson:** `window.origin` is the document's security origin; `location.origin` only describes the URL.

### 164. A Page Back From the Back-Forward Cache Stopped Listening
- **Area:** `NotificationPageScript` (`listen`, `pageshow`) (M12e QA)
- **Symptom:** after #162 was fixed, a page restored by Back logged `pageshow:true` but never got the click queued for it. It also stopped hearing about permission changes.
- **Root Cause:** the page was cached with its `sync` message still out. Another document's `sync` then answered it with `null` (or it stayed held). On `pageshow` the shim called `listen()`, but `listening` was still true, because the old promise hadn't settled in the restored page yet, so nothing was sent. When the old answer finally came, it was `null`, which means "stop".
- **Fix:** `pageshow` (persisted) clears `listening` and listens again. Each listen gets a generation number, and only the newest one clears `listening` and listens again; an older reply still delivers its permission and events but never starts or stops the loop.
- **Lesson:** a page in the back-forward cache is frozen mid-await. Any "in flight" flag must be reset on `pageshow`, and a stale reply must not undo the new state.

### 165. Smaller Notification QA Findings
- **Area:** M12e QA (`AdversarialNotificationsE2ETests`)
- **Findings:**
  - `DeliveredNotification(userInfo:)` accepted any secure-looking origin, and a click then opened `<origin>/` with it: `https://127.0.0.1:1/path` opened `https://127.0.0.1:1/path/`; `HTTPS://…`, `https://user@…`, a query or a fragment passed too. Only Aere writes `userInfo`, so pages can't reach this. Hardened anyway: the origin must equal `PasswordPolicy.origin(of:)` of itself.
  - The handler really is out of reach. After the shim, `window.webkit` is a configurable, writable data property holding `undefined` in every frame it ran in (main frame, script-made about:blank, srcdoc and sandboxed frames). There is no accessor on any window or prototype to call with another window as `this`. So a frame can't post as the top window, and pages can only lie to the shim (#160, #162).
  - A WKWebView `alert()` blocks the page's script: `evaluateJavaScript` doesn't return until the alert is answered, and a test that reads the page first hangs (the first QA run did). Answer the dialog, then read the page.
  - Real clicks on Scribble buttons under the test host: `driver.clickInWindow` (`window.sendEvent` down + up) reaches the button, and its tracking ends at once because no physical button is down. `button.mouseDown(with:)` with a queued mouse-up never fired the action. Call `window.layoutIfNeeded()` before converting a button's centre: right after a tab switch the prompt isn't laid out, and the click lands elsewhere.
  - An `alert()` that replaces the notification prompt leaves the question unanswered: nothing is stored, and the page reads "default". A prompt in a background tab waits for its tab, and is rebuilt (and ignores presses for 0.5 s again) when the tab is selected.
  - The full-suite run after this QA failed once in `BrowserShellSmokeE2ETests.testCommandBarOpensURLInNewTabAndNavigationControlsWork` (`aere.tabRow.<id>` label still "127.0.0.1" right after `waitForLoad` saw "Page A"). The row reads the title on its observation loop's next turn, not in the same turn as `TabWebState`. It passed 4 runs alone. The test now waits for the row label instead of reading it once.

### 166. Views Bound Through `ObservationLoop` Lag Their State by a Turn
- **Area:** E2E tests (`FaviconsSmokeE2ETests`, `NotificationsSmokeE2ETests`; same root cause as the `BrowserShellSmokeE2ETests` race in #165)
- **Symptom:** in the full suite after M12e, `testDeclaredIconIsCachedAndShownInRowsTilesCommandBarPeekAndLittleArc` failed at `XCTAssertNotNil(row.favicon)`, and `testDontAllowIsRememberedAndAnUnansweredPromptIsNot` failed with "A navigation takes the prompt away". Both classes then passed 3 runs of 3 alone.
- **Root cause:** AppKit views bind to `@Observable` state through `ObservationLoop`, which re-reads on its *next* main-actor turn after a change. A test that waits for the state (`waitForFavicon`, `waitForLoad`) and then reads the view in the same turn races that update; under the full suite's load the update sometimes hadn't run yet.
- **Fix:** the tests wait for the view (`waitUntil { row.favicon != nil }`, `waitUntil { prompt(in:) == nil }`) instead of reading it once.
- **Lesson:** after waiting on a `TabWebState` / model value, never assert on a bound view in the same turn — wait for the view itself.

### 167. An E-mail After the Shipping Fields Was Its Own Address Group
- **Area:** M12f `AddressPageScript` grouping (`classifyAll`)
- **Symptom:** on the checkout fixture, choosing an address filled every `shipping …` field but left the e-mail empty. The e-mail field's `autocomplete="email"` carries no `shipping` token, which is how most real checkouts mark it.
- **Root cause:** groups were keyed by `section-*` + shipping / billing as written on each field. The e-mail's key was `|` and the rest were `|shipping`, so the e-mail formed a one-field group of its own. The fill only touches the anchor's group.
- **Fix:** a field with no shipping / billing takes the last mode seen in its `section-*`. The shipping e-mail joins the shipping group; billing fields that follow still start their own group.
- **Lesson:** WHATWG tokens are applied unevenly. Treat a missing mode as "same as the field before" rather than as a mode of its own, or contact fields drift out of the address they belong to.

### 168. The Settings Window Is Not Restored by a Test Relaunch
- **Area:** E2E tests (`AddressAutofillSmokeE2ETests.testIncognitoRefusesAndTheSettingsSwitchPersists`)
- **Symptom:** after `relaunchSession(storageID:)`, `driver.pressElement(identifier: "aere.settings.addressesToggle", in: settingsWindow)` returned false.
- **Root cause:** the test kept the `NSWindow` of the Settings scene from before the relaunch. A relaunch tears the session down and its windows go with it; the SwiftUI Settings window is not reopened by the new session.
- **Fix:** the test reopens the pane after each relaunch (`openSettings()`) and looks the switch up in the new window.
- **Lesson:** never carry a window reference across `relaunchSession`; find every window again.

### 169. Suggestion Order Moves After a Fill
- **Area:** M12f suggestions, E2E tests
- **Symptom:** a test clicked `aere.addressSuggestion.1` expecting Grace Hopper after filling Ada Lovelace, and got Ada again.
- **Root cause:** by design, suggestions are sorted by `lastUsed ?? modified`, newest first. A successful fill marks the address used, so it moves to the top of the next card.
- **Fix:** the test asserts the new order (the last used address is row 0) and picks rows by the address they show, not by a fixed index.
- **Lesson:** a list whose order depends on use is a moving target in tests. Assert the order explicitly once, then address rows by content.

### 170. Downgraded Store Fixtures Must Drop Tables Added Later
- **Area:** E2E tests that fake an older store (`NotificationsSmokeE2ETests` v11 fixture, `AdversarialPasswordsE2ETests` v10 fixture)
- **Symptom:** these tests build an "old" file from a current one by dropping the newer columns and tables and setting `PRAGMA user_version`. With v13 the file would keep the `addresses` table, and migration v13's `CREATE TABLE addresses` would fail on reopening ("table addresses already exists"). The store would then fail to open instead of migrating. This was caught while adding v13, before a run.
- **Fix:** both fixtures also run `DROP TABLE IF EXISTS addresses`. Their version checks compare with `AereStore.schemaVersion` instead of a literal. `AddressAutofillSmokeE2ETests` adds its own v12 → v13 test.
- **Lesson:** every new migration must be undone by every hand-made downgrade fixture; grep the tests for `PRAGMA user_version =` when adding one. Migrations stay plain `CREATE TABLE`, never `IF NOT EXISTS`, so a half-applied file fails loudly.

### 171. Smaller M12f Findings (Snapshot Review)
- **A dismissed banner behind the Addresses card:** the first `m12f-addresses-card-*` / `m12f-address-editor-*` snapshots showed the "Save this address?" banner dimmed behind the card, although Not Now had been pressed. The pane removes the banner on its next observation turn (#166). The test now waits for `promptBanner(in:) == nil` before opening the card.
- **An empty strip under the card's buttons:** `AddressesCard.preferredSize` reserved a status line (8 + 18 pt) under the buttons, which was blank most of the time. The status now sits on the buttons' row (right of Add Address in the list, left of Cancel in the editor). The snapshot test asserts at most 40 pt between the buttons and the card's bottom.
- **An address with no name isn't offered on a name field:** suggestions list only addresses that have a value for the focused kind (`hasValue(for:)`), so an organisation-only address appears on street fields, not on "Name". The snapshot test focuses the street field to show all three.

### 172. Fields a Person Can't See Were Filled
- **Area:** M12f `AddressPageScript` (`seen`, `opaque`; `Suite/AdversarialAddressesE2ETests.testOnlyFieldsAPersonCanSeeInTheFocusedGroupAreFilled`)
- **Symptom:** on `/aq/traps`, choosing an address from a visible name field also wrote the street, e-mail and phone into fields in the same group that no person could see: `opacity: 0.01`, two nested `opacity: 0.2` wrappers (0.04 together), `filter: opacity(0)`, an ancestor with `clip-path: inset(50%)` or `circle(0)`, an absolutely positioned ancestor with `clip: rect(0 0 0 0)`, `color: transparent` / `-webkit-text-fill-color: transparent`, and `font-size: 0`. A page could then read those values without the person ever seeing them go in.
- **Root cause:** the visibility check only rejected `display: none`, `visibility: hidden`, `opacity: 0` exactly, a zero-size box and a box off the viewport. Faint opacity, opacity multiplied up the tree, the `filter` form of opacity, ancestor clipping and unreadable text all passed.
- **Fix:** `opaque()` multiplies `opacity` and `filter: opacity()` up the tree and treats anything under 0.1 as unseen; `readable()` needs a font size ≥ 4 px and a text-fill colour with alpha ≥ 0.1; `clipBox()` measures an ancestor's `clip-path` (inset, circle/ellipse radius 0, polygon by its bounding box) and its `clip: rect()` (absolute/fixed only), and a field left with less than 4 × 4 px is unseen. The fill skips every field `seen()` rejects (`AddressPageScript.swift`).
- **Lesson:** "hidden" has many spellings in CSS. Check the effective result (multiplied opacity, the clipped box, the text colour) rather than one property at a time. An element painted *over* the field is still not detected; that needs hit-testing, which the script doesn't do (a limit named in `addresses.md`).

### 173. Over-Long Values Typed Into the Addresses Card Kept Control Characters
- **Area:** M12f `AddressManager.save`
- **Symptom:** a 258-character name ending in U+202E (right-to-left override) + "Reversed" + BEL, and a street of 40 × "Street\u{2066} ", typed into the Addresses card's editor were saved cut to 200 characters with the override, isolate and control characters still in them.
- **Root cause:** `save()` ran `AddressPolicy.clean`, and when that returned nil (too long) it fell back to `String(raw.prefix(limit))` — the raw value, uncleaned.
- **Fix:** the fallback cleans the cut value too: `clean(raw) ?? clean(String(raw.prefix(limit))) ?? ""`.
- **Lesson:** a fallback branch must apply the same cleaning as the main one. Test the editor with values over every limit, not just hostile values under it.

### 174. A Choice Could Fill a Document It Wasn't Made For
- **Area:** M12f `WebKitTab.chooseAddressSuggestion`, `AddressManager.fill`, `AddressPageScript.fill`, `AddressSuggestionsLayer.update`
- **Symptom:** three ways to fill the wrong page:
  1. A card shown for `127.0.0.1:<port>/aq/checkout` was chosen after the tab had navigated to `localhost:<port>/aq/checkout` (another origin, which had focused its own address field). The localhost page was filled.
  2. The same with a same-origin reload: the old card's choice filled the *new* document.
  3. When a page refocused a field within one turn (`nil` → new suggestions), the pane reused the old `AddressSuggestionsLayer` through `update()`, which kept its old `placedAt`. A click 0.1 s after the new card appeared was accepted.
- **Root cause:** `chooseAddressSuggestion` read the origin from the tab's *current* `addressSuggestions`, not from the card the choice came from. The page script filled whatever field was focused (falling back to `document.activeElement`), and nothing named the document. The layer's click guard was only armed in `init`.
- **Fix:** the page script makes a random `documentID` per document and sends it with each `addressFieldFocused`. `AddressSuggestions` carries it, plus `isSameFocus(as:)`. The layer's `onChoose` passes the suggestions it showed. `chooseAddressSuggestion(_:from:)` refuses unless the tab's current suggestions are the same focus (origin, document, focus sequence) and still contain the address. `AddressManager.fill(_:for:in:)` passes `seq` and `doc`, and the script answers `stale-document` / `stale-field` (no fallback to `activeElement`). `update()` restarts the click guard and re-shows the card when the content or the focus changed.
- **Lesson:** a choice must carry the identity of what it was made for, all the way into the page. Checking "the origin now" isn't enough; documents and focus change under a card. Any reused view that guards clicks must re-arm its guard when its content changes.

### 175. Card Numbers Typed Into Address Fields Were Saved
- **Area:** M12f `AddressPolicy.address(fromSubmitted:)`, `AddressManager.save`, the Addresses card editor
- **Symptom:** on `/aq/card`, a form whose apartment field held `4111 1111 1111 1111` and whose phone held `4242424242424242` was offered as a "Save this address?" banner with both values; Save wrote them into SQLite. The Addresses card's editor also saved `4111-1111-1111-1111` as a street. The owner's rule is addresses only, never card data.
- **Root cause:** only fields marked `cc-*` were skipped. Nothing looked at what a person actually typed into an address or phone field.
- **Fix:** `AddressPolicy.containsCardNumber(_:isPhone:)` finds a run of 13–19 ASCII digits (single spaces or dashes allowed) that passes the Luhn check; in a phone value only runs of 16 or more count, so 13–15-digit international numbers still save. `address(fromSubmitted:)` drops such values; `save()` refuses an address that still holds one ("refused card number"); the editor says "That looks like a card number. Aere doesn't save cards." The test also scans the raw bytes of `aere.sqlite` and its `-wal` file for the digits.
- **Lesson:** "never store X" must be enforced on the values, not just on the field names a page chose. A 15-digit Amex number in a phone field isn't caught (it would also refuse real 15-digit phone numbers that pass Luhn).

### 176. A Page Could Swap the Save Banner Under a Press
- **Area:** M12f `WebViewHostContainerView` (address save banner)
- **Symptom:** while a "Save this address?" banner was up, the page submitted another address ("Swapped In"); the banner's offer was replaced and a press on Save in the same moment — aimed at the address the person had seen — saved the swapped one. The notification prompt (#155) had a guard; the address banner didn't.
- **Root cause:** the banner was built with `guardsAnswers: false`, so a press landing right after the offer changed was accepted.
- **Fix:** the address banner uses `guardsAnswers: true` (`TabNoticeView.answerDelay`, 0.5 s): presses in the first half second after a banner (re)appears are ignored. `AddressAutofillSmokeE2ETests.pressBanner` now waits `answerDelay + 0.05` first.
- **Lesson:** every banner whose content a page can change is a clickjacking target; guard it like a prompt.

### 177. Off-Page Fields Were Read on Submit
- **Area:** M12f `AddressPageScript.capture`
- **Symptom:** on `/aq/traps`, the page put values into a `position: fixed; top: -300px` region field and a `transform: translateX(-5000px)` country field, then submitted the form; the save offer included "Trap t-fixed" / "Trap t-translate". The person never typed or saw them.
- **Root cause:** `capture()` read every field that `seen()` accepted, and `seen()` deliberately allows fields scrolled out of the viewport (a long form), which includes fields placed off the *page*.
- **Fix:** `capture()` reads only fields that are `onPage` — inside the document's scrollable area (not above the top or left of the page), on top of the other visibility rules.
- **Lesson:** "in the viewport" and "somewhere a person could scroll to" are different tests; use the second for anything read on submit.

### 178. Smaller M12f QA Findings
- **Test arming order:** a value logger installed after the focus missed the first input event; tests arm loggers before focusing.
- **`evaluateJavaScript` and Promises:** an async function's Promise came back as an empty result; tests read async page values with `callAsyncJavaScript`.
- **Hidden layers stay in the tree:** a hidden `aere.addressSuggestionsLayer` was still found by `findViews`; tests wait for the view to be gone (#166), not for `addressSuggestions == nil`.
- **`||` defaults in fixtures:** `submitAs(name || 'Ada')` turned an intended empty value into the default; fixtures use `=== undefined`.
- **Implicit submit:** a form with several fields and no submit button doesn't submit on Return; tests use `form.requestSubmit()`.
- **Same label, earlier page:** split/Peek/Little Arc assertions compared against values filled in earlier steps; each step seeds known values first.

### 179. Dev and Release Would Have Shared a Database and a Keychain Namespace
- **Area:** `AereLaunchOptions.parse` (storage root), `KeychainPasswordStore.servicePrefix`, test defaults suites and pasteboards (build identities, `docs/features/build-flavors-and-parallel-testing.md`)
- **Symptom:** before the Dev/Release split, a review of every storage key found two names that would not follow the bundle id. Both an installed Dev app and the shipped app would have used them:
  - `~/Library/Application Support/Aere Browser/` (the SQLite store, extensions, content-rule lists, favicons);
  - the login-keychain services `com.sanskarthapa.Aere-Browser.passwords.<profile>`.
  Changing only the bundle id would have separated UserDefaults and WebKit data. The two apps would still have opened the same `aere.sqlite` (with its Profiles and their data-store UUIDs), and saved passwords would have shown up in both.
- **Root cause:** the names were string literals written when only one app existed.
- **Fix:** `AereBuildIdentity` (from Info.plist `AereBuildFlavor` / `AereBundleSuffix` and the bundle id) supplies `storageFolderName` (`Aere Browser` / `Aere Browser Dev` / `Aere Browser Dev slotN`), `keychainServicePrefix` (Release unchanged; Dev `<bundle id>.passwords.`) and `testNamePrefix`. A build without the flavor key counts as Dev unless its id is the Release id, so an unknown build can never write into Release's folders. `BuildIdentitySmokeE2ETests` checks the Release names word for word.
- **Lesson:** a bundle id separates only what the OS keys by bundle id. Grep for every literal app name and bundle id used as a path, service, suite or pasteboard name, and derive each one from a single identity type.

### 180. The Test Data-Store Ledger Would Delete Another Run's Live Stores
- **Area:** `WebKitTabEngine.testDataStoreLedger` (#107) → `TestDataStoreLedger`; `AereE2ETestCase.setUp()` / `tearDown()` (class)
- **Symptom (by design review; reproduced by reasoning, not by a failure):** every test host appended to the one file `/tmp/aere-test-datastores.txt`. Each class's `setUp` removed every listed store "not opened by this process" that was still on disk. A second, simultaneous `xcodebuild test` run (another run, or XCTest's parallel workers) lists its live profile stores in that same file. The first run's next class would have called `WKWebsiteDataStore.remove(forIdentifier:)` on them, deleting cookies and storage under a running test. Both runs also used the same `~/Library/WebKit/<bundle id>/` folder. The rewrite was an unlocked `write(atomically:)` racing the other host's appends, so lines could be lost.
- **Fix:**
  - One ledger per bundle id: `/tmp/aere-test-datastores-<bundle id>.txt`. Each slot's bundle id (`…dev.slotN`) also gives it its own WebKit folder.
  - Lines are `<UUID> <pid>`.
  - `staleIDs(excluding:)` returns only ids whose host is no longer running (`kill(pid, 0)`; `EPERM` counts as running). Old pid-less lines count as stale.
  - `compact()` keeps lines still on disk or owned by another running host. Every read-modify-write holds `flock(LOCK_EX)` on the file and rewrites it in place.
- **Check:**
  - Slot 1 and slot 2 ran together twice (NotificationsSmoke + AdversarialAddresses, then CrossFeatureProfiles + LittleArcSmoke against SettingsAudit + ProfilesSmoke). All green, and both slots' `WebsiteDataStore/` folders were empty afterwards.
  - `BuildIdentitySmokeE2ETests.testLedgerSkipsStoresOfRunningHosts` covers the pid rules.
- **Lesson:** any cleanup that removes "what isn't mine" must be able to tell "someone else's, still in use" from "someone else's, abandoned". Record the owner (a pid) and lock the file.

### 181. `CFBundleName` Can't Come From Info.plist While the Info.plist Is Generated
- **Area:** `project.xcproj` (`GENERATE_INFOPLIST_FILE = YES` + `INFOPLIST_FILE`)
- **Symptom:** with `<key>CFBundleName</key><string>$(AERE_APP_NAME)</string>` in `Aere Browser/Info.plist`, the built Dev app still said `CFBundleName = Aere Browser`, so the menu bar, "About …" and "Quit …" would not have said Dev. An `INFOPLIST_KEY_CFBundleName` build setting was ignored too (tried with a command-line override). Keys the generator doesn't produce (`AereBuildFlavor`, the usage strings) are taken from the file as expected.
- **Root cause:** the generated `CFBundleName = $(PRODUCT_NAME)` wins over the same key in the merged file, and there is no `INFOPLIST_KEY_` for it.
- **Fix:** `PRODUCT_NAME = $(AERE_APP_NAME)`, so Debug builds `Aere Browser Dev.app` with executable `Aere Browser Dev`. `PRODUCT_MODULE_NAME = Aere_Browser` is pinned (tests `@testable import Aere_Browser`), and `TEST_HOST = $(BUILT_PRODUCTS_DIR)/$(AERE_APP_NAME).app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/$(AERE_APP_NAME)`. Release keeps `Aere Browser.app`.
- **Lesson:** with a generated Info.plist, check the *built* plist (`PlistBuddy`) for every key you set. The file is merged under the generator, not over it.

### 182. Little Arc's Test Pasteboard Was One System-Wide Name
- **Area:** `LittleArcWindowController.pasteboard`
- **Symptom:** under tests, "Copy URL" wrote to `NSPasteboard(name: "com.sanskarthapa.Aere-Browser.test")`. Named pasteboards live in the system pasteboard server, so two test runs at once (any bundle id) shared it, and one run's assertion could read the other's URL. It was also never released.
- **Fix:** the name is `<bundle id>.test.<uuid>` per panel, and `windowWillClose` calls `releaseGlobally()` under tests. The password pasteboard was already `<prefix>.test-passwords.<storage id>`; its prefix now follows the bundle id too.
- **Lesson:** when hunting for shared state between processes, check pasteboards, distributed notifications and other system-server names as well as files.

### 183. Small Lessons From the Slot Wrapper (`tools/e2e.sh`)
- In zsh, `status` is a read-only special parameter (`$?`). Assigning to it aborts the script after the tests have run. The script uses `rc=${pipestatus[1]}` to get xcodebuild's status through `| tee | grep`.
- macOS `tail` has no `--pid`. Stream through `tee` instead of tailing a background process's log.
- Swift compile errors print as `File.swift:LINE:COLUMN: error:`, but XCTest failures print as `File.swift:LINE: error:`. A failure filter must match both, or a test that doesn't compile shows only "TEST FAILED".
- A run whose build failed still writes an `.xcresult`, with `totalTestCount` 0 and result "unknown". The summary says "no tests ran" rather than "0 failed".

### 184. Only the Build's Own App-Icon Set Is Compiled at Every Size
- **History (2026-12-26):** The icon sets are gone (`AppIcon.icon`, `AppIconDev.icon`). The test still asks the bundle for the icon's name, but no longer lists the sizes: actool picks them.
- **Area:** `DesignSystemSmokeE2ETests.testAppIconIsBundledAtFullResolutionWithInkAndCursorRed`, `ASSETCATALOG_COMPILER_APPICON_NAME`
- **Symptom:** in the first full run under the Dev identity, `NSImage(named: "AppIcon")` in the Dev test host had only the 16, 32, 128 and 256 px representations. The test wants 16–1024 px, so it failed with "Missing icon slots: [16, 32, 128, 256]".
- **Root cause:** actool compiles the set named by `ASSETCATALOG_COMPILER_APPICON_NAME` (now `AppIconDev` in Debug) as the app icon, with every slot. Another `.appiconset` in the same catalog is only carried as a thinned image.
- **Fix:** the test reads `CFBundleIconName` from the host's Info.plist, checks that it is `AppIconDev` in Dev (`AppIcon` in Release), and checks that set: all sizes, ink, the red cursor, paper.
- **Lesson:** a test that names an asset the build chooses per configuration must ask the bundle which one it chose.

### 185. Empty Test Preference Files Piled Up in ~/Library/Preferences
- **Area:** E2E harness (`AereE2ETestCase.removeEmptyTestPreferenceFiles`)
- **Symptom:** ~1,276 42-byte `com.sanskarthapa.Aere-Browser[.dev].uitest.<uuid>.plist` files in `~/Library/Preferences`, growing by ~40 per full run.
- **Root cause:** session teardown empties the ephemeral defaults suite through `CFPreferences` and deletes its plist, but cfprefsd later flushes the (now empty) domain back to disk.
- **Fix:** each test class's `setUp` removes test-suite plists (this build's `<bundle id>.uitest.` prefix and the pre-split `com.sanskarthapa.Aere-Browser.uitest.` prefix) that are ≤ 256 bytes, parse as an empty dictionary and haven't changed for 2 minutes (a concurrent run's live suite is newer or non-empty). Never touches the apps' own preference files.

### 186. The Password Save Banner Could Be Swapped Under a Press
- **Area:** M12c `WebViewHostContainerView.setPasswordOffer` (found in the M12f QA as the same opening as #176)
- **Symptom:** with "Save password for 127.0.0.1?" up for login `seen`, the page navigated back to its form and submitted `swapped` / `Fake-qa-swap-2` itself; a press on Save in the same moment — aimed at the banner the person had read — saved the page's login.
- **Root cause:** the password banner was built with `guardsAnswers: false`, so a press right after the offer (and its banner) was replaced counted.
- **Fix:** the banner uses `guardsAnswers: true` (presses in the first `TabNoticeView.answerDelay` = 0.5 s after a banner appears are ignored). `PasswordsSmokeE2ETests.pressBanner` waits out the delay; `AdversarialPasswordsE2ETests.testABannerSwappedUnderAPressIgnoresThatPress` failed before the fix (the early press saved) and passes after.
- **Lesson:** #176 applies to every banner a page can re-trigger — audit them together when one is fixed.

### 190. A Scroll Event Made In-Process Has No Window, So Its Location Is on the Screen
- **Area:** M13a `BrowserWindowController.handlePointerEvent`, `SpaceSwipeSmokeE2ETests`
- **Symptom:** the first swipe test passed by luck. A gesture "over the sidebar" at window x = 134 arrived with `locationInWindow.x` = 254, which happened to be inside the 252 pt sidebar too. The event-shape test caught it (`window nil`).
- **Root cause:** `NSEvent(cgEvent:)` for a `CGEvent` made in the process gets no window, even with `mouseEventWindowUnderMousePointer` set; the window server fills that in only on real delivery. Without a window, `locationInWindow` is in screen coordinates.
- **Fix:** `handlePointerEvent` converts with `window.convertPoint(fromScreen:)` when `event.window` is nil (real trackpad events always have one). The test checks both cases.
- **Lesson:** when you synthesize an event from a `CGEvent`, assert its `window` and `locationInWindow` before trusting any hit test built on them.

### 191. CGEvent Scroll Events Have No Time, So Every Swipe Looked Like a Flick
- **Area:** M13a `SpaceSwipeTracker` (flick test), `SpaceSwipeSmokeE2ETests`
- **Symptom:** "a short swipe, held, then let go slowly" switched Space (`.next` instead of `.cancelled`).
- **Root cause:** `CGEvent(scrollWheelEvent2Source:…)` leaves `timestamp` at 0. Every event had `NSEvent.timestamp` 0, so the 0.12 s flick window held the whole gesture. Stamping `mach_absolute_time()` was wrong too: `NSEvent` reads the field as nanoseconds since boot, and on Apple silicon mach ticks are 125/3 ns, so the time came out 41× too small.
- **Fix:** the test stamps `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`, which matches `ProcessInfo.systemUptime`, and asserts the event's time is within 0.5 s of it.
- **Lesson:** synthesized input that a velocity or timing rule reads needs real timestamps in the unit the reader expects. Check the converted value, not the raw field.

### 192. The Swipe Hint Was Only Half In Where Letting Go Would Switch
- **Area:** M13a `SidebarView.layout` (swipe hint), `SpaceSwipeHintView`
- **Symptom:** in the mid-swipe snapshot (40 % of the width), the next Space's disc and name were cut off by the page card. The hint was laid out like a carousel page, right after the sliding content, so it only came fully in near 100 %, long after 30 % already switches. Its bare text also drew over the sliding rows.
- **Fix:** the hint moves 2.2× as fast as the fingers and stops 10 pt inside the edge, so it is whole at about 30 %. It is drawn as a small Scribble card (paper face, ink outline, checker shadow) so it reads over the rows.
- **Lesson:** a gesture's preview must be readable at the point where letting go commits, not at the end of the travel.

### 193. `cgPath` on Scribble Shapes Needs `import SwiftUI` Under Member Import Visibility
- **Area:** M13a `PinnedHome.swift`, `SpaceSwipe.swift`, `CompactMode.swift`
- **Symptom:** "instance method 'cgPath' is not available due to missing import of defining module 'SwiftUI'" in three new AppKit files.
- **Root cause:** `ScribblePen` returns SwiftUI `Path`s. With `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY`, their members are visible only in files that import SwiftUI.
- **Fix:** `import SwiftUI` in each file that calls `.cgPath`.

### 194. WebKit's Page Mute Takes the Whole Muted-State Mask
- **Area:** M13a `PageAudio.setPageMuted`, `PlayingAudioObserver`
- **Point:** `_setPageMuted:` replaces the page's whole `_WKMediaMutedState`: audio = 1, plus capture bits for camera, microphone and screen. Passing 1 or 0 would unmute (or mute) a page's camera/microphone capture as a side effect of the speaker button. The setter reads `_mediaMutedState` first and changes only bit 1.
- **Also:** `addObserver(forKeyPath: "_isPlayingAudio")` on a WebKit without that property throws `NSUnknownKeyException`. `PlayingAudioObserver.init?` checks `responds(to:)` first. The key is a `nonisolated static let`, because the KVO callback is nonisolated (a main-actor key gave a Swift 6 isolation warning).
- **Lesson:** private setters that take a bitmask are read-modify-write; guard every private selector, including KVO keys.

### 195. Compact Mode's Slide Has to Start From the Hidden Frame, and the Sidebar Has to Change Layers
- **Area:** M13a `BrowserRootView.setCompactMode` / `setCompactRevealed`
- **Points:**
  - **Layers.** In the normal layout the sidebar sits below the page card in z-order (the card's shadow overlaps it). Floating over the page needs it, and its shadow view, above the container. Turning compact mode off must put it back below, or the card's shadow is hidden under the sidebar.
  - **Slide start.** Revealing first lays the sidebar out at its off-edge frame, makes it visible, and only then flips `isCompactRevealed` and lays out again inside the animation. Flipping first would make the sidebar appear in place and "slide" from where it already was.
  - **Hiding.** Hidden chrome is made `isHidden` only after the slide-out finishes (completion handler), otherwise it would vanish before moving.
- **Lesson:** for a frame animation, set the start state explicitly before changing what layout computes.

### 196. Compact Mode Must Not Read the Real Pointer Under the Test Host
- **Area:** M13a `CompactModeController.fireHide`, `BrowserRootView.updateCompactTrackingArea`
- **Point:** in the app, a pointer resting over the sidebar (no move events) keeps it shown. The hide timer checks `window.mouseLocationOutsideOfEventStream`, and an `.activeAlways` tracking area feeds moves while Aere is in the background.
  - Under the XCTest host, the real pointer is wherever the owner left it, so the sidebar could stay or hide at random. Both are skipped there, and only synthesized `mouseMoved` events (through `BrowserWindow.pointerEventInterceptor`) move it.
- **Lesson:** anything that reads the real cursor must be off under tests, or the owner's mouse decides the result.

### 197. A Pinned Home That Redirects Would Always Look "Away"
- **Area:** M13a `PinnedHome.isAway`, `TabWebState.currentItemInitialURL`
- **Point:** many sites redirect their bare URL (`https://mail.example` → `/u/0/inbox`). Comparing only the current URL with the pinned one would show the "/" the moment a pinned tab finished loading its own home.
- **Fix:** `WebKitTab.syncState` records the back/forward item's `initialURL`, the URL requested before redirects, and a match on it counts as home. SidebarLayoutE2ETests' `scenarioPinnedHomeAcrossHibernation…` pins the start of a redirect chain.

### 198. A Pinned Tab on a `data:` Page Had No Way Home
- **Area:** M13a `PinnedHome.isAway`, `SidebarLayoutCommands` (row menu), `Workspace.setPinnedURLToCurrent`
- **Symptom:** a pinned tab that navigated to a `data:` (or `blob:`) page showed no "/" marker, and the row menu's Back to Pinned URL was disabled, so the row offered no way back. Set Pinned URL to This Page was enabled and would pin the `data:` URL.
- **Root cause:** `isAway` returned false whenever the current URL couldn't be normalized, which covered every non-web scheme. That was meant for the `about:blank` WebKit shows while loading, not for real pages.
- **Fix:** a current URL that can't be normalized is away unless its scheme is `about` (or missing). Set Pinned URL is enabled only on a web page, and `setPinnedURLToCurrent` refuses anything else.
- **Lesson:** "can't compare" isn't "equal". Decide each unknown case explicitly.

### 199. `WKWebView.url` Is the Requested Page During a Provisional Load
- **Area:** M13a `Workspace.setPinnedURLToCurrent`, `TabWebState.currentItemURL`
- **Symptom:** Set Pinned URL to This Page, chosen while a slow link was loading, pinned the URL still loading with the title of the page on screen.
- **Root cause:** during a provisional navigation `WKWebView.url` already holds the new URL, while `title` and `backForwardList.currentItem` are still the old page.
- **Fix:** `WebKitTab.syncState` copies `backForwardList.currentItem?.url` into `TabWebState.currentItemURL`. `Workspace.pageOnScreenURL(of:)` uses it, and falls back to `state.url` only when not loading.
- **Lesson:** to act on "this page", read the committed back/forward item, not `url`.

### 200. A Button Over the Icon Stole the Row's Drag
- **Area:** M13a `TabRowView` (`homeButton`, `hitTest`, `mouseDown`/`mouseUp`)
- **Symptom:** an away pinned row couldn't be dragged by its icon: the press went to `PinnedHomeButton`, whose tracking loop swallowed the drag.
- **Fix:** `hitTest` no longer returns the home button. `mouseDown` notes `pressBeganOnHome`, and `clicked()` (a click that isn't a drag) goes home if the press began there, else selects. The button stays for VoiceOver's press.
- **Lesson:** a control laid over a draggable row's grab area must be decided by the row's own press tracking, not by an `NSButton`.

### 201. The Mini-Player Didn't Know About a Page Mute
- **Area:** M13a `BrowserWindowController.updateMediaControls` / `media.onMute`, `SidebarLayoutCommands.toggleMute`
- **Symptom:** after muting a tab from its row, the mini-player still offered "Mute". Pressing it only set the DOM `muted` on top, so the tab could not be unmuted from the mini-player.
- **Root cause:** the mini-player read only the page script's media state (DOM `muted`). A page mute is invisible to the page by design (#194).
- **Fix:** the mini-player shows muted while `state.isAudioMuted`. Its button lifts the page mute first (and a DOM mute if set). A row / menu / Command Bar mute refreshes every window's mini-player.
- **Lesson:** two mechanisms for one user idea must at least show the same state and undo each other.

### 202. View ▸ Mute Muted the Tab Under the Peek
- **Area:** M13a `SidebarLayoutCommands.toggleMute`
- **Symptom:** with a Peek open over a tab, View ▸ Mute or Unmute Tab muted the selected tab and left the Peek's (playing) page audible.
- **Fix:** with no row id and an open Peek, the command targets `peek.tab`, as print / Save Page As already do (M12b).
- **Lesson:** "the current page" commands need one shared answer for Peek.

### 203. A Space Swipe Must Follow the Fingers, Not the Scroll Delta
- **Area:** M13a `SpaceSwipeTracker.fingerDeltaX`, `SpaceSwipeSmokeE2ETests`
- **Symptom:** with natural scrolling off, swiping left went to the previous Space and the sidebar's contents moved against the fingers.
- **Root cause:** the tracker used `-scrollingDeltaX` as the finger motion, which is only true when `isDirectionInvertedFromDevice` is set. The smoke test's synthesized events never set it, so the test and code agreed by accident.
- **Fix:** `fingerDeltaX` uses `-scrollingDeltaX` when inverted, `scrollingDeltaX` otherwise. Tests set `isDirectionInvertedFromDevice` with CGEvent field 137 (found by a CLI probe; setting unknown fields inside the test host crashed it) and cover both.
- **Lesson:** a gesture tied to finger direction reads `isDirectionInvertedFromDevice`; a synthesized event must state it, or tests only cover one user setting.

### 204. A Swipe Must Yield to the Command Bar and to Any Other Space Switch
- **Area:** M13a `BrowserWindowController.handlePointerEvent` (began guard), `switchToSpace`, `SpaceSwipeTracker.cancelIfTracking`
- **Symptom:** a swipe over the sidebar with the Command Bar open switched Space (and the bar closed). A Space switch by ⌘2 in the middle of a swipe let the release switch again, two Spaces in one gesture.
- **Fix:** no swipe begins while the Command Bar is visible. `switchToSpace` first calls `cancelIfTracking()`, which springs the swipe back and leaves the rest of the gesture swallowed (`.rejected`).
- **Lesson:** a gesture that previews a state change must be cancelled by every other path to that change.

### 205. A Lost Gesture End Left the Swipe on Screen
- **Area:** M13a `SpaceSwipeTracker.handle` (`.began`)
- **Symptom:** if a claimed gesture's `.ended` never arrived (the window lost key, the event went elsewhere), the shifted sidebar, the hint card and the bezel colour stayed until a later gesture ended.
- **Fix:** a new `.began` while still tracking resets the old gesture (`finish(cancelled: true)`) before deciding the new one.
- **Lesson:** a phase machine must treat a new `.began` as the end of anything still open.

### 206. A Click on Floating Chrome Moved Split View Focus First
- **Area:** M13a compact mode + M5 Split View, `BrowserWindowController.noteMouseDown`
- **Symptom:** in compact mode with Split View, a click on the floating header's Back over the right pane made that pane focused, then went back in it instead of in the pane the user was in.
- **Root cause:** `noteMouseDown` chose the pane from the click's location in the split view's frame, without asking what view was actually hit. The floating sidebar and header lie over the panes.
- **Fix:** it hit-tests the root view and moves focus only when the hit view is inside `container.splitView`.
- **Lesson:** once chrome floats over content, "where" is not "what": hit-test.

### 207. The Edge Revealed the Sidebar Under a Centered Card
- **Area:** M13a `CompactModeController` (edge reveal)
- **Symptom:** with a centered card (History) open, moving to the window's edge slid the sidebar in under the card's backdrop: unusable, and drawn over the backdrop's edge.
- **Fix:** the edge reveals only with no overlay. Cards anchored in the sidebar still hold it shown (`holdForOverlay`).
- **Lesson:** a hover reveal must check that nothing modal is up.

### 208. The Find Bar Was Above the Floating Sidebar
- **Area:** M13a `BrowserRootView.setCompactMode`, `showFindBar`
- **Symptom:** in compact mode, ⌘F then a reveal: the find bar was drawn above the floating sidebar and took clicks meant for the traffic lights, Back and Forward (a real click on close hit `FindBarView`).
- **Root cause:** compact mode lifted the sidebar and its shadow only just above the page card (`container`). The page tools laid over the card (find bar, zoom indicator, page notice) sit higher, just below the bezel, and the find bar sits at the card's top right, under a right-hand floating header.
- **Fix:** in compact mode the shadow goes just below the bezel, the sidebar above the shadow, the header above the sidebar, and the find bar is added below the shadow.
- **Lesson:** when a view changes layers, list everything else added to that range later (find bar, notices) and give each an explicit place.

## M13b: Copy URL, custom shortcuts, site search, auto picture in picture (#220–#249)

### 220. A Focused Web View Claims ⌘ Keys Nobody Is Bound To
- **Area:** E2E tests of unbound shortcuts (`ShortcutsSearchPiPSmokeE2ETests`)
- **Symptom:** after New Tab moved from ⌘T to ⌘K, `window.performKeyEquivalent(⌘T)` still returned `true` while a page field had focus. The same happened for ⌘P after Print was unbound.
- **Root cause:** `WKWebView.performKeyEquivalent` takes ⌘-key equivalents while it is first responder. It sends them to the page first and re-dispatches them later if the page doesn't use them. So the return value says "WebKit took it", not "a shortcut ran".
- **Fix:** the tests check what should not happen instead: `BrowserShortcut.match` is nil, no menu item has the key, no Command Bar opened, the sidebar didn't toggle.
- **Lesson:** never assert `false` from `performKeyEquivalent` while a web view has focus. Assert the missing effect.

### 221. `NSMenu.performKeyEquivalent` Said Yes to ⌘S With No ⌘S Item
- **Area:** menu bar after rebinding Toggle Sidebar
- **Symptom:** with Toggle Sidebar moved to ⌃⌥⇥, `NSApp.mainMenu.performKeyEquivalent(⌘S)` returned `true`. Yet a walk of every item found none with ⌘S, and the sidebar didn't toggle.
- **Root cause:** not pinned down. Most likely AppKit's or SwiftUI's own menu handling claims the key (an item that isn't in the walked tree, or a disabled standard item). Nothing of Aere's runs.
- **Fix:** the test checks that no walked item keeps ⌘S and that the sidebar stays put.
- **Lesson:** like #220, the menu's return value is not evidence. Check the item list and the effect.

### 222. The Shortcut Recorder Needed `acceptsFirstMouse`
- **Area:** `ShortcutRecorderView`
- **Symptom:** a real click on a recorder in the (inactive) Settings window didn't start recording ("Clicking the New Tab recorder starts recording" failed).
- **Root cause:** same as #36 / #38. The first click into a window that isn't key only activates the window, unless the view accepts first mouse.
- **Fix:** `acceptsFirstMouse(for:) → true`, so one click starts recording, as in System Settings' key recorders.

### 223. A PiP Close Sent While PiP Was Still Opening Was Dropped
- **Area:** `AutoPictureInPicture`
- **Symptom:** about one run in three, switching Space and straight back left the video in picture in picture ("spaceExited" failed after 8 s). Switching tabs, where the test waited for the enter answer first, always worked.
- **Root cause:** `closeAllMediaPresentations` arriving while the PiP window is still animating in (enter answered, or not yet) does nothing.
- **Fix:**
  - A tab shown again before its enter request is answered closes when the answer arrives (`closeWhenAnswered`).
  - Every close is re-sent up to twice, 0.6 s apart, while the tab is shown, wasn't popped out again, and its video is still in PiP.
- **Lesson:** WebKit presentation changes are transitions. A request during one may be ignored, so check the state and repeat (bounded).

### 224. Auto-PiP Defaults Off Under the Test Host
- **Area:** `AereSettings.autoPictureInPicture`
- **Why:** many existing tests play the fixture video and then switch tabs or Spaces (Media, Now Playing, cross-feature suites). With auto-PiP on by default, each would open a real PiP window on the owner's desktop and change those tests' media state.
- **Fix:** absent key = on in the app, off when `isXCTestHost`. The auto-PiP test turns it on with a real press of the General switch and checks it survives a relaunch.
- **Lesson:** a new default that reacts to ordinary actions (switching tabs) needs a test-host default too, or it leaks into every older test.

### 225. Key Events Need Normalising Before They Can Be Compared
- **Area:** `KeyCombo(event:)`
- **Facts:**
  - Synthetic test events carry `keyCode` 0 plus characters. Real ones carry the key code.
  - ⇧ changes the character (`+` for `=`). ⌥ changes it to non-ASCII (`˜` for ⌥N, `ˆ` for ⌥I).
  - Named keys (Tab, arrows) have control or function-key characters.
- **Fix:**
  - Named keys come from the key code, or else the function-key character.
  - Printable keys come from `charactersIgnoringModifiers`, lower-cased, with shifted symbols folded to their base key.
  - Only when that is non-ASCII is the ANSI key-code table used.
- This keeps every pre-M13b shortcut test (which sends `keyCode: 0` events) passing against the table-driven matcher.
- **Limit:** on non-ANSI layouts, an ⌥ shortcut is recorded by its ANSI key position.

### 226. ⌃ Shortcuts Are Caught in `sendEvent`, Not Only ⌃⇥
- **Area:** `BrowserWindow.sendEvent`
- **Symptom (design):** a shortcut rebound to a ⌃ key (no ⌘) would reach a focused page field as text editing or focus navigation. Before M13b only ⌃⇥ was caught there.
- **Fix:** any key-down with ⌃ and without ⌘ that matches a live binding is performed in `sendEvent`. Unbound ⌃ keys (⌃A, ⌃E in fields) still reach the page.
- **Lesson:** binding a ⌃ letter takes it from text fields. The editor allows it; Arc does too.

### 227. Menu Keys Must Follow Bindings Live
- **Area:** `BrowserCommands` (SwiftUI `.commands`), `ShortcutMenuModel`
- **Root cause:** SwiftUI `.keyboardShortcut` values only update when the `.commands` body is re-evaluated.
- **Fix:**
  - The body reads `ShortcutMenuModel.shared.revision` (`@Observable`).
  - `syncMenuBar()` also writes the key equivalent and mask onto the live `NSMenuItem`s, matched by title (#141), so File ▸ New Tab shows ⌘K the moment it is recorded.
  - `AereSettings.reload(for:)` re-syncs, because every test session has its own bindings.

### 228. A Conflict Message Pushed Its Own Row Out of Sight
- **Area:** `ShortcutsEditorView`
- **Symptom:** in the first conflict snapshot, the banner and Swap / Keep buttons pushed the list down. The Reload Page row whose key was being swapped scrolled out of view, so the message referred to something you couldn't see.
- **Fix:** `record(_:for:)` sets `scrollTarget`. The next `layout()` scrolls that row into view.

### 229. The Reserved-Key Table Missed macOS and Text-Editing Keys
- **Area:** `ShortcutBindings.reserved` (adversarial QA)
- **Symptom:** the recorder accepted ⇧⌘Q (Log Out), ⌥⇧⌘Q, ⌃⇧⌘3 / ⌃⇧⌘4 (screenshot to the clipboard), ⇧⌘6, ⌘F5 (VoiceOver), ⌥⌘F5 (Accessibility Shortcuts), ⌥⇧⌘Esc (Force Quit) and ⌃F1–⌃F8 (keyboard navigation). It also accepted ⌘← / ⌘→ / ⌘↑ / ⌘↓ (with or without ⇧) and ⌘⌫. `BrowserWindow.performKeyEquivalent` takes a bound key before the focused field sees it, so Back on ⌘← would stop ⌘← moving the caret in the address pill, the Command Bar and every page form.
- **Fix:** all of those are in the table (owner "Text Editing" for the caret keys). The M13b audit's ⌃F5 binding became ⌃F9.
- **Test:** `testReservedSystemAndTextEditingKeysAreRefusedWithRealKeys` records each one with a real key event; it failed at ⇧⌘Q before the fix.
- **Lesson:** a "never bind" table must cover the text system's editing keys as well as the system's own shortcuts, because window-level shortcuts run before the first responder.

### 230. Stored Shortcuts Were Read in Dictionary Order, All or Nothing
- **Area:** `ShortcutBindings.init` (tampered `aere.shortcuts.custom`)
- **Symptoms:**
  - One value of the wrong type (`"reload": 5`) failed the whole `as? [String: [String]]` cast, so every good override was dropped.
  - With thousands of unknown ids, `stored.prefix(BrowserShortcut.all.count)` kept 38 random entries (a Swift dictionary has no stable order), so a real override was usually lost.
  - A list whose every key was invalid (`["1:q", "0:j"]`) left the shortcut unbound.
- **Fix:** read `stored[shortcut.id] as? [String]` for each shortcut in `BrowserShortcut.all` order. An explicitly empty list still unbinds; a non-empty list with nothing valid left keeps the defaults. Two shortcuts claiming one key were already resolved in editor order by `rebuildLookup`.
- **Test:** `testTamperedStoredShortcutsLoadSafelyAndTheSameEveryTime` (failed at "A good entry survives a bad neighbour" before the fix; 5,000 bogus ids load in under 1 ms).
- **Lesson:** never `prefix` a dictionary to bound it. Iterate the known keys.

### 231. A Site-Search Template With "%%s" Was Accepted
- **Area:** `SiteSearchEngine.validated`
- **Symptom:** `https://example.com/?q=%%s` passed: the probe `%aereprobe` starts with the valid escape `%ae`. At search time the stray `%` sat in front of the encoded query, so its first two characters were read as an escape (`%ca` for "cats") or re-encoded, depending on the query.
- **Fix:** every `%` in a template must start `%s` or a two-digit hex escape (`.templateStrayPercent`: "Every % in the URL must be %s or a code like %20."). Real escapes such as `%20` and `%2D` still pass.
- **Test:** `testSiteSearchEncodingTemplatesKeywordsAndModeExits` (failed before the fix). The same test pins the exact encoding of spaces, `+`, `&`, `#`, `%`, a typed `%20`, emoji, Hebrew, a newline and 10,000 characters, and checks the fixture server receives exactly that query in both `%s`.

### 232. Auto-PiP Would Pop Out a Muted Autoplay "Hero" Video
- **Area:** `AutoPictureInPicture.shouldPopOut`, `AerePageScript` media report (found by reading; regression test)
- **Symptom (design):** `MediaState.isPlaying` is true for any playing element, and `pipCandidate` took the first playing video. A news or shop page with a muted, looping background video would pop that loop into PiP whenever you switched tabs. With a hero above the video the person was watching, the hero was the one chosen.
- **Decision:** only a video playing *with sound* (not muted, volume above 0, not `disablepictureinpicture`) pops out. Safari's and Chrome's automatic PiP also aim at the video being watched, not at decorative loops.
- **Fix:**
  - The page script reports `autoPiP` (some video is audible and allows PiP), stored as `MediaState.canAutoPictureInPicture`, which `shouldPopOut` requires.
  - `pipCandidate` prefers an audible playing video, then any playing video, then any video. Manual PiP from the mini-player still works on a muted video.
- **Test:** `testAutoPictureInPictureEdgeCasesRecordedWithoutAPiPWindow`: the hero never pops out; with hero + played video, the dry run names `main`.

### 233. A Closed Popped-Out Tab Stayed in `poppedOut`
- **Area:** `AutoPictureInPicture.update`
- **Symptom:** `forget(_:)` was never called. Closing a tab that had been popped out (while another tab was shown) doesn't change what the window shows, so `update` returned at `previous == now` and kept the id for the window's lifetime.
- **Fix:** `update` first forgets popped-out ids whose item no longer exists in the Workspace.

### 234. A Shortcut Recorder Kept Recording After Its Window Closed
- **Area:** `ShortcutRecorderView`
- **Symptom:** click a recorder, close the Settings window. A closed window keeps its first responder, so the recorder still said "recording" (accessibility value and drawing) when the window came back. The next ⌘ key pressed there would have been recorded instead of doing its job.
- **Fix:** each recorder observes its window's `willCloseNotification` (`queue: nil`, so it runs before `close()` returns) and ends recording; moving to another window ends it too.
- **Test:** `testSwapCyclesUnbindSecondWindowRelaunchAndClosedRecorder` (failed before the fix).

### 235. Little Arc Ignored Copy URL Rebound to a ⌃ Key
- **Area:** `LittleArcPanel`
- **Symptom:** with Copy URL on ⌃⌥C, the browser window copied (its `sendEvent` catches ⌃ shortcuts, #226) but Little Arc didn't. Its panel only checked `performKeyEquivalent`, which plain ⌃ keys don't go through, so the key went to the page.
- **Fix:** `LittleArcPanel.sendEvent` catches a ⌃ (no ⌘) key-down that matches Copy URL, as `BrowserWindow.sendEvent` does.
- **Test:** `testControlBindingsInFieldsLittleArcAndOverCards` (failed before the fix). The same test documents #226: unbound ⌃A reaches the page field, and bound to Toggle Sidebar it toggles the sidebar and the page never sees it.

### 236. Copy URL Copied the User Name and Password in the Address
- **Area:** `URLCopier`, `LittleArcWindowController.copyURL`
- **Symptom:** a page opened as `http://alice:s3cret@host/…` keeps the credentials in `WKWebView.url`. ⇧⌘C put `http://alice:s3cret@…` on the clipboard and in the toast.
- **Decision:** strip them (the owner's privacy rules: passwords never go to the pasteboard, logs or the screen). Path, query and fragment are kept.
- **Fix:** `URLCopier.shareable(_:)` drops `user` and `password`. `URLCopier.copy` returns what it wrote, the toast shows that, and Little Arc uses the same function.
- **Test:** `testCopyURLFromOddPagesSplitsAndRapidPresses` (failed before the fix).

### 237. The Copied Toast Held Megabytes; the App Kept Every Copied URL
- **Area:** `CopiedToastView`, `URLCopier.copied`
- **Symptoms:**
  - A 2 MB `data:` URL went into the toast's label and its accessibility value whole.
  - `URLCopier.copied` (meant for tests) grew for the app's lifetime, incognito pages included.
- **Fix:**
  - The toast cuts its detail to 600 characters in the middle (`CopiedToastView.shortened`). The pasteboard still gets the whole address (copy of 2 MB: 3 ms).
  - `copied` is appended only under the XCTest host / `--ui-testing`.

### 238. Two Stored Site Searches Could Share One Id
- **Area:** `SiteSearchSettings.init` (tampered `aere.siteSearch.engines`)
- **Symptom:** the duplicate-keyword check skips the engine's own id (so an edit doesn't clash with itself). Two stored engines with one id therefore both loaded, and Edit / Delete acted on the first only.
- **Fix:** on load, an engine whose id is already taken is dropped.
- **Test:** `testTamperedSiteSearchListLoadsSafelyAndEmptyListPersists` (failed before the fix). javascript:, data: and host-`%s` templates are dropped there too. 20,000 stored engines (2.6 MB) load in 30 ms, keeping 64. Deleting every engine is kept across a relaunch.

### 239. On AZERTY, ⌘& Selected Tab 7
- **Area:** `KeyCombo(event:)`
- **Symptom:** the shifted-symbol fold (`&` → `7`) assumed ANSI, where `&` needs ⇧. On AZERTY the number row types `& é " ' ( § è ! ç à` *without* ⇧, so ⌘& (the "1" key) became ⌘7 (Tab 7), ⌘( became Last Tab and ⌘! became Tab 1. Before M13b these keys matched nothing; macOS menus read ⌘& as ⌘1 there.
- **Fix:**
  - Without ⇧, a key whose ⇧ character is a digit (`NSEvent.characters(byApplyingModifiers: .shift)`) is that digit.
  - An ANSI-shifted symbol typed without ⇧ is named by its key code.
  - The fold applies only when ⇧ is held, or for keys outside the ANSI table (keypad + still zooms in) and key-code-0 synthetic events.
- **Test:** `testReservedSystemAndTextEditingKeysAreRefusedWithRealKeys`: ⌘& / ⌘" / ⌘( / ⌘! with real key codes select Tabs 1 / 3 / 5 / 8. AZERTY's `'` key (⇧ gives 4) is checked through `KeyCombo(keyCode:characters:flags:shiftedCharacters:)`, since the test Mac's layout is ANSI.

### 240. Auto-PiP Tests Run as a Dry Run
- **Area:** `AutoPictureInPicture.recordsInsteadOfPresenting` (tests)
- **Why:** a real `requestPictureInPicture` under the test host opens a real PiP window on the owner's desktop.
- **How:** with the flag on, the enter request is `window.__aereMedia.enterPiP(true)`. It picks the video and answers exactly as the real call would ("ok", "no-video", "error:…"), records the chosen element in the aere world's `lastPiPCandidate`, and opens nothing. Closes are counted in `closeRequests` and never sent. The adversarial class turns it on and its `tearDown` turns it off.
- **Limit:** the M13b smoke test (`testAutoPictureInPictureOnTabAndSpaceSwitches`) and the M5 Media test still use real PiP, so a full-suite run still opens PiP windows briefly.

### 241. Media Tests Opened Real PiP Windows on the Owner's Desktop
- **Area:** E2E harness / `AutoPictureInPicture.recordsInsteadOfPresenting`, `BrowserWindowController.enterPictureInPicture`
- **Symptom:** `MediaSmokeE2ETests.testPictureInPictureFromTheMiniPlayer` (M5) and `ShortcutsSearchPiPSmokeE2ETests.testAutoPictureInPictureOnTabAndSpaceSwitches` (M13b) entered real picture in picture, so every full run briefly floated a PiP window over whatever the owner was doing — against the zero-focus-stealing rule.
- **Fix:** under the XCTest host every PiP request (auto-PiP and the mini-player's button) is a dry run by default: `enterPiP(true)` makes the page pick the video (or refuse, e.g. `disablepictureinpicture`) and answer as a real request would, without opening a window. A run opts into real PiP with `TEST_RUNNER_AERE_REAL_PIP=1` (the host sees `AERE_REAL_PIP=1`); the two tests then also assert the real `isInPictureInPicture` round trip. Classes that change the switch restore `defaultRecordsInsteadOfPresenting` in tearDown.
- **Lesson:** any test path that can open a system window (PiP, print, save panels, alerts) needs a recorded/dry-run default and an explicit opt-in for the real thing.

### 242. The Long-Lived Networking Process Ran Out of Sandbox Extensions

- **What happened (M13 integration):**
  - With M13a and M13b merged, the suite grew to 382 tests. In every full run one download test then failed, never the same one twice: `ScenarioWorkflows…AndDownload` in two runs, `CrossFeatureProfiles…IncognitoDownload…` in the third. Run on its own, each passed.
  - The download item said "Cannot create file" (`NSURLErrorDomain -3000`, underlying `EPERM`) for a path inside the session's own `/tmp/aere-uitest-<uuid>/Downloads`.
- **Root cause.** The system log (`/usr/bin/log show`, not zsh's `log` builtin) showed WebKit's Networking process logging `sandbox_extension_consume failed: 12 (Cannot allocate memory)` and failing to open the new store's SQLite files.
  - One Networking process serves the whole test host for the whole run.
  - It consumes a sandbox extension for the folders of every data store it opens.
  - Every test session makes new stores, so after a few hundred tests the process has no extensions left and cannot write anywhere new.
  - The first test that then needs a new file (a download) fails. Which test that is depends on how many stores came before.
- **Fix.** `AereE2ETestCase.restartNetworkProcess()` runs in each test class's `setUp`, when no session is live.
  - It finds the `com.apple.WebKit.Networking` process this host is responsible for, using `responsibility_get_pid_responsible_for_pid` (looked up with `dlsym`). XPC services have launchd as their parent, so the parent pid doesn't identify them.
  - It kills that process, and WebKit starts a fresh one on demand.
- **First attempt, which did nothing.** `-[WKWebsiteDataStore _terminateNetworkProcess]` on a new `.nonPersistent()` store ended nothing, because that store had no connection yet. The system log still showed only two Networking pids for the whole run. Check that the restart happened (count the pids in the log), not only that the call ran.
- **Lessons:**
  - A failure that moves between tests and only appears in long runs points at a resource that accumulates in a long-lived process.
  - Read the system log for the WebKit XPC services. Their errors do not reach the app's own console.
  - Real use opens a handful of data stores, not hundreds, so the app itself needs no change.

## M17 bloat pass (#250–#259)

### 250. Generic AppKit Views Can't Have Static Stored Properties
- **Area:** `BrowserShell/SuggestionsLayer.swift` (Swift)
- **Symptom:** the password and address suggestion layers each had `private static let live = NSHashTable<…>`, `static let clickDelay` and `static let maxRows`; a generic `SuggestionsLayer<Kind>` can't declare static stored properties ("static stored properties not supported in generic types").
- **Fix:** one file-level `liveSuggestionLayers` table of `NSView`s, filtered with `as? SuggestionsLayer<Kind>` in `visible(in:)` (each kind still finds only its own layer, in the same order); `clickDelay` and `maxRows` are computed statics. The old class names are typealiases, so `PasswordSuggestionsLayer.clickDelay`, `as? PasswordSuggestionsCard` and `row.login` in tests compile and mean what they did.

### 251. Moving Drawing Code Into a New File Needs Its Imports Again
- **Area:** `SWIFT_UPCOMING_FEATURE_MEMBER_IMPORT_VISIBILITY` (Xcode build)
- **Symptom:** `property 'cgPath' is not available due to missing import of defining module 'SwiftUI'` in the new `SuggestionsLayer.swift` (`SpaceColor.swift` needed the same import for `SpaceBackdrop.drawSpaceDisc`).
- **Cause:** `ScribblePen` builds SwiftUI `Path`s; `.cgPath` is a SwiftUI member, and with member import visibility every file that touches it must `import SwiftUI` itself, even if the type came through another file.
- **Lesson:** when code moves between files, copy the imports its members need, not only the ones its types need.

### 252. Compacting Injected JavaScript Is Only Safe Without Template Literals
- **Area:** `AerePageScript.compact(_:)`, `NotificationPageScript.template`
- **What:** the scripts are built once per launch without leading indentation, blank lines and whole-line `//` comments (−27 % for the "aere" script, −23 % for the shim). JS strings can't span lines, and a regex can't start with `//`, so those removals can't touch string or regex contents — except inside a multi-line template literal (backticks), where a line is string content.
- **Fix:** `compact` returns the script unchanged if a line it would keep has a backtick; `BrowserShellSmokeE2ETests.testCompactedPageScriptsParseAndInstall` asserts the compacted text has none and that every part still installs. End-of-line comments are left in place: stripping them needs a tokenizer (`'https://…'` contains `//`).
- **Bug found by that test:** the first guard looked at the whole script, and the translation part has backticks in whole-line `//` comments (`` // Everything translatable inside `root` ``), so the "aere" script was silently left uncompacted while the byte estimate (a script without the guard) said −27 %. The guard now looks only at the kept lines. Lesson: measure what is injected, not a model of it.
- **Check while editing:** `node --check` on the emulated output caught nothing, but is a cheap guard before a build.

### 253. Sharing Event-Listener Code Must Keep the Registration Order
- **Area:** `fieldFocus` / `submissions` in `AerePageScript`
- **Why it matters:** listeners of the same type on the same target run in the order they were added. The password part used to add its `focusout` / Esc `keydown` / `scroll` / `resize` / `pagehide` listeners before the address part added its own, so for one event the login message was posted first.
- **How:** each part calls the shared factory in its own section (`fieldFocus('login', …)` in the password part, `fieldFocus('address', …)` in the address part), not once in the prelude for both; listeners of different types moving relative to each other doesn't matter.

### 254. A Process Check by Command Line Misses `python3 -I bench.py`
- **Area:** working beside the benchmark (agents)
- **Symptom:** `pgrep -f tools/bench/bench.py` found nothing while the benchmark ran (it runs as `python3 -I bench.py` from `tools/bench`), so test builds overlapped a benchmark run.
- **Fix:** the flag file `/tmp/aere-bench/QUIET` is the only check: while it exists, no `xcodebuild`, `tools/e2e.sh` or `swiftc`.
- **Lesson:** match what `ps` actually shows (relative paths, interpreter flags), or better, agree on an explicit flag.

## M17 perf pass (#260–#269)

### 260. Every Sidebar Row Held a Loading Mark's Display Link

- **What happened (M17).** `TabRowView` built its loading mark in `.working` mode and only toggled `isHidden`. `AereBrowserMarkView.updateAnimationState` starts a display link whenever the mode animates and the view is in a visible window; it never looks at `isHidden`. So every row (30 tabs = 30 marks) held a display link while nothing loaded. Under the test host, where marks animate even in occluded windows, the new `PerformanceBudgetE2ETests` found all 20 rows' marks with `hasDisplayLink`.
- **Fix.** The row's mark is `.still` unless the tab loads (`apply` sets the mode with `isHidden`). (`AereBrowserMark.swift` itself was left alone: another agent owns it this milestone.)
- **Measured.** `sample` of the Release app showed no `tick` calls, so AppKit apparently doesn't fire a view display link for a hidden view; the fix is about not holding the links, not a measured CPU win.
- **Lesson:** an animating view hidden with `isHidden` is still "animating" to its own bookkeeping. Switch the animation off, not just the visibility.

### 261. WKWebView's Hidden-Page Timer Throttling Stops at One Second

- **What happened (M17).** Background tabs are out of the window, so WebKit treats them as hidden pages and aligns their DOM timers to 1 s. A dashboard with a 250 ms counter still woke its WebContent process every second: 8 such tabs cost 0.16 % CPU each and a share of 350 wakeups/s.
- **Root cause.** Safari also sets WKPreferences' private `_hiddenPageDOMTimerThrottlingAutoIncreases`, which makes the alignment grow while the page stays hidden (capped by WebKit per number of such pages). WKWebView leaves it off (read at runtime: `false`; `_hiddenPageDOMTimerThrottlingEnabled` and `_pageVisibilityBasedProcessSuppressionEnabled` are already `true`).
- **Fix.** `WebKitTabEngine.enableHiddenPageTimerBackoff` sets it on every configuration, behind `responds(to:)`. Background dashboards went to 0.01–0.06 %, total idle wakeups at 30 tabs from ~350 to ~180–220/s.
- **Lesson:** compare WKPreferences' private defaults with what Safari turns on before building your own throttling; read them at runtime (`value(forKey:)`), the headers don't say.

### 262. The App Process's Idle CPU Was WebKit's Display Link, Not Aere

- **What happened (M17).** At 30 idle tabs the app process used 1.56 % CPU, the most suspicious number in the per-process breakdown.
- **Finding.** `sample <pid> 10` showed no Aere frame. The main thread ran `RemoteLayerTreeDrawingAreaProxy::commitLayerTree` (the visible page's 4 Hz updates, UI-side compositing) and Core Animation commits; besides that there were ~130 short-lived `CVDisplayLink` threads in 10 s: WebKit's `DisplayLink` starts a CVDisplayLink for each rendering update (`scheduleDisplayRefreshCallbacks` → `CVDisplayLink::start` → `pthread_create`) and stops it ~170 ms later.
- **Lesson:** sample before optimizing. The visible page's repaint costs the UI process, the GPU process and its WebContent process in every WebKit browser; only the background tabs (#261) were Aere's to fix.

### 263. Each WKWebViewConfiguration Has Its Own Process Pool Object

- **What happened (M17).** Prewarming a web process at launch (`WKProcessPool._warmInitialProcess` on `WKWebViewConfiguration().processPool`) didn't speed up the first page, and `_hasPrewarmedWebProcess` on the tab's own configuration's pool read 0.
- **Root cause.** Every `WKWebViewConfiguration()` creates its own `WKProcessPool` object (`===` is false between two), despite the API's deprecation note that multiple pools "no longer have any effect". The prewarmed process went to the pool it was asked on.
- **Fix.** `prewarmWebProcess()` warms a new pool and keeps it in `prewarmedPool`; the first configuration `makeConfiguration` builds afterwards takes it (once). `_hasPrewarmedWebProcess` then read 1 and the first paint came sooner.
- **First fix, reverted.** One pool for every tab gave the best cold start (~80 ms) but three full-suite failures: a relaunched session placed the password suggestions card at y = 0, and two crash tests kept the crash card after a reload (both crash tests passed alone). A shared pool lets WebKit reuse processes across web views (after crashes, across test sessions); that is a behaviour change, not a launch tweak.
- **Lessons:** check that a warm-up reaches the object that uses it; a cheap private getter (`_hasPrewarmedWebProcess`) answers it in one run. Sharing a process pool is not free: run the whole suite, not only the launch.

### 264. Opening Aere From a Link Loaded the Previous Tab First

- **What happened (M17).** Launch timestamps showed two web views at launch from a link: `BrowserWindowController.init` woke the Space's saved selection (and `applyRestored` the restored window's), then the link's tab was opened and selected. The old page took the first web process and loaded alongside the link; in the cross-browser bench's later runs that old page was the JS workload page.
- **Fix.** `wakesSelection: false` for windows opened for links and for restored windows when `launch()` has links; `launch()` wakes the restored windows' selections 0.5 s later (`deferredRestoreWakeDelay`). Second-launch cold start went from 482 to 448 ms (median of 6, together with #263).
- **Lesson:** time the launch path step by step with the real entry point (`open -a app <url>`); restore-then-navigate orders are easy to get wrong and invisible in a profile of one launch.

### 265. `xctrace --launch` Hung on the GUI App

- **What happened (M17).** `xcrun xctrace record --template 'Time Profiler' --time-limit 4s --launch -- <bench app>` never ended: the app stayed up and xctrace ignored SIGINT and its time limit; it had to be killed (only the pids we started, never by an app-name pattern — the overseer's benchmark runs an app with the same name).
- **Instead.** A throwaway build that appends `<epoch ms> <step>` lines to a file at each launch step, compared with the page's own `performance.timeOrigin` and first-contentful-paint beacon. It showed the order problem in #264 at once.
- **Also:** importing `tools/bench/bench.py` from a driver script wrote `tools/bench/__pycache__/` into the worktree (and into a commit, amended). Run drivers with `python3 -I -B`.

## M17 perf pass 2 (#270–#279)

### 270. WKWebView Renders Pages Near 60 fps on a 120 Hz Display

- **What happened (M17 pass 2).** On the built-in ProMotion display, requestAnimationFrame ran at 60.0 Hz in Aere and in a minimal WKWebView host; the window and the display were at 120 Hz.
- **Root cause.** WebKit's internal feature `PreferPageRenderingUpdatesNear60FPSEnabled` (default on in WKWebView and Safari) picks the display rate's divisor nearest 60 for page rendering updates.
- **Fix.** `WebKitTabEngine.setMatchesDisplayRefreshRate`: find the `_WKFeature` by key in `WKPreferences._features` (class method) and call `_setEnabled:forFeature:` (a `Bool` argument, so through `method(for:)` + `@convention(c)`, not `perform`). Then rAF ran at 120 Hz. Behind a Settings switch, on by default.
- **Gotcha 1: when it applies.** Setting it on a live page's preferences changes nothing until that page's display link is set up again (the web view is put back in a window). A reload kept the old rate in the test host; a tab switch picked up the new one. So: new web views at once, open tabs when next shown.
- **Gotcha 2: testing a defaults switch through launch arguments.** `-key NO` in the argument domain is the *string* "NO", and `defaults.object(forKey:) as? Bool` is nil for it, so the default (on) won. Pass `-key "<false/>"` (a property-list boolean) when A/B testing a `Bool` setting from the command line.
- **Cost.** Continuously animating pages cost ~1.6–1.8× CPU and energy at 120 Hz; idle and background pages don't change (docs/features/m17-performance.md, "Pages and WebKit").

### 271. Unloading Tabs Under Memory Pressure: Eligibility Is Checked Twice

- **What happened (M17 pass 2).** Memory-pressure unloading reuses hibernation, whose check is asynchronous: `checkCanHibernate` asks WebKit for the media playback state and then reads the scroll position in the "aere" world before it answers. Between the sweep picking a tab and that answer, the tab can be selected, show a JS dialog or a save banner, or start playing.
- **Fix.** `Workspace.memoryPressureCandidates()` filters synchronously (loaded, not shown in any window, `mayUnloadUnderPressure(state)`: no prompt, no password/address offer, no audio, no playing media or PiP); `unloadForMemoryPressure` re-runs the same checks after `checkCanHibernate` answers and only then calls `hibernate`. The completion reports whether the tab really went, so the unloader's record holds only real unloads.
- **Test sources, not real pressure.** The XCTest host gets a `SimulatedMemoryPressureSource`; a test never allocates memory to cause pressure, and a real warning on the test Mac (a busy build machine) can't unload a test's tabs mid-assertion.
- **Rounding.** Batches are `ceil(eligible × fraction)`, at least one. With two eligible tabs a critical batch unloads one (50 %), not both; the first version of the test expected both. Write batch tests from `batchSize`, not from intuition. The tabs of one batch also finish in any order (each answers `checkCanHibernate` on its own), so a test compares the set of unloaded tabs, not a list (it failed once on order).
- **Lesson:** when an action reuses an asynchronous permission check, re-check every condition in its completion; and keep anything that reacts to system events injectable, so tests drive it without disturbing the machine.

### 272. A Layer-Backed View That Draws Gets a Bitmap the Size of Its Bounds

- **What happened (M17 pass 2).** Aere's app process held ~160 MB with one tab and ~226 MB at 100 tabs, 119 MB of it `CoreAnimation` in `vmmap`. Walking the window's layer tree (a throwaway test) found window-sized backing stores (1240 × 800 pt at 2× = 15 MB each, plus AppKit's content layer) for views that paint only their edges: the Space bezel (an 8 pt ring), the page card's checker shadow + face, the card's ink outline, the hidden Split View container, and the (usually hidden) sidebar drop indicator.
- **Root cause.** A layer-backed `NSView` that overrides `draw(_:)` gets a backing store covering its whole bounds, however little it paints, and keeps it while hidden once it has drawn.
- **Fix.** `EdgeStripsView`: four thin subviews along the edges (`depth` in, `outset` out) that each draw the same artwork in the host's coordinates, clipped to themselves. The card face inside the strips is `CardClipView`'s layer `backgroundColor` (`wantsUpdateLayer`), the Split View container's too; the drop indicator's layer has no contents while it shows no mark. App process with one tab: 161 → 108 MB.
- **Gotcha 1: overhang.** Views don't clip their drawing to their bounds, and the rough outline wobbles and overshoots up to ~5 pt past them; the full-size view showed that overhang, the first strips cut it off (the card's top-left corner lost its closing stroke). `EdgeStripsView.outset` lets the strips reach past the bounds.
- **Gotcha 2: `cacheDisplay` ignores layer masks.** Snapshots draw through `draw(_:)` even when the screen uses `updateLayer`, and without the layer's rounded mask: `CardClipView.draw` fills a rounded rect, not its dirty rect, so snapshots keep the card's corners.
- **How to check pixels without screen recording.** `screencapture -l` needs a permission the test runner doesn't have; `CALayer.render(in:)` of the window's root layer in a test host shows the real backing stores (masks included), and comparing it before and after found gotcha 1 where `cacheDisplay` snapshots only hinted at it.
- **Lesson:** look at `vmmap`'s CoreAnimation line before guessing at app memory; any decoration that only touches the edges of a big view belongs in strips or in layer properties, not in `draw(_:)`.

### 273. The Bench Cleanup Refused Whenever Any "Aere Browser Dev" Ran

- **What happened (M17 pass 2).** `tools/bench/cleanup-bench-app.sh` printed "the bench app is running" with no bench app open, so `bench.py` went on with the previous probe's 30 restored tabs still in the bench app's storage (that run was thrown away).
- **Root cause.** The check was `pgrep -f "Aere Browser Dev.app/…"` (true for any Dev app — here another test host) and `ps -axo command | grep -q "aere-bench.*Aere Browser Dev.app/Contents/MacOS"`, whose own command line matched its pattern (#254 again, in the cleanup script this time).
- **Fix.** One check, `ps -axo command | grep -q "^[^ ]*[a]ere-bench/.*Aere Browser Dev.app/Contents/MacOS/"`: the executable path must start the command line and lie under an `aere-bench/` folder, and `[a]` keeps grep from matching itself.
- **Also:** a throwaway probe that dies mid-run (here a `KeyError` on a per-process entry `procstat` wrote without wakeup counters) leaves its bench server holding the output pipe, so `… | grep` never ends and the launched app keeps running. Kill only those pids (`ps -o ppid` = 1, paths under the bench folder), never by app name.
- **Lesson:** every "is it running?" check in a script needs the same care as one typed by hand; test it while an unrelated app of the same name is open.

## M15a split layouts, drag and drop, Space colour, Little Arc profiles (#300–#329)

### 300. Writing Drag State From a Closure That Reads It Aborted the App

- **What happened (M15a).** The first in-process drag of a sidebar row ended in `abort()` (crash report under `~/Library/Logs/DiagnosticReports/Aere Browser Dev-*.ips`, symbolicated with a few lines of Python over the JSON). The frame was `SidebarView.startDrag`.
- **Root cause.** `dragState?.canFavorite = canDrop?(…)`. The assignment opens a write access to `dragState`, then calls the window's `canDrop` closure, which reads `rootView.sidebar.dragState` (to learn whether the drag is foreign). Swift's runtime exclusivity checking catches the overlapping read and write and traps, in Debug and Release.
- **Fix.** Compute into a local first (`let canFavorite = canDrop?(…) ?? false`), then store it.
- **Lesson:** never assign a property from a call that can reach back into the same object; callbacks to a controller usually do.

### 301. The Grid's Column Divider Is Under the Row Divider in the Middle

- **What happened (M15a).** A test pressed the middle of `aere.splitDivider.column` in a 2 × 2 grid and dragged it sideways: nothing moved.
- **Root cause.** The two dividers cross at the grid's centre and the row divider is added last (on top), so `hitTest` found the row divider there and the press resized the rows (sideways movement is no change for a row).
- **Fix.** The tests take a divider at 25 % of its length (`dragDivider(_:dx:dy:at:in:)`). In the app the crossing point resizes the rows; anywhere else on the column divider resizes the columns.
- **Lesson:** where two drag handles overlap, decide which one wins and press outside the overlap in tests.

### 302. A Drag That Leaves the Window Still Reports to the Window It Started In

- **What happened (M15a).** Dragging a sidebar tab out of window A and over window B's sidebar, the in-process tracking (#77) gave points in A's coordinates. Hit-testing them in B found the wrong rows or nothing.
- **Root cause.** AppKit sends `mouseDragged` and `mouseUp` to the view that got `mouseDown`, wherever the pointer goes, in its window's coordinates. That is also what the real drag events look like.
- **Fix.** `BrowserWindowController.routeSidebarDrag` converts the point to screen coordinates (`window.convertPoint(toScreen:)`), finds the front-most other browser window of the same workspace containing it (`NSApp.orderedWindows`), and that window converts back (`acceptForeignSidebarDrag`). The other window shows its own drop indicator and takes the drop as a *foreign* drop (`Workspace.drop(…, foreign: true)`), then the source window lets go of its selection (`releaseSelection(of:)`).
- **Lesson:** between windows, pass screen points; a window point means nothing to another window.

### 303. The Hex Field Showed a Different Colour Than the One Typed

- **What happened (M15a).** After typing `#3A7BD5` and Return, the field read `#4593FF`.
- **Root cause.** A pad stop keeps only hue and saturation. The field was refreshed from the main dot's full-strength colour (`SpaceColor.dotColor`, brightness 1), so any colour that isn't fully bright came back as its brighter twin.
- **Fix.** The card remembers the value typed or picked with the eyedropper for the stop it produced (`enteredHex`), and keeps showing it while the main colour is still that stop. A dragged dot or a preset shows the dot colour again. The docs say the pad has no brightness: intensity and the light/dark mode set the tint's depth.
- **Lesson:** a lossy mapping round-trip (hex → hue/saturation → hex) must not rewrite what the user just typed.

### 304. Banner Views Follow State One Run-Loop Turn Later

- **What happened (M15a).** After pressing the profile banner's OK (or going back a page), `tab.state.profileMoveNotice` was nil at once, but `driver.findView("aere.profileReloadNotice")` still found the view.
- **Root cause.** `TabPaneView` watches the tab with `ObservationLoop` (`withObservationTracking`), which re-runs on the next turn of the main run loop, not inside the setter.
- **Fix.** The tests assert the state at once and wait (`waitUntil`) for the view to go.
- **Lesson:** for anything bound through `ObservationLoop`, assert the model synchronously and poll for the view.

### 305. A Page Can't Change Profile Without a Reload, and Typed Text Doesn't Survive It

- **What happened (M15a).** Little Arc's "Open in <Space>" for a Space of another profile used to close the tab and open the URL again, with nothing on screen saying why the page reloaded.
- **Finding.** A `WKWebView`'s `configuration` (its `websiteDataStore` included) is copied and fixed when the web view is made, and WebKit has no API to move a page to another data store, so the page must load again. `interactionState` is not tied to a data store: restoring it in a web view of the other profile brings back the back/forward list (`canGoBack` is true, going back loads the earlier page), but the reload starts the form from scratch. The test measured an empty `#name-input` after typing "arc-typed" (`M15A-METRIC little arc cross-profile form value after reload: ''`). The old profile's cookies stay behind (`document.cookie` lacks `arc=1`).
- **Fix.** The promotion captures `interactionState`, opens the item with it (`Workspace.openTab(url:in:…, interactionState:)`) and sets `TabWebState.profileMoveNotice`. The tab then shows the `aere.profileReloadNotice` banner ("Reloaded in <profile>"). It goes on OK, or on a commit of another address (`ProfileMoveNotice.describes`, the fragment ignored).
- **Lesson:** say on screen when something can't be done live; the user otherwise sees a reload and lost text with no reason.

### 306. A Test Pinned the Latest Schema Version

- **What happened (M15a).** Schema v14 (`split_groups.layout`, `grid_fractions`) broke `AddressAutofillSmokeE2ETests`, which asserted `AereStore.schemaVersion == 13`.
- **Fix.** It now asserts `>= 13` (the address table exists from v13 on). New tests assert `>= 14`.
- **Also.** Three migration tests make an old store by opening a current one and undoing every later migration by hand, then setting `user_version`. These were AddressAutofill's v12, AdversarialPasswords' v10 and Notifications' v11. They didn't undo v14, so reopening re-ran it and failed with "duplicate column name: layout" (a store issue, seen only in the full suite). Each now also runs `ALTER TABLE split_groups DROP COLUMN grid_fractions; … DROP COLUMN layout;`.
- **Lesson:** a feature's test should check that its migration ran, not that it is the latest one. A new migration must also be undone in every downgrade test (`grep -rn "PRAGMA user_version =" "Aere BrowserE2ETests"`).

### 307. Every View That Paints Part of a Space's Look Must Fade It

- **Design note (M15a).** The window's look is painted in three places. The root view paints the blend or paper behind everything. The sidebar paints the same blend, phase-matched. With a preset theme the bezel fills its ring with the theme's face, opaque over the root; with a custom colour it draws only the ink edge, and the root's blend shows through. Fading only the root view would snap the frame from a preset face to the new look while the rest faded.
- **How.** `BrowserRootView.showSpaceLook` starts one `SpaceColorTransition`. On each frame the root view, the sidebar and the bezel get the old look and its alpha (`colorFade`). Each paints the old look over the new one in a transparency layer (`SpaceBackdrop.fade`); the bezel clips to its ring and fills the old face or the old blend. The test reads the left bezel pixel: the old green on the first frame, a mix midway, paper at the end.
- **Lesson:** a crossfade must cover every view that paints part of the look, not only the one behind the others.

### 308. A Tab Dragged to Another Window Popped Its Video Out

- **What happened (M15a QA).** With auto picture in picture on, a tab playing a video dragged from window A's sidebar to window B's was recorded as popped out (`AutoPictureInPicture.events` had an `.enter` for it), although B showed it at once. In the app the video would sit in a PiP window over B's page showing the same video, and nothing would ever put it back.
- **Root cause.** Each window has its own `AutoPictureInPicture`. The drop's `Workspace.notify()` made A refresh: the tab left A's displayed set while playing, so A popped it out. B's controller had never popped it out, so showing it in B didn't close it.
- **Fix.** `handleSidebarDrop` calls `source.autoPictureInPicture.forget(id)` before the drop, so A no longer counts the tab as shown and doesn't pop it out.
- **Test.** `AdversarialM15aE2ETests.testDragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab` (no `.enter` in either window; still playing in B).
- **Lesson:** per-window state about a tab must be handed over or dropped when the tab moves to another window.

### 309. Closing a Window Mid-Fade Left the Fade Running

- **What happened (M15a QA).** A window closed during its 0.4 s Space-look crossfade still had `colorTransition.isRunning == true` afterwards.
- **Root cause.** The fade ends when the root view leaves its window (`viewDidMoveToWindow`), but closing a window doesn't take the content view out of it. The timer's closure held the transition weakly and did nothing once it was gone, so a transition freed mid-fade left a 30 Hz timer firing forever.
- **Fix.** `windowWillClose` calls `rootView.colorTransition.finish()`, and the timer invalidates itself when the transition is gone.
- **Test.** `testFadesInterruptedByASwitchOrAClosedWindowLeaveNoTimer` (not running right after `close()`, no frames afterwards; also a fade interrupted by a Space switch hands over to one timer).
- **Lesson:** a repeating timer that holds its owner weakly must invalidate itself when the owner is gone; and a window's close is not a view leaving its window.

### 310. Fractions That Overflow or Underflow Gave Panes a Width of 0

- **What happened (M15a QA).** A `split_groups` row with `fractions = '1e308,1e308'` opened with fractions `[0, 0]`; `[5e-324, 1, 1, 1]` became `[0, ⅓, ⅓, ⅓]`. Both passed the "positive and finite" check before normalising.
- **Root cause.** `normalizeFractions` checked the inputs, then divided by their sum: `1e308 + 1e308` is infinite (every share 0), and `5e-324 / 3` underflows to 0.
- **Fix.** The normalised values must themselves be positive and finite (and the sum finite); otherwise the panes get equal widths.
- **Test.** `testDividersAndFractionsAtTheExtremesInATinyWindow` (NaN, ±∞, 0, negative, overflowing and underflowing fractions) and `testHostileSplitRowsInTheDatabaseFallBack`.
- **Lesson:** validate the result of a normalisation, not just its inputs.

### 311. A Stored Split Could Show One Tab in Two Panes

- **What happened (M15a QA).** A `split_groups.item_ids` value naming the same tab twice (`A,A,B`) survived the launch: `pruneSplitGroups` computed the deduplicated list but only detached ids missing from it, so the duplicate stayed.
- **Fix.** `SplitGroup.init(record:)` keeps the first occurrence of each id (fractions then fall back to equal widths).
- **Test.** `testHostileSplitRowsInTheDatabaseFallBack` (two different tabs in the two panes).

### 312. A Restored Page That Was a Form's Result Sent the Form Again

- **What happened (M15a QA).** A Little Arc page showing the result of a POST form, opened in a Space of another profile, sent the POST again from the new profile (the fixture saw two POSTs). The same restore path is used by every cross-profile move (`rebind`), a relaunch and a woken tab, so an order or payment confirmation page could be submitted again without anyone asking.
- **Root cause.** Restoring `interactionState` loads the current back/forward item; for a POST item WebKit resubmits it (`WKNavigationType.formResubmitted`), and Aere allowed every navigation.
- **Fix.** `WebKitTab` cancels a main-frame `.formResubmitted` navigation while it is restoring a session (`isRestoringSession`) and loads the same address with a plain GET instead (`refusedRestoredFormResubmissions`). The user's own Back or Reload to a POST page still resubmits, as before.
- **Test.** `testLittleArcPromotionsOfOddPagesIntoAnotherProfile` (1 POST, then 1 GET).
- **Limit.** The cancelled POST item stays in the back/forward list behind the GET; going Back to it is a user action and resubmits.
- **Lesson:** a restored history is not a user's request: anything that re-sends data must not happen on its own.

### 313. A Private Tab's Drag Wrote Its URL to the System Drag Pasteboard

- **What happened (M15a QA).** `sidebar.dragPayload` answered with the page URL and title for incognito tabs too. Every drag of a private tab (even a reorder within its own sidebar) put the URL on the drag pasteboard, which is system-wide and keeps its contents after the drag; dropped on a normal window's page, WebKit would load it there.
- **Fix.** Incognito windows give no payload: the drag carries only the item id.
- **Test.** `testDragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab` (nil payload; the normal window refuses the drop; the item stays in incognito).

### 314. A NaN Colour Would Trap in the Hex String

- **What happened (M15a QA).** The eyedropper hook answering `NSColor(srgbRed: .nan, …)` reached `SpaceRGB.hex`, where `UInt32(.nan.rounded())` traps. `min(max(.nan, 0), 1)` is NaN, so the clamp didn't catch it.
- **Fix.** `SpaceRGB.init` reads NaN components as 0.
- **Test.** `testHexFieldAndEyedropperAgainstHostileValues` (also black, white, Display P3 red and green, an extended-range colour: hue and saturation finite, the field a valid hex, 7 : 1 kept at intensities 0, 0.5 and 1 in light and dark).

### 315. The Hex Field's Live Check Took Fullwidth Digits

- **What happened (M15a QA).** Typing `３Ａ７` showed no error, then Return refused it. `Character.isHexDigit` is true for the fullwidth forms, but `UInt32(_:radix:)` only reads ASCII.
- **Fix.** Both the live check and `parseHex` use `isASCIIHexDigit`.
- **Test.** `testHexFieldAndEyedropperAgainstHostileValues` (21 bad values incl. Arabic-Indic and Devanagari digits, a bidi override, NUL, 7–9 digits and a 200,000-character paste: refused, beep counted, nothing changed, each refused in under a second).

### 316. A Window That Lost a Tab to Another Window Jumped to the Top of Today

- **What happened (M15a QA).** Dragging the focused pane of a split from window A to window B left A on the first Today tab, not on the split's other pane (and in general not on the dragged tab's neighbour, as closing it would).
- **Root cause.** `handleSidebarDrop` called `source.releaseSelection(of:)` after `Workspace.drop`. The drop's notification reached A first, and `workspaceDidChange` replaced A's now-invisible selection with the top of Today (waking it, which loads an unloaded tab), so `releaseSelection` found nothing left to do.
- **Fix.** The source releases its selection (and forgets the tab for auto PiP, #308) before the drop.
- **Test.** `testDragsBetweenWindowsWithDialogsVideoSplitsAndTheLastTab` (A stays on the remaining pane; dragging A's last tab leaves A on its start page).

## M15b extensions, Easels and ATC for in-app links (#330–#359)

### 330. WebKit Hides a Tab's Title From Extensions Without Host Access

- **What happened (M15b).** The events test's background logged `tabs.onUpdated` with `{"title":"","status":"complete"}`, and `tab.title` was empty too, although Aere's `title(for:)` returned "Page A". `didChangeTabProperties(.title)` was sent (`sentEvents` showed it), so the event arrived; only the value was blank.
- **Root cause.** WebKit follows Safari: a tab's `url` and `title` are visible to an extension only with host access to that tab's site. The `tabs` permission alone doesn't reveal them (Chrome's rule is different).
- **Fix.** Nothing in the app. The test extension asks for `host_permissions: ["http://127.0.0.1/*"]`.
- **Lesson:** when an extension API returns empty values, check host access before suspecting the tab delegate. Log the whole `changeInfo` (`JSON.stringify`), not just whether one key is truthy.

### 331. The Site Access Card Closed the Popup That Was Waiting for It

- **What happened (M15b).** A popup ran `scripting.executeScript` right away. WebKit asked for site access, and the access card replaced the popup card. Replacing an overlay dismisses the old card, and `ExtensionPopupCard.overlayDidDismiss` calls `action.closePopup()`. The popup page went away, and its script never got the answer.
- **Fix.** `showExtensionSiteAccess` marks the current popup card `keepsPopupOnDismiss`. After an answer it presents the same card again (async, once the access card has left). An outside click (no answer) closes the popup.
- **Lesson:** an in-window card that stands in for another must not tear down what the first one owns. One overlay at a time means "suspend and come back", not "replace".

### 332. A Popup That Asks at Once Is Never on Screen Long Enough to Find

- **What happened (M15b).** `openExtensionPopup` waited for `aere.extensionPopup` and timed out: the popup's script asked for access within milliseconds, so the access card replaced the popup card before the first poll.
- **Fix.** The test presses the toolbar button, waits for the access card, answers it, then waits for the popup card to come back (#331).
- **Lesson:** wait for the state the user ends up in, not for a transient view on the way there.

### 333. The Toolbar "Showed No Icon" Because the Test PNG Was Empty

- **What happened (M15b).** The badge snapshot showed the red "!" pill but no blue icon, and a pixel count at the button found nothing (`iconImage` was non-nil). The image WebKit returned drew fully transparent.
- **Root cause.** The fixture drew its PNG with `NSBitmapImageRep.setColor(_:atX:y:)` into a `.deviceRGB` rep using an sRGB `NSColor`. Every pixel stayed transparent, so the PNG was blank, and so was the icon decoded from it. The first version of the test only checked `iconImage != nil`, which passed.
- **Fix.** Fixture PNGs are drawn with a `CGContext` fill (`NSGraphicsContext(bitmapImageRep:)`). The test now counts the icon's own pixels.
- **Lesson:** "an image is set" is not "the image is drawn". Check pixels, and suspect the fixture first.

### 334. New Tabs Open at the Top of Today: Moving the Newest Tab to 0 Is Not a Move

- **What happened (M15b).** The move test called `workspace.move(second.id, to: .today, index: 0)`, and the order didn't change. Today lists new tabs first, so the newest tab is already at index 0.
- **Fix.** The test moves whichever of the two tabs is lower.
- **Lesson:** read the current order before asserting that a move changed it.

### 335. CRX3: the Extension Id Must Be Bound to a Proof

- **What happened (M15b).** Before M15b, the CRX header was skipped (`stripCRXHeader`), so any zip with a `Cr24` prefix installed. Checking "some signature verifies" alone would still let anyone re-sign another developer's archive under a new key. The id would be different, but a store install asks for a specific id.
- **Rule (as Chromium's crx_verifier).** At least one proof; every proof verifies; one proof is made with the key whose SHA-256 prefix is `signed_header_data.crx_id`. Store installs also compare that id with the one requested (`crxIDMismatch`). RSA keys arrive as SPKI; Security's `SecKeyCreateWithData` wants PKCS#1, so the SPKI wrapper is unwrapped by hand (`rsaPublicKey(fromSPKI:)`).
- **Lesson:** a signature check means nothing until the identity it proves is tied to what the user asked for.

### 336. A Hand-Downgraded Database Still Has the Newer Columns

- **What happened (M15b).** The notification and address migration tests set `PRAGMA user_version` back (11, 12) after dropping only their own tables and columns. Re-running migrations would then run v15's `ALTER TABLE easels ADD COLUMN undo` on a table that already had it ("duplicate column"). The open would fail, and the database would be treated as damaged.
- **Fix.** v15 checks `pragma_table_info('easels')` first.
- **Lesson:** `ADD COLUMN` migrations should be idempotent; tests (and people) do set `user_version` back by hand.

### 337. A Test Pinned the Schema Version to 13

- **What happened (M15b).** `AddressAutofillSmokeE2ETests.testValueRulesMatchingAndSchema` asserted `AereStore.schemaVersion == 13`, which fails as soon as any later feature adds a migration.
- **Fix.** `>= 13`, like the notification test.
- **Lesson:** assert "at least the version that brought my table", never the current maximum.

### 338. Moving Easel Pictures Must Never Fail the Store's Open

- **Risk (M15b).** `AereStore.openOnQueue` treats any error as an unusable database: `openRecovering` moves the file aside as damaged. A picture that can't be written (full disk, read-only folder) must not cost the user their whole database.
- **Fix.** `moveEaselImagesToFiles` runs inside its own `do/catch`, which only logs. A picture that can't be written stays inline, and the next open tries again.
- **Lesson:** anything optional that runs during open must be fenced off from the open's failure path.

### 339. Finding Old Documents by `"image"` Without Matching `"imageFile"`

- **Detail (M15b).** The migration selects rows with `instr(document, '"image"')`. The pattern includes the closing quote, so migrated documents, whose key is `"imageFile"`, don't match, and the scan costs nothing at later opens. `instr` on a BLOB and a text pattern compares them as text, which is fine for UTF-8 JSON.

### 340. A Mouse Has Pressure Too

- **What happened (M15b).** A mouse reports `pressure` 1.0 on mouse-down and drag and 0 on mouse-up. Storing it would make every mouse stroke a "pressure" stroke (drawn at 4 pt, and thinner at its last point).
- **Fix.** The mouse-up point keeps the previous pressure. Pressures that vary by less than 0.02 are dropped (`pressures == nil`), and such strokes are drawn exactly as before.
- **Lesson:** store a new dimension only when it carries information; the old rendering stays the default.

### 341. Synthetic `.pressure` Events Can't Be Made

- **Detail (M15b).** `NSEvent` has no public constructor for `.pressure` events, so Force Touch's `pressureChange(with:)` path can't be driven from tests. The tests send mouse events with a `pressure:` value (`NSEvent.mouseEvent(…pressure:)`), which is what a tablet pen produces. The Force Touch path is untested.

### 342. WebKit Enumerates Existing Tabs When an Extension Loads

- **Detail (M15b).** When a context loads, WebKit reads `openWindows` and `tabs(for:)` itself. Announcing those tabs with `didOpenTab` afterwards would send `tabs.onCreated` for tabs the extension already knows. `adoptExistingTabs(of:)` records them without events, after both normal and private loads.

### 343. Store-Installed CRX Files Need Their Own Download Rules

- **Decision (M15b).** `ExtensionStoreDownload` uses an ephemeral session (no cookies, credentials or cache), accepts only HTTP 200 and at most 64 MB, and follows a redirect only to https (or loopback http for tests; since #346 only when the original request was loopback http). The default `URLSession` behaviour would follow any redirect, including to http, before the signature check ever runs. The signature still decides; the transport rules keep the request private.

### 344. The Site Access Card Had No Press Guard, No Queue and No Brakes (QA)

- **What happened (M15b QA).** `AdversarialM15bE2ETests` found four problems with `showExtensionSiteAccess`:
  - **No press guard.** It took a press the moment it appeared, so a card that popped up under the pointer could be answered by a click meant for the page. The other page-triggered questions have this guard (#155, #186).
  - **No queue.** Each new prompt replaced the card on screen. Replacing an overlay dismisses it, so the earlier question was silently refused. Ten prompts in a row meant ten cards flashing by and nine refusals.
  - **No cooldown.** An extension that retried in a loop after being waved away put the card straight back.
  - **Unsafe names.** The extension's name went into the title as is: bidi overrides (`U+202E`) and newlines could make "Evil" read as another site.
- **Fix.**
  - `ExtensionSiteAccessCard.answerDelay` (0.5 s): button presses before then are ignored (`ignoredEarlyPresses`); Esc or an outside click still refuse.
  - `BrowserWindowController` keeps one `SiteAccessRequest` on screen and at most 8 waiting (`maxQueuedSiteAccess`). An identical question (same name, sites and window kind) joins the one already asked. Past 8 the answer is nil (`overflowedSiteAccess`). A request whose tab closed meanwhile is refused without a card. Waving a card away refuses everything waiting.
  - `ExtensionManager` refuses, without a card, a site whose card was waved away within `siteAccessCooldown` (30 s).
  - `displayName(_:)` keeps one line, no control or bidi characters, at most 60 characters, and "Extension" if nothing is left.
- **Lesson:** every question a page or extension can trigger needs the same four things: a press guard, one-at-a-time, a brake on repeats, and sanitized text.

### 345. Private Windows Saved Their Site Answers to the Profile (QA)

- **What happened (M15b QA).** An extension allowed in private windows asked for a site visited there. "Always Allow" (and "Don't Allow") wrote `http://<host>/*` into the profile's extension record in SQLite. The same applied to `promptForPermissionMatchPatterns` from the private controller. Private browsing left a list of hosts on disk.
- **Fix.** `controller === privateController` answers are handed to WebKit and kept in memory only. Neither delegate calls `setPermissions` for them. The card says "Answers here last until your private windows close."
- **Lesson:** every place that persists an answer needs an "is this private?" check. The private controller reuses the same delegate methods, so nothing marks the path as different.

### 346. The Store Download Allowed a Loopback Redirect From the Real Store (QA)

- **What happened (M15b QA).** `ExtensionStoreDownload` followed a redirect to `http://127.0.0.1/…` from any original URL. The exception was meant for tests, but it would let a store response bounce the download to a local service. It also had no cap while streaming: only `expectedContentLength` was checked, so a body without `Content-Length` could grow past 64 MB.
- **Fix.**
  - `CRXVerifier.isAllowedRedirect(to:from:)`: always https; loopback http only when the original request was loopback http.
  - The cap is checked on `expectedContentLength` and on every received chunk (`maxBytes`, overridable in tests, like `requestTimeout`).
  - The fixture server gained `HTTPResponse(omitsContentLength:)` to test the streamed case.
- **Lesson:** a test exception in a network rule must be keyed to where the request started, not just to where it goes.

### 347. Toolbar Text From Extensions, Huge Icons and a Toolbar That Didn't Wrap (QA)

- **What happened (M15b QA).**
  - **Unsanitized text.** `action.setBadgeText` / `setTitle` text went to the button unchanged: newlines, bidi overrides, 10,000 characters.
  - **Huge icons.** A 2048 px icon was handed to the button at 2048 × 2048 and scaled on every redraw. The toolbar redraws on every tab event.
  - **One row.** The toolbar was a single row: with 14+ extensions, the buttons past the sidebar's edge couldn't be reached.
  - **A crash.** The first wrapping version crashed opening a second window. `preferredHeight` passed `.greatestFiniteMagnitude` before the first layout, and `Int(width / 32)` trapped ("Double value cannot be converted to Int because the result would be greater than Int.max").
- **Fix.**
  - Badge (≤ 32) and label (≤ 200) go through `PageText.singleLine`.
  - `ExtensionManager.toolbarSized(_:_:)` draws anything over 64 pt once into a 36 × 36 px bitmap.
  - `ExtensionsToolbarView` wraps into rows (`columns(forWidth:)`, `height(forWidth:)`). `columns` returns 1 for a width that isn't finite or positive and clamps before converting to `Int`.
- **Lesson:** `Int(someCGFloat)` traps on huge values and on infinity. Any "no width yet" sentinel has to be handled before that conversion.

### 348. "Content Rule List compiling failed: Opening temporary file failed" Was a Compile After Teardown

- **What happened (M15b QA).** About four of these lines were logged per relaunch in the E2E logs. `WebContentServices.rebuildBlocking` prepares rule JSON off the main actor and then compiles into `WKContentRuleListStore(url: <storage root>/ContentRules)`. When a session was torn down mid-rebuild, the `/tmp/aere-uitest-<uuid>/` storage root was already deleted by the time the compile ran, and WebKit couldn't create its temporary file there.
- **Fix.**
  - `ContentBlocker.shutDown()` (called first in `WebContentServices.shutDown()`) sets `isShutDown`.
  - `list(source:hash:)` and `filterShard` throw `CancellationError` once it is set.
  - The rebuild loop checks `isShutDown` after its detached prepare.
  - The AdversarialM15b runs now log 0 of these lines. The full suite logs 14 over 402 tests: 4 from `testReadOnlyFolderStillLaunches` (read-only storage, expected), and single lines in 9 other tests, most likely compiles already inside WebKit when teardown began (they can't be cancelled from outside).
- **Lesson:** async work that writes under a folder must check that its owner is still alive after every suspension point, not only when it starts.

### 349. A Second Window's Easel Canvas Dropped the First Window's Clip and Its Picture (QA)

- **What happened (M15b QA).** The same Easel open in two windows: window A clipped a picture, then window B drew a stroke. B's canvas still held the old document, so its save dropped A's clip. `pruneEaselImages` then deleted the picture file the clip pointed to.
- **Fix.** The `WorkspaceObserver` protocol has `workspace(_:easelDidChange:)` (default empty). `Workspace.updateEasel` calls it on every window after saving, before pruning. `BrowserWindowController` passes it to its open canvas. `EaselCanvasView.adopt(document:undo:)` replaces the document and undo when they differ, and drops a selection that no longer exists.
- **Lesson:** every view that holds a copy of shared state must hear about changes before anything acts on the "latest" copy, and a prune or garbage collection makes a stale copy destructive.

### 350. One Script Run Asked About the Same Site Up to Four Times (QA)

- **What happened (M15b QA).** A popup ran `scripting.executeScript` on four tabs (two on 127.0.0.1, one on localhost, one on [::1]). WebKit first asked for all three sites at once, then again tab by tab, each request held until the one before was answered. After "Always Allow on these sites" the user still saw three more cards, and a "Don't Allow" for 127.0.0.1 was asked again for the second 127.0.0.1 tab.
- **Fix.**
  - `ExtensionManager` keeps answers per extension, window kind (private or not) and site pattern: Allow Once until it expires, Always / Don't Allow for `siteAccessCooldown` (after that the record's patterns decide).
  - A request whose sites all have a fresh answer is answered without a card. Otherwise the card asks only about the sites still open, and the answer is combined with the fresh ones (earliest expiry).
- **Lesson:** WebKit's permission prompts are not one per user action. Remember answers at the granularity the user gave them (per site), not per request.

### 351. Closing a Second Window Told Extensions Its Tabs Were Closed (QA)

- **What happened (M15b QA).** Two windows on the same Space, one pinned tab. Closing the second window sent `tabs.onRemoved` for each tab it listed, and the extension dropped tabs that were still open in the first window.
- **Root cause.** WebKit's `didCloseWindow` fires `tabs.onRemoved` (`isWindowClosing: true`) for every tab the window's `tabs(for:)` returns. In Aere, tabs belong to the Workspace, not to a window, and a closing window never closes a tab.
- **Fix.** `browserWindowWillClose` sets `BrowserWindowController.extensionWindowIsClosing` before `didCloseWindow`. From then on the window reports no tabs and no active tab.
- **Lesson:** when WebKit derives events from what a delegate reports, report the model's truth (tabs live on), not the view's.

### 352. A Popup Shown After Its Own Site Question Waved the Question Away (QA)

- **What happened (M15b QA).** WebKit loads an action's popup page and runs its script before it calls `presentActionPopup`. A popup that asked for site access straight away therefore had its question on screen first. Then `showExtensionPopup` replaced the question card, which counted as "waved away": refused, and the sites put on the #344 cooldown. Whether it happened depended on timing; the earlier popup tests (#331, #332) had the opposite order.
- **Fix.** While a site question is on screen, `showExtensionPopup` keeps the new popup card behind it (`popupBehindSiteAccess`, `keepsPopupOnDismiss`). After an answer, the popup is presented as in #331; waving the question away closes it. `siteAccessLog` records ask / answer / "popup waits" for tests.
- **Lesson:** don't assume an order between two delegate callbacks WebKit makes for one user action. Handle both orders.

## M15 follow-ups (#360–#369)

### 360. The ATC Popup Test Clicked a Page That Was No Longer in the Window

- **What happened (after merging M15a, M15b and M17 pass 2).** `AdversarialM15bE2ETests.testInAppRoutingIgnoresNonWebLinksScriptPopupsLookalikesHomeRulesAndDeletedSpaces` failed every full-suite run at "The script popup opens next to its page, in the same Space". It passed on the M15b branch, and on `main` when run alone or with only its own class.
- **Root cause (a test race, not an app bug).**
  - Diagnostics showed WebKit had asked for 3 new windows, none was blocked, `window.__popup` was `undefined` (the sign-in button's `onclick` never ran) and the page's web view wasn't in a window.
  - The test clicked five `target=_blank` links and selected the page again straight after each click. WebKit calls `createWebViewWith` asynchronously; when it arrived after the test's re-selection, the new tab was selected (as it should be: a clicked `target=_blank` link opens in front, like Safari) and the page left the window.
  - `clickElement` then "clicked" the sign-in button of a web view with no window. `TestDriver.clickDirectly` returns without sending anything when `view.window` is nil, and `clickElement` still returned true.
  - The timing depends on what ran before in the same host (web process reuse after earlier classes), which is why only the full suite hit it.
- **Fix.**
  - The test waits until no more windows are requested, selects the page and waits until it is back in the window before each click, and waits out the popup rate limit (4 per 2 s) before the sign-in click.
  - `clickElement` (`Harness/RealInputSupport.swift`) returns false for a web view that isn't in a window, so a dropped click fails where it happens.
  - `WebKitTab.popupRequestCount` counts `createWebViewWith` calls, and the assertion message reports it with `blockedPopupCount`.
- **Lesson:** a test helper that can silently do nothing must say so. After an action that opens something asynchronously, wait for it to arrive before re-selecting and acting again.

### 361. Little Arc From an Incognito Window Wasn't Private

- **What happened (M15a QA, left open).** ⌥⌘N in an incognito window, or a link from another app while an incognito window was in front, opened Little Arc on the normal workspace: the default profile's persistent data store and extension controller, and "Open in" went to a normal Space.
- **Root cause.** `AereAppController.openLittleArc` always used the app's persistent `workspace`; the incognito window only dropped its `spaceID`.
- **Fix.**
  - `openLittleArc(url:spaceID:privateWorkspace:)`. `BrowserWindowController` passes its own workspace for `.newLittleArc` when it is incognito, and `handleExternalURLs` passes `currentBrowser.workspace` when the front browser (key, else main, else the last active) is incognito and the route is Little Arc. ATC rules that send a link to a Space still do so.
  - The tab is made from the incognito workspace's profile, so `WebKitTabEngine.dataStore(for:)` returns that window's cached `.nonPersistent()` store (same cookies) and `ExtensionManager.controller(for:)` the private controller.
  - `LittleArcWindowController.isPrivate`. The Space menu lists only the incognito Space, and `promote()` opens only into that incognito window, never `openBrowserWindow()`. The panel's title is "Little Arc (Private)", accessibility value "private".
  - When the last window of an incognito workspace closes, its Little Arc windows close first (before `workspace.shutdown()`).
  - Nothing new was needed against recording: a Little Arc's host records no history, favicons skip incognito profiles, and an incognito workspace has no store.
- **Lesson:** "which workspace is this for?" has to be passed down from the window that asked, not taken from the app's default.

### 362. A Damaged Easel Was Overwritten by Its Next Edit

- **What happened (M15b QA, left open).** `easels.document` bytes that don't decode opened as an empty Easel. The next edit saved the empty-plus-edit document over them, and the prune after it deleted the pictures the damaged document named. Renaming the Easel also saved the empty document over them.
- **Fix (no schema change).**
  - `AereStore.readEasels` keeps undecodable, non-empty bytes in `EaselRecord.damagedDocument`.
  - `Workspace.updateEasel`, at the first change, writes those bytes to `damaged-<ms>.json` in the Easel's picture folder (`EaselImageStore.folder`) synchronously, before the store queue writes the row. Only then does it save and clear the flag. If the copy can't be written, nothing is saved (the change stays on the canvas) and the notice says so.
  - `renameEasel` of a damaged Easel updates only the title (`AereStore.renameEasel`).
  - `EaselImageStore.prune` keeps every `<uuid>.png` name that a `damaged-*.json` in the folder mentions. Damaged copies aren't picture names, so they are never pruned; they go with the Easel's folder when the Easel is deleted.
  - The canvas shows `aere.easelDamagedNotice` (a `ScribbleBanner` under the tool row): before the first change it says the Easel couldn't be read and that the damaged copy is kept; after it, which file holds the copy. A later launch reads the new document normally and shows no notice.
- **Lesson:** a decode failure is data to keep, not a default to fall back to. Every write path (edit, rename, prune) must know about it.

### 363. ATC Routed `rel="opener"` Links Away From Their Opener

- **What happened (M15b QA, left open).** With in-app routing on, a `target=_blank rel="opener"` link went to the rule's Space as a new, unrelated tab, so the page lost `window.opener`.
- **Fix.** `WebKitTab.opensWithOpener(_:)` reads WebKit's private `WKNavigationAction._hasOpener` (guarded with `responds(to:)`, called through its IMP). In `createWebViewWith`, a link whose new page keeps its opener isn't routed; it opens next to its page like a script popup. The test confirms what WebKit reports: true for `rel="opener"`, false for a plain `target=_blank` link (noopener by default). If WebKit stops answering, links are routed as before.
- **Lesson:** check a private property's meaning in a test before relying on it. `lastPopupKeptOpener` records what WebKit said, so the test fails loudly if the meaning changes.

### 364. Reload Sent a Form Again Without Asking

- **What happened (M15a QA, left open after #312).** Reload of a page that was a form's (POST) result sent the form again. WKWebView asks its navigation delegate with `navigationType == .formResubmitted` and does what the delegate says; Aere allowed it.
- **What WebKit does (measured).** Reload: a `.formResubmitted` main-frame action; allowing it re-POSTs. Back onto a POST result (`Cache-Control: no-store`) from another page: shown without any request (no `.formResubmitted`). A page script's `location.reload()` on a POST result: WebKit loads the address with GET (no resubmission, nothing to ask).
- **Fix.** Every main-frame `.formResubmitted` action (other than a session restore, #312) shows a `TabPrompt(kind: .formResubmission)`: "Resend the form?" (`aere.formResubmitPrompt`, Resend / Cancel) with guarded answers, like the notification prompt: no Return/Esc default, no focus, presses in the first 0.5 s ignored. The policy decision waits for the answer. A new address (`load`), a commit, another prompt or closing the tab answers Cancel. `formResubmitPromptCount` / `formResubmissionsAllowed` count them for tests.
- **Lesson:** WKWebView leaves "are you sure?" decisions to the app. Look for the navigation types the app never handled, not just the ones it did.


## Split View: drop on a pane's middle replaces it (#370–#379)

### 370. Select Before the Workspace Notifies, When the Selection Leaves the Split

- **What could happen.** A tab dropped on the middle of a Split View pane takes that pane's place (`Workspace.replaceInSplit`). Doing it as the edge drops do (mutate the workspace, then `selectTab`) runs one `workspaceDidChange` → `refreshSelection` with the old selection in between. When the replaced pane was the focused one, the old selection is no longer in any split: for that one refresh the window shows the replaced tab full-card, and the other panes leave the window. Auto picture in picture (#232) pops a playing video out when its tab leaves the displayed set, so another pane's video would pop out and back in; the find bar and extensions would retarget twice.
- **Fix.** `BrowserWindowController.replaceSplitPane` (through `WindowTabs.replaceInSplit`) sets `selectedItemID` to the dropped tab before calling the workspace (restored if it throws), so the notification already shows the final panes; `selectTab` afterwards only saves the selection and focuses. The replaced tab gets `noteActivity` so its hibernation / archive clocks start when it leaves the screen.
- **Lesson:** a window's selection and the workspace's split groups are read together by every refresh. When a change moves the selection out of the group it is changing, update the selection first; adding a pane never had the problem because the anchor stays in the group.

## Page fit (#380–#389)

**#380 A page laid out for the wrong width after the sidebar animation.** Frames set on layer-backed subviews inside
`NSAnimationContext` with `allowsImplicitAnimation = true` (the animated sidebar collapse calls `layoutSubtreeIfNeeded`
there) don't read back as set: `clipView.frame = …; pane.frame = clipView.bounds` used the old bounds, so the WKWebView
(and Easel canvas) kept the previous layout's size. Fix: `WebViewHostContainerView.layoutCard()` sets all inner frames in a
no-implicit-animation group, also from `setFrameSize`. Lesson: a test that skips the animation proves nothing; compare
the web view's window-space rect with the card's, and the page's `innerWidth`, after the real animated call
(`PageFitSmokeE2ETests`).



## UI fixes: collapsed sidebar and resizable width (#390–#399)

### 390. A Press on the Window Background Was Dropped While the App Was in the Background

- **What happened.** The edge drag of the collapsed layout did nothing under the test host (and would not have in the real app with Aere inactive): `NSWindow` swallows the first press that activates an inactive app unless the hit view says `acceptsFirstMouse(for:)` is true. Buttons say it; the root view's background didn't.
- **Fix.** `BrowserRootView.acceptsFirstMouse` returns true, as a title bar does.
- **Lesson:** a drag area needs `acceptsFirstMouse`, or the first press only activates the app. The test host is always "inactive", so a test that sends a press to a plain view finds this at once.

### 391. `performDrag(with:)` Can't Be Driven by a Test

- **What happens.** `NSWindow.performDrag(with:)` runs a tracking loop until the button is released. Called from a synthesized `leftMouseDown` it never returns.
- **Fix.** The real app calls it (macOS tiling and snapping come with it); under the XCTest host the root view tracks the drag from the events' window coordinates (`WindowEdgeDrag.swift`). The double-click action goes through a hook (`edgeDrag.perform`) so a test records "minimize" instead of minimizing the test window.
- **Lesson:** a system call that owns the event loop needs a host-only twin. State in the doc which one the suite covers (here, not `performDrag`).

### 392. `UserDefaults(suiteName:)` Still Reads the Owner's Global Domain

- **What happened.** A test of `AppleActionOnDoubleClick` with a private suite got "Maximize" back: a suite falls through to `NSGlobalDomain`, where the owner's real setting lives.
- **Fix.** The setting's meaning is a pure function (`TitleBarDoubleClickAction.resolve(action:legacyMinimize:)`) the test feeds values; `current()` only reads them.
- **Lesson:** a test of "key absent" can't use a suite for a key macOS also sets globally.

### 393. A Resize Drag That Hides Its Own Sidebar

- **Rule copied from Zen.** Dragging the handle below 60 pt folds the sidebar away, and going back past 60 in the same drag brings it back.
- **What it needs.** The handle belongs to the sidebar it hides, so `applyChromeVisibility` keeps it visible while `isDragging`, the next mouse-dragged events still reach it (the window sends them to the view that took the press), and `sidebarResizeEnded` hides it only on release. The width is put back to the start width at the fold (Zen does the same), so a drag that ends folded saves nothing new.
- **Lesson:** a gesture that removes its own view must keep that view alive until the mouse-up.

### 394. The Narrowest Sidebar Is Set by the Header

- **What happened.** Traffic lights (58 pt) + toggle + back / forward / reload (3 × 28 + gaps) need 186 pt of header, so with the 24 pt side insets the old layout couldn't go below ~210 pt without overlapping. Zen's minimum is 169 pt.
- **Fix.** `ChromeHeaderView.layout` tightens below 200 pt (24 pt buttons, no gap, 6 pt after the lights) so the minimum is 196 pt; the Space dots' smallest size went from 18 to 10 pt so six Spaces still fit.
- **Lesson:** when a width becomes user-controlled, test the contents at both ends with the maximum realistic content (here six Spaces), not only the default.

### 395. Even Insets Around a Card Whose Container Includes Its Shadow

- **What happened.** `WebViewHostContainerView` is `shadowOffset` bigger than its card at the right and bottom. Insetting the container evenly (as compact mode did) leaves the card 4 pt closer to the left and top, so the "even" edge wasn't.
- **Fix.** The floating layout insets the *card* evenly (`outerEdge` = bezel + 4) and makes the container `shadowOffset` bigger, so the shadow ends at the bezel. Tests measure `container.cardRect`, never `container.frame`, for "even".
- **Lesson:** measure insets on the visible card, and update tests that compared the container's frame (three did).

### 396. A Mode That Duplicates Another Mode's Layout Is a Migration, Not a Deletion

- **What happened.** After collapsing was made to float like compact mode, the two were the same layout with different switches. Removing compact mode outright would have silently changed the layout for anyone who had it on.
- **Fix.** The old key is read once at launch into `AereSettings.legacyCompactModeWasOn` and removed; windows open collapsed that launch. The floating-sidebar controller was kept and renamed.
- **Lesson:** when a setting goes away, say what a stored "on" turns into, remove the key so it can't come back, and test that path.

### 397. The Outer Edge Must Cover the Card's Shadow Strip

- **What happened.** With the Zen 8 pt gap, the container (card + 4 pt shadow) reached into the gap, so a press on the shadow strip hit the container, not the root, and didn't drag the window; the 10 pt reveal strip also overlapped the 8 pt card in an adversarial test.
- **Fix.** `outerEdge = 8`, `edgeWidth = outerEdge`, and `BrowserRootView.hitTest` returns the root for the shadow strip while floating.
- **Lesson:** the drag/reveal area must be at least as wide as the visible gap, measured against the card, not its container.

### 398. Reset Needs Both a Gesture and a Command, and a Disabled State

- **What happened.** Double click on the handle was the only way back to the default width; it is invisible and the handle is hidden while collapsed.
- **Fix.** View ▸ Reset Sidebar Width and the Command Bar command call `setSidebarWidth(default)`; the menu item is disabled at the default via `LayoutMenuModel.sidebarWidthIsDefault`. The test host never enables menu items, so the test asserts the model.
- **Lesson:** hidden gestures need a menu twin; test menu state through the model the menu reads.

### 399. A Minimum Width Must Yield When the Window Can't Hold It

- **What happened.** `SidebarWidth.clamp` kept the 196 pt minimum even when the window left less than 300 pt for the page, so in a tiny window the page card was squeezed and `SplitContainerView` dividers and fractions broke (`testDividersAndFractionsAtTheExtremesInATinyWindow`).
- **Fix.** The upper bound wins: the sidebar gives way down to 0 (`min(max(width, min(minimum, upper)), upper)`). The saved width is untouched.
- **Lesson:** when two minimums conflict, decide which one yields; a layout floor is not a guarantee.

## UI fixes: Easels in the sidebar (#400–#409)

### 400. Closing a Today Easel Must Not Delete It; Archiving Needs the Document to Outlive the Sidebar Row

- **What would have happened.** `Workspace.closeItem` removes a Today item (`remove([item])`) and a pinned Easel went through `deleteEasel`, which deletes the `easels` row and the picture folder. Giving Easels the × a tab has, and letting new Easels start in Today, meant a single click on the × could have destroyed a drawing.
- **Fix.** A Today Easel is archived instead. `archive` deletes only the `sidebar_items` row and writes an `archived_tabs` row with `kind = 'easel'` (schema v16); the `easels` row and `EaselImages/<profile>/<easel>/` stay. `restoreArchived` reads the record back with `AereStore.storedEasel` (an archived Easel isn't loaded with the sidebar: `Workspace.init` only keeps easels whose item exists), puts the row at the top of Today with the same id (so pictures and undo history still match) and saves the record under the new Space. deleting it there for good (`deleteArchivedItems`) and the archive's own expiry are the only things that delete an archived Easel's document (SQL in the same transaction) and pictures (the workspace, from the archived list it read first). A restore into another profile is refused and re-archived, because pictures are filed per profile.
- **Lesson:** "close" and "delete" must be different code paths for anything whose content isn't recoverable from a URL. A tab can be closed because its URL is its content; an Easel can't.

### 401. A Pinned Easel's × Is Unload, Which Is Nothing but Deselect and Free the Canvas

- **What was wrong.** `closeItem(.pinned, .easel)` called `deleteEasel`, so the only way to "close" a pinned Easel (the context menu's Delete) destroyed it, and `closeTab` ignored Easels (`guard item.kind == .tab`), so ⌘W did nothing on an Easel.
- **Fix.** `closeTab(id:)` takes Easels: it moves the selection to the neighbour as for a tab, frees this window's `EaselCanvasView`, and `closeItem` leaves a pinned Easel's row, record and pictures alone (it only notifies). The saved document is read again when the row is selected next. ⌘W, the × and middle click all end in `closeTab`.
- **Lesson:** when a new item kind joins a list, check every `guard kind == .tab` on the shortcut path: ⌘W silently doing nothing is a bug nobody reports.

### 402. Today Rows Were Tabs Only; the Row List, Drag Targets and Selection Scroll Assumed It

- **What was wrong.** `SidebarContent.today` was `[BrowserTabHandle]`, the drop indicator filtered `rows` by `superview === todaySection` and read `row.tab.id`, and `rows` itself (all `TabRowView`s) drove "scroll the selected row into view".
- **Fix.** `today` is `[PinnedRow]` (tab or Easel; folders skipped) and the sidebar keeps `todayRows: [NSView]` beside `pinnedRows`. Drop targets read a row's id through `SidebarDraggable.dragItemID`. `Workspace.move`/`resolveDrop` allow an Easel in Today (never Favorites, never another Space); `pin`/`unpin` take Easels. The Command Bar still lists tabs only (Today Easels are filtered, as pinned ones always were).
- **Lesson:** a view list typed to one row class hides every place that assumed it; adding a row kind is a search for `rows`, `.tab` and `superview ===`.

### 403. Easel Rows Reuse by Item Id Across Sections

- **What was wrong.** `apply` reused `EaselRowView`s by id from `pinnedRows` only. An Easel that moved Today → Pinned (or back) would have been rebuilt, and the old view left in the other section's container.
- **Fix.** Existing Easel rows are collected from both `pinnedRows` and `todayRows`, and the clean-up of unused views walks both lists; `configure(…, isPinned:)` re-labels a reused row.
- **Lesson:** when a row can live in two containers, its reuse map and its removal pass must cover both.

### 404. Schema v16 and the Settings Switch

- v16 adds `archived_tabs.kind TEXT NOT NULL DEFAULT 'tab'` (skipped if the column is there, like v15). Older rows read as tabs.
- `aere.sidebar.showEaselButton` (`AereSettings.showsEaselButton`, default on) is applied by `applyLayoutSettings` to every window (`SidebarView.showsEaselButton`); off hides `aere.newEaselButton` and the Today header takes the freed room. New Easel stays in the Command Bar and the menus. The Settings page grew by one row (`AereSettingsPaneView.height` + 36).

## Scribble box outlines (#410–#419)

### 410. A Hand-Drawn Outline That Drifts Outward Gets Clipped by Its Own View

- **Symptom.** The selected sidebar row, the Command Bar card, the page card and other boxes had no left edge (only a stub above the top-left corner), and all looked alike.
- **Cause.** `roughRoundedRect(outline: true)` began just before the top-left corner and, to imitate a pen that never lands on its start, pushed the line outward by 3+ pt over its last 120 pt (the left edge) and through the overlap. Views draw the rect inset 1 pt inside their bounds, so the drifted left edge fell outside the view and was clipped. The same start point on every box made the stub a repeated tell.
- **Fix.** The drift is now a short tail of at most ~0.8 pt on the overlap only, the wobble is biased inward with outward capped, and start, direction, overlap, corner radii, side bows and an optional second pass come from the seed (`ScribblePen.variant`). Tests rasterise 72 boxes and require ink on all four sides.
- **Lesson:** a drawing that is allowed to wander must be bounded by what its container clips. Test "closed" on pixels inside the view's bounds, not on the path; and when every instance shares one quirk (same start), it reads as a bug, so derive the quirks from the seed.

### 411. `NSGraphicsContext(bitmapImageRep:)` Already Scales by `rep.size`

- With `rep.size` set to points on a 2x bitmap, the context's CTM already maps points to pixels; scaling by 2 again draws at 4x and a test measuring "sides" reads the wrong pixels. Set `size` and do not scale.

## UI fixes: Space colour and the start page (#420–#429)

### 420. A SwiftUI Page Inside the Page Card Inherits the Hidden Title Bar's Safe Area

- **Symptom.** The start page's paper stopped short of the card: a pale band about 18 pt tall at the top (and, in the owner's window, a strip at the bottom).
- **Cause.** The window is `.fullSizeContentView` with a hidden title bar, so an `NSHostingView` placed in it reports a top safe-area inset and SwiftUI lays the `ZStack`'s paper inside it; the card's own face shows in the gap.
- **Fix.** `startPage.safeAreaRegions = []`. Test: paper sampled 10, 14 and 18 pt inside the card's top and bottom edges equals the middle (fails without the line).
- **Lesson:** every `NSHostingView` that fills a card the app draws itself needs `safeAreaRegions = []`; sample the pixels next to the edges, not the middle.

### 421. A Colour-Switch Test That Compares Against Itself Proves Little, and `cacheDisplay` Hides Stale Backing Stores

- A test that switches Spaces and reads the window with `cacheDisplay` redraws every view from scratch, so it can never see a view whose layer contents were not invalidated. `CALayer.render(in:)` after the window's own display cycles (wait a run-loop turn; check `layer.contents != nil` and `needsDisplay() == false`) reads what the layers hold. Compare the settled window with the same Space shown instantly, and also assert the two Spaces differ at the edge points, so equal-but-wrong cannot pass.
- The report "the outer edge is one switch behind the sidebar" could not be reproduced this way in the test host with the real 0.4 s fade (see docs/features/ui-fixes-space-colour.md). Not claimed as fixed.

### 422. The Space Bezel Never Repainted: `needsDisplay` Reads Back False on a View That Draws Nothing

- **Symptom (owner, 2026-12-04, then again after the first round "was the wallpaper").** The 8 pt ring around the window showed the *other* Space: the custom purple blend around a paper Space, the paper face around the purple Space. The owner proved it wasn't the wallpaper when macOS turned dark and the ring didn't follow it. Pixel check of the owner's screenshots: ring `#FEFDF9` (= `SpaceTheme.paper.face` `#FFFDF8`) around the purple Space, ring `#C3C5F0` (the blend) around the paper Space; everything inside the ring was right.
- **Cause.** Since M17 pass 2 the bezel draws its ring in `EdgeStripsView` strips and draws nothing itself. Every look change set `bezel.needsDisplay = true`, and an `override var needsDisplay { didSet { if needsDisplay { strips?.redraw() } } }` forwarded it. AppKit reads `needsDisplay` back as **false** on a layer-backed view that doesn't override `draw(_:)` (checked with a standalone window: getter false, child drawn once, never again), so the strips were never told. The ring repainted only when its strips redrew for their own reasons (a window resize, an effective-appearance change), so it showed whichever Space was current at the last resize. A custom colour in "auto" mode doesn't change the bezel's appearance, so nothing else ever repainted it.
- **Why the suite missed it.** The switch tests compared each switch against a reference taken in the same window (equally stale), and in the test host (windows ordered back behind others) the strip layers still came out fresh when read with `CALayer.render(in:)`; even with the old code the pixel checks passed. Only a count of redraw requests catches it there.
- **Fix.** `SpaceBezelView.repaint()` calls `strips.redraw()` directly from every look change (theme, colour, fade frames, swipe preview, thickness, appearance). `EdgeStripsView.redrawRequests` counts requests for tests. Test: `SpaceColorSwitchSmokeE2ETests.testBezelRingRepaintsOnEverySpaceSwitchAndAppearanceChange` (paper / auto-mode custom / green Spaces, instant and faded switches, Light and Dark, plus a Light ↔ Dark change) asserts a redraw request per switch and the ring's colour per Space; it fails on the old code.
- **Lesson:** never gate work on reading `needsDisplay` back; when a view delegates its drawing to subviews, invalidate those subviews explicitly. And when the owner's screenshot disagrees with a passing test, measure the screenshot's pixels before calling it something outside the app.

## Real-site rendering (#430–#439)

### 430. `layout()` Read Back `sidebar.frame` Inside the Collapse Animation (#380 Again)

- **Symptom.** Found by `RealSiteRenderingE2ETests`: after `setSidebarCollapsed(true, animated: true)` then `false`, `aere.sidebarResizeHandle` sat at x = -8 (the collapsed position) and a drag from the sidebar's edge did nothing. The find bar, zoom indicator and page notice were placed from the previous layout's card.
- **Cause.** `BrowserRootView.layout()` set `sidebar.frame` / `container.frame` and then read `sidebar.frame.maxX` / `container.convert(cardRect)` back to place the handle and page tools. Inside an `NSAnimationContext` with `allowsImplicitAnimation` the read returns the stale frame (lesson #380), and no later layout pass corrects it.
- **Fix.** `layout()` computes `sidebarFrame` and `containerFrame` as locals, assigns them once, and derives the handle, find bar, zoom indicator and notice from the locals (both views are flipped, so the card is the container's top-left minus the shadow).
- **Test.** `RealSiteRegressionsE2ETests.testResizeHandleAndPageToolsFollowTheLayoutAfterAnAnimatedCollapseAndExpand` (fails before: 260 vs -8).
- **Lesson:** in any code that can run inside an animation group, never read a frame you just set; and put real-site pages through the same layout changes the fixtures get, because real pages (and real drags) found what the fixture checks of the frame itself did not.

### 431. Real-Site Expectations That Are the Site's

- A page narrower than its own minimum width scrolls sideways (Wikipedia ~537 px in a 356 px Split View pane); judge panes by viewport == pane and frame == pane. Split panes sit below a 28 pt header (`SplitPaneView.headerHeight`). Signed-out YouTube and get.webgl.org are nearly empty, so ink and right-edge thresholds are per site. `evaluateJavaScript` can't return a Promise (WKErrorDomain 5): poll `document.fonts.status` from Swift.

### 432. The Mini-Player's Pause Was Undone by YouTube (Real-Site Test Flaky 4 in 5)

- **Symptom.** `RealSitesE2ETests.testPublicVideoReachesNowPlayingAndTheMiniPlayer` failed most runs ("The mini-player pauses the real video"), also at `120b1d4`, so not a regression from the day's merges.
- **Cause.** `window.__aereMedia.toggle()/pause()` called `element.pause()` directly. A timeline of the video showed it pause and, 0.25-0.75 s later, play again: YouTube's player resumes a video that was paused behind its back. (A first suspicion, WebKit pausing a DOM-muted video in a hidden page, was real but not the main cause; the test now uses only the page mute when it exists.)
- **Fix.** `play()`, `pause()` and `toggle()` first call the page's Media Session handler (`navigator.mediaSession.callActionHandler`, as a media key does; the helper is `viaSession`), then pause any element still playing; without a handler the elements are driven directly as before.
- **Tests.** Offline: `MediaSmokeE2ETests.testMiniPlayerPauseSticksOnAPlayerThatResumesAfterAnOutsidePause` (a fixture player that resumes after an outside pause and pauses properly through its `pause` action handler; fails without the fix). Real: the YouTube test passes 5 of 5 runs after, about 1 of 5 before.
- **Lesson:** a remote pause on a real player must go through the player's own API (the Media Session handler), not the element; measure with a timeline of `paused` over a few seconds, not a single read.

## Archive retention (#440-#449)

### 440. The Archive Kept Everything Forever

- **Symptom.** Archived tabs and (since the Easel archive) archived Easels, with their documents and picture folders, accumulated with no end; only the drawer's "Clear" removed them.
- **Fix.** One policy constant (`ArchivePolicy.retention`, 30 days) and one expiry path: `AereStore.expireArchive(before:)` deletes, in one transaction, the `easels` rows of archived `kind = 'easel'` rows and then all archive rows older than the cutoff, and returns the Easels so `EaselImageStore.removeEasel` (the call "Clear" uses) removes their folders. It runs at launch and every 3 hours, never per item.
- **Tests.** `ArchiveRetentionSmokeE2ETests`: the sweep driven with a shifted `now` (deterministic, no 30-day wait), and a 3 s `--archive-retention-seconds` run across relaunches and on the timer.
- **Lesson:** a feature that stores things "so you can get them back" needs its end of life decided at the same time; reuse the existing delete path so the cleanup of side files (pictures) can't drift from the row delete. Test time-based rules by passing the clock into the function (`expireArchive(now:)`), and keep one short-retention launch-flag test for the real timer.

## Updates and releases (#450–#459)

### 450. Adding a Swift Package to the JSON `project.xcproj`

- The format is not documented; what Xcode's `xcprojformatter` and `xcodebuild` accept (found by trial; `strings` on the formatter lists the keys): a top-level `"packages": [ { "kind": "remote", "repository": "<url>", "version": { "up-to-next-major-version": "2.10.1" } } ]`, and on the target `"package-product-members": [ { "package": "Sparkle", "product-name": "Sparkle", "build-phase": { "build-phase": "frameworks" } } ]`.
- Traps: `version` is a dictionary (a plain string fails: "expected dictionary"); `package` in a member is the package's **name** (`Sparkle`), not its URL (`xcodebuild` says "does not uniquely refer to a package"); `version-range` is silently ignored; the formatter checks shape only, so always run `xcodebuild -list` afterwards (it also resolves the package). Xcode embeds and signs the dynamic framework in `Contents/Frameworks/` without an explicit embed phase.
- **Lesson:** after editing the project file, run the formatter *and* `xcodebuild -list`; the first only validates structure.

### 451. An Updater Must Be Unable to Exist Where It Must Not Run

- Dev builds and the test host share a source tree with Release. `AereUpdater` creates no `SPUStandardUpdaterController` unless the build is Release, not under tests, and has a feed and a public key, so nothing can reach the network or offer a Release app to replace a Dev app. The decision is a pure function with its own test; the real updater is never created in a test.
- **Lesson:** make "off" the absence of the object, not a flag on a running one.

### 452. A Build Number That Maps to One Commit

- `CFBundleVersion` = `git rev-list --count HEAD`; the dmg script refuses uncommitted tracked changes (`--allow-dirty` for experiments) and checks the built Info.plist against `VERSION` and the count, so a published dmg can always be traced to a commit. Sparkle compares `CFBundleVersion`, so it must only rise: cut releases from `main`'s history.

### 459. A Just-Shown Easel Isn't Laid Out: Compute Drag Points After `layoutIfNeeded`, and Re-assert `.accessory` at the End of a Test Session

- **Archive retention flake (order-dependent).** `ArchiveRetentionSmokeE2ETests.draw(in:)` built its stroke points from `canvas.board.bounds` and only then called `driver.dragPath`, whose own `layoutIfNeeded()` runs after the points exist. Right after `newEasel()` the board is still 0 × 0 until the next layout pass, so every point collapsed onto the board's origin (found by logging: the point was `(261, 667)`, where the hit view was `SidebarResizeHandle`, and `canvas.board.bounds` had no width). Whether the pass had already run depended on what ran before in the same host process (`AdversarialSettingsTabsE2ETests`, `AdversarialSmoothSidebarE2ETests` ahead of it failed; `AdversarialSpaceSwipeE2ETests` didn't); no state leaked between classes. Fix: the test lays the window out before reading the board and asserts the board is wider than 100 pt. Any test that derives points from a view's size right after creating it must do the same.
- **Activation policy (seen once in a full run, not reproduced in targeted runs).** `FoundationSmokeE2ETests.testNonIntrusiveLaunch…` read `.regular` right after `setUp`. `startTestSession` set `.accessory` only at its start; it now sets it again on the way out (`defer`), so anything in the session set-up that flips it back is undone before the test body runs. Nothing in the app calls `setActivationPolicy(.regular)`; the culprit that flipped it was not identified.

## Smooth sidebar collapse (#460–#469)

### 460. The Collapse Animated the Card but Laid the Page Out for the Final Size on Frame One

- **Symptom:** collapsing or showing the sidebar (⌘S, the toggle, the resize fold-away) flashed the page and looked jerky.
- **Cause:** `BrowserRootView.setSidebarCollapsed` ran the layout inside an `NSAnimationContext` with `allowsImplicitAnimation`. `WebViewHostContainerView.layoutCard()` (kept animation-free for #380) set the page pane to its final size at once, while the card's own layer animated over 0.22 s. So WebKit re-laid the page out for the new width on the first frame, its new area stayed blank or stale until the next commit, and the card chrome (edges, outline) and the page were out of step for the whole movement.
- **Fix:** no implicit animation any more. The root view runs the change itself (`Transition`: a 0…1 fraction, eased, driven by a `CADisplayLink`, wall-clock based) and lays the card and the sidebar out for that fraction on every tick. The page does not follow the card: `WebViewHostContainerView.beginTransition` pins the page panes (full-card pane, Split View) at their final size on the card's stationary edge and lays a picture of the old page (`WKWebView.takeSnapshot`, one `CALayer` per web view, stretched with the card) over them. The web view is resized exactly once per change, under the picture; the picture fades out (0.12 s) after the card lands.
- **Test:** `testShortcutCollapseAndExpandKeepThePageVisibleAndLayItOutOnce` counts pane size changes (`contentFrameChangeCount`: 1 per change) and reads composed window pixels at 0 / 25 / 60 / 90 % (page colour present, red bar at the top, none at the bottom).

### 461. A Change in Flight Needs Its Own Layout Branch, Not the Final One With Animation Turned On

- `layout()` has a third branch while `transition != nil`: card frame and sidebar offset interpolated between the docked and the collapsed arrangement, computed from locals (#430 stays true: never `sidebar.frame` / `container.frame`). The floating z-order (sidebar above the page) holds for the whole change, the floating shadow and the resize handle stay hidden unless a drag owns the handle. When it ends, `applyFloatingState()` settles the real arrangement.
- **Lesson:** an animation that interpolates model values must be a layout state, otherwise the final layout fights the animation.

### 462. Unpin the Page After the Card Lands, Not Before

- First version unpinned the panes before the root view had laid the card out at its final frame: the web view saw an in-between size (1181.7 pt) and the final one, two extra layouts. `finishTransition` now settles the layout first (panes still pinned at the final size), then unpins. Caught by the "one size change per change" assertion.

### 463. The Picture Must Exist Before Anything Moves

- `takeSnapshot` is asynchronous. The flag (`isSidebarCollapsed`) flips at once, but the arrangement stays at fraction 0 until the pictures arrive; if they take longer than 0.15 s the change is made at once (no animation) rather than animating a page that is laid out under it. A new `setSidebarCollapsed`, a window resize (`setFrameSize`), a slide, or a window leaving the screen lands an unfinished change at its final state first (`finishTransition`), so there is never a stuck picture. A 0.1 s-late safety timer ends a change whose display link never ticked (occluded window).

### 464. Layer Pictures in a Flipped View Need `isGeometryFlipped`

- The cover layer is a sublayer of the flipped card's layer; without copying the parent's `isGeometryFlipped` the picture would be upside down. Covered by the red-bar-on-top pixel check.

### 465. Test Hooks That Make the Real Animated Path Reachable

- `BrowserRootView.sidebarAnimationOverride` (seconds; nil = instant under the XCTest host) and `holdsTransitionClock` (the clock moves only with `advanceTransition(toFraction:)`) so a test can look at the window mid-change. Counters: `transitionsStarted` / `transitionsFinished`, `lastTransitionUsedCover`, `transitionIsRunning`, `slidesInFlight`, and on the card `coverCount`, `fadingCoverCount`, `contentFrameChangeCount`, `isPinned`. The shortcut test uses `driver.sendKeyEquivalent` (a raw `pressKey` event never reached the shortcut table with no focused field).

### 466. A Window Closed Mid-Change Left the Transition Unfinished

- **Symptom (QA):** closing a window while its sidebar change was moving left `transitionsStarted != transitionsFinished`; with the real clock the display link kept its target until the safety timer fired, and with a held clock nothing ever ended it.
- **Fix:** `BrowserWindowController.windowWillClose` calls `rootView.finishTransition(animated: false)` (display link invalidated, covers removed, panes unpinned). `BrowserRootView.hasTransitionClock` is the test hook.
- **Test:** `testWindowClosedMidChangeLeavesNothingBehind` (closed while moving, while waiting for the picture, with the running display link).

### 467. The Card's Edge Artwork Was Redrawn on Every Frame of the Change

- **Symptom (QA, concern 1):** layout of one animation step is only 0.17 ms, but `EdgeStripsView.setFrameSize` asked all four strips of the card's checker shadow / face and of its rough outline to redraw on every size change, i.e. on every frame. Measured: ~1.4 ms (shadow / face) + ~7.8 ms (outline: the full rough path stroked once per strip, Debug, through `cacheDisplay`; raw strokes into bitmaps ~3.6 ms) per frame, against an 8.3 ms frame at 120 Hz. The outline also re-rolled its wobble on every frame.
- **Fix:** `EdgeStripsView.isFrozen`: while frozen a size change only moves and stretches the strips' pictures; unfreezing redraws once at the final size. `WebViewHostContainerView.beginTransition` freezes the card's edges and outline, `endTransition` unfreezes. `EdgeStripView` now sets `layerContentsRedrawPolicy = .onSetNeedsDisplay` so a resize alone never redraws (the host's `redraw()` always does).
- **Test:** `testCostOfOneAnimationStepAndLatencyOfThePicture` counts `redrawRequests` of both strip groups: 0 over ten steps, 1 each at the end.
- **Lesson:** "layout is cheap" says nothing about a view whose `setFrameSize` invalidates artwork; count redraw requests per frame.

### 468. Test-Only Traps Found While Testing the Change

- `advanceTransition` does nothing until the picture is in (`transitionIsRunning`): a test that ends a held-clock change right after a mouse-up must wait for it first or it waits forever. `NSWindow.miniaturize` is asynchronous: wait for `isMiniaturized` before testing "toggle while minimised". A right sidebar's docked card sits at `outerEdge - shadowOffset`, not at the sidebar width.

## Interactive Space swipe (#470–#479)

### 470. A swipe that must start within a narrow cone and travel a share of a variable width is "inconsistent"

- `SpaceSwipeTracker` rejected a whole gesture when |y| reached 6 pt before |x| reached 6 pt with a 1.5x ratio (any start steeper than 33.7 degrees), and committed at 30 % of the sidebar's width (75.6 pt at 252, 150 pt at 500) or a 12 % flick in the last 0.12 s. Now: decide on 8 pt of the larger axis with a 1.15 ratio, commit at 28 % capped at 90 pt, flick 10 % with at least 5 % travelled. Rule: tie gesture distances to a fixed physical size (capped), not only to a view width the user can resize.

### 471. Phased scroll events can still be imprecise

- A phased device without `hasPreciseScrollingDeltas` reports lines; the tracker summed them as points. `fingerDeltaX` / `fingerDeltaY` scale those by 10.

### 472. Moving content by relaying out a whole view per event is the wrong primitive for a tracked gesture

- `SidebarView.swipeOffset` ran `needsLayout` + `layoutSubtreeIfNeeded` per scroll event. It now shifts the direct subviews' frames by the change (layout still adds the full offset). Same for the colour: the blend is a layer's opacity (`SpaceLookOverlayView`, drawn once), not the window's backgrounds redrawn per frame.
- (QA) The preview itself cost 38 ms on the first event with 100 tabs (0.27 ms per row, all in `SidebarView.apply`): `SpaceSlideController.visiblePart` builds only the rows the viewport can hold (10.4 ms); a selected row below the fold still builds the whole list, because the real sidebar scrolls to it. Rule: a picture of a list builds what it can show, unless what it shows depends on rows further down.

### 473. A release that ends in a snap reads as a failure

- `finishSwipe` jumped to the new Space or back in one turn. The release now animates from the finger position (ease-out, duration scaled by distance left and shortened by release speed), and the model switch waits for the landing.

### 474. A slide that ends in a switch must not fade back

- `showSpaceLook` starts the 0.4 s crossfade on every Space change; after a slide had blended all the way it would have flashed back to the old look. `suppressNextSpaceLookFade` is set for exactly the switch a slide lands with and cleared after.

### 475. Clipping content that moves outside its own frame

- The real sidebar's subviews moved beyond its frame (over the page card when swiping right) and the preview must not spill either. `clipsToBounds` is on for the real sidebar while a slide is active and the preview sits in a clipping view; both are undone when the slide ends (tests assert `clipsToBounds == false` after every interruption).
- (QA) The preview's clipping view is a sibling placed above the sidebar. `BrowserRootView.applyFloatingState` (the end of a collapse / expand / reveal) re-adds the sidebar relative to the page card and moves it above the preview (confirmed: preview index 3, sidebar index 5). A slide therefore never overlaps a sidebar arrangement change: a collapse / reveal lands the slide first (`onWillChangeSidebar`), and a gesture's `began` lands a change still moving.

### 476. `cacheDisplay` ignores a layer's opacity; render the layer to check a blend

- A test sampling a pixel with `cacheDisplay` would see the overlay at full or zero strength. `layer.render(in:)` honours `opacity` and masks, so the colour test renders the sidebar's layer into a bitmap and compares one point at 0, 50 % and landed (it must be the same orientation each time, not absolute).

### 477. An immediate switch and an animated one need different interruption rules

- Immediate callers (restore, new Space, reveal, tests) expect the model to change in the same call, so `switchToSpace(_, animated: false)` ends any slide without landing it; `animated: true` first lands an earlier slide so the user's intent is kept, and only user-initiated paths (dots, Command Bar) opt in.
- (QA) Three more ways a slide's premise can vanish, each found by a test: an overlay or the Command Bar opening while the fingers are down (the tracker kept sending events and rebuilt the preview under the overlay: `cancelIfTracking()` before landing), a Space deleted under the slide (a preview of nothing, landing switched nowhere: `workspaceChanged()` ends it), and a collapse (above). Rule: every event that changes what a gesture was measured against must cancel the tracker as well as the slide; ending only the visuals leaves the next scroll event to rebuild them.

### 478. The `began` event is half a step in tests

- A synthesized gesture whose first event is a small share of the distance stays undecided; a test that asserts "claimed" after one change must send enough distance (8 pt of the larger axis).

### 479. Overlay views inside the preview repeat the real sidebar's ids

- While a slide runs the preview is a second `SidebarView`. (QA) It first repeated every id of the real one (a window-wide `findView` returned whichever came first, VoiceOver would read both); its views' ids now carry a `preview.` prefix and its `accessibilityChildren` is empty (`SpaceSlideController.hideFromAccessibility`). The preview itself stays `aere.spaceSwipePreview`.

## State-blending transitions (#480–#489)

(Placed before "Settings tabs" so the 460 / 480 / 490 blocks follow each other; the 470 block is further down.) Mechanism and tests: `docs/features/state-blending-transitions.md`.

### 480. A card that is fading out must already be gone for clicks, lookups and VoiceOver

- A dismissed overlay card used to leave the window in the same call (`removeFromSuperview`), so "dismissed" and "gone" were one fact: tests, `overlayDidDismiss`, focus and accessibility all relied on it. A fade needs the view to stay for 0.12 s. The root view now sets `overlay = nil` and tells the card (exactly once) at once, then keeps the view as a ghost: `OverlayView.markOutgoing()` (no `hitTest`, `setAccessibilityHidden(true)`, `onDismiss`/`onCancel` cleared), first responder moved off it, removed when the run lands. `TestDriver.findView` / `findWebView` skip accessibility-hidden subtrees, so "gone at once" is testable. The Command Bar controller does the same with `isVisible` (false while `isDismissing`) and `ignoresMouseEvents`.
- (QA) A card's delayed focus must not land in its own ghost. `OverlayCardView.focus(_:)` makes the field first responder one runloop turn later; a card dismissed within that turn is a fading ghost (still in the window) when the closure runs, and the keyboard went to an invisible field, so keys typed right after closing a card (Esc, then type in the page) vanished until the ghost left. `focus` now drops the request when its `OverlayView.isOutgoing`, and `markOutgoing()` sets `refusesFirstResponder` on every control of the card. Before the blends a removed card had no window, so the closure was a no-op by accident. Cards without a field (Clear Browsing Data, archive drawer, Addresses, …) never took the keyboard; that is old behaviour, not changed here.

### 481. Set the end value on the model first, and give a held run a commit before it moves

- `AereMotion.start` writes the END value into the layer's model, then adds a `CABasicAnimation` from the start value: a run that never ticks (occluded window), is cut short or removed leaves the final state, never a half state. For tests the run is "held": the layer's `speed` is 0 and `timeOffset` is the clock. Two traps: an animation's start time is anchored at the commit that sees it, so a test that moved `timeOffset` before any commit saw progress 0 for the rest of the run (fix: `CATransaction.flush()` right after adding a held run); and `presentation()` is nil / stale until a commit, so the test helpers flush before reading it. Real runs finish from Core Animation's completion block, with a timer at duration + 0.12 s as a safety net.

### 482. Scaling a view's own layer about its middle

- A view's layer has its anchor point at the origin, so `transform = scale` grows the card toward the bottom right. Changing `anchorPoint` moves the layer (and AppKit resets it); the transform is built as translate(centre) x scale x translate(-centre) instead (`AereMotion.scaleAboutCenter(_:size:)`), from the view's size (the layer's own bounds are not set until the first display).

### 483. Interrupting a blend starts the next one from the picture on screen

- An overlay dismissed while it is still coming in, or replaced by another, reads the layer's presentation opacity / transform first, finishes the running blend (which removes its animations and lands the model), and starts the fade out from the values it read. Finishing first and then starting from the model made a half-visible card pop to full and then fade. A new card while the old one fades is a crossfade (both are in the window; the old one is hidden from accessibility).

### 484. Cross-fading tabs needs the old page, not a picture of it

- `takeSnapshot` is asynchronous (36-60 ms in the collapse measurements): a snapshot cover would either delay the switch by that long or arrive after the old web view had been detached. Instead the old tab's live `WKWebView` is moved into a ghost view under the page pane (`blendGhost`, no hits, hidden from accessibility) and the pane's layer fades 0 → 1 over it, so the old page keeps painting and the new web view is in the window from the first frame (never delayed, never reloaded, `loadToken` unchanged). Only tab to tab in the full card; a start page, an Easel or a Split View is the instant path (the ghost lands first).
- `cacheDisplay` / `saveComposedSnapshot` ignore a layer's opacity (#63, #476), so a composed snapshot cannot show the blend: the "no blank frame" test asserts the structure (ghost web view in the window, filling the card, under the pane) and that the composed frame is never white at 0 / 50 / 99 %, and reads the pane's presentation opacity for the fade itself.
- One ghost at a time: a switch during a blend lands the old blend and the new one starts from the page that was coming in (rapid ⌃Tab leaves one ghost, one run, no growth). A sidebar collapse, a Split View, an Easel, a closed window land the blend first (`finishTabBlend()`).
- (QA) The ghost's old page can leave without the blend's say-so: its tab is closed or unloaded (`tearDownWebView` calls `removeFromSuperview`: the hibernation sweep, memory-pressure unloading, a closed tab), another window / Peek / a Split View attaches it. The blend used to carry on for the rest of its 0.16 s with an empty ghost, so the card showed bare paper where the old page had been, and `TabBlend.outgoing` (strong) kept a closed tab's web view (and its web process) alive until the run ended. `PassthroughView.willRemoveSubview` now tells the container (`ghostLostSubview`): the blend lands at once (new page fully shown) and never touches the page again (`outgoingIsLeaving`; `didRemoveSubview` does not exist on NSView, and removing the view inside `willRemoveSubview` re-enters). The ghost also remembers the page's `autoresizingMask` and puts it back (it was and stays `[.width, .height]`, so no host was ever mis-sized; the new tests prove fit after a resize, sidebar collapse, Split View and while in the ghost). A page keeps `document.visibilityState` `visible` for a moment after leaving the window under the test host, so tests check window membership, not the page's own state.

### 485. A page that has not painted yet keeps the old one up, but not long

- "Painted" has no public callback. The blend treats a tab as ready when its web view exists, it is not hibernated and it is not loading or has reached 50 % progress; otherwise the old page stays and an `ObservationLoop` on the tab state starts the fade at the first ready moment, with a hard limit of 0.15 s (`blendPaintGrace`), so a waking tab shows the old page for at most 0.15 s and then fades in over a page that may still be blank-ish, instead of an instant blank card. Swift exclusive access: assigning `tabBlend?.waiting = ObservationLoop { ... self.tabBlend ... }` crashed with "Fatal access conflict" (the loop's body runs inside its initializer and reads the property being assigned); create the loop into a local first.

### 486. The Command Bar is a window, not a layer in the window

- The panel's content card fades and grows (0.16 s in, 0.10 s out); a fade out keeps the panel on screen with `ignoresMouseEvents`, `isVisible` already false and `windowDidResignKey` ignored (`isDismissing`), and `removeChildWindow` / `orderOut` happen when the run lands; showing again while it fades lands it first. The card layer's opacity / transform are reset to identity at the end so the next show starts from a known state.
- (QA) While the bar fades out the panel is still the key window, so keys typed in the next 0.1 s (Esc, then type into the page; the History card opened by a Command Bar command) went to the invisible bar's field editor. `dismiss()` now takes the panel's first responder away at once and, when the panel was key, makes its parent window key again (`windowDidResignKey` is already ignored while `isDismissing`). Not done when the panel was not key (the user clicked another window: that window keeps the keyboard).

### 487. Animating rows must leave layout, hit testing and drag and drop alone

- `SidebarView.apply` records every row's y before the new content is laid out; afterwards surviving rows get a `transform` animation from (old - new) to 0, the Today section does the same for its own move, and new rows fade in. The model frames are final the whole time. Only when the Space did not change (a Space switch rebuilds every row and the slide has already blended it) and no swipe offset is active. Two rows' animations share the key `aere.motion.transform`, so a second change that moves rows lands the first run before starting; a change that moves nothing leaves the first run alone (an earlier version finished it, so a new tab's fade was cut off by the selection refresh that follows `openTab`). Removed rows vanish (no ghost row: it would overlap the rows sliding up).
- (QA) Two flaws in the first version: the positions recorded before a change were the rows' frames, so a second change during a slide restarted from where the first was going (a visible jump; now from the presentation layer's offset, and a row still fading in keeps fading from its drawn opacity), and the record was keyed by `ObjectIdentifier` without keeping the views, so a row removed by the change could free its address for a new row, which was then taken for a survivor and slid instead of fading (the record now holds the views).

### 488. The find bar is one reused view

- `findSession.bar` is the same instance every time. Fading it out keeps it in the root view (accessibility hidden, `findBar == nil`, `isFindBarVisible` false) and the next ⌘F, a new blend or its own end puts its alpha, transform and accessibility flag back. Forgetting to restore `setAccessibilityHidden(false)` would have made the second find bar invisible to the driver.

### 489. Every blend ends when its window goes away, and idle means no runs

- `BrowserRootView.viewDidMoveToWindow(nil)` finishes the overlay runs and the tab blend; every run also has the 0.12 s safety timer. `AereMotion.activeCount` must be 0 whenever nothing animates (each test checks it after every interruption); `startedCount` / `finishedCount` / `startedByKind` count runs. Not blended, on purpose: Split View pane changes (pane frames are live web views: a cover per pane like the sidebar collapse would be needed), start page and Easel switches, removed sidebar rows, toasts (already fade), page notices.

## Settings tabs (#490–#499)

### 490. Regrouping a pane without breaking the tests that host it

- `AereSettingsPaneView` was hosted directly by about a dozen test classes (`pane.reduceMotionToggle`, `aere.settings.*` lookups in a bare window). Splitting it into four view classes would have broken all of them; instead the one class takes a `Group` (`.all` = the original single page, `.general`, `.appearance`, `.browsing`, `.privacy`) and adds only that group's rows as subviews. Every control is still created, so properties and ids keep their meaning in every group.
- `SettingsTabsSmokeE2ETests.testEveryExistingSettingIsOnExactlyOneTab` is the guard: it walks each tab, collects every `aere.settings.*` id and compares with a hard-coded placement table, and checks that `.all` has no id the tabs lack.
- **Lesson:** to move controls between pages, parameterize the owner of the controls by what it shows instead of splitting its class, and test "each id on exactly one page" as a table.

### 491. A page's height has to come from a real layout, not a constant

- Tabs of different groups need different heights (the window follows the page). The pane's layout became one function (`plan(applying:reservingNote:)`) that either places the views or only measures; `height(for:)` measures once per group from a throwaway pane. Reserving room for the updater note keeps the window from jumping when the note's visibility changes.
- **Lesson:** one layout function that can run "dry" beats a hand-maintained height formula that drifts when a row is added.

### 492. Pages hang from the strip at their own height

- If a page were stretched to `bounds.height - strip`, its rows would slide while the window frame animates. Each page is framed at its own height at the strip's bottom edge, the tabs view clips to its bounds, and the window shrinking or growing only reveals or hides paper.
- **Lesson:** when a container animates its size, give children a size that does not depend on the container's.

### 493. Animating the window frame keeps the top-left by moving the origin

- AppKit window frames are y-up: for a height change `delta`, `frame.size.height += delta; frame.origin.y -= delta`. The target is computed once at selection time from `size(for:)` minus the view's current height, and set again in the completion handler so a cut-short animation still ends exact.
- `finishTransition()` runs a pending completion immediately (the next tab press and tests call it), so two quick presses never leave a half-faded page.

### 494. Under the test host a transition is instant unless a test asks

- `AereSettingsTabsView.transitionDuration` (nil = 0.25 s in the app, 0 under the XCTest host) is the hook; Reduce Motion (system, `--reduce-motion`, or the setting) always wins and switches instantly, even when the hook is long (tested). The animated path is driven with 0.8 s and the test polls the window height until it sees a value between the old and new size, with the top edge constant on every poll.

### 495. The remembered tab is validated on read, not on write only

- `AereSettings.selectedSettingsTab` returns General for a missing or unknown stored id (a later version may drop a tab); `setSelectedSettingsTab` ignores unknown ids. The new window reads it in `init`, so a reopened or relaunched Settings window opens on it and is sized for it.

### 496. A moved control breaks the test that looked on the old page

- `ShortcutsSearchPiPSmokeE2ETests.testAutoPictureInPictureOnTabAndSpaceSwitches` opened the tab view on General and found the auto-PiP switch there; it now lives on Browsing, and the test opens that tab (one argument changed, assertions untouched).
- `PrintSaveSmokeE2ETests.testIncognitoPrintsAndSavesWithoutRecordingHistory` fails the same way on main without these changes: the incognito Command Bar lists `.checkForUpdates`, which its expected list lacks. Not touched here.

### 497. A SwiftUI `Settings` scene and a window that sizes itself fight over the frame

- The scene sizes its window from the content's `sizeThatFits`; `AereSettingsTabsView` animates and sets `window.frame` itself to fit each tab. The two can't both own the size (a re-snap to the final size undoes the animation, a stale size clips a taller tab, and `invalidateIntrinsicContentSize()` doesn't reliably make the scene ask again), and the suite could not open the scene to prove either way
- Fix: Settings is an AppKit-owned window now. `AereSettingsWindowController` (Features/Onboarding/AereSettingsWindow.swift, owned by `AereAppController.settingsController`, opened by `showSettings()`) holds a plain titled, non-resizable `NSWindow` whose content view is the tabs view; the App menu's "Settings…" (⌘,) comes from `CommandGroup(replacing: .appSettings)`; the `Settings { EmptyView() }` scene only satisfies `App`. Under the test host it is ordered back and never activates, so tests drive the real window. The `preferredSize` / `isTransitioning` size-reporting workaround and `AereSettingsView` were removed

### 498. A replaced animation group's completion ended the newer tab switch

- `select(_:)` ran `finishTransition()` for the old switch and then started a new group, but the old group's completion handler still fired later and called the *old* `finish` closure, whose guard (`isTransitioning`) was true again for the new switch: it removed the new page's predecessor wrongly, set the window to the old target and cleared `isTransitioning` while the new animation ran. Pressing Shortcuts, Browsing, Site Search quickly left a 340 pt window for a 676 pt page (clipped). Fix: a `transitionGeneration` counter; a finish closure acts only for its own generation. Test: `testSixTabsPressedWithinOneAnimationAndBackMidAnimation`

### 499. A radio-role tab button had no working press or key

- `SettingsTabButton` sets `.radioButton` as its accessibility role; `accessibilityPerformPress()` then returned false (VoiceOver could not select a tab), and Space did nothing on a focused tab. It now overrides `accessibilityPerformPress()` (click, true) and `keyDown` (Space / Return click). Tests: `testAccessibilityPressAndRadioValuesOnEveryTab`, `testKeyboardSpaceOnAFocusedTabSelectsIt`

## Page edge follows the card (#500–#509)

### 500. A collapse that stretches a picture and fades it is a pop, and waiting for the picture is latency

- The collapse took a `takeSnapshot` of the page (up to 0.15 s, 36–61 ms measured), laid the stretched picture over the card, resized the web view once to its final size, and faded the picture away. Stretched pixels then a crossfade to the real page is exactly the "left part of the page pops in" the owner saw; the wait added 2–4 frames before anything moved. Safari's page edge simply travels with the card.
- Fix: no picture, no pinning. The card's frame is interpolated every display-link tick as before, and the page panes (full card, Split View) are given the card's content frame on every tick (`WebViewHostContainerView.layoutCard`), so the web view is resized live. The move starts in the same turn as the key press. Removed: `captureCovers`, covers, pinned frames, the cover fade, `AereMotion.Timing.sidebarCoverFade` / `sidebarCoverCapture`.

### 501. Measured before building: live frame resize beat `obscuredContentInsets` and the wide web view

- Prototype run (Debug, 120 Hz display, article and a heavy page of 4,800 table cells + 1,500 floats; a page rAF loop logs `innerWidth` with `Date.now()`, the native side logs the card width at every layout pass; lag = how long after the card had a width the page reported laying out at it):
  - covers (old): 2 distinct widths (one reflow at the end), no lag number because there is nothing in between.
  - wide (web view at the final width anchored on the stationary edge, no picture): 2 distinct widths: the page reflows once at the first frame, so the visible part of the page changes in one step (a pop by design).
  - resize (live frame): 16 / 10 distinct page widths (article / heavy) in a 0.19 s move, lag mean 10.2 ms (max 19) / 21.0 ms (max 29).
  - inset (private `_setObscuredContentInsets:immediate:`, web view full-size, right inset = full width − card width): 13 / 4 distinct widths, lag 12.1 ms (max 23) / 31.8 ms (max 37), rAF gaps up to 88 ms on the heavy page. No better than a frame resize and worse on a heavy page, and it needs private API.
- Facts checked on this macOS: a left or right obscured inset only narrows the layout viewport (`innerWidth` = width − inset); the content stays at the view's left edge, it is not displaced; the public setter is coalesced (a JS read right after still saw the old width), the private `immediate:` one is applied before the next message to the web process; setting an inset does not create `_topScrollPocket` (nil after).
- Per-frame main-thread cost of the chosen path: 0.4 ms mean / 1.4 ms max (layout + frame changes), 8.3 ms display-link interval (120 Hz).

### 502. A lagging web view shows white where WebKit has not painted yet

- A frame resize reaches the web process asynchronously (`UpdateGeometry`, one in flight); the area WebKit has not painted yet shows the view layer's background, `controlBackgroundColor` (white). While the card moves, the web view's private `_backgroundColor` is set to `underPageBackgroundColor` (the page's own colour), and put back after `_doAfterNextPresentationUpdate:` once the final size is on screen. Guarded with `responds(to:)`; without it nothing changes except that a lagging strip can be white. Not checkable by pixels in the test host (remote layers do not render in process); the tests assert the colour is set and released (`backdropCount`).

### 503. A second collapse before the first one's backdrop restore ran left the page colour on the web view for good (QA)

- `paintBackdrop` kept `original = web.privateBackground` per transition and `endTransition` restored it from `_doAfterNextPresentationUpdate:`. ⌘S ⌘S in one turn (or a press while a restore is pending, 4 presses with no pause) made the second begin read the page colour as "original", and the two restores then ran in order: the true original, then the page colour. The web view kept the old site's colour behind it, so a later navigation or resize showed that colour wherever WebKit had not painted yet. Reproduced first (sentinel background, 2 / 3 / 5 presses without an await between them).
- Fix: the original is kept once, on the web view itself (`WKWebView.beginBackdrop()` / `endBackdrop()`, an associated record with a hold count and a token). Overlapping begins reuse the record; a restore runs only for the latest end and only while nothing holds the view. Tests: `testOverlappingCollapsesKeepTheTrueOriginalBackground`, `testBeginDuringThePendingRestoreOfAnEndedCollapse`.

### 504. A restore that only waits for a presentation update never ran for a web view that is not on screen (QA)

- A tab switched away mid-move leaves the window, a closed tab or a crashed web process never commits again, and a web view in no window never reports an update: the page colour stayed. `endBackdrop()` now also restores after 0.5 s at the latest (the token makes whichever comes second a no-op). Tests: tab switched / closed mid-move, SIGKILL of the web process mid-move, window closed mid-move, split pane removed mid-move, a loose web view.

### 505. A web view shown mid-move (tab switch, Split View) had no backdrop

- `paintBackdrop` only ran at the start, so a tab selected during the move (or a pane added) showed white where WebKit had not painted. `show(tab:)` and `showSplit` now paint the backdrop for views shown while the container is transitioning. Test: `testTabSwitchedAndTabClosedMidMoveRestoreBothWebViews`.

### 506. Per-tick cost: the tick is cheap; whole run-loop turns on a heavy page are WebKit's (QA, Debug, 120 Hz display)

- Heavy page (250 x 20 table cells + 600 floats), held clock paced at 8 ms: tick body (card frame, panes, layout) mean 0.41 ms, max 1.13 ms. Real clock, whole run-loop turns that contained a tick: median 4.4 ms, mean 13 ms, p90 38 ms, max 72 ms. The long turns are the main thread applying the web process's new layer trees (and the test's own polling), not Aere's code. Not compared with the old picture covers (they never resized the page, so there was nothing to apply); a live resize costs this on any heavy page. `AdversarialPageEdgeE2ETests.testPerTickMainThreadCostOnAHeavyPageWithTheRealClock` asserts the tick body (mean < 4, max < 16 ms) and a median turn under one 60 Hz frame; the tail is printed (`M-METRIC`).

### 507. Test lesson: split panes carry a header strip, so a pane's web view is not the card's full height

- Comparing the union of the panes' web views with the card on the Y axis failed by the header height. Compare X edges of the web views and all four edges of the split container.

### 508. Test lesson: a miniaturize in the test host needs a wait before the next action

- `window.miniaturize(nil)` does not set `isMiniaturized` synchronously under the test host; an instant-collapse test must `waitUntil { window.isMiniaturized }` first or the press animates.

### 509. Note on #516 (no longer true)

- #516 said a held-clock collapse does not move until its page picture is taken. Since the page edge change nothing is taken: `transitionIsRunning` is true in the turn of the key press and `advanceTransition` works at once. Tests that wait for it (`waitUntil { transitionIsRunning }`) still pass, they just return immediately; `AdversarialFasterMotionE2ETests` no longer asserts on covers (removed in the rebase).

## Faster motion (#510–#519)

### 510. A key or click during a settling Space slide acted on the Space that was leaving

- A click / Command Bar Space switch slides for a while and only switches (`performSwitch`) when it lands. A shortcut or a click in that time ran against the old Space's model and a sidebar whose rows were still sliding; the landing then switched Space and overrode it (a row click selected an old-Space tab that the landing replaced at once). Only ⌘T / the Command Bar, the dots and a new swipe landed the slide first.
- Fix: `BrowserWindowController.perform(_:)` (every `BrowserShortcut`) and `noteMouseDown` (before the event is hit-tested) call `spaceSlide.finishNow()` when the slide is `.settling`. A gesture the fingers still hold is left alone. Tests: `MotionTokensSmokeE2ETests` (`testAKeyDuringASpaceSlideLandsItAndActsOnTheNewSpace`, `testAClickDuringASpaceSlideLandsItFirst`).

### 511. Shorter motion needs the curve changed too, not only the length

- Every site used a different curve (ease-out cubic by hand in the sidebar and Space slide, `.easeIn` for leaving cards, in-out for the Settings window and the colour fade); an ease-in or in-out spends the first quarter of a 0.1 s transition barely moving, which reads as lag. All curves are now `AereMotion.Curve` (Bézier with `timingFunction` for Core Animation and `value(at:)` for the display-link animations, so both move alike): `fastStart` (0.2, 0.9, 0.25, 1) for movement and appearing, `exit` (0.3, 0, 0.9, 0.6) for leaving, `softStart` for the colour fade.
- The release-velocity rule of a swipe settle assumed the old curve's initial slope (3×); it reads `Curve.fastStart.initialSlope` (4.5×) now, or a fast flick would settle slower than its release speed.

### 512. The 30 fps colour fade shows only a few frames once it is 0.2 s

- `SpaceColorTransition` redraws the window backgrounds from a 30 fps timer (the one transition that is not on Core Animation). At 0.2 s that is 6 frames; the fast-start curve put the first tick already at ~65 %, and a test that polled for an alpha between 0.2 and 0.8 missed it. The fade uses the gentler `softStart` curve, and the test records every frame's alpha through `onFrame` (and samples the window colour at the middle frame) instead of polling. Moving this fade to a layer opacity (as the Space swipe's look overlay is) would give display-rate frames; not done here (it is only for colour-picker presets / hex / eyedropper / Esc).

### 513. The settle length was inline arithmetic nobody could test (QA)

- The swipe's settle length (`settleBase + settleRange × distance`, shortened by release speed down to the 0.10 s floor) lived inside `SpaceSlideController.settle`, which is instant under the test host unless an override replaces the whole formula, so the real numbers were never exercised. It is now `SpaceSlideController.settleDuration(remaining:velocityToward:curve:)`, a pure static function: finite for NaN / infinite / negative input, `initialSlope == .infinity` (a curve with x1 = 0) never shortens it, a zero distance gives the floor instead of `inf × 0 = NaN`. No wrong behaviour was found in the old line (every NaN case happened to fall through `max`); the guard is explicit now. Tests: `AdversarialFasterMotionE2ETests.testSettleDuration…`.

### 514. `Curve.value(at:)` with NaN answered 0 by accident

- `t <= 0` is false for NaN, so NaN ran the bisection with every comparison false and returned the curve at s ≈ 0. Harmless today, but a hand-driven animation fed a NaN fraction would have looked like "not started" by luck. The guard is `!(t > 0)`. Verified against a 200,000-point dense inverse (worst error under 1e-5 for `fastStart`, `exit`, `softStart`), t outside 0…1 and ±infinity, and Core Animation's control points (`getControlPoint`).

### 515. Test lesson: `window.sendEvent` of a ⌘ key only runs the shortcut when a web view is first responder

- `driver.pressKey` (keyDown through `window.sendEvent`) reached `performKeyEquivalent` only while the page's web view had focus (WebKit hands unhandled keys back); after a collapse, a Command Bar or a Space switch the first responder moved and the second key of a test did nothing. Shortcut tests use `driver.sendKeyEquivalent` (it calls `window.performKeyEquivalent` as `NSApplication` does); ⌃Tab and Esc, which `BrowserWindow.sendEvent` catches itself, keep `pressKey`.

### 516. Test lesson: a held-clock collapse does not move until its page picture is taken; a source scan in the test host hangs

- `BrowserRootView.advanceTransition(toFraction:)` is a no-op until the collapse has its cover pictures (async, up to 0.15 s). Advancing right after ⌘S left the window "transitioning" forever; tests wait for `transitionIsRunning` (or advance inside the `waitUntil` closure).
- A test that scanned `Aere Browser/*.swift` with `NSRegularExpression` for hard-coded durations never finished inside the XCTest host (cause not found); the scan is done by hand with `grep` and its result is in `docs/features/faster-motion.md` (QA findings) instead.

### 517. Test lesson: `AereMotion.startedByKind` is process-wide, so "== 1" breaks when another class ran first

- `StateBlendsSmokeE2ETests.testPeekGrowsInAndFadesOutOnceWithItsTabClosed` asserted `startedByKind[.peekIn] == 1`; once `AdversarialFasterMotionE2ETests` (which opens two Peeks and runs earlier in the same test host) existed it read 3. The test now takes the counter before it opens its Peek and expects +1. Counters on `AereMotion` / `WebKitTabEngine` statics are compared as deltas.

### 518. A cross-profile move reopened a download's address as the page (found by the full suite)
`AdversarialM15aE2ETests.testLittleArcPromotionsOfOddPagesIntoAnotherProfile` failed now and then (twice in two full runs this round): a Little Arc page that had just started a download was promoted into another profile, and the new tab opened `/download/slow-large.bin` as its page. Two causes:
- The promotion (and `Workspace.rebind`, a tab dragged into another profile's Space) took `tab.state.url`, i.e. `WKWebView.url`, which briefly holds the provisional URL of a navigation that never commits. Both now use `Workspace.pageOnScreenURL(of:)` (the committed back/forward entry, as Set Pinned URL does since #199). This alone did not fix the test.
- WebKit's `interactionState` (session state) also carries the pending provisional URL, and restoring it loads that URL before the back/forward list's current item. Captured in the few milliseconds between "this navigation became a download" and WebKit dropping the provisional load, the new profile's tab loaded the download's address again. Fix: `WebKitTab.downloadedNavigationURLs` remembers the last 8 addresses its navigations handed to a download; Little Arc's cross-profile promotion gives them to the new tab as `restoreSkipsURLs`, and while it restores, a main-frame navigation to one of them is cancelled and the tab goes to its committed back/forward item instead (cleared on commit or a failed provisional load).
Rule: anything that reopens "the page a tab shows" elsewhere reads the committed entry, never `WKWebView.url`, and remembers that an `interactionState` captured mid-navigation resumes that navigation. Not covered: `Workspace.rebind` restores later from the item's saved state and does not pass the skip list (a tab dragged into another profile within milliseconds of starting a download).

## Importers (#520–#534)

### 520. Zen's session file is a mozLz4 block, not Apple's LZ4 framing
`zen-sessions.jsonlz4` is `mozLz40\0` + little-endian size + one raw LZ4 block. `mozLz4Decompress` decodes it by hand with every length checked against the declared size (capped at 64 MB) so a hostile file can only throw. The test fixture writes real LZ4 blocks (hash matches, overlapping runs, multi-byte lengths) so the decoder's match copy is exercised.

### 521. Missing browser icons: one bundle id per browser, and a fallback that did not read as an icon
The tile asked for one bundle id. Browsers whose data folder exists without an installed app (Arc, Brave, Edge ... on a Mac that only has Chrome, Safari, Zen) got a faint sketched window. Fix: every channel id is tried (`BrowserKind.bundleIdentifiers`), and the fallback is the initial in a rough box with a checker shadow. Tests simulate installed apps with `--import-installed-apps`, never the host's `/Applications`.
Follow-up 2026-12-14 (Sanskar: "I don't have half these browsers"): a data folder alone is not a browser. Detection now requires the installed app too (`ImportSources.requiresInstalledApp`), Launch Services answers in the Trash, on a disk image or pointing at a deleted app don't count, and `/Applications` + `~/Applications` are scanned as a backup. Every offered tile therefore has its real app icon.

### 522. A private browser folder looked "empty", not "private"
Chrome, Brave and Edge data folders answer "Operation not permitted" to a process without Full Disk Access; `detect` still sees the folder (parent listing works) but no profiles, so `load` said "nothing to import". `load` now lists the data folder first and throws `permissionDenied(kind)` for a permission error (the card explains Full Disk Access). Test: a fake Brave folder with permissions removed.

### 523. Real-data test: report permission skips, print only counts
`RealBrowserImportE2ETests` copies files with plain reads, lists each browser's folder first (a listing failure is a skip, not "found, empty"), and prints only `REAL-IMPORT` count lines; assertion messages carry the browser kind only, never a title, URL or folder name.

### 524. A permission answer for a file inside a listable folder always named Safari
`readFile` / `copyDatabase` / `loadSafari` helpers throw `permissionDenied(.safari)` for any browser, so an unreadable Chrome `History`, Zen `places.sqlite` or Brave `Bookmarks` told the user "macOS keeps Safari's data private". Fix: `BrowserImporter.load` wraps the per-family loader and re-throws `permissionDenied(browser.kind)`. Test: `testUnreadableFilesInsideAListableFolderNameTheRightBrowser` (Chrome, Zen, Safari) and the card test (`lastImportFailure` says Chrome).

### 525. Two Zen workspaces with one uuid doubled every pinned tab
`zenSpaces` keyed its builders by uuid; a second workspace with the same uuid replaced the first builder, and both Spaces then read the same builder (every pinned tab twice, in two Spaces). Duplicates are skipped now. Test: `testDuplicateWorkspaceIDsDoNotDuplicatePinnedTabs`.

### 526. `profiles.ini` accepted `Path=` (empty) and `Path=/etc/passwd`; names were not cleaned
Splitting the path on "/" dropped empty parts, so an empty path became a profile whose folder was the data folder itself, a leading "/" passed, and a repeated `Path` made two profiles with one id (duplicate menu ids). Now empty components are rejected (`omittingEmptySubsequences: false`), repeated paths make one profile, and the name goes through `PageText.singleLine` (80 characters, no control or bidi characters) as Chromium names already did. Test: `testProfilesIniEdgeCases`.

### 527. A session file could be a device or a pipe
`readFile` / `readSmallFile` only checked the size (0 for a link to `/dev/zero`), then read until the end of a stream that has none. Both now require a regular file after following links, else `unreadable`. A permission refusal still surfaces as the read error (the file check only runs when `stat` works). Test: `testSessionFileThatIsAFolderALinkToADeviceOrHuge` (folder, link to `/dev/zero` answered within 8 s, file over the cap).

## Easel canvas (#535–#549)

### 535. `visibleRect` and `scrollWheel(_:)` are NSView API
- A canvas property named `visibleRect` silently overrode `NSView.visibleRect`, and a method `scrollWheel(_:)` that was not the event handler broke scrolling. Renamed `visibleCanvasRect` and `handleScroll(_:)`. Test: `EaselCanvasSmokeE2ETests`.

### 536. `displayIfNeeded()` draws nothing in the occluded test host
- `board.drawCount` stayed 0. Measure drawing with `board.cacheDisplay(in:to:)` into a reused bitmap (`EaselCanvasPerformanceE2ETests`).

### 537. Synthesised momentum and magnify events are not routed or located like real ones
- AppKit drops a momentum scroll event that does not belong to a gesture sequence, and a CGEvent magnify has an unreliable `locationInWindow`. Tests feed momentum straight to `board.scrollWheel(with:)`, and test pinch centring through `pinch(magnification:atWindow:)`.

### 538. A field editor under the pointer swallows scroll and pinch
- Cause: an editing text card's NSTextView handles `scrollWheel` itself. Fix: `BrowserWindow.sendEvent` routes scroll / magnify over an `EaselCardView` to the card, which hands them to the canvas. Test: `testWheelAndTrackpadScrollBothAxesIncludingMomentum`.

### 539. Test lesson: a card's `bounds` are canvas points
- `bounds.midX` of a card is in canvas coordinates once the canvas scrolls; use `frame` converted through the superview to aim a real event, or the point lands on the tool-row label.

### 540. Undo history must hold content only
- A history entry that carried the view state made scrolling look like an edit and undo jumped the view. Entries store `view = nil`; `commit` / `adopt` compare with `sameContent(as:)`.

### 541. A briefly smaller viewport lost the saved scroll
- During layout the viewport can be 0 or small; clamping then overwrote the scroll. `desiredScroll` remembers the wanted value and is restored.

### 542. The old ⇧⌘T test asserted "websites only"
- `ArchiveRetentionSmokeE2ETests` now asserts the shared `closedItems` order (archived Easels included) and that `recentlyClosedURLs` stays tabs only.

### 543. Page-only shortcuts on an Easel beeped or did nothing visible
- `showBoosts` and Site Settings need a selected tab. Boosts joined `AppCommand.selectedPageCommands`; the menu items are disabled through `PageMenuModel`.

### 544. A drag, resize or stroke cut off by leaving the Easel left a phantom card
- Cause: the mouse-up of a card drag is delivered to the card's view, which is out of the window once another tab is selected (or the window closes), so `endGesture` never ran. The canvas kept `gesture` and `liveRects`; the card's `modelFrame` stayed at the dragged position while the document still held the old one (the card sat at 720 where the document said 24), and the extent kept including the live rectangle until the next drag. An ink stroke in progress stayed in the board too.
- Fix: `EaselCanvasView.cancelGesture()` (from `viewDidMoveToWindow` with no window) drops the gesture, the live rectangles and the unfinished stroke (`EaselBoardView.cancelInk()`), stops the auto-scroll link and rebuilds the cards from the document, so a cut-off drag is undone. Test: `testATabSwitchInTheMiddleOfADragLeavesNothingTickingOrStale` (real display link, no held clock).

### 545. Zooming out below 30 % ended the edit of a note, and a note could not be edited there
- Cause: below `detailZoom` every subview of a card is hidden (a plain box), the text field included; hiding the first responder ended its edit while keys still had nowhere to go, and a click on the box did nothing. The owner's rule is "text cards editable at any zoom".
- Fix: `EaselCardView.applyDetail` keeps the field that is being edited visible (`keepsVisibleWhenSimplified`), a plain click on a simplified note shows its field and starts editing (`EaselTextCardView.clicked`), `reloadCards` keeps the field of a note being edited visible, and `controlTextDidEndEditing` puts the box back (the field editor is still attached when that is posted, hence `applyDetail(ignoringEditing: true)`). Tests: `testPinchWhileATextCardIsBeingEditedAndEditingAtTheZoomExtremes`, `testAPlainClickOnATextCardBelowThirtyPercentCanStillStartEditing`.

### 546. A Peek over an Easel left the page menu items disabled
- Cause: `updatePageMenu()` ran only on selection changes and window focus; opening or closing a Peek (a page, so the rules of a page apply) changed `hasNoPageSelected` without telling the menu bar. The keys already worked.
- Fix: `showPeek`, `expandPeek` and the Peek's dismissal call `updatePageMenu()`. Test: `testZoomKeysFollowACustomBindingAndStayWithThePeekedPageOverAnEaselAndNeverTouchTabsFromAnEasel`.

### 547. A document at the limits of Double could not be saved
- Cause: coordinates of ±1e308 make the extent's width overflow to infinity; the saved view state then held `inf`, which `JSONEncoder` refuses, so every save of that Easel would fail. Fix: `currentViewState()` returns nil when the extent or scroll is not finite (the Easel saves no view; everything else still works). Test: `testHostileDocumentsNeverBreakTheCanvas` (12 hostile documents: huge / negative / zero view blocks, zoom 0, -3, 50, 1e300, content at ±1e7, ±1e300, ±1e308, card sizes 1e12 / -4, odd stroke arrays).

### 548. Test lessons (Easel canvas QA)
- Under `continueAfterFailure = false` only the first failing assertion of a test shows: fix one, rerun, the next appears.
- A card drag whose pointer never moves more than 3 points is a click (`didDrag`), so auto-scroll never starts: drag through an interior point first.
- In draw mode a press that lands on a card moves the card, not the pen: aim ink away from cards.
- A canvas that is open on an Easel saves its own view over a document written behind its back (`workspace.updateEasel` then relaunch): write hostile documents for an Easel that no canvas has opened.
- `controlTextDidEndEditing` is posted while the field editor is still attached (`currentEditor()` is not nil yet).

## Easel canvas performance round (#549)

### 549. Refreshing a card view in place reset the press that was still being handled
- Cause: with incremental commits a card keeps its view and `configure` refreshes it from the document. The release of a drag commits the move inside `EaselCardView.mouseUp` (`endGesture` -> `moveElement` -> `documentChanged` -> `configure`), and `rebind` cleared `didDrag`; back in `mouseUp`, `if !didDrag { clicked() }` then treated the end of a drag as a click, so dragging a clip card opened its page (`EaselsSmokeE2ETests.testWebClipsOpenOrFocusTheirPage`).
- Fix: `rebind` resets the press state only when the view takes over a different element. Test: the same smoke test, `EaselLazyCardsE2ETests`.
- Related findings (not bugs): stroking thousands of Bezier paths is slow in CoreGraphics (1,500 strokes at 10 % took 260 ms in one `strokePath`, 30 ms as straight segments, so zoomed-out ink uses polylines and thinning of 1.5 px); `ScribbleTexture.checker` built a colour-conversion string key on every card draw (now a last-answers memo); `NSView.cacheDisplay` redraws every layer-backed card view, which a real window does not do on scroll, so the performance test also times the board's own `draw` (the layer-backed frame).

## Notes (#550–#564)

### 550. A paragraph's kind lives on every character, but the typing attributes carry it into the next one

- Cause: after Return in a list, the new paragraph's characters took the editor's typing attributes (body), so only the first bullet was a bullet.
- Fix: `NoteTextView.insertNewline` restyles the new paragraph (or sets `typingAttributes` for an empty trailing one) to the list kind; headings continue as body, checklist items as unchecked.
- Test: `NotesSmokeE2ETests.testBulletsNumbersAndChecklistClicks`.

### 551. Rebuilding `sidebar_items` for a new `kind` CHECK must run with foreign keys off

- Cause: dropping the old table with `foreign_keys=ON` cascades into tables that reference it (windows and their children). The v7 migration got away with a rename-first trick; v17 also adds tables, so `migrate` switches the pragma off around the pending migrations (it cannot change inside a transaction) and back on.
- Test: `AdversarialNotesE2ETests.testUpgradeFromTheSchemaBeforeNotesKeepsEverything` (a real file put back to `user_version = 16` with the v16 table shape, then opened: tab, pinned state, Easel and Spaces kept, a note works, final version equals `AereStore.schemaVersion`).

### 552. "Unreadable" was computed after the document was cached

- Cause: `NoteEditorView(document: workspace.noteDocument(id), isUnreadable: workspace.noteIsUnreadable(id))` evaluates arguments in order; `noteDocument` caches an empty document, so `noteIsUnreadable` was then always false and the notice never showed.
- Fix: ask first. Test: `testADamagedStoredNoteOpensEmptyWithANoticeAndKeepsItsBytes`.

### 553. A click on a checkbox or link in a non-key window was swallowed

- Cause: `NSTextView` does not accept the first mouse click of an inactive window, so the box / link needed two clicks (and the E2E click did nothing).
- Fix: `acceptsFirstMouse` is true in `NoteTextView`.

### 554. Test lesson: ⌘ keys must go through `driver.sendKeyEquivalent`, and undo groups close only on run-loop turns

- `window.sendEvent` of a ⌘ key does not run key equivalents (NSApplication does); use `sendKeyEquivalent` (`window.performKeyEquivalent`). Same family as #515.
- Without a run-loop turn all edits of a test sit in one undo group, so "undo" reverts everything since the typing started. Tests sleep ~80 ms before the action they undo.

### 555. `storedNote(id)` does not read `plain_text`

- The sidebar-facing reader skips the search column on purpose; tests that check the saved search text use `storedNotes()`.

### 556. The fixture base URL has no trailing slash

- `fixtureURL("")` gives `http://127.0.0.1:port` without "/", so a hostile-HTML test built `…58627page-a` and found "no link survives". Use `fixtureURL("/")` when concatenating.

### 557. The tool row did not fit a narrow card (QA)

- Cause: `NoteEditorView.layout` placed twelve 30 pt buttons on a fixed 32 pt pitch from the text column's left edge; with the page at its 300 pt minimum the last buttons (checklist, link, undo, redo) were cut off at the card's right edge.
- Fix: when the row doesn't fit, spacing and button width shrink together (pitch down to 20 pt, group gap down to 2 pt) and the row starts nearer the edge.
- Test: `AdversarialNotesQAE2ETests.testNarrowWindowToolbarFitsAndLightDarkLayoutWalk` (every button inside the editor and not overlapping, Light and Dark, with the link notice row open).

### 558. The live row title kept bidi overrides and invisible lines (QA)

- Cause: `NoteText.title(of:)` (every keystroke) and `NoteDocument.title` (what is saved) were two different filters; neither dropped bidi overrides typed or inserted directly (the clean-up only ran on paste and save), and a first line of zero-width characters or U+3000 counted as the title, so the row read empty and then changed after the save.
- Fix: one rule, `NoteDocument.titleLine`: control, bidi, zero-width and C1 characters dropped, trimmed, 120 characters, lines with nothing visible skipped. Both titles use it.
- Test: `testTitleFromOddFirstLinesIsOneCleanLine` (live and saved titles agree).

### 559. Test lessons (QA)

- Deleting a folder moves its contents out (it never deleted them); a note in a deleted folder keeps its text. Delete the note itself to delete its text and index row.
- `RTFD` with an attachment and no plain-text type pastes nothing (only `.rtf`, html and string are read); real apps also put a string on the board, so the paste test sets both. Not a hole: nothing unsafe is read.
- Real ⌘Z in the test host has no Edit menu to run it; undo is exercised through the toolbar button after an 80 ms run-loop turn (#554).

### 560. The v17 migration failed on a file that already had the notes tables (QA)

- Cause: the older downgrade tests (`AddressAutofillSmokeE2ETests`, `NotificationsSmokeE2ETests`) put a v17 file back to v11 / v12 by dropping only their own tables, so v17 ran again over existing `notes` / `notes_fts` and stopped with "table notes already exists" (store unavailable). Same family as #336.
- Fix: the notes tables, index and triggers are `IF NOT EXISTS`; the `sidebar_items` rebuild already repeats safely, so nothing is lost.
- Test: the two existing downgrade tests above (unchanged).

## Live Folders (#565–#579)

### 565. XML 1.0 forbids control characters, so a feed holding one is "damaged"
- `XMLParser` stops with an error on U+0000–U+0008, U+000B, U+000C, U+000E–U+001F (even as character references). A feed with a bell or NUL in a title is rejected as a whole (`FeedParseError.malformed`), not cleaned up.
- Item text that is legal XML but hostile (U+007F, U+0085, bidi overrides, zero-width characters) is dropped by `LiveFeedText.oneLine`.
- Test: `AdversarialLiveFoldersE2ETests` uses legal control characters for the cleaning test and asserts that illegal ones give `.malformed`.

### 566. The Live Folders migration must be `IF NOT EXISTS`
- Downgrade tests (Notifications, AddressAutofill) roll `PRAGMA user_version` back without dropping later tables, so re-running the migration hit "table already exists".
- `CREATE TABLE IF NOT EXISTS` / `CREATE INDEX IF NOT EXISTS` make the migration safe to run again. Tests never assert a literal schema version (`AereStore.schemaVersion`).

### 567. Tag stripping adds a space; entity-escaped markup stays text
- `alert(1)</script>…now` becomes `alert(1) now` because each removed tag is replaced by a space before whitespace is collapsed. `&lt;i&gt;line&lt;/i&gt;` is not markup after decoding and stays as the literal text `<i>line</i>` (titles are drawn as plain text, never as HTML).

### 568. Test lesson: the fixture feed's ETag follows its version, and `set()` bumps it
- `FixtureFeed.set(...)` increments the version, so the ETag after the first `set` is `"v2"`, not `"v1"`. Tests compare against `"\"v\(feed.version)\""`. A timer test that expected three requests in its window saw two on a loaded machine; it asserts at least two.

### 569. Test lesson: `TestDriver.findView` ignores `isHidden`
- Unread dots stay in the row and are hidden when read. Counting dots must filter on `!isHidden` (helper `dotViews(prefix:in:)`; a private `findViews(identifier:in:)` clashed with the harness extension of the same name).

### 570. A feed record whose row was closed shadowed the item's new row, so rows multiplied on every refresh
- Cause: a row dragged out of its folder into Today and then closed is deleted (the store cascades its `live_folder_items` row), but `LiveFolderModel.itemRecords` kept the record. When the feed still listed the item, a refresh made a new row and record under the same guid; `merge` builds `byGUID` from `itemRecords.values`, so which of the two records won depended on dictionary order. When the dead one won, its row lookup failed and yet another row was created (a duplicate sidebar row about every second refresh).
- Fix: `merge` first drops records of this folder whose sidebar row no longer exists.
- Test: `AdversarialLiveFoldersQAE2ETests.testAClosedRowThatWasTakenOutNeverMultipliesRowsOnLaterRefreshes` (eight refreshes, no URL twice, one stored record per guid).

### 571. Deleting a profile or Space left live-folder state and a running fetch behind
- Cause: `Workspace.deleteProfile` / Space deletion remove sidebar rows directly and never tell `LiveFolderModel` (only `deleteFolder` did). The model kept `folders` / `itemRecords`, the in-flight fetch ran on, and the launch / timer paths kept iterating stale folders.
- Fix: `LiveFolderModel.pruneStale()` (called from `Workspace.notify`) cancels and forgets folders whose sidebar row is gone, with their records.
- Test: `testDeletingTheProfileMidFetchLeavesNoModelStateAndNoRows`.

### 572. Cancelling a refresh did not cancel the request
- Cause: `FeedFetcher.fetch` awaited a `CheckedContinuation` with no cancellation handler, so a deleted folder or a shut-down workspace left the URLSession task running until the server answered or the 20 s timeout.
- Fix: `withTaskCancellationHandler` cancels the data task (also when the cancellation arrives before the task exists).
- Test: `testDeletingTheFolderMidFetchStopsTheRequestAndNothingComesBack` (server holds the answer 6 s; the fetch ends within 3 s of the delete).

### 573. An entity declaration in a UTF-16 document was not refused
- Cause: the up-front `<!ENTITY` check searches UTF-8 bytes. A UTF-16 document without a byte-order mark and with an external `SYSTEM` entity parsed successfully (the parser reports no external-entity callback while external resolution is off). Nothing was read, but the "any declaration is refused" rule did not hold.
- Fix: the check also searches the UTF-16 LE and BE byte patterns.
- Test: `testExternalEntitiesParameterEntitiesAndOtherDoctypeTricksNeverReadAnything` (BE and LE).

### 574. A Live Folder item's unread state was invisible to VoiceOver
- Cause: `TabRowView` is the accessibility element and hides its children; the dot's label never reached VoiceOver, and the row's value was only "selected" / "".
- Fix: the row's accessibility value is "selected", "unread" or "selected, unread" (`updateAccessibilityValue`).
- Test: `testRowsHaveUniqueIdsReadableValuesAndFitInLightAndDark`.

### 575. Test lessons
- `FixtureFeed.set` must be called again before a second refresh that should change something: the same version answers 304 and the "cap trims the leftover" test looked like a model bug. A 401 / 407 answer is requested at most twice per fetch (one transport retry) and never with an `Authorization` header; asserting exactly one request is too strict for URLSession.

## Capture (#580–#594)

### 580. The Command Bar ranks an open tab above a command with the same words

- A test typed "Capture Whole Page" into the Command Bar while the open tab was titled "Capture Tall 3000". The tab matched first, so Return switched to the tab and the command never ran (no card, no outcome after 30 s).
- Not a product bug (the first row is whatever the user's words match best), but a trap for tests: when the fixture title shares words with a command, run the command with `browser.run(.captureWholePage)`. "Capture Region" via the Command Bar still works (`testRegionCaptureFromTheCommandBar`) because that page is titled "Capture Blocks".

### 581. Pages of one `createPDF` are not clipped to their media box

- Whole-page capture asks WebKit for the page in slices (`createPDF` with a rect each) and draws every PDF page into one bitmap. With two slices the picture came out entirely white: the second page's white background painted over the first page, although the pages sit one above the other.
- Cause: `drawPDFPage` did not clip to the page's media box for these PDFs, so a page's fill spread over the whole bitmap.
- Fix: `CaptureImage.rasterize` clips to each page's own rect before drawing it. A one-slice page (≤ 4,096 pt) never showed it, which is why the first test (3,000 pt) passed and the 4,500 pt one did not.
- Test: `testWholePageCaptureOfATallPageIncludesTheBottom` (3,000 pt, one slice), `testAPageOverTheCapIsCutAndTheNoticeSaysSo` (20,000 pt: four slices, top and middle blocks checked), and the `CaptureImage.rasterize` call with two PDFs while debugging (a 4,500 pt page: 4,096 pt + 404 pt).

### 582. Safety limits that were not measured

- `CaptureImage.sliceHeight` (4,096 pt per `createPDF` rect) and `maxPixelSide` (16,384 px) were added while chasing #581, whose real cause was the missing clip. A 9,000 pt rect was measured fine; rects over WebKit's 14,400 pt PDF page size and bitmaps over 16,384 px were not tried. They stay as precautions, and the over-cap test pins the numbers they give (a 20,000 pt page is cut at 16,384 pt and comes out 830 × 16,384 px at scale 1).

### 583. Test fixture titles: `+` in a query string stays a `+`

- `URLComponents.queryItems` does not turn `+` into a space, so `t=Pane+One` gave a page titled "Pane+One" and the capture's title (and the suggested file name) read "Pane+One". The fixture now replaces `+` with a space itself.

### 584. The result card was too narrow for its buttons

- The first snapshot of `aere.captureCard` showed the Easel picker's "▾" overlapping "Done": 400 pt held Copy, Save…, Add to Easel, ▾ and Done with 6 pt gaps only without the picker. The card is 470 pt wide now and `testPickerAndCardLookInLightAndDarkAndTheOverlayFadesThroughAereMotion` checks that neighbouring buttons' frames don't overlap in Light and Dark (a pixel check would not have caught it).

### 585. A Peek opened (or closed) while the region picker was up left the picker over the wrong page

- Cause: the picker cancels on a selection change (`refreshSelection`), but opening or closing a Peek is not a selection change. With a Peek opened over the page, the picker stayed over the page the Peek hides (a drag would have captured that hidden page); with the Peek closed under the picker (it was over the Peek's page), the veil and the crosshair stayed over an area with no page until the next click.
- Fix: `showPeek` cancels a running picker first, and the Peek's `onDismissed` calls `cancelCaptureIfTargetChanged()` (the picker over a page that is no longer the page in front ends).
- Test: `testAPeekOpenedOrClosedWhilePickingNeverLeavesAPickerOverTheWrongPage`.

### 586. Add to Easel placed a card where another window's canvas wasn't looking

- Cause: the new card goes at the top-left of what the Easel shows. When the capturing window had no canvas for that Easel, the origin came from the Easel's saved view state, which can lag behind a canvas open in another window (scrolled, zoomed or clamped since the last save). The card landed off screen there.
- Fix: `placeClip` asks any window's live canvas for that Easel (`BrowserWindowController.easelCanvases`) before falling back to the saved scroll.
- Test: `testAnEaselOpenInAnotherWindowGetsTheClipAtAnExtremeZoomPlacedWhereItShows` (zoom 4 with a clamped scroll, 0.1 with a negative one, 2): the card's corner is inside `visibleCanvasRect` of the other window's canvas, which also follows the save.

### 587. A finished capture's bytes stayed in memory until the next capture

- Cause: `CaptureState.picture` (PNG + thumbnail, tens of MB for a tall noisy page) was kept after the card closed and after a direct Copy / Add to Easel; only the next capture replaced it.
- Fix: the picture is let go when the card closes (unless a capture is running) and right after a direct command delivered it. The Library store already has its own copy on disk.
- Test: `testAWholePageCaptureLeavesNothingBehindOnceTheCardCloses` (`browser.capture.picture` is nil after Esc; four 16,384 px captures do not pile up in the process footprint), and the 50-captures test for the direct route.

### 588. Captures were readable by other users, and a page with a huge address made a huge sidecar

- Cause: `Captures/` and its files were created with the default mode (0755 / 0644): pictures of pages (a bank page is a page) were readable by other local accounts if the home folder allowed it. And the sidecar's `sourceURL` (and the Easel clip's address) had no length bound: a 60 KB address (WebKit allows megabytes) was copied into every sidecar, which `list` decodes in full.
- Fix: the store creates `Captures/` and profile folders 0700 and sets pictures and sidecars 0600; `CaptureStore.bounded` keeps an address over 2,048 characters to its scheme, host and path (then to its origin), used for both the sidecar and the clip.
- Test: `testIncognitoWritesNothingAnywhereUnderTheStorageRootAndNormalFoldersArePrivate` (modes), `testTitlesAreCleanedLongAddressesAreBoundedAndCredentialsNeverReachTheSidecar` (a 60 KB address gives a 268-byte sidecar) and the `bounded` cases in the store test.

### 589. Test lessons

- A window opened with `openBrowserWindow()` starts on the Space's selected page and takes that tab's web view away from the first window (a web view lives in one window). A test with two windows opens the second one first and the pages after. This is how multi-window already worked, not a capture bug.
- A fixture's `primaryBaseURL` has no trailing slash: concatenating a relative path without one built a broken iframe address and the cross-origin test "failed" on a blank iframe.

## Library (#595–#609)

### 595. A Library that waits for the store opens late; one that reads in memory first does not

- Cause: the Easels / Notes lists are only in the store when archived, and the store's queue is serial: with 1,000 Easels just created, the archive read waited about 4.5 s behind their pending writes (reads queue behind writes).
- Fix: the card opens from memory (live Easels and Notes by title, Spaces, downloads) and merges the stored lists when they arrive (`library.lastOpenSeconds` vs `lastLoadSeconds`); stale answers are dropped by generation.
- Test: `LibraryPerformanceE2ETests` (`LIBRARY-METRIC`: open 10-18 ms, merge 0.1-4.5 s).

### 596. Test lessons

- `CaptureStore` keeps at most 200 captures per profile (by design): a 1,000-capture test lists 200 unless it calls `setLimits(maxCount:maxBytes:)`.
- `Workspace.restoreArchived` is asynchronous: an Easel or Note clicked in the Library is in `workspace.items` a moment later, so a test waits for it.
- `library.loadCount` is cumulative: a second open must wait for `loadCount` to pass the value from before it opened, or the test reads the first open's content.
- Motion hooks (`AereMotion.durationOverride` / `holdsClock`) are set before `relaunchSession`, as the existing blend tests do; set afterwards, the overlay was already at full opacity.
- An outside click is a point beside the card's own frame (`card.convert(card.bounds, to: nil)` plus a margin), not a corner of the overlay.

### 597. The open Library card went stale: rows acted on where an item was when the card opened, not where it is

- Cause: the card read the live Easels / Notes once at open and never listened to the workspace. Its actions picked the code path from the row's recorded place: a "live" row whose Easel was archived elsewhere (another window, ⌘W) was deleted through `deleteEasel`, which does nothing for an item that is no longer live, yet the row vanished and the notice said "Deleted" while the Easel stayed in the archive; an "archived" row restored elsewhere was deleted through `deleteArchived` (false: not archived) and clicking it said "That item is gone" about an item that was live; a live row whose item had been archived did nothing on click except close the card; a new, renamed or deleted Easel / Note / Space in another window never reached the card.
- Fix: (1) the deciding code looks at the item's state at the moment of the press: a live item (`workspace.items[id]`) is deleted / revealed through the live paths, anything else through the archive paths, and a failed restore that finds the item live selects it (`openFromLibrary`, the two delete actions). (2) `BrowserWindowController.workspaceDidChange` calls `libraryWorkspaceDidChange()`: the card compares a signature of the live Easels, Notes and Spaces (ids, titles, places, Space names; counts and colours for the Spaces list alone) with the one it was built from; a change replaces the live lists at once (a note keeps its snippet) and re-reads the stored lists through the generation-guarded reload; anything else the workspace announces (page titles, loads) costs two string compares.
- Test: `AdversarialLibraryQAE2ETests` (`testAnEaselArchivedElsewhereIsNotReportedDeletedWhileStillInTheArchive`, `testAnArchivedRowWhoseItemWasRestoredElsewhereStillOpensIt`, `testDeletingARowWhoseItemWasRestoredElsewhereDeletesTheLiveItem`, `testItemsCreatedRenamedAndDeletedWhileOpenAreFollowed`).

### 598. QA lessons (nothing broken, worth knowing)

- A second overlay replaces the first: a Peek open under ⇧⌘L is closed (its web view released), not hidden. The Command Bar over the Library closes the card and clears its capture-notice hook.
- Search words are ANDed and matched anywhere in the folded key: "item 98" over "Item 0…999" lists 20 (98, 198 … 998 and 980 … 989), not 11. Notes search only the first 400 characters of the text (the snippet read).
- A capture whose picture is missing (sidecar only) is skipped by `CaptureStore.list`; a picture without a sidecar is pruned. Neither reaches the card.
- A closed card is released: the `onClosed` / notice closures hold it weakly (`weak var` + `waitUntil` in the persistence test).

## Merge and flaky-test fixes, Easel / M14 round (#610–#619)

### 610. A test that still expected the old Easel refusal
`PrintSaveSmokeE2ETests.testPagesThatCantBeSavedShowANoticeAndWriteNothing` sent ⌘P / ⇧⌘S on a selected Easel and waited for `.refused(.easel)` with a notice. The Easel round made page keys quiet no-ops on an Easel (owner's rule), so the outcome was nil and the test failed in the full suite on the merged chain, although every class the stream ran passed. Fix: the test now checks the rule (both keys counted in `ignoredPageRequests`, `pageOutputCount` unchanged). Lesson: a behaviour change must grep for tests of the old behaviour in every class, not only the area's own.

### 611. "0 strokes" in the Easel sidebar tests
`EaselSidebarSmokeE2ETests`' draw helper read `canvas.board.bounds` right after `newEasel()`. When the layout pass hadn't run yet the board was zero-sized, every point of both drags was the same, and no stroke was recorded (`0 != 2`; about 1 in 57 runs, seen in the full suite on main and by two streams). Fix: the helper calls `window.layoutIfNeeded()` before reading the board and asserts a real size; the failure message now prints the board, the hit view and the first responder. Proof: 1 failure in 57 runs before, 0 in 96 after (`-test-iterations`).

### 612. The incognito command list is asserted exactly
`PrintSaveSmokeE2ETests.testIncognitoPrintsAndSavesWithoutRecordingHistory` compares an incognito window's `availableCommands` with an exact list. The Library stream offers "Library" in incognito (that window's downloads only) and ran neither PrintSave class, so the full suite caught it. Fix: the expected list includes `.showLibrary`. Lesson (same as #610): a new command offered in incognito must grep for `availableCommands` assertions.


## Zen-style Space swipe (#620–#625)

### 620. A start that wandered was the list's for the whole gesture
`SpaceSwipeTracker` decided once, after 8 pt on the larger axis; anything not 1.15x more horizontal than vertical at that moment was rejected until the gesture's end. Fingers settling on a trackpad drift a few points vertically, so the same hand motion worked or died at random. Now only a clearly vertical start (|y| >= 10 pt and > 2 |x|) or a gesture that reached 24 pt without turning horizontal is the list's; ambiguous starts stay open and can still claim. Synthetic population: claimed 369 -> 400 of 400. Test: `testAWanderingStartStaysOpenAndBecomesASwipe`, `testStartNoisePopulationOldAgainstNewClaimRate`.

### 621. Commit rule is Zen's, plus the old distance
Zen / Gecko: `travel/550 + 0.5 x (speed/550) >= 0.25`. 66 pt in 0.4 s used to cancel (26 % of the width, 20 pt in the last 0.12 s) and now switches. Speed is measured over the last 0.12 s divided by the time actually covered (>= 40 ms), not a fixed window, so a quick short flick is not under-estimated. Fingers resting before the lift measure 0.

### 622. (Replaced: the floor is 5 pt now) A switch by speed needs 20 pt of travel
Zen's formula has no floor, so 18 pt in four events (> 500 pt/s) switched Spaces; `AdversarialSpaceSwipeE2ETests.testReduceMotionStillFollowsTheFingers...` caught it (the Space changed under a "short drag"). `SpaceSwipeModel.minimumTravel = 20`.

### 623. (Replaced: a pull-back no longer cancels, as in Zen) Averaging hid a pull-back at lift-off
The retreat check used the 0.12 s speed: 120 pt forward then 45 pt back in 30 ms netted out as "still moving toward". It now uses the last 0.05 s (> 250 pt/s toward the start cancels). Test: `testPullingBackAtLiftOffCancels`.

### 624. Not `trackSwipeEvent`
It has to start at the `.began` event (before the direction is known), depends on the "Swipe between pages" setting, cannot be tuned and cannot be driven by synthetic events. Gecko / Zen track scroll events themselves for the same reasons. The decision is a pure model fed by scroll samples (`SpaceSwipeModel`), so the real app and the tests run the same code.

### 625. Momentum that never ends
`swallowsMomentum` stayed set until a momentum END event; a lost end ate momentum events for good (until the next `began`). Momentum events later than 2 s after the gesture ended are now not swallowed and clear the flag. Test: `testMomentumAfterTheFlickIsSwallowedOnceAndExpires`.

## Outline corners during resize (#635-#640)

### 635. The "frozen" edge strips were redrawn on every frame anyway
AppKit sets `needsDisplay` on a layer-backed view's layer when its size changes, even with `layerContentsRedrawPolicy = .onSetNeedsDisplay` (probe: `needsDisplay` false before the first step, true after every size change). #467's `isFrozen` only stopped our own `redraw()` calls, so the card outline was drawn again at every intermediate size on screen. Fix: strips build their own `CGImage` in `updateLayer` (only when dirty) and slice it with `contentsCenter`. Lesson: count real pictures (`layerPictureCount`), not `redraw()` requests.

### 636. A rough box is not the same drawing at another size
`roughRoundedRect` placed the pen start, closing overlap, second pass and wobble phase from the perimeter, so every size moved them (hooks and double lines at different places per frame). `anchored: true` measures all of it from a corner. Use it for anything that is redrawn while it changes size.

### 637. cacheDisplay and CALayer.render hide stretched pictures
In a view with `wantsUpdateLayer`, `cacheDisplay` renders the layer; `CALayer.render(in:)` shows the layer's picture. To compare with "what a redraw would draw" call the artwork directly (`EdgeStripsView.drawFresh`).

### 638. Mismatch fractions are blind to a stretched arc
A 28 % stretched corner arc is under 4 % of a corner square's ink, so a "fraction of ink not near fresh ink" check passes. Compare the corner's ink count with the first frame (stretching changes it by 20-40 px).

### 639. Stash-testing old code needs touched files
After `git stash` of the sources the incremental build linked stale objects (undefined `EdgeStripsView.init` symbols). Touch every source file before the old-code run.

### 640. Debounced settle, not per-frame redraw
A sliced strip is redrawn when its size has been still for 0.12 s, at the end of a transition and at the end of a live resize; a size change alone never draws.

## Outline corners QA (#641-#644)

### 641. A nine-slice stretches a checker
The first fix sliced the card's checker shadow like the outline. Along the bottom shadow the 1.5 pt squares are the artwork, so stretching the middle changes their period for the whole move: at 25 % of a collapse the shadow had 550 colour changes along a row where a fresh drawing has 675 (3.7 % of the shadow's pixels differ), then popped at the settle. Only artwork whose middles are plain lines may be sliced. `cardEdges` has no `cornerExtent` now and is redrawn at every size (0.77 ms per frame in Debug for its four strips); the rough outline stays sliced. The number of colour changes along a row is the test that sees a stretched pattern (a pixel diff at 1 px tolerance hides it).

### 642. Swapping a layer's picture must not animate
Inside `NSAnimationContext` with `allowsImplicitAnimation` (any layout animation), setting `layer.contentsCenter` left an animation on the strip's layer (`animationKeys` listed `contentsCenter`). A strip that cross-fades or slides its picture would show the old and new drawing together. `updateLayer` now sets `contents`, `contentsCenter`, `contentsScale` and `contentsGravity` inside a `CATransaction` with actions disabled.

### 643. Every rough box that changes width has the same problem
The pen's tail, second pass and wobble moved with the width in every `ScribbleCardPainter` card; the ones whose width follows the sidebar are the tab rows (drag the sidebar edge and every row's outline re-rolls). `drawCard(..., anchored:)` takes the anchored pen and the tab row passes `true`. Cards that never change size while visible (overlay cards, toasts, find bar) keep the old pen.

### 644. Sliced middles pop by a sub-pixel at the settle
Measured on a collapse (2x): the shown (stretched) outline against a fresh drawing at the same size differs in 3,000-5,500 px of 32,000 inked px exactly, but only 95-115 px (0.3 %) are more than 1 px away from fresh ink: the wobble of the middles (at most about 1 pt) re-forms at the settle. Not worth a different pen; it is far below the hooks that were reported.

## Separate profiles (#645–#659)

### 645. The owner could only ever find "Personal": a second profile was five clicks away and the + did not say so
- Cause: the sidebar's + (`aere.newSpaceButton`) only made a Space. A profile could be made one way: footer pill → "Manage Profiles…" → type a name into a field at the bottom of the manager → "Add Profile". The Space editor listed the profiles as chips, but with one profile there was nothing to pick. Nothing was broken (the model, one `WKWebsiteDataStore(forIdentifier:)` per profile, and the switch worked); it was not findable.
- Fix: the + opens `aere.newMenuCard` ("New Space" `aere.menu.newSpace`, "New Profile…" `aere.menu.newProfile`); the pill's card has "New Profile…" (`aere.switcherNewProfileButton`); Command Bar / Tools menu "New Profile" (`AppCommand.newProfile`); all open `aere.newProfileCard`.
- Test: `SeparateProfilesSmokeE2ETests` (5).

### 646. A profile made in the manager had no Space, so nothing showed it until you chose it
- Cause: `Workspace.createProfile` made only the profile; `switchToProfile` created a Space lazily when you chose it.
- Fix: `Workspace.createProfileWithSpace(name:)` (profile + a Space named after it, paper theme); the card and the manager both use it, the card switches the window to the Space.

### 647. The Downloads card and the Library listed every persistent profile's downloads
- Cause: the filter was "not private" for normal windows. A file downloaded in Work (name, source address) showed in Personal's Downloads card and Library; `DownloadItem.profile` was recorded but never compared. A deleted profile's entries stayed in the list.
- Fix: `BrowserWindowController.listsDownload(_:)` (the profile of the Space in front; an item with no profile shows everywhere) is used by both; `deleteProfile` calls `downloads.discardItems(ofProfiles:)`.
- Test: `testDownloadsListsAreSeparate`, `testDeletingAProfile…`.

### 648. ⇧⌘T reopened one profile's tab, Easel or note into whichever profile was in front
- Cause: the window's closed-items stack held plain values; `reopen` opened a `.tab(url:)` in the current Space (the page, its history and cookies then belonged to the other profile) and restored an archived Easel / note into the current Space. For a note `restoreNote` even re-bound the stored note to the new profile (`rebindNote`).
- Fix: each entry remembers the profile it was closed in (`ClosedItemsStack.push(_:profileID:)`, `pop(profileID:)`); ⇧⌘T takes the newest entry of the profile in front and leaves the others for when you are back. `restoreNote` refuses another profile's note like an Easel (`record.profileID == space.profileID`).
- Tests changed on purpose: `AdversarialEaselCanvasQAE2ETests.testReopeningAnEaselArchivedUnderAnotherProfile…` (the entry now waits for its profile, then ⇧⌘T brings it back there); new `testReopenClosedItemOnlyReopensWhatTheProfileInFrontClosed`, `testArchiveIsSeparate…`.

### 649. The Command Bar suggested tabs of other profiles' Spaces
- Cause: `commandBarEntries()` appended the tabs and pinned tabs of every other Space "after this Space's", whatever their profile (titles and addresses of Work's tabs in Personal's bar; choosing one switched profile).
- Fix: only Spaces of the current profile. Spaces of every profile stay reachable by name ("Switch to Space").
- Test changed on purpose: `ScenarioWorkflowsE2ETests.testMultiProfileResearchDay` (Personal's ⌘T no longer finds Work's tab; Work's does); new `testCommandBarNeverSuggestsAnotherProfilesTabs…`.

### 650. An import made its Spaces in the first profile but its history in the target Space's profile
- Fix: `importSpaces(_:profileID:)`; the onboarding importer passes the target Space's profile.

### 651. Removing an extension left its storage with the profile's extension controller, and the controller outlived the profile
- Cause: unloading a context keeps its data (`chrome.storage`…) in the controller's persistent configuration (identified by the profile's data store id); `deleteProfile` never dropped the controller, which also holds a reference to the profile's `WKWebsiteDataStore` (WebKit refuses to remove a store that is still referenced).
- Fix: `.removed` fetches the context's data record and removes it after the unload; `ExtensionRegistry.Change.profileRemoved` drops the profile's controller. Not covered by tests under the XCTest host (controllers there are non-persistent); see the doc.

### 652. (Test) A second page on the same origin never fetched its favicon
`FaviconStore` does not retry an origin whose `/favicon.ico` just failed in that profile (#M9 "not retried right away"). A test that loads `/storage-test` and then `/fav/…` on the same origin sees no icon; load the icon page on the other loopback origin (`secondary: true`).

### 653. (Test) The + no longer makes a Space by itself
`aere.newSpaceButton` opens the New menu card: tests that created a Space with one press now press `aere.menu.newSpace` afterwards (`SpacesSidebarSmoke`, `SpaceColorSmoke`).

### 654. (Test) Return in a card's field
`driver.pressReturn` does not reach a card field whose editor is not active in the test host; use `driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: field)` (what the Command Bar tests do).

## Separate profiles, QA (lessons 655–659)

### 655. Profile and Space names had no length limit and kept invisible characters
- Cause: `Workspace.validatedName` only trimmed whitespace. A 200-character name overflowed the footer pill, the switcher and the Space dots; a name with U+202E (right-to-left override) or zero-width characters reordered / hid text around it in the pill, and a name made only of zero-width characters passed as "not empty".
- Fix: `Workspace.cleanedName` drops control characters and invisible direction / zero-width marks (the joiner U+200D inside emoji sequences stays; tabs and line breaks become spaces, runs of spaces collapse), then `nameTooLong` above 60 characters (`Workspace.maxNameLength`). `uniqueSpaceName` cleans and cuts a suggested name to 56 characters so " 2" still fits, otherwise an imported 300-character Arc Space would have failed `createSpace` silently (`importSpaces` uses `try?`). Duplicate checks already treat composed / decomposed accents and case alike (`Café`, `cafe\u{301}`, `CAFÉ`): the test pins that. Test: `testNamesAreCleanedLimitedAndUniqueAcrossCaseAndNormalization`, `testTheNamingCardRefusesLongAndSpoofedNamesAndCreatingTwiceMakesOneProfile`.

### 656. The New menu card could only be used with the mouse
- Cause: the + used to open the Space editor in one press; the card replacing it took no keyboard, so muscle memory (press + and carry on typing) hit nothing.
- Fix: `NewMenuCard` is first responder; Return / Enter = New Space, Esc and outside clicks close it (shared overlay handling). The + tooltip says "New Space or Profile". Test: `testPlusCardTakesReturnForNewSpaceAndEscapeOrAnOutsideClickClosesIt` (also Esc / outside click on the naming card create nothing).

### 657. Moving a Space to another profile stranded its Easels' pictures
- Cause: `Workspace.rebind` moved a tab's state and a note's text but Easel clip pictures live in `EaselImages/<profile id>/<easel id>/`: after the Space changed profile the Easel looked for them under the new profile's folder (broken pictures), and deleting the old profile erased them.
- Fix: `EaselImageStore.moveEasel(_:from:to:)` (on its queue) is called from `rebind`. Test: `testMovingASpaceToAnotherProfileTakesItsEaselPicturesAlong`.

### 658. (Test) A "moved" tab that kept `?set=` in its address re-created the data it was meant to leave behind
`/storage-test?set=alice` writes localStorage on every load, so a tab moved to another profile and reloaded at the same URL showed "alice" there by itself. The cookie check needs a second tab at plain `/storage-test` (`testATabMovedToAnotherProfilesSpaceLeavesItsCookiesBehind`).

### 659. (Test) "No tab of the other profile" must name the title
In a two-window test the Work window legitimately has its own "Page B" tab; asserting "no `tab:` suggestion" fails on that. Assert the other profile's title is absent.

## Instant Space switch (lessons 660-674)

### 660. The target Space's page was only woken when the slide landed
`performSwitch` (run when the slide lands) is the first place the target's selected tab was woken, and its web view was only put in a window then. A Space's selected tab is not "displayed", so after a restart it is unloaded and after 30 minutes the idle sweep unloads it again. Measured in the test host (loopback, a 1 KB page): an unloaded or hibernated target took 165-182 ms after the switch to load and report a first presentation update; a loaded hidden one 14-28 ms. A real page takes much longer. Now: woken at the swipe claim / slide start, in the card while the slide runs (`SpaceWarming.swift`, `WebViewHostContainerView.beginSpacePreview`).

### 661. A page in the window but at opacity 0 is still visible to WebKit
The preview pane is faded with `alphaValue`, never `isHidden`: `isHiddenOrHasHiddenAncestor` is what makes a web view "not visible" (throttled, not painted). Test: `testClickSlideShowsTheTargetsLivePageAtEveryFraction...` reads the preview's own snapshot at 0.2 ... 0.95.

### 662. One web view, one place
A preview must never take a web view that another window's card, a Peek or the current card shows (it would be gone from there if the slide is cancelled). `beginSpacePreview` refuses a web view that already has a window. Targets that are an Easel, a Note, a Split View member or nothing get no page preview (their page changes at landing as before).

### 663. The tab-switch crossfade would undo the preview
At landing `show(tab:)` started the 0.10 s crossfade with the old page as a ghost: the old page reappeared under the new one that had just covered it. `container.suppressNextTabBlend` is set around `performSwitch` when a preview was showing; the move from the preview pane to the card happens in one turn.

### 664. The preview's teardown order matters
`land` must tear down the sidebar preview first but end the page preview only after `performSwitch` (the web view moves by `addSubview`); ending it before leaves one frame with the card face. A cancelled slide, a deleted Space, `abort()` and the window closing end it at once (backdrop given back, web view out of the window).

### 665. Warm neighbours are exempt from the idle sweep, not from memory pressure
Without an exemption the warm tab was unloaded again 30 minutes later and the next swipe woke it from scratch. `Workspace.warmItemIDs` (neighbour selected tabs, from `WorkspaceObserver.neighbourWarmIDs`) is read by `hibernationSweep` only; `memoryPressureCandidates` is unchanged, and `warmNeighboursNow` does nothing while the pressure source reports anything but normal (else a dropped tab would be woken again within a second).

### 666. Tests must not wake tabs in other Spaces
Existing tests open `https://example.com/...` tabs in other Spaces with `load: false`; warming would load them. `SpaceWarming.isEnabled` is false under the XCTest host unless a test sets `enabledUnderTests`.


## QA of the Zen swipe and the instant switch (#626-#631, #667-#673)

### 626. The start region is decided from `.began`, never from `.mayBegin`
A real trackpad sends a `mayBegin` with zero deltas first; `SpaceSwipeTracker.sample` returns nil for it, so it is never consumed, and `handlePointerEvent` only decides at `.began` (position, overlay / Command Bar / press / drag, single-Space incognito). A `mayBegin` over the page followed by a `began` over the sidebar is the sidebar's. Test: `testMayBeginThenAZeroDeltaBeganStillStartsASwipeOverTheSidebar`.

### 627. Nothing under the pointer matters inside the sidebar frame
The window intercepts scroll events before any view, so favorites, Space dots, address pill, header buttons, mini-player and a scrolled list all start a swipe. A collapsed, hidden sidebar has no frame on screen (nothing to start from); a revealed floating one swipes and stays revealed. Tests: `testASwipeStartsOverEveryKindOfSidebarSubview`, `testSwipeOnTheFloatingSidebarKeepsItRevealed`.

### 628. The start gate did not change in the smoothness round
`git show b77a085` (M13a) and today have the same conditions; the smoothness round added `finishNow()` / `finishTransition()` at `began`. "Harder" came from the claim and commit rules (#620, #621) and from a failed swipe now visibly dragging the sidebar.

### 629. The claiming event is the expensive one
30 pinned + 30 Today tabs: 28.5 ms (sidebar preview + overlays), 39.5 ms with the neighbour page warm and attached, 48-52 ms when the claim also wakes the page (21 ms). Every other event costs < 0.1 ms. Attaching a loaded web view to the card itself is 0.7 ms. Test: `testMetricClaimEventCostWithThirtyPinnedTabs`.

### 630. A new swipe over a settling slide lands it first
`began` calls `finishNow()`, so the second swipe starts from rest even when the fingers come down on the sliding preview sidebar. Test: `testANewSwipeOverASettlingSlideLandsItAndStartsFromRest`.

### 631. A stale `SidebarView.press` would refuse every swipe
Not found in code (every row pairs `beginPress` / `endPress`) and not reproduced; untested on real hardware (a mouse-up swallowed by a menu or an app switch).

### 667. The page sliding in could be unloaded under the slide
Neither "displayed" nor warm (a dot click to a far Space), so memory pressure or the idle sweep could free it. `WorkspaceObserver.previewedItemIDs` now protects the preview's tab in `hibernationSweep`, `memoryPressureCandidates` and `unloadForMemoryPressure`. Test: `testMemoryPressureDuringASlideNeverUnloadsThePageThatIsSlidingIn`.

### 668. The preview pane took clicks and was read by VoiceOver
It was a plain `TabPaneView` holding a live web view at opacity 0...1. `TabPaneView.isPassive` makes its hit test nil and the preview pane is accessibility-hidden. Test: `testThePreviewTakesNoClicksAndIsHiddenFromAccessibility`.

### 669. The warm set is exact through every workspace change
Close, move, pin, unpin, archive, Space deletion, reselection: each leaves only ids of plain, selected tabs of the two neighbouring Spaces (<= 2). Test: `testWarmSetFollowsClosingMovingPinningArchivingAndSpaceDeletion`.

### 670. A test that holds a `WKWebsiteDataStore` keeps the profile's store "in use"
Deleting a profile then fails with "Data store is in use (by network process)", with warming on or off. Read the store's `identifier` and let go of the object.

### 671. A dialog in a hidden warm tab waits for the card
The alert's completion handler is held; the slide and landing neither answer nor drop it, and the card shows `aere.jsDialogSheet` after landing. Test: `testATargetWithADialogACrashADownloadOrABlankPage`.

### 672. Warm hidden pages stay cheap
A hidden page with a 4 ms busy timer: 0.014 / 0.067 CPU-seconds in 4 s (back-off #261 applies to warm pages). Test: `testWarmHiddenPagesKeepTheTimerBackOffAndTheirIdleCostIsPrinted`.

### 673. Auto PiP fires once for a slide that leaves a playing video
At landing, not at the claim, and not again after the neighbour warming. Test: `testAutoPictureInPictureFiresOnceForASlideThatLeavesAPlayingVideo`.

## Swipe claim cost (follow-up to #620-#631)

### 632. Build the next Space's preview before the gesture, show it at the claim
The claiming scroll event built the preview sidebar (every visible row) and two look overlays: 31-37 ms with 60 rows, 10 ms with 10 rows (test host, Debug), 54-56 ms with a loaded page. `SpaceSlideController` now keeps a stock for each side (`prepared[-1/+1]`, `SpacePreviewPreparation.swift`), built `SpaceWarming.previewPrepareDelay` (0.3 s) after the last change to the sidebar, a Space, the layout or the look. The claim is 0.4 ms (10 rows) / 0.9 ms (60 rows) / 7.4 ms with a loaded page, and the remaining cost is mostly the page. Test: `testMetricClaimEventCostBeforeAndAfter`, `testMetricClaimWithALoadedNeighbourPage`.

### 633. Moving a preview's views into the window was 5.5 ms of the claim; a stock sits in the window, hidden
First version built the stock detached and added it at the claim: building 26-30 ms went to 0, but `addSubview` of ~500 row views cost 5.5 ms (viewDidMoveToWindow on each). The stock's clip is now added (hidden, click-through, ids prefixed `preview.`) when it is built; the claim sets its frame, unhides it and adds the two overlays (0.5 ms). Cost: ~530 views and ~3.8 MB of heap per side with 60 rows (malloc +7.6 MB for both), no timers, no display links.

### 634. A stock is used only if a fresh build would be identical
`PreviewKey` (Space id / name / look / appearance, an Equatable copy of the rows, favorites, Space dots, selection, the sidebar's size and place, header inset, Easel button, window and bezel geometry, dark mode) is compared at the claim with the key of the content built right then (about 0.1-0.2 ms). A mismatch discards the stock and builds as before. Staleness therefore can't depend on a missed invalidation hook; the hooks (`reloadSidebar`, layout changes, appearance, `applyLayoutSettings`, an aborted slide) only decide when the next stock is built. Test: `testStockNeverStaleAfterContentChanges` (9 changes), `testStockNeverStaleAfterLayoutChanges` (4), each compared with a fresh build's views.

### 674. A test closure captured the workspace of the session the test relaunched
`relaunchSession` makes a new window and workspace; a closure that used the class's `workspace` from before changed the old one, the key didn't change, and "stale stock used" looked like a bug in the key. Closures in `claimAfter` take `browser.workspace`.

## Round 2 merge (review, #675–#679)

### 675. A test host without a compositor can't show what the owner filmed
The owner's video shows several corner hooks along the top edge and a double outline at the bottom-left during a collapse. The test host never composites (windows are ordered back, `cacheDisplay` / `CALayer.render` draw the model, not what WindowServer shows), so the build agent's "before" sheet shows only small shape changes, not the hooks. The fix was chosen so the hooks can't form whatever the on-screen mechanism was (re-stroked outlines at every size, a cross-faded or stretched stale picture): while the card moves the outline is one picture whose corners keep their drawn size, and pictures are swapped with actions disabled. Lesson: when a report comes from a screen recording, say which part the test host can and can't reproduce, and prefer a fix that removes the whole class of artefact.

### 676. Measure the main-thread cost of each event in a gesture, not only the decision rules
The swipe build agent tuned and tested the decision model and found no regression; QA found that the ONE event that claims the swipe cost 28–52 ms (building the next Space's preview sidebar, overlays, waking a page), i.e. a 2–3 frame stall exactly as the fingers start, while every other event cost 0.06 ms. That stall arrived with the smoothness round's preview sidebar and is the most likely reason the swipe "got worse" on real hardware. Lesson: for anything gesture-driven, print per-event cost (min / max) in a test with a realistic sidebar (60 rows) and keep expensive work off the claiming event.

### 677. Parallel streams that all append to the lessons file conflict on every rebase
Three streams appended sections at the end of this file; each rebase conflicted there and only there. Resolving by keeping both sides (a union) and re-ordering the sections by number afterwards is safe; code files merged without conflicts because the streams touched different areas (the swipe and switch streams were run in one worktree, one after the other, because both change `SpaceSlide.swift`).


## Wrap-around and full-width push (round 3, #680-#689)

### 680. One function decides what "the Space that way" is; wrapping it changed every caller at once
`BrowserWindowController.swipeTarget(_:)` was the only definition of a neighbour (swipe tracker `hasTarget`, claim wake, slide `retarget`, neighbour warming, prepared previews). Making it wrap (`(index + direction) mod count`, nil for fewer than 2 Spaces) was a four-line change that moved all of them correctly; the only code that had to learn about it was code that assumed the two sides are two different Spaces (warm set, prepared stock). With 2 Spaces `swipeTarget(1) == swipeTarget(-1)`. There is no next / previous Space command or key in the app (only "Switch to Space <name>" and the dots), so nothing else wraps; those slide by the Spaces' order, last to first from the left.

### 681. A prepared preview must not be keyed to a side
`prepared[-1/+1]` held one stock per side; with two Spaces both sides would have built the same Space twice (two copies of its sidebar, ~35 ms and a few MB). A stock is a picture of the Space, its side is only its frame in `apply`, so `prepareNeighbours` skips a side whose Space is already handled and `takePrepared` looks up by Space id (as before). Result: 2 Spaces = 1 stock serving both swipe directions (tested for both), 3+ = 2.

### 682. With two Spaces, reversing through zero flips the side; it must not rebuild
The old `retarget` tore the preview down and built it again whenever the direction changed. With wrap the other direction is the same Space: rebuilding re-parented the live web view out of and back into the card (a visible hitch) for nothing. `retarget` now sees "same Space" and only calls `container.flipSpacePush(direction:)`; `previewsBuilt` and `spacePreviewsBegun` stay unchanged (asserted).

### 683. Push the card by frame origins, one card width apart, on whole backing pixels
The incoming pane and the leaving content (page pane, Split View, Easel / Note view) are moved by `frame.origin.x` only: `outgoing = -d * W * p`, `incoming = outgoing + d * W`, `outgoing` rounded to the backing scale (`WebViewHostContainerView.pushOffsets`). The two are always exactly W apart, so there is no seam or overlap at any p and no half-pixel shimmer; sizes never change, so WebKit never lays a page out again (`contentFrameChangeCount` unchanged across 30 frames, asserted). `layoutCard()` applies the same offsets, so a layout pass in the middle of a push does not snap anything back.

### 684. Land with the target covering the card, then put the leaving content back
`land()` used to call `performSwitch` while the new page was still in the preview pane; with the leaving content offset by a full card width, `show(tab:)` put the web view into a `primaryPane` that sat outside the card. `coverCardForLanding()` runs first: the preview pane fills the card (opaque card face), the leaving content returns to rest behind it, and only then the switch moves the web view in and `endSpacePreview` hides the pane, all in one turn (no second fade: `suppressNextTabBlend` stays set).

### 685. Gearing: the sidebar is 1:1 with the fingers, the card follows the same progress (superseded by #690: the card is 1:1 too)
One progress p = finger travel / sidebar width drives the sidebar contents, the sidebar preview, the colour overlays and the card, so everything arrives together and the commit rules (28 % of the width, at most 90 pt, flick) stay in points. The card therefore moves card-width / sidebar-width (about 3-4x on a 1000 pt card) as fast as the fingers; a 90 pt commit shows the page 36 % across and the settle finishes it. Chosen over progress = travel / card width, which would make the sidebar, the thing under the fingers, crawl.

### 686. Pages that cannot be pushed still get a face
Easel, Note, Split View, the start page, an empty Space and a tab whose web view is in another window or not loaded have no live page to bring in. The preview pane always exists during a push and is opaque card paper (`AereTheme.Swatch.card`, 255/253/248 light), so the incoming side is the card's own face, never white or empty; at landing the real view appears in the same turn. Building a second Easel canvas / Note editor / split for the target was rejected: two live editors of one document would both save. The push is part of the live-preview feature, so under the XCTest host it only runs with `SpaceWarming.enabledUnderTests` (as before, other suites are untouched).

### 687. A test that composes web view snapshots needs every page loaded
The first non-page-target test saw 9 white pixels: the current Space's tab was created with `load: false`, so the leaving page was an empty web view. A "no white in the card" check is only meaningful when every web view that can be on screen has painted.

### 688. Tests that encoded "the ends rubber-band" were about three Spaces, not the rubber band
Eight existing tests (list in the doc) asserted a quarter-travel rubber band, an empty `prepared[-1]`, or clamped rapid-swipe arithmetic with three Spaces. They are now wrap assertions, and the rubber band is tested where it still exists: a window with one Space.

### 689. Every neighbour assumption of the form "two Spaces away is not a neighbour" needs four Spaces
With wrap, in three Spaces every other Space is a neighbour, so a test for "a far Space reached by a dot click is not warm" has to use four (`AdversarialInstantSwitchQAE2ETests.testMemoryPressureDuringASlide...`).

## Where a Space swipe may start, 1:1 card (round 3 follow-up, #690-#694)

### 690. (Replaced by Zen's damped follow) "Follows the fingers 1:1" has to be true of the card, not only of the sidebar
24d0501 drove the card with p = finger travel / sidebar width, so on a 1000 pt card next to a 252 pt sidebar the page moved about 4x as far as the fingers (a 90 pt commit pull showed the page 36 % across). Now the card's contents move exactly the points the fingers moved (`SpaceSlideController.cardProgress(forSidebar:)`: travel / card width, clamped at 1), the same number of points as the sidebar's contents. On release the settle moves the sidebar's |p| from where it was to 1 (or 0) while the card goes linearly from where it was to 1 (or 0) (`cardMap`), so both land in the same frame; a click / command slide starts at p = 0 and 0 on both, so it is the old full push. The commit rules stayed in points.

### 691. A swipe start region is decided at `.began`, from the event's place, by "not over the page card"
`swipeStartRegion(at:)`: header, sidebar column (docked, or floating while revealed), then everything of the window outside the page card's settled rect (`BrowserRootView.settledCardRect`, the card without its checker shadow, as the layout will settle): the outer edge, which with the sidebar collapsed on the sidebar's side is reported as `edgeStrip`. Defining the page as the card, instead of listing the allowed places, means the Split View panes, the Easel canvas, the Note editor, the find bar and the notices laid over the card are all the page without any of them being named. In Aere's layout the header is inside the sidebar column in every layout (docked, floating, left, right), so there is no separate bar above the card.

### 692. A prepared stock must not depend on where the sidebar is, only on what it shows
`PreviewKey` held `sidebar.frame.origin`; a floating sidebar hidden is 8 + width + shadow points off the window and revealed it is not, so a stock built hidden failed the key check at the claim and was rebuilt in the scroll event (34.7 ms with 60 rows, measured in `SWIPE-CLAIM-METRIC edge-revealed`), and every reveal / hide scheduled two new stocks through `lastPreviewGeometry`. What the origin really changed was the look overlays' `canvas` / `phase` (the blend lines up with the window), which are not drawn until first shown. They are now two assignments at the claim (`SpaceLookOverlayView.realign`); the key holds sizes only. Side effect, deliberate: a stock built for a left sidebar is also used after the sidebar moved to the right (`SwipeClaimCost.testStockNeverStaleAfterLayoutChanges` now expects the stock to be used and checks the overlay is aligned).

### 693. A reveal during a swipe lands the swipe; a hide during a swipe pulls the sidebar from under it
`setSidebarRevealed` calls `onWillChangeSidebar`, which cancels a tracking swipe and finishes the slide, and the hide timer fires 0.35 s after the pointer left. For the swipe: `FloatingSidebarController.pointerMoved` does not reveal while `isSpaceSwipeActive()` (tracking or sliding), and `fireHide` re-arms itself instead of hiding while it is. The swipe itself never reveals or hides anything: from the edge strip with the sidebar hidden the card and the bezel move and the sidebar's preview slides off-screen with it; from the revealed sidebar it stays up and goes 0.35 s after the swipe has settled.

### 694. Test the page side by what the page received, not only by what Aere declined
For every page-card start the test asserts three things: the tracker used none of the events (`claimedEvents` unchanged), the Space did not change, and the page got them (a `wheel` listener's `deltaX` sum and `scrollX` change in the web view; an Easel's `scroll` changes). WebKit's back / forward swipe itself is not driven by synthetic events in the test host, so "not swallowed" is proved by the wheel events reaching the page, not by the history changing.


## QA of the wrap-around, full-width push and start regions (round 3 QA, #695-#698)

### 695. A settle keyed to the sidebar's progress cannot carry a card that has further to go
`SpaceSlideController.settle` took its distance from the sidebar's progress p (clamped at 1 at the sidebar's 252 pt) and mapped the card linearly from p, so a pull past 252 pt had two faults. While the fingers were down the card stopped at 252 pt (30 % of an 830 pt card) while they went on; and on release p was already 1, `remaining` was 0 (`> 0.002` guard), so the slide landed in the same turn and the card jumped from 252 pt to the full width in one frame. Any ordinary long swipe (a trackpad swipe is 400-900 pt of scroll deltas) hit it. Now the card follows the fingers' own travel (`SpaceSwipeTracker.travel`, unclamped, clamped to the card width by the card), and a settle's distance is the larger of the sidebar's and the card's; the card is keyed by the animation's eased fraction (`cardMap = (c0, c1)`), so sidebar and card still arrive in the same frame. Tests: `testLongPullsSettleOverTheirWholeDistanceBothWays` (release and cancel both settle, `.settling` after release, card moves in the first frames), `testAHugePullIsClampedToTheCardsWidth` (was 252 of 830).

### 696. WebKit's colour behind a page that has not painted is a dark grey in Light and Dark alike
A target Space woken by the push itself (a swipe within 1 s of a switch, before neighbour warming, or a click on a far dot) is a web view that is still loading. `beginBackdrop()` copied its `underPageBackgroundColor`, which measured (30, 30, 30) for a never-painted view in Light and in Dark: a dark band on a light card until the first paint. Now a view that is loading or has no URL gets the target's face colour behind it (`beginBackdrop(fallback:)`); a painted page still gets its own colour. Measured in `testAColdTargetNeverShowsWhiteInTheCardInEitherAppearance` (`PUSH-QA-COLD`: Light behind = (255, 253, 248), Dark = (29, 29, 27); before (30, 30, 30) both). A snapshot of an unpainted web view is blank, so that test reads the colour WebKit would draw (`_backgroundColor`) instead of composing pixels.

### 697. "The blank face is the card colour" was not true for an Easel or the start page
An Easel's canvas and the start page are drawn on the paper colour (247, 245, 239 light; 20, 20, 19 dark), the card is 255, 253, 248 / 29, 29, 27. The blank face that came in was always the card, so landing on an Easel or an empty Space stepped 8 levels in Light and 9 in Dark at the moment the real view appeared (`PUSH-QA-LANDING`: before (255,253,247) after (247,245,239)). The face is now chosen per target (`beginSpacePush(face:)`): paper for an Easel and for a Space with nothing in it, card for a Note, a Split View and a tab that cannot be pushed. A Space's own colour (and its Light / Dark mode) never reaches the card, so it is not part of the face (`testASpacesOwnColourNeverTintsTheIncomingCardFace`).

### 698. Measure the landing frame against the frame after it
Pushing only proves the middle of a transition. `testBlankFacesMatchTheCardInLightAndDarkAndThroughLanding` samples the card's corner at progress 0.999 and again after the switch, in both appearances, for Split View / Easel / Note / start page, and fails on a step above 5 levels (it found #697). The Split View target is the one exception it prints: its real panes' pages (green in the test) appear at landing over the paper face, because their web views were not pushed then (they are since 2026-12-17, see zen-space-swipe.md, "The push").

## Round 3 merge (review, #699)

### 699. "Follows the fingers 1:1" has to be checked in points, per element
The first push mapped the card to the sidebar's progress (finger travel / sidebar width), so the card ran 3–4× the finger speed; the review changed it to the fingers' own travel, and QA then found the card froze at 252 pt (the sidebar's width) on long pulls and jumped at release because the settle was still keyed to the sidebar's progress. Lesson: when two surfaces of different sizes follow one gesture, test each one's offset against the finger travel in points at several travels (short, longer than the smaller surface, longer than the larger), and the settle against each one's remaining distance.

## M16a AI foundation (#700–#714)

### 700. `NSTextField` always reports its text as its accessibility value
`setAccessibilityValue` on a label is ignored for reads through `accessibilityValue()` (it returns `stringValue`), and the `override func accessibilityValue()` form does not compile on an `NSTextField` subclass. A status line that needs a machine-readable code for tests keeps it in `accessibilityHelp` (`aere.settings.ai.status`).

### 701. Debug builds keep the code in `*.debug.dylib`
A test that scans the built executable for a string finds nothing in Debug because the app target's code lives in `Aere Browser Dev.debug.dylib` next to a stub. Scan the executable and every `*.dylib` in its folder, and assert a known string (`SystemLanguageModel`) is found so an empty scan can't pass.

### 702. Script build phases in the JSON project need `"kind": "script"`, and the sandbox off
`xcprojformatter` rejects `"build-phase": "script"`; the object is `{ "kind": "script", "name": …, "run-on-every-build": true, "shell": "/bin/sh", "script": … }`. Xcode's user-script sandbox blocked reading the repo (`Operation not permitted`) until the app target got `ENABLE_USER_SCRIPT_SANDBOXING = NO`. `run-on-every-build` removes the "no outputs" warning. The formatter rewrites the file into multi-line form, so scripted edits must match that form.

### 703. A guard that greps sources flags your own comments
The first `ai-guard.sh` run failed on comments that spelled the forbidden names. Describe them ("Apple's server-side model", "the command-line tool") and keep the exact strings out of the AI sources.

### 704. Observation `onChange` fires before the value changes
Re-arming `withObservationTracking` and reading the model's availability inside the callback returns the old value. Hop to the next main-actor turn (or read in the re-armed tracking closure) before publishing the new availability.

### 705. Preemption needs the original sequence number
A preempted job requeued at the back of its priority starves behind later arrivals of the same priority. `AIQueue` keeps the job's first sequence number, so it resumes before them; the answer is delivered once, from the run that finishes.

### 706. Cancelling a stream's task ends the loop without throwing
`for try await` over a cancelled FoundationModels stream just finishes. Check `Task.isCancelled` afterwards and report `.cancelled`, or a half answer is returned as a success.

### 707. Seven tabs do not fit the old settings strip
With the `ai` tab, 7 × 86 pt overflowed 540 pt. Tab width 72 clipped "Appearance" (the audits caught it: "tab title wider than its tab"). Final: tab width 78, window width 576.

### 708. Escape rules must be whitespace and case tolerant
`</data>`, `</DATA>` and `< /data >` all close a block for a lenient reader. The escape regex is `<(\s*/?\s*)data`, case-insensitive; the replacement keeps the captured text and writes `&lt;`, so tests compare lower-case output.

### 709. macOS 27 error contexts differ per case
`LanguageModelError.Timeout` has only `debugDescription` / `metadata`; other cases carry a context size or reset date. Construct each in tests from the swiftinterface, behind `#available(macOS 27.0, *)`.

## M16b Tidy Tabs (#710, #711, #715–#729)

### 710. A page that finishes loading must not throw a tidy away
The run compared every candidate's line (title and host) before and after the model worked, so a tab whose title changed (a page finishing its load, an unread count in the title) discarded a plan that was still structurally valid, often. The ids and the Today structure stamp are the check now; titles and hosts may change.

### 711. A selected tab can hide in a collapsed Today folder
Closing the selected tab (or ⌃Tab, ⌘1…9) can pick a neighbour inside a collapsed Today folder, which then is selected with no visible row. `selectTab` opens the folder first.

### 715. A window undo manager without automatic groups breaks text fields
Returning an `UndoManager` with `groupsByEvent = false` from `windowWillReturnUndoManager` made every field editor crash its undo registration ("must begin a group before registering undo"). Return it only while a tidy can be undone / redone, else nil.

### 716. The on-device model never answers the mod's schema strictly
Complete-partition answers had 0/5 strict validity on the mod's own 16-tab sets (duplicate ids, a tab in two groups, "Other" buckets, one group holding most ids). A repair step (drop unknown / duplicate ids, catch-all names, runaway groups) is needed; the strict validator stays as the first try.

### 717. Groups-only schema beats the full partition
Asking only for groups and computing the ungrouped tabs in code was faster and had the better 30-tab F1 (0.50 vs 0.41); equal on 16 tabs. One-topic-per-tab fails: labels are too specific to match.

### 718. A strict answer can still be wrong
A valid answer with an "Ungrouped" group passed strict validation. Catch-all and runaway groups now send even a strict answer through repair.

### 719. The merge pass must see groups only
Showing loose tabs to the merge pass made the model invent groups from them. Merge works on group units; a failed merge keeps the parts; same names are coalesced in code.

### 720. Big sets give pairs
At 60 and 120 tabs the model finds mostly pairs (F1 about 0.27); smaller call caps did not help consistently, so the cap stays at 40 per call.

### 721. Test env vars need the TEST_RUNNER_ prefix
Opt-in real-model knobs (`TEST_RUNNER_AERE_...`) reach the host only with the prefix; stdout of a test host is not shown, so the real test appends its `M16-TIDY` lines to a file too.

### 722. A new Today header button shifts layout assertions
`EaselSidebarSmokeE2ETests` expected the Today header to fill the room freed by the Easel button; the Tidy button now takes 30 pt of it when shown.

### 723. Fix the category names first, then assign
Asking for groups directly gives batch-dependent names and a merge pass that invents groups. A cheap vocabulary call (names only), then one assignment call whose `category` is an `anyOf` over those names plus "none", gives consistent names by construction, no merge pass, and was the best quality up to 40 tabs (clear16 7/9 pairs, F1 0.67; 30 tabs 0.59 vs 0.50). Overlapping names ("model documentation" / "developer tools") split a topic: the vocabulary prompt says categories must not overlap.

### 724. A refine pass and the list form did not pay
Offering the left-over tabs the groups ("refine") added a call and no pairs (F1 0.39-0.45). Answering the assignment as one id list per category cut the time by a third but lost quality (ambiguous16 2/9, 120 tabs F1 0.14). Content-tagging use case: twice the latency, better on one set and worse on the other; left off.

### 725. Strategy per size, measured
`.auto`: vocabulary + assignment for lists that fit one call (<= 40), groups with batches and a merge pass above. At 120 tabs the latency is 25 s (vocab: 31 s), above the 20 s target, and F1 stays near 0.26 for every strategy.

### 726. Results files must append and be named per strategy
A single results file was cleared between rounds and the first round's raw lines were lost. `tidyLog` now appends to `/tmp/m16-tidy-results-<strategy>.txt`.

### 727. A new default strategy needs fake answers for its tasks
Making `.auto` the default sent the default-suite tests to `tidyVocab` / `tidyAssign`, which the fake had no answers for, and tests that script `tidyGroups` no longer hit that task. The fake answers both new tasks; the existing tests pin `TidyTabsWindowState.defaultStrategy = .groups` and reset it in tearDown.

### 728. NSWindow never asks the delegate for the undo manager once it has made its own
`windowWillReturnUndoManager` is not a way to offer a manager later: the Edit menu asks `window.undoManager` long before any tidy exists, the window keeps the manager it made, and the delegate method (which does return the tidy's manager when called directly) is never consulted again. So Edit ▸ Undo / ⌘Z never undid a tidy (the first test only called the delegate method by hand), and the #715 guard protected nothing. `BrowserWindow` now overrides `undoManager` (the tidy's manager only while a tidy can be undone and the first responder is neither a text editor nor a web view), and handles `undo:` / `redo:` and their menu validation itself because NSWindow's own handler uses its private manager. A test of "Edit ▸ Undo" must go through `win.tryToPerform(#selector undo:)`, never through the delegate method.

### 729. removeAllActions inside an undo raises
Undoing a stale tidy through the manager (⌘Z after the user changed Today) cleared the manager from inside its own undo: "endUndoGrouping called with no matching begin". The action is already off the stack there; only the notice's button path needs the clean-up. It also left the spent action on the stack after a successful button undo, so Edit ▸ Undo stayed on and did nothing.


## M16c Summarise Page and Ask (#730–#744)

### 712. "Rendered" is not "visible": opacity, font-size 0, off-page and clipped text reached the model
The extraction only skipped `display:none` / `visibility:hidden` / `aria-hidden`, so `opacity:0`, `font-size:0`, text pushed off the left/top edge (`left:-9999px`, `text-indent:-9999px`), zero-size `overflow:hidden` boxes, the "screen reader only" 1 px pattern and the body of a closed `<details>` all went into the prompt, where a page can hide instructions for the model that the person never sees. Reader's `innerText` has the same hole inside an article. One shared set of helpers (`ReaderExtraction.visibilityHelpers`, element ancestors memoised, text nodes checked by `Range.getClientRects` against the page's origin) now decides what Reader and the AI text read, node by node, so a hidden `<span>` inside a visible paragraph is dropped too. Not covered (no reliable CSS signal): text the same colour as its background, text covered by another element.

### 713. A run must follow what makes it allowed, and an answer must follow its page
(a) Turning the AI switch or a feature switch off, or the model becoming unavailable, left a running summary / question streaming (the foundation only re-checks a request when it starts): both sessions now listen to `AIService.statusDidChangeNotification`, cancel and show the foundation's notice. (b) An Ask answer stayed under the find bar after the tab navigated to another page (only a tab *switch* ended it); the session now watches the asked tab's address like the Summary card. (c) A long answer in a window at its minimum size overflowed the Ask card (`height(forWidth:)` was clamped by the window but the children kept their full height): the answer is now cut with "…" to the room under the find bar (`AskCardView.heightLimit`). (d) A quote that crosses a paragraph is stored with the page's line break in it, which `WKWebView.find` can never match: the chip now tries the quote with spaces, its first line, then the first 60 characters of those, before it says "not on the page now".

### 730. The on-device model answers an array of strings with `[""]`
`@Guide .maximumCount(3) var quotes: [String]` came back as `[""]` in every real run, whatever the description said (then every found answer was "ungrounded"). Three plain `String` fields (`quote`, `secondQuote`, `thirdQuote`, with `quotes` computed from them) are filled with copied sentences. Check a guided shape against the real model once (`RealPageAIE2ETests`) before building on it; the fake accepts anything.

### 731. Field order is generation order
With `answer` last the real model stopped after `quotes` and omitted `answer` ("GeneratedContent does not contain a property 'answer'", seen as `.malformedOutput`). The order that works: `found`, `answer`, then the quotes.

### 732. A long copy instruction can overrun the answer budget
"Copy whole sentences" made the model start quoting the page; the answer budget (380 tokens) ended mid-JSON. Keep the quote fields to single sentences and say "for example the sentence that mentions the number asked about".

### 733. The real model paraphrases its first quote now and then
It answered "The Alder Street Garden has forty raised beds…" while the page says "The community garden on Alder Street has forty raised beds…". The grounding check drops that quote and keeps the matching ones (2 of 3 here). The answer text is the model's wording; only the chips are guaranteed to be the page's words. A found answer with no matching quote shows no answer text at all.

### 734. `</data>` in a fixture's HTML never reaches the text
The HTML parser drops an unknown end tag, so an injection page with a literal `</data>` has no such text. Write `&lt;/data&gt;` so the text node holds the characters.

### 735. A "foreign address" test needs an address the page doesn't have
The injection fixture itself names `evil.example`, so a summary naming it is not foreign. The test uses `attacker.example.net`.

### 736. A Peek owns the window's one overlay slot
`rootView.presentOverlay` replaces the Peek's card. With a Peek open the Summary is a second `OverlayView` (`aere.summaryBackdrop`) added above it; `dismissSummaryCard` removes whichever is up and calls `overlayDidDismiss` once.

### 737. Summaries stream free "- " lines, not a guided shape
Guided output arrives as one value; free text streams, so bullets appear as they are written and Stop keeps what arrived. Ask is guided because its quotes must be checked in code.

### 738. The cache key includes the tab id
Per (tab, address, text hash). The same address in two tabs is two entries, and a changed page (new hash) never serves an old summary. 16 entries per window, dropped with the window.

### 739. Fake defaults per task keep older tests intact
Existing tests expect "Fake summary answer." for `.summary`. The page features use their own tasks (`pageSummary`, `pageAnswer`) whose default fake output is built from the prompt's blocks.

### 740. Typing into a field programmatically doesn't call `controlTextDidChange`
The Ask hint follows `controlTextDidChange`; tests set `stringValue` and post the notification (`bar.controlTextDidChange(…)`). Return is a real key through `pressReturn`, with the field editor's string set too.

### 741. Notice values read `unavailable.<code>`
`aere.aiNotice`'s accessibility value for a refusal is `unavailable.turnedOff`, `unavailable.featureOff`, `unavailable.incognito`; other failures have their own code.

### 742. A quote can span elements the page's find can't join
The chip first searches the whole quote with `WKWebView.find`; a quote over 60 characters that fails is retried with its first 60, and the chip is marked "not on the page now" only when both fail.

### 743. CJK and dense text decide the chunk size
At context 4096 a 500-paragraph Chinese page is chunked by `AITokenBudget` (1 token per character) and every request's estimate stays inside the window; the English estimate would overshoot by about 3×.

### 744. Closing the find bar must end the Ask session, not just hide the bar
`closeFind` ends the session (the request is cancelled and counted), clears the card and turns Ask mode off; a new bar starts with no history.

## M16d Link previews, Ask rows and history index (#745–#759)

### 714. A wait that means "stayed on the page" ends when the page leaves the screen
`HistoryVectorIndex.cancelDwell` existed and nothing called it: the 20 s wait only checked that the tab was selected when it ended, so switching away at 19 s and back at 19.5 s indexed the page text as if it had been read for 20 s. `Workspace.reconcileHistoryDwells()` (from `refreshSelection` and `notify`) now ends the wait of every tab that isn't displayed, and a page that finished loading in a background tab starts none. The same QA pass found that the "at most 200 backfilled pages" cap counts the page just visited, that a page's own title can be megabytes (an unclosed `<title>`) and starved the model's input budget (capped at 300 characters), and that a card for a link stayed up when the pointer went straight to the next link; details in the feature doc's QA section.

### 745. A preview fetch must check the address three times
`LinkSafety.refusal(for:)` looks at the written address, `resolvesToPublicAddresses` resolves the name and refuses it if any answer is non-public, and `didFinishCollecting` checks the address the connection really used. Each redirect repeats the first two checks. Decimal (`2130706433`) and hex (`0x7f.0.0.1`) hosts go through `inet_aton`, so they are caught as loopback, not accepted as names.

### 746. The loopback allowance is a test-only switch with a second guard
Tests must fetch fixture pages from 127.0.0.1, which the fetcher otherwise refuses. `LinkSafety.allowLoopbackForTests(_:)` only takes effect while `XCTestConfigurationFilePath` is in the environment, and every test class turns it off in `tearDownWithError`. `AdversarialLinksAIE2ETests` checks that with the switch off the fixture server sees zero requests.

### 747. A request cap needs the connection cut, not just the buffer
Stopping at 2 MB while the server keeps sending still downloads the rest. `LinkFetcher.urlSession(_:dataTask:didReceive:)` appends the room left, sets `truncated` and cancels the task. Cancelling the calling Swift task cancels the URLSession task through `withTaskCancellationHandler`, so leaving the link hangs up at once.

### 748. Hover callbacks need the same guard as every private WebKit call
`_webView:mouseDidMoveOverElement:withFlags:userInfo:` is declared with `@objc(…)` in the UI delegate extension and reads `absoluteLinkURL` from the info only behind `responds(to:)`. Under the test host a synthetic hover can't be delivered by WebKit itself, so tests check that the selector is implemented and drive `handleLinkHover(url:flags:)`; the real delivery is untested.

### 749. ⇧ pressed after the pointer rests must still arm the preview
WebKit sends a hover when the pointer moves, not when ⇧ changes. `AereWebView.flagsChanged(with:)` forwards modifier changes to the tab, so pressing ⇧ over a link starts the 600 ms wait and releasing it cancels.

### 750. Titles and page text are data in the prompt, never instructions
The preview prompt carries the fetched title and text as `AIUntrustedBlock`s ("page title", "page text"). A fixture page that says "Ignore all previous instructions" ends up only in the rendered data section, after the label; the trusted text and instructions never contain it. The model's answer is cut to 25 words and 3 points of plain text.

### 751. A page with no readable text must not reach the model
A JavaScript-only page parses to under 160 characters. The service answers `needsPeek` before any model call; the card says "Open in Peek to see this page." Non-HTML answers (images, downloads) give the same message.

### 752. Escape a question with unreserved characters only
`SiteSearchEngine.url(for:)` percent-encodes everything but unreserved characters, so `&`, `#`, `?`, quotes, `%41` and non-ASCII text stay inside one `q` value (the test reads the query back and finds exactly one item and no fragment). Over 2,000 characters, or an address over 4,000, falls back to the provider's page and the Copy card.

### 753. Only claim a prefill where something documents it
ChatGPT (`?q=`), Claude (`/new?q=`) and Perplexity (`/search?q=`) are listed with prefill. Gemini, Copilot and Mistral have no address parameter this round could verify, so they open their page and show `aere.askAICopyCard`. A provider can be moved to the prefill list by changing one template in `AskProvider.prefillTemplate`.

### 754. A trigger on `history` removes vectors for every clear path
Clear Browsing Data ranges, Forget This Site, deleting rows and the host and range deletes all delete from `history`. Schema v19's trigger `history_vectors_ad` deletes the matching `page_vectors` row, and the profile foreign key cascades on profile delete. No clear path has its own vector code, so a new one can't forget it.

### 755. A vector for an address with no history row would outlive a clear
`upsertPageVector` inserts only when a history row exists (`INSERT … SELECT … WHERE EXISTS`). A title-only write never replaces a vector made from page text (`WHERE excluded.has_text = 1 OR page_vectors.has_text = 0`).

### 756. Mean-pooled sentence vectors are not spread out
In `RealLinksAIE2ETests` the real embedder scored an invented cycling query 0.92 against its page and 0.74 and 0.79 against two unrelated titles. A fixed minimum alone lets unrelated pages through, so the minimum is 0.8 and `HistoryVectorIndex.search` also drops anything more than 0.12 below the best hit. Tuned on one invented sample.

### 757. The tab the user stayed on is "displayed", not "the Space's selected item"
`Space.selectedItemID` isn't the window's live selection. The dwell check uses `Workspace.selectedItemIDs` (what any window displays, split panes included). Tests that opened a second tab found the first one's text indexed until this changed; they also read the first page's `has_text`, not a global counter, because the second page is indexed too.

### 758. Settings page heights are cached: new rows change the cache
`AISettingsPageView.height()` measures once. The Ask section was added inside `plan(applying:)`, so the measured height includes it; a hidden custom-address field is counted only when it shows (`!askTemplateBox.isHidden || !applying`).

### 759. Command Bar rows have two id families
Most rows are `aere.commandBarResult.<n>`; the Ask row is `aere.commandBarAskAIRow`. Tests read `commandBar.suggestions` (kind, title, `isMeaningMatch`) instead of looking up row views by index, so adding a row kind doesn't break them.

## M17 standard benchmarks, browserbench.org (#280–#289)

### 280. Asking Safari's Binary for `--version` Launched the Owner's Safari

- **What happened (M17, browserbench preparation).** To note browser versions, a shell line ran `/Applications/Safari.app/Contents/MacOS/Safari --version`. Safari has no such flag: the binary started the owner's Safari as a normal app (from the agent's shell, outside LaunchServices) and the command never returned. It ran for about two minutes, during a phase that was meant to launch no browser, until that one pid was ended with SIGTERM. Safari may treat its next launch as one after a crash (offer to reopen windows).
- **Fix.** Versions are read from files only: `CFBundleShortVersionString` / `CFBundleVersion` in each app's `Contents/Info.plist` (Python `plistlib`), and Zen's `Contents/Resources/application.ini` (`Version`) and `platform.ini` (`Milestone`, the Firefox version). `tools/bench/browserbench.py` starts browsers only through `open` with the documented arguments and never executes a browser binary itself.
- **Lesson:** a GUI app's executable is not a CLI. `--version` on it starts the app (and for Safari, the owner's profile). Read the bundle's Info.plist instead, and never execute an app binary to "ask" it something.

## Performance and dead code, 2026-12-06 (#760–#779)

How it works now and how to measure: `docs/features/m17-performance.md`.


- **#760** `ri_pkg_idle_wkups` (what `procstat.c` and the bench call idle wakeups) read 0-4/s for a host with a ticking dashboard,
  while `ri_interrupt_wkups` read 150/s; sum or print both before concluding a page is quiet.
- **#761** The bench's "10 -> 30 -> 60 -> 100 tabs" idle curve is mostly which tab was opened last (an article at 60,
  a dashboard otherwise); compare browsers at the same front page, never at the same tab count alone.
- **#762** `tools/e2e.sh` vanished from the worktree once between two runs (reappeared via `git checkout`); a missing
  script shows as `lockf: <path>: No such file or directory`, not as a test failure.
- **#763** A probe that opens its tabs in the background never shows them, and a never-shown page costs nothing hidden;
  the bench's foreground opens show each one briefly, which is what makes 99 hidden WebContent processes cost 2.5-3.6 %.
- **#764** A lazily built service must also stay unbuilt-and-quiet after `shutDown()`: any late read of `status` / `engine` re-ran the build and started a power source and watcher nothing would stop.
- **#765** `Workspace.historyIndex` is `lazy`: merely evaluating `historyIndex != nil` (or `historyIndex?.embedder`) builds it, so gate on the AI switch before touching it.
- **#766** `procstat` pids can be reused between the two idle samples; key a delta on pid AND name and treat a counter that went down as a new process.
- **#767** `plugin-container` is every Firefox / Zen helper (content, GPU, socket), so name-based process kinds overstate "content" for Zen.
- **#769** A token scan finds few real leftovers in this code base (about a dozen unreferenced members in 68k lines); the linker had already stripped them from Release, so the binary did not shrink. Measure source lines, not bytes, for this kind of work.
- **#770** `xcodebuild -quiet` prints `error: the following command failed with exit code 0 but produced no further output` several times on a good build; check the exit code and the product's timestamp, not that line.

- **#771** Dead-stripped symbols only show real dead members when the Release build is single-file (`SWIFT_COMPILATION_MODE=singlefile`); a whole-module build deletes them in the compiler first, and an optimized single-file build still lists inlined constants as dead. Never delete from that list without a token search of the app, tests and tools.
<!-- perf: #760–#768, dead-code: #769–#773, bench: #774–#777, spare: #778–#779 -->
- **#774** `ps -o comm` prints the real path of a LaunchServices-started app: an app under `/tmp` (symlink to `/private/tmp`) was never found, every Aere run failed "did not start", and because the pid was never recorded the three launched copies were never killed. Compare real paths, and make every failed start kill what `open` started.
- **#775** `?startAutomatically` is Speedometer's parameter; JetStream 3.0 starts itself only with `?startDelay=<ms>`, otherwise it waits on "Start Test" with an idle CPU, and a done-detector based on "CPU busy then idle" waits for the full timeout (25 min per browser). Give every wait a "did it ever start" check that fails in minutes.
- **#776** Vision OCR reads the decimal point of a big number as a comma ("46,8"); stripping commas as thousands separators turned 46.8 into 468.0. Parse the score by its known shape (one decimal), refuse anything else, and confirm with a second read of the enlarged number.
- **#777** A common window frame is not a common page: Safari's sidebar, Chrome's tab strip and Zen's "Little Zen" popup (own size in the `zen-little-window` xulstore entry) gave viewports from 1160x894 to 1400x954. Size the window until the page itself reports the target viewport.
- **#778** A "kill the strays" step must use the same filter as the "find my process" step: matching the executable alone (Chrome, Zen) would take an owner's own instance started in the same seconds. Anything that signals a process needs an identity only this run can have (its profile path, its `--skip-onboarding`), and ownership of a shared app (Safari) is decided at the launch, not at session start.

## Test-suite consolidation, 2026-12-06 (#780–#799)

From `docs/features/test-consolidation.md` (method and rules there; the old map is in Git).


- **#780** — **The Networking process now restarts every 30 tests inside a class, not just in class `setUp`.** One WebKit Networking process runs out of sandbox extensions after a few hundred data stores (#242). With 30–90 tests in one merged class, the restart in class `setUp` alone would come too late, and downloads would start failing part-way through the class. (`AereE2ETestCase.networkRestartInterval`)
- **#781** — **Sessions no longer wait for their data stores to be removed.** A session waited up to 3 s for WebKit to drop its stores. Now `teardownSession` / `relaunchSession` clean everything else at once (defaults suite, temp folder, in-memory passwords). Stores are swept every 30 tests and at class end, through the ledger. This was the largest single time saving. Per-class overrides that skipped the wait by hand also skipped the defaults cleanup.
- **#782** — **`scenario("<OldClass>.<oldTest> (#lessons)") { … }` names a merged test's failures.** It overrides `record(_:)`, so every failure recorded inside it is prefixed with its name (nested names are joined with " › "). A merged test's failure still names the behaviour and lesson it guards.
- **#783** — **Two merged classes with a same-named helper:** if the parameter lists differ, Swift silently picks the other overload. That sent adversarial routes to a 404. Compare the bodies, and rename per source when they differ.
- **#784** — **Scenarios of one test share the fixture server.** That includes its routes, request log and cookies. Counts must start from a baseline taken in the scenario, or the scenario must start with `resetScenarioState()`.
- **#785** — **A static hook set by one scenario leaks into the next.** Examples: a held `AereMotion` clock, `NoteEditorView.saveDelay = 30`. Reset hooks at the start of each scenario (with a `defer`) and in `tearDownWithError`.
- **#786** — **Inside a merged test:**
  - an early `return` ends only its scenario;
  - an `XCTSkip` skips every later scenario, so skippable parts stay separate tests;
  - with `continueAfterFailure = false`, a failed scenario aborts the rest.
- **#787** — **A mutation that removes one of two layered guards survives.** Examples: native check + page script; parser prefilter + delegate; press-time check + fallback. When proving a lesson is guarded, mutate every layer.
- **#788** — **A `.cancelled` / `claimed == false` assertion can't tell "rejected for good" from "not decided yet".** Feed the rest of the gesture and assert it still isn't claimed.
- **#789** — **Re-measure the base before claiming a speed-up.** Per-test durations recorded before a harness fix (#781) overstated one stream's time to win by 3×. Rerun the old classes on the current harness first.
- **#790** — **`@_optimize(speed)` does nothing in the Debug (`-Onone`) test build.** Pixel helpers over 3–4 M pixels must use vImage, `memcmp` or `memchr`, not Swift loops (187 s → 20 s). An integral image built per picture was slower than small windows around the ink pixels.
- **#791** — **Seeding thousands of sidebar items into one Space is quadratic in the app.** `placeToday` → `renumber` re-saves every sibling, and each insert notifies. The queued writes are paid again at teardown (31 s draining at 2,000 rows). Seed across Spaces unless the test measures exactly that. (Request To: app filed.)
- **#792** — **A speed edit that shortens a guard must keep one scenario on the real value.** Examples: a press delay, a cooldown. "Wait the shortened guard + 0.1 s, then press" doesn't prove the shipped value.
- **#793** — **A stored `let` in an `extension` of an `XCTestCase` doesn't compile.** Use a computed `var`, or a `static let`. Old per-class stored state (scratch folders, counters) must move to the class body and be reset per scenario.
- **#794** — **The coverage scanner reads lesson numbers as `#NNN` with three digits**, so write one-digit lessons as `#005`.
- **#795** — **A "never appears" check over an async answer needs a positive control in the same query.** An example is a row that must arrive first. A settle delay alone passes even when the query never ran.
- **#796** — **`FakeAIEngine` spreads a delay over the answer's words.** `setDelay(30 s)` with a three-word answer is 10 s per step. A test that waits for two steps waits 20 s. Use longer answers and shorter delays.
- **#797** — **A memory delta after a fixed sleep is a transient, not a leak.** Wait for the footprint to settle. Confirm a suspected leak with a long run: 12 whole-page captures in a row stayed flat.
- **#798** — **cfprefsd writes back an empty `<bundle id>.uitest.<uuid>.plist` after the test removes it.** `tools/e2e.sh` now deletes this slot's empty ones (≤ 256 bytes, an empty dictionary) after a run and prints how many are left. The harness also sweeps them every 30 tests.
- **#799** — **Merging many old tests into one hides the test count but not the time.** Session start plus teardown is ~0.06 s, so merging alone saved almost nothing. The time came from waits (#781), slow seeding (#791), `-Onone` pixel loops (#790), and fake-engine delays (#796). Profile the slow tests first.


## Sidebar inserts and capture pruning, 2026-12-06 (#800–#809)

How it works now: `docs/features/m17-performance.md`, "Saving".

- **#800** A re-numbering that saves every sibling is quadratic in the store queue, not on the main thread: `save` only enqueues, so the main-thread timer read 0 ms and the cost surfaced as a 31 s `store.close()`. Count rows written (`Workspace.itemRowsSaved`) and time the drain, not the call.
- **#801** "Dense 0…n−1" was a convention, not a requirement: every reader orders by `(sortOrder, createdAt)`. A top insert at `lowest − 1` writes one row; the three tests that assert density only run drops, moves and a restore, so those paths (anything that places at an index) keep re-numbering the container they place into.
- **#802** Telling every window on each of N inserts is N sidebar rebuilds (a row view per item): `Workspace.performBatch` notifies once. It has to be opt-in; tests and features read the sidebar right after a mutation.
- **#803** Closing a gap is the same quadratic as inserting at the top (the top row's close shifted every row). Gaps are harmless for ordering; leave them.
- **#804** `EaselRowView` / `NoteRowView.configure` set `needsLayout = true` unconditionally and it runs for every row on every rebuild, so every notification laid out every row (a text measurement each): 2.3 s of 2.9 s for 500 inserts. Mark a view for layout only when what its layout reads changed.
- **#805** A `renumber` that compares only `sortOrder` skips a row whose container changed but whose index happens to be the same (Delete Folder moves children up; a drop keeps its old index): compare container + order (`SidebarItem.placement`), stamped by `save`.
- **#806** A byte or count cap that is checked after every write needs a running total, not a scan: when a save leaves both totals inside the caps nothing can be pruned. Keep the total per profile on the queue; unknown after a delete or profile removal; a total over a cap runs the full scan, which re-reads the real numbers (so an outside delete costs one extra scan, never a wrong prune).
- **#807** `uniqueName("Easel", …)` lower-cased every taken name and probed "Easel 2", "Easel 3"… one string at a time: the Nth Easel cost O(N) string builds. Read the used numbers in one pass.
- **#808** A before/after test of persistence is stronger as a printed outline: the same script on the base commit (the app's sources stashed, a two-line shim for the new test hooks) printed a byte-identical order, which checks "same visible order" without knowing the new storage format.
- **#809** Check a tie-break column's precision before worrying about it: `created_at` is a REAL in seconds (microsecond resolution), so rows created in the same millisecond still order the same after a relaunch. The model tests for an order-changing change are cheap (0.2 s for a 40-step script with two relaunches) because a relaunch with the same storage id reloads only the SQLite file.

## Many-tab idle and browserbench fixes, 2026-12-07 (#810–#829)

Details: `docs/features/many-tab-idle.md`. #828–#829 unused.

- **#810 Select first, wake second.** `BrowserWindowController.selectTab` calls `Workspace.noteActivity` before it wakes the tab, so at that moment the tab has no web view. Bookkeeping that tracked only loaded tabs lost the first shown span, and a tab watched for a minute looked like a glance. Track a tab while it is loaded **or shown**.
- **#811 Every hibernate path must reset the count.** Hibernation by the idle sweep or memory pressure is observed only at the next event; `Workspace.hibernate` calls `BackgroundTabBudget.tabSlept` so a woken tab starts a new count whatever put it to sleep.
- **#812 A refused tab must not keep a timer spinning.** A glanced tab that has typed text or a running download refuses `checkCanSleep`; without `retryAfter` the one-shot glance timer would fire again at once. Refusals push the next look out by `max(30 s, glanceHiddenSeconds)`.
- **#813 A callback that never comes must not stop the budget.** `checkCanHibernate` answers through WebKit callbacks; a hung page would leave the "check running" flag set. The flag expires after 10 s.
- **#814 The old sweep protected less than memory pressure did.** It never asked `mayUnloadUnderPressure`, so a tab with a password / address banner (or the audio flag) could be hibernated after 30 minutes. It does now.
- **#815 Compare against the page's own defaults, never read values.** The typed-text check uses `defaultValue` / `defaultChecked` / `defaultSelected` in the aere world and returns one boolean; range and colour inputs must be skipped because their value differs from `defaultValue` with nobody typing.
- **#816 Warm neighbours count, never leave.** Evicting one would be undone by `SpaceWarming` on the next switch and would make the following Space switch slow; they stay but still count toward N.
- **#817 Only a shown tab can be "glanced at".** A tab loaded in the background and never shown has visible time 0 but is the user's preload, and costs ~nothing hidden; it is exempt from the glance rule and last in line for the budget.
- **#818 Every async question needs an expiry and an epoch.** A page whose content process stops answering would otherwise leave the glance timer unarmed; and an answer after `reset()` / rules off must not act on the world as it was.
- **#819 A sequential question chain needs a per-question expiry, not only a chain expiry.** The 10 s flag guard let a new chain start but the hung tab was again first in line. Every step in a chain that waits on a web process needs its own timeout, a retry time for the one that failed, and a token that makes its late answer harmless.
- **#820 Re-check every exemption when the answer arrives, not when the question is asked.** Selected, previewed and warm are all states that change between a request and its answer (a Space switch makes a tab warm; a click selects it). One `mayStillSleep` runs them all at the end.
- **#821 Recompute "how many" before each step of a multi-step eviction.** The first refusal because the tab became shown already changes how many tabs are over budget.
- **#822 OCR anchors must not be compared exactly.** "Details" read as "Det1ils" made every Zen Speedometer wait out its cap with the score on screen. Match the shape (length, prefix, one confusable character), not a similarity ratio: 0.7 also accepted "Retails" and "Detailed".
- **#823 A second read that returns nothing is not a disagreement.** Only a different value may reject a score; an empty confirmation falls back to a repeated read of a well-formed (decimal) value, then to the accessibility text.
- **#824 Regexes over OCR text tolerate junk after the unit** ("60fpśłąłą") but take every number from the groups.
- **#825 Gate a benchmark's ceiling as well as its floor.** Multiply at MotionMark's tile cap printed a plausible 8,325.
- **#826 Save partial results as they arrive.** A timeout in test k lost tests 1..k−1 because they lived in a local list.
- **#827 A check that compares two sizes cannot see a fixed offset.** The same-corner ink test compares 130 pt squares across widths; a start moved to a fixed 200 pt is identical at every size but sits in the stretching middle of the nine-slice. Assert where the pen's ends are, not only that they don't move.

## M16 AI extras, 2026-12-07 (#830–#859)

Details: `docs/features/m16-ai-extras.md`.

- **#830** An override whose `source` isn't the tab's `state.title` is never shown: candidates took the title from `item.title` when `state.title` was empty (a handle created before the test harness set the item's title), so the short title never appeared. Fix: the source is always `tab.state.title` (what `displayTitle` compares), empty = skipped; tests copy the item title into the state (`addTitledTabs`). Test: every run test.
- **#831** A run that changes nothing reset the previous run's Undo: `begin()` cleared the record and the start of the run removed the notice before checking. Fix: decide first, `begin()` / remove the notice only for a run that does something. Test: second scenario of `testTidyTitlesOnRealPagesWithUndoMenuAndFreshTitles`.
- **#832** Saving before a profile's file was read would overwrite it (and skipping the write lost the change when the app closed first). Fix: `finishLoad` re-saves a dirty profile after merging, `flush()` reads an unread profile first. Test: `testClosedTabAndDeletedProfileEntriesArePruned`.
- **#833** "Already tidied" skipped a tab whose rules-only override was still over 40 characters, so a later manual run never asked the model about it. Fix: an existing override is skipped only when its title fits; otherwise it is a model job whose starting point is the override's title. Test: `testAutomaticModeOnLowBatteryAppliesRulesButNeverAsksTheModel` (the on-demand run after rules-only automatic work).
- **#834** The model is shown the title AFTER the rules (no site name, no count) but its answer is checked against the ORIGINAL title as an ordered subset of words; rules only drop whole parts and counts, so the rules' result is always such a subset and the check can't refuse a legitimate cut. Test: `testModelAnswerChecks`, `testTidyTitlesOnRealPages…`.
- **#835** `aere.aiNotice`'s value is `AIService.code(failure)` ("unavailable.turnedOff"), not the reason's own code; sidebar row labels change on the next main-actor turn (ObservationLoop), so a test reads them with `waitForRow`, never straight after `undoTidyTitles()` / a menu item. Test: the refusal and menu scenarios.
- **#855** A hand-edited or damaged title file could put control / direction characters or megabytes into the sidebar, a NUL-suffixed key parsed as a valid id, and a linked `TabTitles` folder was written through. Fix: `TabTitleFile.isUsable` (non-empty, ≤ 2,000 UTF-16 units each, no control / format / separator / private-use scalars), keys must be exactly 36 bytes, `write` refuses a symlinked folder (a symlinked file is already refused on read and replaced on write). Test: `testQAHostileTitleFilesAreIgnoredOrBounded`.
- **#856** Profile bookkeeping: a tab moved to another profile (`rebind` drops its handle) kept its entry in the OLD profile's file, and a file listing another profile's tab ids applied them. Fix: `sync()` re-homes an entry whose item's profile changed (both files marked dirty), `finishLoad` skips ids of items that belong to another profile. Also the automatic mode keyed its loops by `ObjectIdentifier` of the handle (an address a later handle can reuse: the new tab would be unwatched); loops now hold the handle weakly and compare identity. Tests: `testQAForeignProfileEntriesAndMovedTabsKeepTheirTitlesInTheRightFile`, `testQAAutomaticLoopsFollowSwitchesAndHandles`.
- **#836** Stored extension handling: the model's "Kyoto temple photos.jpg" became "photosjpg" because the name was cleaned (dots removed) before its extension was cut. Fix: strip the original extension from the raw answer first. Test: `testTidyDownloadsModelNamesLongTitlesAndItsAnswerIsValidated`.
- **#837** A too-long real title fell through to address words and named a photo "Tidy" (the path's only word). Fix: a too-long title goes to the model, an address name needs ≥ 2 tokens. Tests: `…ModelNames…`, `…RulesOnlyWhenPowerIsRestricted…`.
- **#838** The rename must be proven against the file that finished, not only the path: size + modification date + inode are recorded at finish and compared right before `renamex_np(RENAME_EXCL)`; moved, deleted and appended files, Open / Show in Finder, and a row removed from the list all skip. Test: `testTidyDownloadsSkipsAFileThatMovedChangedOrWasOpenedBeforeTheRenameLands`.
- **#839** Name length was counted in characters (80), not bytes: 80 four-byte characters plus an extension passed 255 bytes, and `sanitizedFilename` then cut from the end, taking the extension (a file could lose ".exe" / ".pdf"). Fix: `DownloadNaming.filename` shortens the base by bytes and keeps the extension exactly; the tidier refuses a name still over 243 bytes. Test: `testTidyNamesKeepTheTrueExtensionAndFitTheFilesystem`.
- **#840** A burst of downloads needing the model queued one model job each without limit (deadlines then expired in the queue). Fix: `maxPendingModelJobs` = 8, the rest end `modelBusy`. Test: `testTidyDownloadsBurstKeepsModelJobsBoundedAndDoesNotRetroTidyOlderDownloads`.
- **#841** Races and swaps hold (no bug): simultaneous finishes and a running namesake give distinct names, a symlink / directory / hard link swapped in is never followed or renamed over, Keep Original never clobbers a Finder-renamed file. Tests: `…TwoFinishingTogether…`, `…NeverFollowsASymlink…`, `testKeepOriginalNameDoesNotClobber…`, `…CancelledDownloadIsNeverRenamed`, `…NFDTitle…`.
- **#842** History answers were empty when the question matched an open tab: the open tab's own History row scored 1.0 and the History index's "within 0.12 of the best" cut dropped every other page, then the tab's row was deduped away. Fix: `HistoryVectorIndex.searchScored` (no cut); the engine drops open-tab URLs first and applies the window itself. Test: `testSwitchesAndIncognito`.
- **#843** A plain History row shown by the bar hid the time-limited answer for the same page ("recipe 3 days ago" listed every recipe by meaning, so the answer was deduped away). Fix: a quiet answer replaces a plain History row of its page; only a tab / pinned / favorite row beats it. Test: `testHistoryAnswersWithTimePhrases`, `testAnswersAreNotDuplicated`.
- **#844** A 150 ms budget starved the first pass on a loaded machine (first embedding of the tab list). Vectors are written to the cache from the scoring task itself, so a pass that missed the budget still fills it for the next key; tests raise the budget except in the budget test.
- **#845** The fake embedder stems a trailing "s" before the synonym lookup ("tickets" → "ticket"), so a synonym table keyed by the plural silently misses. Key tables by the stem.
- **#846** An asleep test tab shows its host as title unless `tab.state.title` is set (the sidebar reads the handle's state, not `SidebarItem.title`).
- **#847** Answers are cleared on every keystroke (not kept for a prefix like History rows): an answer belongs to the exact text.
- **#857** QA of the Command Bar answers: (1) typing with AI off built the History index (the meaning provider touched the lazy `historyIndex` for every query) and started an answer task per key; both now check the switches first. (2) "2 days ago" stepped back 172,800 s: across a daylight-saving change that is the wrong day. (3) A time-limited question read the frecency top 20 of the text matches, so yesterday's low-ranked page was missing in a long History; windowed questions now read the newest 5,000 rows and filter. (4) `https://x.com/a?` was a question and could lead above the address row. (5) Answer scoring ran on after its keystroke was superseded (a detached task is not cancelled by its parent). (6) Raw titles (newline, bidi override, 5,000 characters) went into rows. Tests: `AIExtrasE2ETests+QA.swift`.
- **#848** A second overlay above the Peek had its own backdrop, anchor and Esc path (`peekOverlay`) beside the Peek's: three places had to agree on who closes first and what survives a Peek replace. Fix: the Peek card owns the panel (`showSummary` / `hideSummary`); one `dismissSummaryCard()` branch; Esc asks `isSummaryInPeek` first. Test: `testSummaryInsideThePeekCard` (Esc closes panel, Peek stays).
- **#849** A panel that grows with the bullets would resize the Peek's web view on every streamed line. Fix: fixed 200 pt band, one pane resize at open and one at close; content clipped. Test: same, page request count unchanged.
- **#850** A cancelled-count check right after pressing races the request: before the model request starts there is nothing to cancel (page text is still being read). Wait for the request first, then navigate. Test: same.
- **#851** Expand to Tab: the session's tab no longer matches `tabForAI` when the Peek is cleared, so `validatePageAI` (via `updatePageMenu`) cancels the summary; decided not to carry it into the tab.
- **#852** A queued job's deadline was only checked at dequeue: the only timer belonged to the RUNNING job, so a job with a 0.3 s deadline behind a 1.5 s job failed after 1.5 s (a 30 s job: after 30 s). Fix: one timer for the earliest pending deadline that removes and fails due jobs. Test: `testQueuedRequestsTimeOutAtTheirDeadline` (first two scenarios: timing 0.3 / 0.25 and 0.6 s, deadline order, deadline-less job still runs).
- **#853** A preempted job must keep its original deadline when requeued (the deadline lives on the `Job`, `insert` re-adds it, `startNextIfIdle` re-arms the timer). Test: low job (0.6 s deadline) preempted by a 1.2 s high job times out at ~0.6 s and never restarts.
- **#854** A running job at its deadline: execute's task-group race cancels the engine call; the fake counts the cancellation and the stream stops delivering. The timer hook `hasDeadlineTimer` proves nothing lingers after every scenario. Test: fourth scenario (10-step 5 s stream, 0.8 s deadline).
- **#858** Peek-summary QA found no product bug; two test traps: compare a request's text with words unique to each page ("Harbour Light" is inside "Harbour Lighthouse"), and the fake's cancel counter only moves once the model request exists, so wait for the request before Back / Expand and then for the cancel. Tests: the three `testPeekSummary…` methods.
- **#859** Tidy Tab Titles with the real model: batches of 20 made the model drop only the site name (20 of 30 answers over 40 characters, rejected by the check); batches of 10 and a task line that says "at most 40 characters: keep only the main phrase and cut the rest" raised accepted answers from 33 % to 87 %. Cause: long batches and a limit stated only once; fix: `maxTabsPerCall` 10 + `TabTitlePrompt.trusted`; test: opt-in `testRealTidyTitlesAnswerAcceptance`, fake `testBatchesOfTwentyAndExclusions` now expects 10 x 4 + 5.


## Adblock, Miniplayer, Extensions Parity & Floating Sidebar Hide, 2026-12-08 (#860–#873)

Details: `docs/features/fixround-2026-12-08-adblock.md`, `…-extensions.md`, `…-sidebar.md`, and `docs/features/miniplayer.md`.

- **#860** `AdguardTeam/SafariConverterLib` ships a SwiftPM build tool plugin (`GenerateVersion`) that fails `xcodebuild` without `-skipPackagePluginValidation`, and `SafariCbBuilder` caps single-call output at 150,000 rules. Fix: pass `-skipPackagePluginValidation` in `tools/e2e.sh` and `tools/make-aere-browser-dmg.sh`, batch raw filter lines at 40k per pass while preserving cross-batch `#@#` and `$badfilter` exceptions, and shard under 50k rules per `WKContentRuleList`.
- **#861** Naive string checks on injected CSS (`#$#` / `:style(...)`) are bypassed by CSS comments (`u/**/rl(...)`, `@im/**/port`), CSS hex escapes (`\75\72\6c(`), and closing-brace breakouts. Fix: `ExtendedCssEngine.isSafeStyleContent` scans raw bytes, quote-aware comment-stripped bytes, and quote-agnostic comment-stripped bytes with a full CSS hex/backslash unescaper before allowing any rule.
- **#862** `$removeparam` rules with `$third-party`/`$3p` modifiers must not strip top-level main-frame navigations, cross-list `$badfilter` must survive `merge(_:)`, and a server returning a 302 back to the stripped parameter must not cause a redirect loop (`WebKitTab.lastCleanedNavigationURL`).
- **#863** Reloading configured filter lists left `FilterListManager.phase == .ready` synchronously before `updateTask` ran, and allowing loopback HTTP unconditionally in `isAllowedURL` risked SSRF in production. Fix: synchronous `.updating` phase transition with `reloadGeneration` + `withTaskCancellationHandler` in `CappedFetcher`, gate loopback HTTP strictly on `allowLoopbackHTTP` (tests only), reject URL credentials, and re-sanitize persisted custom URLs on load.
- **#864** CSS Transforms Level 2 (`translate`/`rotate`/`scale`), `container-type`, `position: fixed/sticky` ancestors, `html`/`body` overflow, and high `z-index` siblings break `<video>` fullscreen isolation inside a reparented `WKWebView`. Fix: walk ancestors neutralizing all containing-block properties into a restoration map, verify visibility with `document.elementFromPoint`, and observe `documentSerial` to auto-dismiss if the hosted tab navigates away from the video.
- **#865** Reparenting a `WKWebView` back from `MiniplayerPanel` to `TabPaneView` must detach from the panel before checking `webView.superview == nil`, restore `layer.anchorPoint` cleanly to avoid frame drift, and reset `view.layer?.transform = CATransform3DIdentity` inside `TabPaneView.attach`.
- **#866** Ultra-wide `240×80` miniplayer frames overflowed fixed HUD layouts, and coalesced/out-of-order `scrollWheel` / `magnify` phases or `NaN`/`Inf` magnifications caused snap glitches. Fix: unified `computeHUDLayout()` with compact/side-by-side fallbacks, strict pan/pinch mutual exclusion, non-finite & degenerate `CGRect` guards, and resetting scrub/drag state on mid-operation dismiss.
- **#867** `BrowserRootView.setSidebarRevealed(_:)` relied on `NSAnimationContext.runAnimationGroup` with `allowsImplicitAnimation = true` around `layoutSubtreeIfNeeded()` on non-layer-backed views, causing the hide completion handler to fire immediately and vanish the sidebar without sliding out. Fix: explicit `CABasicAnimation(keyPath: "transform.translation.x")` on layer-backed `[floatingShadow, sidebar, header, resizeHandle]`, keeping views visible while `slidesInFlight > 0`, sampling `layer.presentation()` for zero-jump mid-slide reversal, and guarding completion with `slideGeneration`.
- **#868** `WKWebView` cancels navigations to `webkit-extension://<uuid>/...` unless initialized with the owning `WKWebExtensionContext.webViewConfiguration`. Fix: `WebKitTab` adds `"webkit-extension"` to `webSchemes`, queries `ExtensionRuntimeHook.extensionWebViewConfiguration(for:profile:)`, and swaps `webView` when crossing into or out of an extension origin.
- **#869** `WKWebExtensionControllerDelegate` tab/window creation methods (`openNewTabUsing`, `openNewWindowUsing`, `duplicate`) must enforce profile and `hasAccessToPrivateData` isolation, clamp hostile window frames, reject `NaN`/`Infinity`/`0` zoom factors, and avoid emitting false `.pinned` events on Favorite tabs.
- **#870** In-place extension updates must reject production localhost `update_url` SSRF, refuse downgrades or version lies, abort Omaha XML containing DTD entities or mismatched multi-`<app>` blocks, guard concurrent installs/removals, and clear stale `updateURL`/`sidePanelPath` fields on upgrade.
- **#871** Untrusted extension archives can embed forged `_aere_meta.json` or `_aere_shim.js` files to impersonate shimmed extensions or bypass `nativeMessaging` gating. Fix: wipe both files on unpack (`replaceExisting: true`), reject direct `com.aere.internal.shim` messages from unshimmed extensions, and gate OS `NativeMessagingHosts` strictly on `declaredNativeMessaging` from the original manifest.
- **#872** `chrome.identity.launchWebAuthFlow` must break delegate retain cycles (`IdentityAuthSession`/`IdentityAuthDelegate`), block production loopback SSRF and non-`https` navigation schemes, and enforce exact redirect-URI origin/path boundaries instead of naive string prefix checks.
- **#873** `NativeMessagingHostBridge` must reject manifest symlinks escaping the host directory, non-regular files, > 1 MiB manifests, and wildcard origins, ignore `SIGPIPE`, and follow `SIGTERM` with a `SIGKILL` fallback so unresponsive host processes never zombie.


## Fix round 2026-12-08: floating sidebar hide, ad block, miniplayer, extensions (#880–#949)

The 2026-12-08 round (#860–#873) shipped broken in real use. Details per area: `docs/features/fixround-2026-12-08-sidebar.md`, `…-adblock.md`, `…-extensions.md`, and `docs/features/miniplayer.md`. **#867's root cause was wrong** (the hide did move; its curve put it off screen in ~2 frames, #880), and **#864 / #865 describe a design that was removed** (the miniplayer no longer restyles the page or resizes / transforms the web view, #910–#919).

- **#880** A slide-out must spend its visible time on screen. `fastStart` (0.2, 0.9, 0.25, 1) on a 272 pt hide put 44 %
  of the sidebar past the window's edge in the first 60 Hz frame and finished the motion off screen after ~75 ms of
  150 ms: it read as a pop, while the same curve read as a slide on the way in (its soft landing is on screen). Leaving
  uses `AereMotion.Curve.exit`; check the visible width per frame, not just the duration.
- **#881** "An animation is attached" is not "the user sees motion". `layer.animation(forKey:) != nil`, `slidesInFlight == 1`
  and `isHidden == false` all held for an animation that was invisible after two frames. Test the composited position
  mid-flight (presentation frame or real frames) with a long override on the real clock, and pixels in the window.
- **#882** A flag named "animated" must be computed from what happened. `lastSlideAnimated = !reduceMotion` was true in
  the bare test host where every slide was instant, and a test asserted it as proof of sliding.
- **#883** A collapse change taking over a floating slide must start from the slide's current place: expand mid-hide
  used `wasRevealed ? 0 : 1` and jumped a half-visible sidebar to the edge. `h0 = 1 - floatingShownFraction`.
- **#884** Reversals continue from the current value. With a hand-driven slide the state is one number
  (`floatingShownFraction`); the reverse covers the distance left at the same pace. Pointing at the still-visible part
  of a leaving sidebar brings it back (the 8 pt edge strip alone was a small target while it leaves). QA: a reversal within 0.001 of its target snaps to it (frame change < 1 pt).
- **#885** Drive the real path in tests: ⌘S through the window, mouse-moved `NSEvent`s through `window.sendEvent`
  (`pointerEventInterceptor`), the controller's own hide timer. Calling `setSidebarRevealed(false)` directly skipped the
  0.35 s timer and every hold rule.
- **#886** For a moving AppKit view, move the view's frame from a display link rather than animate the backing layer's
  transform: the layout is then the truth at every tick (hit testing, accessibility, tests reading `frame`), there is no
  model jump committed before the animation, and landing / reversing / window close are plain assignments.
  (Follow-up) The public `BrowserRootView.finishTransition()` now lands a floating slide as well as a collapse: a Space swipe begun mid-reveal realigned its preview to a mid-slide frame. The view's own callers use `landCollapseTransition()` so reversals still start where the sidebar is. Test: `SpaceSwipeE2ETests/testASwipeStartedMidRevealLandsTheFloatingSlide`.
- **#887** Diagnosing "no animation" reports: sample `layer.presentation()` (position and `transform.m41`) every
  ~40-150 ms with a 1.2 s override and print it. It separated "nothing moves" (would show a jump) from "moves, but
  invisibly" (this bug) in one run, and showed the pre-626e4df implicit animation also survived a forced layout pass.
- **#888** `CALayer.render(in:)` of the root's presentation layer draws AppKit views' layer contents in the test host
  (flipped in y, x unchanged), enough to check where ink is. Limit the compared band to where the moving view travels:
  the start page's animated mark changes between captures. QA (extends #886-#888, block full): interruptions mid-slide (resize, width, side flip, anchored card, history card, ⌘S twice, window ordered out / closed) are cheap to test on the real clock with a 1 s override and one `assertFloatingConsistent` (no slide, no link, flag == visibility == frame); all held.
- **#889** `SidebarCollapseE2ETests/testCollapsingDuringASwipeAndWithOverlaysCommandBarFindBarOrPeekOpen` failed once in
  three area runs (presentation x 260 vs model 8 for the page container after a held collapse with the Command Bar open)
  and passed 2 / 2 alone: some implicit animation context can still catch the container's frame change (#430 / #460
  family). Not caused by the floating slide (it never touches the container); left for the area owner. QA: 5 / 5 alone; see Verification.
- **#890** A test that waits for "lists active" before opening its tab proves the steady state only. The window between launch
  and "lists active" is where restored tabs load; test it with the lists already on disk and a tab opened at once, and count
  what the **server** received.
- **#891** Re-converting downloaded filter text on every launch is a correctness cost, not only a CPU cost: until the plan
  exists the tab loads unblocked. Persist what compiling needs (shard hashes, which WebKit keeps compiled by identifier) and
  the small advanced rule sets, key them by list identity, and treat a missing compiled shard as "fall back", never as "no lists".
- **#892** A placeholder plan and the real conversion must be reconciled without a version bump (nothing compiles twice) and
  without losing the lists if the placeholder's compile fails after the real plan already replaced it.
- **#893** `compileContentRuleList` is not needed to reuse a shard: `contentRuleList(forIdentifier:)` returns the compiled list
  from disk; an empty rules array must therefore be a lookup-only call.
- **#894** Counting skipped filter lines by reason is how to see real coverage; 31 of 32 common uBO scriptlets were being
  dropped silently (the skipped count in the card said only "skipped").
- **#895** `json-prune-xhr-response` with `responseType = 'json'` cannot read `responseText` (it throws); prune the parsed
  `response` object instead.
- **#896** `git stash` is shared by every worktree of the repository: `git stash push` / `pop` in one worktree can pop another
  worker's stash. Copy files aside instead.
- **#897** A wrapper that rebuilds a `Response` must carry over `url`, `redirected` and `type` (they have no constructor
  parameters; use `defineProperty`), drop length / encoding headers for a body it rewrote, and pass streams (event-stream) and
  opaque / binary responses through untouched.
- **#898** Anything read back from disk that becomes a file name, a WebKit identifier or script text (plan cache hashes,
  scriptlet names) is untrusted input: validate shape, count and membership in the vetted set, not only the cache key.
- **#899** A status that flips to "ready" must be tied to the version WebKit reported compiled, not to the plan swap; and a test
  that counts server requests across a relaunch must wait for the restored tab's own load first (#890).
- **#900** WebKit's content-rule-list action callback reports a preloaded resource twice (preload scanner and the real load); a raw counter said 5 for 3 blocked resources. Count distinct URLs and test against the fixture's request counts.
- **#901** `NSTextField.accessibilityValue()` returns the visible string even after `setAccessibilityValue`, so a test cannot read a separate number from it; make the visible text carry the number and assert on it.
- **#902** The `tools/e2e.sh` summary does not print `print()` output of tests; the `REAL-ADBLOCK` lines are in the xcodebuild log under `/tmp/aere-dd-slot<N>/Logs/e2e/`.
- **#903** "Is it working?" needs a number that can fail: a real-list test must compare blocking OFF against ON on the same page and fail when ON blocks nothing, otherwise a silently broken pipeline still passes.
- **#904** Compare resource-timing entries, not bytes: a cache hit still produces an entry, and a rule-list-blocked request produces none, so OFF-then-ON in one profile is a fair comparison.
- **#905** Reset per-page state on `didCommit`, not when a navigation starts: until commit the old page is still on screen and loading, and a navigation can end without committing (204, download, error, Stop).
- **#906** A single `onChange` closure on a shared model breaks with two views (the second overwrites, the first's cleanup clears it): use a token-keyed observer set.
- **#907** Anything named by the hash of generated text (compiled rule lists, caches) needs that text in a canonical
  order: a third-party converter's output order is not a contract (here it varied between runs in one process), and a
  cache that "usually matches" fails one launch in a few — run such tests with `-test-iterations` before trusting a pass.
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
- **#920** Miniplayer HUD play / pause acted on "the first playing element", so a muted hero loop on the page was paused. Fix: `__aereMedia.play` / `pause` / `toggle` take the element the panel shows.
- **#921** The 120 ms play fallback (#912) was fire-and-forget and resumed a video paused right after. Fix: a cancellable pending intent.
- **#922** The panel kept a paused video while another one played with sound. Fix: the probe re-chooses the video on each poll.
- **#923** A web view taken out of the tab-blend ghost mid-fade kept `visibilityState == "hidden"` (timers throttled, silent video paused): `endTabBlend` hid the ghost inside AppKit's `willRemoveSubview`, leaving `isHiddenOrHasHiddenAncestor` stale. Fix: `WebViewHostContainerView.endTabBlend` hides the ghost on the next main-queue turn when the outgoing view is leaving (also covers close / drag to another window / Split View mid-blend); `MiniplayerPanel.repairStaleHiddenFlag` stays as a belt.
- **#924** "Playing" is the page's claim: a buffering stream has `paused == false`, a clock stuck at 0 and no frames. Real-site tests wait for a moving clock (and count `requestVideoFrameCallback` frames) before acting.
- **#930** Chrome starts a native messaging host with the caller's origin (`chrome-extension://<id>/`) as `argv[1]`
  and the host's folder as working directory; `Process.arguments` excludes `argv[0]`, so `[executable.path]` handed the
  host its own path. Hosts that check the caller refuse it. Test by having the host echo `sys.argv[1:]`.
- **#931** Only a CRX3 signature proves a Chrome extension id. Gecko ids, a manifest `key` and store slugs are
  self-declared; never store or match them as `chrome-extension://<id>/` (hosts registered for real Chrome extensions
  live in folders Aere searches). Keep a proof (store source or a marker written after verification, never one shipped
  in the package).
- **#932** Starting a program on the Mac needs its own consent, per host and extension, naming the executable; the
  install-time `nativeMessaging` grant isn't that. Store answers as `nativeMessaging:<host>` and keep such entries out
  of WebKit's permission set.
- **#933** A missing metadata file must not mean "allowed": fall back to WebKit's parsed manifest, never `?? true`.
- **#934** `WKWebExtensionContext.baseURL` is random per context unless set; setting `uniqueIdentifier` doesn't fix
  it. Set `baseURL` from a stable id before loading or every reload / relaunch moves the extension's origin (and its
  web storage) on a persistent controller.
- **#935** Storage paths come from `AereBuildIdentity` (`storageFolderName`), never a literal app name, or Dev and
  Release share files.
- **#936** A system notification posted by a feature needs routing data in `userInfo` and the app's single
  `UNUserNotificationCenter` delegate must dispatch it; a test-only `simulate…Click` hides that no real click arrives.
  Drive clicks through the same entry point the delegate uses.
- **#937** Prove a manifest rewriter by loading the rewritten extension in a real `WKWebExtensionController` next to
  an unrewritten twin and comparing WebKit's errors and behaviour, not by reading the rewritten files.
- **#938** Every `isTesting` branch is a place the suite doesn't test the shipped app: list them with the real-app
  behaviour, and give the important ones (persistent controllers) at least one test on the real configuration.
- **#939** `chrome.identity` redirect URLs are registered by providers against the Chrome id
  (`<id>.chromiumapp.org`); a per-install UUID domain can't sign in to real providers.
- **#940** A fixture that copies the page you expect is not the page you get. AMO shows a different button to non-Firefox browsers; only a test against the real page found that "Add to Aere" never appeared there. Keep a real-DOM check for every script that rewrites a third-party page.
- **#941** A script that observes attributes must never write an attribute that already has that value: `setAttribute` with the same value is still a mutation record, which makes a self-triggering loop.
- **#942** Anything a page can rewrite (dataset, attributes, `el.click()`) is not an authorisation. Read the id from the address at click time and require `event.isTrusted`; the native side checks the same id against the page's own address.
- **#943** Blocking from a freshly installed declarativeNetRequest extension starts several seconds after the install (uBlock Origin Lite: about 6 s). A test, and a user, who loads a page right away sees ads; wait and reload.
- **#944** A denied permission card still installs the extension (with the permissions denied); only dismissing the card installs nothing. Tests that "deny" must remove the record afterwards.
- **#945** Never present a second modal card from a feature that can be triggered by a page / extension without
  queueing: presenting one dismisses the first, which reads as "no answer" to its waiters.
- **#946** WebKit drops messages an extension posts on a native port before the delegate's completion handler runs.
  To wait for the user, complete first and close the port with an error if the answer is no; test it with a message
  posted right after `connectNative`, not with a mock.
- **#947** A routing key identifies the owner of a notification; validate the rest after deciding who owns it, and
  consume malformed ones instead of passing them on.
- **#948** Every address inside a store's own JSON answer is untrusted data. "https" is not a host rule: the AMO file address came from the metadata and was accepted on any https host. Name the hosts the real service uses, hold redirects to the same rule, and keep the fixture (loopback) path on its own rule so tests still run.
- **#949** Decide what an update may touch by where the record came from (`sourceStore`), not by what its id looks like: a self-declared Gecko id can be shaped like a Chrome id. And an update is a new permission request: applying it must not make the user's earlier answer stand for permissions they never saw.

## Overnight performance and size round (2026-12-08/09)

How it works now: `docs/features/m17-performance.md`.

### Core (#1000–#1019)

- **#1000** XCTest's `await waitUntil` polls with `Task.sleep(25 ms)`, which wakes the main run loop about 10 times a
  second and runs about 20 timer passes. Idle probes must count wakeups inside a nested `RunLoop.main.run(until:)`. There,
  the app with 100 unloaded tabs wakes 0.4 times a second.
- **#1001** Waking a tab costs ~21 ms. About 18 ms of that is WebKit creating the page on the first navigation: the same
  with a bare `WKWebViewConfiguration`, the same when restoring `interactionState`, and 0.3 ms for a second navigation.
  Our configuration, KVO, occlusion switch and audio observer add under 0.5 ms. A pool with a prewarmed process was not
  faster in the probe.
- **#1002** Per-item main-actor hops multiply. `FaviconStore` did one hop, two PNG decodes and one walk over the open
  tabs per origin, so 100 restored sites cost 40 ms of main-thread CPU. One batch per turn, decoded off the main actor,
  costs 13–14 ms. Check dedupe sets before expensive keys (the SHA-256 file name was computed even for an origin
  already being looked up).
- **#1003** A negative cache needs its invalidation listed next to it. `diskMisses` is cleared where icon files are
  written (`store`) and where they are removed (`removeAll(for:)`). Nothing else writes those files.
- **#1004** Measure before coalescing. A 48 MB download at full speed produced only a handful of progress values, and
  limiting its main-actor hops to one at a time changed main-thread CPU within noise (36.0 → 33.9 ms), so it was
  reverted.
- **#1005** The 100-tab launch delta (~56 ms over a 1-tab launch) is not in the store, `Workspace` or handle creation
  (about 5 ms together). The sidebar's row building is where it goes (see #1036).
- **#1006** A favicon batch or fetch that started before `removeAll(for:)` could finish after it: the disk batch
  refilled memory for a deleted profile, and a slow fetch wrote icon files into the freshly deleted folder. Fix:
  `FaviconStore` keeps a per-profile generation bumped by `removeAll`; queued disk reads and fetches carry the generation
  they started under and are dropped (the fetch also removes the folder again) when it changed. The profile is not
  tombstoned, because Clear Browsing Data also calls `removeAll` for a profile that lives on.
- **#1007** A truncated or corrupt icon file on disk blocked the icon for 7 days: it counted as "from disk", failed to
  decode, and the origin went into `failures` so the network was never asked. Now a disk file is accepted only if both
  PNGs decode (and are at most 256 px a side, so a tampered tiny PNG claiming 100,000 px is not decoded), else the icon
  is fetched and the file overwritten; an undecodable file seen by a lookup counts as a disk miss.
- **#1008** `ContentBlocker.list()` and `filterShard()` checked `isShutDown` only before suspending, so a `shutDown()`
  landing in that suspension still compiled into a folder about to be deleted (the #348 symptom). Fix: check again after
  those awaits (throws `CancellationError`). A shutdown flag checked only
  before an await doesn't cover the work after it.
- **#1009** A pending prompt is answered exactly once with "no" on close, crash, commit and new address; the commit
  cancel list is permission, notification permission and form resubmission only (a JS dialog survives a commit), and a
  new address cancels only a form-resubmission prompt. `cancelPendingPrompt()` keeps that order: answer, then clear.
- **#1010** A name-count scan over a code base that already went through several size passes finds nothing dead; the
  honest size wins are duplicated blocks (two button classes, three row mappers, two script runners, two path matchers),
  and they are worth ~30 lines, not hundreds.
- **#1011** A shared helper that now builds path + query only for rules with a valid pattern must still treat an invalid
  pattern as "applies"; the parity test pins that against the pre-refactor code.
- **#1012** A test that needs a stored row the API can't produce (an unparseable URL) closes the store, edits the file
  with raw SQLite, and reopens it; vectors need `VectorMath.encode` (half floats), not raw Float bytes.
- **#1013** Proving a parser refactor unchanged needs an oracle: port the old function into the test and compare on a
  table of hostile inputs (empty values, repeats, nan / inf, hostile storage ids). It is cheap and needs no session.
- **#1014** The `#$#` and `:style()` splitters (#861, security-sensitive) were merged onto one walker; to prove them
  unchanged the old and new splitters were compiled side by side outside the app and compared on 1,000,000 inputs (400k
  random, 600k mutated real rules): 0 differences. Fuzzing old against new is stronger evidence for a parser refactor
  than the E2E tests alone.
- **#1015** With filter shards compiled once for all profiles, per-site, per-profile and per-Space switches cause zero
  shard recompiles and incognito uses the same shards (`filterShardCompileCount` unchanged across the switches).
- **#1016** Content blocking kept a per-profile shard path (filter shards compiled per profile with a "sites switched
  off" trailer) that could never run: `WebContentServices.blockingRuntime` was set once, at init, to the
  FilterListManager through a cast that always succeeds, and `FilterListManager.applyBlocking` always returned true, so
  the fallback was unreachable. Fix: call FilterListManager directly and compile the shared shards once. Check what a
  hook can actually be set to before keeping code for the case where it is missing.
- **#1017** Shortening an assignment inside an init closure broke the build: in a Swift 5 closure the bare `profileID`
  names the init parameter, not `self.profileID`. Keep the explicit `self.` where a parameter has the same name.
- **#1018** `guard … else { return completion?(nil) }` doesn't compile in a Void function: an optional-chained call is
  `Void?`. Keep the two-line form for optional completions.
- **#1019** Keep a per-row SQLite read's mapping in one place (`rows(_:_:_:)` plus a record `init?(row:)`), and make
  those inits `nonisolated`: under MainActor default isolation a row init used inside a `read { }` closure is otherwise
  main-actor-isolated (a warning now, an error in the Swift 6 mode). Multi-statement `rows` closures that `return nil`
  need an explicit `row -> T? in`. Before inlining a "single-use" helper, grep the whole file (`upsert(profile/space)`
  was also used by `seedDefaultsIfEmpty`).

### Shell (#1020–#1036)

- **#1020** A layer `contents` `CGImage` that isn't in the window's colour space and BGRA order is converted pixel by
  pixel by Core Animation at commit, on the main thread, every time it is set. Make such pictures in
  `window.colorSpace` with `premultipliedFirst | byteOrder32Little`. Found with `sample` (`CA::Render::copy_image`).
- **#1021** A crossfade between two looks that paint the same pixels needn't repaint: decide per view from what it
  paints, not from "a fade is running".
- **#1022** AppKit redraws a layer-backed view (and its text subviews) whenever its place in the window changes,
  whatever `layerContentsRedrawPolicy` says; a long list of views costs O(rows) per insert above them (300 rows: ~38 ms
  per insert). Not fixed; a visible-rows-only list would be the fix.
- **#1023** Reusing views across a view-model switch must re-read the model synchronously: an `ObservationLoop` catches
  up one main-actor turn later, which can be after the view is back on screen (the probe caught it).
- **#1024** A window colour space that is not RGB (generic grey) gave `CGContext` no context for the ARGB picture, so no
  strip got a picture. `EdgeStripsView.pictureColorSpace` returns the window's space only when its model is RGB, else
  sRGB. Defensive; real display profiles are RGB.
- **#1025** Comparing a live row's pixels with a detached fresh row's differs for text / glyphs in a dynamic colour
  (`inkSecondary`) with or without parking, so the test compares those rows by structure and the rest by pixels.
- **#1026** Sampling the window's outer edge compares the bezel, which differs per theme: sample inside the sidebar.
- **#1027** An ordered-back test window doesn't always call `updateTrackingAreas` after a resize; call it (twice) to
  prove a refactored helper replaces its tracking area rather than adding one.
- **#1030** Under `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` a shared NSView base class needs an explicit
  `nonisolated deinit {}`; its implicit deinit is MainActor-isolated and a subclass's `nonisolated deinit` (removing
  observers) then fails to compile.
- **#1031** Rows that hand clicks to inner buttons, moved onto a base `hitTest` that answers `self`, must not call
  `super.hitTest` themselves; use a hook (`passesClick(to:)`).
- **#1032** In zsh, `VAR=x eval cmd` doesn't pass `VAR` to the command: export `AERE_E2E_DD` before `tools/e2e.sh`, or
  the run builds in the slot's shared derived data.
- **#1033** A view that re-applies its whole state on any change (an `ObservationLoop` body, a header bound to the
  selected tab) must compare before setting drawn properties: `didSet { needsDisplay = true }` redraws for equal values,
  so every unrelated change redrew everything it touched. Guard in the setter (`oldValue`), and for an overridden
  `NSControl` property don't pass an equal value on to `super`.
- **#1034** Reading `NSView.needsDisplay` back is not reliable in a probe (after a bitmap capture or a layout pass the
  same set reads true or false); count `draw(_:)` calls instead.
- **#1035** A tab opened with `load: false` is hibernated: its row title is in the quiet colour from the first draw, and
  selecting it wakes it, so the real load then overwrites hand-set state (`isLoading`); use a loaded fixture tab for
  state that must stay as set.
- **#1036** `NSTextField.fittingSize` is a full text measure (`cellSizeForBounds:` through a temporary layout engine)
  every time it is asked; a row that reads it in `layout()` measures again on every layout of every row. Keep it per
  text (and font / scale / appearance); single-line text without line breaks doesn't depend on the label's width, text
  with a line break does.

### Features (#1040–#1052)

- **#1040** A page's injected scripts cost almost nothing at document start: the 40 KB "aere" script parses and runs in
  0.145 ms because every feature part only registers listeners and defers its work to the first event. Measure by
  running the script 200 times in one timed loop (`performance.now()` is too coarse for one run).
- **#1041** The per-web-view cost that was visible was string work in native code: `NotificationPageScript.source(bake:)`
  searched and copied its 8 KB template twice per web view (104 us). Split a template at its placeholders once and join
  the pieces (1.8 us).
- **#1042** Per page load the one real recurring cost in the feature folders is NLLanguageRecognizer on a 4,000
  character sample (about 1.2 to 1.6 ms off the main actor); it cannot be skipped for pages declaring the user's own
  language without changing when a wrong `lang` is overridden (#147).
- **#1043** Removing an extension while its load is in flight deletes its folder under the loader, so
  `WKWebExtension(resourceBaseURL:)` throws and the catch used to set `lastError` ("<name>: An unknown error has
  occurred.") for a package that no longer exists (normal and private load paths alike). The shared loader's catch now
  returns when the record is gone.
- **#1050** A dead-code scan by name count is cheap but mostly finds nothing in code that was already pruned: two dead
  symbols in 24,000 lines. The bigger wins are copies of whole small views (the two undo toasts), found by hashing
  6-line windows across the folders. Test-only hooks (one app use, many test uses) are not dead.
- **#1051** `PerfAndDeadCodeE2ETests+Features.swift` pins the merged views to the base (undo toasts, `presentAINotice`,
  onboarding swatch / tile, Settings row labels, `fittedHeight`, Ask card `heightLimit`, side-panel path sanitizing). No
  product bug found in the size stream. A toast's `present` called twice on one view does not cancel the first timer
  (same as the base; the controllers always make a new view).
- **#1052** `testShimsNative_NativeMessagingHardeningMaliciousFramingAndNoZombies` flaked on the base too: the test's
  `connectNative` port is only referenced inside a Promise executor, so JavaScriptCore can collect it; WebKit then calls
  the port's `disconnectHandler` before the host's truncated-frame error is read, and the page never sees
  `onDisconnect`. Keeping the port reachable (`globalThis.__keep = ...`) fixed it; the bridge was correct.

### Dead code follow-up (#1060–#1069)

- **#1060** Code reachable only through a mutable test hook (`TidyTabsWindowState.strategy`, set by tests) looks alive to
  a reference count: six Tidy strategies, four AI tasks and three schemas were referenced from switches and tests but the
  app only ever ran `.auto`. Check what the app's own default resolves to at runtime, not whether a symbol is referenced.
  The `embeddingFallback` flag in the planner was also redundant: it was only set when embeddings were unavailable, the
  one case where it changed nothing.
- **#1061** Removing a strategy that a test selected keeps the test's intent when the same assertions run on a kept path:
  the "partition strategy works on its own task" scenario (incl. "existing folders can't be dissolved by an empty
  answer") now runs on the groups task, and the complete-partition decoder the validation test feeds moved to the test
  harness instead of being deleted.
- **#1062** A protocol with exactly one conformer, assigned once in `init` and never replaced (`ExtensionRuntimeHook`), is
  an optional-chained indirection with no seam; replacing it with the concrete property removes `?` / `?? []` fallbacks
  that could never fire (same as #1016).
### Speedometer drop and generic hiding (2026-12-09, #1070–#1074)

- **#1070** Speedometer 3.1 fell from ~56.5 to ~48.5 with the 2026-12-08 ad-block merge (b07ecdf) and never came back.
  Bisected with Release-config bench builds of each first-parent merge, Speedometer at 60 Hz: dca4922, 3a54361 and
  a9fe7cb score 55.7–56.7; b07ecdf and every later build 48.4–48.9. Bisect benchmark regressions by building each
  merge, not by reading diffs: the suspects from the diff (scriptlets, ExtendedCss, the extension controller) cost
  nothing measurable.
- **#1071** `--blocklist-urls=` with an empty value is ignored (`value(forPrefix:)` needs text after the `=`), so the
  default lists load. A "no lists" benchmark run must pass an address that can't be fetched
  (`--blocklist-urls=https://none.invalid/list.txt`); the first "lists off" run here was silently lists on.
- **#1072** browserbench wiped the bench app's storage before every launch, so every Aere run downloaded and compiled the
  lists during the benchmark. `--aere-keep-storage` keeps them (daily use); with lists already compiled the cost was the
  same (48.3 vs 57.4), so it is a per-page cost, not a start-up one.
- **#1073** The cost is the `css-display-none` rules, not network blocking or scripts. Speedometer with lists compiled:
  everything 48.1–48.2; no injected scripts 48.4; no network rules 50.0; generic hiding attribute selectors
  (`[class*=…]`) removed 50.2; no generic hiding (rules without `if-domain` / `if-top-url`) 52.6; no hiding rules 55.3;
  no lists 57.4. It does not scale with the rule count: AdGuard's optimized lists (3,482 generic selectors against
  15,338) score the same (47.8). The default lists hold 1,724 generic entries (15,338 selectors, 831 attribute ones) and
  8,869 site-specific entries.
- **#1074** Fix (owner's decision 2026-12-09): generic hiding is a setting (`content_blocking_generic_hiding`, card
  switch `aere.contentBlockerGenericHidingToggle`), off by default in the app, as uBlock Origin Lite's default
  "Optimal" mode. `FilterListConverter.plan(…, genericHiding:)` leaves those rules out (counted in
  `genericHidingOmitted`, not as skipped filters); the plan cache key includes the switch (format 2). Under the XCTest
  host it defaults on so the many `##.class` fixture tests keep their meaning; the opt-in test switches it off and
  checks the app default explicitly.

### Miniplayer gesture mode, removing extensions, address pill (2026-12-09, #1080–#1086)

- **#1080** Trackpad gestures go to the window under the pointer, and a local event monitor only sees events sent to
  this app. When the miniplayer slid out from under the still, hidden pointer, the rest of the two-finger move went
  to whatever was there (another app, the desktop, the page) and the HUD's tracking area showed the pointer again, so
  the move stopped. Fix (Arc's behaviour): while the pointer is hidden over the panel and no button is held
  (then `MiniplayerCursorAutoHide.isInGestureMode`; since #2458 `hidesCursor`), every panel frame change carries the pointer to the same relative
  place inside the card (`MiniplayerPanel.carryPointer`, `CGWarpMouseCursorPosition`). Call
  `CGAssociateMouseAndMouseCursorPosition(1)` after a warp, or the system freezes mouse input for ~0.25 s.
- **#1081** A two-finger touch sends a scroll `.mayBegin` before anything else. Treating it as the start of a pan set
  `isDragging`, and the magnify handler ignores pinches while dragging, so pinch-to-resize never worked. A `.mayBegin`
  alone no longer starts a pan; a pinch arriving during a pan abandons it (`abandonPanSession`, no snap).
- **#1082** The video lens returns nil from `hitTest`, so gestures the window server addressed to the panel itself
  (pointer over the video) reached no handler. `MiniplayerPanel.sendEvent` sends magnify and scroll straight to the
  panel's handlers (not while scrubbing).
- **#1083** "Close keeps the audio" was not discoverable. × now pauses (`closeAndPause`); a new Minimize button keeps
  playing. WebKit can pause the video as it leaves the presentation, so Minimize re-sends play at 0 / 0.35 / 0.8 /
  1.6 s if the video was playing (`resumeIfPausedScript`, one deadline token per tab, `minimizeResumeCalls`).
- **#1084** Extensions could only be removed with a small × in a card reached from the Command Bar; a toolbar icon had
  no right-click menu. Removal now lives where users look (Zen's model): the icon's right-click menu (Manage /
  Disable / Remove…), a confirmation card, a labelled two-press Remove in the card, and Settings ▸ Browsing ▸ Manage
  Extensions…. `menu(for:)` on an `NSButton` subclass is not enough when the button tracks the mouse itself:
  override `rightMouseDown` and call `NSMenu.popUpContextMenu`.
- **#1085** WebKit builds a page's context menu inside the tab (`WebKitTab.decorateContextMenu`), which must not know
  the shell. A static hook (`WebKitTab.pageMenuDecorator`, set by `AereAppController`) finds the window controller
  that shows the web view and adds "Add Page to Easel ▸" / "Boost This Site…".
- **#1086** The Reader glyph is now hidden (not greyed) when a page has no article. `TestDriver.findView` skips only
  accessibility-hidden views, so tests that look the glyph up before it shows still find it; assert `isHidden`
  explicitly where it matters.
- **#1087** A user script reaches only the next load, so a store page opened before an install kept "Add to Aere" until
  reloaded, and kept "Installed in Aere" after a removal. Push state to the open pages instead: the store world gets
  `__aereStoreSetState` / `__aereStoreSync` (isolated world, not reachable by the page), called through
  `callAsyncJavaScript(…, in: ExtensionStorePageScript.world)` from the install path and after every add or remove.
- **#1088** Matching an injected control to the page: `prefers-color-scheme: dark` is not "the page is dark". WebKit
  draws a page with no background white in Dark Mode unless it opts into `color-scheme: dark`, and Firefox Add-ons
  stays light. Read the body / html background's luminance, and fall back to the system only when the page opts into
  a dark scheme.

## README media (2026-12-09)

- **#1090** Every invented site served from `127.0.0.1` shared one origin, so the address pill read "127.0.0.1" and
  favicons (cached per origin) showed the first site's icon on every row. `<name>.localhost` resolves to this Mac
  without DNS (RFC 6761), and the fixture server's `localhost` listener answers any of them: one host per site.
- **#1091** The Space push's incoming page sits outside the card until the slide starts; a recorder that snapshots a
  web view once and reuses the picture records it blank for the whole slide. Forget the pictures every frame while
  something moves in from outside.
- **#1092** "Add to Easel ▸ New Easel" creates the Easel and clips the page but leaves the tab selected (by design:
  the page stays in front). A script that wants the canvas must select the new Easel itself.
- **#1093** Under the test host `AERE_SEARCH_URL_TEMPLATE` points at the fixture server, so the Command Bar's search
  row reads "Search 127.0.0.1". Pass a value without `%s` ("none") to fall back to the chosen engine where the label
  is seen (the search itself is never run).

## Gap round 2026-12-10 (#1100–#1249)

Three areas (shell, privacy, system) plus the Lead's shared-file work. Details: `docs/features/shell-2026-12-10.md`, `privacy-2026-12-10.md`, `system-2026-12-10.md` (sync was not built: `sync-design.md`). Unused numbers: #1114, #1126–#1129, #1145–#1149, #1175–#1179, #1197–#1199, #1247–#1249.

### Shell (#1100–#1149)

- #1100 ⌃Tab was already "Next Tab" (second default of `.nextTab`), so it could not also be the switcher. `.nextTab` / `.previousTab` keep ⌥⌘↓ / ⌥⌘↑; the audit tests that pressed ⌃Tab for sidebar order were rewritten (Shortcuts audit), two Motion scenarios still do (see report).
- #1101 A switcher has to see ⌃ go up. `NSWindow.sendEvent` gets `.flagsChanged`; a lost release (the window lost key while ⌃ was down) is covered by cancelling on resign key and by ending the session on any ⌃-less key-down.
- #1102 Esc with ⌃ held never reached `escapeHandler` (it wants no modifiers): the session takes Esc itself.
- #1103 A card dismissed by a click outside (or replaced by another overlay) must end the session, and `finish` must not call `dismissOverlay` for an overlay that is no longer its own: the session hangs off `overlayDidDismiss`.
- #1104 ⌃⇧Tab starts at the least recent tab (the end of the list), like a reverse cycle; it is not "next newer".
- #1105 With one visited tab the list would be one row: unvisited tabs of the Space follow the recents (sidebar order) so a tap always has somewhere to go.
- #1106 `makeTab(..., load: true, interactionState:)` wakes the handle itself, so a copy built with its state needs no extra navigation and carries the back list.
- #1107 A pinned tab's `url` is its home, not the page on screen: the copy takes `pageOnScreenURL`, never `item.url`.
- #1108 The test host's windows sit behind other apps and are never key: tests call the window delegate (`windowDidBecomeKey` / `windowDidResignKey`), which is what AppKit calls.
- #1109 A tab switch, a navigation and a title change all arrive as separate observation turns; the debounce plus "same page and title = nothing" keeps `NSUserActivity` updates to one per burst.
- #1110 `RecentTabsList.candidates` scanned every tab of the Space with a linear `contains` per tab (quadratic, 3,000 tabs per ⌃Tab); it stops at the card's nine rows now.
- #1111 A session assumed ⌃ was the held key. Rebound to a ⌘ or ⌥ chord it ended on the first unrelated modifier change (⇧ added) or never ended; and pressing a rebound ⌃ chord again cancelled the session (any key but ⇥ cancelled). ⌘ chords reach the window as key equivalents before `sendEvent`, so the held modifiers come from the dispatching event, else from the binding's own combo (`holdModifiers`), and the binding's own key (`BrowserShortcut.match`) is never "some other key".
- #1112 A page chooses its own title and it went to other devices as-is (newlines, bidi overrides, 400+ characters): `HandoffPolicy.cleanedTitle` makes it one line, drops control / format characters and cuts at 120.
- #1113 Address policy re-checked with hostile spellings (`intranet`, `2130706433`, `0x7f.1`, `[::ffff:10.0.0.1]`, `printer.local.`, link-local, `ftp`, no host, `javascript:`): all refused; a 30-navigation `pushState` storm publishes at most 4 times and ends on the last page (`testHostileTitlesAddressesAndANavigationStorm`).
- #1115 An emoji check on `isEmoji` alone accepts "7", "©" and a lone ZWJ; require an emoji-presentation scalar (or FE0F / keycap) and at least one real emoji scalar.
- #1116 Anything that appears in the sidebar preview must be part of `SpaceEntry`, otherwise a prepared swipe preview shows the old icon.
- #1117 Loading a column the main query doesn't know costs a one-turn flash; fix by adding it to `SpaceRecord` (out of this stream's area).
- #1118 A hand-made file with a literal `</script>` in a title ends the payload early and reads as damaged; our export escapes it, and the codec never tries to repair.
- #1119 Importing switches the window to the new Space, so a test that returns to the old tabs must switch back first.
- #1120 `Workspace.tab(for:)` creates (unloaded) handles; "nothing loaded" is not "no tab objects".
- #1121 New Today tabs go on top, so exported Today lists run newest first.
- #1122 "Custom…" in the Space editor skipped the icon check Save had: with non-emoji text in the field it committed the editor and `updateSpaceIcon(nil)` wiped the saved icon. Both exits now share `iconChoice.valid` (`SpacesIconsSharingQAE2ETests.testCustomColourWithABadIconKeepsTheIcon`).
- #1123 The reader counts folders as entries and refuses more than 500; the exporter counted only tabs, so a 600-tab Space made a file Aere itself refused. `SharedSpaceDocument.capped(to:)` cuts at the reader's count and the Share card says how many links were left out.
- #1124 `URL.resourceValues(.isRegularFileKey)` is false for a symbolic link, so a shared file reached through a link (synced folder) read as unreadable; `read(file:)` resolves links first (a link to /dev/zero still ends as "not a regular file").
- #1125 Add on the preview card was not one-shot: a double click or a held Return could add the Space twice while the card faded; the card now ignores presses after the first.
- #1130 `NSMenuItem.menu` is weak: a test (or code) holding only the item after `devModeMenu()` returned finds `menu == nil` and silently does nothing; keep the `NSMenu` in a local.
- #1131 With `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` an enum marked `nonisolated` can't reference `AereSettings.shared` even in a default argument; keep the pure helpers `nonisolated` and the settings-reading ones `@MainActor`.
- #1132 `ScribbleIconButton` can't hold a new glyph without editing `Design/`; a subclass that draws its own path (`DevModeActionButton`) keeps the Design folder untouched and still gets hover / press looks.
- #1133 A web view that is not in a window can't be snapshotted reliably; the picture is requested while the Favorite is still in front (the swap happens later in `refreshSelection`), and that works in the test host (the card test checks the snapshot arrived).
- #1134 The card draws the snapshot fitted to its width from the top (a tall page keeps what identifies it), clipped to the rough box.
- #1135 Synthetic `mouseEntered` events don't reach tracking areas; tests send `NSEvent.enterExitEvent` straight to the tile's handler, as the row tests do, and the dismissals (press, resign key, Space switch) are real code paths.
- #1136 `UnreadCount.parse` copied the whole title to an array of scalars (twice) on every change, so a page with a multi-megabyte title that changes often cost seconds per change on the main thread (200 parses of a 6 MB title: 177 s before, under 1 s after). It now takes only `window` (160) scalars from each end of the title's lazy views. Test: `testTitleChurnCausesNoPerChangeWork` (parser timing + 300 live title changes; the developer face is not re-evaluated by a title change, counted by `DevModeWindowState.evaluations`).
- #1137 The preview card placed itself with `anchor(for:)`, which calls `FloatingSidebarController.holdForOverlay()` for views in a collapsed sidebar; nothing ever released that hold (the card is not an overlay), so after hovering any Favorite the floating sidebar stayed open for good. The card now converts the tile's bounds itself. Test: `testPreviewDoesNotHoldACollapsedSidebarOpen`.
- #1138 At the narrowest sidebar (196 pt) the five-digit port badge pushed the Copy URL button 10 pt past the strip's right edge. The buttons now keep the strip's right end and the badge takes the remaining room. Test: `testDevFaceFitsNarrowRightAndCollapsedSidebars` (also checks the lock, Site Settings, the address label and the strip with the sidebar on the right and collapsed on either side).
- #1139 A private window's developer-mode answers stayed in the static `DevMode.sessionAnswers` (keyed by the window's throwaway profile id) after the window closed, growing with every private window. `windowWillClose` now forgets them. Test: `testAnswersStayInTheirProfileAndPrivateOnesDieWithTheWindow` (also: a second profile does not see the first profile's answer).
- #1140 Lesson, not a bug: a hidden page's timers are throttled, so a title-churn test must run the churn in the tab that is in front.
- #1141 The first try at pressing ⌥⌘↓ in the Motion tests sent it with `driver.pressKey` (a `window.sendEvent` key-down), which never reaches `performKeyEquivalent`, so Next Tab didn't run; ⌃Tab had worked that way only because `BrowserWindow.sendEvent` catches bound ⌃ keys itself. A ⌘ shortcut in a test goes through `driver.sendKeyEquivalent` (with `.function` / `.numericPad` for arrow keys, as real arrow events carry).
- **#1142:** five older tests (Translation #144, Page AI narrow layout, three Page Robustness pill tests #95 / #97) read the address pill's ordinary face, but every fixture page is on 127.0.0.1 / localhost, so the automatic rule turned developer mode on and the pill showed `127.0.0.1:PORT/path`. Under the XCTest host / `--ui-testing` the automatic rule is now off unless a test sets `DevMode.automaticUnderTests` (the developer-mode classes do, and reset it in tearDown). A person's per-site answers and the global switch still apply under tests. The real app is unchanged: automatic for local pages.
- **#1143:** `DevModeActionButton` added its own hover tracking area in `updateTrackingAreas` while its superclass `ScribbleIconButton` already keeps one, so each button had two areas after a resize (`PerfAndDeadCodeE2ETests.testShellQAHoverAreasSurviveResizes`). The subclass now only overrides `mouseEntered` / `mouseExited` and relies on the base's single area.
- #1144 `PrivacyHousekeeping.siteForgotten` only re-reads the store, and "Forget This Site" never deleted the privacy columns of `site_settings` (the notification path keeps the row while another column holds an answer), so the answers survived the forget; the Workspace now clears them itself before calling it.

### Privacy (#1150–#1199)

- **#1150** WebKit asks the *opener's* `decidePolicyFor` about a `target=_blank` link with `targetFrame == nil`, before `createWebViewWith`. `targetFrame?.isMainFrame ?? true` counts that as the main frame, so cancelling and loading the rewritten address navigated the opener: the list page turned into the article and no new tab opened. The old `$removeparam` rewrite had the same flaw. It also loaded `URLRequest(url:)`, which turned a POST into a bare GET. Rewrite only with a target frame, GET only, by copying the request; the new tab's own first decision cleans it.
- **#1151** The shared Site Settings card named its privacy toggles after `PrivacySiteColumn.rawValue`, which are SQL names (`https_upgrade`), not the documented `aere.sitePrivacy.httpsUpgrade`. The tests found it because their lookups returned nil.
- **#1152** `PrivacyNavigation`'s counters are per tab. Typing a second address into the same tab adds to the first one's counts, so each test case opens its own tab.
- **#1153** ⇧⌘C sent with `driver.pressKey` (a keyDown through `sendEvent`) copied nothing right after an overlay closed. ⌘ keys go through `performKeyEquivalent` first, so send them with `driver.sendKeyEquivalent` (as `ShortcutsE2ETests` does).
- **#1154** A loopback TLS fixture needs no keychain:
  1. `openssl req -x509` + `openssl pkcs12` (LibreSSL 3.3.6 output imports).
  2. `SecPKCS12Import` with `kSecImportToMemoryOnly`.
  3. `sec_identity_create`, then `NWProtocolTLS.Options` on an `NWListener`.
- **#1155** (real site) expired.badssl.com: Aere's https attempt failed (-1202) and fell back, then the site's own http page redirected to its broken https. Ending on the certificate error is right (that redirect is the site's choice, as in Safari / Chrome), and it must not count as a second fallback or loop. Offline regression: the 4th scenario of `testHangingHTTPSRedirectBackAndRedirectLoopsNeverTrapTheTab`.
- **#1156** A server that re-adds a tracking parameter by redirect, or a script that keeps navigating to it, would make cleaning reload forever. The guards: the rewrite's own result is never rewritten again (cleared at commit, so clicking the same tracked link again still cleans), and 3 rewrites of the same address within 5 s are let through.
- **#1157** WebKit's native HTTPS-First (`preferredHTTPSNavigationPolicy`) was checked against the SDK headers and not used (reasons above).
- **#1158** neverssl.com's first load can take over 30 s: its script redirects to a random subdomain. The real-site test retries each site once and skips only that site.
- **#1159** Three `ContentBlockingE2ETests` checked that a `$removeparam` exception, or blocking switched off for a site, *keeps* `utm_*`. With Aere's own list on by default, `utm_*` goes anyway: it is a separate switch ("Remove tracking from links"), so those tests now turn it off. One of them also showed the old path cleaned on Reload; the new rewrite keeps that.
- **#1160** A timer that identifies its attempt by `WKNavigation` stops working when a clean-up reload carries the attempt to a new navigation: identify by serial.
- **#1161** A policy decision for an address the user queued is not a redirect; with several typed loads in a row the later decisions arrive after the first attempt has started. Queue what the user loads and consume it at its own decision.
- **#1162** A loop guard must count only rewrites nobody asked for; a person clicking the same link again is not a loop.
- **#1163** ⌘. must end an HTTPS-First attempt: stopping a load that is waiting for a hung server sends no failure, so its timer would load the http page.
- **#1164** Counters on fixture servers are cumulative within a test: compare with the count before the step.
- #1165: `compact()` plus a raw string works for a 12-handler script; keep it backtick-free.
- #1166: the Site Settings toggles' ids were first the column raw values (`aere.sitePrivacy.cookie_banners`); since #1151 they are the documented camelCase ids (tests accept both).
- #1167: a Sourcepoint banner that offers only "Accept" (US / UK modes) must end as "hidden", never pressed; do not wait on the frame forever (6 s).
- #1168: `window.webkit.messageHandlers` is readable from every frame of the aere world; one reply handler serves frames and main frame.
- #1169: a consent check must be a veto on any consent word, not a cleverness contest: cut negated phrases out and test what is left ("Accept all, not now" must still veto); test the whole truth table in the aere world through a hook (`window.__aereCookieVocab`, invisible to the page).
- #1170: a fallback "search the whole document" turns a platform marker into permission to press anything reject-worded; fall back to the marker's own elements.
- #1171: `el.click()` hits the button itself, so an invisible layer over it cannot redirect OUR click; a hard `elementFromPoint` rule only cost real rejects (zeit.de, elpais.com: banners slide in, sit under wrappers). The shipped rule: skip when the covering element says Accept, or the button is parked more than a window away.
- #1172: what a user reads is more than `textContent`: CSS `content`, `aria-labelledby`, `<label>`; check them all.
- #1173: cache nothing about permission across an await; ask again after waiting.
- #1174: the manager's `skipLog` showed why a real page failed (zeit.de "covered"); keep such reasons reportable.
- #1180 `takeSnapshot` of a page that has not committed is white whatever the view's colour. A "no white flash" test checks the web view's under-page colour and appearance before commit and sampled pixels after.
- #1181 CSS filters clamp between steps, so `invert` then `hue-rotate` shifts saturated primaries: a pure red picture re-inverted comes back about (0.66, 0.1, 0.1). Assert "still clearly red" (`r - max(g,b) > 0.4`), not equality.
- #1182 The preferences variant of `decidePolicyFor` needs the exact selector `webView:decidePolicyForNavigationAction:preferences:decisionHandler:` in `@objc(...)`; Swift's own label does not match.
- #1183 `relaunchSession` creates a new `PrivacySiteSettings` each session; an observer registered once goes stale. The coordinator tracks its observed instance weakly and re-registers.
- #1184 A page's `data:` URI SVG inside an inline `background-image` style did not parse in the fixture; serve test pictures from a route.
- #1185 Generated passwords only fit a field if the page's own regular expression says so; the native side cannot evaluate `pattern`, so the script receives several candidates and picks the first all fields accept.
- #1186 A bare media document is exempt from the autoplay policy in WebKit (real-site run); test autoplay with elements in pages.
- #1187 The suggestions card's `SavedLogin` row model is reused for the strong-password row through a marker user name that never reaches the store; every consumer (`PasswordSuggestionKind.row`, `choosePasswordSuggestion`) checks `isStrongPasswordRow`.
- #1188 A decision-time side effect (`PageLook.prepare` sets appearance and bake) needs an undo on every path that does NOT commit: cancel, download, failure. Guard with a generation so a late failure of an old load never undoes a newer decision's look.
- #1189 `<meta name="color-scheme">` is not visible in the computed `color-scheme` of WebKit; read the tag, and only call the canvas dark when `prefers-color-scheme: dark` matches in the page.
- #1190 A page restored from the history cache keeps its script state; per-site state changed meanwhile must be re-sent at `didCommit` of a back / forward navigation.
- #1191 `XCTUnwrap` records its failure even inside `try?`: never wrap a helper that unwraps in `try?` to "maybe click"; capture the point first.
- #1192 `new RegExp(pattern)` throwing means "ignore the pattern" (as `checkValidity()` does), not "reject".
- #1193 `allowed: <unknown>` must not become an empty alphabet: an empty set contributes nothing.
- #1194 `tools/e2e.sh --wait` can sit behind other streams for the whole 10-minute tool limit: run it in the background and poll the log for `Result (slot2)`.
- **#1195** Three streams that all need per-site answers in one table and one card were split by building the shared part first (store extension, `PrivacySiteSettings`, the card's controls) and forking the streams from it; the only cross-stream bug was the card's toggle ids (#1151). The Workspace's own `saveSiteSettings` deleted the whole row when its generic record became empty, which would have wiped these answers on a zoom reset: fixed on main before the streams started (v23 commit).
- **#1196** When a `WKNavigationDelegate` implements `decidePolicyFor:preferences:decisionHandler:`, WebKit never calls the plain variant. The auto-play / forced-dark stream added it and forwards to the plain variant (where HTTPS-First and link cleaning live), so both run on every navigation; any future feature must keep that forwarding.

### System (#1200–#1249)

- #1200 A test that declares `let browser = try browser` in its first lines shadows the harness property for the whole
  function: after `relaunchSession` it still names the old session's window, so "pinned in the new session" went into
  the old workspace and the new indexer (correctly) saw nothing. Name the early local differently when a test relaunches.
- #1201 A `WorkspaceObserver` that is not a window must answer the window queries so nothing matches (`Workspace` asks
  windows which Space they show and which items they display): a never-matching `currentSpaceID`, no selection, empty
  sets (`SpotlightIndexer.Watcher`).
- #1202 A test host's window order says nothing about which window is "in front", so intents ask
  `SystemIntegration.frontWindowProvider` (default `currentBrowser`) and the private-window tests set it.
- #1203 `AppIntent.perform()` is nonisolated; every body hops to the main actor (`IntentActions`) and intents / entities
  are `nonisolated` structs of Sendable values (`@Parameter` stored properties give a Swift 6 warning for `nonisolated`; it
  is a warning in Swift 5 mode).
- #1204 A Focus filter restore must not undo the user: windows return only if they are still on the filter's Space,
  and a second filter keeps the first remembered Space (what the window showed before the Focus).
- #1205 A Spotlight result for an item removed seconds ago is still possible (the index lags): the indexer keeps the
  last 50 removed tabs' addresses so such a result opens the page instead of doing nothing.
- #1206 A Focus can be on before Aere's workspace exists (the system sends the filter at launch): `FocusFilterController`
  keeps it as `pending` and applies it in `workspaceDidOpen`; a "Focus ended" before that cancels it.
- #1207 A window opened while the Focus is on is adopted (same profile, not private): it shows the Focus Space and goes
  back with the others (`adoptNewWindows()`, run on `NSWindow.didBecomeMainNotification` and when an intent opens a window).
  A window the user already moved is never pulled back.
- #1208 With "mute other Spaces" a `MuteWatcher` (a non-window `WorkspaceObserver`) mutes tabs that appear in / move out
  of the shown Space later. A tab without a web view yet cannot be muted; it is muted at the next workspace or media change.
- #1209 Create Note takes the first 100,000 characters of a Shortcut's text (a whole file handed over must not stall the editor).
- #1210 A page's own title arrives after a tab is pinned / indexed and tells the workspace nothing (`tabDidChangeTitle`
  saves Today tabs only): the Spotlight index kept the first title. The indexer now watches the indexed tabs' observable
  page state (`withObservationTracking`, re-armed at each pass, debounced like the rest).
- #1211 (follow-up, after the app controller wired the hooks) The app calls `workspaceDidOpen` before the launch's
  windows exist (they are restored right after, in the same turn), and `willClose` at every session end. A Focus filter
  that waited for a workspace was applied to no window (and under the test host never moved the session's window), and
  `willClose` wiped a filter still waiting. Now `shutDown` keeps a waiting filter (the system's Focus doesn't end with
  Aere's session), and `workspaceDidOpen` applies what waited on the next turn, when the first window is there; a newer
  filter or "Focus ended" arriving in between wins. A Spotlight result handed to the app before its workspace exists
  (Aere launched by the click) waits the same way (`SystemIntegration.openSpotlightResult`) instead of being dropped;
  junk is still refused at once. Tests: `testFocusArrivingEarlyWindowsOpenedLaterAndLateTabs` now goes between
  sessions with `teardownSession` and lets the relaunch's own hook apply the filter;
  `SpotlightE2ETests.testAResultArrivingBeforeTheWorkspaceOpensWaitsForIt`. No test calls the hooks itself any more. Run on main + this fix (slot 3): Backups, FocusFilter, AppIntents, Spotlight, SpaceSuggest, LiveFolders, Importers, GitHubLiveFolders, DiaImport: 84 tests, 84 passed, 0 WebKit data stores left.
- #1212 A snapshot that fails its own `integrity_check` / `user_version` check is never renamed into a backup
  (`BackupFiles.finishBackup`).
- #1213 `VACUUM INTO` on the store's queue is the whole consistency story: it is one read transaction, later writes
  queue behind it, and the counts for the manifest must be read in the same queue turn (`AereStore.snapshot(to:)`).
- #1214 The Restore button ignores presses for 0.5 s like every card that can't be undone (`BackupRestoreCard`).
- #1215 The restore request is deleted before it is acted on: a restore that crashes must not retry on every launch.
- #1216 A manifest is input. Its paths are checked against the five known roots (`isSafe`) before anything is read or
  copied, so a hostile `../` entry is refused, not followed.
- #1217 Weekly rotation must skip backups that share a day with a daily one, or the second backup of today becomes
  "this week's weekly".
- #1218 Folder-name collisions (two backups in one second) get a `-N` suffix; rotation keeps one backup per day, so the
  suffix name can be reused later. A test must not assume names stay taken.
- #1219 Restore moves the current data aside before moving the staged copy in and rolls back if a move fails; the
  Replaced folder is excluded from rotation and from the listing.
- #1220 Settings restore must run after `AereSettings` was built: `applySettings` ends with `AereSettings.reload`.
- #1221 `PRAGMA integrity_check` of a copy must run before the current files move, never after.
- #1222 QA round, edge cases found by playing a hostile user:
  (a) A backup dated in the future (clock once set ahead) made "last backup" negative-aged, so no automatic backup was
  made until real time caught up; `BackupFiles.newestUsable` ignores damaged folders and anything > 5 min ahead.
  (b) A damaged folder dated later the same day took that day's rotation slot and got the good backup deleted; rotation
  now ignores damaged folders entirely (they take no slot and are never deleted: Aere only deletes what it wrote and can verify).
  (c) `.restore-staging-*` left by a crashed restore was never removed; rotation removes ones older than an hour.
  (d) A backup still running when the session was relaunched cleared the new session's `isRunning` and wrote its
  failure into the new status line; results are now tied to the session token. Toggling the Settings switch also
  left older launch checks pending (duplicate checks): schedules have their own token and a check runs one at a time.
- #1223 Verified without change: symlinked files and folders and `.DS_Store` are not backed up (a link's target is
  never read), odd names (quotes, accents, emoji) round-trip, an unreadable file fails the whole backup with no
  `.partial` and the next press works, an unwritable backup folder fails cleanly, hostile `settings.plist` (wrong types,
  keys outside `aere.*`, `aere.backups.*`, 500 KB value) only imports `aere.*` and readers fall back to defaults,
  two profiles' pictures restore into their own folders, a restore request made twice is won by the latest, a backup
  made in between keeps the pending one, the request is used once over repeated relaunches, `Replaced-*` folders
  pile up (not counted by the cap, never deleted), a 178 MB database backup (8,000 notes) takes 0.7 s with the longest main-actor gap 37 ms.
  (Follow-up, after the app controller wired the hooks) The app calls `workspaceDidOpen` before the launch's first
  window exists, so the restore notice was always deferred 0.2 s and tests that looked for it at once failed: the
  first retry is now on the next turn (the window is made in the same turn), and the tests wait for the card the way
  a user sees it appear. The tests no longer call `storeWillOpen` / `workspaceDidOpen` / `willClose` themselves: the
  restore runs through `startTestSession`'s own `storeWillOpen`, as in a real launch.
- #1224 Dia keeps no Spaces or pinned list in a plain file on this Mac: `StorableProfileContainers.json` holds only the open tabs (`containers[*].tabs[*].contents[*].variant.webContent._0.{title,url}`), `StorableAutoArchive.json` archived ones (not imported). Its Chromium profile sits in `Dia/User Data/<profile>` exactly like Arc's, so detection / profiles reuse Arc's path. The bundle id `company.thebrowser.dia` is a guess (no Dia app is installed here); the icon falls back to a drawn one when the id is wrong.
- #1225 A test that relaunches must not read a local named `workspace` captured before the relaunch: it shadows the test case's `workspace` accessor and silently talks to the old, shut-down session (the "relaunch" test passed rows and read state because the old objects had them). Re-read with `self.workspace`.
- #1226 A stored live folder address was accepted only if it was an http(s) feed; the GitHub source (`aere-github:owner/repo?state=…`) needed a second accepted shape in the model's restore guard, or the folder would vanish at the next launch.
- #1227 A token must never follow a redirect: `FeedFetcher.fetchRaw(sameHostRedirectsOnly:)` refuses a redirect to another host whenever the request carries one.
- #1228 Rate limits are model-wide, not per folder: one 403 / 429 sets `githubBackoffUntil`, every GitHub folder refresh during it sends nothing and says when it will try again; the status is applied one turn later so a refresh storm still sees `isRefreshing`.
- #1229 Only store the ETag when every page was read; page 1's ETag over a half-read list would make the next refresh a 304 on a wrong list.
- #1230 "Review requested" / "assigned" use the search API with `@me`: that only works with a token, so the folder says "needs a GitHub token" without sending anything when none is saved.
- #1231 JSONSerialization turns `true` into an NSNumber that `as? Int` accepts as 1: numbers from the API are checked against `CFBooleanGetTypeID` and for fractions.
- #1232 `Link: rel="next"` is untrusted: only an address on the API's own scheme / host / port with a `/repos/…` or `/search/issues` path is followed, at most 3 pages in all.
- #1233 Test helpers that build "every browser" homes must include each new `BrowserKind` (tile and detection counts compare with `BrowserKind.allCases`).
- #1234 (QA) A GitHub token outlived its profile: deleting a profile removed its folders but left the Keychain item. `LiveFolderModel` now remembers the profile of every GitHub folder that is pruned or deleted and removes the profile's token on the first change that finds the profile gone (`tokenProfilesToCheck`). A token whose folders were all deleted in an earlier session cannot be found this way: the shell area should also call `GitHubTokens.store.setToken(nil, for: id)` from `Workspace.deleteProfile` (out-of-area request below). The Keychain token is also read inside the fetch task now, off the main actor, instead of at every refresh on it.
- #1235 (QA) A redirect made URLSession drop the `Authorization` header: a renamed private repository (301) would have answered 404 after the move. A token request that stays on its own host now carries the header through the redirect (`FeedFetcher`).
- #1236 (QA) Dia: an oversized or unreadable `StorableProfileContainers.json` threw `BrowserImportError.unreadable` and aborted the whole import (bookmarks and history lost); only a privacy refusal (`permissionDenied`) stops it now, anything else is the note "Dia's open tabs". The tab file is read only if it still resolves inside Dia's data folder (a link to a file elsewhere is ignored, no note).
- **#1237** What was learned goes with the profile, but `meta` has no foreign key: `pruneSpaceSuggestMemory(keeping:)` deletes `space_suggest.<uuid>` rows of profiles that no longer exist, when the controller starts and on every save (also bounds the table).
- **#1238** `NLPageEmbedder.minimumScore` (0.8) is a "related enough to list" bar for search, not "belongs in that Space": real cosines were 0.915-0.964 for pages that belong and 0.877-0.932 for unrelated ones, and the winner led the current Space by 0.02-0.13. The bar is 0.91 and the lead 0.05 (`SpaceSuggestThresholds.forEmbedder`); the bag-of-words test embedder keeps 0.2 / 0.12.
- **#1239** A `WorkspaceObserver` that is not a window must be inert: `Workspace` builds `selectedItemIDs`, `warmItemIDs` and picks "the window of the opener" from its observers, so the controller returns empty sets and a nil selection. It must never be given a real `currentSpaceID`.
- **#1240** The settings observer is synchronous (`queue: nil`): with `queue: .main` the "feature switched on" baseline was taken a turn late and a tab opened on the very next line counted as already open.
- **#1241** A host's words say nothing when it is an address or `localhost` (every fixture page is `127.0.0.1`): `SpaceSuggestText.hostWords` drops numbers, `www`, TLDs and `localhost`, so a shared host can't make every Space look alike.
- **#1242** Undo and Never save their lesson asynchronously (store write after the in-memory update): tests read the memory with a poll (`waitUntilAsync`), not right after the click. A fixture request count must be taken after the page loaded: the seeded tab on screen loads too.
- **#1243** (QA) Ten links opened at once each scored on their own thread and embedded every Space tab at the same moment. Scoring now runs one job at a time on a utility queue (`SpaceSuggestController.scoringQueue`), so the shared vector cache is filled once (`testQAManyTabsAtOnce`: at most 9 seeded + 10 pages + 2 embeddings).
- **#1244** (QA) A banner kept the old name after its target Space was renamed, and a Move button stayed for a Space that was deleted (pressing it did nothing). `reconcile` redraws the banner with the new name (the 0.5 s answer guard starts over) and drops the offer when the target is gone (`testQARenamedAndDeletedTarget`, `testTwoWindowsAndAVanishedTarget`).
- **#1245** (QA) The 50-candidate cap refused new tabs for the rest of the session once 50 tabs were waiting for a load that never came; now the oldest waiting candidate makes room. Not covered by a test (50 never-loading tabs).
- **#1246** (QA) New tabs the user hadn't confirmed counted as evidence for the Space they landed in: after two or three Swift links opened in Cooking, Cooking's centroid held code words and every later code link got "stays". Tabs that arrived this session are kept out of the Space centroids until the user pins them or answers Move (`unconfirmed`; `testQAManyTabsAtOnce` fails without it).

## Gap round 2 2026-12-10 (#1250–#1399)

Three areas (security, reading, apps) plus the Lead's wiring. Details: `docs/features/security-2026-12-10.md` (#1250–#1299: pop-ups, Privacy Report, password health, CSV import), `reading-2026-12-10.md` (#1350–#1399: Listen to Page, Reading List, Highlights), `apps-2026-12-10.md` (#1300–#1344: web apps, search suggestions, private window lock). Numbers not listed below were reserved and not used. Lead review fixes after merge: #1400–#1405; Settings window fix #1406, AI page layout #1407, filled Space icons #1408. Next free number: #1409.

- **#1250** `javaScriptCanOpenWindowsAutomatically = false` makes WebKit refuse gesture-less `window.open` before the UI
  delegate is asked: an app that wants to show "pop-up blocked" (or allow a site) must set it to `true` and decide in
  `createWebViewWith` itself.
- **#1251** A gesture is forwarded through `setTimeout` only up to 1 s (WebKit's `maxIntervalForUserGestureForwarding`),
  so a fixture that wants "a window the page opened on its own after a click" must wait longer than that (1.6 s here).
- **#1252** `evaluateJavaScript` / `callAsyncJavaScript` run with a forced user gesture, so windows opened from test
  scripts (the pop-up flood test) and from "Open It" in the aere world count as user-initiated; the flood test still
  exercises the burst limiter, not the per-site gate.
- **#1253** A banner a page can cause must be guarded and re-guarded whenever its content changes: the page can block
  a second window right under the pointer while the user is aiming at Allow.
- **#1254** Count trackers from the per-page deduplicated blocked loads, not WebKit's raw callbacks: one page can report
  the same blocked address many times (retries, srcset), which would inflate the report.
- **#1255** A batched writer must remember which store its batch belongs to: a relaunch (or a test session) swaps
  `AereAppController.shared.store`, and an old batch written to the new store would leak counts across sessions.
- **#1256** Guard batched inserts with `WHERE EXISTS (SELECT 1 FROM profiles WHERE id = ?)`: a profile deleted between
  recording and flushing would otherwise fail the whole transaction on the foreign key.
- **#1257** `NSTextField.accessibilityValue()` returns its text whatever `setAccessibilityValue` was given (it is the
  `NSAccessibilityStaticText` `String?` requirement): a label that must expose a figure to tests overrides
  `accessibilityValue() -> String?` (`PrivacyReportLabel`); `-> Any?` doesn't override anything.
- **#1258** A test that relaunches to prove a report "survives" must close the pages first: the restored, selected tab
  loads again and blocks its trackers again (3 became 4).
- **#1259** On real news sites a large share of what the lists block is the site's own analytics / consent subdomains
  (all 13 on theguardian.com): a third-party-only report shows those sites as tracker-free.
- **#1265** A banner button that does nothing is worse than none: on a page with no site (a `data:`, `file:` or
  `about:` page) `Allow Pop-ups` stored nothing (`siteKey` is nil) and just dismissed the banner, so the next block
  showed it again. Now `PopupBlockedNotice.canAllow` is false for such a page: the banner shows `Dismiss` as its
  primary button (no Allow, no third button) and its message omits "Allow pop-ups for …". Test:
  `testAnswersAreForOneProfileResetWorksAndSitelessPagesOfferNoAllow`.
- **#1266** The card's headline and top tracker row lost the figure: a ten-digit total ended in "… blocked in the la…"
  and a 95-character tracker name was tail-truncated before its " · count". The headline now wraps to two lines and
  tracker names truncate in the middle, so the count stays visible. Test: `testCardWithHugeNumbersAndLongNamesStaysInsideItsFrame`
  (30 days of data, 40 sites on one tracker, 10^9 counts, Light and Dark snapshots `round2-privacy-report-huge-*`).
- **#1273** The async form of `URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:)` in a
  class nested inside a `nonisolated enum` crashed the Swift 6.4 compiler in SILGen (`emitNativeToForeignThunk`; the
  build log shows only "Command SwiftCompile failed", the stack dump is further up). Use the completion-handler form
  in a top-level class.
- **#1274** A shared scratchpad is shared: another stream's run wrote the same `run1.log`, so its "no tests ran" looked
  like mine. Give logs a stream prefix and read the `/tmp/aere-dd-<slot>-<stream>/Logs/e2e/` log for errors.
- **#1275** Reused/weak need no network, so they show before any check; only compromised has a "not checked yet" state.
  Showing nothing until a check would hide the two problems that are certain.
- **#1276** A compromised flag must be tied to the password it was computed for without storing anything secret: the
  login's `modified` time works because every save (update, import replace, the card) bumps it; a stale mark is
  ignored and re-checked quietly. Without a per-session "already re-checked" set a non-breached changed login was
  re-checked on every card load.
- **#1277** The range answer can carry a UTF-8 byte order mark (other clients decode it as `utf-8-sig`); without
  stripping it the first line failed to parse and the whole check failed as unreadable.
- **#1278** `Character.isHexDigit` accepts full-width digits; the parser checks `isASCII` too.
- **#1279** `NSTextField` reports its `stringValue` as its accessibility value and ignores `setAccessibilityValue`
  (its `accessibilityValue()` returns `String?`, the static-text protocol's signature): a marker needs a subclass
  (`PasswordValueLabel.reportedValue`) to expose `compromised,reused`.
- **#1280** Read the file once with a hard cap and check the size first: `Data(contentsOf:)` on a 50 MB file would read
  it all before refusing. `FileHandle.read(upToCount: maxBytes + 1)` tells "too large" apart without reading more.
- **#1281** Bitwarden puts several addresses in one quoted `login_uri` field separated by commas or newlines; the
  first one is the login's site.
- **#1282** A bare `host:port/path` (some managers export no scheme) looks like a URL scheme to a naive `scheme:` test;
  a colon followed by digits up to "/" is a port, anything else (`javascript:`, `mailto:`) is not a website.
- **#1283** Any NUL byte outside UTF-16-with-BOM means binary; checking only UTF-8 validity let a few binary files
  through as one huge "field".
- **#1284** A Swift enum used as a `Result` failure must conform to `Error`; giving a plain status enum `Error` just for
  that is wrong, so the plan returns its own two-case outcome (`AddressOutcome`).
- **#1288** A profile deleted while its check waited for the service got its compromised marks and last-check time written
  back after `forgetHealth` had removed them (and the quiet re-check did the same). Fix: `checkPasswords` / `recheck`
  drop the result when the profile's health state is gone. Test: `testACheckSurvivesTheCardClosingAndAProfileDeletedMidCheckGetsNothingBack`
  (also: the card closed and reopened mid-check shows "checking" with Check disabled, then the marks).
- **#1289** The preview is a snapshot: a login saved by hand while the card was open was overwritten by the file's row
  that had been "new" at preview time. Fix: `performImport` reads the login again before saving a "new" row; a login that
  exists now is kept (counted as kept). Test: `testAStalePreviewNeverOverwritesFormulaCellsStayTextAndAnUnendingQuoteIsRefused`.
- **#1290** When Check was pressed while another check (the weekly one) already ran, the card kept saying "Checking
  against known data breaches…" for good. Fix: the status is cleared; the running check's result arrives by notification.
- **#1291** A quote that never closes made the parser swallow every following row into one field and import a
  truncated file silently. Fix: `PasswordCSVError.unterminatedQuote` refuses the file ("never cut"). Same test.
- **#1296** CSV addresses with a backslash or a user name: `URL(string:)` percent-encodes a `\` and reads `https://evil.example\@good.example` as user `evil.example%5C` at host `good.example`, while WebKit (WHATWG) treats `\` as `/` and the host as `evil.example`. An imported row could land on a site its address doesn't seem to name. `PasswordImportPlan.origin(ofAddress:)` now refuses any address containing `\` or a user name / password ("address not readable"); `PasswordImportE2ETests.testHostileFilesAreRefusedOrTheirBadRowsSkippedWithReasons` has both rows.
- **#1297** Quiet re-check after a big import: Opening the Passwords card quietly re-checks logins changed since the last check; after importing 10,000 rows that meant ~10,000 range requests nobody asked for. `PasswordManager.maxQuietRecheck = 50` (PasswordHealth.swift): more changed logins wait for the next weekly or pressed check.
- **#1298** The report's daily prune keyed its store by `ObjectIdentifier`: A relaunch's new `AereStore` can get a freed store's address, so the new store looked already pruned that day. `PrivacyReportRecorder` now keeps a weak reference and compares with `!==`.
- **#1299** A restored page recorded its trackers again: `PrivacyReportE2ETests.testForgetThisSiteClearBrowsingDataAndThirtyDayRetention` left its fixture pages open; the relaunch restored and reloaded the selected one, which blocked (and counted) its tracker again, so the total after the relaunch was 2, not 1, depending on timing. The test now closes the pages first, as the relaunch scenario of the other test already did. The CSV check for #1296 also runs after the scheme check, so `android://hash@…` stays "not a website address".
- **#1300** The Swift 6.4.4 front end crashed (SILGen `emitNativeToForeignThunk`) emitting the module for an `async` `URLSessionTaskDelegate` method (`willPerformHTTPRedirection … async -> URLRequest?`) under `-experimental-skip-non-inlinable-function-bodies-without-types`. The completion-handler forms compile; use them for Objective-C delegate methods in this target.
- **#1301** The session's app list was read in a `Task` started at the workspace switch, but `create` enqueued its save first, so the read returned the new row without its launcher path and overwrote the newer in-memory record (the launcher test found `launcherPath == nil`). The read now only adds ids not already known and not removed in this session.
- **#1302** WebKit reads a page's `<link rel=manifest>` itself (a request appeared in the incognito test though Aere fetched nothing). Tests tell Aere's fetches apart by the URLSession user agent (`CFNetwork`).
- **#1303** `URL.path` drops a trailing "/" (`/wa/app/` reads `/wa/app`): compare scopes with `path(percentEncoded:)`.
- **#1304** Real sites with service workers keep the session's data store "in use (by network process)" past teardown; the next class's sweep removed it, but the run reported a store left. The real class restarts the Networking process before teardown.
- **#1305** A host has no say in a same-tab main-frame link's policy, so the scope rule is a bubble-phase click listener in the "aere" world of web-app tabs only (trusted, unmodified primary clicks on `<a>` / `<area>` the page didn't cancel, no `download`, same-window target) that cancels the click and reports it; the native side re-checks main frame, sender web view, shape, http(s), out of scope, and allows ≤ 5 per tab per 10 s. Redirects and script navigations are not caught, on purpose (sign-in flows).
- **#1306** `withTaskGroup` can't time out a child awaiting a `CheckedContinuation` (the group waits for every child): the page-hints read is a one-shot continuation resumed by the reply or a 3 s timer.
- **#1307** Profile deletion before the app list was read would have left launchers on disk: launchers carry `AereWebAppProfile` and the deletion also sweeps the launcher root by profile.
- **#1308** The card's snapshot showed the start address drawn over the icon buttons (fixed heights added up to more than the icon); the buttons are now placed under the address.
- **#1309** The hidden standard close button makes `NSWindow.performClose` beep: `WebAppWindow` closes directly after asking its delegate (⌘W and File ▸ Close Window).
- **#1315** Pressing Add twice (or Return then the button) before the card closed made two apps, two launchers (`X.app`, `X 2.app`). The card now accepts one Add (`addRequested`, button disabled; `addFailed()` re-enables it) and `WebAppCenter.create` returns the existing app when the profile already has one with the same start address (it opens it).
- **#1316** Add pressed while the site was still being read made an app from the quick draft (no theme colour, scope = the page's folder, an initial) even when the manifest said otherwise. Add now waits for the discovery answer (`apply(_, ready: true)` submits a waiting Add; a failed discovery applies the quick draft so a waiting Add isn't lost).
- **#1317** A late discovery answer replaced the icon the user had just picked (Initial / Site Icon / Choose…); only a typed name was protected. The card tracks `iconEdited`.
- **#1318** An initial icon was drawn for the name the card opened with, not the name typed later: it is redrawn from the final name when Add is pressed.
- **#1319** File work (icon write, launcher write, delete) ran as independent detached tasks. A rename racing the first write, or a removal right after creation, left stray launchers (`A.app B.app C.app D.app Final.app` after four renames) and an orphan icon file. All file jobs now run one after another (`WebAppCenter.enqueue`).
- **#1320** Launcher paths read back from disk are resolved (`/private/tmp/…`) while the recorded path is not: compare with `resolvingSymlinksInPath()` in tests.
- **#1321** (orchestrator review) `WebAppFetcher` is a `nonisolated enum`, but with approachable concurrency a nonisolated `async` function runs on the caller's actor: awaited from `WebAppCenter.discover` (main actor) it read the manifest / icon bodies byte by byte (up to 256 / 512 KB) and decoded icons (up to 2048 px) on the main thread. `discover` now runs `manifest` and `firstIcon` inside `Task.detached(priority: .userInitiated)`. Rule: a `nonisolated` helper that must leave the main actor is called through `Task.detached` (or marked `@concurrent`), as FeedFetcher / LinkFetcher already do.
- **#1325** The Swift compiler crashed while building the async forms of `urlSession(_:task:willPerformHTTPRedirection:newRequest:)` / `didReceive challenge:` in a `nonisolated final class …: NSObject, URLSessionTaskDelegate, Sendable`. The stack was SILGen `emitNativeToForeignThunk`, "Command SwiftCompile failed", with no diagnostic. The fix was to use the completion-handler forms. If a build fails with no error line, look for a stack dump naming the declaration.
- **#1326** Ecosia's suggestion address answered 503 to the plain CFNetwork User-Agent and 200 to a Safari one; Brave, Kagi, Google, Bing and DuckDuckGo answered either. Requests now send the same User-Agent the web views send (`SearchSuggestionsController.userAgent`). The real-site run found this. Its offline guard is the fixture test, which asserts that the request's User-Agent contains `AppleWebKit`.
- **#1327** Each keystroke now only restarts a timer. The fetch, the 64 KB cap and the JSON parse run in a detached task, and the main actor only applies at most 8 cleaned strings. Measured: median ~1 ms per key both off and on (table above).
- **#1328** Cancelling a `URLSession` task doesn't stop an answer that is already on its way back. Each keystroke bumps a generation, and an answer from an older generation is counted in `staleAnswersDropped` and ignored. That is why rapid typing shows only the last text's rows.
- **#1329** Clearing the rows on every keystroke made them flicker while a word was being typed. They now stay while the new text extends the text they answered, and are cleared otherwise (deleting, a different word, the setting turned off, the bar closed).
- **#1330** Covering a page with a card would leave the page in window pictures, in the accessibility tree and one hit test away. Swapping `window.contentView` for the lock view takes every web view, the sidebar and the header out of the window in one assignment. `BrowserWindowController.rootView` holds the old content strongly, so unlocking re-attaches the same views. WebKit treats a web view with no window as hidden (no paint, throttled timers) and never reloads it.
- **#1331** Opening the Command Bar closes an open Peek (`showCommandBar` → `rootView.dismissOverlay()`, existing behaviour). A lock run from the Command Bar therefore never sees a Peek. The Peek case is tested with the sleep trigger instead.
- **#1332** A Touch ID answer can arrive after the screen locked again while the prompt was up. `lockGeneration` is bumped by every lock that reaches a window. An answer to a prompt started before the latest lock unlocks nothing and says "Locked again while unlocking".
- **#1333** The window title follows the page through an `ObservationLoop`. Returning early while locked, before reading `displayTitle`, would stop the loop tracking the title, which would then be stale after unlocking. The loop reads the title first and only then skips the assignment while locked. Unlocking also sets the title once.
- **#1334** `pauseAllMediaPlayback` followed by `setAllMediaPlaybackSuspended(true)` stops the page's media and keeps it from starting. Lifting the suspension on unlock doesn't restart media that was paused: the test checks that `audio.paused` stays true.
- **#1335** The XCTest host must not observe the real screen-lock notifications: locking the developer's Mac during a run would lock the test windows. The controller observes a private `NotificationCenter` there under the same names. Tests still drive the real observer → setting check → `lockAll` path.
- **#1341** A print or save sheet attached to the window is not in `childWindows` and not in the content view, so the lock left it on screen showing the page. Locking now ends every sheet with Cancel.
- **#1342** A Space swipe held in the fingers (or a slide settling) when the lock came never got its `.ended` (events are not passed to the tracker while locked), leaving the tracker active behind the card. The lock now cancels the tracker and lands the slide.
- **#1343** The digit-run rule counted only ASCII digits and only the separators space, dash, dot and slash, so `١٢٣٤٥٦٧`, `１２３４５６７８` and `4111,1111,1111,1111` left the Mac. It now counts any decimal digit and also `, _ ( ) · NBSP` between digits.
- **#1344** A request already started could still show its rows after Settings turned suggestions off (the setting was read only on a key press). `fire` now re-reads it before sending, and the debounce can't outlive the switch.
- **#1350** Reader kept breadcrumb rows whose class names don't say "breadcrumb" (NPR's `slug-line`: "NPR > Economy"), so Listen read them as the second sentence. Fix: a short `<p>` made only of two or more links and separators is furniture, whatever its class. Found by the real-site run; offline regression in the fixture article.
- **#1351** The player and the Reader card update through `ObservationLoop`, which runs on the next main-actor turn: right after a click the controller's state is new but a view's accessibility value / enabled state is one turn behind. Tests wait for the view (`waitUntil`) and assert the controller directly.
- **#1352** `TabWebState.pageLanguage` is usually still nil when Listen is chosen right after the page loads (the detector runs after load): the first test read an `lang="en"` page with the system's `en-US`. Listen now checks the detector again when its plan is ready and switches language and voice before the first sentence.
- **#1353** The engine has no tab-closed callback that a feature can hear (`WebKitTab.close()` tells notifications, extensions and translation directly). Listen watches with a 0.25 s timer that exists only while a session does; a proper hook is requested (below).
- **#1354** Stopping on every main-frame commit would stop the reading when the user goes back to a tab the background-tab budget had put to sleep (waking reloads the same address). Only a commit of another address (fragment ignored) stops it.
- **#1355** The player is a subview of `BrowserRootView`; an overlay card shown after it (Reader) sits above it, so a click meant for the player would land on the overlay's backdrop and dismiss Reader. The Reader card lifts the player to the front when it appears.
- **#1356** `AVSpeechSynthesisVoice.speechVoices()` includes Personal Voice entries; using one asks for authorization (a system prompt). They are never listed, nor novelty voices.
- **#1357** `AVSpeechSynthesizer.write(_:toBufferCallback:)` calls back off the main thread; under main-actor default isolation the callback must be built in a `nonisolated` function (the opt-in real test does this).
- **#1358** A pause the user pressed was undone by mute / unmute: `muteChanged` set `isPausedByMute` whenever the tab was muted, even with the session already paused by the user, so the unmute resumed it. Only a reading the mute actually interrupts (`playing` or `preparing`) is the mute's to resume now.
- **#1359** The player's `update()` read `controller.voices` on every sentence, and each read listed the system's voices (`AVSpeechSynthesisVoice.speechVoices()` on the main thread). The list is cached per session and language (cleared at `start`); `RecordingListenSynthesizer.voiceLookups` counts the asks (≤ 3 over six sentences is asserted).
- **#1360** A page without spaces (or a long unbroken emoji / CJK run) was cut hard at 600 UTF-16 units, which could land between the two halves of an emoji; the utterance ended in a lone surrogate (spoken as U+FFFD). The hard cut now backs up to a composed-character boundary. Detail: `String.contains("\u{FFFD}")` is false for such a string; the test looks at `unicodeScalars`.
- **#1361** Closing a window did not end the reading: a closed persistent window keeps its `NSWindow` and (saved-session) tabs, so `checkStillThere` saw a live window and the voice went on with no player. It now asks `AereAppController.browserControllers` whether the window's controller is still open.
- **#1362** WebKit loads a web archive given to `load(_:mimeType:characterEncodingName:baseURL:)` as one main-frame
  navigation to the base address (type `.other`), not a second one for the archive's main resource. The viewer
  allows only that until it finishes; everything after it is a link to open elsewhere.
- **#1363** `createWebArchiveData` records the page as it is; a lazily loaded image that never scrolled into view
  isn't in it (Wikipedia's infobox logo).
- **#1364** `ScribblePen.loop(...).cgPath` needs `import SwiftUI` under `MemberImportVisibility` (the property
  comes from SwiftUI's Path), even in an AppKit view file.
- **#1365** A feature that must follow tab closes and profile deletes without editing `Workspace` can register a
  `WorkspaceObserver` that shows no Space (random `currentSpaceID`, empty display sets): `Workspace` picks windows
  by those, so it never sends it window work.
- **#1366** "Try Again" must know whether a failing tab still exists; a copy opened from elsewhere has none, so it
  opens the page in a tab instead of only closing the card.
- **#1367** The viewer let through *any* main-frame `.other` navigation to the page's host (or a non-web scheme) until
  the first `didFinish`. A hostile copy's `<meta http-equiv=refresh>` or script-free redirect started before the load
  ended could pass as "the archive's own load". Now only the first main-frame load is allowed (`allowedMainLoads.isEmpty`).
  Measured on a copy with a 2 s refresh to `file:`, a `javascript:` / `file:` / `data:` link, a `target=_blank`
  `file:` link, a form post, an iframe and an image on the network: the card never navigates, the refresh / form /
  script never reach the network, only a plain `target=_blank` web link opens, as a tab. Known limit: a resource the
  archive lacks (an image that failed to archive, a lazy picture) is still requested from the network (no cookies, the
  page address as Referer). A content rule list that blocks web loads also blocks the archive's own stylesheet and
  pictures (measured: the archived `h1` colour was lost), so it was not used; it matters only when the site is
  reachable, since the viewer opens on a network failure. See Decisions.
- **#1368** Re-adding a page already in the list reads the old row first, then takes the copy, then writes the row. A
  delete during that window was undone (the upsert brought the row back) and a copy could be written for nothing. The
  add now re-checks the row before and after the file write and drops the file and the add when the row is gone.
- **#1369** A copy no row names (crash between the file and its row, a row removed by hand) was never removed.
  `ReadingList.attach` now sweeps copies unknown to the store at first use in a launch, skipping files written in the
  last 120 s (an add may be between its file and its row).
- **#1370** A network failure arriving while another saved copy was on screen marked its watch as "shown" and never
  showed its own copy later. The flag is cleared when the card is busy.
- **#1371** (checked, no bug) Remove-after-reading with Back: leaving the item's page by any route ends the watch and
  removes the item, so going Back to it later does nothing to a row that no longer exists.
- **#1372** (checked, no bug) Titles with bidi controls / newlines / 10k characters, credentials in addresses, 3,000
  character queries, IDN hosts and non-http pages go through `ReadingListText` unchanged; addresses over 8,192
  characters are refused with a notice.
- **#1373** (checked, no bug) A private window's Library lists Downloads only; a normal window's add never reaches
  it; two normal windows' open Library cards follow adds, read marks and deletes made through the other.
- **#1374** The CSS highlight registry (`CSS.highlights`) and `document.adoptedStyleSheets` belong to the document, not to a content world: ranges set from the aere world are drawn, and the page's own scripts can read them (`CSS.highlights.get('aere-hl-yellow')` gives the ranges, so a page can tell what was highlighted). Only Aere's fixed colour CSS is added; the quotes never reach the page world as strings, but the ranges do. Decision to confirm below.
- **#1375** Under the test host a drag sent through `window.sendEvent` selects nothing (the inactive app's first-mouse gate, #36); calling the web view's own `mouseDown` / `mouseDragged` / `mouseUp` with real `NSEvent`s selects text like a person's drag. The floating button's click goes the same way.
- **#1376** A page-world `history.pushState` can't be hooked from the aere world (each world has its own `history` wrapper). The tab's address changing with no commit is the signal: `HighlightsController` watches `TabWebState.url` with `ObservationLoop` and asks the script to `check()`. popstate / hashchange / `navigatesuccess` cover the rest.
- **#1377** `Element.checkVisibility()` returns false for `display: contents` (no box of its own), although its children are drawn. A visible-text walk that rejects invisible subtrees must look inside such elements (MDN's `<main>`).
- **#1378** Context (prefix / suffix) is taken from the same folded text the search runs on, across block boundaries (the stored prefix of the second paragraph's quote starts in the first paragraph: ". The lighthouse keeper wrote a "), and is compared without trimming, so a boundary space never shifts the score between two repeats.
- **#1379** A selection inside a focused `<input>` is not the document selection: `getSelection()` reads collapsed, so "is a form field focused" must be checked before "is the selection empty", or the refusal says "select some text" instead of naming the field.
- **#1380** The page's list must be loaded before a new highlight is counted against the 200 cap: the script says `hello` (which reads the list) before its first `create` on a page, and the native side refuses a `create` with `loading` if the list still isn't in memory, rather than counting from zero.
- **#1381** (found while running the neighbouring suites, not caused by Highlights) `NotesE2ETests.testFormattingListsChecklistsAndLinks` can hang forever: its checklist click (`clickInWindow` at `markerRect`, `NotesE2ETests+Smoke.swift`) is a synchronous `window.sendEvent` mouse-down; when it misses the box, `NSTextView.mouseDown` runs its own tracking loop waiting for a mouse-up that the test only sends after `sendEvent` returns (sampled: main thread in `-[NSTextView mouseDown:]` → `nextEventMatchingMask`). It hung once in a seven-class run while another slot was testing and passed 25/25 on its own right after. A fix belongs to Notes' test helper (post the mouse-up with `NSApp.postEvent(_:atStart:)` before sending the mouse-down, as AppKit's own tracking loop reads it from the queue); not changed here.
- **#1382** A click or right-click on nested highlights always found the first one made (the outer), so the inner could not be edited by clicking it. `highlightAt` now returns the shortest quote under the pointer (the newest on a tie). Test: scenario 1 of `testQAOverlaps…` (failed before).
- **#1383** The same words highlighted twice (a second menu pick, a double press: two `create` calls both read the selection before the first answer cleared it) made two rows; "Remove" then left a marker behind. A `create` whose text, prefix and suffix equal an existing highlight of the page recolours that one and returns its id. Test: scenario 2 (`Promise.all` of green and blue: one highlight, blue).
- **#1384** A page that assigns `document.adoptedStyleSheets` (frameworks do) or calls `CSS.highlights.clear()` made every marker vanish until a reload, and nothing redrew them: the observer had stopped. `reassert()` (throttled to 250 ms) runs on scroll, focus, `visibilitychange` and a mouse-up and redraws if Aere's style sheet or a colour's `Highlight` is gone. A snapshot taken right after the script says "drawn" can still show the page: the tests wait for the pixel. Test: scenario 1 of `testQAHostile…` (failed before).
- **#1385** Esc left the floating button on screen (it only hid on scroll, mouse down or an emptied selection; Esc does not clear a selection). Now hidden on Esc. Shown on the old code by a scratch probe (the button stayed shown after a dispatched Esc); regression: scenario 3. The observer's retry delay was a flat 500 ms: on a very large page that churns, one page walk per 500 ms is real CPU for 30 s. It is now `max(500 ms, 5 × the last walk's time)`. Found by reading; the counter test (`builds` ≤ 8 in 3.2 s) passes now and was not run on the old code (the test stopped at an earlier failure).
- **#1386** The page script folded white space with `\s` (which includes U+FEFF and not U+0085) while the page text model used an explicit list and Swift's `isWhitespace` (U+0085, U+1680, not U+FEFF) folded the stored quote: a quote with a NEL or a zero-width no-break space inside never matched its page again ("Not found"). One shared set in the script (`WS`, the same as `Character.isWhitespace`). Test: `testQAExotic…` scenario 2 (failed before).
- **#1387** Selections past the 4,000,000-character model cap said "Select some text on the page" (the span was not found). The model now says it was truncated and the script refuses with `huge` ("This page is too long to highlight text this far down."). Test: `testQAMarkers…` scenario 2 (failed before).
- **#1388** The player stayed where it was when the sidebar collapsed or expanded (the page card grows / moves; the player only repositioned on a window resize). The 0.25 s watch timer now re-places it (`place()` returns early when the frame is unchanged, so an idle tick redraws nothing).
- **#1389** (test-only, no code) `location.reload()` after a `pushState` reloads the new address, which differs from the one Listen started on, so it correctly ends the session. The scenario reloads first.
- **#1390** `ListenToPage.isWatching` (timer or mute observation alive) is exposed so tests prove nothing runs when idle: after Stop, window close, navigation and relaunch it is false and no utterance appears later.
- **#1391** Reader card on another tab than the one being read: no mark, button offers Listen (not Pause); Listen there replaces the first session (one player); close and reopen of the card re-marks the sentence being read. All held without a change.
- **#1396** Closing a private window did not drop its highlights from memory: the prune ran only once more than 32 tab states existed, so private quotes stayed in `HighlightsController` for the whole session (not reachable from any UI, but private data outliving its window). `prune()` now runs at every commit for the incognito profiles that no open window owns. Test: `testQAHostileTitles…` scenario 3 (failed before).
- **#1397** A Library "open" whose highlight was not found left a jump request behind (the script kept `scrollTo`; the native side kept `pendingScroll`): minutes later, a lazily loaded paragraph or the next change to the page's list scrolled the page. Both are now good for 20 s. Found by reading; no test (a 20 s wait).
- **#1398** A highlight's page title came from the tab's own title when the page sent none (not capped: a 100,000-character `<title>` would have been stored). It is folded and cut to 300 like the page's. A plain click on a marker opened the Edit card on the first click of a double or triple click (selecting a highlighted word or paragraph popped the card); the click is now acted on 350 ms later, cancelled by a second click or a non-empty selection. Titles: `testQAHostileTitles…` scenario 1 (the title of the page the script reports was already cut; the fallback is only reached for an empty one: by reading). The multi-click cancel is not driven by a real double-click event (`clickDirectly` sends click count 1): untested.
- **#1399** The floating button was built from markup (`<style>` element, `style` attributes) which a strict Content-Security-Policy can block; it is now built through the CSSOM and a constructed style sheet. WebKit appears to exempt the aere world from the page's policy (the old build drew a 16 × 15 dot on the strict page too), so this is hardening, not a bug I could show; the test only asserts the bar is a flex box and the dot 15 pt wide. Same finding for the existing tests' helper visibility: the worker's test helpers are internal (not private) so the QA extension can use them.

### Gap round 2 — Lead review after merge (#1400–#1405)

- **#1400** Highlights put its constructed style sheet into `document.adoptedStyleSheets` on every page, highlights or not (its `redraw` ran on every page load), which a cookie-banner QA test caught as "CSS added to the page". `redraw` now returns early when the page has no highlights, deletes the registry entries and takes the sheet out again after the last highlight is removed. A page feature that installs on every page must leave a page it has nothing for untouched.
- **#1401** A link from another app with a locked private window in front opened a private Little Arc on the locked session (its pages and cookies, no Touch ID), and a `.tab`-routed link was added, unseen, to the locked window. `handleExternalURLs` and `openLittleArc(privateWorkspace:)` now treat a locked private window as if it weren't in front. Any new path that opens content "in the front window" must check `privateLock.isLocked`. Test: `PrivateLockE2ETests.testLinkFromAnotherAppNeverOpensInTheLockedPrivateSession`, using the new test-host hook `AereAppController.frontBrowserForTests` (no window becomes key or main on request under the non-intrusive host).
- **#1402** A deleted profile's Reading List saved copies (web archives of possibly signed-in pages) stayed on disk unless the Reading List had been used in that launch: the only remover was a workspace watcher created on first use. `Workspace.deleteProfile` now calls `ReadingList.profileWasDeleted(id)` directly. Data removal must never depend on a feature having been touched in the current launch.
- **#1403** `PasswordManager.importPlan` built its first plan (URL parsing for up to 50,000 rows) synchronously on the main actor; only the second build was detached. Both run in `Task.detached` now. Under `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, an `async` method on a main-actor type runs its synchronous lines on the main thread.
- **#1404** The pop-up notice was rebuilt for every blocked `window.open`, so a page calling it every 300 ms kept the banner's 0.5 s press guard restarting (buttons never pressable) and the main thread building views. The banner for the same notice is now updated in place (`TabNoticeView.updateText`, count as the accessibility value) and rebuilt only when the notice or its Allow offer changes; "Open It" opens the address the banner shows, never one swapped in later.
- **#1405** Two Settings ▸ Privacy rows were cut off (the search-suggestions note and the private-lock label); `SettingsTabsE2ETests` measures every row in Light and Dark. Settings rows and notes must fit one line at the window's width.

### Settings window taller than the screen (#1406, owner's report 2026-12-10)

- **#1406** The AI tab (13 feature switches, most with a note, then "Ask AI with") made a page taller than a laptop screen (visible height 1,084 pt on the owner's 1728 × 1117 display), and the Settings window took each page's full height with no scroll view and no `.resizable` style, so the last rows sat below the screen edge with no way to reach them. Tests passed because they only compared the window's content height with the page's height, never with the screen's. Fix: every page sits in its own `NSScrollView` (`aere.settings.pageScroll.<id>`, overlay scroller, no horizontal scrolling) below the tab strip; the window is sized to `AereSettingsTabsView.fittedSize(for:on:)` (the page's height, capped at the screen's visible height minus the title bar and a 12 pt margin, at least strip + 200 pt) and moved up if its bottom would leave the screen; the window is `.resizable` in height only (`contentMinSize` / `contentMaxSize` width = 576, max height = the page's height), `.fullScreenNone`. A tab switch shows the new page from its top. Lesson: a window sized from its content needs a check against the screen it opens on, and a test that measures against `NSScreen.visibleFrame`, not against the content.
- **#1407** (owner, same day: "the layout of the AI settings is horrible, why is it all vertical") The AI page was one column of 11 switches with their notes, about 1,250 pt tall. It is now three groups ("When you ask", "History", "On their own · on power or battery ≥ 50 %", `AISettingsPageView.featureGroups`) of two tiles per row (switch, short name, one or two lines; `tileText(_:)`; the switch keeps the feature's full title for VoiceOver), the status sits on the master switch's row, and "Ask AI with" puts its picker beside the label. The page fits a 14-inch MacBook Pro's default display without scrolling (checked in `SettingsTabsE2ETests`, snapshots `settings-ai-light|dark.png`). Also: the owner was still running build 575 from `/Applications` when reporting that #1406 didn't work; ask which build is installed before concluding a fix failed.
- **#1408** (owner: "the icons for spaces should also have the color filled into the icon") A symbol icon is now filled with its Space's colour: `SpaceIcon.draw(…, look:)` draws the symbol's solid variant (`fillVariants`, e.g. `house` → `house.fill`) filled with the Space's colours (one colour, or two / three running corner to corner) and the ink outline on top; used by the sidebar's Space dots, the Library and the Command Bar's "Switch to Space" row (`spaceLookProvider`). Two findings: the sidebar's own blend (`SpaceBackdrop.drawBlend`, soft washes over an average) reads as one muddy colour at 16 pt, so icons use a plain corner-to-corner gradient; and the chrome's tints are pale on purpose (text contrast), so icons mix 75 % of each stop's own colour in. The ink theme keeps the plain ink symbol (an ink fill under an ink outline is a blot); emoji keep their own colours.

### Updates never reached beta users (#1409, owner's question 2026-12-10)

- **#1409** Betas 1–4 could never update themselves: `SUPublicEDKey` was empty (so `AereUpdater` never created Sparkle), and even with a key the feed `releases/latest/download/appcast.xml` would have found nothing, because GitHub's "latest release" never includes pre-releases and every release is a pre-release. The feed is now `appcast.xml` on the public repository's `main` (raw.githubusercontent.com), written by `tools/update-appcast.sh` and pushed with each release; the key is set and `SUAutomaticallyUpdate` is on. An update feed must not depend on GitHub's "latest" while releases are pre-releases; and a release that turns updates on can't reach copies already installed, so their users install it by hand once.

### Onboarding refresh (#1410, owner 2026-12-10)

- **#1410** Onboarding still described the M8 browser: Import said "bookmarks and history" although Arc / Zen / Dia bring Spaces and tabs, Customize offered "Always reduce motion" (Aere already follows macOS) but not the one new privacy choice (search suggestions, off), and Done named only ⌘T. Fixed in text and controls (docs/features/onboarding.md "Refresh"). Lesson: adding two notes overflowed the Customize panel by 13 pt with no visible error (the default-browser note just ran under the bottom bar); the test now checks every form control lies inside the panel. A change to an onboarding panel needs that check and a look at the snapshot.


### Update card (#1411, owner 2026-12-10)

- **#1411** Sparkle's standard update window looked dated next to the rest of Aere. Replaced by a custom `SPUUserDriver` (`AereUpdateDriver`) feeding `AereUpdateCenter`, drawn as the sidebar's `UpdateCardView` with a hover celebration (docs/features/updates-and-releases.md "The update card"). Lessons: (1) Sparkle asks two different yes/no questions with the same `SPUUserUpdateChoice` reply type ("download / install this update?" from `showUpdateFound`, "install and relaunch now?" from `showReady(toInstallAndRelaunch:)`): one Restart button must know which one is pending (`replyRelaunches`), or it answers the relaunch question by starting another prepare and the card sticks at "Almost there…". (2) In Swift 6 the user-driver method is `show(_:reply:)` (the Objective-C `showUpdatePermissionRequest:reply:` is renamed). (3) In an `async` test, `RunLoop.main.run(until:)` does not run main-actor tasks (the test itself is one), so an `ObservationLoop` update never lands; wait with `Task.sleep`. (4) Under the test host no browser window is key or main; code that acts only in "the front window" must ask `AereAppController.shared.currentBrowser`, and the test sets `frontBrowserForTests`. (5) A one-shot animation's start time must be dropped when its card hides, or the next showing starts mid-celebration.

### Betas refused on other Macs (#1412, owner's report 2026-12-10)

- **#1412** Beta 7 downloaded on a new Mac: "Apple could not verify … is free of malware". Every beta was signed with the Apple Development certificate (the only identity on the build Mac) and never notarized; the warning was expected, not a bug in the dmg. Fix: `tools/make-aere-browser-dmg.sh` prefers a Developer ID Application identity, re-signs every nested piece of code inside-out with it (`--options runtime --timestamp --preserve-metadata=identifier,entitlements,flags`), refuses to go on if any Mach-O inside isn't signed by Developer ID, signs the dmg with a secure timestamp (was `--timestamp=none`), notarizes (`notarytool --wait`, Apple's log printed on refusal), staples and runs `spctl`. Lessons: (1) Sparkle's SPM binary ships `Autoupdate`, `Updater.app` and both XPC services ad-hoc signed, and Xcode's sign-on-copy re-signs only the framework's top level, so a Developer ID build from Xcode alone still fails notarization; nested code must be re-signed deepest first. (2) GitHub's repository page shows no "Latest" release while every release is a pre-release (same cause as #1409); the betas sit under Releases / Tags.

## Download activity and stale tooltips (#1413–#1414, owner's report 2026-12-10)

- **#1413** A finished download's folder button said "Cancel Download" on hover: `ScribbleIconButton` copied its label into `toolTip` once at init, and `ScribbleLabels.identify` relabels only the accessibility label. `ScribbleIconButton` / `ScribbleToggle` now move a mirroring tooltip in `setAccessibilityLabel(_:)` (a custom tooltip stays); this also fixed Play / Pause and Mute / Unmute in the sidebar mini-player and the miniplayer HUD, and the update card's Close / Cancel. Test: `testIconButtonTooltipFollowsRelabelButKeepsACustomTooltip`, `testDownloadsButtonShowsActivityAndFinishedRowSaysShowInFinder`.
- **#1414** `DownloadsActivityButton` sets a landing only when its clock may run; with Reduce Motion or under the test host a pending landing would never clear and the idle button would keep its custom face. Details: `docs/features/download-activity-2026-12-10.md`. Review follow-up: a landing cut short (window hidden or occluded, sidebar folded away within the 0.6 s) used to keep `landingStart` with no clock, holding the landing face in `.idle`; `updateClock()` now drops a landing whenever the clock may not run, and `draw` reads `isLanding`, not `landingStart`. A landing also needs something to have finished in the run (`BrowserWindowController.refreshDownloadActivity`: `runningDownloadIDs` + `downloadRunFinishedSomething`): a cancel, a failure or a switch to another profile's Space ends the run without a burst.

### Tidy Tabs never tidied a small Today (#1415, owner's report 2026-12-10)

- **#1415** Six mixed Today tabs: "Tidied 0 tabs into 0 folders", and no model call at all. Cause: `.auto` with embedding assets always clustered first, and clustering mean-centres the set (`TidyClustering.centered`). Centred vectors sum to zero, so the average pairwise cosine is about −1/(n−1): two tabs can never meet the 0.20 threshold, and at six tabs the real `NLContextualEmbedding` put every pair below it (measured: raw cosines 0.84–0.91, centred −0.42 to 0.00; account.apple.com vs developer.apple.com −0.11). No cluster returned an empty plan before any model call, and the command applied it and called it a tidy. The threshold had only been tuned on 16–120-tab sets, and the suite's bag-of-words fake embedder clusters small sets fine. Fix: below `TidyTabsPlanner.embedMinimumTabs` (12) `.auto` uses the model-only path (vocabulary + assignment); a clustering run that finds nothing falls back to it when the tabs fit one call; an empty plan is "no groups" (`TidyTabsWindowState.Result.noGroupsFound`, notice "These tabs don't share a topic, so nothing moved."), not a malformed answer, and never reaches `applyTidy` (existing folders still never dissolve); `AIService` logs every request's outcome at `.notice` so macOS keeps it (at `.info` six days of logs couldn't say whether any feature reached the model). Real model, three runs each: six related tabs in two pairs → the two pairs grouped (2 calls, 2.4 s); six unrelated tabs → "no groups" (2 calls, 2.6 s). Also checked: Summarise, Ask and link previews reach the real model (`RealPageAIE2ETests`, `RealLinksAIE2ETests` 9/9), and WebKit on macOS 27.3 still declares `_webView:mouseDidMoveOverElement:withFlags:userInfo:` in `WKUIDelegatePrivate`. Lesson: a fake that clusters easily hid a pipeline that could not cluster small sets; any threshold tuned on large sets needs a small-set real run.

### AI extras checked on the real model (#1416, 2026-12-10, rule 5)

- **#1416** The four AI extras that had only run on fakes, on the real model / embedder with everyday inputs (`RealAIExtrasE2ETests`, new; `RealSpaceSuggestE2ETests`, `RealTidyTabsQualityE2ETests.testRealTidyTitlesAnswerAcceptance`). (1) **Command Bar answers were mostly empty:** a short question ("pasta recipe") scores 0.65–0.90 against a tab title on `NLContextualEmbedding`, and the fixed 0.8 floor dropped 9 of 12 right answers although the ranking put the right tab first 10 times in 12. Fix: `MeaningMatch` (VectorMath.swift) keeps a match that clears the minimum or leads the 5th-best score by 0.06 (candidates from 0.70), and a tab sharing a word with the question gets +0.2 × the shared share (`TabsHistoryAnswerEngine.sharedWordBoost`; whole words, plural "s" dropped, so "car" never matches "carbonara"). Twelve tabs: right tab first 3/12 → 11/12, leading row 2 → 10, questions no tab answers never lead (0/3). History meaning search (`HistoryVectorIndex.searchScored`) used the same floor and now uses `MeaningMatch` too. (2) **Tidy Downloads works:** the rules named 4 of 6 cryptic downloads ("October 2026 statement.pdf"), the model the other 2 ("winter market photo.jpg"); both passed validation. `DownloadTidier.modelRequest` is now shared with the test so it sends the app's exact request. (3) **Tidy Tab Titles' model path works:** 26 long titles, all but one accepted; some are clumsy ("loop skip", "What you building"). (4) **Space suggestions work on clear topics** (31 of 36 misplaced pages suggested to the right Space, 0 wrong, 0 false alarms in their own Space) but need two or more tabs in the other Space: with one Space of one tab (the owner's) it cannot fire. (5) The automatic group in Settings ▸ AI now says "paused now: battery at N %" / Low Power Mode / hot (`AISettingsPageView.pausedReason`). Lesson: the investigation's guess (thresholds "can rarely be met") was right for answers and wrong for suggestions; only running each one told them apart.

## M18 Phase 0: agent groundwork (2026-12-10, unnumbered)

Reserved for the M18 areas: driver #1450–#1474, sessions / safety #1475–#1499, settings / credentials #1500–#1524, bridge #1525–#1549. Phase 0's own lessons are unnumbered; details in `docs/features/m18-agents-groundwork.md` ("Lessons from Phase 0").

- **Xcode JSON copy phases.** An embed is a `"kind": "copy"` phase (`bundle-base-path` `frameworks-directory` or `contents-directory` + `relative-path`), joined by the product's file reference through `target-membership` `{ "build-phase": "<Target>/copy/<Phase Name>", "code-sign-on-copy": true }`. `xcprojformatter` silently drops keys it doesn't know.
- **Fresh derived data needs `-skipPackagePluginValidation`** (SafariConverterLib's GenerateVersion plug-in), as `tools/e2e.sh` already passes.
- **A `CGRect` can't key a `Hashable` dictionary** in a `Codable` value type; screenshot boxes are an array of `AgentBox` instead.
- **Server redirects come back through the navigation-action policy** with WebKit's private `_isRedirect` true; `didReceiveServerRedirectForProvisionalNavigation` is only the fallback and skips an address the policy already answered.
- **A hidden profile touches every Space list.** Anything that lists Spaces or profiles for people reads `Workspace.visibleSpaces` / `visibleProfiles`.

## M18 agentic browsing, Phases 1–4 (2026-12-10, #1450–#1549, overflow #1560+)

Details in `docs/features/m18-agent-driver.md`, `m18-agent-safety.md`, `m18-agent-settings.md`, `m18-agent-bridge.md`. The driver, settings and bridge blocks were full, so their later lessons took overflow numbers: driver #1560–#1567, settings #1568, bridge #1569–#1589 (#1550–#1559 are the finish round's). Safety's #1485, #1486 and #1494–#1499 are unused; #1490 names two different lessons (both kept).

### Driver (#1450–#1474, overflow #1560–#1567)

- **#1450** Playwright's `ai` distiller drops the names of table cells and captions, so rows printed `|  |  |`. The renderer falls back to the cell's computed name and skips a caption already used as the table's name.
- **#1451** An isolated world can't call page functions: a fixture's `build()` defined in a page `<script>` was invisible from the agent world. Everything the agent world needs is in its own script; tests build pages with page scripts and only read from the agent world.
- **#1452** Playwright's `domUtils` and `roleUtils` each declare `let cachesCounter`; concatenated in one closure that is a SyntaxError and the whole agent script silently never ran. The dom one is renamed `domCachesCounter` and the generator syntax-checks the assembled script.
- **#1453** A `@MainActor` static as a default argument (`frame: AgentFrameHandle = .main`) warns because default arguments are evaluated nonisolated. Use an optional parameter and `?? .main` inside.
- **#1454** WebKit never runs a newly added user script in an already loaded document. Attaching to a tab showing a page uses private `_addUserScriptImmediately:` (guarded), called before the rebuild so its `removeAllUserScripts` drops the immediate copy and the next document gets exactly one; fallback: evaluate on demand when a frame answers "missing".
- **#1455** Frame identity without private frame trees: WindowProxy comparisons work across origins (`parent.frames[i] === window` in the child, `frames[i] === iframe.contentWindow` in the parent), giving an index path both sides agree on; the native side keys `WKFrameInfo` by that path, taken from WebKit's message, not from the page.
- **#1456** A diff's removed `- ` lines carry the old refs; a test helper taking "the first line with this text" read a removed ref. Agents and tests take refs from `+ ` or unchanged lines.
- **#1457** A closed `<dialog>` is hidden, so `find` no longer matches its buttons after a modal closes. Correct, but it can look like a missing match.
- **#1458** A full read of an unchanged page must answer the full text with the same revision, not "no changes", or an agent that lost its copy can't get it back. Only `snapshotDiff` (after an action) answers "no changes".
- **#1459** The ported name computation reads `value` for textboxes; the renderer replaces a password's value with its length before it enters the text, and a test checks the fixture's password never appears.
- **#1460** Named elements clobber `document` and form properties in every world (isolated worlds share the DOM's named properties): `<form name="querySelectorAll">` made every read throw. The scripts read Document / Node members through `D` (`AgentDocAccess`, prototype getters and methods captured once) and `getComputedStyle` from `window`; an element that still throws is skipped with its children walked (its descendants may lose their roles).
- **#1461** A 10,000-deep page overflowed the stack in `find`. The aria walk is capped at `MAX_DOM_DEPTH` 1200 levels.
- **#1462** A page call on a closed web view never answers, so `read` / `find` / actions on a tab that closed meanwhile hung. They now end with `noSuchTab` (`untilTabCloses`), and `read` frees closed tabs' state too (`purgeClosedTabs`).
- **#1463** WebKit queues a real mouse-up behind the mouse-down's ack, so reading the page right after a click raced the click. The page counts real `mouseup` / `keyup` and the driver waits on the counters.
- **#1464** An open JavaScript dialog hangs every pending `callAsyncJavaScript`. The driver polls for a blocking prompt (`raced`) and refuses reads with the dialog named.
- **#1465** The page world can't message native code: the console wrapper dispatches a `CustomEvent` with a JSON string, and the isolated agent world listens and posts.
- **#1466** Deliver input to the web view, not the window: `window.sendEvent` hits the first-mouse gate and Aere's shortcuts (⌘W); `webView.mouseDown(with:)` doesn't.
- **#1467** The accessible-name helpers return `{text, elements}`; treating the result as a string printed `[object Object]` in cover descriptions.
- **#1468** A date input sanitises silently (`"tomorrow"` clears it): read back, restore the previous value, then refuse with the format.
- **#1469** WebKit's rejection stacks have no message: log `reason.message` as well as the stack.
- **#1470** Rings need a rate limit before the byte cap: at most 300 console messages a second from the page stops a log loop flooding the bridge; tests that log in bursts must wait for the window.
- **#1471** Page-side truncation makes serialised console text shorter than the fixture's 990 characters; assert the byte cap with enough entries to exceed it.
- **#1472** Booleans come back from `evaluateJavaScript` as 0 / 1; compare accordingly.
- **#1473** XCTest autoclosures can't `await` (as #55): evaluate into a local first; a `failure` helper replaces `XCTUnwrap(await …)`.
- **#1474** Only the first style change per element counts as page activity; otherwise a CSS animation keeps the page "busy" until the settle cap.
- **#1560** Control, bidi and Unicode line-break characters (U+0085, U+2028, U+2029, overrides) are stripped from snapshot lines, `read-text` and the header title, so a page can't break or reorder the agent's lines.
- **#1561** `Meta+` / `Shift+` with no key, and control or format characters, are not keys and are refused.
- **#1562** ⌘ + a letter other than A / Z is refused with `invalidArguments`: WebKit hands an unused ⌘ key to the main menu, so ⌘N opened windows and ⌘W closed tabs even though the event went only to the web view.
- **#1563** A screenshot or click on an element inside a frame below the fold failed ("no visible area" / "outside the visible page"); the frame chain is now scrolled into view first.
- **#1564** A diff against an older read can show lines the new read must not show, so any change of what a read may include (the frame filter) resets the diff baselines (`lastBody` / `lastRevision`), and the speculative snapshot is keyed on the filter.
- **#1565** A frame's origin is WebKit's, never the page's: the "not granted" placeholder and `target` read `WKFrameInfo.securityOrigin`; the main frame's comes from the hello's frame info of the same document generation, else the committed URL.
- **#1566** `WKSecurityOrigin.protocol` is a Swift keyword; write it with backticks.
- **#1567** A "show password" toggle flips `type=password` to `text`; only remembering that the field was a password (`MutationObserver` with `attributeOldValue`) keeps `target` reporting it as `password` and the field blocked.

### Sessions and safety (#1475–#1499)

- **#1475** `deliveringAgentInput` takes a synchronous body: a driver wraps the synchronous `NSEvent` dispatch, not an `await`. A script's own `click()` makes no `NSEvent`, so it never counts as the user's.
- **#1476** Press an `NSButton` in tests with `performClick` (`TestDriver.pressElement`); a synthetic mouse-down through `window.sendEvent` sits in the button's tracking loop waiting for a mouse-up that only comes after it returns.
- **#1477** Marking decorators are called on every tab-state change, not once: look the subview up by identifier and update it, or each change adds another ring.
- **#1478** A paused call is refused before safety is asked, so the audit says `denied:paused` and no grant card appears for a call the user already stopped; the pause is re-checked after the authorization await because a card may have been up for minutes.
- **#1479** A call that must end at once on Stop can't rely on the driver honouring cancellation: the pipeline resumes the caller itself (`OneShot` with a checked continuation) and cancels the driver task in the background.
- **#1480** A fake checker that grants nothing plus the real navigation gate made every first load wait for a card (14 tests timed out at 30 s when the halves met). Tests of one half against a fake of the other must switch the other half's hooks off, not just fill its slot (`AgentRig`).
- **#1481** `navigate` waited for "loading finished" and reported ok even when the gate cancelled a hop (the tab's `url` already showed the refused address). Success needs the gate's own word: `AgentSafety.mainFrameDenial(for:since:)` makes `navigate` throw `.blocked` with the reason.
- **#1482** Cancelling a pending question (Stop) resolves it as a denial; the waiting call must report why it was cancelled (`stoppedByUser` / `.paused`), not what the denial means (`.notGranted`).
- **#1483** Every call asked its own question, so N concurrent calls stacked N identical cards. Questions are serialized by (session, origin, level) and the grant is re-checked after the wait (a spent `once` asks again; a waiter whose session ended gets `.noSession`).
- **#1484** `run` can do everything the field hard blocks forbid (set a password's value, click anything), so it is off by default, refused also inside a batch, allowed only from Aere's own UI (`AgentSafety.setRunAllowed`) and still needs `act`. A per-tool hard block is only as good as the tools that remain.
- **#1487** `WKContentRuleList` has no regex alternation: `(/|$)` made the whole strict-mode list fail to compile, and strict mode silently blocked nothing. One `ignore-previous-rules` per granted origin instead.
- **#1488** `NSView.hitTest` takes superview coordinates; a flipped content view needs the theme frame's conversion (test click helper).
- **#1489** A policy callback for a link into a new window has no target frame: gate it as a pop-up, not a navigation, or the page can raise grant cards.
- **#1490** A download from a granted origin must still ask.
- **#1490** (second lesson with this number, kept as written) Real key events in an agent tab's page count as the user's input and take over; since take over dismisses the tab's cards, a test that sends keys "to the page" with a card up sees the card go. Assert that nothing was granted, not that the card stayed.
- **#1491** A driver that can't give a ref's frame origin makes safety refuse everything on it (fails closed), so a test driver must read the real DOM (type, autocomplete, `location.origin`) instead of returning a stub.
- **#1492** WebKit asks the gate again for every `location` change while the first card is up (50 changes = 50 questions); the bound is the presenter's (1 shown + 8 queued), the rest are counted denials (`overflowDenials`).
- **#1493** With no tab yet there is no agent window for the first grant card, so it goes to the user's front window.

### Settings and credentials (#1500–#1524, overflow #1568)

- **#1500** A Settings page's `height()` is read by the tabs view on every layout and must not build a page that starts work: the measuring page has no window, and loads start only in a window (`refresh()` guards on `window != nil`).
- **#1501** Section ids stay findable while Agents are off (dimmed, disabled), so a test can tell "off" from "missing".
- **#1502** A pipe from a child that hangs never reaches EOF while a grandchild holds it: detection writes the child's output to a temp file, terminates the child at its deadline and reads the file afterwards.
- **#1503** `--version` of a hung program must not block the page: each check is its own task with a 3 s kill; the UI never awaits it on the main actor.
- **#1504** A login shell can print rc-file noise: only the last non-empty line is the PATH.
- **#1505** `AereSettings.didChangeNotification` fires for every setting, so a section loading on each refresh re-ran detection constantly: loads are reused for 30 s and dropped when the switch goes off.
- **#1506** A guarded card needs the guard counted (`ignoredPresses`), not just applied, or a test can't tell "ignored" from "never received".
- **#1507** A disabled confirm button still receives `performClick` in tests without effect; `setControls(enabled:)` re-run after a render must not re-enable a button the card disabled on purpose.
- **#1508** The Agents toggle must not flip on when the consent card opens: it is set back to the stored value and the setting changes only at Agree.
- **#1509** Console capture defaults to on with nothing stored: `object(forKey:) as? Bool ?? true`, not `bool(forKey:)`.
- **#1510** Two-press buttons keep their armed state in the accessibility value, so tests assert "armed" without reading titles.
- **#1511** `ClosureMenuItem` already exists (BrowserWindowController.swift); a second class of the same name in the module fails the build.
- **#1512** A loopback OAuth receiver must not end its wait on a bad request: a wrong state or path gets 400 / 404 and the wait goes on (otherwise any local process can cancel a sign-in); only the first valid callback is consumed and the listener is cancelled in the same turn.
- **#1513** Rotating refresh tokens need the whole read-check-refresh-save inside one task per account. Checking "is a refresh running" before an `await store.read` let a caller holding the old token start a second refresh after the first finished.
- **#1514** OpenRouter's callback carries only `?code=`, so there is no `state` to compare; a random single-use callback path takes its place.
- **#1515** An agent child gets `FileHandle.nullDevice` as standard input unless Aere pipes a secret into it, or it inherits (and may block on) the host's.
- **#1516** An `NSTextField` reports its text as its accessibility value and ignores `setAccessibilityValue`: status rows use `AgentsValueLabel` (`accessibilityValue() -> String?`, set with `expose(value:)`).
- **#1517** A fake CLI that runs `sleep` must use `/bin/sleep`: the detector gives programs only the PATH the login shell reported, which in a test holds only the fake folders.
- **#1518** An origin normaliser that trusts `URLComponents.host` accepts what URL parsing tolerates (empty labels, userinfo: `google.com@evil.com` became `evil.com`). Labels, ports (1–65535), IDN → punycode and IPv6 (`inet_pton`) are validated by hand, and userinfo is refused.
- **#1519** `URL.host` returns punycode, `URLComponents.host` the decoded form.
- **#1520** A section that reuses a fresh result must still restart after a dropped check, or the page shows "—" after Agents go off and on within 30 s.
- **#1521** A fixture that binds port 0 can't prove the fixed-port path: `NWListener(using:on:)` throws EINVAL when `requiredLocalEndpoint` also carries a port, so Sign in with ChatGPT (port 1455) could never start in the real app. Only the host is pinned now; test the configuration the real flow uses.
- **#1522** A token endpoint session must refuse redirects (a 307 re-sends the POST body: code, PKCE verifier or refresh token; `AgentNoRedirectDelegate` answers nil per request) and cap what it reads (streamed, 1 MiB, 90 s).
- **#1523** `FileHandle.write(contentsOf:)` on a pipe whose reader is gone raises SIGPIPE before it can throw (killed Aere when a child exited early); set `F_SETNOSIGPIPE` on the write end.
- **#1524** A background save can outlive the profile it saves for: a sign-in or refresh finishing after `profileWasDeleted` re-created the account. `TombstoningAgentCredentialStore` refuses such saves and takes back a write already running.
- **#1568** `OnboardingCustomizePanel.extraRowFactories` is static and set once at launch: a test that replaces it must restore it, and a test that sets `AgentProfileHooks.profileWasDeleted = nil` leaves later classes without the credentials cleanup (restore `AgentSettingsFeature.profileDeletedHook`).

### Bridge (#1525–#1549, overflow #1569–#1589)

- **#1525** A dispatch read source suspended from its own handler and then cancelled never runs its cancel handler, so the fd leaked. After an oversize line the connection sets `stopsReading` and drops further data until the cancel.
- **#1526** The peer is checked before anything is read: a refused peer's hello is never parsed, so a foreign client can't reach JSON parsing at all.
- **#1527** Use the audit token (`LOCAL_PEERTOKEN`), not `LOCAL_PEERPID`: a pid can be reused between the check and `SecCodeCopyGuestWithAttributes`.
- **#1528** Only unlink a socket file you made: stop compares the path's inode with the one recorded at bind, so a second Aere on the same path never loses its socket to the first one's stop; start refuses to replace anything that isn't a socket.
- **#1529** `SO_NOSIGPIPE` on every accepted socket, or a helper exiting mid-answer kills Aere with SIGPIPE.
- **#1530** Writes go to their own queue with `SO_SNDTIMEO`: a stalled reader blocks only its own connection for ≤ 30 s, never the main actor.
- **#1531** The helper must not exit when a write to the socket fails: Aere may have closed the connection after a protocol error and still have an answer (-32700) in flight; the reader thread prints it and exits at the socket's end.
- **#1532** Consent is asked at `initialize`, not at the first call: agents list tools right after connecting, so the card is up while the agent starts and the first call waits on the same task.
- **#1533** One consent card per client id: two connections of one agent (Claude Code opens several MCP processes) share the card and the answer.
- **#1534** The CLI's client id comes from the parent process name; under the XCTest host that is the test host ("Aere Browser Dev"), so tests compute it the same way rather than hard-coding "zsh".
- **#1535** `XCTUnwrap(await …)` doesn't compile (its autoclosure isn't async); a small `required(_:)` wrapper unwraps awaited values inline.
- **#1536** Page-made text is more than snapshots (tab titles, addresses, console lines, diffs): everything page-made is wrapped in an untrusted block; only Aere's own lines (effect, snapshot header, screenshot size, handoff message) are plain.
- **#1537** The helper's socket path must be derived exactly as the app derives it (flavor + bundle suffix → storage folder), or a Dev slot helper knocks on the Release app's socket.
- **#1538** Reading child output in tests: `readabilityHandler` on pipes plus an `NSLock`ed buffer lets tests `waitUntil` on the main actor while Aere (same process) keeps answering the socket; a blocking `readLine` deadlocks the test host.
- **#1539** The hello's `files` are read on the helper side: Aere never resolves an agent-supplied path, so `batch ../../secret` can only send what the helper itself could read as the user running it.
- **#1540** A JSON editor that re-serialises loses comments, key order and indentation; edit byte ranges instead and prove the result with a second scan.
- **#1541** A scanner that blanks comments and trailing commas in a same-length copy lets Foundation parse while every offset still fits the original text.
- **#1542** Trailing commas are found by the scanner, not by looking for a comma byte: a comma inside a `//` comment after the last member looks the same.
- **#1543** Insert the comma after the last value and the new member after the last non-blank byte before `}`, so a trailing `// note` stays on its member's line.
- **#1544** `AereAppController.shared` can't be read from `AgentConnector.makeDefault()`: `install()` runs inside its `init`. The test home is resolved lazily on first use.
- **#1545** Codex's user skills live in `~/.agents/skills`, not `~/.codex/skills`; Antigravity's MCP file is `~/.gemini/config/mcp_config.json` (`~/.gemini/antigravity/` holds generated data).
- **#1546** A fingerprint of the previewed bytes (a missing file has its own value) makes "changed since the preview" also cover a file created after the preview.
- **#1547** `rename(2)` over a symlink replaces the link: resolve the link chain first and replace the real file.
- **#1548** `Data(contentsOf:)` failed intermittently with EINVAL while other setups ran concurrently in the same process; reading through `FileHandle` was stable.
- **#1549** Two setups creating `~/.gemini` at once: `createDirectory` throws "exists" for the loser, so the failure is ignored when the folder is there afterwards.
- **#1569** A connection that passed the signature check but never sent a hello (or half of one) held one of the 16 slots for ever. `AgentBridgeClient.helloTimeout` (10 s) closes it with `protocol: No hello arrived in time`.
- **#1570** A command-line consent card outlived its helper (the question ran in an unstructured task nothing cancelled). `AgentBridgeCLI.waitForOpening` counts the invocations waiting on a client's question and cancels it when the last one goes; two invocations of one program share the card.
- **#1571** A second `initialize` renamed the client after the user was asked (asked about "Alpha", opened as "Trusted Tool"); the name is fixed once the question starts.
- **#1572** An MCP client named `cli:<program>` took the command line's remembered "Always" (same client id); MCP ids with that prefix get `mcp:`.
- **#1573** `id: null`, boolean / array / object ids and a non-text `method` were silently dropped and never answered; they now get -32600 with a null id (null-id notifications stay notifications).
- **#1574** navigate's page title was outside an untrusted block, so a title with a newline and an order read as Aere's own text; it is wrapped now.
- **#1575** A write that failed half way (30 s send timeout) left a half line on the wire and the next line was glued to it; the connection is shut down on a failed write.
- **#1576** `aere type b1 -- --submit` was refused (`--` was an unknown option); `--` now ends option parsing.
- **#1577** A `Process` whose output pipe is read only after it exits stalls once the program prints more than the pipe holds (~64 KB) and then "times out". `AgentConnectEnvironment.runProcess` drains the pipe while it runs (first 64 KB kept), sends SIGTERM then SIGKILL on timeout and doesn't wait long for a grandchild holding the pipe.
- **#1578** TOML: a `#` comment inside a multi-line `args = [ … ]` made the joined text look like one open bracket, so the scan swallowed the following keys and the edit deleted them (`timeout = 5` lost). Comments are stripped line by line before joining.
- **#1579** TOML: missing `command` / `args` lines are added after the existing ones, not right under the header, so `command` stays before `args`.
- **#1580** A temp file written with the default umask was readable by others until its mode was set, and config files hold other servers' tokens. Temp and backup files are created `O_EXCL | O_NOFOLLOW` with mode 0600 and chmod'ed on the descriptor; an existing `<file>.aere-backup` (even a dangling link) means "backup taken" and is never overwritten or followed.
- **#1581** A config that is a FIFO hung `FileHandle`, an unreadable one threw a raw Cocoa error, and a symlink loop looked like a missing file (then the link was replaced). Only regular files are read (cap 32 MB), errors are `AgentError`s, a loop is refused and the link stays.
- **#1582** A skills folder (or `aere/` folder) that is a symlink is followed only when its real path is inside the real home; one pointing outside is refused. Config files keep write-through for any link target.
- **#1583** A second Connect after a successful apply (no preview left) is a quiet no-op when the file already says connected, not an error.
- **#1584** A bridge test class that installs a fake driver must save the driver it replaces and put that one back, not nil: since the driver merged, later classes expect `AgentDriver` there, and a nil driver fails every session call with "no driver" far from the cause.
- **#1585** With the real driver, refs come only from a read of the current document: after any navigation (including a form submit by Enter) old refs are stale and never reused, so tests read again before acting and never take refs from removed `- ` diff lines.
- **#1586** Proving an action reached the page needs evidence outside the reply: the fixture's request log and the page's DOM read by the test; for a hard block, the absence of input (the password field's key / input counter stays 0).
- **#1587** A `Pipe` whose last reference goes away closes its read end, so a child writing to it gets EPIPE (python exits 120 on its final flush). Keep the pipes for the process's life.
- **#1588** `posix_spawn` with `POSIX_SPAWN_CLOEXEC_DEFAULT` gives the child only the descriptors the file actions name (otherwise an agent inherits the test host's sockets, the bridge's listener included); the test host ignores SIGPIPE and children inherit ignored signals, so reset it with `POSIX_SPAWN_SETSIGDEF`.
- **#1589** A test that ends right after an agent's last navigation (a form submit) left the Agent profile's WebKit data store "in use" through teardown and the class sweep (found by bisecting). A few seconds with the main actor free before teardown (`settleBeforeTeardown`, 4 s; 2 s wasn't enough) lets teardown remove it.

### Finish round (2026-12-10, branch `m18-finish`, #1550–#1557)

Details: `docs/features/m18-agent-bridge.md` "Finish round". Real agents failed scenario 2 (Claude haiku and Codex) and scenario 7 (Codex); the transcripts showed the product gave them no way through.

- **#1550** Playwright's role table gives `<summary>` no role, so a closed `<details>` had no ref to click (an interactive read of 30 folded shelves showed only the heading and an empty fold). A `<details>`'s own first `<summary>` without a `role` is now a `button` with `collapsed` / `expanded` (`isDisclosureSummary` in `AgentSnapshotScript.swift`), as browsers expose it to assistive tech. Lesson: a ported role table is only as good as the elements real pages use; test the agent's view of common widgets, not just ARIA ones.
- **#1551** The distiller folds a lone text child into the node's name, and the renderer printed a childless node's name only for non-generic roles, so every summary's text vanished from overview reads. A childless node with a name now always says it.
- **#1552** `find` searched rendered lines only; text inside a closed `<details>` isn't rendered, so `find "Quartz Lantern"` said 0 matches. `find` now names the outermost closed `<details>` hiding a match with its toggle's ref ("…collapsed, hides "Quartz Lantern": click b20, then find again").
- **#1553** `batch` items were `{type: object}` with no shape, so Codex sent `{"fill":{…}}`, `{"type":"fill"}`, `{"name":"fill"}` and `{"tool":"fill","args":{…}}`; three failed with Foundation's "The data couldn't be read because it is missing" and the fourth silently lost its arguments. `AgentMCPTools.batchStep` now takes the unambiguous shapes (nested tool, `type`/`name`/`action`/`command` for `tool`, `args`/`arguments`/`input`/`params`/`parameters` wrappers, `value` for type / select), refuses any other unknown key with the step number and an example before anything runs, the schema requires `tool`, and `keyNotFound` reads "<tool>: <key> is missing." Lesson: an agent's first guess at an under-specified schema is the test; error messages must say the shape.
- **#1554** `testDetectorSurvivesFailingMissingAndHangingShells` read "Your shell took too long to start" in the full suite only: a freshly written fake-shell script's first exec is several times slower than later ones (~25–80 ms idle), and under full-suite load it plus `Process` start passed the fixture's 2 s timeout. Fixture defaults are now 10 s (shell) / 3 s (versions); the product's 5 s default is unchanged. Likely cause, not proven under load.
- **#1555** Remembered "Always" MCP clients had no place in Settings; Settings ▸ Agents ▸ Allowed agents (`AgentsAllowedClientsSection`) lists them with Forget.
- **#1556** A cancelled MCP call dropped only the answer: `AgentSession.guarded` ran the driver in an unstructured task behind a continuation, so the caller's cancellation never reached it and a cancelled batch kept clicking. `guarded` now has a `withTaskCancellationHandler` that ends the call like Stop and cancels the work; `raced` and batch steps check cancellation. Lesson: an unstructured `Task` inside a continuation breaks cancellation; forward it explicitly.
- **#1557** A fold shows the first 8 items, so opening shelf 19 changed nothing visible: an empty diff and the same read afterwards. The element the last action targeted (a `WeakRef` in the agent world) keeps its item shown past the fold.
- #1558–#1559 unused.

### M18b agent monitor: panel and lens (2026-12-11, #1590–#1598)

Details: `docs/features/m18-agent-monitor.md`. Used: #1590–#1598.

- **#1590** A `.nonactivatingPanel` that never becomes key gets the first click of an inactive app; NSButton's own `mouseDown` then runs a tracking loop that waits for events in its own run-loop mode (a synthetic mouse-up sent afterwards never reaches it). The monitor's buttons accept the first mouse and act on a mouse-up inside, with no tracking loop.
- **#1591** `TabPaneView.syncContent` re-attaches its tab's web view whenever anything its observation loop reads changes (pause, prompts, notices), so a lent web view is taken back at unpredictable moments. Watch the lens's `willRemoveSubview`, decide again a turn later, and never `detachAll()` the pane (it drops the agent chip and ring).
- **#1592** A feature that moves a shared web view must be off under the test host unless the test opts in: every other agent test expects the agent tab in the agent window.
- **#1593** `WKWebView.takeSnapshot` needs the web view in a window; an unselected agent tab's web view has none, so its thumbnail waits for the lens to show it.
- **#1594** A composed snapshot adds a stand-in image view to the lens: the lens's leave callback must compare against the lent web view itself, or removing the stand-in reads as the pane taking the page back.
- **#1595** The agent driver delivers its clicks and keys to the web view's own `mouseDown` / `keyDown` (not through `window.sendEvent`), so a monitor that swallows everything in `sendEvent` keeps people out without blocking the agent; its point conversion follows the lens's bounds scaling.
- **#1596** Cursor points come from the agent (untrusted): `Int(Double.nan)` and `Int(1e300)` trap. Non-finite points are dropped and the rest clamped to the page before they are mapped into the lens.
- **#1597** A strip of fixed-size thumbnails must wrap: past four sessions they left the card (and the panel). They wrap into rows of `thumbnailsPerRow` and stop at `maxThumbnails` (12, the shown session always kept).
- **#1598** Names and captions are written by the agent: `AgentMonitorCardView.displayText` drops control, bidi and zero-width characters (line breaks become spaces) and cuts at 80 / 300 characters before any label, thumbnail or pill.

### Back / forward cache, miniplayer away from the screen, corners and pinch (2026-12-11, #1600–#1608)

Details: `docs/features/history-swipe.md`, `docs/features/miniplayer.md`.

- **#1600** Auto PiP fired only when a tab left the window's displayed set, so switching macOS Spaces, hiding the app or minimising the window never opened the miniplayer. `BrowserWindowController+ScreenPresence.swift` tracks `isOnActiveSpace` / hidden / minimised and passes an empty displayed set while away. Two traps found by the test: (1) the page sets `isInPictureInPicture` on the media state while WebKit's own PiP view is up, and the first version skipped such tabs, so the card kept the web view and the miniplayer's lens later took it out of the pane behind the pane's back; (2) on return `WebViewHostContainerView.show(tab:)` returned early because the same tab was still its `hostedTab`, so the web view the miniplayer gave back stayed detached (no superview, a blank card). Fix: ignore that flag when deciding what pops out while away, and on return `show(tab: nil)` before `refreshSelection()`.
- **#1601** The miniplayer had no corner resize at all. The HUD now owns 14 pt corner zones (frame-resize cursor, L brackets) and resizes with the opposite corner fixed and the aspect ratio kept. A test drag must compute each event's window location from the panel's current frame: the panel moves under a fixed-corner resize, so locations taken from the starting frame drift.
- **#1602** Pinch did nothing while two-finger moves worked: with Aere in the background (the panel is nonactivating and floats over other apps), magnify events go to the front app and a local event monitor never sees them, while scroll events are delivered to the window under the pointer. Beta 11 added a global `.magnify` monitor for it. **Wrong:** see #1603.
- **#1603** The real cause of #1602, found with a standalone probe on the owner's trackpad (no pinch log line at all in the real session): a nonactivating panel of an app that isn't in front receives a pinch only as raw `.gesture` touch events (mayBegin → cancelled), never as `.magnify` (AppKit makes those for the active app only), and global monitors receive no gesture events, so #1602's monitor never fired. Fix: read the two touches' spacing from those raw events (`allowedTouchTypes = [.indirect]`, `touches(matching:in:)`) and resize by its ratio after an 8 % dead zone. Lesson: when a log line never appears, build a probe that logs every event type before guessing a second time; tests can't make real touches.
- **#1604** Beta 12's raw-touch pinch logged nothing on the owner's Mac: the probe's panel had no subviews, so `touches(matching:in: contentView)` found the touches there, but AppKit gives a gesture's touches to the view under the fingers, which in Aere is the HUD over the video, and the card view asked for none of its own. Now every miniplayer view except the hosted web view accepts indirect touches and the panel reads `touches(matching:in: nil)`; a `.notice` line on each touch-down says how many touches arrived, how many belong to the card and which view is under the pointer, or that the touches went to another window. Lesson: a probe must have the real view tree, not just the real window type. **Not the cause after all** (beta 13 logged no touches at all; see #1605); the change is kept, it is harmless.
- **#1605** Betas 12 and 13 read the pinch from raw touches that never came: macOS sends an app raw trackpad touches (`.gesture`) only after the app has asked for them, and a global monitor for `.gesture` is that request (its callback is never called). Probe 3 on the owner's trackpad: three panels (Aere-like transparent with the pointer hidden, Aere-like, plain) got no touches without the monitor and both touches of every pinch with it; the hidden pointer and transparency made no difference. Probes 1–2 had worked only because they installed monitors for their logging. `MiniplayerEventRouter` now installs `addGlobalMonitorForEvents(matching: .gesture)` while the panel is shown (`asksForTouches`) and routes `.gesture` events addressed to a browser window under the card to the panel too. Antigravity (agy, plan mode), asked independently, named the same cause first. Lesson: a probe's own instrumentation can be what makes it work; strip it to the real app's setup before concluding.
- **#1606** Code review of the 2026-12-11 round (independent reviewer agent): returning to the screen re-showed the page card every time (the web view left its pane and came back, losing the keyboard focus), not only after a pop-out — now only when `cardLetGoWhileAway`; ⌘H no longer counts as leaving (it hides the miniplayer too); a touch pinch could stay on when its last touches went to no window of ours (latched routing once a pinch starts + a 0.5 s silence end); a pan whose fingers drift apart was taken for a pinch (the spacing must change more than the midpoint moves); touches checked cheaply before the window-order lookup. One suggestion was tried and dropped: sharing AutoPictureInPicture's `pictureInPictureIsOurs` in the card's pop-out check made the card keep a page the miniplayer then took, so the return never showed it (the away test caught it). Lesson: a reviewer's "make these two checks the same" needs the test that covers the timing between them.
- **#1607** Owner (build 612): pinch only grew the miniplayer and felt rigid. Three causes. (1) Raw touches (another app in front) used the ratio of spacings after an 8 % start: fingers pinching in start wide (the probe: 201 → 193 pt, −4 %), so the 16 pt start was rarely reached in the 0.1–0.3 s of touches macOS sends before it gives the pinch to the front app, and when it was, the ratio moved the size ~6× less per point of finger travel than a spread from close fingers (35 → 62 pt = +77 %). Now width = start × e^(Δspacing / 80 pt) after a 3 pt start: the same travel gives the same factor both ways. (2) `.magnify` multiplied the card's current width by each event's magnification, but AppKit keeps window frames on whole points: a slow pinch's 0.3 pt steps were rounded away every event (a test: 200 events of +0.1 % did nothing), and moderate ones drifted (20 × −1 % from 400 gave 340, not 327). Now width = start width × the product of the magnifications since `.began`. (3) Clamping: past a limit the fingers' extra travel had to be unwound before the size moved again; now the product (magnify) or the starting spacing (touches) is moved with the limit, so turning back resizes on the next event. Also from an independent read (agy): new touch identities within the silence start a new pinch (measured from the old fingers' spacing, wide new fingers flung the card to its maximum), a pan re-measures from where it is so a pinch after it without lifting still starts, the pan test is spacing change < 0.6 × midpoint travel, `touchPinchSilence` 0.5 → 0.25 s, frames set with implicit actions off and skipped when unchanged. Lesson: a gesture that reads its own output back (a rounded window frame) loses everything smaller than the rounding; accumulate from the gesture's start. And a threshold relative to a starting value is asymmetric when that value depends on the direction of the gesture.
- **#1608** The owner asked for the rest of agy's #1607 ideas: a rubber band past the limits with a settle back, a coast when background touches stop mid-pinch, a latched anchor, a short pre-pinch pan given back, and raw touches ignored while Aere is active. What they needed: (1) the finger-driven width and the shown width have to be separate values (raw within two band lengths of a limit, shown = rubber-banded raw), or turning back inside the band either jumps or has to unwind; (2) a coast can't wait for the 0.25 s silence watchdog (a visible freeze first): touches come every 8–16 ms while the fingers move, so 0.05 s without one while moving fast is the cut-off, and the speed comes from the touches' own timestamps; (3) latching the anchor exposed a test-only hazard that is also real: an anchor outside the card (a pointer the card had moved away from) pulled the card toward it on the first step, so the latched anchor is clamped into the start frame; (4) a pan that rubber-banded past the screen edge is pulled back inside by the first pinch frame, so "a long pan stays" is only true up to that clamp. Interrupting: a settle lands at its limit (the motion rule), a coast stops where it is (no fixed end). Everything runs on the card's display link with `AereMotion.Timing` lengths, is off under Reduce Motion, and under the XCTest host only with `pinchMotionUnderTests` on a held clock. An independent review (agy) of the first version found nine problems, the worst two: the coast's speed came from the raw width, 3–4× the card's speed inside the band, and a lift after the fingers held still coasted on a stale speed. Lesson: when a gesture gets physics, keep "where the fingers are" and "what is shown" as two numbers from the first commit, and measure speed on what is shown, with the samples' age checked at the moment it is used.
- **#1760** Back / forward swipe slid in a blank page (owner's video on X): WebKit shows a swipe snapshot only when its size equals the web view's size, and it captures snapshots from the window on whole points. A trackpad-dragged sidebar width (280.33984375 pt) made the web view 801.66 pt wide, so no snapshot was ever used; 801.5 (whole pixels at 2×) fails too, 802 works. Page hosts (sidebar width in layout, Split View panes, Peek) are laid out in whole points (`NSView.swipeAligned`). Lessons: (1) a feature that works in tests and not for the owner may depend on the owner's own stored values: read their (non-secret) preferences before guessing at the environment; (2) a probe page of one solid colour can't tell a correct snapshot from a wrongly cropped one, use quarters of different colours; (3) whole pixels are not enough for WebKit's swipe snapshots, whole points are.

### M18b agent monitor: attention signals, end to end, real sites, finish (2026-12-11, #1610–#1644)

Details: `docs/features/m18-agent-monitor.md`. Used: #1610–#1620, #1630–#1637, #1640–#1644.

- **#1610** `takeOver` cancels every call in flight on the tab, including a `handoff` call running through `guarded`: the agent got `.paused` from its own handoff. `handoff` now runs outside `guarded`.
- **#1611** The first `navigate` of a task has no tab when the call begins (the card for its origin comes before the tab exists), so the entry's `tabID` is set when the tab opens, and a row dot can't show for that first card.
- **#1612** Chip buttons are decorated from an observation loop, a turn after `agentControl` changes: a test that presses "Give back" right after `handoff` waits until the button exists.
- **#1613** A loop (ellipse) can't hug a wide card within an 18 pt margin: the ellipse's corners cut through the card. The red loop follows a rounded rectangle, drifting outward over its 1.08 turns.
- **#1614** `NSTextField` measures narrower than it draws once a checker shadow and padding are added: the note card adds the shadow offset and 6 pt to the measured width or the text ends in "…".
- **#1615** A need raised on an entry that is already `done` / `failed` (a download card after the idle tick, a late hand-over) was stored but never shown: `refresh` leaves done / failed alone, and `needsYou` had just cancelled the entry's removal timer, so the entry sat under a tick forever. `needsYou` now revives the task (state `working`, then needs-you).
- **#1616** `scheduleIdleDone` armed for `failed` / `done` entries (a card answered after the session closed, or a success ending after a concurrent failure) and removal never cancelled idle work, so a work item lived up to 90 s past its entry. Idle only arms for `working`, and arming a removal cancels the idle item; `timerCount` is 0 when no entry exists.
- **#1617** Reduce Motion switched on while a circle / tick / cross was being drawn in kept the 30 fps draw-in timer until it finished (the blink stopped, the stroke did not). `updateAnimations` now ends the stroke at once when motion is off.
- **#1618** Text from outside is flattened in one place (`AgentAttentionCaption.singleLine`): hosts in notes and captions, agent names in entries and notification titles, failure reasons. Control, format (bidi, zero-width) and line / paragraph separators become blanks, runs collapse, then the limit applies (note and title 60, name 40, reason 80).
- **#1619** A concurrent failure shows even when another call is still running and succeeds afterwards (the entry stays `failed` until a new call or its 20 s removal; the survivor's end doesn't hide it). Documented, tested.
- **#1620** Aere coming to the front while a need waits does not pull the delivered notification back and posts no second one; it goes when the need clears. The row dot and the address / tab-row tooltips show the page's own URL (not an attention string); the secret scan skips those two views on purpose. The 24 fps boil cap lives in `AereBrowserMarkView`'s display-link range (`maximum: 24`) and can't be measured from a test (the capture itself redraws): not tested.
- **#1630** The failure reason was a bare 12 pt label over the live page at the card's top: on the fixture's red half (or any busy page) it was hard to read and it ran under the agent's name. It is now a note card of its own (`aere.agentAttention.reason`, same Scribble card as the needs-you note, accessibility value = reason).
- **#1631** The needs-you note card sat 8 pt from the card's top, right over the agent's name and colour dot (the snapshot showed "Cla" under it). Note and reason cards now sit under the monitor's header (`AgentAttentionMarksView.noteTop`: header height + 12 pt for cards ≥ 160 pt tall, 8 pt on small ones); the e2e test checks they don't cross the name or Fold.
- **#1632** (seam) Attention starts the monitor's entry when a call BEGINS, so the first `navigate` makes the entry before the agent window's pane hosts the new tab: the lens took the web view "from nowhere" at WebKit's initial frame (1240 × 800) while the agent window's pane is 970 × 782. The page was laid out at a size it never has in its pane, and on Take over / give back it was laid out again. A web view with no superview now takes the agent window's pane size (`fallbackPageSize()` reads the window's `WebViewHostContainerView.primaryPane` after a layout pass), and a pane in a window not laid out yet is laid out before its size is read. Test: the MCP e2e test checks the size back in the pane equals the size the lens showed.
- **#1633** (seam) The view stream's tests opened a session with `navigate` and then fed the center themselves; after the merge that `navigate` already made the entry (and lent the page), so 11 view tests failed ("the agent tab is shown in the agent window's pane", sizes). `monitorViewSession` now navigates with the monitor off, waits for the pane, then drops attention's entry and timers (delays kept).
- **#1634** (seam) Stop now removes the entry at once (attention's rule), so the old view checks that the lens re-took the page after Stop, and that Expand still worked after Pause / Stop on the same entry, no longer applied: the tests now check the monitor goes and the page is back in its pane, and feed the entry again before the post-reset Expand.
- **#1635** A "plausible" answer check by shared words passes an answer that says it couldn't find the thing (it repeats the page's words). `saysItCouldNot` fails those; it is strict, so a partial answer that hedges ("title cut off, can't confirm") also fails. Run 1 counted Claude's Reddit "couldn't determine the title" as a pass.
- **#1636** The lens check sampled a 5 × 5 grid; on GitHub's dark sign-in page (one small centred form) every point landed on the flat background and read as "blank". A 12 × 12 grid with an 80 % match and ≥ 2 colours passes the real page and still catches a blank lens.
- **#1637** After a hand-off the agent exits at once, so the monitor's entry ended while it still needed the person; this is what #1640 changes (the Lead's rule). In the real run the test takes over during the hand-off and gives back, so the sequence ends `done` after the person looked.
- **#1640** See "Ended while it needed you" under Attention signals: an ended session's needs-you waits for the person (Take over / Expand / unfolding / Pause; Stop removes), no idle or removal timer. Tests `testEndToEndEndedWhileNeedingYouWaitsForTheUser` (real Take over click, snapshots `agent-monitor-e2e-ended-needs-you.png`, `-ended-looked-done.png`) and `testEndToEndEndedWhileNeedingYouUnfoldIsLooking` (`-ended-needs-you-pill.png`). Open: the tab row's red dot goes with the decoration slot (Lead-owned), and the card still shows Resume / Pause for a session that has ended (pressing it counts as looking).
- **#1641** An ended session's "needs you" (#1640) lost the tab row's red dot: `AgentDecorationSlot.sync` removed the row slot as soon as the agent let go of the tab, and the dot looked its session up through `agentControl`, which is nil by then. `AgentMarkingHooks.keepRowSlot` (set by `AgentMarking` from `AgentAttentionModel.isWaitingForLook(tab:)`) keeps the row slot; the row decorator then removes only the ring; the dot remembers its session (`AgentAttentionRowDot.sessionID`) and follows it only while that session waits for a look, and removes the kept slot itself once the person looked. A live session's tab that leaves agent control still loses its dot. Test: `testEndToEndEndedWhileNeedingYouWaitsForTheUser` (real Take over click).
- **#1642** (Owner's default.) Pause / Resume and Stop meant nothing on the card of a session that had ended (the session API found no session; pressing Pause counted as looking). Once the shown session is closed (`AgentMonitorController.hasEnded`) the card lays out only Take over and Expand across the row, hides and disables the other two, and the change of buttons re-arms the press guard. (2026-12-29) Now it has only Open, and a press on the page does the same: there is nothing left to take over ([cards and buttons](design/cards-and-buttons.md)). Test: `testFinishAnEndedSessionsCardOffersOnlyToOpenItsTab`.
- **#1643** A real-site snapshot showed leftover thumbnails of earlier finished sessions, one blank white. Removal itself was on schedule (done 6 s, failed 20 s; tested at the default delays): back-to-back tasks start inside an older entry's 6 s, so its thumbnail is expected for that time. The blank one was a still taken before the page painted, kept until the entry changed, and a still of a tab that had closed was kept too. A still that comes back one flat colour (`AgentMonitorLayout.isBlank`, 12 × 12 sRGB, 3/255) is never shown: it is tried again up to `blankThumbnailRetries` (3) times at the 1 s throttle ("…" meanwhile), then the thumbnail says "No page" until the entry changes; a session whose tab closed (`AgentMarkingHooks.tabDidClose`, called by `WebKitTab.close`) or has no web view shows "No page" and drops its picture. Lesson: a still in flight is not pending work; a test that waits for "no pending work" must wait past the retries.
- **#1644** Every real-site session was named "claude-code", so thumbnails couldn't be told apart. `AgentMonitorController.displayNames` numbers same-name sessions in start order ("claude-code", "claude-code · 2", …; a name used once has no number) on the card, pill and thumbnails, and a thumbnail label that doesn't fit is cut in its name part so the number stays (`AgentMonitorThumbnailView.fitted`). Numbers follow the listed entries, so they shift when an older one leaves.

### M18 review round: fixes of the three reviews + adversarial QA (2026-12-11, #1645–#1705)

Details: the "Review round (2026-12-11)" sections at the end of `docs/features/m18-agent-safety.md` and `m18-agent-bridge.md`. Used: #1645, #1646, #1647, #1648, #1649, #1650, #1651, #1652, #1653, #1654, #1655, #1656, #1657, #1658, #1660, #1661, #1662, #1663, #1664, #1665, #1666, #1667, #1670, #1671, #1672, #1673, #1674, #1675, #1676, #1677, #1685, #1686, #1687, #1688, #1689, #1690, #1691, #1692, #1693, #1694, #1695, #1696, #1697, #1698, #1699, #1700, #1701, #1702, #1703, #1704, #1705, #1706.

- **#1645 Cancel the call, then check before every side effect.** Cancelling the caller's task stops nothing an unstructured inner task is doing; a step that sends real events must re-check (cancelled, paused, same session) right before each one, since the user's press arrives between two awaits.
- **#1646 A page call must end with its tab and its caller.** `callAsyncJavaScript` on a closing web view may never answer; a continuation resumed by the answer, the tab's close callback or cancellation (whichever first) keeps nothing alive and lets the driver run its steps in the caller's own task.
- **#1647 Wait on events, not sleeps.** Nested 2–4 ms polls made 500–800 main-actor wake-ups a second per call; observing the few `TabWebState` properties a wait reads, the tab's close and the driver's commit signal brought a click from 56 wake-ups to 3. `withObservationTracking` fires once per arm (re-arm after each change) and on `willSet` (re-check on the next turn).
- **#1648 Let the page wait for text.** A 30 ms native loop of `callAsyncJavaScript` round trips is replaced by one page-side `waitFor` of up to 1 s; the page's own timers are cheap and don't wake the UI process.
- **#1649 A step that was taken over doesn't compute a reply.** A batch used to turn every step error into a reply (settle + diff); for `.paused` / `.cancelled` that meant more page work on a tab the user now holds.
- **#1650 Real input needs a window; give it one without touching the user's.** Only a window's selected tab has its web view in a window, so a second session (or `newTab`, or a signed-in tab) couldn't act. Select it in the agent window when nobody looks at that window, else host it in an off-screen borderless window; never select a signed-in tab in the user's window and never activate Aere. Wait one presentation update after hosting so the probe's coordinates match the hosted size.
- **#1651 A queued question belongs to the task that asked it.** A waiter woken after Stop saw an empty question set and asked again for the new task; capture the task id at entry and re-check it after every wait, and after authorization in the session's call paths.
- **#1652 Prove the guard with a key, not a click.** A user's click in the middle of the page also moves the focus, so the agent's last key and Enter went nowhere even without the guard; the mid-text test takes over with a real → key (the caret stays in the field) so it fails without the fix.
- **#1653 A password revealed in a child frame before the agent's first call there was readable.** Cause: since #1697 a child
  frame runs only the hello stub at document start; the classifier (`AgentTargetScript`, with its "was a password" memory)
  comes with the first call, and its scan sees only fields that are `type=password` then. A sign-in frame where the user typed
  and pressed "show password" (`type=text`) before that call read as a plain text field, value included. Fix: the stub
  (`AgentPageFeature.childStubSource`) remembers password fields from the frame's start: a `MutationObserver` filtered to
  `type` / `autocomplete` (old value `password` / `current-` / `new-password`) and capture `focusin` / `input` listeners (also
  through open shadow roots via `composedPath`), all removed on disarm; `__aereAgentStub.wasPassword(el)` is asked by the
  classifier (`stubSaw`). Test `testQARevealedPasswordInAChildFrameBeforeTheFirstCallStaysHidden` (value `(hidden, 13 chars)`,
  typing refused).
- **#1654 A CSS-masked password field was a text field.** `<input type=text style="-webkit-text-security: disc">` (a home-made
  password / PIN field that keeps browsers from offering to save it) shows dots to the user but was classified `text`: its value
  came back in `read` and the agent could type into it. Fix: a computed `-webkit-text-security` other than `none` makes a
  typable element a password (`isMasked`). Test `testQACSSMaskedFieldIsAPasswordField`.
- **#1655 The one-line cap counted characters.** `AgentUntrustedText.line` cut at `limit` Swift `Character`s, and one
  character can carry any number of combining marks: a download name or decoded address of "a" + 20,000 × U+0301 passed whole
  (one 40 KB effect line outside the fence). Fix: at most `limit × maxScalarsPerCharacter` (8) scalars are read (the rest is cut
  with "…"), and each kept character keeps at most 8 scalars (flags and accented letters unchanged). Test
  `testQAOneLineCapHoldsAgainstCombiningMarks` (also NEL, U+2028 / 2029, bidi isolates, ZWJ, BOM).
- **#1656 A dropped key kept working for connections already open.** Connect again (rotation, `AgentClientTokens.register`)
  and `revoke` dropped the key and its "Always", but an MCP connection that came in with it went on acting and the key's
  command-line session stayed open. Fix: `AgentClientTokens.endConnections(of:)` closes every live `AgentMCPServer` whose
  `client.clientID` was dropped (`endConnection()`: the socket closes, calls stop, the session ends) and
  `AgentBridgeCLI.closeSessions(clientIDs:)` ends its command-line session (and any open question). Forget in Allowed agents
  still only removes "Always" (the key stays, open connections go on). Tests `testQARotatedKeyEndsItsOpenMCPConnection`,
  `testQARevokedKeyEndsItsCommandLineSession`.
- **#1657 Unverified programs could keep an approved agent out of the consent queue.** The #1666 cap counted every question,
  so programs without a key naming themselves "A", "B", … filled the 8 places (re-asking as each times out) and a client with
  a Connect key was denied at once. Fix: `maxQueued` counts unverified questions only; a verified client is never refused for
  a full queue (one question per key) and its question goes right after the card on screen, before unverified ones waiting.
  Test `testQAUnverifiedFloodCantKeepAKeyedAgentOut`.
- **#1658 "Show password" that swaps the element.** A re-render that replaces the password `<input>` with a new `type=text`
  one carrying the value left nothing for the per-element memory. Fix: the classifier and the child stub also remember the
  `id` and `name` of every password field of the document (≤ 200), and a text input with one of them is a password. Test
  `testQASwappedRevealedPasswordStaysHidden`.
- **#1660 Connect keys.** Cause: a self-declared name was the only identity. Fix: Settings ▸ Agents ▸ Connect writes a new random key (`aere_` + base64url of 32 bytes from `SecRandomCopyBytes`) into the agent's MCP entry as `env.AERE_CLIENT_TOKEN` (JSON / TOML; `claude mcp add -e AERE_CLIENT_TOKEN=<key>`, so the key is briefly in `claude`'s arguments: Claude Code has no other way in). Aere keeps only the SHA-256 (`AgentClientTokens`, `Consent/AgentClientTokens.swift`; defaults key `aere.agents.bridge.clientTokens`: `agent:<hex>` → name, target, via `mcp` / `cli`), never in the Keychain. The helper takes the variable out of its environment at start (`unsetenv`, so nothing it starts inherits it), sends it as `token` in the hello and never logs it. Aere keys "Always", the session's client id (`agent:<hex>`) and the display name by the key; `clientInfo.name` is display only. A client without a known key always meets the card: title "“<name>” (unverified name) wants to use Aere", no Always button, line `aere.agentConsentOrigin`; each connection is its own question (`mcp-once:<uuid>`). Connecting an agent again rotates its key (the old key and its Always go). A config entry whose key Aere doesn't know isn't "connected". Previews show `(new private key)`, never a key. **Migration:** name-keyed entries in `aere.agents.bridge.allowedClients` are never honoured and are dropped at launch and when the bridge starts (`AgentBridgeConsent.dropLegacyAllowedClients`); those agents ask again until connected through Connect. Tests: `testConsentNameSpoofWithoutKeyGetsCard`, `testConsentLegacyAllowedClientsDroppedAtStart`, `testConsent` / `testQAClientNames` (updated), Connect tests (keys in written files, rotation, unknown keys not connected, TOML env merge), `AgentSettingsE2ETests.testAllowedAgentsListAndForget`, `RealAgentsE2ETests.testScenarioPlumbingWithFakeAgent` (the fake agent's config carries its key).
- **#1661 Who started the helper, checked by Aere.** The card's origin line names the helper's parent: Aere reads the peer pid (`LOCAL_PEERPID`), its parent (`proc_pidinfo`), the parent's executable name and its code signature (`SecCodeCopyGuestWithAttributes` + `SecCodeCheckValidity`: signing identifier and team, "Apple" for Apple's own, else "not signed or not verified"). Verified by the app, not the helper (`AgentBridgeCaller`, `Server/AgentBridgePeerCheck.swift`). It is information for the user, not an identity: a key decides. Test: `testConsentNameSpoofWithoutKeyGetsCard`.
- **#1662 Command-line sessions by key.** One session per key (`AgentBridgeCLI.sessionIDs[agent:<hex>]`); without a key, Allow Once covers that one invocation (a one-shot session closed when the command ends) and the next asks again; two programs never share a session. "Install skill" writes `<skills folder>/aere/aere` (0700) that runs the helper with that agent's own command-line key (via `cli`, name "<Agent> (aere command line)"). Test: `testCommandLineWithoutKeyGetsItsOwnOneShotSession`, `testCommandLine` / `testQAClientNames` (updated), `testConnectInstallSkill`.
- **#1663 stdin EOF drained answers away.** Cause: `aere mcp` exited at stdin EOF, dropping answers to calls still running. Fix: the helper sends `{"aere":"endOfInput"}`, half-closes the socket (`shutdown(SHUT_WR)`) and keeps relaying until Aere closes (at most `AERE_HELPER_DRAIN_TIMEOUT`, 300 s); Aere stops reading at the marker, closes the MCP server once its calls are answered (`AgentMCPServer.inputEnded`, `AgentBridgeSocket` keeps the descriptor for the write side). Test: `testMCPHelperDrainsAnswersAfterStdinEOF`.
- **#1664 `--socket` anywhere.** The helper took `--socket <path>` from any position, so a command's own text could redirect it. Now only as the first argument (`aere/main.swift`). Test: `testSocketOptionOnlyBeforeCommandWord`.
- **#1665 Boolean request ids.** `notifications/cancelled` with `requestId: true` matched request 1 (`NSNumber` bridging). `AgentMCPServer.key` refuses `CFBoolean`. Test: `testMCPBooleanCancelIDIsIgnored`.
- **#1666 Consent queue cap.** Questions waiting are capped at `AgentBridgeConsent.maxQueued` (8) and key-less questions of one name at `maxPerUnverifiedName` (2); more are denied at once (`refusedQuestions`); a keyed client's repeats share one question. (Since #1657 `maxQueued` counts unverified questions only and a keyed client is never refused.) Test: `testConsentQueueIsCapped`.
- **#1667 Launcher override in Release.** `AERE_HELPER_LAUNCHER` let any environment make the shipped helper run a program; it is now compiled only in Debug (`#if DEBUG`, `aere/HelperSocket.swift`); tests run the Debug helper.
- **#1670 The field kind was checked once, before the action.** `AgentSafety.authorize` asked `target(...).fieldKind`, but a
  batch is authorized whole before its first step runs and a single call can wait up to 120 s on a grant card; `typeInto` /
  `fillOne` only looked at `type == "password"` to hide the echo. A one-page sign-in (`[type email, click Next, type secret]`,
  Next turning the same `<input>` into `type=password` + `autocomplete=current-password`) typed the secret. Fix: the driver
  asks the classifier again (`AgentDriver+Actions.swift` `refuseIfSecret`) before clicking the field, `prepareText` /
  `afterText` (`AgentActionScript.swift`) ask it in the same JS turn as `insertText` (also after `focus()`, whose handlers run
  synchronously, and for whatever element has focus then), and the last character's real key press is preceded by both
  checks. `.value` inputs (`type` / `fill` on date-like fields) are checked too. The refusal is the policy's own error, now
  `AgentError.sensitiveField` (Core). `AgentTargetScript` remembers a field as a password in any direction (to or from
  `type=password`, or through `current-` / `new-password` autocomplete), scans the document at injection and observes
  `autocomplete` as well as `type`. Test `testBatchRefusesAFieldThatBecameAPasswordAfterAuthorization`.
- **#1671 `key` could type into a sensitive field.** `isPrintableKey` treated any ⌥ combination as non-printable (⌥a types
  "å"), and `"+"` / `"Shift++"` split into an empty last part; `Space` was never checked. Rule now: only ⌘ / ⌃ make a key
  non-printable, a last part `+` is a character. Named keys stay allowed by the policy (Space presses buttons and scrolls),
  but the driver (`refuseKeyIntoSecret`) asks the agent world for the focused element right before any key that can type (a
  character without ⌘ / ⌃, Space, Enter in a textarea / contenteditable) and refuses a password / card / code field, also
  inside a batch. Focus inside a child frame: every attached frame is asked (a frame's `hasFocus` is false while the window
  isn't key), any secret answer or a frame that can't be asked refuses. Tests `testKeysThatTypeNeverReachASecretField`,
  `testPrintableKeyRule`.
- **#1672 Values of card / code / revealed password fields were readable.** The snapshot (`AgentSnapshotScript`
  `isSecretField`) and `inspect` used `type === 'password'` only; a card number or 2FA code the user typed during a handoff,
  or a password shown with a "show password" button, came back in `read`, `inspect` and diffs. Both now use the classifier
  (`__aereAgentTarget.isSecret`) and print `(hidden, N chars)` (inspect: `value=(hidden, N chars)`, `text=` likewise);
  `afterText` returns no value for those fields, so the `⚠ field now reads` readback can't echo one. Test
  `testSecretFieldValuesNeverReachTheAgent`. Not covered: the text children of a card-like contenteditable still render as
  text lines (only its `= value` is hidden).
- **#1673 Page text in Aere's own lines.** A JavaScript dialog message kept its line breaks (`alert("\nok click b3\nAere: …")`
  forged whole lines in the effect), and element names, option labels, `shortURL` (percent-decoded: `%0A` is a line break),
  download file names and navigate's final address went into effect / error / next-step lines outside the fence. One rule,
  `AgentUntrustedText.line` (`Agents/Core/AgentUntrustedText.swift`): line breaks and tabs become spaces, control and
  bidi / format characters (Unicode Cc / Cf, U+2028 / 2029) are dropped, spaces collapse, length capped. Used by
  `TabPrompt.effectText`, `AgentDriver.quoted` / `shortURL`, probe and cover names in `locate`, download names, `setValue`'s
  answer and option list, stale-ref nearest, navigation failure titles and navigate's final address. The command line's
  `--json` keeps the `AgentToolResult` / `AgentError` keys (tools decode it as before) and puts page-derived string values in
  their own `<untrusted nonce>` fence (`AgentBridgeFormat.fencedForJSON`: snapshot / find text, diffs, navigate's title,
  console / network text, tab titles and addresses, inspect / run text). Test `testPageTextInEffectsAndErrorsIsOneLine`.
- **#1674 Console and network logs ignored the frame grant filter.** An ungranted cross-origin frame's console output and
  request addresses (query tokens) reached the agent although `read` shows that frame only as `(not granted)`. Each entry now
  keeps the sending frame's origin from WebKit (`WKScriptMessage.frameInfo.securityOrigin` in `AgentFrameHelloRouter`,
  never the page's word), and `AgentDriving.console` / `network(_:since:allowedFrameOrigins:)` (Core; drivers without frames
  default to the unfiltered log) keep only entries whose origin the filter holds; Sessions pass the same readable-origin set
  as `read`. Test `testConsoleAndNetworkLeaveUngrantedFramesOut`. **Screenshots (L3) stay unfiltered:** `screenshot` is pixels
  and shows an ungranted cross-origin frame that is on screen (with "use signed-in sessions" on, a granted page could frame a
  framable signed-in third-party page); it needs read on the page's origin. Blanking ungranted frame rects was not built.
- **#1675 Matrix parameters hid a blocked segment.** `AgentHardBlocks.reason` now matches `matchablePath` (from
  `URLComponents.path`, each segment cut at its first `;`), so `/checkout;jsessionid=1` is `/checkout`. Test
  `testHardBlocksSeeThroughMatrixParameters`.
- **#1676 A batch acted on a site it wasn't authorized for.** Every step is authorized against the page the batch starts on;
  a `click` that navigated to another (read-granted) origin let later ref-less steps (`key Enter`, `Space`, `scroll`) act there
  without an act grant. The driver's batch now stops after a step that moved the main document to another origin (an allowed
  main-frame navigation since the batch began, recorded by `AgentGateObserver` with `isMainFrame`, or the committed address;
  a load in flight is waited for ≤ 2 s): `error batch stopped after step N of M: the page moved to another site (…), and the
  remaining … were checked only against …`. Test `testBatchStopsWhenTheSiteChanges`.
- **#1677 Folds without an element.** A container whose aria node isn't an element (a shadow root, a fragment) could fold its
  items with no line or `L` ref to unfold them; such containers no longer fold. The fold threshold is "more than 15" items
  (16+), as this area's driver doc says; `docs/development.md` item 37's "15+" is one off.
- **#1685 Turning off "Let agents use my signed-in sessions" left running sessions in the user's profile.** The setter only
  posted `didChangeNotification`; `AgentSession.usesSignedInSessions` / `profileID` are fixed at open, so a connected client
  kept acting with the user's cookies (a command-line session is renewed by every call). `setAgentsUseSignedInSessions` now
  also posts `AereSettings.agentsSignedInSessionsDidChange`; `AgentSessionManager` closes every session with
  `usesSignedInSessions` when `agentsMayUseSignedInSessions` (switch on **and** a consent time) is false (`closeSession`:
  agent control cleared, cards cancelled, calls in flight answered). Belt and braces: `AgentSession.preflight` refuses such a
  session with `noSession` "This session ended: the user turned off signed-in sessions for agents." whenever the switch or
  the consent is missing. Agent-profile sessions go on. Tests `testReviewSignedInSwitchOffEndsSignedInSessions`,
  `testReviewSignedInSessionRefusedWithoutConsentInPreflight` (both failed before).
- **#1686 Watch mode counted the agent window as "in front".** `isInFront` was "selected tab of a window with `isVisible`";
  the agent window is ordered behind the user's windows but `isVisible`, and its tab is always its selection. Now
  `AgentWatchMode.isInFront` (new `Sessions/AgentWatchMode.swift`) looks at where the tab's live web view is: a user's
  (non-agent, non-private) browser window that is on screen; the agent window only while it is the key window and on screen;
  the monitor panel only while `AgentMonitorController` lends this web view to the lens and is not folded; never the
  off-screen input host (`aere.agentOffscreenHost`) or another window. "On screen" = `isVisible`, not miniaturized,
  `occlusionState` contains `.visible`; it is the seam `AgentWatchMode.isOnScreen` (windows are ordered back and occluded
  under the XCTest host; reset by `AgentWatchMode.resetForTests()`, called from `AgentSessionsFeature.resetForTests()`).
  Split panes count (their web views are in the window). Tests `testReviewWatchModeAgentWindowIsNotInFront` (agent window
  and off-screen host refused, user window accepted / refused when not on screen),
  `AgentMonitorE2ETests.testReviewWatchModeAcceptsTheLiveLensOnly` (lens live: a watch-mode act passes; folded: refused);
  `testWatchModeNeedsTheTabInFront` now sets the seam.
- **#1687 A task act grant wiped a held session read grant.** `AgentGrants` kept one memory entry per origin, so (read,
  session) was replaced by (act, task) and `taskDidEnd` then dropped it (and the converse lost the session read when the
  task ended). Entries are now kept per origin **and scope** (`once` / `task` / `session`), the strongest level per scope;
  `coverage` answers from session, then task, then once; `consume` removes only the once entry; a broader grant that covers
  an unused once grant drops it; `taskDidEnd` keeps only session entries. Test `testReviewTaskActGrantKeepsSessionReadGrant`
  (failed before).
- **#1688 A deleted profile's "Always" grants stayed in the cache** (the rows cascade in the store, but Settings ▸ Agents ▸
  Sites listed them until relaunch and editing one failed on the foreign key). `AgentSettingsFeature.profileDeletedHook`
  (what `AgentProfileHooks.profileWasDeleted` holds) now also calls `AgentSafety.profileWasDeleted` →
  `AgentGrants.profileWasDeleted`. Test `testReviewDeletedProfileFolderGrantsLeaveTheCache` (failed before).
- **#1689 Per-tab bookkeeping in `AgentSafety` was never purged** for closed tabs (`fieldKinds` / `frameOrigins` /
  `authorizedOrigins` of a call that ended before its audit, `mainFrameDenials`, `gateNotes` of a card whose `didDecide`
  never came). `AgentSafety.purgeTabState()` keeps only tabs that are open and agent-controlled (gate notes by their tab key
  prefix); it runs in `sessionDidEnd` (after `AgentSession.end` cleared its tabs' control) and when a session forgets closed
  tabs (`AgentSession.pruneClosedTabs`). `tabStateCounts` for tests. Test `testReviewPerTabSafetyStateIsPurged`.
- **#1690 (perf #9) Attention caret.** `AgentAttentionMarksView.isOnScreen` treated an ordered-out window as on screen
  (meant for a panel not shown yet), so the 2 Hz caret blink kept running with the monitor hidden. It now counts a window
  that was visible once and is ordered out as off screen (`wasShown`, reset when the view moves to another window); the blink
  timer has `tolerance = 0.1`. Test `AgentMonitorE2ETests.testReviewCaretStopsBlinkingWhenOrderedOut`. Not done: boiling the
  working mark only while a call is in flight (a design change for the monitor area).
- **#1691 (perf #10) Unbounded driver bookkeeping.** `AgentSnapshotScript.pruneRefs` (runs past 20,000 refs) now also drops
  `descOf` entries of refs that left `byRef`, except the newest 5,000 (a stale-ref answer still names those).
  `AgentGateObserver` keeps absolute marks (`base` + `events.count`): `begin()` returns the action's mark, `end(_:)` takes it,
  and events below the lowest mark still in use are dropped, so overlapping actions of several sessions don't grow the list.
  Tests `AgentDriverE2ETests.testReviewRefDescriptionsArePrunedWithTheirRefs`,
  `testReviewGateObserverTrimsBelowTheLowestLiveMark`. Not done: a global cap on MCP resources across connections.
- **#1692 (perf #12)** Every `AereSettings.didChangeNotification` refreshed the whole page, and the Accounts section started a
  Keychain query each time, even with Agents off and the page in no window. `AgentsSettingsPageView.refresh` now refreshes
  Accounts only when Agents are on and the page is in a window (showing the page or turning Agents on reads them; the
  section still reads once when built and on credential changes while in a window). `AgentAccountsSectionView.refreshCount`
  for tests. Test `AgentSettingsE2ETests.testReviewAccountsRefreshOnlyInAWindowWithAgentsOn`.
- **#1693 Real input dropped when the web view left its window mid-action.** `hostForInput` ran once, at the start of an action; the action then awaits (probe, focus click, `prepareText`, secret checks), and during any of those another session's action could select its own tab in the agent window (`AgentInputHosting` step 1), the user could select another tab there, or the agent window could close. `AgentInput.click` / `press` return silently for a web view with no window, so A's click, its last typed key and its Enter went nowhere while the reply said `ok click` / `type`. Fix: `AgentDriver.webViewForInput` (`AgentDriver+Actions.swift`) re-hosts synchronously through the new `AgentDriverHooks.hostForInputNow` (same `AgentInputHosting.host`) in the same main-actor turn as each real event (click, the last key, Enter, `key`), and the early sanity checks use it too; the probe's size holds (same agent window page, or the web view's own frame off screen). Two sessions in the agent window now ping-pong the selection per event, each event landing in its own page. Tests `testQAReviewClickLandsWhenAnotherSessionTakesTheAgentWindowMidAction` (B's hosting lands at A's `click` checkpoint: before, A's page read `start`), `testQAReviewTypingLandsWhenTheAgentWindowSelectsAnotherTabMidAction` (the agent window selects B's tab before A's last key and Enter: before, no submit).
- **#1694 The off-screen input host kept a web view after its session ended.** `AgentOffscreenHost` held the last hosted web view until another one came; for a signed-in session that is the user's own tab, left in a window on the window list with occlusion detection off, so WebKit ran its page as visible (timers, frames, media) for as long as Aere ran. Fix: `AgentOffscreenHost.release(_:)`, called by `AgentSession.end` for every tab it lets go (removes the view, orders the empty window out). Test `testQAReviewEndedSessionLeavesNoWebViewInTheOffscreenHost` (before: the tab's web view was still in `aere.agentOffscreenHost`).
- **#1695 Diff on integers, and only as far as the edits reach.** The LCS table was n·m cells of string compares on the main actor (250 ms for 2,000 lines); interning lines and banding the DP by the Myers distance keeps the same answer at a fraction of the work, and running it detached keeps the UI free.
- **#1696 "Never sleep" doesn't scale with an agent's tabs.** An agent opens tabs and forgets them; exempt only what is in use (a call in flight, the current tab, a short grace) and wake on demand. A woken tab reloads, so refs from before must fail with a reason, not a generic "stale".
- **#1697 Child frames need an address, not an engine.** Most frames are ads and embeds the agent never touches; a 5 KB stub that says hello keeps frame ids stable, and the engine goes in on the first call through the existing missing-engine path.
- **#1698 Batch what the page sends.** One `postMessage` per console line is one IPC and one main-actor hop each; a 60 ms batch keeps order and origin and turns a 200-line burst into 4 messages. Flush before reading, or the tool misses the last lines.
- **#1699 An observer the agent isn't waiting on is wasted.** Watching the document for its whole life ran a callback per frame on animated pages; watching only while an action settles, and otherwise noting "something changed" once and disconnecting, keeps the speculative snapshot's staleness check.
- **#1700 Only the snapshot call needs the main actor.** Drawing boxes, scaling and PNG encoding on the main actor stalled it ~17 ms per screenshot; `CGImage` work is thread-safe, so do it detached.
- **#1701 Remember where you stopped looking.** Re-scanning a growing buffer for a newline after every 64 KB chunk is quadratic in the line's length.
- **#1702 Don't draw what nobody sees.** The folded monitor and unlisted sessions took thumbnails no view showed.
- **#1703 Console lines logged as a page leaves were lost.** The #1698 batch waits 60 ms for its timer; a document that navigates, reloads or closes runs no more timers, so `console.log(…); location.href = …` and anything logged in the page's own `pagehide` / `unload` handlers never reached the driver (before #1698 each line went at once). Fix (`AgentDevData.swift`, agent world): on `pagehide` everything waiting is flushed and every later line is sent at once; `pageshow` (back/forward cache) batches again; both listeners go on disarm. Test `testQAReviewConsoleLinesLoggedAsThePageLeavesAreKept` (before: no lines at all).
- **#1704 The speculative snapshot vouched for a page nobody watched.** Idle, the action script's observer notes the first change and disconnects ('off', #1699). A change landing between an action's settle and its `fingerprint()` call put the observer 'off' before the fingerprint was taken, so every later change was unseen and the next overview `read` answered from the old snapshot (`lastReadWasSpeculative`). Fix (`AgentActionScript.swift`): `fingerprint()` taken while 'off' counts the unwatched stretch as a change (epoch + 1) and reconnects ('idle'). Test `testQAReviewSpeculativeReadAfterAnUnwatchedChange` (a wrapped `fingerprint` makes one page change right before the real one, as a page timer could; before: the read was speculative and missed "Changed later"). `testActionMetrics` (speculative hit on an unchanged page) still passes.
- **#1705 Every event-driven wait left an observation registration behind.** `AgentTabWatch` armed `withObservationTracking` per wait; Observation can't withdraw a registration, and ending the wait only made its callback a no-op, so on a page whose loading / address / dialog / control never changed they piled up (~3 per action: settle, raced diff, waits) until the next navigation fired them all as a burst of main-actor tasks. Probe `AgentTabEvents.armedObservations`: 3 → 93 after 30 clicks. Fix (`AgentDriveControl.swift`): one registration per tab in `AgentTabEvents`, shared by every wait on that tab and re-armed after a change only while a wait still listens. After: 1 → 1. `testPerfAgentWakeupsPerAction` unchanged (click 3, wait text 3, type + submit 7 wake-ups; was 3 / 3 / 6). Test `testQAReviewWaitsLeaveNoObservationsBehind`.
- **#1706** A page's own hop after the destination loaded failed the agent's `navigate`: any main-frame denial since the call began became "Aere refused this navigation", and the event-driven wait now sees the overflow denials of a page that navigates right after loading. Once the committed address is the destination (`AgentSession.sameDocumentAddress`), later denials are the page's and don't fail the call (`testCardSpamIsBoundedAndClearedByClosingTheTab`).
- **#1710 "Open With ▸ Aere Browser" on an `.html` file did nothing.** Two causes: Info.plist declared no document types, and `handleExternalURLs` (M7 hardening) refused every non-http(s) URL, so the `file:` URL Finder sent was only recorded in `refusedExternalURLs`, silently. Fix: `CFBundleDocumentTypes` for HTML / XHTML / web archive / SVG (rank Alternate) and `AereAppController.isOpenableLocalFile` (existing regular readable file with a web document extension) → a tab in the front window, never Little Arc / ATC. `/etc/hosts`, `.txt`, folders and missing files stay refused. Lesson: a hardening rule that drops input must leave a visible trace for the user, or a refused legitimate action looks like a hang. Test: scenario "Local web documents from Finder open as tabs (#1710)" in `PageRobustnessE2ETests.testPillCredentialsFileAndDataNavigationAndExternalIntake` (a stylesheet beside the file must apply).

### M18 Phase 5: Agent pane, launch side (2026-12-11, #1711–#1724)

Details: `docs/features/m18-agent-pane.md` "Launch side" and its QA round (hostile agent). Used: #1711–#1724.

- **#1724** `Process` is the wrong tool for an agent that must die with its chat: use `posix_spawn` with its own group, kill the group, and reap in deinit or the child stays a zombie.
- **#1711** Responses and notifications must go through one ordered stream; resolving an answer from the reader thread let a turn end before its last chunk.
- **#1712** A nested per-thread `config` in `thread/start` carries the MCP server and its key over the pipe: nothing in argv, nothing written to `~/.codex`.
- **#1713** In mcp mode the helper does not exit on a refusal: its fallback server answers every request with the reason as a JSON-RPC error, so tests read the error, not an exit code.
- **#1714** stdout closed, program alive: the dispatch read source fired again and again (0.63 CPU-seconds per 0.6 s in the test host) and the chat waited for an answer forever. Now the source is cancelled at EOF (its descriptor is never read again: a closed number can be reused by another file), and a program that stays alive without a voice for 1 s is killed, so the turn throws `.closed` and the events end. stderr EOF cancels its source too.
- **#1715** `fs/read_text_file` with `line: Int.min` or `limit: Int.max` (valid JSON from a hostile agent) trapped on `line - 1` / `start + limit` and crashed the whole app (`Crash: Aere Browser Dev` in the test). Both are clamped.
- **#1716** Permission requests were unbounded (one card each). At most 16 wait for the person (`ACPClient` / `CodexAppServerClient.maxPendingPermissions`); more are answered "cancelled" / "cancel" at once.
- **#1717** `start()` after `close()` spawned a program nobody would close (only deinit killed it). A closed client throws `.closed`.
- **#1718** A failed `start()` (initialize timeout or non-object answer, codex not signed in) left the program running until the client was released. The clients close themselves.
- **#1719** codex: a cancel that came before `turn/start` was answered did nothing (no turn id yet) and the turn ran to the end. The interrupt is sent as soon as the id arrives.
- **#1720** Agents switched off mid-chat left chat keys live and the agent programs running (only the socket and sessions went). `AgentBridgeFeature.stop()` now revokes every chat key (`AgentPaneKeys.revokeAll`) and closes every client the launcher handed out (`AgentPaneLauncher.closeAllClients`, weak references; the pane owns the clients).
- **#1721** `AgentPaneDeferredClient.close()` while its launch was still being resolved (a Keychain read) let the program start afterwards. `start()` checks again and throws `.closed`.
- **#1722** `AgentChatLaunch` printed its environment (a delivered Gemini key) in any `print` / failed assertion: it now prints variable names only. The revoked-key list is 2,000 long (was 200), so a stale helper keeps getting "this chat has ended" instead of an ordinary consent card.
- **#1723** (hardening, no bug shown) a write to a dangling symlink inside the project folder is refused; Foundation's atomic write replaces the link and doesn't write through it, as the test shows.

### M18 Phase 5: Agent pane, pane side (2026-12-11, #1730–#1748)

Details: `docs/features/m18-agent-pane.md` "Pane side" and its QA round. Used: #1730–#1748.

- **#1730 The turn's end overtook its last chunks.** The agent's chunks come on the client's `events` stream (handled by one task) while `prompt()`'s answer returns on another, so the answer could win: the chat went back to `ready` (and wrote "Stopped.") before the final text was drawn. Everything the agent sent before answering is already buffered in the stream, so `AgentPaneChat.drainEvents()` hops the main actor until a hop handles no event (≤ 64 hops) before ending the turn (replaced by #1747).
- **#1731 A test's "send" isn't done at Return.** Sending gathers the chips' context asynchronously first, so a test that waits for `ready` right after Return sees the old `ready`. `paneSend` waits for `sentMessages` to grow.
- **#1732 Keys into a page field are still on their way when the next click lands** (as #126): typing into two page fields and then opening the pane put the tail of the second field's text into the composer. Type one field, wait for its `value`, then click the next.
- **#1733 A lent web view must be skipped by its own pane.** Reparenting the agent tab's web view into the Watch pane is undone the moment the agent window re-shows that tab (`syncContent` re-adds it). `TabPaneView.borrow` records the lender, the lender skips a borrowed tab and rebinds its marking slot, and `returnBorrowed` gives it back explicitly.
- **#1734 Expand must route through the default handler.** Monitor tests reset `expandHandler` to `bringAgentTabInFront`; replacing the handler would have been undone by them, so the pane is tried first inside the default handler.
- **#1735 The Watch tab's title came from the session's change notices, which don't fire for a page title.** It now observes the tab's `TabWebState.title` directly.
- **#1736 The ownership hook reads `Harness/AgentPane` as a folder,** so `Harness/AgentPaneUISupport.swift` was refused; the helpers live in `Features/AgentPane/`.
- **#1737 The pane's limits are the agent's limits, not the person's.** An agent can send anything at any rate, so every store the pane keeps is capped where it is filled, not where it is drawn. The caps are: an answer 60,000 characters, a thought 20,000, a tool title 300, tool input / output 4,000 each, 200 tools per activity row, 400 rows (trimmed 100 at a time), 50 plan steps and 32 queued questions.
- **#1738 The transcript grew without bound.** 20 MiB of answer went into one `NSTextField`, 10,000 tools into one row, and thousands of rows into the stack. Each cap now says what it dropped: a note at the end of the answer, "… N earlier tool calls not shown" in the activity details, and one "… Earlier lines (N) aren't shown." notice at the top. Trimming rows sends `.reloaded`, so the transcript is rebuilt once and doesn't keep indexes that no longer match. Length is tracked as the text grows (O(1) per chunk), not recounted.
- **#1739 A second permission question replaced the first.** The first was never answered, and the agent waited on it forever (the client allows 16 at once). Questions now queue first in, first out, and the card shows the head. An answer is tied to its request id, so a card replaced under the pointer can't answer the next question. Cancel / Esc / end of turn answer every waiting question "cancelled". Duplicates are ignored, and more than 32 are refused at once.
- **#1740 Bidi overrides and control characters from the agent reached the label.** U+202E could make an answer read backwards next to the person's own text. `AgentPaneChat.displayText` drops Cc / Cf / Zl / Zp scalars except newline, tab and the ZWJ / ZWNJ that emoji and some scripts need. Line and paragraph separators become newlines.
- **#1741 A hung page locked the composer for good.** Reading Page text or the selection called into the page with no timeout, so a page in an endless script never answered and the send never finished (`isSending` stayed true). Both reads now race a deadline (`AgentPaneContext.readDeadline`, 3 s, counted in `timedOutReads`), and the message goes without that block.
- **#1742 The field check stopped at a shadow host.** `document.activeElement` stops at the shadow host, so the password / editable check saw a plain element (in practice WebKit's `getSelection()` hides a shadow selection anyway, so nothing was read; defensive). The script now walks `shadowRoot.activeElement` down to the real field.
- **#1743 Two panes watching one tab lost the page's home.** When B borrowed from A, the lending record named A as the source, so B letting go put the web view into A's pane, or into nowhere once A was gone. Now a pane that starts watching makes every other pane stop watching that tab, and `TabPaneView.borrow` keeps the original source when the page is taken from another borrower.
- **#1744 Closing the watched tab left an empty Watch tab and a stale lending record.** The controller now registers `WebKitTab.watchClose` while watching: the close ends Watch, drops the record and refreshes the sessions. The watcher is removed again when Watch ends.
- **#1745 The pane width is one setting, but only the window that changed it followed.** Every open pane now follows `aere.agentPane.width` from the settings observer, except while its own divider is being dragged.
- **#1746 External rows reused ids.** Row ids were `external.<index>` with the index taken from the current count. When a session ended and another came, two rows briefly shared an id and a test (or VoiceOver) pressed the wrong one. The index now only grows, and resets when the pane closes.
- **#1747 A fast agent's turn ended mid-answer (replaces #1730's 64-hop limit).** Each main-actor hop handles about one buffered event, so with a few thousand chunks still queued the turn ended at hop 64 and the rest was drawn under the next message. The real clients put `.turnEnded` into the stream just before `prompt` returns. Once a client has been seen doing that, the turn waits for its marker; otherwise (and after a failure, which sends none) it waits for a quiet hop. Either way it waits at most `drainLimit` (5 s) and stops early if the chat closes.
- **#1748 The header clock kept ticking after Agents was switched off mid-turn.** `refreshAll` returns before `refreshPhase` once agents are off, so the 1 s timer was never stopped. `endChat` now stops it with the chat.

### Content blocking: pages the user opens, hiding exceptions (2026-12-11, #1761–#1762)

- **#1761 A t.co link on X showed "The URL was blocked by a content blocker".** Peter Lowe's list has `||t.co^`;
  SafariConverterLib gives a filter without type options no `resource-type`, and WebKit applies such a rule to every type,
  the main document included, so clicking any X link (all go through t.co) failed. The built-in `/ads/`, `/trackers/`,
  `/analytics/` rules had the same shape. Fix: each network shard puts `FilterListConverter.topLevelDocumentAllowance`
  (`resource-type` document + popup, `load-context` top-frame, `ignore-previous-rules`) after the rules that may hit any
  type and before the rules that name documents (`$document`, `$popup`, non-block actions); the built-in list has it
  after its block rules; plan cache format 3. Lesson: a WebKit rule without `resource-type` is not "a subresource rule"
  — it also blocks the page itself; list authors mean subresources unless they write `$document`. Test
  `ContentBlockingE2ETests.testListedHostBlocksSubresourcesButNotAClickedTopLevelLink` (fails with the owner's card
  without the fix); real lists: `RealAdblockE2ETests` `REAL-ADBLOCK tco` lines.
- **#1762 `$generichide` exceptions switched network blocking off on whole sites.** SafariConverterLib converts
  `@@://127.0.0.1$generichide` / `@@||site^$ghide` / `$elemhide` to `{"url-filter":".*","if-domain":[site]}` +
  `ignore-previous-rules`, meant to sit after the hiding rules. Aere copies every `ignore-previous-rules` into the network
  shards, so these 871 (real lists, 2026-12-11) cancelled every network block on their sites — found because t.co was
  not blocked as an image on a 127.0.0.1 page. Fix: `FilterListConverter.isCosmeticOnlyException` lines go through their
  own batch that keeps only the advanced form (`documentExceptions`); 2 genuine site-wide exceptions remain. Lesson: when
  a converter's output is regrouped (network vs cosmetic shards), check that each rule's meaning survives the move — an
  `ignore-previous-rules` cancels whatever precedes it in *its* list, not what its author had in mind.

### Agent pane: Claude Code "Connected" but unusable (2026-12-11, #1763)

- **#1763 Settings said "Claude Code ✓ Connected" while the Agent pane said "claude-agent-acp isn't installed".** The two
  screens checked different things under one word: Settings checked that Claude Code's MCP config points at Aere, the pane
  needs the separate ACP adapter that nothing installed or explained (seen on the owner's MacBook after beta 18). Not user
  error. Fix: the pane offers a one-press setup that installs a pinned adapter into Aere's own folder
  (`AgentAdapterInstaller`), the launcher finds that copy, Settings reads the pane's own choices and shows "chat needs
  setup" + Set up, and Connect on Claude Code finishes the setup. Lesson: a status word in Settings must mean what the
  feature that uses it needs; when two parts of the app judge readiness, make one read the other's answer instead of
  checking something nearby. Tests: `AgentPaneE2ETests+Setup.swift`, `AgentSettingsE2ETests+ChatSetup.swift`.

### Agents: "install Node.js yourself" (2026-12-12, #1764)

- **#1764 Beta 19's one-press Claude setup stopped at "needs Node.js 22 or newer, install it from nodejs.org", and Gemini
  CLI / GitHub Copilot just said "isn't on this Mac".** The setup only automated the last step and handed the person the
  hard one. Fix: Aere downloads its own pinned, SHA-256-checked Node.js into its folder when the Mac has none new enough,
  installs missing agents with one press the same way, opens the agent's own sign-in in Terminal when it says it isn't
  signed in, sets connected agents up by itself in Settings, and finishes setups when onboarding ends with agents on.
  Lesson: "set up" means every step to a working chat; a message that asks the person to install something is a step
  Aere hasn't done yet. Keep private installs private: Aere's own folder, its own npm cache, PATH changed only for the
  processes Aere starts, no scripts run at install, versions and the runtime's hash pinned in source.

### Agents: Antigravity "not on this Mac" while installed (2026-12-12, #1765)

- **#1765 The Agent pane offered "Gemini CLI" (deprecated) and said Antigravity wasn't on this Mac for someone who had
  `agy` installed.** Aere only ever looked for `gemini`, never `agy`, and only on the login shell's PATH; Google's
  installer puts `agy` in `~/.local/bin`, a folder many setups add to PATH only in ~/.zshrc, which `zsh -l -c` doesn't
  read. Fix: Antigravity replaces Gemini CLI everywhere (`agy acp`, its own Google sign-in), the detector also searches
  the folders installers use, and a missing `agy` installs from Google's checksum-pinned build into Aere's folder.
  Lesson: detect a program the way its installer installs it, not only the way a terminal finds it; and when a vendor
  renames or retires a tool, follow it in the registry, detection and Settings together, or one screen keeps the old name.

### Ink Nudge back / forward swipe (2026-12-13, #1766)

- **#1766 A slow, short swipe armed the commit as a "flick".** Release speed was the travel of the recent samples divided
  by the time from the oldest sample's own timestamp, so with one sample in the window the span was the 40 ms floor and a
  single 20 pt step read as exactly 500 pt/s, the flick threshold. Fix: each sample keeps the time of the sample before it
  and speed spans from there (`HistorySwipeModel.speed(at:)`; the claim sample spans from `began`). Lesson: a velocity
  needs the interval each delta covers, not the timestamps of the deltas themselves; test a release speed with one
  sample, two samples and a pause, not only with a smooth stream.

### Release builds: coverage instrumentation in shipped binaries (2026-12-13, play-test)

- **Every Release build, beta 25 included, was built for code coverage.** The main binary, `AereAgentKit` and the
  `aere` helper all had `__llvm_prf_cnts`, so each wrote a `default.profraw` into its working folder when it exited. The
  helper runs inside an agent's copy of the person's project, so the file appeared there and Aere then said the copy had
  uncommitted changes ("Keep this chat's copy?"). Fix: `ENABLE_CODE_COVERAGE[config=Release] = NO` in the project, and
  `ENABLE_CODE_COVERAGE=NO` on the command line of `tools/install-dev.sh` and `tools/make-aere-browser-dmg.sh`, which is
  needed too: SwiftPM package targets (ContentBlockerConverter, FilterEngine, PublicSuffixList, Punycode) don't read the
  project's settings and are still compiled with `-profile-generate` without it. Both scripts now run
  `tools/check-no-coverage.sh`, which fails the build if any Mach-O file in the app has a profile counters section.
  Lesson: check the shipped binary, not the build settings; a build setting in the project doesn't reach package targets.

### Pages: sign-in, leave page, certificate details (2026-12-13, #1840–#1842)

- **#1840 A dropped connection said "You're offline".** `NavigationFailure.from` mapped `NSURLErrorNotConnectedToInternet`
  and `NSURLErrorNetworkConnectionLost` in one `case`, so a server hanging up part-way (the Mac fully online) told the
  person to check their internet. Fix: separate cases, "The connection was lost" for -1005 (`TabWebState.swift`).
  Lesson: map each error code you name to its own words; a shared case is a claim that the person should do the same
  thing for both. Test: `PageSafetyE2ETests.testOfflineAndConnectionLostMessages` (a loopback server that reads the
  request and closes).
- **#1841 A tab closed while its page was being asked held a window close or a quit forever (found in review).** The
  first cut dropped a waiting close request's completion when the tab went some other way (Archive Tab, an agent, another
  window), so `LeavePageGate` never moved on: `windowShouldClose` kept refusing and `.terminateLater` was never answered.
  Worse, the prompt being cancelled during `close()` answered the request as Stay. Fix (`WebKitTab+BeforeUnload.swift`,
  `WebKitTab.close()`): a tab that went counts as "may go", and the request is finished before the prompt is cancelled;
  a `_tryClose` WebKit hasn't answered is tracked (`awaitingTryClose`) so its late `webViewDidClose` never closes a tab
  the person kept. Lesson: every waiter in a chain of async questions needs an answer on every exit path, including the
  subject disappearing; "drop the callback" is never neutral.
- **#1842 WebKit asks "Leave this page?" on `_tryClose` for a page nobody touched.** The brief assumed WebKit only lets a
  page with user interaction run its `beforeunload` question; on the tab-close path (`-[WKWebView _tryClose]`) the
  private panel callback was called for a page that had only loaded (`PageSafetyE2ETests`, "untouched page never asks":
  1 ask, 0 presses). Fix (`WebKitTab+BeforeUnload.swift`): the panel answers Leave without showing unless the document
  got a real mouse or key press (`AereWebView.lastUserInputAt`, reset at every commit). Lesson: a "the engine enforces
  it" assumption about a private path needs a test with the precondition absent; SPI paths skip checks the public ones
  make.

### Command Bar: file names opened as web addresses (2026-12-13, #1860)

- **#1860 Typing `node.js`, `notes.txt` or `readme.md` in the Command Bar tried to open `https://node.js`.** `AddressResolver`
  took any bare `name.word` whose last word was 2+ letters as a host, so file names and dotted words never reached the
  search engine and failed as "server not found". Fix: the last word must be a real top-level domain on the public suffix
  list's ICANN section (or a local-network name such as `.local` / `.corp` / `.test`), and a short list of TLDs that are
  mostly file types (`.md`, `.py`, `.rs`, `.sh`, `.zip`, `.mov`, `.java`) is searched too when the word is bare. The
  address stays one ↓ away ("Open https://readme.md"), a visited site of that name is History's top site and opens first,
  and anything that says "address" (a scheme, `www.`, a path, a port) opens as before. Lesson: "looks like a host" needs a
  list of what hosts can be, not a character test; when a real TLD collides with a common file type, decide by what the
  person most likely meant and keep the other reading one key away. Tests: `CommandBarCommandsE2ETests+AddressBar.swift`.

### Agent lists: Settings and the Agent pane listed different agents (2026-12-13, #1940–#1941)

- **#1940 Settings ▸ AI Agents ▸ "Your agents" showed Cursor but not GitHub Copilot; the Agent pane's chooser showed GitHub
  Copilot but not Cursor.** Each list drew its own enum: Settings `AgentConnectTarget.allCases` (agents Aere can connect
  for browsing by writing its MCP entry: Claude Code, Codex, Antigravity, Cursor), the pane `AgentPaneAgentKind.allCases`
  (agents whose chats Aere can host over ACP / codex app-server: Claude Code, Codex, Antigravity, Copilot). Names were
  kept in four places too ("GitHub Copilot CLI" in one). Fix: one roster, `AereAgent` / `AereAgentRoster`
  (`Agents/Core/AereAgentRoster.swift`), with the order, names, logos, "@" words and what each agent can't do; every
  list (Settings, the pane, onboarding, @agent, Hand to, Add a Lead, "Agent programs on this Mac") reads it. An agent
  that can't do something in one place keeps its row there and says so ("Cursor can browse with Aere, but Aere can't
  run its chats yet."). Lesson: when two screens list "the agents", they must read one list; a capability is a property
  of a row, never a reason to drop it.
- **#1941 The two lists could also disagree about the same agent's state**, because each read a different detection
  (Settings the connector's config folders, the pane the programs on the login PATH). `AereAgentRoster.merge` decides
  once for both: here or not from the chat detection (for agents Aere can chat with), connected from the connector, and
  the same status words (`AereAgentState.line`). Lesson: merge two detections in one function both screens call, and
  test the two screens against each other, not each against its own fixture.

### Polish round: feeds, Privacy Report, ChatGPT plan line, Dock launchers, plain labels (2026-12-13, #1920–#1923)

- **#1920 A feed over 5 MB was refused, though the docs said it was cut.** The size cap was written as a refusal
  (`FeedFetcher` failed with "larger than 5 MB" on the `Content-Length` or the 5 MB + 1st byte) because a cut XML
  document can't be parsed whole. Fix: the download stops at the cap and keeps exactly those bytes, they are cut back to
  the last `</item>` / `</entry>`, and `FeedParser.parse(_:base:truncated:)` accepts the early end of the document; the
  folder's status says only part of the feed was read. A body with no whole item, a UTF-16 feed and token (JSON)
  requests are still refused. Lesson: a limit that protects memory should bound what is read, not decide whether the
  answer is used; when the format allows a clean cut (whole records), cut there and say so.
- **#1921 Clear Browsing Data for "Last Hour" emptied the whole 30-day Privacy Report.** The privacy hook carried no
  time range, so `PrivacyReportRecorder.clear` deleted every row of the profile. Fix: the range's `since` reaches the
  recorder and the store deletes `day >= <first day>` (rows are per day, so the first day goes whole, never less than
  asked); a history-only range clears the same days. Forget This Site already removed only the site's rows; a real-click
  test now proves it. Lesson: a cleanup hook must carry the scope of the action that triggered it, or it can only do
  "everything".
- **#1922 Settings showed "ChatGPT plan · Checking…" forever.** The line asked Codex with no time limit (finding Codex
  reads the login shell, and `codex app-server` can stall), only on a window becoming key (a line first shown in a window
  that was already key never asked), and never while Agents were off, so "Checking…" was all it could ever say in those
  cases. Fix: each ask races a 10 s timeout and ends in "Couldn't check your plan" with Try Again; the line asks when it
  moves into a window or is unhidden; with Agents off it says "Turn on Agents to check". Lesson: every "Checking…" needs
  a deadline and a way out, and must be started by the view appearing, not by an event that may already have happened.
- **#1923 A Dock launcher could open a stray build instead of the installed Aere.** The launcher ran
  `open -b <bundle id>`, and LaunchServices picks among every registered copy with that id, including a Release build
  left in DerivedData or a /tmp build folder. Fix: launcher v2 finds the maker by bundle id in /Applications, then
  ~/Applications (preferred name first, then any `Aere*.app`), and opens that path; `open -b` is only the fallback.
  Launchers from before v2 are rewritten when the apps load. Lesson: don't hand the choice of app to LaunchServices
  when several copies may share an id; resolve the installed copy yourself and keep the system's choice as a fallback.
- **#1924 The Capture card cut its new note in the middle.** "The page is too long for one picture,…screens of about 78
  were captured." hid how many screens were kept: the notice was one 18 pt line with `.byTruncatingMiddle`, sized for
  "Copied". Fix: the notice wraps (`maximumNumberOfLines = 0`), `preferredSize` measures it at the card's width and the
  card grows, buttons below it. Lesson: a label that can carry a sentence wraps; middle truncation is for paths and
  names, never for a sentence whose point is at the end. Test: `partAPageOverTheCapIsCutAndTheNoticeSaysSo` (Light and
  Dark: wrapped text fits its frame, inside the card, no overlap with the buttons).
- **#1925 The empty Archived Tabs card cut its sentence after two lines.** "Nothing archived yet. Today tabs you leave
  alone, and closed Sketchbooks and Notes, move here." needs three lines at the card's 320 pt width, but the label had
  `maximumNumberOfLines = 2` in a fixed 34 pt frame and `preferredSize` reserved a fixed 40 pt; the sentence grew when
  "Easels" was renamed "Sketchbooks" (fefbd34), the box didn't. Fix: no line cap; the card measures the wrapped sentence at
  its content width (`ArchiveDrawerCard.emptyTextHeight`) for both its size and the label's frame, so it holds at any
  width. Lesson: same as #1924, a fixed-height box for a sentence breaks the day the sentence is edited;
  measure it. Test: `SpacesSidebarE2ETests.testEmptyArchivedTabsCardShowsItsWholeSentence` (Light, Dark, 240 pt).

### Media controls: skip, scrub, tracks, system PiP, miniplayer grab zone (2026-12-13, #1900–#1903)

- **#1900 The page's Media Session track handlers can't be seen from Aere's isolated world.** WebKit's `MediaSession`
  has no getter for registered handlers, and `navigator.mediaSession.callActionHandler({ action: 'nexttrack' })`
  returns a promise that resolves whether or not a handler ran (probed on this WebKit from a named content world, with
  and without a page handler). So "offer next / previous only where the page has them" can't be exact without a
  page-world script, which needs the owner's approval. Fix: they show for a page that set Media Session metadata
  (`MediaState.offersTrackChange`), in the media card, the miniplayer and Now Playing alike. Lesson: before designing
  UI around page state, check the engine exposes it to the world you run in; a call that "succeeds" isn't a probe.
- **#1901 The media card's Picture in Picture button closed the miniplayer.** The miniplayer shows a video through
  WebKit's picture-in-picture presentation (routed into Aere's panel), so the page reports picture in picture while the
  miniplayer is up. The card read that flag as "in PiP" and swapped its PiP button for "Exit Picture in Picture", whose
  action ends every presentation of the tab: the miniplayer closed and nothing opened. With no miniplayer the button
  opened the miniplayer, never Apple's window. Fix: the card asks `MiniplayerController.ownsPictureInPicture` and keeps
  offering Picture in Picture over the miniplayer's own presentation; the button goes through
  `AutoPictureInPicture.enterSystemPictureInPicture`, which hands the video over (the panel closes as Minimize does,
  then `enterPiP()` once WebKit has put the video back inline, since a request during the old presentation's exit is
  dropped). Lesson: a state flag shared by two features ("the page is in picture in picture") needs an owner check
  wherever a button reads it.
- **#1902 The miniplayer's resize zones were 14 pt corner squares that also beat the controls.** The size was chosen
  to keep clear of the close button because the corners won hit testing over any control under them. Fix: edges resize
  too (12 pt bands), corners are 26 pt, and the rule is inverted: a shown button or the timeline under a zone keeps its
  click (`resizeHandle(at:)`). The card keeps the grab point's offset from the dragged corner, so a wide zone doesn't
  make the card jump to the pointer on the first drag event. Lesson: make a grab zone wide and let precise targets win,
  rather than make the zone small so it never overlaps them.
- **#1903 Now Playing republished a stale elapsed time.** The page reports `currentTime` only with state changes, and
  `NowPlayingController.publish()` runs for any media change in any tab, so a later publish sent the old position with
  rate 1 and Control Center jumped back. Fix: `MediaState.reportedAt` and `elapsed()` (current time moved on by the time
  since the report × the playback rate); `seeked`, `ratechange`, `waiting` and `playing` force a fresh report. Lesson: a
  time value that keeps moving must travel with the moment it was read.

### 1820. A package the app ships is not a package the app can import (2026-12-13, pinned-tab Peek)
- **Area:** Xcode / SwiftPM
- **Symptom:** The pinned-tab Peek needed the Public Suffix List. `swift-psl_PublicSuffixList.bundle` is already inside every shipped app and `swift-psl` is in `Package.resolved`, so it looked like a dependency, but the app target only links `ContentBlockerConverter` (SafariConverterLib), which uses it internally.
- **Root Cause:** A transitive package's module is built and its resources embedded, but the app target has no product dependency on it; an `import PublicSuffixList` would only compile by accident of the build order (implicit module), and could break with any change to SafariConverterLib.
- **Files / Symbols:** `Aere Browser.xcodeproj/project.xcproj` (`packages`: `https://github.com/ameshkov/swift-psl` up to next major from 1.1.0; `package-product-members`: `PublicSuffixList`), `Features/Peek/PinnedLinkPeek.swift` (`SiteIdentity`).
- **Fix / Mitigation:** Declared swift-psl as a direct package of the project, with a range that contains the version SafariConverterLib already resolves (no new download, `Package.resolved` unchanged), and linked its product to the app target.
- **Verification:** `tools/e2e.sh --slot 9 --build-only`; `PeekLittleArcE2ETests/testSiteIdentityUsesRegistrableDomains` (bbc.co.uk, github.io as a public suffix).

### 1821. Shortening the Today archive time must not archive everything at once (2026-12-13, decision)
- **Area:** Workspace
- **Symptom (avoided):** With the archive time read straight from a new setting, going from Never (or 1 week) to 12 hours would archive every Today tab older than 12 hours at the next sweep, within 5 minutes of the change.
- **Root Cause:** The sweep measures `now - lastActiveAt`; a tab's age is not "time since the rule applied to it".
- **Files / Symbols:** `Features/Workspace/TodayArchiveSetting.swift`, `Workspace.archiveSweep(now:)`, `Workspace.setArchiveClock(threshold:clockStart:)`, defaults `aere.tabs.archiveClockStart`.
- **Fix / Mitigation:** When the time gets shorter, the moment is stored; the sweep measures from `max(lastActiveAt, clockStart)`. Lengthening never moves it.
- **Verification:** `SpacesSidebarE2ETests/testArchiveTodayTabsAfterSettingDrivesTheSweepWithoutMassArchiving`.

### Download Pause / Resume / Try Again (2026-12-13, #1800–#1804)

- **#1800 `WKWebView.resumeDownload(fromResumeData:)` raises an Objective-C exception (`NSInvalidArgumentException`,
  "Invalid resume data") on data it can't read, and writes to the file the data names.** WebKit unarchives the data with
  `NSKeyedUnarchiver` and takes `NSURLSessionResumeInfoLocalPath` as the destination; it never asks the delegate for a
  destination again. So saved or kept resume data is read first (`DownloadCenter.resumeLocalPath`) and used only when it
  names the download's own file; anything else starts the address again. Found while building it: the first check read
  the archive with Foundation's `NSKeyedArchiveRootObjectKey` constant, whose value is `"root"`, while WebKit archives
  (and reads) under the literal string `"NSKeyedArchiveRootObjectKey"`; every check failed quietly and every Resume
  started again from 0 (the files were still whole, so only a Range-request assertion caught it). Lesson: an SDK call
  that raises can't be guarded with `try`; validate its input yourself before calling it, especially input that was on
  disk, and read a private format with the exact keys its writer uses, checked against a real sample.
- **#1801 A paused or failed download's bytes sit under the real file name.** WebKit writes a download straight to its
  destination and leaves the bytes there on `cancel(resumeData)` and on a failure with resume data, so a paused file looked
  complete in Finder (the same trap as #59's cut-off file). Fix: at Pause / failure the bytes move to a hidden
  `.<name>.<id>.partial` next to the destination and move back just before `resumeDownload` (whose path must match).
  Lesson: "stopped but keepable" needs its own place on disk, not just its own status in the list.
- **#1802 Pausing a download a second time made a file with a hole.** The resume data WebKit hands back when a download
  that was itself resumed is cancelled counts the first part twice: after pausing at 127,803 bytes, resuming and pausing
  again at 206,987 bytes on disk, the next resume asked for `bytes=334790-` (206,987 + 127,803) and appended it, so the
  "finished" file was 127,803 bytes short with no error anywhere. It happens with the file left in place too (checked),
  so it is WebKit's / CFNetwork's, not the hidden partial file's. Fix: resume data is used only from a download WebKit
  started itself; after that the rest is asked for by Aere with `Range: bytes=<bytes on disk>-` and `If-Range: <ETag or
  Last-Modified>` into a hidden `.rest.partial` file, added to the kept bytes when it ends (a 200 answer means the server
  ignores ranges or the file changed: the kept bytes go and the whole file is saved). The bytes on disk are also only
  moved once their size has stopped changing after the cancel returns. Lesson: check a resumed download byte for byte,
  through more than one pause; a size or "finished" check passes a file with a hole.
- **#1803 A Try Again on an expired link saved the error page as the file.** Resume / Try Again only checked for a 206;
  anything else counted as "the whole file again", so a 404 or 403 (an expired signed link, common for retries and after a
  relaunch) deleted the kept bytes and saved the error page under the real name as a finished download. Fix: a restart
  whose answer isn't 2xx writes nothing (`completionHandler(nil)`), keeps the bytes and fails with "The site didn’t send
  the file (error N)"; a 416 for kept bytes that are already the whole file just finishes. The new E2E test then showed
  the same through WebKit's own `resumeDownload(fromResumeData:)`, which never calls `decideDestination`, so Aere never
  sees the answer and WebKit "finished" with the 404 page. Resume data is now used only when the server gave no ETag or
  Last-Modified; otherwise Aere always asks for the rest itself. Lesson: a resumed request has three answers (206, 200,
  error), not two, and a path that hides the answer can't tell them apart.
- **#1804 Edges of joining the parts of a carried-on download (found in review).** (a) The finished parts were thrown
  away when anything sat at the real name; with "replace" in the save panel the replaced file is always put back there
  while paused, so pause → Resume over a range always failed. The joined file now takes the name the same way a restart
  does (`placeAssembled`): the replaced file is set aside again, another file gets a numbered name. (b) A Pause landing
  just as the rest finished deleted the joined bytes; an assembling download now ignores the late pause. (c) Pausing
  a Resume before the server answered deleted the kept bytes; nothing was written yet, so they now stay as they were.
  (d) Quitting within a moment of a pause, before the bytes were moved, left them under the real name; quitting now
  settles at once. (e) The paused list was briefly 0644 after each save; it is now written 0600 and renamed over.
  (f) Failed downloads' kept bytes stayed on disk when a private window closed or the row was removed mid-settle.
  Lesson: list every callback that can arrive between "stop" and "stopped", and say who owns the item in each.

### Project Spaces: a "Needs you" pill with nothing behind it (2026-12-13, #1960)

- **#1960 A new Project Space (with a Lead, no threads) showed a "Needs you" pill whose menu only said nothing needed
  you.** The count was right (0: an idle Lead or one with no threads isn't in the inbox); the view was the bug.
  `ProjectSectionView` always showed the inbox button and only changed its label and style with the count, so a zero
  state read as "something needs you" and led to an empty menu. Fix: the pill shows only while the count is above 0
  ("Needs you · N" in the red accent), fades in and out with `AereMotion` (`.sidebarRows`), and sits in the header row
  so nothing below moves; Mute was already in the Space's menu, so hiding the pill hides nothing else. Lesson: a
  status badge whose zero state still looks like a call to action is a false alarm; hide it at zero, and keep any
  setting it carried reachable from somewhere that's always there. Tests:
  `AgentPaneE2ETests+ProjectSpaces.swift` `testTheNeedsYouPillShowsOnlyWhileSomethingWaits`.

### Beta 26 review: imports, pinned-tab sign-in, agent-copy errors (2026-12-13, #1980–#1983)

- **#1980 An import silently dropped real bookmarks.** `Workspace.importKey` was `PinnedHome.normalized`, which drops
  the `#fragment` (right for a pinned tab's home, wrong for a bookmark), and `mergeImported` deduped against every row
  in the folder, including rows the same import had just made. So `mail/u/0/#inbox` and `#sent`, or an app's `#/a` and
  `#/b`, collided and the second vanished on a first import, uncounted. Fix: `importKey` keeps the fragment; a link is
  skipped only against rows that were in the folder before the import started, once per such row (a multiset), and
  each skip is counted. Lesson: a "same thing?" key borrowed from another feature carries that feature's idea of
  sameness; dedupe only against what existed before the operation, or two real inputs become one.
- **#1981 Imports merged folders by title.** Folders were reused with `folders[title.lowercased()]` and the top folder
  with `pinnedFolder(named:)`, so two sibling source folders named "Work" became one (then the second's links were
  "already there"), and a person's own "From Chrome" folder or a second bookmarks file's "Imported Bookmarks" was
  merged into. Fix: `importedFolderOrigins` (meta `imported_folder_origins`) records which source made each folder and
  where in that source (`work#0` / `work#1` path steps); only those are reused, and a new top folder takes a free name.
  Each bookmarks file is its own source (`file/<path>`). `mergeImportedSpaces` also no longer reuses one Space for two
  same-named entries. Lesson: reuse what you made by the id you recorded, never by a name anybody can also choose.
- **#1982 A sign-in from a pinned tab finished inside Peek.** The pinned-tab rule sends a plain cross-site click to
  Peek; a "Sign in with …" flow then redirected back to the pinned site inside the Peek, so the pinned tab stayed
  signed out. Fix: a Peek opened by that rule for a sign-in start (the link names the pinned site as where to come back, e.g.
  `redirect_uri`; `PeekSession.signInReturnSites`, so a Peek of an unrelated page whose own "Sign in with Google" goes
  to the pinned Gmail tab's site is never taken) remembers the pinned tab's sites; a main-frame
  GET back to one of them is cancelled before it is sent and loaded in the pinned tab
  (`TabHost.tab(_:takesMainFrameNavigationTo:method:)`), a POST answered with a page makes the pinned tab load its
  page again (a GET, not a reload) after the commit; the Peek closes and the tab is selected. Handing over at the policy decision, not after commit, keeps a
  one-time code from being sent twice. Lesson: when you divert where a navigation starts, follow it to where it ends.
- **#1983 A copy-remake failure blamed git and said "couldn't" twice.** Remake-only failures were thrown as
  `Failure.git(...)`, whose description is "Git couldn't make the copy: …", and the pane prefixed "Couldn't make this
  chat's own copy again: ", also carrying git's raw first line. Fix: `Failure.cannotRemakeHere` / `.remakeInProgress`
  and `AgentWorktrees.remakeFailureMessage` (one plain sentence per cause; git's words to the log only). Lesson: an
  error type's description is written for one context; a caller that adds its own lead-in must map causes, not concatenate.

### Beta 26 review: safety fixes on page cards, suggestions and launchers (2026-12-13, #1990–#1994)

- **#1990 A wrong HTTP sign-in password could be saved.** "Remember in Passwords" waited for "the next response for that
  origin" through the navigation-response callback, which only sees page and frame loads. When the challenge came from
  a page's `fetch` / XHR and the site answered the wrong password with 403 (not another 401, so no new challenge), the
  waiting save stayed and the site's next 200 page saved the wrong login. Fix: the waiting save (`HTTPLoginSave`) holds
  the challenged address; only the answer to that load (or its server redirect) below 400 saves it; any 400+ from the
  site, a new challenge, or 60 s drops it; and "Remember" is offered only when the challenged address is a page or frame
  load in flight (`recentLoadURLs`), never for a background request. Lesson: a deferred "save once it worked" must be
  confirmed by the answer to the same request, through a channel that can see that answer; otherwise any later success
  of the site confirms it. Tests: `PageSafetyE2ETests+BundleFixes.swift` `testWrongHTTPPasswordIsNeverSaved`.
- **#1991 "Visit anyway" was offered for HSTS sites, and an exception covered every port of the host.** RFC 6797 §12.1
  forbids clicking through a certificate error on a host that asked to always be visited securely, but WebKit doesn't
  let apps read its HSTS list, so the card couldn't tell. Fix: Aere keeps its own (`StrictTransportHosts`): headers of
  https page and frame responses, per profile, saved with the expiry (never for private windows), forgotten with the
  site's data; the fully preloaded TLDs (.app .dev .page …) count too. Such a host's card shows the problem with a line
  saying why and no button, `visitDespiteCertificate` refuses, and the trust callback won't answer an older exception.
  `CertificateExceptions` is keyed by host and port. Lesson: when the engine hides a security fact you need, record it
  yourself from what you can observe, and make every path that acts on it (button, method, challenge answer) check it,
  not only the UI. Tests: `testStrictTransportHostsGetNoVisitAnyway`.
- **#1992 Agent tasks typed in the Command Bar went to the search engine's suggestion address.** `SearchSuggestionPolicy`
  judged "@claude fix the auth bug in login" a plain phrase and sent it while typing. Fix: a verdict `agentTask` for any
  text starting with "@", whatever the Agents setting. Lesson: every new Command Bar mode that isn't a web search must
  be excluded in the policy that decides what leaves the Mac, not only in the rows it draws. Tests:
  `SearchSuggestionsE2ETests+AgentTasks.swift` `testAgentTasksAreNeverSentToTheSuggestionProvider`.
- **#1993 Release web-app launchers carried test switches.** The v2 launcher script honoured `AERE_LAUNCHER_DIRS`,
  `AERE_LAUNCHER_DRY_RUN` and `AERE_LAUNCHER_ASSUME_RUNNING` in every build. Fix: only Dev builds write them
  (`WebAppLauncherWriter.writesTestHooks`); a Release build rewrites, once, a launcher that still names one. Lesson:
  test hooks in a generated artefact ship with it; gate them on the build that writes it, and give old artefacts an
  upgrade path. Tests: `WebAppsE2ETests+Launcher.swift`.
- The content-blocking card's list note named servers and publishers ("uAssetsCDN, easylist.to, AdGuard, Peter Lowe");
  it now says "from the public lists' publishers" (plain-language rule; `ContentBlockingE2ETests`).
- **#1994 A woken tab whose restore was cancelled at its first decision turned the next form into a GET** (review of
  #78). #78 ends a restore when the restored page commits, fails or finishes, or when the next real load starts after
  the commit. A restore whose first main-frame decision isn't "allow" (⌘. right away, the agent gate, a Peek, a
  download, an extension-page refusal) never reaches any of those, so `isRestoreLoadPending` stayed true: the person's
  next main-frame POST was cancelled and loaded again as a GET (form data lost) and link cleaning / HTTPS-First ran with
  `restoring: true`. Fix: while a restore is on its way, `WebKitTab` wraps the main-frame decision handler
  (`restoreAwareDecisionHandler`): anything but `.allow` ends the restore, except the two cancels that carry it on
  themselves (the #518 skip to the committed page, a privacy rewrite of the address); the person's own link or form
  (`.linkActivated`, `.formSubmitted`) ends it at once and is never treated as the restore by `resendsForm`, the #518
  skip or the privacy decision; an address the person types, or their Back / Forward, ends it too
  (`endPendingRestoreForUsersNavigation`). Only before the restored page commits, so History still skips that page (#78). Lesson:
  a state that "ends when the load starts / commits / fails / finishes" also needs an end for the load that never
  starts; wrap the decision, not each cancel path. Tests: `ContentBlockingE2ETests+SiteLoadReliability.swift`
  `testACancelledRestoreNeverTurnsTheNextFormIntoAGet` (a POST with its body right after the cancelled restore, then a
  real click on a form's Send), with #78's two tests still passing.

## Decisions bundle: quit while asking, Private naming, intranet names (2026-12-13, #2000–#2009)

### 2000. ⌘Q during a "Leave this page?" was cancelled silently (2026-12-13, decision)
- **Area:** Pages / app lifecycle
- **Symptom:** With a tab's "Leave this page?" already on screen (from ⌘W, a window close or ⌘R), ⌘Q did nothing: the quit was cancelled at once and nobody was told why. Worse, after ⌘R the quit's own `_tryClose` request could time out after 3 s and let Aere quit with the question still showing.
- **Root Cause:** `LeavePageGate.ask` treated "this tab already has a close request" as Stay (`requestClose` returned false → `completion(false)`), and didn't know about a question that came from reload / navigation (no close request behind it), so it asked the page again through `_tryClose`, which the blocked page couldn't answer before the timeout.
- **Files / Symbols:** `Engine/WebKitTab+BeforeUnload.swift` (`TabCloseRequest.join`, `revealAll`, `WebKitTab.joinPendingLeaveQuestion`, `LeavePageGate.ask`), `WebKitTab.leaveAnswerWaiters`, `AereAppDelegate.quitAnswersForTests`.
- **Fix / Mitigation:** A quit (or window close) that reaches a tab already asking joins that question: the tab and its window come forward, and the person's answer answers both (Leave: the ⌘W still closes the tab and the quit asks the next page; Stay: both stop). A question that goes without an answer (tab closed, page crashed) lets the quit go on; a hung page still times out. Lesson: a second caller of a one-at-a-time question should wait for the answer, not read "busy" as "no".
- **Verification:** `PageSafetyE2ETests/testQuitWhileLeavePageQuestionIsShowing` (real ⌘Q through the menu bar, real clicks on Leave / Stay); `testLeavePagePrompt` unchanged.

### 2001. A visited intranet name only opened first if History answered before Return (2026-12-13, decision)
- **Area:** Command Bar
- **Symptom (avoided):** `jira.acme` is searched first (#70); a visited one becomes the first row only through History's top site, which arrives off the main thread a few milliseconds after the keystroke, so a quick Return searched instead, and a name whose Open row was chosen but never finished loading was never offered.
- **Root Cause:** "Opened before" was only knowable from the asynchronous History search.
- **Files / Symbols:** `Features/CommandBar/OpenedNameAddresses.swift`, `CommandBarSuggestion.suggestions(…, openedName:)`, `CommandBarController.openedNameProvider`, `BrowserWindowController.commit`, `Workspace.tabDidFinishNavigation` / `clearBrowsingData`, `PrivacyHousekeeping`.
- **Fix / Mitigation:** A small synchronous per-profile list of opened names (origins, in the app's defaults), consulted when the rows are built; never written or read in private windows; cleared with History, Forget This Site and a deleted profile. Lesson: when Return must act on "seen before", keep that fact where the first render can read it.
- **Verification:** `CommandBarCommandsE2ETests/testOpenedIntranetNameOpensFirstPerProfileAndIsForgotten`, `testIntranetNamesSearchFirstUntilOpenedThenOpenFirst`.

### 2002. Test builds pointed the person's agents at a copy of Aere that was then deleted (2026-12-14)
- **Area:** Agents (Connect)
- **Symptom:** Claude Code, Codex and Antigravity failed to start Aere's MCP server ("ENOENT … /private/tmp/aere-playtest-app/Aere Browser Dev.app/Contents/Helpers/aere"), and the `aere` skill wrappers ran helpers under `/private/tmp/aere-snap-perf-dd/…`. Every agent had lost Aere.
- **Root Cause:** "Connect agents automatically" is on by default, and every copy of Aere honoured it, including Dev builds run from `/tmp` and Xcode's build products for play-tests. Each such copy rewrote the person's real `~/.claude.json`, `~/.codex/config.toml`, `~/.gemini/config/mcp_config.json` and skill wrappers to run its own helper; the copy was deleted at clean-up, and nothing pointed the agents back.
- **Files / Symbols:** `Agents/Bridge/Connect/AgentConnectRepair.swift` (`AgentConnectPlacement`, `AgentConnectPolicy`, `AgentConnectRepair`), `AgentConnector.refusesTemporaryHelper`, `AgentConnectFlow.connectsAutomatically`, `AgentsConnectSection.connectFoundAgents` / `installMissingSkills`, `AgentsOnboardingStep.commit`, `ProjectSpaces.install`, `AgentBridgeFeature.start`, `ProjectSkill.install` / `migrateInstalled` (`mayWriteRealHome`).
- **Fix / Mitigation:** (1) A copy in a temporary place (`/tmp`, `/var/folders`, `DerivedData`, `Build/Products`, App Translocation, the Trash) never writes an agent's settings, not even on a press; only the Release app from a lasting place connects, adds skills or updates the projects skill by itself. Dev builds in `~/Applications` still connect on a press. (2) At launch with Agents on, the Release app repairs every `aere` entry and skill wrapper that runs an Aere helper (`…/X.app/Contents/Helpers/aere`) which is gone or temporary, through the normal preview + apply (new key). Entries running another installed copy, or a person's own command, are left alone. Lesson: anything a build writes outside its own folders must outlive the build, or not be written.
- **Verification:** `AgentBridgeUnitTests+ConnectRepair` (placement, policy per build, temporary copies refused on a press and automatically, stale detection, repair of Claude Code / Codex / Antigravity entries and wrappers keeping the rest of each file, idempotent second run, other copies and own commands left alone).

## Library drawer (2026-12-14)

### 2100. An overlay with its own exit must stay in the window until the exit ends (2026-12-14)
- **Area:** AppKit / Motion
- **Symptom (owner, mockup review):** "Exiting the library drawer has no exit animation, makes it feel choppy." The overlay path faded the card out with one `overlayOut` step. A choreography of several steps (rows sink, ink un-draws, drawer slides out, page turns back) has no single step to hang the removal on.
- **Root Cause:** `dismissOverlay` removed the view when its one run finished. Anything longer either vanished early or needed a timer per frame.
- **Files / Symbols:** `OverlayChoreography` (`BrowserShell/OverlayView.swift`), `BrowserRootView.blendIn` / `dismissOverlay` / `viewDidMoveToWindow`, `Features/Library/LibraryDrawerMotion.swift` (`LibraryDrawerRun`), `AereMotion.Choreography`.
- **Fix / Mitigation:** A card that adopts `OverlayChoreography` plays its own entrance and exit. On dismiss the overlay is marked outgoing at once (no clicks, hidden from queries, first responder resigned), kept in `outgoingOverlays`, and removed in `playExit`'s completion. All steps are `CABasicAnimation`s with start offsets. The model values are set to the end state first, so `finish()` or a window that goes away (`landMotion`) lands on the final picture. Each run registers with `AereMotion`, so `activeCount`, `finishAll()` and `advanceAll(toFraction: 1)` see it, and under `holdsClock` it waits for them.
- **Verification:** `LibraryE2ETests/testFooterButtonOpensTheDrawerSectionsSwitchAndEveryCloseAnimates`. For each of the four ways to close, the drawer is gone for queries at once, still in the window and moving, and gone once the exit ends; `AereMotion.activeCount == 0` afterwards.

### 2101. Tests that named rows by index or file name broke when a card became a section (2026-12-14)
- **Area:** E2E
- **Symptom:** About forty assertions across Easels, Spaces, Notes, Audits, Profiles and Downloads tests named the old cards' ids: `aere.archivedRow.0`, `aere.archivedRestoreButton.0`, and `aere.downloadRow.<file name>`. The drawer names rows by id (`aere.libraryRow.history.<uuid>`).
- **Fix / Mitigation:** Helpers in `Harness/LibraryDrawerTestSupport.swift` keep the tests' meaning: `archivedRow(i)` and `pressArchivedRestore(i)` (the i-th tab put away, newest first, as the old index was), and `downloadID(.row, "slow.bin")`. Lesson: ids made from an index or a display name tie the tests to one card's layout. A helper that turns "the i-th / the one named X" into the real id lets a feature move between cards without rewriting each test.
- **Verification:** the full E2E suite with 2 workers.

### 2102. The rail's icons drew under their labels, and the loop round the wrong section (2026-12-14)
- **Area:** AppKit / Core Animation
- **Symptom:** In the first drawer snapshots every rail icon sat on top of its label, and the red loop circled the section mirrored from the chosen one (History chosen → loop on Sketchbooks).
- **Root Cause:** `InkLayerView` flipped its root layer when `layer.contentsAreFlipped()` was false. For a flipped view's backing layer AppKit already gives sublayers y-down geometry, and `contentsAreFlipped()` still reports false there, so the paths were flipped twice. Converting layer rects to the window's layer did not reveal it either.
- **Files / Symbols:** `Features/Library/LibraryViews.swift` (`InkLayerView.placeRoot`).
- **Fix / Mitigation:** The root layer is never flipped; the paths are y-down like the flipped views they live in. Lesson: for shape layers in a flipped layer-backed view, check a real picture, not `contentsAreFlipped()`.
- **Verification:** `LibraryE2ETests/testTheDrawerInDark` (`assertRailInkIsUpright`) and the snapshots in `docs/screenshots/library-drawer/`.

### 2103. Review fixes to the drawer: restore into another Space, live download rows, the private window's dot (2026-12-14)
- **Area:** Library drawer
- **Symptom / Root Cause:**
  - Restore into another Space landed on that Space's old selection. An animated `switchToSpace` only starts the slide, so `selectTab` never ran, and the tab list slid out empty because it stayed hidden until the drawer's exit ended.
  - Every download progress tick rebuilt every row in every section, so a click, a drag or a hover on another row was lost.
  - The red dot stayed in a private window: Downloads was marked seen only on a refresh after the drawer was in its window.
  - History didn't list a tab put away while the drawer was open.
  - A section asked for explicitly (+ ▸ Downloads) could close the drawer.
  - A drawer reopened while the old one was still leaving could leave the tab list hidden.
- **Fix / Mitigation:**
  - Restore sets the Space's saved selection to the restored tab, then lands the drawer and starts the slide. It prefers a Space of the record's own profile, and keeps the row (reading the archive again) when nothing came back.
  - Download rows update in place for progress; the list is rebuilt only when the set of rows or a row's state changes, and only in Downloads.
  - Downloads are marked seen in `viewDidMoveToWindow`.
  - The live tabs are part of the drawer's signature.
  - An explicit section switches or stays.
  - A leaving drawer lands before a new one opens.
  - The drag item is built by `fileDraggingItem`.
  - Lesson: a test that starts a real `NSDraggingSession` in the test host waits for a mouse-up forever (it hung a run for 25 min), so test the dragging item instead.
- **Verification:** `LibraryE2ETests/testRestoreIntoAnotherSpaceSelectsItAndHistoryFollowsTabsPutAwayWhileOpen`, `testARunningDownloadIsNotClickableAndWearsItsProgress` (a finished row is clicked while another download runs; it stays the same view), `testPlusCardArchivedTabsOpensHistoryOnTabsPutAwayAndIncognitoListsDownloadsOnly` (the private window's dot clears).

### 2104. A coordinator did the whole job itself instead of starting threads (2026-12-14)
- **Area:** Agent projects (coordinator)
- **Symptom:** In a project set to "Starts threads", Antigravity's coordinator was asked to find game nights across many stores and did every search itself; no thread was started.
- **Root Cause:** Nothing Aere gave it said it was a coordinator or when to split work. The MCP server's `instructions` were the same browser text for every connection; `start_thread` said what it does, not when; the `aere-projects` skill told it to "start few threads", and its description ("work as the coordinator…") didn't match a search request, so Antigravity never loaded it. The only sign of the role was the tool list.
- **Files / Symbols:** `Agents/Bridge/MCP/AgentMCPServer.swift` (`instructions(for:)`), `Agents/Projects/ProjectMCPTools.swift` (`roleInstructions`, `coordinatorRole`, `threadRole`, `start_thread` / `propose_threads` descriptions), `Agents/Projects/ProjectSkill.swift`.
- **Fix / Mitigation:** A project chat's `initialize` adds one fixed paragraph for its role (coordinator: one thread per independent part, all in one turn, combine the reports; one short step yourself; propose_threads only when the person asks to decide first). The two tools say when to use them; the skill says "Split the work", drops "start few threads", and its description matches any request in a project chat (kept plain YAML: a ": " in an unquoted value makes strict parsers skip the skill; a unit test checks it). The role text also says the limit counts finished threads, so more parts are grouped and a finished thread gets the next part. Lesson: an agent only acts on a role it is told about in what it reads every time (server instructions, tool descriptions); a skill is loaded by matching the request, so a role skill needs a description that matches every request.
- **Verification:** `AgentPaneE2ETests/testTheCoordinatorStartsMessagesAndReadsThreads` (role in `initialize` for coordinator and thread, `start_thread`'s "Use it when"), `AgentBridgeE2ETests/testInitializeAndToolList` (no role outside a project), `AgentPaneUnitTests/testTheProjectSkillIsWrittenOnceAndHoldsNoKey`, and a play-test with a real Antigravity coordinator.

## Sign-in Slip (2026-12-14)

### 2200. An app's extra sign-in headers went on to the redirect target (2026-12-14)
- **Area:** WebKit / networking
- **Symptom:** `AppSignInE2ETests/testExtraHeadersOnTheFirstRequestOnly`: a header the app asked for on the first request (`additionalHeaderFields`) also reached the page the sign-in page redirected to. Apple's header says they "should _only_ apply to the initial page".
- **Root Cause:** A `URLRequest`'s own headers are copied to its server redirect by the network layer. The redirect's `WKNavigationAction.request` doesn't show them (`value(forHTTPHeaderField:)` is nil there), so checking the action's request for them found nothing.
- **Files / Symbols:** `Engine/WebKitTab.swift` (`firstLoadHeaderNames`, `decidePolicyFor`, `didReceiveServerRedirectForProvisionalNavigation`).
- **Fix / Mitigation:** The first main-frame redirect of a load made with extra headers is cancelled and loaded again as a plain GET without them (in the policy callback, or in the redirect callback when WebKit didn't ask). The watch must survive the first policy decision, which is the headed request itself (the first version cleared it there, so it never fired; caught in review); a commit or a failure ends it. Lesson: don't judge what a redirect sends by its navigation action's request, and remember a load's own request gets a policy decision too.
- **Verification:** `AppSignInE2ETests/testExtraHeadersOnTheFirstRequestOnly` (the fixture server's log of both requests, the redirect going to the other origin).

### 2201. The system's https sign-in callback also matches http, any port and any case (2026-12-14, finding)
- **Area:** AuthenticationServices
- **Symptom / Root Cause:** Measured on macOS 27.2: `ASWebAuthenticationSession.Callback.https(host: "example.com", path: "/cb").matchesURL` is true for `http://example.com/cb`, `https://EXAMPLE.com/CB`, `/cb/`, `:8443`, a query or a fragment, and false for `/cb2`, a subdomain or `example.com.evil.com`. A custom-scheme callback matches its scheme without case.
- **Files / Symbols:** `Features/AppSignIn/AppSignInRequest.swift` (`AppSignInCallback.system` asks the system's own matcher; Aere doesn't re-implement it).
- **Fix / Mitigation:** None needed: taking an http navigation to the callback away from the page (instead of loading it) is the safe side. The E2E tests use the real `Callback.https` against the http fixture server because of this.
- **Verification:** `AppSignInUnitTests/testHTTPSCallbackMatchesHostAndPath`.

### 2202. `View()` on an NSView subclass with `init(isPopup: Bool = false)` crashed (2026-12-14)
- **Area:** Swift / AppKit
- **Symptom:** Every first `AppSignInE2ETests` run crashed in `AppSignInRootView.init(frame:)` (`fatalError`).
- **Root Cause:** `AppSignInRootView()` doesn't pick the designated `init(isPopup:)` with its default argument: it resolves to `NSObject`'s inherited `init()`, which AppKit sends to `init(frame:)`.
- **Files / Symbols:** `Features/AppSignIn/AppSignInWindowController.swift` (`AppSignInRootView`).
- **Fix / Mitigation:** No default argument; both callers say `isPopup:`. Lesson: on an NSView subclass, a designated init with only defaulted parameters is shadowed by `init()`.
- **Verification:** `AppSignInE2ETests` (all six).

### 2203. The header filter let "\r\n" through (2026-12-14)
- **Area:** Swift strings
- **Symptom:** `AppSignInUnitTests/testExtraHeadersNeverOverwriteTheBrowsersOwn`: a header value `"a\r\nInjected: yes"` passed `AppSignInHeaders.allowed`.
- **Root Cause:** `value.contains("\r")` compares Characters, and `"\r\n"` is a single Character (one grapheme cluster), so neither `"\r"` nor `"\n"` is found in it.
- **Files / Symbols:** `Features/AppSignIn/AppSignInRequest.swift` (`AppSignInHeaders.allowed`).
- **Fix / Mitigation:** The value is checked scalar by scalar for control characters (tab allowed). Lesson: test for line breaks on `unicodeScalars`, never with `String.contains`.
- **Verification:** the same unit test.

### 2204. Esc closed the sign-in window (2026-12-14, review)
- **Area:** AppKit
- **Symptom:** Esc in a Sign-in Slip (to close a site's menu or an autofill list) would end the sign-in with "cancelled". After the review removed the slip's own Esc handling, `testCancelCloseSystemCancelAndSeveralAtOnce` still saw Esc close it.
- **Root Cause:** `NSPanel` itself answers `cancelOperation:` by closing the panel, so a page that doesn't handle Esc lets it reach the panel, which closes.
- **Files / Symbols:** `Features/AppSignIn/AppSignInWindowController.swift` (`AppSignInPanel.cancelOperation`).
- **Fix / Mitigation:** The panel's `cancelOperation` does nothing. Lesson: an `NSPanel` that must not close on Esc overrides `cancelOperation`.
- **Verification:** the "closing the window, ⌘W; Esc is the page's" part of that test.

### 2205. A sign-in that arrives during launch opened under the launch's windows (2026-12-14, play-test)
- **Area:** AppKit / launch
- **Symptom:** In the play-test, the Sign-in Slip opened under the restored browser window. Its page was blank in a window screenshot because WebKit doesn't paint a covered page. The E2E tests passed because they read the page, not the screen.
- **Root Cause:** `launch()` presented waiting slips right after the store opened, then restored windows, opened launch links or showed onboarding on top. Only a sign-in launch with no links (windows held) was safe.
- **Files / Symbols:** `Aere_BrowserApp.swift` (`launch()`), `Features/AppSignIn/AppSignInCenter.swift` (`workspaceDidOpen`).
- **Fix / Mitigation:** Waiting slips open in a `defer` at the end of the launch, on top of whatever it opened. Lesson: check new windows in the play-test with screenshots, not only through the DOM.
- **Verification:** play-test with `--app-sign-in-with-windows` (slip opens over the restored window).

### 2206. Removing a folder lost its tabs' back/forward lists (2026-12-15, random test)
- **Area:** Persistence
- **Symptom:** Remove Folder (keep what is in it), then a force quit: sleeping tabs that were inside came back without their back/forward list, on their pinned address.
- **Root Cause:** `ungroupFolder` deleted the folder's row before saving its contents in their new place. `sidebar_items.parent_id` cascades, so the rows inside went too, and the save that followed wrote them again without `interaction_state`.
- **Files / Symbols:** `Features/Workspace/Workspace.swift` (`ungroupFolder`).
- **Fix / Mitigation:** The contents are saved first, then the folder's row is deleted. Lesson: with `ON DELETE CASCADE`, move the children out before deleting the parent.
- **Verification:** `WorkspaceFoundBugsUnitTests.testRemovingAFolderKeepsItsTabsBackForwardList`.

### 2207. Undoing a Tidy could be lost at the next launch (2026-12-15, random test)
- **Area:** Persistence
- **Symptom:** Tidy Tabs removed a folder it emptied; Undo put it back on screen, but after a relaunch the folder and its tabs were wrong or missing.
- **Root Cause:** `undoTidy` saved rows in no particular order. A tab saved before its folder's row breaks the foreign key and the whole save is rolled back. The order came from a Dictionary, so it only happened sometimes.
- **Files / Symbols:** `Features/TidyTabs/WorkspaceTidy.swift` (`undoTidy`).
- **Fix / Mitigation:** Folders are saved first. Lesson: save parents before children whenever rows are made again.
- **Verification:** `WorkspaceFoundBugsUnitTests.testUndoingATidyBringsBackARemovedFolderForGood`.

### 2208. An archived Easel's drawing was deleted with its Space (2026-12-15, random test)
- **Area:** Persistence
- **Symptom:** Archive an Easel, delete the Space it came from: it stayed listed in the archive, but Restore did nothing. The same happened when its Space had moved to another profile and that profile was deleted.
- **Root Cause:** `easels.space_id` cascades from `spaces`, while the archive row belongs to the profile and stays.
- **Files / Symbols:** `Persistence/AereStore.swift` (`deleteSpace`, `deleteProfile`, `readEasels`), `EaselRecord.spaceID` (now optional).
- **Fix / Mitigation:** An archived Easel's `space_id` is set to NULL before its Space goes. Deleting its own profile deletes the drawing. Drawings already lost this way can't be brought back.
- **Verification:** `WorkspaceFoundBugsUnitTests.testAnArchivedSketchbookOutlivesItsSpace`, `testAnArchivedSketchbookOutlivesTheProfileItsSpaceMovedTo`, `testDeletingAProfileDeletesTheDrawingsThatOutlivedTheirSpace`.

### 2209. Undoing Delete Folder brought it back in the wrong profile (2026-12-15, random test)
- **Area:** Workspace model
- **Symptom:** Delete a folder, change its Space's profile, undo: the folder's tabs opened with the old profile's website data inside a Space of the new one.
- **Root Cause:** `restoreFolder` made the rows again with the profile they were deleted with.
- **Files / Symbols:** `Features/Workspace/Workspace.swift` (`restoreFolder`).
- **Fix / Mitigation:** Restored rows follow their Space's profile (`rebind`), and the old profile no longer has to exist.
- **Verification:** `WorkspaceFoundBugsUnitTests.testAFolderBroughtBackJoinsItsSpacesNewProfile`, `testAFolderComesBackAfterItsOldProfileIsDeleted`.

### 2210. A favorite split in one Space couldn't be split in another (2026-12-15, random test)
- **Area:** Split View
- **Symptom:** Splitting a tab with a favorite that was already in a Split View of another Space: the drop was accepted and nothing appeared, because the tab joined the other Space's split.
- **Root Cause:** `addToSplit` used the favorite's group whatever Space it was in.
- **Files / Symbols:** `Features/Workspace/Workspace.swift` (`addToSplit`).
- **Fix / Mitigation:** Only a group of this Space is joined; otherwise the favorite leaves the other one, as a tab that joins a split does.
- **Verification:** `WorkspaceFoundBugsUnitTests.testAFavoriteSplitInOneSpaceCanBeSplitInAnother`.

### 2211. A pinned tab lost its pinned address when its profile changed (2026-12-15, random test)
- **Area:** Workspace model
- **Symptom:** Follow a link in a pinned tab, then move it to a Space of another profile (or change its Space's profile): the page it was on became its pinned address.
- **Root Cause:** `rebind` wrote the page on screen over `item.url`, which is right for a Today tab but is the pinned address of a pinned one.
- **Files / Symbols:** `Features/Workspace/Workspace.swift` (`rebind`).
- **Fix / Mitigation:** A tab that stays in Pinned or Favorites keeps its address; the page is in its back/forward list. The random test missed this until it had a rule for it: it only finds what its checks name.
- **Verification:** `WorkspaceFoundBugsUnitTests.testAPinnedTabKeepsItsAddressInAnotherProfile`.

### 2212. Agent tests that failed in every full run and passed alone (2026-12-15)
- **Area:** E2E
- **Symptom:** `testChatKeyIsNotUsableForTheCommandLineAndABogusKeyAsksConsent` and `testQAAgentsSwitchedOffMidChatRevokesKeysAndEndsTheProgram` failed whenever the whole class ran. `testDeletingProfileRemovesItsAgentAccounts` failed now and then with no hook.
- **Root Cause:** State left by an earlier test. `projectMCP(_:)` makes an `AgentMCPServer` without a socket and nothing closed it; it and its probe hold each other, so it stayed in `AgentMCPServer.liveServers`. The lead-hooks test set `AgentProfileHooks.profileWasDeleted` to nil afterwards, though the app installs it once per launch.
- **Files / Symbols:** `AgentPaneE2ETests+ProjectCoordinator.swift` (`projectMCP`), `AgentsGroundworkE2ETests+LeadHooks.swift`, `AgentPaneE2ETests.tearDownWithError`.
- **Fix / Mitigation:** The connection is closed when its test ends; the hook gets its old value back. `AgentPaneE2ETests` now fails the test that leaves a connection open. Lesson: "passes alone, fails in the class" means an earlier test left something behind: look at the statics the failing check reads. Save and restore a hook, never set it to nil.
- **Verification:** the whole `AgentPaneE2ETests`, `AgentSettingsE2ETests` and `AgentsGroundworkE2ETests` classes in one run, with the three tests off the known-flaky list.

### 2213. Agents settings could say "install it, then press Check again" for an agent Aere can set up (2026-12-15)
- **Area:** Agents settings
- **Symptom:** For a moment after the page opened, an agent that isn't on this Mac had no Set it up button and the wrong line. `testConnectOnePressConnectsAndInstallsTheSkill` caught it now and then and was listed as flaky.
- **Root Cause:** `reload()` kept the connector's answer, then waited for the chat detection. A `refresh()` in between drew the rows with only the first.
- **Files / Symbols:** `Agents/Settings/AgentsConnectSection.swift` (`reload`, `readChatSetup(with:)`).
- **Fix / Mitigation:** Both answers are kept together, and only by the newest load. Lesson: a test that flips between two states may be showing a real flicker; look before listing it as flaky.
- **Verification:** `AgentSettingsE2ETests.testRowsWaitForBothDetections`.

### 2214. Listen to Page tests clicked the Reader button before it was there (2026-12-15)
- **Area:** E2E
- **Symptom:** "The click lands on aere.readerModeButton (hit GlyphView)", six times in two days in parallel runs, in `testReaderCardListenButtonMarksTheSentenceBeingRead` and `testQAReaderCardOnAnotherTabReopenAndPlayerFollowsTheCard`.
- **Root Cause:** The tests waited for `tab.state.isReaderAvailable`, then clicked. The sidebar shows the button a moment later, so the click met the "Not secure" glyph under it.
- **Files / Symbols:** `ListenToPageE2ETests.clickReader(in:)`.
- **Fix / Mitigation:** Wait for the button itself. Lesson: wait for what the next step uses, not for the state that will lead to it; the failure's saved view tree showed the button still hidden.
- **Verification:** `tools/e2e.sh --verify` on the two tests.

### 2215. After a crash or force quit, a web app came back on its first page (2026-12-15)
- **Area:** Session saving
- **Symptom:** Open a mail or chat site, go to another view in it, and force quit Aere: the tab comes back on the address it first loaded, without the views visited since in its back list.
- **Root Cause:** A tab's address and back/forward list were saved only when a load finished, or on a normal quit. A page that changes its own address (`history.pushState`, a #fragment) never finishes a load.
- **Files / Symbols:** `Engine/WebKitTab.swift` (`syncState`), `TabHost.tabDidMoveWithinPage`, `Features/Workspace/Workspace.swift`.
- **Fix / Mitigation:** Such a move saves the tab too, after 2 seconds, and up to 10 on a page that keeps moving. Back and Forward inside a page count as loading for a moment, so the move is reported when the loading ends. Every relaunch test missed this because ending a test session saves like a normal quit. Lesson: only killing the process tests what is saved without a quit.
- **Verification:** `ForceQuitE2ETests`, `WorkspaceFoundBugsUnitTests.testAMoveWithinAPageIsSavedWithoutAQuit`.

### 2216. Deleting the Space in front could leave an empty window (2026-12-15)
- **Area:** Spaces
- **Symptom:** Delete the Space you are in. Aere goes to another Space, but shows an empty window although that Space has tabs: either nothing was selected there yet, or its tab was asleep and stayed so.
- **Root Cause:** The window took the next Space's remembered selection and nothing else, without loading it. Clicking a Space falls back to its first Today tab and loads it; this path did neither.
- **Files / Symbols:** `BrowserShell/WindowTabs.swift` (`workspaceDidChange`, `firstSelection(in:)`).
- **Fix / Mitigation:** The same fallback as `switchToSpace`, saved as the Space's selection, and preferring a tab that isn't in a closed folder. Found by the random test once it drove real windows.
- **Verification:** `WindowTabsUnitTests.testDeletingTheSpaceInFrontShowsATabOfTheNextOne`, `testASpaceWithoutASelectionShowsATabThatIsInSight`.

### 2217. ⇧⌘T couldn't bring a deleted folder or a pinned note back after its Space changed profile (2026-12-15)
- **Area:** ⇧⌘T
- **Symptom:** Delete a folder (or close a pinned note or Sketchbook), give its Space another profile, press ⇧⌘T: nothing happens, or something older comes back.
- **Root Cause:** Each closed item is kept under the profile it was closed in, but these still have a place, and its profile had changed.
- **Files / Symbols:** `ClosedItemsStack.pop(profileID:currentProfile:)`, `WindowTabs.popClosed`.
- **Fix / Mitigation:** They are matched on the profile their place has now.
- **Verification:** `WindowTabsUnitTests.testADeletedFolderComesBackAfterItsSpaceMovedToAnotherProfile`, `testAPinnedNoteComesBackAfterItsSpaceMovedToAnotherProfile`.

### 2218. A window could show an empty page for the tab it has selected (2026-12-15)
- **Area:** Windows
- **Symptom:** The selected tab is blank until it is clicked again: after the same pinned tab is closed in another window, or after the Space in front gets another profile.
- **Root Cause:** Each took the tab's page away and nothing loaded it. Only selecting a tab did.
- **Files / Symbols:** `WindowTabs.workspaceDidChange`, `waitsToWake`.
- **Fix / Mitigation:** After any change, a window loads its selected tab if it isn't loaded, except while a launch opens links first. The random test's window first loaded every tab on screen itself, which hid this; a reviewer noticed. Lesson: a stand-in must not do more than the thing it stands in for.
- **Verification:** `WindowTabsUnitTests.testAPinnedTabClosedInOneWindowLoadsAgainInTheOther`, `testTheTabOnScreenLoadsAgainWhenItsSpaceChangesProfile`, `WorkspaceRandomUnitTests`.

### 2219. Undo after deleting a folder could bring back a tab that was archived since (2026-12-15)
- **Area:** Workspace
- **Symptom:** Delete a Today folder, bring it back with ⇧⌘T, archive its tabs, then press Undo in the notice: the tabs are in the sidebar and in the archive at once.
- **Root Cause:** Bringing a folder back looked in the archive only for what was archived with it, and Today tabs aren't.
- **Files / Symbols:** `Workspace.restoreFolder`.
- **Fix / Mitigation:** It looks for every tab; one that was archived since stays there, and a Today folder of which nothing is left to bring back doesn't come back empty. Found by the first trial of the nightly run (seed 20803001682).
- **Verification:** `WorkspaceFoundBugsUnitTests.testATabArchivedSinceStaysInTheArchiveWhenItsDeletedFolderComesBack`.

### 2220. A project never showed its header or its Threads panel (2026-12-16)
- **Area:** Agents, projects
- **Symptom:** A project is lit in the sidebar, but the window shows its coordinator as an ordinary agent chat: the pane's own header (history, expand, +, ×), no project header, no Threads or Context. After a relaunch or a switch of Space, a web page or the start page shows under the lit project instead.
- **Root Cause:** The page is drawn only while the pane `isDesk`, and `open(asDesk:)` left that off when the person had once pressed "Open as a tab" (`aere.agentPane.placement` = "tab"), which is remembered for good; `openAsDesk` didn't turn it on for a chat already in a tab either. Nothing opened the page at launch or after a switch of Space.
- **Files / Symbols:** `AgentPaneController.open`, `openAsDesk`, `leaveDesk`; `BrowserWindowController.showProjectPageSoon`, `showOpenProjectOnAgentsSide`, `agentsSideFollows`.
- **Fix / Mitigation:** The Agents side is always the desk; the remembered placement is for the Tabs side. Lesson: every test and play-test started from fresh settings, so none had the remembered placement: try a feature with the settings a long-time user has.
- **Verification:** `AgentPaneE2ETests+CoordinatorPage.swift`.

### 2221. The working ink trail showed every time it looped (2026-12-16)
- **Area:** Agents, agent pane, threads list, artifact cards
- **Symptom:** The working mark wrote its wavy line left to right, lifted the pen, wiped the line and jumped back to the start every 2.2 s, so the restart was plain to see (Sanskar: a working indicator should be a loop you can't tell is looping). The artifact making card did the same.
- **Root Cause:** A loop built from `strokeEnd` / `strokeStart` keyframes on an open path has to end somewhere and start again; no easing hides that.
- **Files / Symbols:** `InkFeedLayer` (new), `AgentPaneWorkingView`, `ArtifactTrailView`, `ProjectThreadsRowView.styleGlyph`.
- **Fix / Mitigation:** "Paper Feed": the pen stays at the right and only moves up and down; the line slides left through a fixed fade mask. The writing is periodic (8.8 s, eight strokes with a slight drift), so sliding one long path by exactly one period lands on the same frame. Lesson: for an endless indicator, make the motion periodic and translate it, rather than replaying a one-shot animation.
- **Verification:** `InkFeedLayerUnitTests`; mockup videos in the project's ink-trail-loop folder.

### 2222. Things could be made but not removed (2026-12-16)
- **Area:** Whole app, design process
- **Symptom:** Reading List pages had no screen, a visit couldn't be deleted in the Library, an agent couldn't be disconnected, passwords couldn't be edited, and notes were deleted at once with no Undo. An audit of about 60 kinds of item found a gap in most of them (`docs/design/managing-things-audit.md`).
- **Root Cause:** Each feature was reviewed and tested by itself, for what it does. Nothing listed what every item needs (find, open, rename, close, remove, undo), so nobody saw that a piece was missing, and each feature wrote its own menu, its own "press twice" and its own toast.
- **Files / Symbols:** `ManagedItems`, `ItemMenu`, `ItemMenuRule`, `ItemRowKeys` (`Design/`); `tools/check-managed-items.sh`.
- **Fix / Mitigation:** The rule is written down (`docs/design/managing-things.md`) and every item is in `ManagedItems` with its open gaps. `tools/unit.sh` fails on a table, sidebar row kind, Library section or list row that isn't there, and the list of open gaps can only shrink. The gaps themselves are fixed in the next parts. Lesson: when the same thing is missing in many features, write the list of what each needs and let a check compare it with the source.
- **Verification:** `ManagedItemsUnitTests`, `ManagedItemsE2ETests.testSidebarMenusFollowTheRule`, `tools/check-managed-items.sh --self-test`.

### 2223. ⌘W in a Paper Plane closed a tab of the window behind it (2026-12-16)
- **Area:** Paper Plane, ⌘W
- **Symptom:** With a Paper Plane in front, ⌘W did nothing to it and closed the selected tab of the main window.
- **Root Cause:** The panel can be key but never main, and handled only Copy URL itself. ⌘W went on to the menu's Close Tab, which acts on the current browser window. File ▸ Close Window beeped, as the panel's standard close button is hidden.
- **Files / Symbols:** `LittleArcPanel` (`handle`, `performClose`), `AereAppController.closeTabOrFrontWindow`.
- **Fix / Mitigation:** The panel answers Close Tab and Close Window itself, as a web app's window does; the File menu, used with the mouse, closes whichever of the two is in front. Lesson: a window that is key but not main needs its own ⌘W.
- **Verification:** `PeekLittleArcE2ETests.testCommandWClosesThePaperPlaneInFrontAndNoTab`.

### 2224. Highlight commands that did nothing in a Paper Plane (2026-12-16)
- **Area:** Highlights
- **Symptom:** Right-click a highlight in a Paper Plane or a web app's window: Edit Highlight… and Show Highlights… are there and do nothing.
- **Root Cause:** Both need a browser window to open their card in, and returned silently when there was none.
- **Files / Symbols:** `HighlightsController.decoratePageMenu`.
- **Fix / Mitigation:** They are only in the menu where they work. Lesson: a menu item that can't act isn't shown; a silent `guard … else { return }` in a menu action hides exactly this.
- **Verification:** `HighlightsE2ETests.testPageCardNoteEaselAndLibrary`.

### 2225. ⌫ again and again deleted the Space (2026-12-16)
- **Area:** Sidebar keyboard
- **Symptom:** ⌃⌘S, then ⌫ until the Space was empty: the next ⌫ deleted the Space itself, with its name, colour, blocking settings and link rules, and no Undo.
- **Root Cause:** When the marked row went, the mark moved to whatever was now at its place in one list of tiles, rows and Space dots, so after the last row it was on a dot. An empty Space was deleted without asking.
- **Files / Symbols:** `SidebarKeyboard.rowsDidChange`, `BrowserWindowController.confirmDeleteSpace`, `SpaceDeleteCard`.
- **Fix / Mitigation:** The mark never goes from a row to a dot by itself; with no row left there is no mark and ⌫ does nothing. Delete Space always asks. Lesson: a key pressed again and again must never reach a bigger thing than it started on, and what has no Undo asks.
- **Verification:** `SidebarKeyboardE2ETests.testBackspaceUntilEmptyKeepsTheSpace`.

### 2226. Esc left the keyboard in the sidebar with a Sketchbook in front (2026-12-16)
- **Area:** Sidebar keyboard, Sketchbooks
- **Symptom:** ⌃⌘S, then Esc (or ⌃⌘S, or a click on the Sketchbook's row): the keys still went to the sidebar, and a ⌫ meant for a card deleted the Sketchbook. The same in an empty Space.
- **Root Cause:** `focusSelectedContent` knew tabs and notes only and returned silently for everything else.
- **Files / Symbols:** `BrowserWindowController.focusSelectedContent`.
- **Fix / Mitigation:** A Sketchbook's canvas gets the keyboard; with nothing in front the sidebar gives it away. Lesson: "give the keyboard back" needs an answer for every kind of content, and for none.
- **Verification:** `SidebarKeyboardE2ETests.testLeavingTheSidebarForASketchbookOrNothing`.

### 2227. Delete Tab and Delete Folder dropped unsaved typing without asking (2026-12-16)
- **Area:** Sidebar, Leave this page?
- **Symptom:** ⌘W on a page with unsaved typing asks "Leave this page?"; Delete Tab on the same pinned tab, or Delete Folder around it, closed it at once. Undo brings the page back, not what was typed.
- **Root Cause:** Both closed the tab in the model, past `WebKitTab.requestClose`.
- **Files / Symbols:** `BrowserWindowController.deleteItem`, `LeavePageGate`.
- **Fix / Mitigation:** Every page in what is deleted is asked first; one Stay keeps everything. Lesson: a new way to close a tab goes through the same question as the old ones.
- **Verification:** `PageSafetyE2ETests.testLeavePagePrompt` ("delete: stay, then leave").

### 2228. A Delete that was asking went ahead when its page closed some other way (2026-12-16)
- **Area:** Sidebar, Leave this page?
- **Symptom:** Delete on a pinned tab asked "Leave this page?"; moving the tab to a Space of another profile while it asked deleted it in the middle of the move. (Found in review, never released.)
- **Root Cause:** A close request answered "may go" both for Leave and for a tab closed some other way. That is right for a quit, which only waits for pages to be gone, and wrong for a Delete.
- **Files / Symbols:** `LeaveAnswer`, `LeavePageGate.askToDelete`, `BrowserWindowController.askThenDelete`.
- **Fix / Mitigation:** The answer says which of the two it was, and Delete looks again at what it is about before it deletes. Lesson: "the question went away" is not a yes.
- **Verification:** `PageSafetyE2ETests.testLeavePagePrompt` ("changed while a delete asks", "folder: leave, then stay").

### 2229. Deleting a folder of slow pages never ended (2026-12-16)
- **Area:** Sidebar, Leave this page?
- **Symptom:** Delete Folder with two pages whose `beforeunload` handlers take about 60 ms, nobody having typed in them: nothing on screen, and the folder stayed. (Found in review, never released.)
- **Root Cause:** A page that asked again after its Leave is asked once more, and "asked again" counted every question WebKit put, also those Aere answers unseen. A handler that finishes just after its page was let go counted as one, so the two pages kept each other going.
- **Files / Symbols:** `WebKitTab.leaveQuestionsShown`, `BrowserWindowController.askThenDelete`.
- **Fix / Mitigation:** Only questions that came on screen count. Lesson: a loop that repeats "until nothing changed" must look at what the person can see or do, never at a counter the loop itself moves.
- **Verification:** `PageSafetyE2ETests.testLeavePagePrompt` ("folder: two slow pages nobody touched").

### 2241. Esc in a card's form closed the whole card (2026-12-16)
- **Area:** Cards with a list and a form (Passwords, Flight Paths, Profiles)
- **Symptom:** Editing a rule or a name, Esc closed the card and threw away what was typed, instead of leaving the form.
- **Root Cause:** `BrowserWindow.sendEvent` gives Esc to `handleEscape` before the field sees it, so a card's own `cancelOperation` never ran. Only the address editor had a special case there.
- **Files / Symbols:** `OverlayCardView.leaveForm`, `BrowserWindowController.handleEscape`.
- **Fix / Mitigation:** The window asks the open card to leave its form first; each card says whether it has one. Lesson: test keys through `window.sendEvent`, not by calling the field's command: the window may take them first.
- **Verification:** `SettingsTabsE2ETests.testFlightPathsAreEditedMovedAndDeletedWithUndo`, `testFilterListsLanguagesAndProfilesHaveTheKeys`, `PasswordsE2ETests.testPasswordsAreEditedAddedAndDeletedOnTheCard`.

### 2240. Forget This Site remembered the site (2026-12-16)
- **Area:** Site settings, privacy
- **Symptom:** After Forget This Site, the site could still use the camera, the microphone or the location without asking, kept its zoom, and stayed unblocked.
- **Root Cause:** Each kind of answer had its own clearing function, and forgetting called only those someone had remembered to add.
- **Files / Symbols:** `Workspace.forgetSite`, `WebsiteAnswers`.
- **Fix / Mitigation:** Forgetting goes through `WebsiteAnswers`, the same list of kinds Settings ▸ Websites shows. Lesson: what forgets and what shows read one list; then a kind that is missing from it is missing on screen too, where someone sees it.
- **Verification:** `WebsiteAnswersUnitTests`, `SettingsTabsE2ETests.testWebsitesPageListsChangesRemovesAndForgets`.

### 2242. An Undo the Keychain refused lost the password (2026-12-16)
- **Area:** Passwords
- **Symptom:** Delete a password, then Undo while the Keychain refuses (locked, say): Aere said a newer password was saved and kept nothing. (Found in review, never released.)
- **Root Cause:** Putting it back answered yes or no, and every no was taken for "one was saved meanwhile"; the only copy was let go either way.
- **Files / Symbols:** `LoginPutBackResult`, `PasswordManager.putBack`, `BrowserWindowController.offerUndo`.
- **Fix / Mitigation:** done, taken or failed; the copy is let go only on the first two, and after a failure Undo is offered again. Lesson: an Undo that holds the only copy needs to know why it failed before it drops it. Test it with a store that can refuse (`InMemoryPasswordStore.refusesWrites`).
- **Verification:** `PasswordsUnitTests.testAFailedUndoKeepsThePasswordForAnotherTry`.

### 2243. Taking the camera back left it running (2026-12-16)
- **Area:** Site settings
- **Symptom:** Remove, Block or Forget This Site changed what the site may do next time; a page already recording went on.
- **Root Cause:** The answer was only read when a page asks. WebKit also remembers for the open page that it was allowed, so it wouldn't even ask again.
- **Files / Symbols:** `TabEngine.withdraw`, `WebKitTab.withdraw`, `Workspace.setPermissionDecision`.
- **Fix / Mitigation:** `setCameraCaptureState(.none)` / `setMicrophoneCaptureState(.none)` in open pages of that site and profile ends the recording and makes the page ask again, without a reload. There is nothing like it for the location, so Aere says the page has to be reloaded. Lesson: taking a permission back is about now, not only about the next question.
- **Verification:** `WebsiteAnswersUnitTests.testARemovedOrBlockedCameraStopsInOpenPages` (what the engine is asked); WebKit's part was measured once with its mock camera.

### 2244. A removed answer came back from a reading of the database (2026-12-16)
- **Area:** Site settings, privacy
- **Symptom:** An answer (dark look, auto-play, …) removed right after Forget This Site on another site was there again until the next launch.
- **Root Cause:** `PrivacySiteSettings.reload` replaced everything in memory with what it had read, also what had changed while it was reading.
- **Files / Symbols:** `PrivacySiteSettings.reload`.
- **Fix / Mitigation:** It reads again when something changed meanwhile. Lesson: a reload that awaits must not overwrite newer answers.
- **Verification:** `WebsiteAnswersUnitTests.testAnAnswerRemovedWhileTheStoredOnesAreReadStaysRemoved`, `testASiteOnASharedDomainIsItsOwn`.

### 2245. Undo of a deleted backup needed the Trash to give it back (2026-12-16)
- **Area:** Backups
- **Symptom:** Delete a backup, then Undo: without Full Disk Access macOS may refuse to let Aere take it out of the Trash again; Aere only said "Already deleted". (Found in review, never released.)
- **Root Cause:** The folder was moved to the Trash at once and Undo moved it back, with the error dropped.
- **Files / Symbols:** `BackupCenter.takeOff`, `putBack`, `letGo`, `BackupsTakenOff`, `BackupFiles.rotate`.
- **Fix / Mitigation:** As with downloads: off the list at once, to the Trash when the Undo is over. Lesson: what waits for its Undo is still on disk, so whatever else deletes there (here the pruning after a new backup) has to know about it.
- **Verification:** `BackupDeletionUnitTests`, `BackupsE2ETests.testBackupsMoveToTheTrashWithUndo`, `testABackupThatCannotBeDeletedOnQuitIsToldAtTheNextStart`.

### 2246. Forget This Site left the agents' own permissions (2026-12-16)
- **Area:** Agents, privacy
- **Symptom:** After Forget This Site, an agent that doesn't use signed-in sessions could go on there without asking. (Found in review, never released.)
- **Root Cause:** Grants were matched by the forgotten profile, but such an agent works in the hidden Agent profile. The test had a second profile and asserted that its grants stay, without asking whose it is.
- **Files / Symbols:** `AgentOrigin.isForgotten`, `Workspace.forgetAgentGrants`, `AgentSafety.forgetSite`.
- **Fix / Mitigation:** The Agent profile's grants for the site go whichever profile forgets it. Lesson: what is stored per profile has a third case next to "this one" and "another one": the hidden Agent profile.
- **Verification:** `WebsiteAnswersUnitTests.testForgetThisSiteAlsoTakesWhatAgentsMayDoThere`.

### 2250. A closed feed item came back at the next refresh (2026-12-16)
- **Area:** Feed Folders
- **Symptom:** Delete a feed's row, or move it out of its folder and close it: half an hour later it is there again, unread.
- **Root Cause:** What the feed had already given was remembered in the rows' own records, which go with the row, so a closed item looked like a new one.
- **Files / Symbols:** `LiveFolderModel.followClosedRows`, `LiveFolderPolicy.maxDismissed`.
- **Fix / Mitigation:** A row the person closed is remembered per folder (a hash, the newest 200); one that went because the feed dropped it isn't. Undo, ⇧⌘T and Restore bring it back with its record. Lesson: when something outside fills a list again, "removed" has to be written down, not only done.
- **Verification:** `LiveFolderUndoUnitTests`, `LiveFoldersE2ETests+Smoke`.

### 2251. Undo of Delete Folder lost the feed (2026-12-16)
- **Area:** Feed Folders, Undo
- **Symptom:** Delete a Feed Folder, press Undo: a plain folder with only the person's own tabs comes back. The feed's rows, what was read and the subscription are gone.
- **Root Cause:** Undo kept the sidebar's rows. The feed's records hang on them in other tables and went with the delete (cascade).
- **Files / Symbols:** `LiveFolderBackup`, `DeletedItem.feeds`, `Workspace.restoreDeleted`.
- **Fix / Mitigation:** The deleted item carries its feeds and puts them back. Lesson: for each Undo, list every table that cascades from the row; a row that is back isn't the thing that is back.
- **Verification:** `LiveFolderUndoUnitTests.testUndoOfDeleteFolderBringsTheFeedBack`, `FolderDeleteE2ETests`.

### 2252. The Downloads list was empty after every quit (2026-12-16)
- **Area:** Downloads, Library
- **Symptom:** A file downloaded yesterday isn't in Library ▸ Downloads, though the section has an "Earlier" heading.
- **Root Cause:** Only paused downloads were saved; the rest lived in memory.
- **Files / Symbols:** `DownloadCenter.saveFinishedDownloads`, `restoreFinishedDownloads`, `forgetFinished`.
- **Fix / Mitigation:** The newest 200 finished ones are saved, without private windows, and go with Clear Browsing Data, Forget This Site and their profile. Lesson: what starts to be saved must join every "clear" and "forget" on the same day.
- **Verification:** `DownloadListUnitTests`, `LibraryE2ETests.testMoveToTrashClearAndTheListAfterAQuit`.

### 2253. Undo brought back history that had just been cleared (2026-12-16)
- **Area:** History, Downloads, Undo, privacy
- **Symptom:** Delete a page (or a site) from History, choose Clear History… ▸ All History or Forget This Site within 8 s, press Undo: the page is in History again. The same with a download removed from the list; and one that couldn't go to the Trash listed itself again. Found in review, before a release.
- **Root Cause:** The deleted rows waited inside the Undo's closure (or in `takenOff`), where clearing couldn't see them. Each half was right alone.
- **Files / Symbols:** `TakenPages`, `Workspace.forgetTakenPages`, `Workspace.deleteHistoryIndex`, `DownloadCenter.forgetTakenOff`.
- **Fix / Mitigation:** What waits for an Undo is kept where clearing reaches it, and is dropped before the store clears, also for an Undo that still waits for its rows. Lesson: clearing beats Undo (the rule and the list of every Undo are in `docs/design/managing-things.md`). For each Undo ask who else may delete the thing meanwhile.
- **Verification:** `LibraryUndoUnitTests.testUndoDoesNotBringBackWhatWasClearedMeanwhile`, `testAClearReachesAnUndoThatStillWaitsForItsPages`, `DownloadListUnitTests.testAFileOnItsWayToTheTrashStillGoesThereAfterAClear`.

### 2254. A launch without the database emptied the saved lists of downloads (2026-12-16)
- **Area:** Downloads, launch
- **Symptom:** The database can't be opened once (a newer version's file, no access). Aere says that nothing is saved this time, but at the next good launch the finished and paused downloads are gone too, with the bytes of the paused ones.
- **Root Cause:** "Its profile is gone" was decided by asking a workspace that had no profiles because they couldn't be read.
- **Files / Symbols:** `AereAppController.restorePausedDownloads`, `DownloadCenter.leaveSavedListsAlone`.
- **Fix / Mitigation:** Without a store the lists are neither read nor written in that session. Lesson: before cleaning up what looks orphaned, know that the list of owners was really read.
- **Verification:** `DownloadListUnitTests.testASessionWithoutItsDatabaseLeavesTheSavedListAlone`.

### 2255. A quit took a page with typing along when another card replaced its question (2026-12-16)
- **Area:** Leave this page?, quit, window close
- **Symptom:** ⌘Q (or closing the window) asks "Leave this page?", and an extension's "Open App?" or an iframe's permission question takes the card's place: the quit went on and what was typed was lost, unasked. (Found in review.)
- **Root Cause:** Every question that ended without a button counted as "the page is gone".
- **Files / Symbols:** `LeaveAnswer.gone`, `TabPrompt.wentWithItsPage`, `WebKitTab.cancelPendingPrompt(withItsPage:)`.
- **Fix / Mitigation:** Only a tab that closed or a page that crashed is gone; everything else without a Leave is Stay. Lesson: list the reasons that let something go, and let every other one keep it.
- **Verification:** `PageSafetyE2ETests.testAReplacedLeaveQuestionKeepsThePage`.

### 2256. Delete Folder asked about the same page twice (2026-12-16)
- **Area:** Sidebar, Leave this page?
- **Symptom:** A page that hung wakes up while a folder's Delete asks about the next one and asks "Leave this page?" late; the person says Leave, and Delete asks about it again. The same when the person quits meanwhile and the quit asks that page: Aere quit before Delete had its third answer, so the folder stayed.
- **Root Cause:** Delete asks again when a question came up since, without looking at its answer.
- **Files / Symbols:** `WebKitTab.lastLeave`, `AskedTab.isSettled` in `BrowserWindowController`.
- **Fix / Mitigation:** A Leave the person gave since counts, unless they typed in the page after it.
- **Verification:** `PageSafetyE2ETests.testDeleteAsksEachPageOnce`.

### 2257. A page added to the Reading List again lost its saved copy, or went (2026-12-16)
- **Area:** Reading List, Undo
- **Symptom:** Remove a page from the Reading List, add it again just as the 8 s Undo ends: it is listed without its saved copy, or not at all. (Found in review.)
- **Root Cause:** The add read the database first and called the removal off after that. The timer could end in between, and its delete looked to the add like a person's.
- **Files / Symbols:** `ReadingList.remove`, `ReadingList.add`, `removing`.
- **Fix / Mitigation:** The add calls the removal off before anything waits, also when an earlier add of the page is still running. Once the Undo is over, the deletion ends an add that still runs (`addsInFlight`), so the next one isn't taken for it. Lesson: what cancels a timer does it before the first `await`.
- **Verification:** `LibraryUndoUnitTests.testAPageAddedAgainOutlivesItsUndo` (both orders), `testAPageAddedAgainAfterItsUndoIsKeptWhileAnEarlierAddRuns`.

### 2258. A list that couldn't be read for a moment was treated as damaged (2026-12-16)
- **Area:** Downloads, saved lists
- **Symptom:** A launch that can't read `Paused Downloads.json` or `Finished Downloads.json` (permissions, too many open files) sets a healthy list aside for good, and the next clearing deletes the bytes kept for Resume. After a list cut off inside a text, some of those bytes stay on disk for ever. (Found in review.)
- **Root Cause:** One `guard` for reading and decoding. What a replaced copy named was added to the end of damaged text, behind its open quote.
- **Files / Symbols:** `DownloadCenter.readList`, `unreadLists`, `keptBytes(namedIn:)`, `damagedParts(of:)`.
- **Fix / Mitigation:** Only a list that was read and doesn't decode is damaged. Any other error leaves the file alone: what is new is saved beside it (`.next`) until it can be read. The kept bytes are noted in a small file of their own. Lesson: "can't read" and "read, and it is broken" are two answers; only the second may change the file.
- **Verification:** `DownloadListUnitTests.testAListThatCannotBeReadNowIsLeftAlone`, `testBytesAreFoundAfterACutInsideAText`.

### 2259. Reading List: an add lost its page to the tab it was opened in, or outlived its profile (2026-12-16)
- **Area:** Reading List
- **Symptom:** With "Remove Reading List items after reading" on, a page opened from the list and added again goes when its tab closes. A profile deleted while a page is added leaves a saved copy on disk. (Found in review.)
- **Root Cause:** The watch on the tab didn't know the page was added again, and deleting a profile didn't end its adds.
- **Files / Symbols:** `ReadingList.add`, `ReadingListWatch.keepsPage`, `profileWasDeleted`.
- **Fix / Mitigation:** The watch goes on (offline the tab still shows the saved copy) but no longer removes the page; the adds end.
- **Verification:** `LibraryUndoUnitTests.testAPageAddedAgainStaysWhenItsTabCloses`, `testADeletedProfileEndsItsAdds`.

### 2280. ⇧⌘T reopened pages after the history was cleared (2026-12-16)
- **Area:** History, closed items, Undo
- **Symptom:** After Clear Browsing Data, ⇧⌘T still brought back the tabs closed before it, with their back/forward lists, and so did the Undo of a deleted pinned tab or folder.
- **Root Cause:** The list of closed items is in each window, and clearing only knew the database and what other Undos keep. An entry didn't say when it was closed.
- **Files / Symbols:** `ClosedItemsStack.clear`, `ClosedItem.withoutPages`, `WindowTabs.clearClosedPages`, `Workspace.afterClearing`, `ClearedLog.history`.
- **Fix / Mitigation:** Every window's tabs register with the workspace, and clearing takes the pages of that profile and time out of each. A reopen or an Undo that is under way asks `ClearedLog` again after it waited. Lesson: what is kept in memory to bring pages back is browsing history too; "clear" has to reach every window, not only the one that shows the card.
- **Verification:** `ClearClosedPagesUnitTests`, `HistoryE2ETests.testClearingTheHistoryEmptiesWhatReopenClosedItemBringsBack`.

### 2281. A clear during Undo's database read still let a page back, and a Feed Folder kept what was read (2026-12-16)
- **Area:** History, closed items, Undo
- **Symptom:** Clear Browsing Data while an Undo or ⇧⌘T waited for the database: a deleted pinned tab or Favorite came back in Today, a tab put away came back, and a folder with a note in it didn't come back at all. A Feed Folder brought back for its note came with its rows, which were read and where each tab had gone. An Undo that the clear beat said "Already deleted" of a tab that was still in Tabs put away. (Found in review.)
- **Root Cause:** The second way back (into the Space in front, when its own is gone) and ⇧⌘T's restore from the archive didn't ask again after their own read; the restore refused a whole folder instead of keeping its notes. The test that was meant to show it cleared before anything waited.
- **Files / Symbols:** `Workspace.restoreDeleted`, `restoreArchived(unlessCleared:)`, `archivedTabWasTaken`, `WindowTabs.undoDelete`, `reopenClosed`, `clearedNote(on:isBack:)`, `LiveFolderBackup.withoutPages`, `ClosedItemsStack.clear`.
- **Fix / Mitigation:** Every restore asks again after each wait and gives back, unchanged, what it took out. A folder is trimmed to its notes and Sketchbooks then, a Feed Folder to its feed. The history is the one of the profile the item was closed in. Lesson: a test of a race has to put the other side inside the wait (a hook where the wait ends), or it tests the easy order.
- **Verification:** `ClearClosedPagesUnitTests.testAClearWhileUndoReadsTheDatabaseKeepsThePageAway`, `testAClearWhileReopenReadsTheDatabaseKeepsAnArchivedTabPutAway`, `testAMixedFolderCaughtByAClearComesBackWithItsNotes`, `testAFeedFolderWithANote`, `testThePageIsInTheHistoryOfTheProfileItWasClosedIn`.

### 2282. A right-click on a card opened the menu of the page behind it (2026-12-16)
- **Area:** Cards over the window (`OverlayView`), right-click
- **Symptom:** Right-click a card over the window (the Content Blocking card: a built-in filter list, an empty part of the card) or the scrim around it: the page's own menu opened (Reload, Add Page to Sketchbook…). Beside an anchored card or the Library drawer, the menu of the sidebar row or page behind opened. (Found by hand.)
- **Root Cause:** The card kept `mouseDown` only. AppKit gives a right-click that the view under the pointer has no menu for to the next view under the pointer that isn't inside it; the overlay is a sibling of the page, so that was the page. A ⌃-click comes as `mouseDown`, which the card and the overlay already keep.
- **Files / Symbols:** `OverlayCardView.rightMouseDown`, `OverlayView.rightMouseDown`.
- **Fix / Mitigation:** The overlay keeps right-clicks and ⌃-clicks: on the card or beside it one does nothing (owner: it doesn't close the card, so a stray two-finger tap keeps what is half typed; a left click beside it still closes it). The card keeps them too, for a card shown without the overlay; with the overlay under it that override can't be told apart by a test. Rows and fields with a menu of their own show it first. Lesson: a view laid over another one stops every kind of press it doesn't want passed on, not only the left one.
- **Verification:** `OverlayRightClickUnitTests` (fails without the overlay's override; a row's own menu opens through the real path), `ContentBlockingE2ETests.testRightAndControlClicksOnTheCardNeverOpenThePagesMenu` (real window, a row's menu and WebKit's menu).

### 2283. Esc did nothing in the Edit form of a search keyword (2026-12-16)
- **Area:** Settings ▸ Search Keywords
- **Symptom:** Return on a row opens its Edit form; Esc there did nothing, so only the Cancel button left it. (Found by hand.)
- **Root Cause:** The Settings window has no card around the form to take Esc (cards do it in `OverlayCardView`), and the fields had no delegate. Search Keywords is the only Settings page with a form that edits a row in place.
- **Files / Symbols:** `SiteSearchEditorView.control(_:textView:doCommandBy:)`.
- **Fix / Mitigation:** Esc in the form while a keyword is being edited is Cancel. Adding a new one, Esc leaves the typed text alone. Lesson: every form that Return opens is left with Esc too, also outside a card.
- **Verification:** `SiteSearchEditorEscapeUnitTests.testEscInTheEditFormCancels`.

### 2284. An error stayed on the card after its form was left (2026-12-16)
- **Area:** Profiles card (Settings ▸ General ▸ Profiles…), Passwords card
- **Symptom:** Rename a profile to a name in use and press Return: "“Personal” is already taken." Esc ends the rename, but the error stays, also over the delete question of a row. In Passwords, what the editor said (a save that was refused) stayed after Esc, though Cancel cleared it. (Found by hand; Passwords in the check of the other cards.)
- **Root Cause:** The error was cleared only by the next answer of the form; Esc left the form by another way than Cancel.
- **Files / Symbols:** `ProfilesManagerCard.endRename`, `beginRename`, `askDelete`; `PasswordsCard.leaveForm`.
- **Fix / Mitigation:** Leaving the form (Esc, Cancel), starting another rename and asking to delete clear it; Esc in Passwords is Cancel. Flight Paths, Addresses and Search Keywords already cleared theirs. Lesson: Esc and Cancel are one way out, written once.
- **Verification:** `FormErrorsUnitTests` (each part fails without its line).

### 2285. ⇧⌘T took a tab closed after a clear for a cleared one (2026-12-16)
- **Area:** History, closed items
- **Symptom:** ⇧⌘T waits for the database, the history is cleared, and then a tab is closed or a folder deleted. The first entry was cleared, so ⇧⌘T goes on to the next one, and that counted as cleared too: the tab left the list for good, and a Today folder came back without its tabs, which were then lost; its Undo had nothing left to bring back. (Found in review.)
- **Root Cause:** Every entry ⇧⌘T went on to was asked with the mark of the key press. `ClearedLog` only says what was cleared after a mark, not whether that was before or after the page closed.
- **Files / Symbols:** `WindowTabs.reopenClosed`.
- **Fix / Mitigation:** Each entry is asked with the mark of when it left the list. Lesson: a mark is a moment; a thing that joins later needs its own.
- **Verification:** `ClearClosedPagesUnitTests.testWhatIsClosedAfterAClearThatAReopenWaitedThroughIsKept` (fails with the press's mark).

### 2290. A test of Pause and Resume read the kept bytes before the rest was added (2026-12-16)
- **Area:** Downloads, E2E tests
- **Symptom:** `BrowserShellE2ETests.testPauseAndResumeCarryOnFromTheBytesSoFar` fails: the second Resume asks for more bytes than the test saw on disk.
- **Root Cause:** The test waits until one hidden file is left. `isPartialFileName` was made exact and no longer counted the rest of a resumed download (`.rest.partial`), so the test read the size while that rest was still being added. Aere asked for the right range.
- **Files / Symbols:** `BrowserShellE2ETests.hiddenPartials(in:)`, `DownloadCenter.isPartialFileName(_:orRest:)`.
- **Fix / Mitigation:** The test counts both kinds again. Lesson: when a check gets stricter, look at every caller, the tests' too.
- **Verification:** `BrowserShellE2ETests` on slot 67.

### 2300. A deleted thread's reports stayed and opened nothing (2026-12-16)
- **Area:** Projects, coordinator's chat
- **Symptom:** Delete a thread: the coordinator's chat still shows its report cards, and a click on one does nothing.
- **Root Cause:** Deleting a thread removed its chat only; reports, notes and cards are kept beside it, by its key.
- **Files / Symbols:** `ProjectDeletion`, `ProjectInbox`.
- **Fix / Mitigation:** They go with the thread and come back with Undo. Lesson: for each delete, search for the item's id in everything that is saved, not only in its own list.
- **Verification:** `AgentPaneE2ETests.testADeletedThreadsCardsAndReportsGoAndComeBack` (reports and cards), `AgentChatRemovalUnitTests.testADeletedThreadsCardsLeaveTheCoordinatorsChatAndComeBackInPlace` (cards), `AgentChatSetAsideUnitTests.testNotesAboutAThreadBeingDeletedAreHeld` (notes).

### 2301. "Everything in it is committed" was said of copies where it wasn't true (2026-12-16)
- **Area:** Agents, saved copies
- **Symptom:** The question before removing a saved copy could call it safe while it held ignored files, commits on no branch or a folder of new files counted as one.
- **Root Cause:** One `git status` was read as proof. It says nothing about the rest, and a failed git looked like an empty answer.
- **Files / Symbols:** `AgentCopyContents`, `AgentSavedCopies`.
- **Fix / Mitigation:** Every check has to say yes before Aere says safe; one that fails gives "Aere can't tell". Git is asked again after the answer. Lesson: before a delete, "nothing is lost" is a claim to prove; not knowing is its own answer.
- **Verification:** `AgentSavedCopiesUnitTests` (real temporary git repositories).

### 2302. A message could still go from a chat that was deleted (2026-12-16)
- **Area:** Agents, deleting a chat
- **Symptom:** Delete a chat while its agent starts, or with a message waiting: the message went during the Undo. The chat then had a session Aere didn't know, so it came back in Recent.
- **Root Cause:** The chat was only taken out of its window; it ran on, and "ready" sends what waits. The session id was read once, before there was one.
- **Files / Symbols:** `AgentPaneChat.setAside` / `takeBack`, `AgentChatRemoval.Pending.sessionIDs`.
- **Fix / Mitigation:** A set-aside chat sends and saves nothing, also after Undo, which says what wasn't sent. Ids are read from the chat when they are needed. Lesson: something kept alive for an Undo goes on by itself; list what it can still do (send, save, start, report) and hold each.
- **Verification:** `AgentChatSetAsideUnitTests`, `AgentPaneE2ETests.testAChatDeletedWhileItStartsSendsNothingAndIsForgotten`.

### 2303. Deleting a chat stopped a running command without a question (2026-12-16)
- **Area:** Agents, projects
- **Symptom:** A dev server or long build an agent left running ended with its chat, thread or coordinator, and nothing had asked.
- **Root Cause:** "At work" used the hold that delays a thread's report. Only threads have one, for 15 minutes.
- **Files / Symbols:** `AgentPaneChat.isAtWork`, `worksInBackground`.
- **Fix / Mitigation:** It counts what the agent itself says it runs. Lesson: a state made for one purpose (when to report) isn't an answer to another question (is something running).
- **Verification:** `AgentChatSetAsideUnitTests.testWhatRunsInTheBackgroundCountsAsWork`.

### 2304. Switching Agents off started an agent (2026-12-16)
- **Area:** Agents, deleting a chat
- **Symptom:** Delete a chat, then switch Agents off within the 8 s: the delete became final and started the agent's program to delete its copy.
- **Root Cause:** The end of the Undo asked the agent without looking at the switch; only the retry at launch did.
- **Files / Symbols:** `AgentChatRemoval.forget`, `ask`, `AgentDeleteQueue`.
- **Fix / Mitigation:** With Agents off the request waits in the queue and goes when they are on again. Lesson: work that runs later checks the switch when it runs, not when it was asked for.
- **Verification:** `AgentChatRemovalUnitTests.testWithAgentsOffTheDeleteWaitsUntilTheyAreOn`.

### 2305. Disconnect could lose a write of the agent's own, or be undone by Aere itself (2026-12-16)
- **Area:** Agents, Disconnect
- **Symptom:** An agent that saved its settings during the edit lost that write. The repair at launch or a new chat put Aere's entry or skills back.
- **Root Cause:** The file was compared when it was read, not right before the rename; and the disconnect was noted after the work, where only connecting automatically looked.
- **Files / Symbols:** `AgentConnectFiles.write(expecting:)`, `AgentConnectFlow.disconnect`, `addChatSkills`.
- **Fix / Mitigation:** Compared again right before the rename; noted first, and read by everything that connects or adds skills. Lesson: after "remove", search for every place that adds the thing by itself.
- **Verification:** `AgentDisconnectUnitTests`.

### 2306. A deleted chat came back under Earlier chats (2026-12-16)
- **Area:** Agent pane, History
- **Symptom:** Delete an Antigravity chat: it leaves the sidebar, but Earlier chats still lists it, and it opens again from there.
- **Root Cause:** Earlier chats is the agent's own list. An agent that can't delete its sessions goes on sending it.
- **Files / Symbols:** `AgentDeletedChats`, `AgentChatRemoval.isGone`.
- **Fix / Mitigation:** The ids of deleted chats are kept per agent (the newest 1,000) and left out of every list and ⇧⌘T, also after a relaunch; Undo drops them. Lesson: as with feeds (#2250), what someone else lists again has to be written down as removed.
- **Verification:** `AgentChatRemovalUnitTests`.

### 2307. ⌘W in a thread closed the whole project (2026-12-16)
- **Area:** Projects, shortcuts
- **Symptom:** Open a thread or an artifact in a project and press ⌘W: the project closes.
- **Root Cause:** Close Tab knew only the project's page, not what was open inside it.
- **Files / Symbols:** `BrowserWindowController.perform(.closeTab)`.
- **Fix / Mitigation:** The artifact closes first, then the thread, then the project. Lesson: ⌘W closes what is in front, never its parent; a page that shows something inside itself has to say what is in front.
- **Verification:** `AgentPaneE2ETests.testCommandWClosesTheArtifactThenTheThreadThenTheProject`.

### 2308. A copy with a committed project inside it was called safe (2026-12-16)
- **Area:** Agents, saved copies
- **Symptom:** An agent runs `git init lib`, commits in it, then commits everything in its copy. Saved copies says "Everything in it is committed".
- **Root Cause:** git records a project inside a project as a pointer (mode 160000) to one of its commits. The copy is then clean, and has no `modules` folder either.
- **Files / Symbols:** `AgentCopyContents.check`.
- **Fix / Mitigation:** Every entry of the index is looked at; a pointer means the copy is never called safe. (Later the same day: an empty folder at the pointer is a submodule nobody fetched, and holds nothing; before that no copy of such a project could be deleted. Lines of `git status` that start with `#`, such as `# stash 2`, are no files.) Lesson: "git status is clean" says the pointer is committed, not what it points at.
- **Verification:** `AgentSavedCopiesUnitTests.testAProjectOfItsOwnAndAFolderWithoutGitAreNeverCalledCommitted`.

### 2309. A chat came back with Undo, but its folder was gone (2026-12-16)
- **Area:** Agents, chats that share a copy
- **Symptom:** Two chats share a copy after Switch agent. Delete one and close the other within 8 seconds: the copy goes, and Undo brings back a chat without its folder.
- **Root Cause:** Three places asked who uses a copy, and each looked only at chats in windows. A deleted chat is in none while its Undo shows.
- **Files / Symbols:** `AgentFolderUse.need(of:)`, `AgentCopyEnd`, `ProjectDeletion.isUsed`.
- **Fix / Mitigation:** One check for all of them, asked again after git or the person answered. (Later the same day: it compared whole paths, so a closed thread's workbench wasn't in use through its copies; `AgentFolderUse.covers` is the one comparison.) Lesson: once something can be in between (deleted, not gone), every "does anyone use this" has to know that state, so there must be one.
- **Verification:** `AgentCopyEndUnitTests`; `AgentPaneE2ETests.testACopySharedWithADeletedChatStaysForItsUndo`.

### 2310. Commits on no branch went with the copy when its chat ended (2026-12-16)
- **Area:** Agents, own copies
- **Symptom:** An agent checks out a commit by its id and commits there. When the chat ends the copy goes, and the notice says the commits are kept on the chat's branch.
- **Root Cause:** The launch sweep refused such a copy, the end of a chat didn't. "Has commits" was counted from HEAD, and the branch was named without looking whether it had them.
- **Files / Symbols:** `AgentWorktrees.branch(of:)`, `CopyState.isOffBranch`, `CopyState.branches`, `AgentCopyEnd.notice`.
- **Fix / Mitigation:** Both use the same guard, and only branches that have the commits are named. (Later the same day: a branch the agent only switched to may have had them before, so the notice doesn't call them the chat's.) Lesson: when two paths remove the same thing, the careful one's check belongs in what they share.
- **Verification:** `AgentCopyEndUnitTests.testCommitsOnNoBranchKeepTheCopy`, `testTheBranchWithTheCommitsIsNamed`.

### 2311. Work that wasn't in the sheet was deleted with its project (2026-12-16)
- **Area:** Projects, delete
- **Symptom:** With "Keep these copies" off, a copy that changed after the sheet was shown was removed for good.
- **Root Cause:** It was compared by the number of uncommitted files, and git lists a new folder as one. Other contents, another file in that folder or a new commit gave the same number.
- **Files / Symbols:** `ProjectDeletion.settle`, `AgentCopyContents.mark`.
- **Fix / Mitigation:** Every file is listed and compared with its size and time of change, together with HEAD, the branch and the index; a copy that differs is kept and a notice says where. (Later the same day: several copies stayed without a word, or with a wrong reason; each now has its own, `ProjectDeletion.KeptCopy`.) Lesson: a count is for people to read, never proof that nothing changed.
- **Verification:** `AgentCopyEndUnitTests.testACopyThatChangedSinceTheSheetIsKept`, `testACopyThatStaysUnsaidIsSaid`.

### 2312. Switching Agents off counted as the agent's last try (2026-12-16)
- **Area:** Agents, the agent's own delete
- **Symptom:** Agents switched off while an agent was asked to delete its copy: the request was dropped, and the copy stayed for good.
- **Root Cause:** The switch was read once, before the agent started, and what failed because of it looked like the agent couldn't start. For a profile that is gone that was the one last try.
- **Files / Symbols:** `AgentChatRemoval.deleteFromAgent`, `Outcome.waiting`.
- **Fix / Mitigation:** The switch is read again after every step that takes time, and has an outcome of its own that never drops a request. (Later the same day: switched on again before the round had ended, what was left waited for the next launch; now it goes right after the round.) Lesson: what Aere stopped itself isn't an answer; keep it apart from a failure.
- **Verification:** `AgentChatRemovalUnitTests.testSwitchedOffAtAnyStepTheRestStaysOwed`, `testWhatIsOwedWhileARoundRunsGoesRightAfterIt`.

### 2313. A quit in the middle of a delete left a copy that looked like work (2026-12-16)
- **Area:** Agents, deleting a project or thread
- **Symptom:** Aere quit while a removed copy's files were still going. At the next launch Saved copies listed the half-deleted copy as one with changes.
- **Root Cause:** The files were deleted in place, one by one, in the background. A half-finished delete looks the same as a copy with changes.
- **Files / Symbols:** `ProjectDeletion.remove`, `AgentWorktrees.setAside`, `finishRemovals`, `sweepLeftoverCopies`.
- **Fix / Mitigation:** The copy first moves to `copies/.removing` in one step (a rename), then its files go. No list shows that folder, and the next launch's sweep finishes what is in it. Only what the person chose to delete is ever put there. Lesson: a delete that can be cut short has to leave nothing that looks like something else.
- **Verification:** `AgentPaneUnitTests.testARemovalCutShortByAQuitIsFinishedAtTheNextLaunch`.

### 2314. "Its own copy" was asked about a workbench that had no copy (2026-12-16)
- **Area:** Agents, ending a chat in a workbench
- **Symptom:** A workbench of links only (plain folders) with a file the agent left there was asked about as "its own copy of 2 folders… delete it with everything in it". That reads as if the linked folders would go. The notice then said "the thread's copies are gone". Claude Code's own `.claude/settings.local.json` there was enough to trigger the question every time.
- **Root Cause:** The question, its buttons and the notices were written for copies. Every file at the workbench counted as the person's.
- **Files / Symbols:** `AgentCopyEnd.question`, `questionWords`, `notice`, `AgentWorkbench.looseFiles`, `isAgentsOwn`.
- **Fix / Mitigation:** Without copies, the question names the files left and says the linked folders stay, and so do its title and buttons. An agent's settings folder that holds only settings files is the agent's: nobody is asked about it, and it goes with the workbench. Anything else in it is asked about. Lesson: name what would go, in the words of what is there.
- **Verification:** `AgentCopyEndUnitTests.testAFileLeftBesideLinksOnlyIsAskedAboutAsAFile`, `testTheQuestionsTitleAndButtonsFitWhatWouldGo`, `testAnAgentsOwnSettingsAtTheWorkbenchAreNotAskedAbout`, `testALeftFolderNoticeSpeaksOfNoCopy`.

### 2315. A signed-out Codex was started at every launch to delete, and never could (2026-12-16)
- **Area:** Agents, the agent's own delete
- **Symptom:** A chat deleted while Codex was signed out: the toast said Codex "couldn't start… Aere tries again next time it opens". Then every launch and every switch to Agents on started `codex app-server` again, and it failed again.
- **Root Cause:** Aere's Codex client stops every start at `account/read` when no one is signed in. But Codex itself lists and deletes its threads signed out (checked against Codex 0.177.3). A failed start stayed owed with no limit.
- **Files / Symbols:** `AgentChatClient.startForSessions`, `CodexAppServerClient.start(needsAccount:)`, `AgentPaneDeferredClient`, `AgentChatRemoval.deleteFromAgent`, `ask`, `line(for:told:)`, `AgentDeleteQueue.tried`.
- **Fix / Mitigation:** A start made only to delete skips the account check, and a chat's start keeps it. An agent that can't start is asked at 3 launches in all, then the request is dropped and that is said once. The toast says only what is true. Lesson: check what the real program refuses before Aere refuses for it, and give every retry an end.
- **Verification:** `AgentPaneUnitTests.testASignedOutCodexStillDeletesItsThreads`, `AgentChatRemovalUnitTests.testASignedOutAgentIsStartedOnlyToDelete`, `testAnAgentThatNeverStartsIsGivenUpAfterThreeTries`; `AgentPaneUnitTests.testAnEmptyPageEndsTheList` (OpenCode's cursor on every page).

### 2316. The "/" menu showed 30 commands and no keys worked in it (2026-12-17)
- **Area:** Agents, the agent pane's "/" menu
- **Symptom:** An agent with more than 30 commands (Claude Code with skills, OpenCode) had the rest missing from the menu, and ↑ ↓ Tab did nothing in it: in the terminal they pick a command.
- **Root Cause:** `matchingCommands` cut the list at `prefix(30)` to keep the menu short; the composer handed every key to the text view.
- **Files / Symbols:** `AgentPaneController.matchingCommands`, `commandMenuKey`, `fillCommand`, `AgentPaneComposerTextView.onMenuKey`, `AgentPaneMenuView.setKeyed`.
- **Fix / Mitigation:** Every command (a 500 cap against runaway lists; the menu scrolls). ↑ ↓ move a highlight that VoiceOver hears, Tab and Return fill it in, Return with nothing highlighted still sends, Esc closes. Lesson: a list the agent sends is shown whole; a cap is for abuse, not for looks.
- **Verification:** `AgentPaneE2ETests.testSlashMenuListsEveryCommandAndTheKeysMoveThroughIt`, `AgentPaneAgentCommandsUnitTests.testTheMenuKeepsItsRowHighlightedForTheKeys`.

### 2317. A message sent while the agent failed to start was lost (2026-12-17)
- **Area:** Agents, starting and waking chats
- **Symptom:** The audit's OpenCode coordinator said "OpenCode didn't answer in time"; the message the person had sent showed as a bubble, never reached the agent, and was gone from the box.
- **Root Cause:** A failed start or wake dropped `contentAfterWake` and the queued first message (a project start, a hand-off) with everything else waiting. Whose words they were didn't count. (The timeout itself didn't happen again on 609e7441 in five tries; every `session/new` answered in under 0.3 s.)
- **Files / Symbols:** `AgentPaneChat.failWake`, `fail`, `dropQueuedMessages`, `keepUnsent`, `takeUnsentText`, `AgentPaneController.restoreUnsentText`, `retryFailedChat`, `AgentPaneNoticeRow.retryLink`.
- **Fix / Mitigation:** The person's own words (and a hand-off note they sent) go back in the box with "Your message wasn't sent. It's back in the box below." and Try again, which starts the same agent where the chat worked with the words as its first message. Lesson: a failure path that drops queued work sorts it by whose it is first.
- **Verification:** `AgentPaneE2ETests.testAStartThatFailsKeepsTheMessageAndTryAgainSendsIt`.

### 2318. A slash command in a thread woke the coordinator and renamed the thread (2026-12-17)
- **Area:** Agents, project threads and the coordinator
- **Symptom:** `/compact` typed in a thread became the thread's update to the coordinator ("finished its turn without a report"), started a coordinator turn, and could name the thread "/compact". The coordinator also said it hadn't started threads the person made by hand.
- **Root Cause:** Every turn's end was news for the coordinator and every message of the person's could name the chat. The notes never said who started a thread, and `list_threads` said so only for the coordinator's own.
- **Files / Symbols:** `AgentPaneChat.commandName`, `commandTurn`, `lastTurnWasCommand`, `ProjectInbox.turnEnded`, `noteLine(startedByPerson:)`, `ProjectMCPTools` `list_threads`.
- **Fix / Mitigation:** A command the person types is theirs: no note, no card, no wake, no name, no reopening. Notes end with "(The person started this thread, not you.)" and `list_threads` names who started each thread. Lesson: what the person does to the agent itself isn't progress on the work.
- **Verification:** `AgentPaneE2ETests.testAThreadCommandWithWorkInItStillReachesTheCoordinator`, `AgentPaneAgentCommandsUnitTests.testCommandNameIsAListedCommandOrALoneSlashWord`, `testANoteSaysWhenThePersonStartedTheThread`.

### 2319. A command that showed nothing looked like it never ran (2026-12-17)
- **Area:** Agents, the chat
- **Symptom:** `/compact` in OpenCode or Antigravity ended the turn with nothing in the chat.
- **Root Cause:** Those agents answer `/compact` with only a compaction event (OpenCode) or a context size (Antigravity); the chat shows answer text and tool steps only.
- **Files / Symbols:** `AgentPaneChat.turnEnded`, `commandRanLine`, `showsOutput`.
- **Fix / Mitigation:** A command turn that showed nothing gets "<Agent> ran /<command>." with the context before and after when the agent reported it. Lesson: check what each harness really sends before deciding what the UI says.
- **Verification:** `AgentPaneE2ETests.testACommandThatShowsNothingSaysItRan`, `AgentPaneAgentCommandsUnitTests.testCommandRanLineUsesTheContextTheAgentReported`.

### 2320. A full window's New Chat was an empty page (2026-12-17)
- **Area:** Agents, several chats per window
- **Symptom:** With 8 chats open, New Chat showed "What should we work on?" with no box to write in, and the status "8 chats open" was overwritten with "new chat".
- **Root Cause:** The new chat box needs a chat, and none could start; `applyChoices` set the status after `refreshPhase` had said the window was full.
- **Files / Symbols:** `AgentPaneController.refreshEmpty`, `applyChoices`, `isFull`, `oldestIdleChat`, `closeOldestAndStart`, `AgentPaneEmptyView.actionLink`.
- **Fix / Mitigation:** The page says "8 chats are open. Close one to start another.", the status stays, and a link closes the plain chat used longest ago that is doing nothing, then starts a new chat. Lesson: a limit's page says what to do about it.
- **Verification:** Superseded by 2424: a window is never full.

### 2321. Permission cards showed "{}", cut buttons off, and climbed paths; new agents needed a relaunch (2026-12-17)
- **Area:** Agents, permission cards and the agent picker
- **Symptom:** Claude Code's cards in Ask first showed a bare "{}"; "Yes, and don't ask again for Ae…" was cut off; Antigravity's file cards read "File ../../../../../../../Users/…". An agent installed while Aere ran wasn't in the picker until a relaunch.
- **Root Cause:** The detail printed the raw input when it was an empty object; buttons were placed at their one-line width; titles were shown as the agent wrote them. Detection ran once per launch.
- **Files / Symbols:** `AgentPanePermissionText.present`, `readablePaths`, `AgentPanePermissionCard.placedButtons`, `ScribbleNSButton.fittingSize`, `AgentPaneController.recheckAgents`, `AgentPaneLaunching.hasNewAgentPrograms`.
- **Fix / Mitigation:** Empty input shows nothing; paths read from ~ (raw title in the tooltip); a long button wraps. The picker and Aere coming to the front look for missing agents' programs on the login PATH and run detection again only when one appeared. Lesson: words, not code, on a card the person must decide on.
- **Verification:** `AgentPaneAgentCommandsUnitTests.testAManualCardWithNoArgumentsShowsNoCode`, `testAFilePathReadsFromTheHomeFolder`, `testALongButtonWrapsInsteadOfBeingCutOff`, `AgentPaneE2ETests.testAnAgentInstalledWhileAereRunsShowsInThePicker`.

### 2322. The agent-commands fixes, reviewed: Try again lost the conversation, the thread filter caught real work (2026-12-17)
- **Area:** Agents, the chat and projects
- **Symptom:** The review of PR 179 found: Try again after a failed wake started a new session (the conversation was lost); every command turn in a thread, even "/review the login page" or one that failed, was kept from the coordinator, and the flag stayed on until the next send, so a background job's end or the agent's own follow-up turn was swallowed too; the card's path rewrite ran on shell commands, assumed "../" always reached the top of the disk ("../../tmp/a.txt" from ~/proj/sub showed "/tmp/a.txt") and replaced the home folder in the middle of a path; plan-card threads, hand-offs and threads after a switch were all "started by the person"; words given back were dropped if the box wasn't empty, files never came back, and a wake that failed inside the send lost the words; the agent recheck ran with Agents off and once per window; the full window could close a chat with background commands or files waiting; every old unsent line kept its Try again.
- **Root Cause:** The first pass fixed what the play-test showed and guessed at the rest: a flag where a per-turn record was needed, a boolean where there were four origins, a text rewrite without the folder it was relative to.
- **Files / Symbols:** `AgentPaneController.retryFailedChat`, `restoreUnsentText`, `syncTryAgain`, `oldestIdleChat`, `recheckAgents`; `AgentPaneChat.commandTurn`, `endsQuietCommandTurn`, `housekeepingCommands`, `filesAfterWake`, `fail`, `shutDownAgent(keepsFiles:)`, `retryNoticeID`; `AgentPaneAttachments.giveBack`; `ProjectThreadOrigin`; `ProjectInbox.turnEnded`, `noteLine(origin:)`; `AgentPanePermissionText.isFileCall`, `readablePaths(_:cwd:)`; `AgentPaneTranscript.tryAgainNoticeID`.
- **Fix / Mitigation:** Try again reopens the agent's session with its model (a project chat from its record) and puts the words back if nothing can start. Only a housekeeping command or one that showed nothing, ending well, is kept from the coordinator, for that turn only. Paths are rewritten in file calls only, resolved against the chat's folder, with "~" only at a path's start. Threads keep an origin. Given-back words go before what was typed, files come back, the synchronous failure restores too. The recheck needs Agents on and an open pane, runs once for all windows, and its wait can be set in tests. The play-test found one more: the retried chat rested until written, so its session's replay was drawn into the retried message; it now starts at once and the words go after the replay (`deliver`). Lesson: a flag about "the last turn" needs to say which turn and when it stops being true.
- **Verification:** `AgentPaneE2ETests.testAStartThatFailsKeepsTheMessageAndTryAgainSendsIt` (same session), `testAFailedWakeGivesBackTheWordsAndFilesWithoutLosingWhatWasTyped`, `testAFullWindowSaysSoAndClosesTheOldestChatToMakeRoom`, `testAThreadCommandWithWorkInItStillReachesTheCoordinator`, `testAThreadFromThePlanSaysSo`; `AgentPaneAgentCommandsUnitTests.testAFilePathReadsFromTheHomeFolder`, `testACommandsTitleIsNeverRewritten`, `testANoteSaysWhoStartedTheThread`, `testAnOldRecordWithoutAnOriginStillReads`, `testHousekeepingCommandsAreTheChatsOwnBusiness`.

### 2323. Second review of the agent-commands fixes: Try again lost Plan mode, a send-time failure still lost the words (2026-12-17)
- **Area:** Agents, the chat and projects
- **Symptom:** A wake that failed inside the send put the words back while the box still held them (shown twice for a moment), then the send cleared the box: the words were gone. Try again started a Plan-mode (or ask-before-edits) chat in Settings' default mode, and on its starting model. It reopened a session the agent made just before failing (never written: "Couldn't reopen…"). A project chat retried with no session left a second record (a ghost coordinator or "tN"). A quiet command sent while background work was still to be told swallowed that work's end. The full window could close a chat whose agent was following up by itself. A reopened project chat's saved "Your message wasn't sent" could get Try again, and a files-only message's "Take a look at this file." came back as if typed.
- **Root Cause:** The first fixes reasoned about the async failure only; the box was cleared after the send. Try again carried the model it was made with, not what the chips showed. `agentSessionID` is set before the session is on disk. The record branch was skipped when the record had no session. The quiet-turn check didn't know the turn had taken over a background hold.
- **Files / Symbols:** `AgentPaneController.sendFromComposer`, `retryFailedChat`, `oldestIdleChat`, `reopenProjectChat(_:shows:model:)`; `AgentPaneChat.shownPicks`, `carryPicks`, `writtenSessionID`, `unsentNoticeID`, `retryNoticeID`, `turnTookOverHold`, `filesOnlyText`; `AgentPanePermissionText.readablePaths` (absolute URL).
- **Fix / Mitigation:** The box is emptied before the send and put back if it's refused. Try again seeds the new chat's picks from the failed chat's chips, passes its model to a project chat, reopens only a written session, always reopens a project chat from its record when there is one (else keeps its key and number). A turn that took over a background hold is told. `worksInBackground` for the full window. Try again only on the notice this chat added. Files-only text is never put back. Lesson: test the synchronous failure path as well as the async one, and carry the chat's state as the person sees it, not as it started.
- **Verification:** `AgentPaneE2ETests.testAWakeThatFailsInsideTheSendKeepsTheWords`, `testAFilesOnlyMessageThatCantGoPutsNoWordsInTheBox`, `testTryAgainKeepsTheChatsOwnSettings`, `testTryAgainNeverReopensASessionTheAgentNeverWrote`, `testACoordinatorTriedAgainTwiceKeepsOneRecordAndOneTryAgain`, `testAQuietCommandDoesNotSwallowWorkWaitingInTheBackground`; play-test on the Mac mini.

### 2324. Messages written while an agent worked never steered in the real app (2026-12-17)
- **Area:** Agents, queue / steer (PR 184)
- **Symptom:** Play-test with real Claude Code, Codex and Antigravity: Return while the agent worked always waited for the turn's end ("Queued"), never joined the turn, though unit and E2E tests with fake clients steered.
- **Root Cause:** The pane wraps every real agent in `AgentPaneDeferredClient`, which forwards each protocol method by hand. The new `steer` had a protocol default (`.refused`), so the wrapper compiled without forwarding it and refused every steer. The fakes were never wrapped.
- **Files / Symbols:** `AgentPaneDeferredClient.steer`, `AgentChatClient.steer` (default), `AgentPaneChat.steerAnswered`.
- **Fix / Mitigation:** The wrapper forwards `steer`. Lesson: a protocol method with a default is silently skipped by every wrapper; when adding one, grep for all conformers (`: AgentChatClient`) and forward it, and test through the wrapper the real app uses.
- **Verification:** `AgentPaneQueueUnitTests.testTheDeferredClientPassesSteersOn`; real play-test on Claude Code, Codex, Antigravity.

### 2325. Agent commands weren't the terminal's: Codex had no "/" menu, OpenCode's /review showed nothing, new skills never showed (2026-12-17)
- **Area:** Agents, the chat
- **Symptom:** Codex's "/" listed nothing (its skills, /compact, /review, /mcp didn't work). Each terminal's window commands (/new, /resume, /model, /usage, /copy, /rename…) were missing or went to the agent as text. OpenCode's `/review the README wording` ended at once with "OpenCode ran /review." and no review. A skill made while a chat ran never showed in "/" for Claude Code, OpenCode or Antigravity.
- **Root Cause:** The Codex client never asked the app-server for skills and had no built-ins; Aere relied on each agent's ACP list, which leaves out its terminal's own window commands. OpenCode 2.6.1's ACP ends a command's turn when it is submitted (`turn.ts`, `if (prompt.command) return "succeeded"`) and sends nothing of its run. Over ACP, Claude Code sends its list again only after a turn, OpenCode and Antigravity never. Codex's review answer comes whole in `item/completed` (no deltas), from a turn named only in `turn/started` (`rootTurnId`).
- **Files / Symbols:** `CodexAppServerClient.builtinCommands`, `refreshCommands`, `runBuiltin`, `awaitTurn`; `ACPClient.followOpenCode`, `AgentOpenCodeFollow`; `AgentPaneAereCommand`; `AgentPaneController.runAereCommand`, `matchingCommands`; `AgentPaneSkillWatch`; `AgentPaneChat.listedCommands`, `skillsOnDisk`, `onForked`; `AgentChatEvent.notice`, `.forkedSession`; `AgentChatCommand.inNewChat`.
- **Fix / Mitigation:** Codex lists its skills (`skills/list`, again on `skills/changed`) and the built-ins with an app-server call (compact, review, mcp with sign-in links, status, goal, fork, skills). Each agent's terminal commands that are its window's own run as Aere's controls, under "In Aere", only when the agent didn't send that name. OpenCode's command runs are followed through `opencode api --standalone GET /api/session/<id>/message` until its `idle` message. The skill folders each agent reads are watched with FSEvents while a chat runs (Antigravity's marked "In a new chat"). Lesson: for "works as in the terminal", diff the terminal's full command list against what the protocol carries, per agent, and test each command end to end on the real harness; a turn that ends with nothing may be a harness that stopped telling, not a command that did nothing.
- **Verification:** `AgentPaneUnitTests` (`AgentPaneTerminalCommandsUnitTests.swift`, 12 tests), `AgentPaneE2ETests+TerminalCommands` (3), updated `testSlashMenuListsEveryCommandAndTheKeysMoveThroughIt`, `testPaneSlashListsTheAgentsOwnCommands`; play-test on the Mac mini with all four agents (`docs/playtest/pr-agent-commands-2/`).

### 2326. An Antigravity coordinator never knew it was one and built the feature itself (2026-12-17)
- **Area:** Agents, projects (coordinator and thread roles)
- **Symptom:** Given a big "make a mockup and build this feature" request, an Antigravity (Gemini 4 Neon) project coordinator never read the aere-projects skill, read a web-guidance plugin skill instead and wrote the code itself, until the person asked why it hadn't made threads.
- **Root Cause:** Aere states the role in its MCP server's `instructions` and tool descriptions. Probed on the Mac mini (`tools/context-budget/role-probe.mjs see`): Antigravity 1.5.29 puts neither in the prompt (tools are lazy; each server's `instructions.md` and tool schemas are files the model must open); it shows only skill descriptions, with "if a skill seems relevant you MUST read it". Ours ended "whenever Aere's MCP server offers list_threads", which the model can't see, while the plugin's said "MANDATORY: Execute FIRST". Codex 0.178 shows only the start of the server's instructions, and the role came after the browser part. Claude Code saw the role but "do it yourself when its steps depend on each other in order" let it build the feature.
- **Files / Symbols:** `AgentMCPServer.instructions(for:)`, `ProjectMCPTools.coordinatorRole`, `threadRole`, `definition("start_thread")`, `ProjectSkill.text`.
- **Fix / Mitigation:** The role comes before the browser part. The coordinator's role says it plans and hands out the work (work whose steps depend on each other goes to one thread; only a quick answer, one lookup or one small edit itself), and both roles say to read the skill first. The skill's description opens "MANDATORY FIRST STEP in an Aere project chat, that is when your MCP tools include start_thread or report" (tool names are the one thing every harness lists) and says before any other skill; its body says other skills' "do this first" are for the threads. No prompt is injected and no harness setting changes. Lesson: put a role where each harness really shows it, and check that with a codeword probe rather than assuming the MCP spec's `instructions` reach the model.
- **Verification:** `AgentPaneUnitTests.testTheProjectSkillIsWrittenOnceAndHoldsNoKey`, `ContextBudgetUnitTests`, `AgentPaneE2ETests` project coordinator test; `node tools/context-budget/role-probe.mjs act --variant current,new` (with a competing MANDATORY skill) on Antigravity, Claude Code and Codex.

### 2327. A Codex coordinator still built the feature itself after the role fix (2026-12-17)
- **Area:** Agents, projects (Codex coordinator and thread roles)
- **Symptom:** After 2326, Claude Code and Antigravity coordinators handed a mockup-and-build request to threads, but Codex 0.178 edited the files itself every time, in the probe and in the real app.
- **Root Cause:** Codex shows Aere's MCP server instructions only as the (cut off) description of one tool namespace and loads Aere's tools through its own tool search or code mode; skill descriptions showed as "no description provided". Five wordings of the role, the skill's description and listing Aere's tools directly (`omit_tools_from`) all gave 0 delegations in 21 runs, although Codex does call Aere's tools when told to.
- **Files / Symbols:** `ProjectMCPTools.roleNote(for:kind:)`, `coordinatorNote`, `threadNote`, `AgentChatSessionOptions.roleNote`, `CodexAppServerClient.developerInstructions(adding:cwd:)`, `AgentPaneChat` (start and wake).
- **Fix / Mitigation:** Sanskar's pick ("Codex project chats only"): a Codex project chat sends a fixed two-sentence role note as the thread's `developerInstructions` on `thread/start` and `thread/resume`. Those replace the person's own `developer_instructions`, so Aere reads them first with `config/read` for the folder and sends the note followed by theirs; if the config can't be read it sends no note. Other agents, chats outside a project and the memory tidy get nothing. Lesson: when a harness shows a text but never acts on it, measure it (codeword probe plus an act probe with a competing skill) before adding more wording.
- **Verification:** `AgentPaneUnitTests.testCodexRoleNoteComesBeforeThePersonsOwnInstructions`, the rules test for the note texts; `role-probe.mjs act` with `developer_instructions` on Codex (3/3 delegated); real Dev-app play-test of a Codex coordinator.

### 2328. Claude Code moved a folder's .mcp.json answers out of ~/.claude.json (2026-12-17)
- **Area:** Agents, MCP servers ("Tools & skills", the .mcp.json card)
- **Symptom:** Writing `enabledMcpjsonServers` / `disabledMcpjsonServers` into ~/.claude.json `projects[<folder>]` (where they used to live, and where the plan said to write them) seemed to work once, then the keys were gone from ~/.claude.json and Claude Code still said "Pending approval" for the server marked yes.
- **Root Cause:** Claude Code 2.1.345 keeps these answers in the folder's own `.claude/settings.local.json` and, the next time it runs there, moves any it finds in ~/.claude.json into that file. In a folder not yet trusted, `claude mcp list` also shows every .mcp.json server as pending, answered or not, which made the first check misleading. Also seen while checking: `opencode mcp list` lists only what its running service has connected (none with `--standalone`), and `agy mcp list` has no `--json`.
- **Files / Symbols:** `ClaudeProjectServers.record`, `unanswered`; `OpenCodeToolsHarness.servers`; `AntigravityToolsHarness.parseList`.
- **Fix / Mitigation:** Aere writes the answer to the folder's `.claude/settings.local.json` (read-modify-write, every other key kept, one rename) and reads both places. OpenCode's servers are read from its config files; agy's table by its column headings. Lesson: check where a harness keeps something on the installed version, after it has run once, and in a trusted folder, before writing to it.
- **Verification:** `AgentToolsUnitTests.testProjectServersAreAskedAboutOnceAndRecordedWhereClaudeCodeKeepsThem`, `AgentPaneE2ETests.testAFoldersMcpServersAreAskedAboutAndSlashMcpOpensTools`; on the Mac mini, `claude mcp list` in a folder with a probe .mcp.json before and after the answer.

### 2329. Tools & skills, reviewed: a button trashed the wrong skill, the .mcp.json wait hid from "Needs you" (2026-12-17)
- **Area:** Agents, "Tools & skills" and the .mcp.json card
- **Symptom:** The independent review (and the play-test) found: a skill's Move to Trash button looked its skill up by folder name, so with ~/.claude/skills/review and <project>/.claude/skills/review it trashed the project's; a chat waiting on the .mcp.json card said "Starting…", never "Needs you", and a closed chat left the card waiting; in an own copy the answer file made the copy look like it held work, so it was never removed; a symlinked config lost its 0600 permissions; removing an OpenCode server took the comment about the next one with it; `"\d+"` lost its backslash; a sign-in kept running after the sheet closed; the agent commands ran with the home folder as their working folder (an agent run there may look through ~/Documents and the rest, and macOS asks about each).
- **Root Cause:** Buttons found their item by a name that isn't unique; the wait lived in `.starting`, which the status never looked into; the copy's clean check didn't know about Claude Code's own per-folder file; the symlink branch wrote with `.atomic` instead of the temp-and-rename path.
- **Files / Symbols:** `AgentToolsSheetView.skill(for:)`, `server(for:)` (the row's `itemID`); `AgentPaneChat.isAskingAboutProjectServers`, `answerProjectServers`, `close`; `AgentPaneChatStatus.of`; `AgentWorktrees.workStatus`; `AgentToolsFiles.replace`; `AgentToolsConfigEdit.removing`; `AgentToolsDraft.split`; `AgentToolsCLI.stopSignIns`; `AgentToolsProgram.workFolder`.
- **Fix / Mitigation:** Each fixed as named; ~/.claude.json is read off the main thread. Lesson: a button in a list acts on its row's id, never on a display name; any wait before an agent starts must show as "Needs you"; run an agent's command in its own folder, never in home.
- **Verification:** `AgentToolsUnitTests` (config edits, split, the copy check), `AgentSettingsE2ETests.testToolsAndSkillsListAddAndRemoveFromAnAgentsRow`, `AgentPaneE2ETests.testAFoldersMcpServersAreAskedAboutAndSlashMcpOpensTools`; play-test on the Mac mini (docs/playtest/pr-mcp-skills/).

### 2330. A waiting card ignored its first press after the pane around it moved (2026-12-17)
- **Area:** Agents, the pane's cards (the .mcp.json card, a coordinator's "Needs you" cards)
- **Symptom:** In the play-test the .mcp.json card's **Use these servers** did nothing on the first press and worked on the second, although the card had been on screen for seconds.
- **Root Cause:** The press guard (SEC-B1: no answer in the half second after a card appears, changes or moves) heard only of moves of the card's own frame and of the transcript's scroll. When a view around it moved it (the pane sliding in or growing with the window, the sidebar), the guard learned of it only at the next press, by comparing where the card was with where it was last seen, took that for a move just then, started again and ignored the press. Reproduced in an E2E: the window grows by 120 pt, the pane on its right edge moves with it, the card's own frame stays; a click a second later was ignored (`ignoredEarlyPresses` 1).
- **Files / Symbols:** `AgentPaneCardRow.viewDidMoveToWindow`, `noteWhereItIs`, `acceptsAnswer`.
- **Fix / Mitigation:** The card listens to frame and bounds changes of every view up to the window's, so a move starts the guard when it happens; the look at a press stays as a backstop. The thread's own card (`AgentPanePermissionCard`) already looks on each layout. Lesson: a guard that restarts on a move must hear the move when it happens; seen only at the press, any old move looks new.
- **Verification:** `AgentPaneE2ETests.testTheMcpJsonCardTakesTheFirstClick` (a real click after the pane moved: fails without the fix, passes with it), `testACoordinatorNeedsYouCardIgnoresPressesRightAfterItAppearsOrMoves` (now also: a press right after the view around it moves is held back).

### 2331. Tools & skills, second review: a removed OpenCode server broke its config, a repository could answer for the person (2026-12-17)
- **Area:** Agents, "Tools & skills" and the .mcp.json card (PR 192)
- **Symptom:** The independent review found: removing OpenCode's only server under a `// comment` left `// GitHub tools}` (an unparsable config); a server named "servers" matched the whole `mcp.servers` block; ~/.claude.json was parsed on the main thread at every sheet load; a repository's committed `.claude/settings.json` could answer the .mcp.json card for the person; a waiting card saved at quit came back still asking; two chats in one folder each asked the same question; a temp file was briefly 0644.
- **Root Cause:** Text edits walked back over newlines into comments; the remove looked a name up instead of the place it was listed from; `nonisolated async` ran on the caller's actor (SWIFT_APPROACHABLE_CONCURRENCY); the answer reader trusted every settings file Claude Code reads, not only the person's own.
- **Files / Symbols:** `AgentToolsConfigEdit.removing`, `AgentToolsServer.sourceFile`/`sourcePath`, `AgentToolsFiles.offMain`/`replace(_:with:unchangedFrom:)`, `AgentToolsCLI.stopAll`; `ClaudeProjectServers.answers`/`unanswered(inCopy:source:)`/`record`/`ignoreInGit` (the project's `.git/info/exclude`, never the global ignore file); `AgentPaneChat.recheckProjectServerWaits`, `settled`; `AgentPaneCardRow.observeSurroundings`.
- **Fix / Mitigation:** Each fixed as named; a verification review then added: git only through `AgentWorktrees.gitPath`/`environment` with a time limit, the exclude line appended to the project's `.git/info/exclude` (never the global ignore file), one `ProjectServersRecorder`, a closed sheet lets an add or remove finish (its result shows in the next sheet), a timeout always kills the process group. Lessons: an answer that lets code run counts only from files the person owns (git-ignored or in their home), never from the repository; a text edit of JSONC deletes whole lines only when the member had the line to itself; in this project, file and JSON work in a `nonisolated async` function still runs on main unless it is `@concurrent` or detached.
- **Verification:** `AgentToolsUnitTests` (JSONC comments, the recorded place, permissions and a changed file, `--` names), `AgentProjectServersUnitTests` (11), `AgentPaneE2ETests.testTheMcpJsonCardTakesTheFirstClick` (guard aged, no sleep), real Claude Code 2.1.345 play-test of the card (first clicks, Use / Don't saved, git status clean).

### 2332. A typed question opened an open tab instead of searching (2026-12-21)
- **Area:** Command Bar ranking (tab / History answers, pages found by meaning)
- **Symptom:** "do i need to pay for chatgpt to use skydive" listed two open tabs and a History page above "Search google.com" with the cursor on the first, so Return switched tabs. Under them, "by meaning" rows for unrelated old searches.
- **Root Cause:** `AnswerQuestion` takes any text starting with "do i", "what", "when"… for a question about the user's own tabs, and one word shared with a tab title made the answer "confident", which put it above everything. The meaning index's scores don't separate related from unrelated pages (wrong pairs up to 0.889, right ones from 0.79), so a long question always found "similar" ones.
- **Files / Symbols:** `CommandBarSuggestion.suggestions` (`answersStart`, `mentionRank`), `MeaningMatch.sharesSubject`, `TabsHistoryAnswerEngine.answers(for:)`.
- **Fix / Mitigation:** Owner rule "Search first, except names": only an address, a visited site the text starts, or a command's name sits above the search. Answers go under Search and Ask; a command the text only mentions goes under the search. Pages found by meaning must share a word of the subject. Lesson: a guess about what was meant never takes Return away from what was typed.
- **Verification:** `CommandBarCommandsUnitTests.testAQuestionIsSearchedFirstAndItsAnswersComeUnderIt`, `testKeywordPlusWordsSearchesFirstWithTheCommandUnderIt`, `CommandBarHistoryUnitTests.testPagesFoundByMeaningMustShareAWordOfTheSubject`, `AIExtrasE2ETests`, `LinksAIE2ETests.testBackfillCommandBarAndHistoryCard`.

### 2334. Agents couldn't see a button inside a heading, or a card that only drags (2026-12-22)
- **Area:** Agents, the page view (`read`, `find`)
- **Symptom:** In the benchmark an agent never found the gear button beside an issue's title and failed the task; board cards and spreadsheet cells had no ref, so nothing could be done to them.
- **Root Cause:** A heading was printed as its text and its children were never visited; refs went only to roles on a list of controls, so an element whose only behaviour is `draggable` or a grid's focus had none.
- **Files / Symbols:** `AgentSnapshotScript.swift` (`headingParts`, `renderControls`, `isHandle`, `foldHandle`).
- **Fix / Mitigation:** Controls in a heading are listed under it; draggable and focusable items get a ref. Lesson: when a page view leaves something out to be short, it may leave out text, never something that can be used.
- **Verification:** `AgentDriverE2ETests.testReadReachesHeadingButtonsCellsAndDraggableCards`.

### 2335. Opening a file's address kept an agent waiting 30 seconds (2026-12-22)
- **Area:** Agents, `navigate`
- **Symptom:** Opening a link to a .csv answered only after 30 s, with a timeout that said nothing about a file.
- **Root Cause:** The load became a download, so the tab never showed a page and never failed; the wait looked only at the tab's loading state.
- **Files / Symbols:** `AgentSession.waitForNavigation`, `fileInstead`; `AgentGateObserver` (signals the tab on a download).
- **Fix / Mitigation:** The wait also ends on the gate's download event and says what became of it. The download question is unchanged. Lesson: a wait needs every way its event can end, not only success and failure.
- **Verification:** `AgentSafetyE2ETests.testNavigatingToAFileAnswersAtOnceAndStillAsks`.

### 2336. Names for elements, reviewed: a name took a neighbour's button, and a list of steps could reach a checkout (2026-12-22)
- **Area:** Agents, naming an element instead of using its ref (found in review, never shipped)
- **Symptom:** "Cancel" in "Order 2" pressed Order 1's Cancel when Order 2 had none; "Send" pressed "Don't send"; a batch whose first step opened `/checkout` could press a button there that its second step only named; a wrong name's error, quoting the page, went into the audit log.
- **Root Cause:** Part of a name counted as the name, and "in" climbed to any ancestor with the words, the whole list included. A batch is authorized before it runs, and until then a step could only use a ref that already existed; a name made later pages reachable.
- **Files / Symbols:** `AgentSnapshotScript.swift` (`locateOnce`, `homeFor`, `hasWords`); `AgentSession.naming`, `AgentLateStepCheck`, `AgentNamingFailure`; `AgentDriver.lateNamed`.
- **Fix / Mitigation:** Whole names only, a row or section of its own, else an error that lists what is close. The page is authorized before it is searched, and a step named late is checked again when it runs. Lesson: whatever turns words into a thing to press must rather fail than pick; and a check made before a list of steps runs covers only what existed then.
- **Verification:** `AgentDriverE2ETests.testANameNeverTakesSomethingElse`, `AgentBridgeE2ETests.testABatchCantNameItsWayIntoACheckout`.

### 2337. Shopify and Amazon checkouts weren't blocked for agents (2026-12-22)
- **Area:** Agents, hard-blocked pages (found while making checkouts ask)
- **Symptom:** "Agents never open a checkout" didn't hold on Shopify shops (`/checkouts/cn/…`) and Amazon (`/gp/buy/…`): with the shop allowed, an agent could go through them.
- **Root Cause:** The rule was the path segment `/checkout`, matched whole, and nobody had listed how large shops spell theirs.
- **Files / Symbols:** `AgentHardBlocks.rules`, `isCheckout`.
- **Fix / Mitigation:** Both are rules now and, like every checkout, ask the person for each order. Lesson: test a protection with the addresses of the biggest real sites, not only with made-up ones.
- **Verification:** `AgentSafetyUnitTests.testHardBlockedAddresses`, `testCheckoutsAreToldFromOtherPaymentPages`.

### 2338. A checkout's text reached the agent before the person was asked, and a shown CSV couldn't be read (2026-12-22)
- **Area:** Agents, checkouts and text files (found by the review of the change, before it was merged)
- **Symptom:** In a shop that opens its checkout without a load, a click's reply carried the checkout page before the card, and after a Deny. One Allow could cover a second order when the app left the checkout and came back. A CSV the site sends as an attachment opened in the tab, but the agent got "not granted" or a script error.
- **Root Cause:** Permission was checked when a call begins, and an action's reply describes the page as it is at the end. The Allow was only dropped at a load. WebKit sandboxes a document whose response says `Content-Disposition: attachment`, for every script world.
- **Files / Symbols:** `AgentSafety+Checkout.swift` (`pageBlock`, `addressDidChange`), `AgentDriveGuard`, `AgentDriver.finishAction`, `AgentTextFile`.
- **Fix / Mitigation:** The page is checked again before each input and before the reply; the pass follows the tab's address; the file's bytes are loaded as plain text. Lesson: a rule about a page must follow the page's address, not only its loads, and must be asked where text leaves, not only where a call enters.
- **Verification:** `AgentSafetyE2ETests+Checkout`, `AgentSafetyUnitTests.testACheckoutPassCoversOneOrder`, `AgentBridgeE2ETests.testABatchCantNameItsWayIntoACheckout`, `testNavigateReadsACSVExport`.
### 2340. + in the agent pane beside a page made a thread of the open project (2026-12-22)
- **Area:** Agents, the pane and projects
- **Symptom:** With a project once opened on a Space's Agents side, + in the agent pane beside a web page (and "@agent" in the Command Bar) made a thread of that project: in its folder, with its tools and memory, listed on its page. Opening the pane there could also bring the project's coordinator chat up, so an unrelated question went to it.
- **Root Cause:** A Space remembers its open project whichever side shows (`AereProjects.openProject(in:)`). The pane asked "is a project open?" (`openProject`) where it meant "am I the project's page?". The Space's side alone doesn't answer that either (review): just after a Space switch, or when a second window flips the same Space to Agents, the pane is still beside a web page, and its empty box was swapped for the coordinator or a thread.
- **Files / Symbols:** `AgentPaneController.currentProject`, `startChat`, `BrowserWindowController.projectInFront`, `refreshWorkplace`, `open`; `startAgentThread`.
- **Fix / Mitigation:** New chats, their folder and Recent use `currentProject` (nil unless the pane is the desk); the Command Bar's "@agent" uses `projectInFront` (nil on the Tabs side). A pane opened beside a page shows the newest plain chat or a new one, never a project's chat left in it. Lesson: remembered state isn't what is on screen; anything that adds to a project must check the project is what the person is looking at.
- **Verification:** `AgentPaneE2ETests.testPlusBesideAPageIsAPlainChatWhileAProjectIsOpen`, `testAnEmptyBoxCarriedToAProjectsSpaceNeverBringsItsCoordinatorBesideAPage`, `testAPaneBesideAPageStaysPlainWhenAnotherWindowOpensTheProject`.
### 2341. An agent's answer ended with an empty code box (2026-12-22)
- **Area:** Agent pane, Markdown answers (every agent; chats, threads and artifact documents share the parser)
- **Symptom:** Under an answer: a code box with only "Copy" in it, no language and no text. Above it, half of the prompt the agent had put in a "markdown" box was drawn outside the box as normal text.
- **Root Cause:** The agent put a Markdown text with a ```` ```json ```` block in it inside a ```` ```markdown ```` block, three backticks for both. Read by the book, the inner block's closing fence ends the outer one, and the outer block's own closing fence then opens a new block that runs to the end: empty. Its label was blank, not "code", because `AgentPaneCodeBlockView.show` skips an empty block (nothing differs from a new view).
- **Files / Symbols:** `AgentPaneCodeFence` (new, now in `AgentPaneMarkdownParser.swift`), `AgentPaneMarkdownParser.parse`, `AgentPaneStreamingMarkdown.openFence`.
- **Fix / Mitigation:** In a block marked `markdown`, `md`, `mdx`, `text`, `txt`, `plaintext` or nothing, a fence with a language opens a block inside it and the next bare fence closes that one. If the fences don't pair up that way by the end of the finished answer, it is read by the book from that block on, so a stray fence can't swallow the rest (while it streams, it may show in one box until the end). A code block with nothing in it is not drawn. The parser and the streaming pass share one fence reader. Still read by the book: an inner block without a language (its opening fence can't be told from the outer one's end).
- **Verification:** `AgentPaneCodeFenceUnitTests` (the reported shape, whole and at every streamed prefix), `AgentPaneMarkdownIncrementalUnitTests` (nested fences added).
### 2342. What was typed to an agent and not sent was gone after a look at the Tabs side (2026-12-22)
- **Area:** Agents, the pane's chat box
- **Symptom:** Half a message in an agent chat, ⌘J to the Tabs side and back: the box was empty. The same after the pane's × or another Space. And going from one chat to another in the pane left the words in the box, so they could be sent to the wrong chat.
- **Root Cause:** Leaving the Agents side puts the pane away and throws its view out (`dismissView`), and the text lived only in that view. The chats go on; nothing kept their words. `select` changed the chat under the box without touching the box. Only the thread pane kept drafts.
- **Files / Symbols:** `AgentPaneDrafts`, `AgentPaneController.chat` (`didSet`), `draftFollowsChat`, `putDraftBy`, `bringDraftBack`, `closeChat`; `AgentPaneChat.unsentDraft`; `AgentPaneComposerTextView.undoManager`.
- **Fix / Mitigation:** Words belong to a chat (or to the window's new chat box, or a project's coordinator), not to the view: they are put by when the chat on screen changes or the view goes, and come back with it, from the one place every change of chat passes. A chat whose first message waits for its agent is no longer "new" (`isNewChat`, `isDisposableWhenEmpty`): leaving it used to end it and lose that message. Lesson: state a person typed never lives only in a view that can be thrown away.
- **Verification:** `AgentPaneE2ETests+Drafts` (every ready agent through ⌘J and back, the new chat box with a file, two chats side by side with ⌘Z, ⌘W / ⇧⌘T, a project's coordinator, ⌘Z between two empty boxes, a first message still waiting for the agent, files behind another chat).
### 2333. An agent's ⌘Z crashed Aere a moment later, in a timer that had nothing to do with it (2026-12-22)
- **Area:** Agents, driver (`key`)
- **Symptom:** Twice in the agent benchmark Aere died with SIGSEGV on the main thread, 1 s and 44 s after an agent pressed Meta+Z in a rich-text editor. Both times inside `MainActor.assumeIsolated`'s executor check (`swift_task_isCurrentExecutorWithFlagsImpl`), under two different timers (the attention marks' caret, a Workspace sweep).
- **Root Cause:** `AgentInput.press` sent `undo:` / `redo:` to the web view with `NSApp.sendAction`. `WKWebView` implements `selectAll:` but neither of those, so AppKit raised "unrecognized selector". The press runs inside a Swift task: the exception unwound through the task's frames, the run loop caught it and carried on, and the Swift runtime's record of the current executor was left pointing at a dead stack frame. The next check that read it crashed. Two more bugs hid behind it: "Meta+Z" counted its capital as a Shift, so it meant redo; and WebKit gives a ⌘ key the page didn't use back to the app, whose Edit menu ran it on whatever had the keyboard (the user's text).
- **Files / Symbols:** `AgentInput.parse`, `press`, `claim`, `takeBack`, `runUndo`; `AereWebView.undoManager`, `undo`, `redo`.
- **Fix / Mitigation:** Undo and redo go through the web view's `undoManager` (where WebKit registers a page's edits), asked only when it can't raise. Each `AereWebView` now has its own: a window's is shared by all its pages and text fields, so one ⌘Z by an agent could have undone what the user typed last (found in review). The user's Edit ▸ Undo in a page uses the same one, so it is per page too; within one page the user's and an agent's edits share a stack. They run when WebKit gives the key back, so an editor that handles ⌘Z itself isn't undone twice, and an agent's ⌘A / ⌘Z stops there instead of reaching the menu. A capital after ⌘ or ⌃ is no Shift. Lesson: never let an Objective-C exception cross a Swift task; a crash in an executor check means something raised earlier, so look for the last caught exception, not at the timer.
- **Verification:** `AgentDriverE2ETests.testMetaZUndoesAndRedoesInARichTextEditor`, `testMetaZIsNotUndoneTwiceWhenThePageHandlesIt`, `testMetaZUndoesItsOwnPageNotTheLastEditedOne`, `testUnusedCommandKeysStopBeforeTheEditMenu`, `testEditUndoStillUndoesAFocusedPage`, `AgentDriverUnitTests.testShortcutLettersNeedAWrittenShift`, `testRunUndoNeverAsksAManagerThatWouldRaise`. Reproduced on main on the Mac mini (2026-12-22): in the real app an agent's Meta+z raised `NSInvalidArgumentException` in `sendAction`, the key call never returned, and 0.43 s later Aere crashed in the same executor check under a third timer (`SpotlightIndexer.schedule`). In a test host the runtime aborts at once instead (`_swift_task_dealloc_specific`), so a test shows the exception, never the late crash. Still true, on main too: WebKit forgets a page's undo when its tab leaves the window, so ⌘Z does nothing after switching tabs and back, nor for an agent whose page was hosted out of its window in between (the reply still says the key was pressed).

### 2343. Closing a second window left the first one's page blank (2026-12-22)
- **Area:** Browser shell, two windows on one Space
- **Symptom:** With two tabs open, ⌘N, ⌘T and a page, ⌘W, then closing that window left the first window's page card blank until another tab was selected (beta 44).
- **Root Cause:** A tab has one web view. A new window opens on the Space's selected tab, so it takes that page out of the first window's card. When it closed (or showed another tab) the web view was left in no view: nothing told the first window, and its next refresh skipped the tab, because `WebViewHostContainerView.show(tab:)` returns early for the tab it believes it already shows.
- **Files / Symbols:** `AereWebView.viewDidMoveToSuperview`, `AereAppController.pageMayBeFree(_:)`, `BrowserWindowController.takeBackPage(of:)`, `WebViewHostContainerView.paneMissingPage(of:)`, `TabPaneView.isMissingPage(of:)`, `WebKitTab.isHostedInMiniplayer`.
- **Fix / Mitigation:** A web view that leaves its last view says so. On the next turn, if it is still in no view (and not in the miniplayer or fullscreen), the front-most window whose card shows its tab puts it back, with the keyboard if nothing else has it. Nor does a window that leaves a playing video pop it out while another window's card shows it (`AutoPictureInPicture.isShownInAnotherWindow`). Known limits: while two windows have the same tab selected, the one without the page stays blank; its pane still listens to the tab, so a new prompt or password offer can move the page over (`TabPaneView.bindNotices`), and the Picture in Picture button takes it. Lesson: a view shared between windows needs someone to hear that it is free; a cached "already shown" is only true while the view is still there.
- **Verification:** `WindowsE2ETests.testAPageAnotherWindowTookComesBackWhenThatWindowLetsGo` (close, tab switch, Split View, miniplayer, a playing video).

### 2344. Agents' settings could read once more just after agents were switched off (2026-12-22)
- **Area:** Settings ▸ Agents, the off rule
- **Symptom:** `AgentSettingsE2ETests/testNothingRunsWhileAgentsAreOff` failed now and then under load: one more `targets()` call after the switch went off. Nothing shows in the app: the late answer was already dropped.
- **Root Cause:** The connect, sites and activity sections check the switch, then read in a `Task`. A task that starts after the switch went off still read once, because only its answer was checked.
- **Files / Symbols:** `AgentsConnectSection.reload`, `AgentsSitesSection.reload`, `AgentsAuditSection.reload`.
- **Fix / Mitigation:** The task checks the switch again as it starts. Lesson: a check before a `Task` says nothing about the moment the task runs.
- **Verification:** `AgentSettingsE2ETests/testNothingRunsWhileAgentsAreOff`.
- **Same run, a test's own fault:** `AgentSafetyE2ETests/testCardSpamIsBoundedAndClearedByClosingTheTab` waited for `navigate` on a page that leaves for another site at once. `navigate` doesn't finish while a card about its tab is up (2026-12-18), so when the card came before the page had finished loading, the test sat for 10 minutes on a card nobody answered. It now looks at the cards while the call is open.

### 2345. A video muted in the miniplayer played sound again after a few seconds (2026-12-22)
- **Area:** Miniplayer and the sidebar media card, tab mute
- **Symptom:** Mute in the miniplayer held for a few seconds, then the sound came back. While it was muted, the tab's row in the sidebar showed no speaker, and a favorite's tile never had one, so there was no visible way to mute the tab itself.
- **Root Cause:** Both buttons set the video's own `muted`. That belongs to the page: players such as YouTube's keep their own mute setting and write it back when the quality, an ad or the video changes. The row's speaker uses WebKit's page mute, which the page can't see. A DOM-muted tab is neither audible nor page-muted, so the row hid its speaker.
- **Files / Symbols:** `MiniplayerController.toggleMute`, `unmuteScript`, `onDidChangeMute`; `BrowserWindowController` (`media.onMute`, `muteDidChange`); `FavoriteTileView.muteButton`, `FavoriteSoundButton`, `ScribbleIconButton.showSound`; `TabWebState.personMutedMedia` (removed: every mute by the person is `isAudioMuted` now).
- **Fix / Mitigation:** One mute per tab, used by the row, the tile, the media card and the miniplayer. Unmuting also clears the page's own mute, so there is sound. It stays through the next video and page, until unmuted. Lesson: what the person asks of a tab is kept where the page can't write; page state is only a report.
- **Verification:** `MediaE2ETests.testMiniplayerScribbleHoverHUDAndPlaybackControls` (a page that unmutes its video at once), `testTabMuteAndTheMiniPlayerWithManyAudibleTabs` (the tile's speaker), the mini-player scenario of `MediaE2ETests` (row and card agree).

### 2346. "While you were away" stayed out of sight until the coordinator was written to (2026-12-22)
- **Area:** A project's page, away mode
- **Symptom:** In a project whose threads were started by hand, coming back to Aere showed no "New · you were away" line. It came up only after the first message to the coordinator (seen in beta 45).
- **Root Cause:** `ProjectInbox.post` keeps every card while the coordinator is a box nobody wrote in. That is right for the chips and reports, which are the start of its history, but the away line is only of use at once.
- **Files / Symbols:** `ProjectInbox.showAwayLine`, `putIn`; `AgentPaneChat.showAwayLine`, `takeOut(cards:)`; `AgentPaneController.startChat`.
- **Fix / Mitigation:** The box shows the newest away line, and the inbox keeps it until the first message puts all kept cards in, in order. Lesson: what waits for a later moment needs a look at each kind of thing in the queue.
- **Verification:** `AgentPaneE2ETests.testAwayLineShowsInACoordinatorsBoxNobodyWroteIn`.

### 2347. The last section of Settings was cut off in the smallest window (2026-12-22)
- **Area:** Settings window, the sidebar
- **Symptom:** With "Your Machines" added, the last row of the sidebar was under the window's edge at its smallest height, with nothing to say that the list scrolls.
- **Root Cause:** The smallest height (540) was measured for twelve sections. A new section needs 33 pt more.
- **Files / Symbols:** `AereSettingsTabsView.minimumSize`, `SettingsSidebarView.layout`.
- **Fix / Mitigation:** 608 at least, which has room for Sync's row too. On a screen lower than that the list still scrolls. Lesson: a new section is also a taller smallest window.
- **Verification:** `AIFoundationE2ETests.testOffByDefaultFakeEngineSettingsTabAndBuiltExecutable` (every section fits at the smallest height).
- **Same run, the tests' own faults:** `startAgentsForPane` comes before `paneRig`, which turns Agents on too: the other way round nothing starts the socket. A chat box nobody wrote in starts again when the project's tools change, so a test asks for the coordinator again afterwards. `BridgeMCPClient.call` drops a protocol error; use `request` to read one. A plugin's new version is offered only from the same place as the old one. A frame that is removed never says that its cookie schedule ended. `AereMotion.finishAll()` doesn't end a tab blend that still waits for its page to paint: wait for `tabBlendIsFading` first.

### 2348. Sidebar rows stayed lit after the pointer had left them (2026-12-22)
- **Area:** Hover: sidebar rows, buttons, the media card
- **Symptom:** The pointer rests on a row, ⌘T puts a new tab above it, the row moves down and stays lit with its close button. Up to three rows were lit at once. Beta 45 did it too.
- **Root Cause:** `refreshHoverArea` took the tracking area away and added a new one each time AppKit asked for an update. The new one never saw the pointer inside, so it never said that the pointer left.
- **Files / Symbols:** `NSView.refreshHoverArea` (ScribbleControls.swift).
- **Fix / Mitigation:** An area that is there with the same options stays: `.inVisibleRect` already moves it along with its view. Lesson: replace a tracking area only when its options change.
- **Verification:** `PerfAndDeadCodeE2ETests.testShellQAHoverAreasSurviveResizes` (the same area after a row moved).

### 2349. ⌘Z did nothing in the text fields of the browser window (2026-12-22)
- **Area:** Edit ▸ Undo / Redo: Rename, New Note, a project's instructions, every other card
- **Symptom:** A wrong paste over long instructions couldn't be taken back. The Command Bar was fine: it is a panel of its own.
- **Root Cause:** `BrowserWindow.undo` asked the window's undo manager. A text field's editor keeps its typing in a manager of the field's cell.
- **Files / Symbols:** `BrowserWindow.undo` / `redo` / `validateMenuItem`, `managerForUndo`.
- **Fix / Mitigation:** The tidy's manager when it is offered, else the first responder's, else the window's. Lesson: a window that overrides `undo:` must ask the first responder's manager.
- **Verification:** `TabNamesE2ETests.testUndoAndRedoWhileTypingANewName`.

### 2350. A click on the New thread card folded the group under it (2026-12-22)
- **Area:** Project page, threads panel, the New thread card
- **Symptom:** With threads listed, a click into "What should this thread do?" folded or unfolded "Ready for review", which lies under the card.
- **Root Cause:** The card took the click (hit testing was right) but handled neither the press nor the release, so AppKit passed them on, and the heading in the list got the release. Only real clicks do it: AppKit doesn't pass on one that a test sends to the window or to the view.
- **Files / Symbols:** `ProjectNewThreadCard.mouseDown` / `mouseUp`.
- **Fix / Mitigation:** The card ends them itself. Lesson: a card that lies over a list must take both the press and the release (all the others: #2352).
- **Verification:** `FloatingViewClicksUnitTests`, `AgentPaneE2ETests.testClicksOnTheNewThreadCardStayOnTheCard`, and seven real clicks across the card in the play-test app.

### 2351. A program that connected to the agent socket and hung up at once ended Aere (2026-12-22)
- **Area:** Agent bridge, the listening socket
- **Symptom:** Aere was gone, without a crash report or a question. launchd's log said "exited due to SIGPIPE". Every program of the same user could cause it by connecting to `aere.sock` and closing at once. An earlier test copy that ended with "signal pipe" fits this cause too.
- **Root Cause:** `SO_NOSIGPIPE` was set on the accepted socket. macOS refuses that (EINVAL) once the other side has hung up, as does `F_SETNOSIGPIPE`, so the first answer raised SIGPIPE.
- **Files / Symbols:** `AgentBridgeListener.start`.
- **Fix / Mitigation:** The listening socket has `SO_NOSIGPIPE`, and accepted sockets inherit it. Lesson: set it on the listener, and look at launchd's log when an app is gone without a crash report.
- **Verification:** `AgentBridgeUnitTests.testACallerThatHungUpGetsASocketWithoutSIGPIPE`, and 200 connections closed at once against the play-test app.

### 2352. A click into a field of a card pressed what lay behind the card (2026-12-22)
- **Area:** Every card, bar and toast that floats over the window's views
- **Symptom:** In "Add a tool", a click into "Key name" also opened a thread: its "Started ..." line lay under the card. The thread took the keyboard, so what was typed next, a key for example, went into the thread's message box.
- **Root Cause:** The cards took the press (`mouseDown {}`) but not the release. AppKit gives a release that nothing takes to the view beneath, as it does with right-clicks, and rows act on the release. As in #2350, only real clicks do it.
- **Files / Symbols:** `OverlayCardView`, `OverlayView` and 17 more (the list is in the test).
- **Fix / Mitigation:** Each has an empty `mouseUp` beside its `mouseDown`. Lesson: a new floating view needs both, and a place in the test's list.
- **Verification:** `FloatingViewClicksUnitTests`, and real clicks on "Add a tool" over such lines in the play-test app.

### 2353. A new thread that was refused took its task with it (2026-12-22)
- **Area:** Project page, the New thread card
- **Symptom:** With eight chats in the window, Start closed the card, a notice said Aere couldn't start another chat, and the typed task was gone.
- **Root Cause:** The card closes at Start, before the answer, and a refusal only showed the notice.
- **Files / Symbols:** `startThreadFromPanel`, `ProjectThreadsPanel.returnNewThread`, `ProjectNewThreadCard.fill`.
- **Fix / Mitigation:** After a refusal the card is back with the words and the agent, unless something else has been typed in it since. Lesson: what a person typed outlives a refusal.
- **Verification:** `AgentPaneE2ETests.testARefusedThreadGivesItsWordsBack`.

### 2354. Codex messages that followed each other ran together (2026-12-22)
- **Area:** Agent chats, Codex, live and reopened
- **Symptom:** After a relaunch a chat read "I'll send both questions together.Cat or dog?" and "ColdOK". Live, two messages with no step between them read "Starting now.All done."
- **Root Cause:** Both the replay and the chat took each `agentMessage` as more of the same answer. Live, a step or a card mostly stands between them; the replay leaves those out.
- **Files / Symbols:** `CodexAppServerClient.replay`, `AgentPaneChat.gapBeforeNextMessage`.
- **Fix / Mitigation:** A message that follows another one of the agent's begins a new paragraph.
- **Verification:** `AgentPaneUnitTests.testAReopenedCodexChatKeepsItsMessagesApart`, `AgentPaneQueueUnitTests.testTwoMessagesInARowAreTwoParagraphs`.

### 2355. One ⌘Z by an agent emptied two fields (2026-12-22)
- **Area:** Agents, driver (`type`, `fill`, `key`)
- **Symptom:** In the beta 46 play-test OpenCode typed in one field, 14 s later in another, and pressed Meta+Z once: both were empty. Antigravity did the same and only the last one was undone.
- **Root Cause:** `UndoManager` ends the step it opened by itself only after `NSApplication` has handled an event (`_handleEvent:` ends all open steps); a turn of the run loop isn't enough. An agent's keys go straight to the web view and its text through a script, so no event comes: everything it typed until the person clicked or pressed something was one step. With Antigravity the clicks on "Allow" came in between.
- **Files / Symbols:** `AgentInput.endUndoStep`, `AgentDriver.typeInto`.
- **Fix / Mitigation:** After each text it enters, the driver posts an event that does nothing; handling it ends the step. Calling `endUndoGrouping()` instead is wrong: until an event has come the manager believes its step is still open and raises on the next edit, the kind of exception that crashed Aere in lesson 2333 (six driver tests caught it). Lesson: what macOS does "per event" doesn't happen for input that never was an event; and test an agent feature without touching the app, because each click of yours repairs it.
- **Verification:** `AgentDriverE2ETests.testMetaZTakesBackOneTypedFieldAtATime` (fails without the fix).

### 2356. A finished thread nobody had looked at was "Idle" after a relaunch (2026-12-22)
- **Area:** Project page, threads panel, also of a project opened from another Mac
- **Symptom:** A thread that finished while the person was elsewhere waited under Ready for review. After Aere quit and opened again it was under Idle, without its blue dot.
- **Root Cause:** `hasUnseenFinish` lived only in the open chat. The saved chat had no word of it, so the panel gave every sleeping thread `isUnread: false`.
- **Files / Symbols:** `ProjectChatRecord.isUnseen`, `ProjectCoordinator.keepUnseen`, `AgentPaneChat.stillUnseen`, `ProjectThreadsModel.build`, `RemoteHostActions.seen`.
- **Fix / Mitigation:** The finish is kept in the thread's saved chat the moment it changes, and cleared when the thread is looked at (here or on another Mac), written to or resolved. A saved chat without the word counts as seen, so an update doesn't make every old thread new. Lesson: a group that says "you haven't seen this" is worth nothing if a restart forgets it.
- **Verification:** `AgentPaneUnitTests.testASavedThreadStaysReadyForReviewUntilItIsSeen`, `AgentPaneE2ETests.testTheCoordinatorChatAndThreadsSurviveARelaunch`, `AgentPaneE2ETests.testAThreadThatFinishedBeforeARestartIsSeenFromTheOtherMac`.

### 2357. Small things that were wrong around another Mac's projects (2026-12-22)
- **Area:** Sidebar (Tabs side's waiting card, a machine's row), the line over another Mac's project
- **Symptom:** "Answer" on the waiting card broke into "Answe" and "r". A machine's row said "press Allow there · 4…" with the number to compare cut off. With Aere closed on the other Mac the line said "Its agents may still be working." The line's button read "Open the Guide…" but was "Try Again" to VoiceOver.
- **Root Cause:** The card gave the button 8 pt less than its own size. The number stood last in a text that is cut at its end. The sentence went by "Aere tries again by itself", which is also so where Aere isn't open. A button's title was changed without its accessibility label.
- **Files / Symbols:** `ProjectAnswerCard.layout`, `BrowserWindowController.remoteMachineRows`, `RemoteProjectView`'s banner.
- **Fix / Mitigation:** `ScribbleNSButton.oneLineWidth()` is the width; the number comes first; where Aere isn't open the line says what to do there; the label follows the title. Lesson: put what a person has to compare at the start of a text that may be cut.
- **Verification:** `AgentPaneE2ETests.testTheTabsSideCountsWhatWaitsAndAnswersIt`, `AgentPaneE2ETests.testARowAndItsLineSayWhatIsTrueWhileThatMacIsAway` (both fail without the fix).

### 2358. Two tests that failed once in the release run and passed alone (2026-12-22)
- **Area:** E2E tests (miniplayer with a video in a frame; the real Wikipedia check)
- **Symptom:** "cross-origin iframe: the page went hidden: (hidden, visible)". "A real click follows the link (now …/wiki/WebKit)".
- **Root Cause:** The tests, not Aere. (1) The page's watcher starts two frames after it is asked to; the test left the tab right away, so the watcher mostly started after the tab was back and saw nothing. A frame from another site loads slower, and once the watcher was ready in time: it saw what every background tab without a playing video does. (2) Wikipedia puts in a donation banner late (in 2 of 4 loads), which pushes the article down by 620 pt; the click went to where the link had been. The first is proven (waiting for the watcher made it fail every time); the second fits what was measured, the failed run itself wasn't recorded.
- **Files / Symbols:** `testMiniplayerQASilentVideoFramesIframesAndPageVisibility`, `testWikipediaLinkBackForwardAndReload`.
- **Fix / Mitigation:** The first waits for the watcher and expects exactly one "hidden" and one "visible". The second clicks once the link has stayed put for 1.5 s. Lesson: a watcher that counts nothing also passes; wait until it runs.
- **Verification:** `tools/e2e.sh --verify` for the first; the second six times in a row.

### 2359. Two more tests that failed once with 8 workers (2026-12-22)
- **Area:** E2E tests (translation, capture)
- **Symptom:** "aere.translateButton is showing" failed 0.3 s into `testAlwaysTranslateAndTargetPersistAcrossRelaunch`. In `testSnappingIsForgivingAndReachesTheWholeWindow` ⇧⌘2 opened no picker for 10 s, on a page that had loaded.
- **Root Cause:** The first: the test pressed the button as soon as the page's language was known; the button comes in one turn later. The second: not found. It passed alone and in 23 repeats, three of them under load.
- **Files / Symbols:** `TranslationE2ETests.openCard`, `CaptureE2ETests.partAPartNearThePointerIsFoundAndHoldsSteady`.
- **Fix / Mitigation:** `openCard` waits for the button. The capture check now says the outcome, the page, the pick count and the first responder when it fails.
- **Verification:** `tools/e2e.sh --verify=20` for both. The capture one stays open.

### 2360. Four leftovers around another Mac's projects (2026-12-23)
- **Area:** Setup guide, a project of another Mac, the message box
- **Symptom:** A setup link used a second time was refused with "It doesn't know this Mac's key any more". After a Mac was removed on the other side, Try Again failed once before the guide was offered. The other Mac's thread list had no blue dot, branch or pull request. "Write to OpenCode on Workshop Mac mini behind the big lamp shelf up" stopped without dots, and the sidebar's heading too.
- **Root Cause:** The guide used the words for a Mac that was set up long ago for a link's own key, which works once. Removing a device takes its key out of `authorized_keys`, so asking again can't work for a Mac set up with a link. `RemoteThread` never carried the three. The box drew its hint at a point, with nothing to cut it at; the heading's text has attributes of its own, and those win over the label's `lineBreakMode`.
- **Files / Symbols:** `RemoteJoinGuide.showTrouble`, `RemoteTroubleText`, `RemoteThread.isUnseen/branch/pulls`, `AgentPaneComposerTextView.draw`, `ProjectSectionView.smallCaps`.
- **Fix / Mitigation:** Own words for a used link; `.removed` offers the guide where the key came from a link; the list carries what hangs under a row at home, and only the address of a pull request is taken as one; both texts are cut with dots. Lesson: an attributed string needs its own paragraph style, `lineBreakMode` on the label does nothing for it.
- **Verification:** `RemoteHostUnitTests.testAThreadsDotBranchAndPullRequestsTravel`, `.testAMacSetUpWithALinkIsSetUpAgainWithOne`, `AgentPaneE2ETests.testTheGuideConnectsTwoMacs`.

### 2361. An agent's first read of an app was the empty frame around it (2026-12-23)
- **Area:** Agent driver, page view
- **Symptom:** In the benchmark on beta 46, at least 10 of 16 runs got a page with no main part, an empty title or "Loading..." from `navigate`, and read again or slept.
- **Root Cause:** `awaitContent` looked once for loading words, right after the load ended. An app that hadn't drawn anything yet had none, so the page counted as ready, for good.
- **Files / Symbols:** `contentPending` in `AgentSnapshotScript.swift`, `AgentDriver.awaitContent`.
- **Fix / Mitigation:** The first read at an address waits until the page is quiet, has something in it and says nothing about loading, each with its own cap. The app keeps the time: a page's own timers run once a second in a tab that isn't on screen.
- **Verification:** `testReadWaitsForAPageThatFillsInAfterItLoaded`.

### 2362. `wait time 500` waited 30 seconds (2026-12-23)
- **Area:** Agent driver, waits
- **Symptom:** A benchmark script with `wait time 500`, `400` and `300` in it lost over a minute.
- **Root Cause:** The value is seconds and was cut to 30 without a word.
- **Files / Symbols:** `AgentDriver.waitTime`.
- **Fix / Mitigation:** `500ms` and `2s` work; a plain number of 100 or more is milliseconds. The reply says what was waited whenever it isn't what was written. A limit that changes what was asked for must be said.
- **Verification:** `testWaitTimeReadsMillisecondsToo`.

### 2363. Agents guessed at options they couldn't see (2026-12-23)
- **Area:** Agent driver, page view and `select`
- **Symptom:** Both booking runs on beta 46 chose "Seattle, WA (SEA)" from a list whose option is "Seattle–Tacoma, WA (SEA)" and failed.
- **Root Cause:** A list showed 12 options and "+9 more", also when the list itself was read, so there was no way to see the rest.
- **Files / Symbols:** `wholeLists` in `AgentSnapshotScript.swift`, `closestFirst` in `AgentActionScript.swift`.
- **Fix / Mitigation:** Short lists are shown whole, long ones when they are asked for. A wrong name is answered with the closest options first. (A first version took the only option with the same words; the review showed it picking 11/12 for 12/11 and "Decline insurance" for "insurance".)
- **Verification:** `testLongListsShowTheirOptionsAndNameTheClosest`.

### 2364. A question waited unseen behind the person's window (2026-12-23)
- **Area:** Agent safety, permission card
- **Symptom:** An agent's checkout question got no answer and was refused after 120 s.
- **Root Cause:** The card was drawn in the agent window, which opens behind the person's windows and never comes forward by itself.
- **Files / Symbols:** `AgentGrantPresenter.controller(for:)`, `placeAgain()`, `AereAppController.noteActiveBrowser`.
- **Fix / Mitigation:** The card comes up in the window the person is looking at and goes along when they go to another one. A checkout asked about away from its page has "Show page". Questions a page starts by itself stay with their tab.
- **Verification:** `testRealPathCardReadThenActThenPasswordRefused`.

### 2365. The agent monitor grew over the question in the Agent pane (2026-12-23)
- **Area:** Agent monitor, placement
- **Symptom:** In a play-test, Codex and Antigravity asked in the side pane whether they may use Aere; the floating monitor lay over the question's Allow and Don't allow.
- **Root Cause:** The monitor starts left of an open pane it would cover, but looked only at the size of its first card. Without a page that card is a third as tall and fitted under the window; it then grew upwards.
- **Files / Symbols:** `AgentMonitorLayout.startOrigin`, `tallestCardHeight`.
- **Fix / Mitigation:** The place is chosen for the height the card gets with a page.
- **Verification:** `testMonitorStartsBesideAnOpenAgentPaneItWouldGrowOver`.

### 2366. A redirect to the other Mac's "localhost" opened this Mac's own (2026-12-23)
- **Area:** Pages from the other Mac (Your Machines, step 4)
- **Symptom:** A page that came from the other Mac and sent on to `http://localhost:<port>` there was loaded from this Mac instead. A server that insists on its own address went round until WebKit gave up, with an empty tab.
- **Root Cause:** `followsToOtherMac` took `webView.url` as the page the redirect leads away from. When WebKit asks about a redirect, `url` is the redirect's own address already, so the page didn't count as one of the other Mac's.
- **Files / Symbols:** `WebKitTab.followsToOtherMac`, `lastAllowedAddress`.
- **Fix / Mitigation:** The tab remembers the main frame's address it let through last (a ⌘-click during a load is asked about too, and cancelled). Lesson: during a load `webView.url` is where it is going, not where it came from.
- **Verification:** `AgentPaneE2ETests.testAPageThatRunsOnTheOtherMacOpensHere`, `.testASiteThatInsistsOnItsAddressDoesNotGoRoundForEver`. On one Mac the wrong page looks right (the same server answers), so the first test asks which port the page came from.

### 2367. Small things around a Mac that was removed or set up again (2026-12-23)
- **Area:** A project of another Mac, page notices
- **Symptom:** After the other Mac removed this one, the chat still said "isn't reachable" and "You can send again when Mac mini is back", which it never would. Setting that Mac up again closed the project's page and left an empty new chat. "Copied …" lay on the Send button for four seconds.
- **Root Cause:** `RemoteChatView` knew connected or not, never why. A Mac that is set up again gets a new entry, and the page took the end of the old one for a removal. The notice stands at the bottom of the page card, where a chat has its message box.
- **Files / Symbols:** `RemoteChatView.wordsWhileAway`, `RemoteMachines.successors`, `BrowserWindowController.chatControlsOnCard`.
- **Fix / Mitigation:** Words by the reason; the page follows the new entry; the notice stands above a chat's box and cards, in this Mac's own chats too.
- **Verification:** `AgentPaneE2ETests.testARemovedDeviceIsOutAtOnce`, `.testAMacThatIsSetUpAgainKeepsItsProjectOpen`, `.testANoticeLeavesTheMessageBoxFree`.

### 2368. A page of the other Mac stayed away long after that Mac was back (2026-12-23)
- **Area:** Pages from the other Mac (Your Machines, step 4)
- **Symptom:** With the other Mac open again, reloading its page went on saying "can't be reached" for half a minute, and after a long absence it would have for up to five.
- **Root Cause:** The connection is tried again after 2, 4, 8 … 300 seconds. A reload only looked whether it was there.
- **Files / Symbols:** `RemotePages.visits`, `RemoteMachineLink.tryNow`, `WebKitTab` (the main frame's decision).
- **Fix / Mitigation:** A tab that goes to such a page asks for the connection now. Only the tab's own visits do: a page that looks for its server every second would keep `ssh` busy.
- **Verification:** `AgentPaneE2ETests.testAPageThatCantComeFromTheOtherMacSaysWhy`; found by hand with two copies in a virtual Mac.

### 2369. What Aere left behind after "Keep agents working" and the setup guide (2026-12-23)
- **Area:** Keep agents working, Your Machines guide
- **Symptom:** "Your agents are done" stayed in Notification Center after Aere was open again. A script that asked Aere to quit was refused while the guide's last page was up. In a new Aere "Add a Machine…" was grey, with a hint to another page of Settings.
- **Root Cause:** The notification was only ever posted. An `NSPanel` shown as a sheet refuses `terminate` unless it says otherwise. The guide needs agents on, and left finding that switch to the person.
- **Files / Symbols:** `KeepWorking.takeDoneNoteBack`, `RemoteGuideSheet.begin`, `RemoteJoinGuide.connect`.
- **Fix / Mitigation:** The first window after a launch or a return takes the notification back; the sheet lets Aere quit; the guide turns agents on when it connects and says so before.
- **Verification:** `AgentPaneE2ETests.testQuittingStaysForTheAgentsAndThenQuits` and `.testConnectingToAnotherMacTurnsAgentsOn`; found by hand in a virtual Mac.

### 2371. The reply to typing showed the suggestions of the word before (2026-12-23)
- **Area:** Agent driver, settle
- **Symptom:** An agent typed a name into a guest field and was shown the previous name's suggestions; one run needed four more calls to add five people.
- **Root Cause:** The quick settle ends 24 ms after an action that changed nothing. Suggestion lists wait for a pause in the typing (150 to 300 ms), then often fetch.
- **Files / Symbols:** `settleNow`, `suggests` in `AgentActionScript.swift`, `AgentActionContext.suggests`.
- **Fix / Mitigation:** After typing into a combobox or search field the page gets up to 350 ms to begin to change, and longer while it says it is loading (1.2 s at most).
- **Verification:** `testTypingWaitsForSuggestions`.

### 2372. An agent's first read of a session was always refused (2026-12-23)
- **Area:** Agent bridge, sessions
- **Symptom:** All 16 benchmark runs began with a `read` that answered `noSuchTab`; two then waited two minutes on a question about the person's own tab.
- **Root Cause:** A session has no tab until `navigate`, and agents mean the page the person has in front.
- **Files / Symbols:** `AgentSession.openUsersAddress`, `AgentSafety.quietTabs`, `AgentMCPServer.run`.
- **Fix / Mitigation:** Its address opens in a tab of the agent's own, once, where no question is needed. Whatever that load would ask about (a redirect or script that goes to a sign-in elsewhere) is refused without a card.
- **Verification:** `testTheFirstReadOpensTheUsersAddress`, `testTheFirstReadNeverAsksAboutARedirect`, `testTheFirstReadNeverAsksAboutAScriptThatLeaves`.

### 2373. Sync said "Up to date" without having asked iCloud (2026-12-23)
- **Area:** Sync
- **Symptom:** After a relaunch, or while Aere stayed in front, another Mac's changes didn't come, and the page said "Up to date". Leaving Aere and coming back brought them within a second.
- **Root Cause:** `CKSyncEngine.fetchChanges()` asks iCloud only when a push or the engine's own coming-to-the-front event told it that there is something. Otherwise it returns at once, without an error. Aere also never registered for pushes, which CloudKit doesn't do for an app.
- **Files / Symbols:** `CloudKitSyncTransport.readZone`, `SyncCenter.someTimePassed`.
- **Fix / Mitigation:** Aere reads its zone itself, with its own change token, and says "Up to date" only after a real read. It registers for pushes and asks every five minutes in front. Reading past the engine also means doing what the engine does: checking whose iCloud it is before and after, and noticing that a copy was deleted and made anew when only the token is refused (`isAnotherCopy`). The engine sends by itself right after a launch, before anything was read, so it only gets something to send inside a round that has read the zone (`isSending`). Such a copy may have the same things under other ids, so sync turns off as after any deletion, and turning it on again joins it.
- **Verification:** `testACopyMadeAnewUnnoticedTurnsSyncOffAndCanBeJoined`, and by hand against real iCloud; the pretend iCloud always answers and can't show this. CloudKit sends no push to the Mac that made the change, so two copies on one Mac can't show pushes.

### 2374. After a conflict the agreed record waited for the next look (2026-12-23)
- **Area:** Sync
- **Symptom:** Two copies renamed the same Space; the merged record went out 80 seconds later.
- **Root Cause:** The engine keeps a refused record on its list and sends it when macOS finds it convenient.
- **Files / Symbols:** `CloudKitSyncTransport.sentRecords`, `syncNow`.
- **Fix / Mitigation:** A conflict starts a round at once, at most five in a row. It runs outside the engine's own task: asking the engine for anything from inside one of its events isn't allowed.
- **Verification:** By hand against real iCloud.

### 2375. Sync turned itself off a second after it was turned on again (2026-12-23)
- **Area:** Sync
- **Symptom:** After "Delete Copy", turning sync on again on the same Mac ended with "The copy in iCloud was deleted".
- **Root Cause:** A `CKSyncEngine` without saved state is first told what happened before, the old zone's deletion included. Aere took that for a new one.
- **Files / Symbols:** `CloudKitSyncTransport.handleEvent`, `.fetchedDatabaseChanges`.
- **Fix / Mitigation:** The event only makes Aere read the zone from its start. That read says whether it is gone.
- **Verification:** By hand against real iCloud.

### 2376. Every other switch back to a tab took twice as long (2026-12-23)
- **Area:** Tab switch, WebKit
- **Symptom:** Going back and forth between two tabs, 24 of 60 switches took 100 to 165 ms; Chrome's took 52 to 78.
- **Root Cause:** The page that is left was taken out of the window. When such a page returns, WebKit blocks the app until the page's process, slowed down while hidden, has drawn it. That wait depends on "in a window", not on "visible".
- **Files / Symbols:** `WebViewHostContainerView.keepReady`, `AereWebView.isKeptReady`, `WKWebView.shownWindow`.
- **Fix / Mitigation:** The page left last stays in the window in a hidden view until something else needs the place, or a minute has passed. Everything that read `webView.window` as "on screen" or "free" reads `shownWindow`. A page with an open date picker, suggestion list, colour or validation bubble isn't kept: WebKit closes those only when the page leaves the window (found by hand, the tests don't open real pickers). Known and accepted: for that minute WebKit doesn't yet hold back a video or sound element the page adds after it was left.
- **Verification:** `MotionE2ETests.testTabSwitchGhostCrossfadesLandsAndNeverPilesUp` (the page left last stays ready); `round2.sh`, `PARTS=switch`.

### 2377. Scripts added up a part of the table (2026-12-23)
- **Area:** Agent bridge, `aere script`
- **Symptom:** In a benchmark run a script that filtered `aere.read()` found 9 invoices of 31, and another got a list of changes in place of the page. Nothing said so.
- **Root Cause:** The answer made for an agent to look at (folded lists, cut text, a diff when shorter) was also what a script computed with.
- **Files / Symbols:** `AgentStep.whole`, `AgentDriver.readWhole`, `shortForm` in `HelperScript.prelude`.
- **Fix / Mitigation:** A script's read carries everything beside the short form; the short form is only what printing it shows.
- **Verification:** `testAReadForAScriptIsWhole`, `testScriptsWorkWithTheWholePage`.
- **Lesson:** Text shortened for a reader must never be the input of a computation.

### 2378. Text mode left the tables out (2026-12-23)
- **Area:** Agent driver
- **Symptom:** `read --mode text` of a pricing page had the heading "Limits by plan" and nothing under it.
- **Root Cause:** It was the reading view's extraction, made for articles.
- **Files / Symbols:** `plainNode` in `AgentSnapshotScript.swift`, `AgentDriver.joinedSnapshot`.
- **Fix / Mitigation:** Text mode renders the same tree as every other read, without refs. It names what it left out around the main part.
- **Verification:** `testTextModeKeepsTables`.

### 2379. A password could be read as part of a label (2026-12-23)
- **Area:** Agent driver, safety
- **Symptom:** `<label><input type=checkbox> Use key <input type=password></label>` read as `checkbox "Use key hunter2"`, though the field itself said "(hidden)". Found in review; older than the change it was found in.
- **Root Cause:** An accessible name includes the value of a field that stands inside the label. Only the field's own line was masked.
- **Files / Symbols:** `getTextAlternativeInternal` in `AgentRoleUtilsScript.swift`.
- **Fix / Mitigation:** A password, card or code field adds nothing to another thing's name. The same for the rest of a long text (`read x1`): it came from `innerText`, with a one-time code typed into a `contenteditable` in it (`shownText`).
- **Verification:** `testASecretFieldInsideALabelIsNotInItsName`, `testTheRestOfATextLeavesOutASecretEditor`.
- **Lesson:** A secret has to be left out where text is gathered, not where one line is written.

### 2380. Words around a line break were read as one (2026-12-23)
- **Area:** Agent driver
- **Symptom:** `1 Main St<br>Oslo` was read as "1 Main StOslo", and a column named `Ship<br>date` as "Shipdate". Agents copied addresses wrong, and scripts didn't find the column. Found in review; as old as the page view itself.
- **Root Cause:** The page view puts words next to each other when nothing stands between them. A `<br>` was an empty element without a role, which was dropped with nothing in its place.
- **Files / Symbols:** `toAriaNode`, `generateAriaTree` in `AgentSnapshotScript.swift`.
- **Fix / Mitigation:** A `<br>` is a space in the words around it.
- **Verification:** `testRowsKeepTheirHeadersAndWordsApart`, `testTextModeKeepsTheLinesOfCode`.
- **Lesson:** Compare what a page says with what a person sees between the words too, not only with the words.

### 2381. ⌘. right after a load was allowed left the tab loading for good (2026-12-23)
- **Area:** Stop (⌘.), WebKit
- **Symptom:** `testRapidRepeatsCloseAndStopDuringAnUpgrade` failed in about half its runs, listed as unreliable since December 14: 1.8 s after the stop the tab was still loading, and no end of that load was ever reported.
- **Root Cause:** The second half of #96, read in WebKit's source. After Aere allows a load, WebKit first asks its network process (`addAllowedFirstPartyForCookies`), or starts another web process, and only then tells the page's process. A `stopLoading()` in between drops the waiting check; the answer that follows is ignored, and nothing takes back "loading". The test hit it because WebKit connects to the server before that, so "the server has a connection" didn't mean that the load had begun.
- **Files / Symbols:** `WebKitTab.stopLoading`, `allowedLoadWaitsSince`, `didStartProvisionalNavigation`, `forgetStopIfNothingLoads`.
- **Fix / Mitigation:** A stop in that moment waits for the start and stops the load there. If no start comes within 2 s, WebKit is told to stop then. The end of the page before no longer makes Aere forget a stop. Known limit, as before: a stop while a redirect to another site changes the web process can still be lost, and no callback marks that moment. Lesson: a test that fails now and then can be right about the app; compare the logs of a passing and a failing run before listing it.
- **Verification:** The same test, now stopping six tabs: when the https load is asked for, when the server has a connection and when the load has started. With the old stop it failed in all of 11 runs.

### 2382. Reload did nothing in a new tab whose first page was stopped (2026-12-23)
- **Area:** Reload (⌘R), Stop
- **Symptom:** New tab, a slow address, ⌘., then ⌘R: no request, a white page, though the address and the Reload button were there. Found by hand while testing #2381.
- **Root Cause:** Nothing had arrived in that tab, so `WKWebView.reload()` has nothing to reload.
- **Files / Symbols:** `WebKitTab.reload`.
- **Fix / Mitigation:** With no page and nothing loading, Reload loads the address the tab shows. (2026-12-24) By going to the back/forward list's current entry when that is the same address: a new load would have thrown the pages ahead away.
- **Verification:** End of `testRapidRepeatsCloseAndStopDuringAnUpgrade`.

### 2383. A long text field was cut, whatever the agent asked for (2026-12-23)
- **Area:** Agent driver, command line
- **Symptom:** A brief of 200 characters came back with 120. `read t61 full` and `inspect` cut it too, and `read main text` was answered with "Nothing on the page is called main text". Three calls for one field, in both benchmark tries of that task.
- **Root Cause:** One length for every value in every read, and the mode word was only understood without anything before it: behind a ref it was dropped without a word.
- **Files / Symbols:** `valueCap` in `AgentSnapshotScript.swift`, `AgentBridgeCLI.parse`.
- **Fix / Mitigation:** A field read by itself has all of its text, a full read and `inspect` up to 2,000 characters, editors 400 elsewhere. The mode word works behind a ref or a part of the page. `find` looks in the whole text.
- **Verification:** `testALongFieldIsReadInFull`, `testNewerActionsAndOptions`.
- **Lesson:** An argument that isn't used has to be an error or do what it says.

### 2384. A script ran in the tab the agent had left (2026-12-23)
- **Area:** Agent sessions
- **Symptom:** An agent opened a CSV in a second tab, went back to the first by its id, and its next script, without an id, ran on the CSV: "Nothing on the page is called tab Kanban". A ref from the first tab could also have hit another control that had the same number in the second.
- **Root Cause:** A call without a tab went to the newest tab. Every tab counted its refs from 1.
- **Files / Symbols:** `AgentSession.defaultTab`, `AgentDriver.refFloor(of:)`, `AgentDriver+Naming.swift`.
- **Fix / Mitigation:** It goes to the tab used or opened last. A session's tabs share one count, a ref used on the wrong tab says which one it is from, and a name that isn't found says where it was looked for.
- **Verification:** `testACallWithoutATabGoesWhereTheAgentWorksNow`, `testRefsBelongToTheirTab`.
- **Lesson:** A default has to be what the caller did last, and an error has to say what it looked at.

### 2385. A tab kept the last page's title when a file has none (2026-12-23)
- **Area:** Web engine, tab titles
- **Symptom:** After a page, a JSON or CSV address in the same tab was still called like the page, in the sidebar and in what agents read.
- **Root Cause:** WebKit gives the next address before the page is there, so when the untitled page arrived the address hadn't changed, and the title was kept as for a reload.
- **Files / Symbols:** `syncState` in `WebKitTab.swift`.
- **Fix / Mitigation:** The tab remembers which page its title is from; once another page has loaded without one, it has none. While it loads the old title stays, so nothing flickers.
- **Second part (2026-12-24, found in the play-test):** The second page of a new tab still kept the first one's name. "Can go back" turns on there while the list is already at the new page and WebKit still gives the old title, so the title was noted for the wrong page. The title a loading tab had before isn't noted any more. The first test went to a `#` address before the file, which turned "can go back" on early and hid it.
- **Verification:** `testAPageWithoutATitleDoesNotKeepTheLastOne`, `testTheSecondPageOfATabWithoutATitleDoesNotKeepTheFirstOnes`.
- **Lesson:** Keep a value together with what it is about, not with the state it was seen in.

### 2386. A name could press a longer-named button (2026-12-23)
- **Area:** Agent driver, names
- **Symptom:** `click Cancel` pressed "Cancel **09:00**" when the time was in bold, and `click Delete in main` pressed a Delete beside a table that had a row called main. Found in review, not reported.
- **Root Cause:** Words that belong to no control may be pointed at, and the search for them took any one piece of text without looking at what it is a piece of. For the words after `in`, a list next to a button counted as the button's place when one of its rows had the words.
- **Files / Symbols:** `locateOnce`, `homeFor`, `closestIn` in `AgentSnapshotScript.swift`.
- **Fix / Mitigation:** Text inside something that acts counts only when it is the whole name, or the first line of a link or a choice. A row's words don't stand for what is outside the row.
- **Verification:** `testAPartOfALabelIsNotTheThing`, `testShorterNamesAndPartsOfThePage`.
- **Lesson:** Every way a name is looked up needs the same rule. The strict one was in place for controls, and the fallback behind it had none.

### 2390. A late answer could have met another question of the same agent (2026-12-23)
- **Area:** Agents' questions, Your Machines
- **Symptom:** None seen; found while planning the iPhone app. A question's id was `perm-1`, `perm-2` … and began again with every start of the agent.
- **Root Cause:** The home Mac compares an answer with the chat, the question's id and the option's id. After a restart of the agent all three can be the same for a new question, so an answer pressed on another device before that could allow something else.
- **Files / Symbols:** `ACPClient`, `CodexAppServerClient` (`askRun`), `RemoteHostActions`.
- **Fix / Mitigation:** `perm-<run>-<number>`, with a random run. Lesson: an id that leaves the process has to be unique beyond it.
- **Verification:** By reading; the case was not reproduced and has no test of its own.

### 2391. The iPhone's SSH line died after a while, or crashed (2026-12-23)
- **Area:** iPhone app, `PhoneSSHPipe`
- **Symptom:** Against a real OpenSSH server the line ended at every change of session keys, and once ended the program with "Fatal access conflict".
- **Root Cause:** swift-nio-ssh asks for the host key again at each change of keys; the code took the second time for another machine that came too late. And it opened the channel from inside that very question, while the handler was still working.
- **Files / Symbols:** `PhoneSSHPipe.met`, `phone/SSHTest`.
- **Fix / Mitigation:** The same machine with the same key may answer again; the channel is opened in the next round of the event loop. Lesson: a fake pipe finds neither, only a real server that changes keys early (`RekeyLimit`).
- **Verification:** `phone/SSHTest/run.sh` with a change of keys every megabyte.

### 2392. On Linux a program that had ended was waited for without end (2026-12-24)
- **Area:** Linux host, starting programs
- **Symptom:** With `eval "$(ssh-agent -s)"` in a start-up file Aere on a Linux machine found no agents, and nothing written to it was answered. Of six threads started together one now and then stayed on "Starting…".
- **Root Cause:** Foundation's `Process` on Linux learns of the end through a socket that the child gets a copy of, and so does everything the child leaves running or that is started meanwhile. `waitUntilExit` returns when the last of them is gone, also after a timeout. A second trap beside it: after `dispatchMain()` the main actor runs on Dispatch's threads, which have nearly every signal blocked, and a child started there keeps that, so SIGTERM did nothing.
- **Files / Symbols:** `aere_spawn` in `linux/Sources/CAereLinux`, `HostRun.runNow`, `AgentChatProcess.start`.
- **Fix / Mitigation:** Programs are started with fork and exec in C: every other file closed, no signal blocked, an own process group. Aere waits for that one program, takes the output that is there, and ends the group after the time limit.
- **Verification:** `HostSafetyTests.testAStartUpFileThatLeavesAProgramRunning`, `.testAStartUpFileThatNeverEndsHoldsNothingUpForLong`, `.testAnAgentStartsWithNoSignalBlockedAndNoFileOfAeres`, `.testSixThreadsStartedTogetherAllWork`.

### 2393. Six digits both Macs show could be tried out unseen (2026-12-24)
- **Symptom:** None seen; found by reading. A machine between two Macs that are being connected could make both show the same six digits.
- **Root Cause:** The Mac that asks sends a hash first and shows its random bytes last, so it knows the digits before the host asks its person. It could leave there and begin again, about a million times in minutes on a fast network, until the digits were the ones the first Mac showed. All limits counted questions to the person, and an abandoned handshake was none.
- **Files / Symbols:** `RemoteHost.mayTry`, `RemoteHost.proved`, `RemoteHostConnection.receive`.
- **Fix / Mitigation:** What counts is the moment the host gives its random bytes to a Mac it doesn't know: five in five minutes, over all lines and keys (first ten, but someone who begins with both Macs has the product of both counts: found in review). One that wasn't counted is never asked about. With short codes the limit belongs where a guess can be checked, not where somebody notices it.
- **Verification:** `AgentPaneE2ETests.testTheNumberCantBeTriedOut`, `.testAMacThatIsRemovedWithTheNumberInHandIsNotAskedAbout`.

### 2394. A Mac would have stopped answering after 64 connections (2026-12-24)
- **Symptom:** None seen; found by reading. After some minutes with the Your Machines page open elsewhere, a Mac would answer nobody until Aere was opened again.
- **Root Cause:** `NWListener.newConnectionLimit` isn't how many connections there may be at once. It counts down with each one that comes in, and at zero the listener takes no more.
- **Files / Symbols:** `RemoteDirectCenter.listener`, `RemoteDirectCenter.take`.
- **Fix / Mitigation:** No limit there. `take` keeps at most 32 lines of machines that haven't said who they are, and for one more another goes, a silent one first. Each may ask eight things.
- **Verification:** `RemoteConnectUnitTests.testItGoesOnListeningAfterManyConnections`, `AgentPaneE2ETests.testSilentLinesKeepNobodyOut`, `.testAStrangerMayAskOnlySoMuch`.

### 2395. A step of an agent's batch could press the button of another row (2026-12-24)
- **Symptom:** None seen; found by reading. In a list that reuses its rows, "Delete Ann" twice in one batch would delete the person below as well.
- **Root Cause:** Every name in a batch is looked up before the first step. The element found then stays the same one when the page draws another row into it.
- **Files / Symbols:** `AgentSession+Naming.naming`, `AgentDriver+Naming`.
- **Fix / Mitigation:** Before each later step the name must still fit the element that was found; if not, the batch stops there and says so. A second element of the same name stops nothing.
- **Verification:** `AgentBridgeE2ETests.testABatchNeverActsOnARowThatChangedUnderIt`.

### 2396. A name only one Mac had given was lost when that Mac joined sync (2026-12-24)
- **Symptom:** None reported; found by reading. "Keep everything from both" dropped a tab's name or a Space's icon when iCloud had the same tab or Space without one.
- **Root Cause:** For two matched things iCloud's version won as a whole, also where it had nothing to say.
- **Files / Symbols:** `SyncLedger.match(_:with:addingOwn:)`, `SyncJoin.match`.
- **Fix / Mitigation:** With "keep both", a name or icon iCloud doesn't have is taken from this Mac and sent. Not for a thing that is matched by its id: there it may have been taken away on the other Mac. (For one matched by its address that can't be told: the name comes back.)
- **Verification:** `SyncMacsUnitTests.testNamesAndIconsOnlyThisMacGaveAreKeptWhenItJoins`.

### 2397. An older chat clicked right after launch opened an empty new one (2026-12-24)
- **Area:** Agents side, saved chats
- **Symptom:** Aere just opened, a web page showing: a click on an older chat brought up "What should we work on?".
- **Root Cause:** Aere still looked for the agents. `recentPicked` found none for the chat and returned without a word; the pane, open and without a chat, then started a new one.
- **Files / Symbols:** `AgentPaneController.chatOnItsWay`, `openWhenAgentsAreKnown`, `recentPicked`.
- **Fix / Mitigation:** The click waits for the agents, on the chat's own page. An agent that isn't set up is said.
- **Verification:** `testAnOlderChatClickedRightAfterALaunchOpensOnceTheAgentsAreKnown`, `testAnOlderChatOnItsWayGivesWayToANewOneAndSaysWhenItsAgentIsGone`.

### 2398. A Sketchbook sliding in hid the page that was leaving (2026-12-24)
- **Area:** Space switch
- **Symptom:** From a Space with a web page to one with a Sketchbook: the page was gone at once, only the Sketchbook slid.
- **Root Cause:** The board fills the rectangle AppKit asks it to draw with paper. Since macOS 14 a view isn't clipped to its bounds unless it says so, and that rectangle can be larger.
- **Files / Symbols:** `EaselCanvasView.init`, `WebViewHostContainerView.previewPane`.
- **Fix / Mitigation:** The canvas and the push's pane set `clipsToBounds`.
- **Verification:** `testSpaceSwitchShowsNothingPoppingIn` looks at the leaving page halfway.

### 2399. A plan was approved without being shown (2026-12-24)
- **Area:** Agent pane, permission card
- **Symptom:** Claude Code's "Approve Plan" card had three lines of raw Markdown. The rest of the plan was nowhere: the tooltip ends at 4,000 characters. Antigravity's plan wasn't in the chat at all, only a link to its file, which does nothing in Aere.
- **Root Cause:** A call's input was one short text for every kind of call: cut at 4 KB before anything looked at it, so a longer plan wasn't even whole JSON. And each agent presents a plan its own way (m18-agent-pane.md, "A plan to approve").
- **Files / Symbols:** `AgentChatToolCall.plan`, `ACPClient.merged`, `ACPClient.showWrittenPlan`, `AgentPaneApprovalPlanView`, `RemoteTool.takePlanFromDetail`.
- **Fix / Mitigation:** The plan has its own field from the protocol to the card, on another Mac, an iPhone and from a Linux machine too.
- **Verification:** `testAPlanToApproveArrivesWhole`, `testAPlanWrittenIntoAFileIsPartOfTheAnswer`, `testCodexsFinishedPlanIsPartOfTheAnswer`, `AgentPanePlanCardUnitTests`, `testAPlanStandsWholeOnItsCard`, `testAThreadsPlanIsApprovedWhereItCanBeRead`, `PhoneAskTests.testAPlanIsShownAsAPlan`, `HostTests.testAPlanIsApprovedWhereAllOfItIs`.
- **Lesson:** What a person answers must be there in full. A cap that is right for a log line is wrong for a question.

### 2400. A small change in a long file couldn't be allowed from another device (2026-12-24)
- **Area:** Agents' questions, iPhone app
- **Symptom:** An agent wanted to change one line of a long file. The iPhone said that part of it is missing and offered no Allow.
- **Root Cause:** ACP sends the whole file before and after. Aere kept the first 16 K characters of both, so a change further down wasn't in what it kept, in its own chat either.
- **Files / Symbols:** `AgentChatDiff.fitting`, `ACPClient.diffs`.
- **Fix / Mitigation:** Of files that are too long, only the lines that change are kept, with three around them. Lesson: cut what is the same first, and only then by length.
- **Verification:** `testALongFileKeepsThePartThatChanges`.

### 2401. Agents' keys ended up in logs (2026-12-24)
- **Area:** Agent bridge, Connect
- **Symptom:** Twice in one day a key that lets an agent use Aere was printed into an agent's log: once while comparing `~/.claude.json` with a copy, once by opening the skill's `aere` command.
- **Root Cause:** Connect wrote the key itself into the agents' settings files and skills. Agents open those files all the time, and whatever they read stands in their log.
- **Files / Symbols:** `AgentKeyFile`, `AgentConnector.keyFile(for:via:)`, `renewKey(for:)`, `renewSkillKey(for:)`, `AgentConnectRepair`, `HelperSocket.takeClientToken`.
- **Fix / Mitigation:** The key is alone in a file of Aere's own; settings and skills hold only its path. Keys from before are replaced at launch, so a printed one stops working at the launch after (m18-agent-bridge.md, "Keys in files of their own").
- **Verification:** `AgentKeyFileUnitTests`, `testAKeyInAFileIsTheAgentsKey`.
- **Lesson:** "Never print this file" is a rule someone forgets. Keep the secret out of files that people and agents read for other reasons. And a change nobody pressed for must change only what it is about: the first version wrote whole entries again, which would have dropped a person's own settings and cut off open agents.

### 2402. An agent ignored the person's choice because of where Aere wrote it (2026-12-24)
- **Area:** Agent projects, Codex
- **Symptom:** With "Answer your other projects" on, Codex still asked the person before every answer (0 of 6).
- **Root Cause:** The skill said that an agent's message is never the person's OK and named no exception. With that fixed Codex still wanted "an authorization line supplied by Aere itself": Aere's line came inside the other project's message, where it can't be told from a forged one.
- **Files / Symbols:** `ProjectAnswers`, `ProjectMCPTools.coordinatorNote(answers:)`, `AgentPaneChat.sentText`, `withoutTakenBackAnswer`, `ProjectSkill`.
- **Fix / Mitigation:** While the switch is on, a Codex coordinator's role note says in one sentence that Aere writes that line and what it allows. The note allows nothing alone, so switching off counts from the next message.
- **Verification:** Real Codex in Auto: 6 of 8 answered by itself with the switch on, 0 of 3 with it off; it still asked before a delete and a password. `testThePersonLetsProjectsAnswerWithoutAskingFirst`, `testOnlyThePersonsSwitchAllowsAnswers`.
- **Lesson:** When an agent asks, read what it says it is following before rewording. A permission counts only from a place the agent can tell from other agents' text. Check a permission's off as carefully as its on: messages still waiting had kept the old line.

### 2411. "Couldn't update" the first time, fine the second (2026-12-24)
- **Area:** Updates
- **Symptom:** Check for Updates said "An error occurred in retrieving update information". Pressed again it worked.
- **Root Cause:** One failed request ended the check. The message was Sparkle's outer error, which reads the same for every cause, and nothing wrote down the inner one, so the cause of that day is not known.
- **Files / Symbols:** `AereUpdateCenter.showFailure`, `runRetry`, `isRetryCancelled`, `message(for:)`, `AereUpdater`.
- **Fix / Mitigation:** A check somebody asked for tries once more by itself before it says anything. The card says what went wrong (no connection, no answer, a bad answer), and the innermost error's domain and code go to the log.
- **Verification:** `UpdateFailureUnitTests`.
- **Lesson:** Show and log the innermost error, not the wrapper's. Between a retry and its start there is a moment that belongs to neither: a cancel pressed there must still count.

### 2412. A file that couldn't be read deleted tabs' names on the other Mac (2026-12-24)
- **Area:** Sync
- **Symptom:** The names given to pinned tabs could disappear on every Mac when one Mac couldn't read its file of names. A tab pinned again after 30 days arrived without a name or address elsewhere. A search keyword's address went to iCloud with the user name and password in it.
- **Root Cause:** Sync finds changes by comparing. "I have none" and "I couldn't read mine" looked the same, and so did "unchanged here" and "iCloud has forgotten it". Pinned tabs' addresses were cleaned of sign-ins, keywords' weren't.
- **Files / Symbols:** `TabTitleCenter.profilesWithLostNames`, `SyncCenter.askForLostNames`, `SyncLedger.lost(_:of:ids:)`, `SyncLedger.observe`, `SyncChoices.withoutSignIn`.
- **Fix / Mitigation:** Names that couldn't be read are asked for from iCloud, and the unreadable file is kept beside the new one. A thing that comes back says all its words again. A keyword's sign-in stays on its Mac.
- **Verification:** `SyncRulesUnitTests`, `SyncMacsUnitTests`.
- **Lesson:** Where changes are found by comparing, a failed read must be its own answer, never an empty value: an empty value deletes.

### 2413. A failed Move to Applications could leave no Aere (2026-12-24)
- **Area:** Install
- **Symptom:** The older Aere was in the Trash and the new one not in its place, when the last step failed.
- **Root Cause:** The older app went to the Trash first. Taking it back from there isn't certain: macOS may refuse an app the Trash folder.
- **Files / Symbols:** `InstallMover.copy`.
- **Fix / Mitigation:** The older app waits in a hidden folder beside its place, goes to the Trash only once the new one is there, and goes back when anything fails.
- **Verification:** `testTheOlderAppComesBackWhenTheSwapFails`.
- **Lesson:** Replace by renaming within one folder and throw away last. The first fix, taking the app back out of the Trash, counted on a step that may not be allowed.

### 2414. One rule in a filter list could freeze Aere (2026-12-24)
- **Area:** Content blocking
- **Symptom:** A regular expression in a filter list, met by the wrong address, kept the main thread busy for minutes (EX-5 of the security audit).
- **Root Cause:** `NSRegularExpression` tries every way to match and has no time limit of its own.
- **Files / Symbols:** `FilterRegexCache.matches(_:_:limit:)`, `FilterLists`, `ScriptletCatalog`, `RemoveParamEngine`.
- **Fix / Mitigation:** A match gets 20 ms (`reportProgress`), a pattern 2,000 characters. One that took too long isn't tried again until Aere restarts, and counts as no match (a scriptlet's path pattern as a match, like a broken one).
- **Verification:** `FilterRegexCacheUnitTests`.
- **Lesson:** A pattern from outside needs a limit where it runs, not where it is read.

### 2415. A chat's agent could get another profile's logins (2026-12-24)
- **Area:** Agent pane, profiles
- **Symptom:** A thread woken, or a chat reopened, forked, given to another agent or started again, while the window showed a Space of another profile: its agent browsed with that profile's logins.
- **Root Cause:** A chat took its profile from what the window showed at that moment. The first fix covered project chats and saved chats only; the review found the three other ways a chat goes on from another.
- **Files / Symbols:** `AgentPaneController.startChat(profileID:)`, `AgentChatProfiles`, `AgentSessionManager.openSession(for:homeWindow:profileID:)`.
- **Fix / Mitigation:** The profile belongs to the chat: its project's, the one kept for it (`AgentChatProfiles`), or that of the chat it goes on from. Only a new chat takes the window's. When the profile is gone, the agent gets no logins.
- **Verification:** `testAChatsSessionUsesItsOwnProfileWhateverTheWindowShows`, `testSwitchingAgentMidChatStartsANewChatWithASummary`, `testCodexForkOpensTheCopyAsAChatOfItsOwn`, `testTryAgainKeepsTheChatsOwnSettings`.
- **Lesson:** What decides whose data is used is passed along from the start, never looked up from what happens to be on screen. After such a fix, list every caller.

### 2416. Nothing could be dropped into a pinned folder (2026-12-24)
- **Area:** Sidebar, drag and drop
- **Symptom:** The mark was drawn one row below the pointer, and what was dropped on a pinned folder landed under the next row.
- **Root Cause:** The pointer's place in the list was compared with the rows' frames in their section. Both were the same until the Tabs | Agents switch moved the section down. Today had its own conversion and stayed right.
- **Files / Symbols:** `SidebarView.dropTarget(atWindowPoint:)`.
- **Fix / Mitigation:** The pinned rows are compared with the pointer's place in `pinnedSection`.
- **Verification:** `testADropInPinnedLandsWhereThePointerIsBelowTheSwitch`; found by hand with a real drag.
- **Lesson:** A point and a frame are compared only in the same view's coordinates, also where the two views happen to start at the same place. Moving a container is a reason to look for who reads its children's frames.

### 2420. A ring that says "looking" stood still (2026-12-24)
- **Area:** Loading marks (Settings, agent pane), both iPhone apps
- **Symptom:** "Looking for your other machines…" on the Mac, and the iPhone's waiting pages, looked frozen.
- **Root Cause:** Mac: `AgentPaneSpinnerView` asked for Reduce Motion once, when it came into its window, and then drew a still ring. It stayed still after the setting was off again, also when Settings was closed and reopened, because the window keeps its page. iPhone: the waiting pages were drawn without any motion, and the "Sending" ring stopped under Reduce Motion.
- **Files / Symbols:** `AgentPaneSpinnerView.updateMotion`, `FirstRunScene.isWaiting`, `FirstRunDrawing`, `UntangledLine`, `SlipView`, `SentView`.
- **Fix / Mitigation:** With less motion the ring fades slowly in place; it follows both settings (macOS' and Aere's) while it is on screen, and nothing runs in a window nobody can see. On the iPhone the drawing's line runs and the title's cursor blinks while the app waits; under Reduce Motion only the cursor does.
- **Verification:** Mac: `AgentPaneSpinnerUnitTests`, and pictures of the ring in a virtual Mac before and after the fix. The iPhone pages were watched in the simulator; they have no automatic test.
- **Lesson:** Reduce Motion means less motion, not none: whatever says "working" must still change. A view that reads a setting must also listen to it. Measure before fixing: the first guess (Core Animation dropping the animation of a closed window) was wrong in all nine tries.

### 2424. Older agent chats were gone from Aere (2026-12-24)
- **Area:** Agents side of the sidebar, chats outside projects
- **Symptom:** Chats listed about a dozen chats and nothing led to older ones. A 9th open chat was refused with a page of text.
- **Root Cause:** Two limits meant for small things became the product's: the pane's "Recent" list kept 12 records (a project's threads took places too), and the sidebar was drawn from it. The 8 chats of a window limited running programs by limiting chats.
- **Files / Symbols:** `AgentPaneRecentChats`, `ProjectSpaces.savedChats`, `ProjectSectionView.fillChats`, `AgentPaneController.makeRoom`.
- **Fix / Mitigation:** The list keeps 1,000 plain chats by when they were last used, with threads counted apart. Rows are made as they come into view. Past 8 running agents the oldest idle chat rests; no chat is refused.
- **Verification:** `testEveryChatIsListedHoweverOldAndNoneOfAProject`, `testOneMoreChatJustOpensAndTheOldestIdleOneSleeps`, `testSavedChatsAreKeptByWhenTheyWereUsedAndThreadsPushNoneOut`.
- **Lesson:** Limit what costs something (a running program, a view), not what the person has. Never tell them to tidy up for a limit Aere can handle itself.

### 2425. Chat rows stayed lit while the long list scrolled (2026-12-24)
- **Area:** Agents side of the sidebar, Chats
- **Symptom:** After scrolling, up to five rows kept their hover outline. A chat from last December showed "19 Dec".
- **Root Cause:** 2348 again: `AgentsSideRowView` replaced its tracking area on each update instead of using `refreshHoverArea`. With 12 rows nobody scrolled far enough to see it.
- **Files / Symbols:** `AgentsSideRowView.updateTrackingAreas`, `AgentsSideRowView.ago`.
- **Fix / Mitigation:** The row uses `refreshHoverArea`. From a year on the date is "Dec 2025".
- **Verification:** `testAChatRowKeepsItsHoverAreaWhileTheListScrolls`, `testAChatOverAYearOldShowsItsYear`, and a real scroll through 60 chats.
- **Lesson:** Hover in a list is only tested once the list scrolls under a still pointer.

### 2426. The chat list went back to its top after Tabs and back (2026-12-24)
- **Area:** Agents side of the sidebar, Chats
- **Symptom:** Scrolled far down the chats, ⌘J to Tabs and ⌘J back showed the list's top.
- **Root Cause:** Both sides share one scroll view. The shorter Tabs list pulled it up, and nothing remembered where the chats were. `SidebarView.apply` also scrolled to the selected tab's row while that row was hidden on the Agents side.
- **Files / Symbols:** `SidebarView.apply`, `listPlace(for:)`, `scrollList(to:)`.
- **Fix / Mitigation:** Each side's place is kept while the Space stays the same, and only the Tabs side scrolls to the selected tab. Another Space's chats start at the top.
- **Verification:** `testTheChatListKeepsItsPlaceWhileTabsAreInFront`.
- **Lesson:** Two lists in one scroll view need a place each.

### 2427. A Space on its Agents side showed a web page (2026-12-24)
- **Area:** Agents side, switching Spaces, reopening Aere
- **Symptom:** With no project open, switching to a Space on its Agents side showed its web page beside the list of chats, and no chat was lit.
- **Root Cause:** Only a Space with a project open brought its page up on arrival (`showProjectPageSoon`, 2026-12-16). Plain chats were left out, and nothing remembered which chat a Space had shown.
- **Files / Symbols:** `BrowserWindowController.showAgentsPageSoon`, `showsAgentsPage`; `AgentPaneController.openAsDesk(for:)`, `deskChat(in:)`.
- **Fix / Mitigation:** Each window remembers the plain chat every Space had on its Agents side and shows it on arrival, else a new chat. A chat that was beside a page comes back there afterwards. An agent's own window is left alone. Found by hand in beta 51: ⌘J with the pane closed still showed the chat of the Space before (`opensOwnChat(in:)`), a link from another app left the sidebar on Agents, a slide without a picture let the chat pop in (`fadeInContent`), ⌘W brought up another Space's chat (`nextChat`), a chat that came along beside a page took the place of the Space's own, and × left the sidebar on Agents. A chat now knows the Space it was last used in (`AgentPaneChat.usedInSpace`). After beta 51: a chat beside a page also counts as its Space's last one when the Space is switched with the pane open (`noteOwnChat`), not only when the pane is closed.
- **Verification:** `testASpaceOnItsAgentsSideShowsItsLastChat`, `testASpaceNewToItsAgentsSideShowsANewChat`, `testAChatBesideAPageComesBackAfterAnotherSpacesAgentsSide`, `testCommandJShowsTheSpacesOwnChat`, `testClosingAChatNeverBringsAnotherSpacesChat`, `testAChatThatComesUpByItselfStaysItsOwnSpaces`, `testAChatBesideAPageIsItsSpacesLastOneWhenTheSpaceIsLeft`, `testCommandJLeavesAChatThatCameAlongBesideThePage`, `testClosingTheChatThatFillsTheWindowShowsTheTabsSide`, `testALinkOpenedInASpaceOnItsAgentsSideShowsThePage`, `testALinkFromAnotherAppOpenedInASpaceOnItsAgentsSideShowsThePage`.
- **Lesson:** When a page comes up by itself for projects, ask what the same place shows without one.

### 2428. Back to a dark site showed it white (2026-12-24)
- **Area:** Light and dark pages, back and forward
- **Symptom:** With Aere in Light, one site was set to dark. After a visit to another site, Back showed it white. The other way round, a page left dark could come back dark in Light.
- **Root Cause:** WebKit keeps a page in its history cache as it was last drawn. Adaptive Dark Mode is a switch of the web view: turned off for the next site and on again for the way back, it changes while the page isn't there, and the page isn't drawn again for it.
- **Files / Symbols:** `PageLook.didCommit`, `PageLook.State.switchedAdaptive`.
- **Fix / Mitigation:** When a back or forward page commits in a tab whose switch has changed since it had a page, the switch goes to and fro once more. Other tabs are left alone, so they can't flash.
- **Verification:** `testBackForwardAndHibernationRestoreTheLookOfEachSite`; both directions by hand in a virtual Mac.
- **Lesson:** A setting of the web view changed during a navigation reaches the page that leaves, not the one that comes back from the cache. Apply it again once that page is there (see also 1190).

### 2429. A chat was called what was typed, and worked in a folder nobody picked (2026-12-25)
- **Area:** Agent chats: header, new chat box, sidebar
- **Symptom:** The title was the whole prompt, cut. The header said "folder · ready", and a new chat silently used the folder picked for an earlier one, with nothing to press to change it.
- **Root Cause:** Agents' own titles arrived (ACP's `session_info_update`) and were dropped as unknown. The last folder was applied to every new chat, and its picker was two levels down in the + menu. Without a folder the agent's files went to a temporary folder that was deleted with every close.
- **Files / Symbols:** `ACPClient.sessionUpdate`, `AgentChatTitle`, `AgentPaneFolderLine`, `AgentPaneController.forgetPickedFolder`, `AgentChatFolders`.
- **Fix / Mitigation:** The best name wins: the person's, the agent's, the on-device model's, the first words. The folder is under the message box, empty until one is picked. The header has only the name. Files of a chat without a folder stay until it is deleted.
- **Verification:** `AgentChatTitleUnitTests`, `testACPAgentsNameTheirChats`, `testTheHeaderIsOneRowAndALongNameGivesWay`, `testTheFolderLineIsUnderTheMessageBox`, `testTheAgentsTitleNamesTheChat`.
- **Lesson:** Log what a protocol sends that Aere doesn't read; something people ask for may already be there. What decides where an agent writes is never set silently: show it where the message is written, and let the person choose.

### 2430. A Mac in the list that couldn't be pressed (2026-12-24)
- **Area:** Settings ▸ Your Machines
- **Symptom:** The Mac mini was listed "On your Tailscale" with a picture of an iMac and no button. The person asked how to connect. The same sentence stood in the row and under it.
- **Root Cause:** Tailscale lists every Mac, and Aere there didn't answer: older than beta 48, or its page closed. The row told the person to walk over and open a page instead of doing what it could. The kind of a Mac that hasn't spoken was "unknown", drawn as an iMac.
- **Files / Symbols:** `RemoteNearbyFinder.Found`, `RemotePairing.State.waits`, `RemotePairing.look`, `RemoteMachineKind(named:)`, `RemoteDirectCenter.wanted`, `RemoteSSH.tailscaleOwn`.
- **Fix / Mitigation:** Every Mac in the list has Connect. Where Aere doesn't answer, one line says to open it there, and Connect goes on by itself. An Aere that is open answers the person's own machines on Tailscale without the page, and the question comes up in its window. The picture follows the name until the Mac says what it is.
- **Verification:** `testConnectWaitsForAereToBeOpenedThere`, `testAnOwnMacOnTailscaleIsAskedAboutWithoutThePage`, `testAnOwnMacCantAskOverAndOverWithoutThePage`, `testOnlyAnOwnMacHearsTheNameWithoutThePage`, `testWhichMachinesOnTailscaleAreThePersonsOwn`, `testWhatAMachineLooksLikeByItsName`.
- **Lesson:** What is listed can be pressed. If it isn't ready, the press says what is missing and waits for it.

### 2431. Chats were missing in Aere Agents on the iPhone (2026-12-25)
- **Area:** Aere Agents for iPhone, Your Machines
- **Symptom:** Connected to a Mac, the app listed projects only. The chats outside projects, for many people all they have, weren't there, and nothing said so.
- **Root Cause:** Never built: the Mac left them out of what it sends a phone, and the app ignored them. The docs said so, the app didn't. A chat not open on the Mac also came as a title without its messages, on another Mac too.
- **Files / Symbols:** `RemoteHostConnection.show`, `RemoteProjects.leaveOutChats`, `RemoteHostChats.plain`, `RemoteHostProjects.open`, `PhoneLink.plainChats`, `PhoneLink.startChat`.
- **Fix / Mitigation:** The Mac sends them, afterwards only what changed. A look at a sleeping chat opens it there. The phone can start one. The app knows a Mac that is too old to say (nil) from one without chats (empty).
- **Verification:** `testThePhoneHasTheChatsOutsideProjectsAndStartsNewOnes`, `testChatsOutsideProjects`, `testAnOlderMacSaysNoChats`, `testANewChatIsThereAtOnce`, `testANewChatThatDidntStart`, `testAChatThatStartedThoughTheAnswerGotLost`, `testTheNextMessageStartsAChatThatDidntStart`, `testAPhoneHearsOnlyWhatChangedInTheChats`, `testALookFromThePhoneChangesNothingHere`.
- **Lesson:** A part that is left out on purpose has to be said where the person looks for it, not in the docs.

### 2432. A video closed in full screen lay over every site afterwards (2026-12-24)
- **Area:** Page card, a video's own full screen
- **Symptom:** Full-screen video, ⌘W: the tab was gone, but a still picture of its page lay over every site in that window and took every click. ⌘Q and opening Aere again didn't help.
- **Root Cause:** While a page is in full screen WebKit keeps a picture of it in the card (`WKFullScreenPlaceholderView`) and takes it away a moment after the page is back. Since the first fix (2026-12-14) the closed page is told to leave full screen first; WebKit then says it is out at once, before it has put anything back, and Aere closed the page 30 ms after ⌘W. WebKit never got to its picture, and the card puts every new page under what is already there. ⌘Q with "Stay reachable" on only puts the windows away (`KeepWorking`), so the same card came back. The first fix's test had the picture standing in the card at its end and never looked.
- **Files / Symbols:** `TabPaneView.removeStandIns`, `TabPaneView.syncContent`, `WebKitTab.startObserving`, `AereAppController.pageMayBeFree`.
- **Fix / Mitigation:** When a pane shows something else, any view in it that isn't Aere's own goes. Choosing the tab of a page still in full screen (⌘T leads back to the window) no longer pulls the page out of WebKit's window: it ends full screen as Esc does, and the window it was chosen in last takes it when full screen ends. Aere's own back swipe stays the only one after full screen: WebKit's was on again, because WebKit and not `attach` had put the page back (`didAddSubview`).
- **Verification:** `MediaE2ETests.testClosingATabInVideoFullscreenLetsItLeaveFullscreenFirst`, `testSwitchingTabsDuringVideoFullscreenLeavesNothingOverThePage`; reproduced with real full screen on the Mac mini before the fix.
- **Lesson:** Where another framework puts its own views into ours, clean up after it; don't count on its way back. And "quit and open again" isn't a fresh start while Aere stays for its agents.

### 2440. A reopened chat could stay in a mode that never asks (2026-12-24)
- **Area:** Agent pane, chats opened again or woken from rest
- **Symptom:** A chat last used in "Bypass permissions" came back in it with nobody picking it, and a first message could run in it.
- **Root Cause:** Claude Code restores the mode by itself, and its first list of settings after a reopen can leave the modes out. Aere set the chat's mode once, on the first list. The restored mode was also stored as the agent's default, so the fallback was the same mode.
- **Files / Symbols:** `AgentPaneChat.applyRememberedOptions(knownMode:)`, `modeComesLater`, `waitForPicks`, `AgentPaneOptionsMemory.remember`.
- **Fix / Mitigation:** The mode is set on the first list that has modes, and a message waits up to 5 s for that list. A reopened chat's list never drops the modes known before, and a mode that never asks is never stored as a default.
- **Verification:** `testAReopenedChatNeverComesBackInBypass…` (five cases), `testAReopenedChatIsInItsModeWhenTheModesComeLater`, `testAReopenedChatsModeNeverBecomesTheAgentsDefault`.
- **Lesson:** "The first time it lists" is not "the first time it lists this". A fallback must not be read from what the thing it guards against has just written.

### 2441. An old click paid for an ad's file (2026-12-24)
- **Area:** Downloads a page starts by itself
- **Symptom:** A file could start without a question long after the person's last click on the page.
- **Root Cause:** A press counted until something spent it, and a page that goes on by itself passed it to the next one without end.
- **Files / Symbols:** `PageDownloadStarts.pressCounts`, `pressedAt`.
- **Fix / Mitigation:** A press counts for a minute, and a page that only passes it on keeps the old time.
- **Verification:** `testAnOldPressPaysForNothing`, `testAPageThatReloadsItselfGetsNoNewMinute`.
- **Lesson:** Whatever a press allows needs an end, and handing it on must not start its time again.

### 2442. Clear History left what agents had visited (2026-12-24)
- **Area:** Clear Browsing Data, Forget This Site
- **Symptom:** Pages opened by agents stayed in history and in the backups.
- **Root Cause:** They belong to the hidden Agent profile, and clearing took only the window's.
- **Files / Symbols:** `Workspace.profilesToClearHistory(with:)`, `BackupCenter.clearHistory(_:of:)`.
- **Fix / Mitigation:** Clearing covers both profiles, also in backups. Other profiles keep theirs.
- **Verification:** `testClearingHistoryTakesThePagesAgentsVisited`.
- **Lesson:** A hidden profile has no window to clear it from: every "clear" must name it.

### 2443. A frame that went on to another site was read as the old one (2026-12-24)
- **Area:** Agent driver, frames the person didn't allow
- **Symptom:** Found by reading, never seen: a read could return the text of a frame from a site that isn't allowed.
- **Root Cause:** The driver checked the origin in the frame's hello, then called into the frame. WebKit runs the call in whatever document the frame holds by then.
- **Files / Symbols:** `AgentDriver.callAgent`.
- **Fix / Mitigation:** For an allowed child frame the script itself compares `self.origin` with the allowed ones before anything else, and answers that the frame has gone.
- **Verification:** `testAFrameThatWentOnToAnotherSiteIsNotReadAsTheOldOne`.
- **Lesson:** Check where a call lands in the call itself, not beside it.

### 2444. `select` could set a card's end date, and strict mode went on without its list (2026-12-24)
- **Area:** Agent safety
- **Symptom:** Found by reading, never seen: an agent could fill in `<input type="date" autocomplete="cc-exp">` or a `cc-exp-year` dropdown, and a step ran unprotected when WebKit refused strict mode's list. A site removed in Settings stayed in that list.
- **Root Cause:** Only `type` and `fill` asked what kind of field it is. The list's failure was noted for tests and otherwise dropped.
- **Files / Symbols:** `AgentDriver.doSelect`, `AgentSafety.authorize`, `followStrictSettingOrStop`, `removeStoredGrant`, `kindOf` in `AgentTargetScript`.
- **Fix / Mitigation:** `select` asks too, in the policy and right before it writes. Without a list the step is refused. A date with a day in it that only says "expires" (a passport) isn't a card field any more.
- **Verification:** `testSelectNeverSetsACardsEndDate`, `testStrictModeBlocksThirdPartyRequestsExceptGrantedOrigins`.
- **Lesson:** A rule about what may be written belongs to every tool that writes. A protection that can't start must stop the work, not the protection.

### 2445. An agent said it can't show a photo in the chat, and it was right (2026-12-25)
- **Area:** Agent chats
- **Symptom:** Asked for a product's picture, Antigravity answered "I can't display product photos directly in this chat".
- **Root Cause:** Answers were drawn as text only, on purpose (a web picture's address can carry the chat to its owner), and both chat clients read only the text of what agents hand over: pictures and sounds in answers, in tools' results and Codex's own pictures were dropped without a word.
- **Files / Symbols:** `AgentChatMedia`, `AgentPaneMediaDesk`, `AgentPaneMediaText`, `AgentPaneMediaView`.
- **Fix / Mitigation:** Chats show pictures, videos and sounds. What loads by itself is decided by who could learn something from it, the rest waits for a press (`docs/features/chat-media.md`).
- **Verification:** `AgentPaneMediaUnitTests`, `testPaneShowsThePicturesAndSoundsOfAnAnswer`.
- **Lesson:** Content a client can't show must be seen in a log or a test. Dropped silently, it looks like the agent's limit.

### 2446. A slow page was closed without "Leave this page?" (2026-12-25)
- **Area:** Closing tabs, Delete, closing a window, quitting
- **Symptom:** A page with something typed in it could close without its question when it was slow to answer (a heavy editor, a busy Mac), and even after Stay. ⌘W closed it unasked while ⌘R was asking or the page's own alert was up. Probably also why `testDeleteAsksEachPageOnce` failed once: its folder was gone before the second page had asked.
- **Root Cause:** WebKit waits 50 ms after `_tryClose` and then calls `webViewDidClose`, just as when the page agreed; it starts those 50 ms again when the question is answered, whatever the answer. Aere took that for the page's yes, or for the page closing itself, so its own 3 s never counted. ⌘W didn't join a question that was already up, and a page behind its own alert can't answer.
- **Files / Symbols:** `WebKitTab.closeRequestDidSucceed`, `whenPageHasAnswered`, `BrowserWindowController.requestCloseTab`.
- **Fix / Mitigation:** On a page the person used, Aere sends it an empty script first. The page takes that up after its handlers, so when it answers it has asked or never will. A hung page still goes after 3 s.
- **Verification:** `testDeleteAsksEachPageOnce` (its first four scenarios).
- **Lesson:** A callback that says "yes" may also mean "no answer". Look up what the engine does when its own time runs out.

### 2447. No model or mode to pick on the iPhone, for any agent (2026-12-25)
- **Area:** Aere Agents, picking what a new chat starts with
- **Symptom:** On a Mac that was just set up, the phone listed all four agents and nothing to pick for any of them.
- **Root Cause:** Aere knows an agent's models and modes only from the last chat with it (`AgentPaneOptionsMemory`). At the Mac nobody notices, because a new chat there starts its agent at once. A phone starts it with the first message, so it got empty lists.
- **Files / Symbols:** `RemoteHostOptions.askAgents`, `RemoteOptions.isComing`, `PhoneLink.looksForOptions`.
- **Fix / Mitigation:** When a phone connects, the Mac starts each agent it has no list of models of, out of sight, and closes it again. The review added: a phone waits for a look at the agents that runs already, no window is needed, an agent found signed out stays in the lists, and nothing is started that would ask for Touch ID.
- **Verification:** `testAPhoneHasWhatAnAgentOffersBeforeItsFirstChatHere`, `testWhatAnAgentOffersMayStillBeComing`.
- **Lesson:** Try a feature on a Mac where nobody has used it yet. Every Mac it was tried on before had a chat behind it.

### 2449. A git project counted as a plain folder while macOS asked about Documents (2026-12-25)
- **Area:** Agent chats, "Own copy" of a git project
- **Symptom:** With macOS's question about the Documents folder open, a project picked for a chat lost its choice "Own copy" / "Your files". A chat started then would have worked in the project itself.
- **Root Cause:** `AgentWorktrees.kind(of:)` took every failure of `git rev-parse` for "no git project", also a git that had to wait 10 s or wasn't let in.
- **Files / Symbols:** `AgentWorktrees.kind(of:)`, `projectTop(of:)`.
- **Fix / Mitigation:** When git fails, a folder with a `.git` in it or above it stays a project. Making its own copy then fails where the person sees it.
- **Verification:** `testAProjectGitCantReadIsNoPlainFolder`.
- **Lesson:** "It failed" isn't "no". Where the wrong answer lets an agent into the real files, a failure takes the careful side. And a hand test never searches for or picks folders that may be the person's: this one picked theirs and froze the Mac with the question.

### 2450. After a switch the new agent knew only a short summary (2026-12-25)
- **Area:** Agent chats, Switch agent, Hand to, a coordinator's new agent
- **Symptom:** The new agent knew the first request and the last answer. It asked again for what had been said in between, and what one agent had saved about the person, the next one didn't know.
- **Root Cause:** A session's history and a harness's memories stay in that harness's own folder. Aere kept the transcript but gave the new agent only a note cut from it, and a chat outside projects had no memory of Aere's at all.
- **Files / Symbols:** `EarlierChats`, `EarlierChatTool`, `ChatMemory`, `BrowserWindowController.handOffNote`.
- **Fix / Mitigation:** Aere keeps the earlier chats for the one that carries on, which looks things up in them with a tool. Chats outside projects share a memory, one for each profile (`docs/features/earlier-chat-and-memory.md`).
- **Verification:** `EarlierChatUnitTests`, `ChatMemoryUnitTests`, `AgentPaneE2ETests+EarlierChat`.
- **Lesson:** What belongs to the person is kept by Aere, never only by a harness. For anything new, ask what is left of it when the next chat runs another agent.

### 2451. "Search" was drawn over "Model" on the iPhone (2026-12-25)
- **Area:** Aere Agents, the card over the message box
- **Symptom:** With more than nine models to pick, the search field lay on top of the back button and the page's name. A folder with more than nine others in it had the same.
- **Root Cause:** `SetupCard.head` was a `@ViewBuilder` with two views in it, and `.onGeometryChange` was put on it. That makes one layer of the two instead of leaving them to the `VStack` around it. It also kept the last height when there was nothing in it.
- **Files / Symbols:** `SetupCard.head`.
- **Fix / Mitigation:** The head is a stack of its own, and one row: beside the back button stands the search field ("Search models") or the page's name.
- **Also found there:** the card leapt when the keyboard went (its frame had the changing height of the room; now a fixed one, with `geometryGroup()`), ran off the top on a phone on its side, and "Auto" stood there twice after a switch to another agent at large text (`ViewThatFits` brought a candidate back as wide as its old text; now it's made anew).
- **Verification:** By hand in simulators with twelve models and twelve folders. The app's practice Mac has short lists only, so nobody had seen it.
- **Lesson:** A builder that can hold more than one view gets a stack before a modifier that measures it. Try every list also with more in it than the practice data has.

### 2452. A newer Claude Code never reached a Mac that already had one (2026-12-25)
- **Area:** Agent chats, Claude Code, models
- **Symptom:** Opus 5.6 wasn't in the model list days after it came out, on the Mac and in Aere Agents. The docs said that Aere's copy "moves with Aere's own updates".
- **Root Cause:** The models come from the Claude Code inside Aere's own copy of `claude-agent-acp`. Aere's updates only changed the version a *new* install would get: the installer ran when there was no copy, or on a press of Update. So every Mac kept the version it had on its first day.
- **Files / Symbols:** `AgentAdapterCopies`, `AgentAdapterInstaller.installClaude`, `AgentPaneLauncher.keepClaudeCodeCurrent`, `HostAgents.keepAdapterCurrent`.
- **Fix / Mitigation:** 0.119.2 (Claude Code 2.1.355). Each version has its own folder; a newer one is downloaded beside the one in use, has to start once, and is taken by the next chat. A running chat keeps its files.
- **Verification:** `AgentAdapterCopiesUnitTests`, `testAnOlderClaudeCopyMovesOnByItself`, `testABrokenClaudeCodeLeavesTheOldOneInPlace`.
- **Lesson:** Changing a pinned version updates nobody by itself. For anything Aere downloads, test the Mac that already has the old one, not only the empty one.

### 2453. Pulling a page down on the iPhone seemed to do nothing (2026-12-25)
- **Area:** Aere Browser for iPhone, pages
- **Symptom:** "I can't swipe down from any page and refresh." The code had a `UIRefreshControl` on every page.
- **Root Cause:** iOS's control works, but only after about 300 points of finger, more than a third of the screen (measured on a simulated iPhone 18 Pro, the same on an empty scroll view). Until then only a faint grey wheel says that something is there, and behind the page's own color it can't be seen.
- **Files / Symbols:** `PagePull`, `PhonePull`, `TabPage.panned`, `TabPage.goesOnAbove`.
- **Fix / Mitigation:** Aere's own pull: a line that bends, curls and turns red after about 150 points, with a light tap. The scroll view is kept at the page's beginning and WebKit's view only drawn lower: with iOS's rubber, what a site pins to the top stayed up there under the line, and its scripts heard of every point.
- **Verification:** `PullTests` for the motion; every kind of `tools/phone-pages/pull.html`, Wikipedia and GitHub in the iPhone and Duo simulators, filmed and looked at frame by frame. Not on a real phone.
- **Lesson:** A system control that is there isn't one that can be found. Try a gesture the way a person makes it, with a short pull, before calling it done.

### 2454. The setup came back right after a Mac was connected on the iPhone (2026-12-26)
- **Area:** Aere Agents, first run
- **Symptom:** Last Mac taken off, Connect Another Mac, its code pasted, Allow on both: "You’re connected", then "Found" another Mac nearby. Not This One led to "Can’t see your Mac?". After a restart the phone was connected.
- **Root Cause:** Two setups. Taking the last Mac off starts the first run, which nobody sees because Your Macs lies over it. It opened on its second page, where it was left some time before (`firstRun.place`; concluded from the code, not seen), and found the neighbor there. When a Mac was added on the page above, it ended only if it still stood at its very first page.
- **Files / Symbols:** `AgentsFirstRun.look`, `PhoneFirstRun.isOvertaken`.
- **Fix / Mitigation:** The first run is over, whatever its page, once there is a Mac that it didn't connect itself.
- **Verification:** `testAMacConnectedOnAnotherPageEndsTheFirstRun`, `testTheFirstRunsOwnMacDoesntEndIt`. `AgentsFirstRun.look` itself has no test.
- **Lesson:** A page that starts by itself can start under another one. End it by what is true (a Mac is there), not by the page it happens to show.

### 2455. The start page's logo popped in between two empty Spaces (2026-12-26)
- **Area:** Space slide, start page
- **Symptom:** From one empty Space to another a blank card came in, and the logo popped up after landing. The same for any first slide to an empty Space made before the neighbours were warmed. A swipe held for two seconds brought the start page in without its logo.
- **Root Cause:** A window has one start page, and the leaving side was showing it. The claim never built a missing one, though landing then did. The logo's round ran on during a held swipe, into the empty moment before it draws itself again.
- **Files / Symbols:** `WebViewHostContainerView.startPageForPush`, `spareStartPage`, `coverCardForLanding`; `AereBrowserMarkView.isSlidingIn`.
- **Fix / Mitigation:** A spare start page comes in and stays; the one that left is the next spare. It is built in the claim when warming hasn't yet. The logo stands finished until the slide lands.
- **Verification:** `NoPopIn.emptySpaces` in `SpaceSwitchE2ETests`.
- **Lesson:** Anything that comes in with a gesture has to look right for as long as fingers hold it, not only for the length of the animation.

### 2456. "Needs you" lay in a box over the agent card's own line (2026-12-26)
- **Area:** Agent monitor (floating card)
- **Symptom:** While an agent without a tab asked to open a site, a second box with "Needs you: allow …?" lay inside its small card, with the first letters of "Opening …" sticking out beside it. The red loop around the card began with a straight stub past its corner.
- **Root Cause:** The note card is made to lie over the agent's page. A card without a page put it over the caption, which stayed visible, and the note is only as wide as its text. The loop's start took `ScribblePen.jitter` for 0...1; it is -1...1, so with this seed the loop began before the top edge's start.
- **Files / Symbols:** `AgentMonitorCardView.message(for:)`, `AgentAttentionOverlayView.showsNote`, `AgentAttentionStrokeView.scribbledRing`.
- **Fix / Mitigation:** Without a page there is no note card: the caption line itself says what is needed, or why it failed. The loop starts on the top edge.
- **Verification:** `testMonitorCardWithoutATabSaysWhatItNeedsInItsOwnLine`, `testTheRedLoopStaysCloseToTheCard`.
- **Lesson:** Something drawn to cover one thing needs its own look where that thing is missing; moving it over the next thing makes two texts in one place.

### 2457. A call lay over the buttons beside the clock on an iPhone Duo (2026-12-26)
- **Area:** Aere Agents, the strip at the side of an iPhone Duo
- **Symptom:** During a call, closed and upright, the call, the clock and the Wi-Fi ring lay over the page's buttons, which could hardly be pressed.
- **Root Cause:** The app worked out itself where the clock's part ends, from `reservedRegions(kind: .occlusion)`. A part higher than half of the screen's width counted as something else (a guard for a turning iPhone), and with a call it is that high: the buttons went to the top, under it. On its side with the camera at the bottom the same code missed that part altogether.
- **Files / Symbols:** `StripBar`, `FindsStripBar`, `ShellMarks.inStrip`.
- **Fix / Mitigation:** The buttons stand in iOS's own layout guide for such bars, `layoutGuide(for: .bar(onEdge:extent:))`, and move with it.
- **Verification:** By hand in a simulated iPhone Duo with a Live Activity that makes the clock's part grow. Not on a real phone.
- **Lesson:** Where iOS has a layout guide for a place, use it. A number worked out from safe areas and reserved regions holds only for the cases that somebody measured.

### 2458. The pointer came and went over the miniplayer (2026-12-26)
- **Area:** Miniplayer (picture in picture)
- **Symptom:** Moving the pointer onto the miniplayer hid it, moving on showed it, resting hid it again after 1.2 s, and so did a two-finger click.
- **Root Cause:** It was built so (#965): the pointer was hidden for entering, for a dwell and for any gesture event, also `.mayBegin`, which two resting fingers send. Only one thing needs it hidden: the panel moving under two fingers, where the pointer travels with it (#1080).
- **Files / Symbols:** `MiniplayerCursorAutoHide`, `MiniplayerPanel.applyTwoFingerDelta`, `cancelSnapAnimation`.
- **Fix / Mitigation:** It is hidden from the moment two fingers have travelled 3 pt until the panel has settled. A shaking two-finger click no longer nudges the panel either.
- **Verification:** `testMiniplayerPointerHidesOnlyWhileTwoFingersMoveThePanel`.
- **Lesson:** Hide the pointer for what the person does, not for where it is. `.mayBegin`, and `.began` with a point of travel, are not yet a move.

### 2459. The Macs used from elsewhere never got an update (2026-12-26)
- **Area:** Updates, Stay reachable
- **Symptom:** None reported; found while working out updates from the phone. On a Mac with Stay reachable on and a device allowed, a downloaded update waited for good. After Later nothing could start it but a real quit, and after a page's Stay the card said "Updating Aere…" for the rest of the session.
- **Root Cause:** Sparkle installs at a quit, and ⌘Q there only puts Aere away. `later()` threw away the only way to install, `retryTerminatingApplication` was ignored, and `willInstallUpdateOnQuit` returning true stops Sparkle from looking for anything newer.
- **Files / Symbols:** `AereUpdateCenter.waitingOffer`, `quitWasRefused`, `QuietUpdate`, `OpensAtLogin`, `KeepWorking.comesUpAway`.
- **Fix / Mitigation:** The update is kept until it is installed, and Aere restarts for it by itself when nobody would notice. After a restart of the Mac it opens at login.
- **Verification:** `QuietUpdateUnitTests`, the quit case in `PageSafetyE2ETests`.
- **Lesson:** A feature that keeps an app from quitting takes along everything that waits for a quit. Look for those when adding one.

### 2460. A note was called "Untitled Note" after the next start (2026-12-26)
- **Area:** Notes, sidebar
- **Symptom:** Aere was force-quit while a note was being written. At the next start its row said "Untitled Note", though the text was there and the iPhone had the right name.
- **Root Cause:** The row follows the first line as it is typed, in memory only (`noteTitleChanged`). The save half a second later compared the row with the text, found them the same and left the row's title out. It reached the disk only when something else saved the row.
- **Files / Symbols:** `Workspace.noteTitleChanged`, `updateNote`, `noteTitlesUnsaved`.
- **Fix / Mitigation:** The workspace remembers which titles aren't saved yet. At the start, and when it comes back from the tabs put away, a note's row takes its name from the note, so rows that lost theirs before get it back. A note whose text can't be read keeps the name its row has.
- **Verification:** `ItemDeletionUnitTests`: `testANotesNameIsSavedWithItsText`, `testANoteThatLostItsNameGetsItBack`, `testANoteThatCantBeReadKeepsItsName`.
- **Lesson:** "Has it changed?" must be asked against what was saved, never against what is on the screen.

### 2461. A locked private page could still be read by a screen reader on the iPhone (2026-12-26)
- **Area:** Aere Browser for iPhone, private tabs
- **Symptom:** With the private tabs locked and covered, a test tool still found the page's text. Nobody reported it, and it was never in a released build.
- **Root Cause:** The cover is a window of its own. SwiftUI's `.isModal` trait on what is in it says nothing about the windows below, so their elements stayed in reach.
- **Files / Symbols:** `BrowserModel.coverPrivate`, `uncoverPrivate`, `unread`.
- **Fix / Mitigation:** The cover's window is modal itself, and the windows under it hide their elements until it goes.
  The review also found that the cover stays behind with a scene iOS took away in the background: coming back lays a new one over the new scene (`cameBackToPrivate`).
  The keyboard lies over every window too: it stayed on the lock, wrote on in the page and offered its last word. A locked cover ends all writing now (`endWriting`), also what a page's box or a late field begins under it, and the search field takes the keyboard back after unlocking.
- **Verification:** The same test tool, by hand in the simulator. VoiceOver isn't in the simulator, and a scene that goes away wasn't tried.
- **Lesson:** What is covered isn't hidden. Whatever locks something must also take it from the accessibility tree and put the keyboard away.

### 2462. A saved tab kept more than its list of pages (2026-12-26)
- **Area:** Persistence / WebKit, on the Mac and the iPhone
- **Symptom:** None reported; found while going through what Aere keeps in plain text. The database, its backups and the phone's files held what forms had sent.
- **Root Cause:** `WKWebView.interactionState` was saved as WebKit gives it. For each page behind Back it holds the scroll position, what was typed into fields, and the body of the request that made the page.
- **Files / Symbols:** `SavedTabState`, `AereStore.saveInteractionState`, `archive`, `cleanSavedTabs`, `BackupFiles.cleanSavedTabs`, `PhoneStore.keepPlace`, `cleanOldPlaces`.
- **Fix / Mitigation:** What goes to disk is written again without sent forms, on the Mac also without typed text (it stays in memory while Aere runs). What was saved before is cleaned: the database in the background after the first start of each version (an older one may have written meanwhile), the backups when that found something, the phone's files once.
- **Verification:** `SavedTabStateUnitTests` with WebKit's own states, `testWhatTabsSavedOfFormsGoes`, `SavedTabStateTests` in the iPhone package.
- **Lesson:** Before an opaque value from a framework goes to disk, look at what is in it. "Where the tab was" can be everything the person did there.

### 2463. Cancel on the way to a Mac that was connected already took the connection away (2026-12-27)
- **Area:** Your Machines
- **Symptom:** Found by reading. Somebody who pressed Connect for a Mac that is known here already, and then Cancel, was forgotten on that Mac. Beside it: Don't Allow for a device that had been allowed before left it in the list.
- **Root Cause:** Cancel was written for a Mac nobody knew before the press: then both sides forget it. Don't Allow was written for a device that isn't in the list.
- **Files / Symbols:** `RemotePairing.leave`, `RemoteHost.answer`.
- **Fix / Mitigation:** Only what this press began is undone. Don't Allow takes a known device off the list; a question nobody answered doesn't. The rules for new devices are written down in `docs/features/your-machines.md`.
- **Verification:** `testCancelLeavesAKnownMacAsItWas`, `testDontAllowEndsWhatWasAllowedBefore`, `testOnlyAnAnswerTakesADeviceOffTheList`, `testAMacThatIsConnectedFromHereIsNotAskedAboutAnyMore`.
- **Lesson:** Undoing a step needs to know what was there before it.

### 2465. YouTube emptied the battery in the dark (2026-12-27)
- **Area:** Power, video
- **Symptom:** The battery drained much faster while YouTube played. Power tests had found nothing.
- **Root Cause:** Not the video. YouTube's dark page draws a glow around the player: a 40 px blur over two small canvases, one fading in over the other 15 times a second. The window server computes the blur again for each step, which costs more than decoding and showing 4K at 60 frames.
- **Files / Symbols:** `VideoGlow`.
- **Fix / Mitigation:** Aere blurs the small picture once and paints the fade itself, in 25 steps instead of 75 (`docs/features/video-power.md`).
- **Verification:** `testTheGlowAroundAVideoLooksTheSameWithoutItsBlur`; chip power on YouTube's real page, on the Mac mini: the glow costs 0.14 W instead of 0.79.
- **Lesson:** Measure the page people use, in the look they use it in: the tests had played YouTube's bare embed, which has no glow. And switch parts off one by one before believing a suspect; the 120 Hz setting, the favourite, was innocent. The first version of the fix read YouTube's canvases, which are locked; its test page had drawn its own colours. A copy of a page must copy what the page isn't allowed to do, too.

### 2466. Moving WebKit's folder, and what keeps other programs out of it (2026-12-27)
- **Area:** Persistence / WebKit / signing
- **Symptom:** None reported. The database and WebKit's folder lay outside what macOS guards for an app.
- **Root Cause:** An app without the sandbox gets no protection for `Application Support` or `~/Library/WebKit/<bundle id>`. WebKit has no public way to name another folder.
- **Files / Symbols:** `ProtectedStorage`, `AereLaunchOptions.protectedRoot`, `tools/sync-signing.py`, `tools/make-aere-browser-dmg.sh`.
- **Fix / Mitigation:** A release keeps them in its app group container. WebKit's folder is moved whole and leaves a link, which WebKit and its processes follow. A folder and its link change places in one step (`renamex_np` with `RENAME_SWAP`), so an older Aere never finds nothing and starts anew.
- **Verification:** `ProtectedStorageUnitTests`. In a virtual Mac with macOS 27.3 and System Integrity Protection on: an unrelated app, a LaunchAgent, Terminal and `sudo` were all refused, by the new and the old paths, also after a restart; Aere, a changed build of it and beta 53 (same team) got in without a question.
- **Lesson:** Test a protection of macOS' with System Integrity Protection on; the usual test image has it off. And look at what a read returned, not at whether a question came: macOS refused all of these without asking.

### 2467. Codex's commands seemed to run for ever (2026-12-27)
- **Area:** Agent pane, Codex
- **Symptom:** In a long turn every command had a turning ring, 16 minutes on, while Aere's own steps between them had ended.
- **Root Cause:** Aere took a command as running until Codex sent its `item/completed`. On the Mac mini Codex 0.179.0 sends that late when the login shell leaves a process behind that holds the output: after the next step, or after the turn. Upstream reports know ends that never come (openai/codex #64531). Which of these it was in the reported chat isn't known.
- **Files / Symbols:** `CodexAppServerClient.commandStarted`, `checkCommands`, `AgentPaneChat.updateEarlierTool`.
- **Fix / Mitigation:** Aere asks Codex which commands still run and ends the others. One that really runs keeps its ring. An end that comes in a later turn goes to the step's own row.
- **Verification:** `testACommandThatNeverSaysItEndedIsEndedWhenCodexNoLongerRunsIt`, `testACodexThatCantSayWhatRunsIsLeftAlone`, `testAStepThatEndsInALaterTurnEndsWhereItStands`.
- **Lesson:** "It hasn't said it ended" isn't "it runs". Where the other side can be asked, ask.

### 2468. Codex's links stood there as typed (2026-12-27)
- **Area:** Agent pane, Markdown, on the Mac and the iPhone
- **Symptom:** `[Open the mockup](</Users/…/Application Support/…/index.html>)` showed with its brackets and its whole path.
- **Root Cause:** `escapingHTML` writes `\<` for every `<`, so an address in angle brackets was none any more. Paths were no links at all. A bare `<https://…>` kept its brackets, and the link took the ">" along (`…/docs%3E`).
- **Files / Symbols:** `AgentPaneMarkdownAddress`, `AereInlineRefs.filePath`, `AgentPaneController.showFile`, `ArtifactRender.linkParts`, `PhoneText.markdown`, `AgentPaneMarkdownStyle.escapingHTML`.
- **Fix / Mitigation:** Such addresses are spelled out before the text is read, also while it streams. A file of an artifact opens the artifact in Aere; any other is shown in Finder, never opened. The iPhone opens artifacts only.
- **Verification:** `AgentPaneInlineLinksUnitTests`, `AgentPaneStreamingMarkdownUnitTests`, `PhoneProjectSetupTests`.
- **Lesson:** Each agent writes its own Markdown. Try a new agent's real answers, not only the forms the others use.

### 2469. Every "Thinking" line went on turning (2026-12-27)
- **Area:** Agent pane, Aere Agents
- **Symptom:** A coordinator started three threads: three lines read "Thinking" with a turning ring, each thread's card had a wave, and "Working" moved below them.
- **Root Cause:** A row of steps stopped only when answer text came or the turn ended. A card or a note below it left it running.
- **Files / Symbols:** `AgentPaneChat.appendEntry`, `updateEarlierTool`, `HostChat.append`, `settleRows`, `PhoneText.shown`, `CardView.state`.
- **Fix / Mitigation:** A row with something below it stops once none of its steps runs, on the Mac and the Linux host, and in the iPhone app for Macs with an older Aere. A thread's card in a chat no longer moves; the lists show who works.
- **Verification:** `testOnlyTheNewestStepListRuns`, `testOnlyTheNewestStepsTurn`, `testStepsAboveACardRunOnlyAsLongAsTheyDo`.
- **Lesson:** Count what moves at once on a screen in a long turn, not in a chat with one step.

### 2470. A step nobody had allowed looked as if it ran, or had failed (2026-12-27)
- **Area:** Agent pane, projects, Aere Agents
- **Symptom:** While its permission card waited, a command read "Running a command" with a turning ring. After "Don't allow" it read "Couldn't run a command" in red and counted as failed. A thread that had asked the person something read "finished without a report" in the coordinator's chat, right by its waiting question.
- **Root Cause:** Agents know four states of a step (waiting to start, running, done, failed) and use them for these too. Only Aere knows that the person was asked and what they said. A question of `ask_person` holds no turn, so its thread's turn ends while it waits.
- **Files / Symbols:** `AgentChatToolCall.permission`, `AgentPaneChat.notePermission`, `AgentPaneToolText`, `RemoteTool.permission`, `HostChat.notePermission`, `PhoneText.line`, `ProjectInbox.turnEnded`, `HostChat.endTurn`.
- **Fix / Mitigation:** The step keeps how its permission stands: "Waiting to run the tests" with nothing turning, "Didn't run the tests" in the usual colour. One that an agent calls done after a no still reads as done. Codex doesn't say which step its approval of an MCP call is for: it is the only open one of that server, or none. No "finished" line while the thread's question waits; the coordinator hears "ended its turn. It is waiting for the person to answer a question.", and the turn after the answer is told as usual, or the end itself if the person skipped the questions.
- **Verification:** `testAStepKnowsHowItsPermissionStands`, `testAStepSaysHowItsPermissionStands` (Mac and iPhone), `testCodexApprovalsBecomePermissionRequests`, `testAThreadWhoseQuestionStillWaitsIsNotCalledFinished` (Mac and Linux), `testAThreadsQuestionIsAnsweredOnTheCoordinatorsCard`.
- **Lesson:** An agent's word for a state isn't always the person's. What Aere knows better, it says itself.

### 2471. Switching between Tabs and Agents took a second with a long chat (2026-12-27)
- **Area:** Agent chats
- **Symptom:** Sanskar: going from Tabs to Agents and back "gets really slow" with a busy or long chat. Measured with 130 questions: Aere stood still for 1.0 s on the way there and 0.65 s on the way back; with 3 questions 0.08 and 0.06 s.
- **Root Cause:** The chat's view is thrown away on leaving and made again on coming back, and the transcript made a view for every message, also those far out of sight. Leaving set `isInTab` to false first, which drew the whole chat again in the style beside a page just before it went. AppKit then took as long again to lay out and free all those views.
- **Files / Symbols:** `AgentPaneTranscriptView.makeNear`, `AgentPaneWaitingRow`, `AgentPaneController.dismissView`.
- **Fix / Mitigation:** Only the rows near what is in view are made, the others when the reader comes near them. What goes isn't drawn again. `docs/features/long-chats.md`.
- **Verification:** `AgentPaneLongChatUnitTests`.
- **Lesson:** Measure with a chat as long as real ones get. Markdown and text layout looked like the cause and were a small part; the number of views was the cause.

### 2472. The working threads' marks stood still after a look at a tab (2026-12-27)
- **Area:** Project page, Core Animation
- **Symptom:** Back on a project's page after a while with a video in a tab, the small wave beside each working thread was frozen.
- **Root Cause:** Core Animation drops a layer's animations when its view leaves the window. A row of the threads list started its wave only when it was set up, and a list with nothing new isn't set up again on return. In the reported picture both waves stand exactly where the loop starts, so the animation was gone, not paused.
- **Files / Symbols:** `InkFeedView`, `ProjectThreadsRowView`, `ArtifactTrailView`, `AgentNamingPen`.
- **Fix / Mitigation:** `InkFeedView` holds the wave and starts it whenever it can be seen: back in a window, unhidden, the window uncovered. Otherwise nothing runs. The naming pen and an artifact's making card, which had their own copies of this, use it too.
- **Verification:** `testATrailRunsOnlyWhereItCanBeSeen`, `testAWorkingThreadStillMovesWhenItsListComesBack`.
- **Lesson:** An endless animation belongs to the view being seen, not to the moment its content was set.

### 2473. A chat read further up moved on every trip to Tabs and back (2026-12-27)
- **Area:** Agent pane, long chats
- **Symptom:** With a chat open beside a page and scrolled up, each trip to the Agents side and back left the text some six questions further up. Before #2471 it jumped to the chat's end.
- **Root Cause:** The same view goes from beside the page to the whole window. A change of its width kept the words at the top in place, but the change of its look right before (`AgentPaneTranscriptView.style`) made every row higher or lower and left the scroll position as it was.
- **Files / Symbols:** `AgentPaneTranscriptView.style`, `readingPlace`, `scroll(to:)`.
- **Fix / Mitigation:** The change of look holds the same place as the change of width. An answer drawn in another look has new views, so the place also knows which part of the answer it is in. A place that is held comes before following the end.
- **Verification:** `testTripsBetweenAPageAndTheAgentsSideKeepWhatIsRead`, `testATripKeepsTheWordsInALongAnswerWithCode`, `testATripFromJustAboveTheEndComesBackThere`; found by hand with 130 questions.
- **Lesson:** Whatever gives rows another height keeps the reader's place, not only a new width.

### 2474. The iPhone showed a coordinator's chat as a pile of cards (2026-12-27)
- **Area:** Aere Agents
- **Symptom:** Every thread's whole report stood as a card in the coordinator's chat, each started thread had a box, and a thread's chat showed what the coordinator wrote to it. On the Mac the same chat is easy to read.
- **Root Cause:** The Mac's rules for what shares a line, what folds and what stays out live in its AppKit rows. The phone drew each entry by itself.
- **Files / Symbols:** `PhoneChatRow.rows`, `PhoneNoteLine`, `NoteLine`, `ChatView.standing`.
- **Fix / Mitigation:** The rules are in the phone's Kit, without any drawing, and have the Mac's cases as tests.
- **Verification:** `PhoneChatRowsTests`.
- **Lesson:** Parity is not the same entries, it is the same page. Put both apps' screens of one real chat beside each other.

### 2475. DigitalOcean looked like the way to sign in to OpenCode, and a signed-in OpenCode still said "Sign in…" (2026-12-27)
- **Area:** Settings ▸ AI Agents, the sign-in sheet
- **Symptom:** The sheet's black button, the one Return presses, was DigitalOcean; OpenCode's own account was sixth. After signing in, the row still offered "Sign in…", didn't say which account it had and had no way to sign out.
- **Root Cause:** The providers were sorted by name and the first button was always the primary one. The row never asked OpenCode for its accounts.
- **Files / Symbols:** `OpenCodeIntegration.isBefore`, `AgentSignInSheetController.openCodePrimary`, `OpenCodeAccountsView`, `AgentPaneSignInMemory.heard`.
- **Fix / Mitigation:** OpenCode's own account is first and the only one that can be primary. The row lists the accounts, each with Sign Out…, and asks again whenever Settings comes to the front.
- **Verification:** `testOpenCodesOwnAccountComesFirstAndIsTheOnlyOneThatCanLookPicked`, `testOpenCodeSignsOneAccountOut`, `testSignedInSomewhereElse`, `testOpenCodeAddsAnAccountFromItsReadyRow`.
- **Lesson:** A primary button is a recommendation: it goes to the answer we'd give, never to whatever sorts first. A state that another program can change is asked for when its window comes to the front.

### 2476. A message written under a question left the question waiting (2026-12-27)
- **Area:** Agent pane, question cards
- **Symptom:** Sanskar answered OpenCode's question by writing a normal message in the box. The card stayed until it was skipped, and the skip then sent the agent another message ("They skipped the question without answering.").
- **Root Cause:** The message box and the card knew nothing of each other. The box stays under an `ask_person` question, and under any question when something was being written, but what was sent from it was only a message.
- **Files / Symbols:** `AgentPaneChat.questionForMessage`, `closeQuestion`, `answerNote`; `AgentPaneController.sendFromComposer`; `RemoteHostActions.write`; `HostChat.hear`.
- **Fix / Mitigation:** What is written under a question is its answer, once. Rules and exceptions: `docs/features/coordinator-inbox.md`, Cards.
- **Verification:** `testAMessageUnderAnAskPersonQuestionIsTheOnlyAnswer`, `testAMessageUnderCodexsQuestionGoesBackInItsForm`, `testAMessageUnderAQuestionThatHoldsTheTurnAnswersIt`, `testWhatAMessageDoesNotAnswer`, `testAMessageUnderAskPersonsCardAnswersIt` (Mac), `testAMessageUnderAQuestionIsItsAnswer` (Linux).
- **Lesson:** Two places to write on one screen are one conversation to the person. Whatever is asked there can be answered in either.

### 2477. Opening the marketplace crashed Aere, only in a released build (2026-12-29)
- **Area:** Swift concurrency, Release builds
- **Symptom:** Issues #451 and #454: `__cxa_pure_virtual`, or a bad access in `swift::TaskGroup::offer`, on a background thread with no frame of Aere's in it. Every test passed. An optimized `main` crashed in 3 of 5 fresh starts, with both stacks.
- **Root Cause:** Swift 6.4.4 with `-O`. A task group's child returned a tuple from both its `do` and its `catch`, with the same value first (`(path, .success(…))`, `(path, .failure(…))`). The optimizer dropped the store of `path` where nothing was thrown. A tuple whose `String` is empty memory reads as nil, which is how a group says that it is done: the group was taken down while its other children still ran, and their answers went to a group that was gone. With an `Int` first nothing crashes, but the number is wrong. It isn't only groups: a plain `Task` or `Task.detached` of that shape loses the value too.
- **Files / Symbols:** `ProjectMarketplace.codexPublicList`, `CodexManifestReads`.
- **Fix / Mitigation:** The children return nothing and leave what they read behind a lock. No other task in the app or the iPhone apps has that shape.
- **Verification:** A copy of the old code built with `-O` ended early in 300 of 300 rounds and stopped 10 of 17 runs; the new one lost nothing. `testOpenAIsManifestsAreAskedForEightAtATime`, `testCancellingOpenAIsMarketplaceStopsAskingForManifests` (unit tests are built without `-O`, so they can't see the fault itself).
- **Lesson:** Don't return a tuple from both a `do` and its `catch` in a task: put the outcome in a variable and return once. A crash that no test sees may be the optimizer's: `tools/playtest/pt build --release` is optimized like the one people get.

### 2478. Six threads at most, however much work there was (2026-12-29)
- **Area:** Aere Agents, projects
- **Symptom:** A coordinator could have six threads, and 1–8 agents worked at once by the Mac's memory. Someone with a lot of work and a big plan couldn't use either.
- **Root Cause:** Fixed numbers stood in for "don't take the Mac down". Several smaller ones hid behind them, sized for six: 16 connections to the bridge, macOS's 256 open files for an app, 3 messages a minute into one chat, 5 waiting messages for a coordinator, 6 notes without the person, 20 reports kept, and a merge check of every branch against every other after each report.
- **Files / Symbols:** `AgentRunSlots`, `AgentBridgeLimits.maxConnections`, `AgentOpenFiles`, `ProjectMessageGuard.allowance`, `ProjectInbox`, `ProjectThreadMerge.knownConflicts`; on Linux `HostRoom`.
- **Fix / Mitigation:** The limit, its counter and its setting are gone; the coordinator decides. What protects the Mac looks at the Mac: while macOS reports memory pressure agents take turns, and threads load four at a time. The guards against agents that go on for ever count for each pair or each thread, not for the whole project; threads that a coordinator starts while it answers notes give it some more room, up to a point, and the chat says when they wait for the person. Notes that have to go are the ones about branches, not reports.
- **Verification:** `testFortyThreadsWorkAtOnce`, `testAnyNumberOfTurnsWorkAtOnce`, `testManyStartsGoAFewAtATimeAndAllOfThemGo`, `testAStartWaitsWhileMemoryIsTightAndSomethingWorks`, `testMessagesWaitOnlyWhileMemoryIsTight`, `testAThreadForEveryNoteDoesNotGoOnForEver`, `testManyBranchesThatClashLeaveEveryReportInTheNotes`, `ProjectManyThreadsUnitTests`; on Linux `testManyThreadsStartedTogetherAllWork`, `testAgentsTakeTurnsWhileMemoryIsShort`.
- **Lesson:** When a limit goes, look for every number that was only right because of it. Measure what a limit is for (memory) instead of counting what usually causes it.

### 2479. An answer to another project's thread had no address to go to (2026-12-29)
- **Area:** Agent projects, writing to other projects
- **Symptom:** A thread's message to another project arrived as "From thread t1 of “Browser” (an agent, not the person):", without Aere's line that says where an answer goes. Nobody could answer it.
- **Root Cause:** While "Answer your other projects" is off, `withoutTakenBackAnswer` takes back what a waiting message allowed. It put the sender's short name in place of the sender. Since the sender also has the address (`chat-1a2b3c4d`), that took the address away from every message of a thread, or of a chat outside projects.
- **Files / Symbols:** `AgentPaneChat.withoutTakenBackAnswer`, `ProjectOutsider.source(mayAnswer:)`, `plainSource`.
- **Fix / Mitigation:** Only a message that allowed an answer is changed, and only that part of its sender.
- **Verification:** `testAThreadWritesToAnotherProjectAndGetsTheAnswer`, `testAChatOutsideProjectsWritesToOneAndGetsTheAnswer` (now with the switch off too).
- **Lesson:** A name for people is never written back as the value. And a test that turns a switch on needs the same step with it off: the one for chats outside projects passed because of the switch.

### 2480. Codex's Auto asked for everything in one folder and nothing in another (2026-12-27)
- **Area:** Agent chats, Codex
- **Symptom:** Sanskar: Codex is stopped by its sandbox all the time, unlike the other agents. A commit failed, or a card came for each step, or a step just failed with no way to allow it.
- **Root Cause:** Aere's Auto said when Codex should ask and what its sandbox allows, but not who answers (`approvalsReviewer`). Codex then took the person in a folder it doesn't trust and its own reviewer in one it does. What the reviewer refused came as `item/autoApprovalReview/completed`, which Aere didn't read. Auto also sent a sandbox without the person's own network and folder settings.
- **Files / Symbols:** `CodexAppServerClient.presets`, `workspacePolicy`, `AgentChatHeld`, `AgentPaneChat.hold`, `HostChat.hold`.
- **Fix / Mitigation:** Auto is always Codex's own "Approve for me", "Ask for approval" is a mode of its own, and a refusal is a card with Allow Once.
- **Verification:** `testCodexsAutoHasItsOwnReviewerAndKeepsThePersonsNetwork`, `testWhatCodexHeldBackCanBeAllowed`, `testWhatTheAgentsReviewerHeldBackIsAllowedOnce` (Linux); with codex-cli 0.180.0 and a stand-in model through the Linux host: a commit and a file outside the folder, each refused, allowed, and then done.
- **Lesson:** A setting left out isn't neutral: the agent fills it in from something the person doesn't see. And what a client can do has to go through `AgentPaneDeferredClient` too: Allow Once passed every test and never reached Codex in the app, as steering once did (`testTheDeferredClientPassesOnWhatIsAllowed`).

### 2481. Nobody could tell whether a chat ran on a plan or on an API key (2026-12-27)
- **Area:** the agents' message box and model menu, Aere Agents
- **Symptom:** The same model on the OpenCode Go plan and on a key looked the same; Claude Code used a key from the shell instead of the subscription without a word.
- **Root Cause:** The narrow box cut the provider off the model's name, and what the agents say about the account was read for the usage meter only.
- **Files / Symbols:** `AgentPay`, `OpenCodePay`, `OpenCodePayLook`, `AgentPayTag`, `PayTag`, `AgentChatConfigOption.grouped`.
- **Fix / Mitigation:** What pays belongs to each model choice and is shown on the model, on the Mac and the iPhone.
- **Verification:** `AgentPayUnitTests`.
- **Lesson:** What is cut off a name to make room may be the part that costs money. Give it a place of its own before shortening.

### 2482. OpenCode's steps read "Websearch" and "Execute" (2026-12-27)
- **Area:** Agent chats, Mac, iPhone and Linux
- **Symptom:** A long list of rows that all said "Websearch", "Ran a script" or "Execute", while other agents' steps read "Searched the web for …".
- **Root Cause:** OpenCode sends the search words in the step's input, but with the kind "other", and only steps of the kinds "search" and "fetch" were read. Its "Execute" comes with an empty input first, so the bare name showed until the code arrived. The Linux host had no words at all, only a count.
- **Files / Symbols:** `AgentStepWords.phrase(of:)`, `isWeb`, `script`, `HostChat`.
- **Fix / Mitigation:** The words are in one place, shared by all, and go by what the step holds before its kind. A step without a name yet isn't said at once.
- **Verification:** `AgentStepLineUnitTests`, `AgentPaneToolTextUnitTests`. Found in OpenCode's own program, not in a live chat.
- **Lesson:** A harness's "kind" is a hint. Read what the step carries.

### 2483. After Stop, a step read as a failure (2026-12-29)
- **Area:** Agent chats, Mac, iPhone and Linux
- **Symptom:** "Couldn't wait 30 seconds" after the person pressed Stop, with Claude Code, OpenCode and Antigravity.
- **Root Cause:** Only steps still open at the turn's end were marked as stopped. These agents report the step as failed first and end the turn right after.
- **Files / Symbols:** `AgentPaneChat.settleTurnTools`, `AgentChatToolCall.wasCutOff(by:)`, `HostChat.settleRows`.
- **Fix / Mitigation:** The time of the Stop is kept for its turn: what failed since then was stopped.
- **Verification:** `testStopIsNoFailureOfTheStepItEnds`, `testStepsAboveACardRunOnlyAsLongAsTheyDo`, and the four real agents on the Mac mini.
- **Lesson:** A stand-in agent ends a turn the way its writer imagined. Try Stop with each real one.

### 2484. The ink line stuttered on the iPhone while an answer came in, and ran the wrong way (2026-12-29)
- **Area:** Aere Agents
- **Symptom:** While an agent worked, the line at the end of the chat jerked, and it ran into the red pen instead of out of it.
- **Root Cause:** The phone had a drawing of its own, made anew on the main thread for every frame. Each few words that came laid the page out on the same thread. It was also not what was picked for the Mac ("Paper Feed"), where the pen stays and the paper goes.
- **Files / Symbols:** `InkTrail`, `InkTrailView` (new), `InkFeedLayer` (linked into `phone/Shared`), `InkFeedView` (a file of its own, AppKit), `WorkLine`.
- **Fix / Mitigation:** Both apps draw it with the Mac's layer, which Core Animation moves without the app. The view starts it again when it comes back to a window or the app to the front.
- **Verification:** In a simulated iPhone 17 Pro, light and dark: the ink runs out of the pen while an answer comes, rests while a step waits for permission and goes on without a jump.
- **Lesson:** What moves for as long as something works never runs on the thread that does the work.

### 2485. Return on a Bluetooth keyboard ended the writing instead of sending (2026-12-29)
- **Area:** Aere Agents
- **Symptom:** With a real keyboard on an iPhone, Return didn't send, and nothing else could be done by key.
- **Root Cause:** A SwiftUI field of several lines takes a real Return as its end, also when `onKeyPress` has handled it: it submits and gives the focus up, ⇧Return too. No shortcut was there at all.
- **Files / Symbols:** `realKeys`, `ShortcutKey` (`phone/Shared/RealKeyboard.swift`), `Shortcuts`, `AppModel.press(_:in:setup:open:send:)`, `isOnTop`, `isCovered`.
- **Fix / Mitigation:** Return sends, with ⇧ or ⌥ it makes a line, `onSubmit` gives the field its focus back, and the "/" list has the Mac's keys. iOS looks for a shortcut in all that is on the screen, also behind a sheet, a card or an alert, so each asks first whether its page is the one that is seen (`coversPages` for alerts). ⌘, is iOS's own for its Settings app wherever the app has none, so it is replaced in the menu (`SettingsKey`).
- **Verification:** `testTheArrowKeysStayInWhatWasFound`; by hand with real key events in a simulated iPhone: lines, one send, the next letters at once, the "/" list, `/rename`, and every shortcut behind a card, a sheet, the sidebar and two alerts. Not with a real keyboard. Known: with the keyboard on the screen up as well, an alert often doesn't get Esc or Return.
- **Lesson:** A shortcut has no place on the screen. It has to know by itself what lies over it.

### 2486. A chat on the iPhone went to its end by itself, or stopped following an answer (2026-12-29)
- **Area:** Aere Agents
- **Symptom:** Sanskar: the chat keeps scrolling up by itself while the keyboard is up. In a simulator: someone reading further up was pulled to the end; at the end, the page stayed where it was while an answer went on, up to 4,900 points behind, for good.
- **Root Cause:** Two. (1) When the line to the Mac broke, the chat went to its end wherever the reader was, each time. For a question or a message that failed, "near the end" was measured without the keyboard, so with it up a reader 390 points further up counted as near. (2) When words come, iOS may report the page's new place and leave the page where it is. The next words then start from a page that isn't at its end, and `.defaultScrollAnchor(.bottom, for: .sizeChanges)` lets go. It takes a busy app or, more often, a finger on the page: not every touch does it.
- **Files / Symbols:** `ChatView`, `Seen.keepsEnd`, `lowest`, `returns`.
- **Fix / Mitigation:** The chat remembers that it goes along with its end, until somebody moves it up, by the place the scroll view really has. Whatever leads to the end asks that first, and if iOS has let go, the chat goes back there softly, never under a finger.
- **Verification:** In a simulated iPhone 17 Pro with a log of every frame. Many tiny pulls in one answer: the end lost for good in 2 of 2 runs before, in none of 3 after. A line that breaks and a question while reading further up: pulled to the end before, not after. Not seen on a real iPhone, so it isn't certain that this is all of what Sanskar saw.
- **Lesson:** "Is it at the end" can't be asked of one moment in a page that grows. Keep what the reader wants, and change it only by what the reader does.

### 2488. A finished agent's card left from under the pointer (2026-12-29)
- **Area:** Agents, the floating card
- **Symptom:** When an agent has finished, its card shows "✓" and, under the pointer, Open. The card went 6 s after the end, whatever the pointer did, so Open could vanish as it was about to be pressed. Found by hand.
- **Root Cause:** `AgentAttentionModel.scheduleRemoval` counted only the time. Since the card's buttons lie on the page and show under the pointer, the pointer says that somebody is about to use them.
- **Files / Symbols:** `scheduleRemoval`, `pointedRemovalDelay`, `AgentMonitorController.isPointed(at:)`.
- **Fix / Mitigation:** While the pointer is over the page of the card, it stays, and it goes within a second after the pointer left.
- **Verification:** `testFinishAPointedCardStaysUntilThePointerLeaves`.
- **Lesson:** Something that goes by itself must not go while somebody points at it.
