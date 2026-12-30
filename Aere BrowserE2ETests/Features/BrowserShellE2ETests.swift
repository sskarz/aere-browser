@testable import Aere_Browser
import AppKit
import CryptoKit
import Darwin
import Foundation
import SQLite3
import WebKit
import XCTest

/// The browser shell: launch and harness foundations, window chrome, Command Bar, navigation, web-content failures,
/// page tools (find, zoom, reader, downloads, permissions) and launch robustness (damaged / newer / read-only store).
@MainActor
final class BrowserShellE2ETests: AereE2ETestCase {
    /// Non-intrusive launch, the dual-origin fixture server with live DOM access, and ephemeral storage with a simulated relaunch.
    ///
    /// Merged from: FoundationSmokeE2ETests.testNonIntrusiveLaunchDoesNotStealFocusAndHostsMainWindow, FoundationSmokeE2ETests.testLocalHTTPFixtureServerDualOriginAndLiveWKWebViewDOM, FoundationSmokeE2ETests.testEphemeralTestStorageIsolationAndSimulatedRelaunch.
    /// Guards lessons: #005 #008 #009 #459 (lessons 5, 8, 9 are written zero-padded so the coverage scanner can see them).
    func testLaunchFixtureServerAndStorageFoundations() async throws {
        try await freshScenario("FoundationSmoke.testNonIntrusiveLaunchDoesNotStealFocusAndHostsMainWindow", first: true) { try await self.foundationSmoke_nonIntrusiveLaunchDoesNotStealFocusAndHostsMainWindow() }
        try await freshScenario("FoundationSmoke.testLocalHTTPFixtureServerDualOriginAndLiveWKWebViewDOM") { try await self.foundationSmoke_localHTTPFixtureServerDualOriginAndLiveWKWebViewDOM() }
        try await freshScenario("FoundationSmoke.testEphemeralTestStorageIsolationAndSimulatedRelaunch") { try await self.foundationSmoke_ephemeralTestStorageIsolationAndSimulatedRelaunch() }
    }

    /// Shell chrome ids and Scribble traffic lights, the Command Bar opening URLs, routing searches, keyboard selection and Esc.
    ///
    /// Merged from: BrowserShellSmokeE2ETests.testShellChromeIdentifiersAndScribbleTrafficLights, BrowserShellSmokeE2ETests.testCommandBarOpensURLInNewTabAndNavigationControlsWork, BrowserShellSmokeE2ETests.testCommandBarSearchRoutingKeyboardSelectionAndEscape.
    /// Guards lessons: #165.
    func testChromeCommandBarAndNavigationControls() async throws {
        try await freshScenario("BrowserShellSmoke.testShellChromeIdentifiersAndScribbleTrafficLights", first: true) { try await self.browserShellSmoke_shellChromeIdentifiersAndScribbleTrafficLights() }
        try await freshScenario("BrowserShellSmoke.testCommandBarOpensURLInNewTabAndNavigationControlsWork (#165)") { try await self.browserShellSmoke_commandBarOpensURLInNewTabAndNavigationControlsWork() }
        try await freshScenario("BrowserShellSmoke.testCommandBarSearchRoutingKeyboardSelectionAndEscape") { try await self.browserShellSmoke_commandBarSearchRoutingKeyboardSelectionAndEscape() }
    }

    /// Sidebar collapse resizes the web container, tab switches reparent live web views, shortcuts beat a focused page field.
    ///
    /// Merged from: BrowserShellSmokeE2ETests.testSidebarCollapseExpandsWebContainerAndRestores, BrowserShellSmokeE2ETests.testTabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen, BrowserShellSmokeE2ETests.testBrowserShortcutsWinOverAFocusedWebField.
    func testSidebarCollapseTabSwitchAndShortcuts() async throws {
        try await freshScenario("BrowserShellSmoke.testSidebarCollapseExpandsWebContainerAndRestores", first: true) { try await self.browserShellSmoke_sidebarCollapseExpandsWebContainerAndRestores() }
        try await freshScenario("BrowserShellSmoke.testTabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen") { try await self.browserShellSmoke_tabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen() }
        try await freshScenario("BrowserShellSmoke.testBrowserShortcutsWinOverAFocusedWebField") { try await self.browserShellSmoke_browserShortcutsWinOverAFocusedWebField() }
    }

    /// Safari user agent on the wire and in JavaScript, compacted page scripts, popups as related tabs.
    ///
    /// Merged from: BrowserShellSmokeE2ETests.testSafariUserAgentOnTheWireAndInJavaScript, BrowserShellSmokeE2ETests.testCompactedPageScriptsParseAndInstall, BrowserShellSmokeE2ETests.testPopupOpensAsRelatedTabWithOpenerAndClosesItself.
    /// Guards lessons: #252.
    func testUserAgentCompactedScriptsAndPopups() async throws {
        try await freshScenario("BrowserShellSmoke.testSafariUserAgentOnTheWireAndInJavaScript", first: true) { try await self.browserShellSmoke_safariUserAgentOnTheWireAndInJavaScript() }
        try await freshScenario("BrowserShellSmoke.testCompactedPageScriptsParseAndInstall (#252)") { try await self.browserShellSmoke_compactedPageScriptsParseAndInstall() }
        try await freshScenario("BrowserShellSmoke.testPopupOpensAsRelatedTabWithOpenerAndClosesItself") { try await self.browserShellSmoke_popupOpensAsRelatedTabWithOpenerAndClosesItself() }
    }

    /// Web-content crash banner and recovery, navigation errors, JS dialogs inside the tab, the Resend-the-form prompt.
    ///
    /// Merged from: BrowserShellSmokeE2ETests.testWebContentCrashShowsBannerOnlyInThatTabAndReloadRecovers, BrowserShellSmokeE2ETests.testNavigationErrorsForUnreachablePortAndUnknownScheme, BrowserShellSmokeE2ETests.testJavaScriptDialogsAppearInsideTheTab, M15FollowUpsE2ETests.testReloadOrBackOntoAFormResultAsksBeforeSendingTheFormAgain.
    /// Guards lessons: #60.
    func testCrashErrorsDialogsAndFormResubmit() async throws {
        try await freshScenario("BrowserShellSmoke.testWebContentCrashShowsBannerOnlyInThatTabAndReloadRecovers", first: true) { try await self.browserShellSmoke_webContentCrashShowsBannerOnlyInThatTabAndReloadRecovers() }
        try await freshScenario("BrowserShellSmoke.testNavigationErrorsForUnreachablePortAndUnknownScheme (#60)") { try await self.browserShellSmoke_navigationErrorsForUnreachablePortAndUnknownScheme() }
        try await freshScenario("BrowserShellSmoke.testJavaScriptDialogsAppearInsideTheTab") { try await self.browserShellSmoke_javaScriptDialogsAppearInsideTheTab() }
        try await freshScenario("M15FollowUps.testReloadOrBackOntoAFormResultAsksBeforeSendingTheFormAgain") { try await self.m15FollowUps_reloadOrBackOntoAFormResultAsksBeforeSendingTheFormAgain() }
    }

    /// An attachment lands in the Downloads folder; file inputs use the open-panel hook.
    ///
    /// Merged from: BrowserShellSmokeE2ETests.testAttachmentDownloadLandsInTheDownloadsFolder, BrowserShellSmokeE2ETests.testFileInputUsesOpenPanelHook.
    func testAttachmentDownloadAndFileInput() async throws {
        try await freshScenario("BrowserShellSmoke.testAttachmentDownloadLandsInTheDownloadsFolder", first: true) { try await self.browserShellSmoke_attachmentDownloadLandsInTheDownloadsFolder() }
        try await freshScenario("BrowserShellSmoke.testFileInputUsesOpenPanelHook") { try await self.browserShellSmoke_fileInputUsesOpenPanelHook() }
    }

    /// Find in page (counts, steps, wraps, case, focused pane), per-origin zoom with indicator, Reader mode.
    ///
    /// Merged from: DailyChromeSmokeE2ETests.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane, DailyChromeSmokeE2ETests.testZoomIsPerOriginShowsAnIndicatorAndPersists, DailyChromeSmokeE2ETests.testReaderShowsTheArticleOnlyAndIsDisabledElsewhere.
    func testFindZoomAndReader() async throws {
        try await freshScenario("DailyChromeSmoke.testFindInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane", first: true) { try await self.dailyChromeSmoke_findInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane() }
        try await freshScenario("DailyChromeSmoke.testZoomIsPerOriginShowsAnIndicatorAndPersists") { try await self.dailyChromeSmoke_zoomIsPerOriginShowsAnIndicatorAndPersists() }
        try await freshScenario("DailyChromeSmoke.testReaderShowsTheArticleOnlyAndIsDisabledElsewhere") { try await self.dailyChromeSmoke_readerShowsTheArticleOnlyAndIsDisabledElsewhere() }
    }

    /// Downloads popover (progress, cancel, reveal, clear) and remembered / revocable site permissions with the inspector request.
    ///
    /// Merged from: DailyChromeSmokeE2ETests.testDownloadsPopoverShowsProgressCancelsRevealsAndClears, DailyChromeSmokeE2ETests.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested.
    func testDownloadsPopoverAndSitePermissions() async throws {
        try await freshScenario("DailyChromeSmoke.testDownloadsPopoverShowsProgressCancelsRevealsAndClears", first: true) { try await self.dailyChromeSmoke_downloadsPopoverShowsProgressCancelsRevealsAndClears() }
        try await freshScenario("DailyChromeSmoke.testSitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested") { try await self.dailyChromeSmoke_sitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested() }
    }

    /// Command Bar v2: history by frecency with pinned / Space / tab rows, slow answers for old text discarded.
    ///
    /// Merged from: CommandBarV2SmokeE2ETests.testHistoryRankedByFrecencyWithPinnedSpaceAndTabRows, CommandBarV2SmokeE2ETests.testSlowHistoryAnswersForOldTextAreDiscarded.
    func testCommandBarHistoryRankingAndStaleAnswers() async throws {
        try await freshScenario("CommandBarV2Smoke.testHistoryRankedByFrecencyWithPinnedSpaceAndTabRows", first: true) { try await self.commandBarV2Smoke_historyRankedByFrecencyWithPinnedSpaceAndTabRows() }
        try await freshScenario("CommandBarV2Smoke.testSlowHistoryAnswersForOldTextAreDiscarded") { try await self.commandBarV2Smoke_slowHistoryAnswersForOldTextAreDiscarded() }
    }

    /// Launch with a corrupt database (moved aside), a newer schema (untouched) and a read-only folder.
    ///
    /// Merged from: AdversarialPersistenceE2ETests.testCorruptDatabaseIsMovedAsideAndAFreshOneStarts, AdversarialPersistenceE2ETests.testNewerSchemaIsLeftUntouched, AdversarialPersistenceE2ETests.testReadOnlyFolderStillLaunches.
    /// Guards lessons: #348.
    func testDamagedNewerAndReadOnlyStores() async throws {
        try await freshScenario("AdversarialPersistence.testCorruptDatabaseIsMovedAsideAndAFreshOneStarts", first: true) { try await self.adversarialPersistence_corruptDatabaseIsMovedAsideAndAFreshOneStarts() }
        try await freshScenario("AdversarialPersistence.testNewerSchemaIsLeftUntouched") { try await self.adversarialPersistence_newerSchemaIsLeftUntouched() }
        try await freshScenario("AdversarialPersistence.testReadOnlyFolderStillLaunches (#348)") { try await self.adversarialPersistence_readOnlyFolderStillLaunches() }
    }

    // MARK: - From FoundationSmokeE2ETests

    func foundationSmoke_nonIntrusiveLaunchDoesNotStealFocusAndHostsMainWindow() async throws {
        XCTAssertTrue(AereAppController.shared.launchOptions.isXCTestHost, "isXCTestHost must remain true across startSession")
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertFalse(NSApp.isActive, "Test host app must never steal foreground activation")
        XCTAssertNotEqual(
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            Bundle.main.bundleIdentifier,
            "Test host app must not become the frontmost application"
        )

        let mainWindow = try await locateMainWindow()
        XCTAssertEqual(mainWindow.identifier?.rawValue, "aere.mainWindow")
        XCTAssertEqual(mainWindow.accessibilityIdentifier(), "aere.mainWindow")
        XCTAssertTrue(mainWindow.isVisible)
        XCTAssertFalse(mainWindow.isKeyWindow, "Main window must stay ordered behind user desktop windows")
        let winSummary = NSApp.windows.map {
            "num=\($0.windowNumber) vis=\($0.isVisible) id=\($0.identifier?.rawValue ?? "nil") cv=\($0.contentView != nil)"
        }.joined(separator: "; ")
        XCTAssertNotNil(mainWindow.contentView, "contentView was nil on num=\(mainWindow.windowNumber); windows=[\(winSummary)]")

        let contentBounds = mainWindow.contentView?.bounds ?? .zero
        let bitmap = driver.captureBitmap(forViewWithIdentifier: "aere.mainWindow", in: mainWindow)
        XCTAssertNotNil(bitmap, "Main window backing store should render off-screen without focus (contentBounds=\(contentBounds), foundView=\(String(describing: driver.findView(identifier: "aere.mainWindow", in: mainWindow))))")
        if let bitmap {
            XCTAssertGreaterThan(bitmap.pixelsWide, 100)
            XCTAssertGreaterThan(bitmap.pixelsHigh, 100)
        }
    }

    func foundationSmoke_localHTTPFixtureServerDualOriginAndLiveWKWebViewDOM() async throws {
        let mainWindow = try await locateMainWindow()
        let webView = makeNonIntrusiveWebView(in: mainWindow)

        // 1. Primary origin (127.0.0.1) E1: GET /
        let homeURL = fixtureServer.primaryBaseURL
        try await loadAndWait(homeURL, in: webView)
        let homeTitle = try await evaluateJavaScript("document.title", in: webView) as? String
        XCTAssertEqual(homeTitle, "Aere Fixture Home")

        // 2. Secondary origin (localhost) E2: GET /page-a?title=CustomA
        var components = URLComponents(url: fixtureServer.secondaryBaseURL.appending(path: "page-a"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "title", value: "CustomA")]
        let pageAURL = components.url!
        try await loadAndWait(pageAURL, in: webView)
        let pageATitle = try await evaluateJavaScript("document.title", in: webView) as? String
        let pageAHeading = try await evaluateJavaScript("document.querySelector('h1')?.textContent", in: webView) as? String
        XCTAssertEqual(pageATitle, "CustomA")
        XCTAssertEqual(pageAHeading, "Page A Heading")

        // 3. E4: /long-scroll
        let scrollURL = fixtureServer.primaryBaseURL.appending(path: "long-scroll")
        try await loadAndWait(scrollURL, in: webView)
        _ = try await evaluateJavaScript("document.getElementById('scroll-to-bottom').click()", in: webView)
        let scrollBadge = try await evaluateJavaScript("document.getElementById('scroll-y-badge')?.textContent", in: webView) as? String
        XCTAssertEqual(scrollBadge, "scrollY=2200")

        // 4. E5: /form
        let formURL = fixtureServer.primaryBaseURL.appending(path: "form")
        try await loadAndWait(formURL, in: webView)
        _ = try await evaluateJavaScript("""
            document.getElementById('name-input').value = 'AereTester';
            document.getElementById('submit-btn').click();
        """, in: webView)
        let formStatus = try await evaluateJavaScript("document.getElementById('form-status')?.textContent", in: webView) as? String
        XCTAssertEqual(formStatus, "submitted")

        // 5. External URL intake without focus stealing: Launch Services web links open in Little Arc (M5).
        driver.openExternalURL(homeURL)
        XCTAssertEqual(AereAppController.shared.receivedExternalURLs, [homeURL])
        let littleArc = try XCTUnwrap(AereAppController.shared.littleArcControllers.last)
        let openedTab = await waitUntil { littleArc.tab.state.title == "Aere Fixture Home" }
        XCTAssertTrue(openedTab, "External URL should open in Paper Plane")
        XCTAssertFalse(NSApp.isActive)
        let tabRequested = await fixtureServer.waitForRequest(matchingPath: "/", origin: .primary, minimumCount: 2)
        XCTAssertTrue(tabRequested, "The new tab should load the external URL")

        // 6. Multi-chunk POST body draining on both loopback origins (127.0.0.1 and localhost)
        fixtureServer.registerRoute("/post-echo") { request in
            .html("method=\(request.method);bytes=\(request.body.count)")
        }
        let payload = Data(repeating: 0x41, count: 1_048_576) // 1 MB (> 64 KB NWConnection read chunk)
        for originURL in [fixtureServer.primaryBaseURL, fixtureServer.secondaryBaseURL] {
            var postRequest = URLRequest(url: originURL.appending(path: "post-echo"))
            postRequest.httpMethod = "POST"
            postRequest.httpBody = payload
            let (responseData, urlResponse) = try await URLSession.shared.data(for: postRequest)
            let httpResponse = try XCTUnwrap(urlResponse as? HTTPURLResponse)
            XCTAssertEqual(httpResponse.statusCode, 200)
            XCTAssertEqual(String(decoding: responseData, as: UTF8.self), "method=POST;bytes=\(payload.count)")
        }

        // 7. Sanitization check against path traversal in --ui-testing-storage-id
        XCTAssertFalse(AereLaunchOptions.isValidStorageID("../../evil"))
        let sanitized = AereLaunchOptions.parse(
            arguments: ["--ui-testing", "--ui-testing-storage-id=../../evil"],
            environment: [:],
            createDirectories: false
        )
        XCTAssertFalse(sanitized.explicitStorageID)
        XCTAssertTrue(sanitized.isolatedStorageRoot.standardizedFileURL.path.hasPrefix("/tmp/aere-uitest-"))

        // 8. Dual-origin request log verification + zero focus-steal confirmation
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/", origin: .primary), 2, "Harness web view + external-URL tab")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a", origin: .secondary), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/long-scroll", origin: .primary), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/form", origin: .primary), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/post-echo", origin: .primary), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/post-echo", origin: .secondary), 1)
        XCTAssertFalse(NSApp.isActive)
    }

    func foundationSmoke_ephemeralTestStorageIsolationAndSimulatedRelaunch() async throws {
        let persistentID = UUID()
        let firstWindow = relaunchSession(storageID: persistentID, arguments: ["--reduce-motion"])
        XCTAssertEqual(firstWindow.identifier?.rawValue, "aere.mainWindow")

        let firstOptions = AereAppController.shared.launchOptions
        XCTAssertTrue(firstOptions.isUITesting)
        XCTAssertTrue(firstOptions.isNonIntrusiveTesting)
        XCTAssertTrue(firstOptions.reduceMotion)
        XCTAssertEqual(firstOptions.isolatedStorageRoot.path, "/tmp/aere-uitest-\(persistentID.uuidString)")

        // The SQLite store lives inside the session's /tmp root, in WAL mode at the current schema version.
        let firstStore = try XCTUnwrap(AereAppController.shared.store)
        XCTAssertEqual(firstStore.url.path, "/tmp/aere-uitest-\(persistentID.uuidString)/aere.sqlite")
        let maybeDiagnostics = await firstStore.diagnostics()
        let diagnostics = try XCTUnwrap(maybeDiagnostics)
        XCTAssertEqual(diagnostics.journalMode.lowercased(), "wal")
        XCTAssertEqual(diagnostics.userVersion, AereStore.schemaVersion)
        XCTAssertTrue(diagnostics.foreignKeys)
        XCTAssertTrue(Set(diagnostics.tables).isSuperset(of: ["profiles", "spaces", "sidebar_items", "history", "history_fts",
                                                             "archived_tabs"]))

        // Real data through the real shell: a Today tab (recorded in history) and a second Space.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let titled = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(titled)
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        _ = try workspace.createSpace(name: "Work", theme: .green)
        let recorded = await waitUntilAsync { await firstStore.historyCount() == 1 }
        XCTAssertTrue(recorded, "Finished navigations are recorded in history")

        // Relaunch on the same storage: the tab, the Space and the history come back.
        let secondWindow = relaunchSession(storageID: persistentID)
        XCTAssertEqual(secondWindow.identifier?.rawValue, "aere.mainWindow")
        let restored = try browser
        XCTAssertEqual(restored.tabs.count, 1)
        XCTAssertEqual(restored.tabs.first?.id, tab.id, "Sidebar items keep their identity across launches")
        XCTAssertEqual(restored.tabs.first?.state.title, "Page A")
        XCTAssertEqual(restored.workspace.spaces.map(\.name), ["Home", "Work"])
        let secondStore = try XCTUnwrap(AereAppController.shared.store)
        let historyCount = await secondStore.historyCount()
        XCTAssertEqual(historyCount, 1)

        // Relaunching with storageID: nil wipes previous ephemeral storage and creates a fresh isolated directory
        _ = relaunchSession(storageID: nil)
        XCTAssertNotEqual(AereAppController.shared.launchOptions.isolatedStorageRoot, firstOptions.isolatedStorageRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstOptions.isolatedStorageRoot.path))
        let fresh = try browser
        XCTAssertTrue(fresh.tabs.isEmpty, "A fresh session starts empty")
        XCTAssertEqual(fresh.workspace.spaces.map(\.name), ["Home"])
        XCTAssertEqual(fresh.workspace.profiles.map(\.name), ["Personal"])
        let freshHistory = await AereAppController.shared.store?.historyCount()
        XCTAssertEqual(freshHistory, 0)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From BrowserShellSmokeE2ETests
    // M3: AppKit shell, WebKitTabEngine, web-compat delegates, Command Bar v1 and the collapsible sidebar —
    // driven in the real window against the loopback fixture server, off-screen, without stealing focus.

    static var snapshotDir: URL { E2EPaths.snapshotDirectory }

    func saveWindow(_ window: NSWindow, _ name: String) throws {
        guard let view = window.contentView, let bitmap = driver.captureBitmap(for: view) else { return }
        try? FileManager.default.createDirectory(at: Self.snapshotDir, withIntermediateDirectories: true)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            try? data.write(to: Self.snapshotDir.appendingPathComponent("\(name).png"))
        }
    }

    func browserShellSmoke_shellChromeIdentifiersAndScribbleTrafficLights() async throws {
        let window = try await locateMainWindow()
        for identifier in ["aere.rootContent", "aere.sidebar", "aere.trafficLights", "aere.closeWindowButton",
                           "aere.minimizeWindowButton", "aere.zoomWindowButton", "aere.sidebarToggleButton",
                           "aere.navBackButton", "aere.navForwardButton", "aere.navReloadStopButton",
                           "aere.addressDisplay", "aere.securityIndicator", "aere.loadingIndicator",
                           "aere.webContentContainer", "aere.todaySection", "aere.newTabButton", "aere.agentPaneButton",
                           "aere.spaceSwitcher", "aere.spaceBezel", "aere.heroMark"] {
            XCTAssertNotNil(driver.findView(identifier: identifier, in: window), "Missing \(identifier)")
        }
        // (2026-12-13, owner: "the logo on the bottom doesn't need to be there and does nothing") No sidebar logo.
        XCTAssertNil(driver.findView(identifier: "aere.logoMark", in: window))

        // Full-size content window with the standard buttons replaced by ours.
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.standardWindowButton(.closeButton)?.isHidden, true)

        let close = try XCTUnwrap(driver.findView(identifier: "aere.closeWindowButton", in: window) as? TrafficLightButton)
        let minimize = try XCTUnwrap(driver.findView(identifier: "aere.minimizeWindowButton", in: window) as? TrafficLightButton)
        let zoom = try XCTUnwrap(driver.findView(identifier: "aere.zoomWindowButton", in: window) as? TrafficLightButton)
        XCTAssertEqual([close.kind, minimize.kind, zoom.kind], [.close, .minimize, .zoom])
        // (Minimize isn't pressed here: the Dock genie animation would play on the user's screen.)
        XCTAssertTrue(minimize.target === minimize && minimize.action == #selector(TrafficLightButton.performWindowAction))

        // Nothing in the chrome overlaps the traffic lights.
        let lights = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
        let lightsFrame = lights.convert(lights.bounds, to: nil)
        for identifier in ["aere.heroMark", "aere.addressDisplay", "aere.sidebarToggleButton", "aere.webContentContainer"] {
            let view = try XCTUnwrap(driver.findView(identifier: identifier, in: window))
            XCTAssertFalse(view.convert(view.bounds, to: nil).intersects(lightsFrame), "\(identifier) overlaps the traffic lights")
        }

        // With no tab: back/forward disabled, start page in the card, address pill shows the placeholder.
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.navBackButton", in: window) as? NSButton).isEnabled)
        XCTAssertEqual(driver.findView(identifier: "aere.addressDisplay", in: window)?.accessibilityValue() as? String, "")

        // Zoom maximizes to the screen's visible frame.
        let before = window.frame
        XCTAssertTrue(driver.pressElement(identifier: "aere.zoomWindowButton", in: window))
        let zoomed = await waitUntil { window.frame != before && window.frame.width > before.width }
        XCTAssertTrue(zoomed, "Zoom should grow the window to the screen")
        let lightsAfterZoom = lights.convert(lights.bounds, to: nil)
        XCTAssertEqual(lightsAfterZoom.minX, lightsFrame.minX, accuracy: 0.5, "Traffic lights keep their place")
        // Restore directly: pressing a control on a screen-sized, occluded window stalls WindowServer ~8 s
        // under the test host (plain resizes take ~1 ms).
        window.setFrame(before, display: true)

        // Close → windowShouldClose → close(): the window goes away; its tabs stay in the Workspace (they come
        // back with the next window) but their web content is freed.
        try browser.openTab(url: fixtureURL("/page-a"))
        let controller = try browser
        XCTAssertTrue(driver.pressElement(identifier: "aere.closeWindowButton", in: window))
        let closed = await waitUntil { !window.isVisible }
        XCTAssertTrue(closed, "Close button should close the window")
        XCTAssertEqual(controller.tabs.count, 1)
        XCTAssertTrue(controller.tabs.allSatisfy { !$0.isLoaded }, "The last window's tabs are hibernated")
        XCTAssertNil(controller.selectedTab)
        XCTAssertFalse(NSApp.isActive)
    }

    func browserShellSmoke_commandBarOpensURLInNewTabAndNavigationControlsWork() async throws {
        let window = try await locateMainWindow()
        XCTAssertNil(commandBarPanel())

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        let opened = await waitUntil { self.commandBarPanel() != nil }
        XCTAssertTrue(opened, "⌘T should open the Command Bar")
        let panel = try XCTUnwrap(commandBarPanel())
        XCTAssertTrue(panel.parent === window, "The panel is a child of the browser window")
        XCTAssertFalse(NSApp.isActive, "Opening the panel must not activate the app")

        let pageA = fixtureURL("/page-a")
        try typeInCommandBar(pageA.absoluteString)
        let row0 = try XCTUnwrap(driver.findView(identifier: "aere.commandBarResult.0", in: panel))
        XCTAssertEqual(row0.accessibilityHelp(), "address")
        try saveWindow(panel, "command-bar-url")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))

        let dismissed = await waitUntil { self.commandBarPanel() == nil }
        XCTAssertTrue(dismissed, "Return should dismiss the panel")
        let browser = try browser
        XCTAssertEqual(browser.tabs.count, 1)
        let tab = try XCTUnwrap(browser.selectedTab)
        let loadedA = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(loadedA)
        XCTAssertNotNil(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window))
        // The row re-reads the title on the next turn of its observation loop, not in the same turn as the tab state.
        let rowTitled = await waitUntil {
            self.driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window)?.accessibilityLabel() == "Page A"
        }
        XCTAssertTrue(rowTitled, "The sidebar row shows the page title")
        XCTAssertEqual(driver.findView(identifier: "aere.addressDisplay", in: window)?.accessibilityValue() as? String,
                       pageA.absoluteString)
        XCTAssertEqual(driver.findView(identifier: "aere.securityIndicator", in: window)?.accessibilityValue() as? String,
                       "not-secure", "Plain http is flagged")
        let titled = await waitUntil { window.title == "Page A" }
        XCTAssertTrue(titled, "Window title follows the selected tab (Window menu, Mission Control)")
        XCTAssertTrue(try webView(of: tab).superview != nil, "Selected tab's web view is hosted in the card")

        // Follow a link, then Back / Forward through the header buttons.
        _ = try await evaluateJavaScript("document.getElementById('to-b').click()", in: webView(of: tab))
        let loadedB = await waitForLoad(of: tab, title: "Page B")
        XCTAssertTrue(loadedB)
        let back = try XCTUnwrap(driver.findView(identifier: "aere.navBackButton", in: window) as? NSButton)
        let backEnabled = await waitUntil { back.isEnabled }
        XCTAssertTrue(backEnabled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.navBackButton", in: window))
        let wentBack = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(wentBack)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "]", modifierFlags: .command, in: window))
        let wentForward = await waitForLoad(of: tab, title: "Page B")
        XCTAssertTrue(wentForward)

        // ⌘R re-requests the page.
        let beforeReload = fixtureServer.requestCount(matchingPath: "/page-b")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, in: window))
        let reloaded = await fixtureServer.waitForRequest(matchingPath: "/page-b", minimumCount: beforeReload + 1)
        XCTAssertTrue(reloaded, "⌘R should fetch the page again")

        // Reload/Stop turns into Stop while loading; pressing it returns the indicator to idle.
        tab.load(fixtureURL("/hang"))
        let reloadStop = try XCTUnwrap(driver.findView(identifier: "aere.navReloadStopButton", in: window))
        let showsStop = await waitUntil { (reloadStop.accessibilityValue() as? String) == "stop" }
        XCTAssertTrue(showsStop)
        XCTAssertTrue(driver.pressElement(identifier: "aere.navReloadStopButton", in: window))
        let idle = await waitUntil {
            (self.driver.findView(identifier: "aere.loadingIndicator", in: window)?.accessibilityValue() as? String) == "idle"
        }
        XCTAssertTrue(idle, "Stop should end loading")
        XCTAssertEqual(reloadStop.accessibilityValue() as? String, "reload")
        try saveWindow(window, "browser-shell-page")
        XCTAssertFalse(NSApp.isActive)
    }

    func browserShellSmoke_commandBarSearchRoutingKeyboardSelectionAndEscape() async throws {
        let window = try await locateMainWindow()
        let first = try await openTabAndWait(fixtureURL("/page-a"))

        // Non-URL input → search row first; ↓/↑ move the red cursor; Return runs the search in a new tab.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        let panel = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar("swift webkit architecture")
        let row0 = try XCTUnwrap(driver.findView(identifier: "aere.commandBarResult.0", in: panel))
        XCTAssertEqual(row0.accessibilityHelp(), "search")
        XCTAssertEqual(row0.accessibilityValue() as? String, "selected")

        try typeInCommandBar("page")  // matches the open "Page A" tab → [search, switch-to-tab]
        let tabRow = try XCTUnwrap(driver.findView(identifier: "aere.commandBarResult.1", in: panel))
        XCTAssertEqual(tabRow.accessibilityHelp(), "tab")
        try commandBarCommand(#selector(NSResponder.moveDown(_:)))
        XCTAssertEqual(tabRow.accessibilityValue() as? String, "selected")
        try commandBarCommand(#selector(NSResponder.moveUp(_:)))
        XCTAssertEqual(try XCTUnwrap(driver.findView(identifier: "aere.commandBarResult.0", in: panel))
            .accessibilityValue() as? String, "selected")

        try typeInCommandBar("swift webkit architecture")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let browser = try browser
        let searched = await waitUntil { browser.tabs.count == 2 }
        XCTAssertTrue(searched)
        let searchTab = try XCTUnwrap(browser.selectedTab)
        let loaded = await waitForLoad(of: searchTab, title: "Search: swift webkit architecture")
        XCTAssertTrue(loaded)
        let query = try await text("#search-query", in: searchTab)
        XCTAssertEqual(query, "swift webkit architecture")

        // Esc dismisses without navigating; ⌘L edits the current tab in place.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        let field = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: try XCTUnwrap(commandBarPanel())) as? NSTextField)
        XCTAssertEqual(field.stringValue, searchTab.state.url?.absoluteString, "⌘L pre-fills the current address")
        try typeInCommandBar("http://127.0.0.1:1/never")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        let gone = await waitUntil { self.commandBarPanel() == nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(browser.tabs.count, 2)
        XCTAssertEqual(searchTab.state.title, "Search: swift webkit architecture")

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        try typeInCommandBar(fixtureURL("/page-c").absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let inPlace = await waitForLoad(of: searchTab, title: "Page C")
        XCTAssertTrue(inPlace, "⌘L + Return navigates the current tab")
        XCTAssertEqual(browser.tabs.count, 2)
        XCTAssertEqual(first.state.title, "Page A")

        // Address classification rules.
        XCTAssertEqual(AddressResolver.url(from: "example.com")?.absoluteString, "https://example.com")
        XCTAssertEqual(AddressResolver.url(from: "localhost:8080/x")?.absoluteString, "http://localhost:8080/x")
        XCTAssertEqual(AddressResolver.url(from: "127.0.0.1:9/a")?.absoluteString, "http://127.0.0.1:9/a")
        XCTAssertEqual(AddressResolver.url(from: "aere-invalid://nonexistent/path")?.scheme, "aere-invalid")
        XCTAssertNil(AddressResolver.url(from: "swift webkit architecture"))
        XCTAssertNil(AddressResolver.url(from: "3.14"))
        XCTAssertNil(AddressResolver.url(from: "webkit"))
        XCTAssertEqual(AddressResolver.searchURL(for: "a&b c", template: "https://s.test/?q=%s")?.absoluteString,
                       "https://s.test/?q=a%26b+c")
    }

    func browserShellSmoke_sidebarCollapseExpandsWebContainerAndRestores() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let sidebar = try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window))
        let container = try XCTUnwrap(driver.findView(identifier: "aere.webContentContainer", in: window))
        let expandedWidth = container.frame.width
        XCTAssertFalse(sidebar.isHidden)
        try saveWindow(window, "sidebar-expanded-light")

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, in: window))
        let collapsed = await waitUntil { sidebar.isHidden && container.frame.width > expandedWidth + 200 }
        XCTAssertTrue(collapsed, "⌘S hides the sidebar and widens the page card")
        // Header (traffic lights, toggle, nav) stays usable above the page.
        let lights = try XCTUnwrap(driver.findView(identifier: "aere.trafficLights", in: window))
        XCTAssertFalse(lights.isHidden)
        XCTAssertFalse(lights.convert(lights.bounds, to: nil).intersects(container.convert(container.bounds, to: nil)))
        try saveWindow(window, "sidebar-collapsed-light")

        XCTAssertTrue(driver.pressElement(identifier: "aere.sidebarToggleButton", in: window))
        let restored = await waitUntil { !sidebar.isHidden && abs(container.frame.width - expandedWidth) < 1 }
        XCTAssertTrue(restored, "Toggle button restores the sidebar")

        // Light paper sidebar.
        let bitmap = try XCTUnwrap(driver.captureBitmap(for: sidebar))
        XCTAssertGreaterThan(driver.averageRelativeLuminance(of: bitmap), 0.7)
        XCTAssertFalse(NSApp.isActive)
        NSApp.appearance = nil
    }

    func browserShellSmoke_tabSwitchReparentsLiveWebViewWithoutReloadAndCloseReopen() async throws {
        let window = try await locateMainWindow()
        let formTab = try await openTabAndWait(fixtureURL("/form"))
        let formWebView = try webView(of: formTab)
        _ = try await evaluateJavaScript("document.getElementById('name-input').value = 'SafeValue'", in: formWebView)
        let token = try await text("#load-token", in: formTab)

        let otherTab = try await openTabAndWait(fixtureURL("/page-b"))
        let browser = try browser
        XCTAssertEqual(browser.tabs.first?.id, otherTab.id, "New tabs land at the top of Today")
        XCTAssertNil(formWebView.shownWindow, "Background tab's web view is out of sight, not destroyed")

        XCTAssertTrue(driver.pressElement(identifier: "aere.tabRow.\(formTab.id.uuidString)", in: window))
        XCTAssertEqual(browser.selectedTabID, formTab.id)
        XCTAssertTrue(try webView(of: formTab) === formWebView, "Same WKWebView instance after switching back")
        XCTAssertNotNil(formWebView.shownWindow)
        let value = try await evaluateJavaScript("document.getElementById('name-input').value", in: formWebView) as? String
        XCTAssertEqual(value, "SafeValue", "Form state survives the switch")
        let tokenAfter = try await text("#load-token", in: formTab)
        XCTAssertEqual(tokenAfter, token, "No reload on switch")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/form"), 1)

        // ⌘1 selects the top tab; close via the row's × selects the neighbour; ⌘⇧T reopens.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "1", modifierFlags: .command, in: window))
        XCTAssertEqual(browser.selectedTabID, otherTab.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.tabCloseButton.\(otherTab.id.uuidString)", in: window))
        XCTAssertEqual(browser.tabs.count, 1)
        XCTAssertEqual(browser.selectedTabID, formTab.id)
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(otherTab.id.uuidString)", in: window))

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "T", modifierFlags: [.command, .shift], in: window))
        let reopened = await waitUntil { browser.tabs.count == 2 && browser.selectedTab?.state.title == "Page B" }
        XCTAssertTrue(reopened, "⌘⇧T reopens the closed tab")

        // ⌘W closes tabs down to the start page.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, in: window))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, in: window))
        XCTAssertTrue(browser.tabs.isEmpty)
        XCTAssertNotNil(driver.findView(identifier: "aere.heroMark", in: window), "Start page returns with no tabs")
        XCTAssertTrue(window.isVisible)
    }

    func browserShellSmoke_browserShortcutsWinOverAFocusedWebField() async throws {
        let window = try await locateMainWindow()
        let tab = try await openTabAndWait(fixtureURL("/form"))
        let webView = try webView(of: tab)
        window.makeFirstResponder(webView)
        _ = try await evaluateJavaScript("document.getElementById('name-input').focus(); 0", in: webView)
        let focused = try await evaluateJavaScript("document.activeElement && document.activeElement.id", in: webView) as? String
        XCTAssertEqual(focused, "name-input")

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, in: window))
        let opened = await waitUntil { self.commandBarPanel() != nil }
        XCTAssertTrue(opened, "⌘L reaches the browser even while a page field has focus")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        _ = await waitUntil { self.commandBarPanel() == nil }

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, in: window))
        XCTAssertTrue(try browser.isSidebarCollapsed, "⌘S is the browser's, not the page's save")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "s", modifierFlags: .command, in: window))
        XCTAssertFalse(try browser.isSidebarCollapsed)
        XCTAssertFalse(NSApp.isActive)
    }

    func browserShellSmoke_safariUserAgentOnTheWireAndInJavaScript() async throws {
        let tab = try await openTabAndWait(fixtureURL("/user-agent"))
        let httpUA = try await text("#http-ua", in: tab) ?? ""
        let jsUA = try await text("#js-ua", in: tab) ?? ""
        XCTAssertEqual(httpUA, jsUA)
        XCTAssertTrue(httpUA.hasPrefix("Mozilla/5.0 (Macintosh;"), httpUA)
        XCTAssertTrue(httpUA.contains("AppleWebKit/605.1.15"), httpUA)
        XCTAssertTrue(httpUA.contains("Version/"), httpUA)
        XCTAssertTrue(httpUA.hasSuffix("Safari/605.1.15"), httpUA)
        XCTAssertFalse(httpUA.contains("Aere"), "Don't advertise a niche UA that sites mis-sniff")
    }

    /// (M17) The injected scripts are built once without comment lines, blank lines and indentation
    /// (`AerePageScript.compact`): they still parse and install, every part of the "aere"-world script runs, and the
    /// page-world Notification shim still hides `window.webkit`.
    func browserShellSmoke_compactedPageScriptsParseAndInstall() async throws {
        for (name, script) in [("aere", AerePageScript.source), ("notifications", NotificationPageScript.source(bake: nil))] {
            let lines = script.split(separator: "\n", omittingEmptySubsequences: false)
            XCTAssertFalse(script.contains("`"), "\(name): no template literal, so no line is string content")
            XCTAssertFalse(lines.contains { $0.isEmpty || $0.hasPrefix(" ") || $0.hasPrefix("\t") || $0.hasPrefix("//") },
                           "\(name): compacted")
            print("M17-METRIC script=\(name) bytes=\(script.utf8.count) lines=\(lines.count)")
        }
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        let parts = await webTab.evaluateInAereWorld("""
            return [String(window.__aereInstalled === true), typeof window.__aerePasswords, typeof window.__aereAddresses,
                    typeof window.__aereTranslate, typeof window.__aereMedia].join(',');
            """) as? String
        XCTAssertEqual(parts, "true,object,object,object,object", "Every part of the page script ran")
        let pageWorld = try await evaluateJavaScript("typeof Notification + ',' + typeof window.webkit",
                                                     in: webView(of: tab)) as? String
        XCTAssertEqual(pageWorld, "function,undefined", "The Notification shim ran in the page world")
        // WebGL: maps and 3D pages go blank when a setting or a WebKit update takes it away.
        let webGL = try await evaluateJavaScript("""
            (() => { const gl = document.createElement('canvas').getContext('webgl2'); if (!gl) return 'none';
              gl.clearColor(0, 1, 0, 1); gl.clear(gl.COLOR_BUFFER_BIT); const p = new Uint8Array(4);
              gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, p); return Array.from(p).join(','); })()
            """, in: webView(of: tab)) as? String
        XCTAssertEqual(webGL, "0,255,0,255", "A page can draw with WebGL")
    }

    func browserShellSmoke_popupOpensAsRelatedTabWithOpenerAndClosesItself() async throws {
        let browser = try browser
        let opener = try await openTabAndWait(fixtureURL("/oauth-start"))
        _ = try await evaluateJavaScript("document.getElementById('open-popup').click()", in: webView(of: opener))

        let popupOpened = await waitUntil { browser.tabs.count == 2 }
        XCTAssertTrue(popupOpened, "window.open should create a tab via createWebViewWith")
        let popup = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(popup.openerID, opener.id)
        XCTAssertEqual(browser.tabs.firstIndex { $0.id == popup.id }, browser.tabs.firstIndex { $0.id == opener.id }.map { $0 + 1 },
                       "Popup sits right below its opener")
        let loaded = await waitForLoad(of: popup, title: "OAuth Popup")
        XCTAssertTrue(loaded)
        let status = try await text("#opener-status", in: popup)
        XCTAssertEqual(status, "OPENER_OK;COOKIE_OK", "window.opener and the session cookie survive into the popup")

        _ = try await evaluateJavaScript("document.getElementById('approve-oauth').click()", in: webView(of: popup))
        let closed = await waitUntil { browser.tabs.count == 1 }
        XCTAssertTrue(closed, "window.close() closes the popup tab")
        XCTAssertEqual(browser.selectedTabID, opener.id, "Focus returns to the opener")
        let authed = await waitUntilAsync {
            (try? await self.text("#oauth-status", in: opener)) == "authed:tok_123"
        }
        XCTAssertTrue(authed, "postMessage from the popup reaches the opener")

        // target=_blank links take the same path.
        let home = try await openTabAndWait(fixtureURL("/"))
        _ = try await evaluateJavaScript("document.getElementById('to-peek').click()", in: webView(of: home))
        let blankOpened = await waitUntil { browser.selectedTab?.state.title == "Fold Target" }
        XCTAssertTrue(blankOpened)
        XCTAssertEqual(browser.selectedTab?.openerID, home.id)
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    func browserShellSmoke_webContentCrashShowsBannerOnlyInThatTabAndReloadRecovers() async throws {
        let window = try await locateMainWindow()
        let safeTab = try await openTabAndWait(fixtureURL("/form"))
        _ = try await evaluateJavaScript("document.getElementById('name-input').value = 'SafeValue'", in: webView(of: safeTab))
        let crashTab = try await openTabAndWait(fixtureURL("/crash-oom", secondary: true))

        // SIGKILL this tab's WebContent process — a real crash, as an out-of-memory kill would be. (The PID comes
        // from WebKit SPI; WebKit's own _killWebContentProcess is reported as "requested by client" and does not
        // reach webViewWebContentProcessDidTerminate.)
        let pid = try XCTUnwrap(try webView(of: crashTab).value(forKey: "_webProcessIdentifier") as? Int32, "WebContent PID")
        let safePID = try XCTUnwrap(try webView(of: safeTab).value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertNotEqual(pid, safePID, "Each tab has its own WebContent process")
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)

        let crashed = await waitUntil(timeout: 10) { crashTab.state.isCrashed }
        XCTAssertTrue(crashed, "webViewWebContentProcessDidTerminate should mark the tab crashed")
        let banner = await waitUntil { self.driver.findView(identifier: "aere.crashBanner", in: window) != nil }
        XCTAssertTrue(banner)
        try saveWindow(window, "crash-banner")
        XCTAssertFalse(safeTab.state.isCrashed, "Other tabs keep running")

        // The banner belongs to the crashed tab only.
        XCTAssertTrue(driver.pressElement(identifier: "aere.tabRow.\(safeTab.id.uuidString)", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.crashBanner", in: window))
        let value = try await evaluateJavaScript("document.getElementById('name-input').value", in: webView(of: safeTab)) as? String
        XCTAssertEqual(value, "SafeValue")

        XCTAssertTrue(driver.pressElement(identifier: "aere.tabRow.\(crashTab.id.uuidString)", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.crashBanner", in: window))
        let before = fixtureServer.requestCount(matchingPath: "/crash-oom")
        XCTAssertTrue(driver.pressElement(identifier: "aere.crashReloadButton", in: window))
        let recovered = await waitUntil(timeout: 10) {
            !crashTab.state.isCrashed && !crashTab.state.isLoading
                && self.fixtureServer.requestCount(matchingPath: "/crash-oom") > before
        }
        XCTAssertTrue(recovered, "Reload Page brings the tab back")
        XCTAssertNil(driver.findView(identifier: "aere.crashBanner", in: window))
        let heading = try await text("h1", in: crashTab)
        XCTAssertEqual(heading, "CRASH-TARGET")
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    func browserShellSmoke_navigationErrorsForUnreachablePortAndUnknownScheme() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let tab = browser.openTab(url: URL(string: "http://127.0.0.1:1/unreachable")!)
        let failed = await waitUntil(timeout: 10) { tab.state.navigationFailure != nil && !tab.state.isLoading }
        XCTAssertTrue(failed, "Unreachable port should fail")
        // The banner is bound through ObservationLoop, which updates on a later run-loop turn.
        let bannerShown = await waitUntil { self.driver.findView(identifier: "aere.navigationErrorBanner", in: window) != nil }
        XCTAssertTrue(bannerShown, "The navigation error banner appears")
        XCTAssertEqual(driver.findView(identifier: "aere.loadingIndicator", in: window)?.accessibilityValue() as? String, "idle")
        try saveWindow(window, "navigation-error")

        // Retry goes back to the network (still failing) without crashing.
        XCTAssertTrue(driver.pressElement(identifier: "aere.navigationErrorRetryButton", in: window))

        // Unknown scheme typed by the user: no app opens it → explained, not crashed.
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        try typeInCommandBar("aere-invalid://nonexistent/path")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let schemeTab = try XCTUnwrap(browser.selectedTab)
        let explained = await waitUntil { schemeTab.state.navigationFailure?.domain == "AereNavigation" }
        XCTAssertTrue(explained, "Unknown schemes show a navigation error")
        let isShown = await waitUntil { self.driver.findView(identifier: "aere.navigationErrorBanner", in: window) != nil }
        XCTAssertTrue(isShown, "The banner follows the state a moment later")

        // A scheme some app handles (mailto:) is handed off (recorded under tests, never launched).
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let mailTab = browser.openTab(url: URL(string: "mailto:someone@example.com")!)
        let handedOff = await waitUntil { engine.externallyOpenedURLs.contains { $0.scheme == "mailto" } }
        if NSWorkspace.shared.urlForApplication(toOpen: URL(string: "mailto:x@example.com")!) != nil {
            XCTAssertTrue(handedOff, "mailto: should be handed to the mail app")
            XCTAssertNil(mailTab.state.navigationFailure)
        }

        // HTTP error statuses are pages, not failures.
        let notFound = try await openTabAndWait(fixtureURL("/status/404"))
        XCTAssertNil(notFound.state.navigationFailure)
        let notFoundHeading = try await text("h1", in: notFound)
        XCTAssertEqual(notFoundHeading, "STATUS-404")
        XCTAssertFalse(NSApp.isActive)
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    func browserShellSmoke_javaScriptDialogsAppearInsideTheTab() async throws {
        let window = try await locateMainWindow()
        let tab = try await openTabAndWait(fixtureURL("/dialogs"))
        let webView = try webView(of: tab)

        // Clicks are deferred with setTimeout: evaluateJavaScript would otherwise wait on the blocking dialog.
        func click(_ id: String) async throws {
            _ = try await evaluateJavaScript("setTimeout(function () { document.getElementById('\(id)').click(); }, 0); 0", in: webView)
        }
        func waitForSheet() async -> Bool {
            await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) != nil }
        }
        func result() async throws -> String? { try await text("#dialog-result", in: tab) }

        try await click("btn-alert")
        let alertShown = await waitForSheet()
        XCTAssertTrue(alertShown)
        XCTAssertEqual(driver.elementLabel(identifier: "aere.jsDialogMessage", in: window), "Hello from Aere")
        XCTAssertNil(driver.findView(identifier: "aere.jsDialogCancelButton", in: window), "alert has only OK")
        try saveWindow(window, "js-alert")
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
        let alertDone = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) == nil }
        XCTAssertTrue(alertDone)
        let alertResult = try await result()
        XCTAssertEqual(alertResult, "alert-ok")

        try await click("btn-confirm")
        _ = await waitForSheet()
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogCancelButton", in: window))
        _ = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) == nil }
        let confirmResult = try await result()
        XCTAssertEqual(confirmResult, "confirm-false")

        try await click("btn-prompt")
        _ = await waitForSheet()
        let input = try XCTUnwrap(driver.findView(identifier: "aere.jsDialogPromptInput", in: window) as? NSTextField)
        XCTAssertEqual(input.stringValue, "Ada", "Default text is pre-filled")
        input.stringValue = "Grace"
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
        _ = await waitUntil { self.driver.findView(identifier: "aere.jsDialogSheet", in: window) == nil }
        let promptResult = try await result()
        XCTAssertEqual(promptResult, "prompt-Grace")

        // Closing a tab with a dialog up answers it (no hung completion handler).
        try await click("btn-confirm")
        _ = await waitForSheet()
        try browser.closeTab(id: tab.id)
        XCTAssertNil(driver.findView(identifier: "aere.jsDialogSheet", in: window))
        XCTAssertFalse(NSApp.isActive)
    }

    func browserShellSmoke_attachmentDownloadLandsInTheDownloadsFolder() async throws {
        let browser = try browser
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let directory = AereAppController.shared.launchOptions.downloadsDirectory
        XCTAssertTrue(directory.path.hasPrefix("/tmp/aere-uitest-"), "Tests download into the isolated folder")

        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        tab.load(fixtureURL("/download/sample.txt"))
        let finished = await waitUntil(timeout: 10) { engine.downloads.items.last?.status == .finished }
        XCTAssertTrue(finished, "Content-Disposition: attachment should download")
        let item = try XCTUnwrap(engine.downloads.items.last)
        XCTAssertEqual(item.filename, "aere-sample.txt")
        let destination = try XCTUnwrap(item.destination)
        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL.path, directory.standardizedFileURL.path)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        XCTAssertEqual(attributes[.size] as? Int, 1024)
        XCTAssertEqual(tab.state.title, "Page A", "The page stays put when a link downloads")
        XCTAssertNil(tab.state.navigationFailure, "A download is not a failed navigation")

        // A second download never overwrites the first.
        tab.load(fixtureURL("/download/sample.txt"))
        let second = await waitUntil(timeout: 10) { engine.downloads.items.count == 2 && engine.downloads.items[1].status == .finished }
        XCTAssertTrue(second)
        XCTAssertEqual(engine.downloads.items[1].filename, "aere-sample (2).txt")
        await assertTabsMatchWebKit()
        await assertClosedTabsAreFreed()
    }

    func browserShellSmoke_fileInputUsesOpenPanelHook() async throws {
        let engine = try XCTUnwrap(try browser.engine as? WebKitTabEngine)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("aere-upload-\(UUID().uuidString).txt")
        try Data("upload".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var askedMultiple: Bool?
        engine.openPanelResponder = { parameters in
            askedMultiple = parameters.allowsMultipleSelection
            return [file]
        }

        let tab = try await openTabAndWait(fixtureURL("/upload"))
        _ = try await evaluateJavaScript("document.getElementById('file-input').click(); 0", in: webView(of: tab))
        let picked = await waitUntilAsync {
            (try? await self.text("#file-name", in: tab)) == file.lastPathComponent
        }
        XCTAssertTrue(picked, "runOpenPanelWith should hand the chosen file to the page")
        XCTAssertEqual(askedMultiple, false)
    }

    // MARK: - From M15FollowUpsE2ETests
    // M15 follow-ups (lessons #360–#369): a private Little Arc from an incognito window (#361), damaged Easel documents kept
    // (#362), Air Traffic Control leaves `rel="opener"` links alone (#363), and "Resend the form?" before a form is sent
    // again (#364).

    func m15FollowUps_reloadOrBackOntoAFormResultAsksBeforeSendingTheFormAgain() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let window = try mainWindow(of: browser)
        fixtureServer.registerRoute("/m15f/form") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>M15F Form</title></head><body>
              <form method="post" action="/m15f/result"><input name="order" value="tea"><button id="send">Send</button></form>
            </body></html>
            """)
        }
        let posts = LockedCounter()
        let gets = LockedCounter()
        fixtureServer.registerRoute("/m15f/result") { request in
            if request.method != "POST" { _ = gets.increment() }
            let count = request.method == "POST" ? posts.increment() : posts.value
            return .html("<!doctype html><title>Result \(count)</title><p>\(request.method) \(count)</p>",
                         headers: ["Cache-Control": "no-store"])
        }
        let tab = try await openTabAndWait(fixtureURL("/m15f/form"))
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        _ = try await driver.evaluateJavaScript("document.forms[0].submit(); 0", in: webView(of: tab))
        let first = await waitForLoad(of: tab, title: "Result 1")
        XCTAssertTrue(first)
        XCTAssertEqual(posts.value, 1)

        // Reload (⌘R): WebKit would POST again on its own; Aere asks first and sends nothing while it asks.
        XCTAssertTrue(browser.perform(.reload))
        let asked = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.formResubmitPrompt", in: window) != nil }
        XCTAssertTrue(asked, "Resend the form? is shown")
        XCTAssertEqual(webTab.formResubmitPromptCount, 1)
        let prompt = try XCTUnwrap(driver.findView(identifier: "aere.formResubmitPrompt", in: window) as? TabNoticeView)
        XCTAssertEqual(prompt.content.title, "Resend the form?")
        XCTAssertTrue(prompt.content.guardsAnswers)
        XCTAssertNil(window.firstResponder as? ScribbleNSButton, "No button takes focus")
        try button("aere.formResubmitResendButton", in: window).performClick(nil)
        XCTAssertNotNil(driver.findView(identifier: "aere.formResubmitPrompt", in: window), "An immediate press is ignored")
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(posts.value, 1, "Nothing sent while asking")
        try button("aere.formResubmitCancelButton", in: window).performClick(nil)
        let gone = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.formResubmitPrompt", in: window) == nil }
        XCTAssertTrue(gone)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(posts.value, 1, "Cancel sends nothing")
        XCTAssertEqual(tab.state.title, "Result 1")
        XCTAssertFalse(tab.state.isLoading)

        // Resend sends it again, once.
        XCTAssertTrue(browser.perform(.reload))
        let askedAgain = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.formResubmitPrompt", in: window) != nil }
        XCTAssertTrue(askedAgain)
        await waitUntilTakesAnswers("aere.formResubmitResendButton", in: window)
        try button("aere.formResubmitResendButton", in: window).performClick(nil)
        let second = await waitForLoad(of: tab, title: "Result 2")
        XCTAssertTrue(second)
        XCTAssertEqual(posts.value, 2)
        XCTAssertEqual(webTab.formResubmissionsAllowed, 1)

        // Back onto the result from another page: never sent again without an answer.
        tab.load(fixtureURL("/page-a"))
        let away = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(away)
        XCTAssertTrue(browser.perform(.back))
        let settled = await waitUntil(timeout: 5) {
            self.driver.findView(identifier: "aere.formResubmitPrompt", in: window) != nil
                || (tab.state.url?.path() == "/m15f/result" && !tab.state.isLoading)
        }
        XCTAssertTrue(settled)
        let backAsked = driver.findView(identifier: "aere.formResubmitPrompt", in: window) != nil
        print("M15F-METRIC back onto a POST result: \(backAsked ? "asked" : "shown without a request"), posts \(posts.value)")
        XCTAssertEqual(posts.value, 2, "Back sends nothing by itself")
        if backAsked {
            // A new address answers it with Cancel.
            tab.load(fixtureURL("/page-b"))
            let cancelled = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.formResubmitPrompt", in: window) == nil }
            XCTAssertTrue(cancelled)
            let pageB = await waitForLoad(of: tab, title: "Page B")
            XCTAssertTrue(pageB)
            XCTAssertEqual(posts.value, 2)
        }

        // A page script's location.reload() on a form result: WebKit loads the address again with GET (nothing to ask).
        tab.load(fixtureURL("/m15f/form"))
        _ = await waitForLoad(of: tab, title: "M15F Form")
        _ = try await driver.evaluateJavaScript("document.forms[0].submit(); 0", in: webView(of: tab))
        let third = await waitForLoad(of: tab, title: "Result 3")
        XCTAssertTrue(third)
        let getsBefore = gets.value
        _ = try await driver.evaluateJavaScript("setTimeout(() => location.reload(), 0); 0", in: webView(of: tab))
        let reloadedWithGet = await waitUntil(timeout: 5) { gets.value > getsBefore && !tab.state.isLoading }
        XCTAssertTrue(reloadedWithGet, "location.reload() of a POST result is a GET in WebKit")
        XCTAssertNil(driver.findView(identifier: "aere.formResubmitPrompt", in: window))
        XCTAssertEqual(posts.value, 3)

        // Closing the tab while it asks answers Cancel.
        _ = try await driver.evaluateJavaScript("location.href = '/m15f/form'; 0", in: webView(of: tab))
        _ = await waitForLoad(of: tab, title: "M15F Form")
        _ = try await driver.evaluateJavaScript("document.forms[0].submit(); 0", in: webView(of: tab))
        let fourth = await waitForLoad(of: tab, title: "Result 4")
        XCTAssertTrue(fourth)
        XCTAssertTrue(browser.perform(.reload))
        let askedLast = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.formResubmitPrompt", in: window) != nil }
        XCTAssertTrue(askedLast)
        await assertTabsMatchWebKit()
        browser.closeTab(id: tab.id)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(posts.value, 4, "Closing the tab answers Cancel")
    }

    // MARK: - From DailyChromeSmokeE2ETests
    // M5 / F3.4 daily-driver chrome: find in page, per-origin zoom, Reader, the downloads popover, remembered site
    // permissions and the Web Inspector hook.

    func matchLabel(in window: NSWindow) -> String? {
        (driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue
    }

    func waitForMatches(_ expected: String, in window: NSWindow) async -> Bool {
        await waitUntil { self.matchLabel(in: window) == expected }
    }

    func selection(in tab: BrowserTabHandle) async throws -> String? {
        try await evaluateJavaScript("window.getSelection().toString()", in: webView(of: tab)) as? String
    }

    func dailyChromeSmoke_findInPageCountsStepsWrapsMatchesCaseAndFollowsTheFocusedPane() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/find-target"))

        driver.sendKeyEquivalent(characters: "f", modifierFlags: .command, in: window)
        XCTAssertTrue(browser.isFindBarVisible)
        XCTAssertNotNil(driver.findView(identifier: "aere.findBar", in: window))
        let input = try textField("aere.findInput", in: window)
        driver.typeText("needle", into: input)
        let three = await waitForMatches("1 of 3", in: window)
        XCTAssertTrue(three, "Case-insensitive: 3 matches (got \(matchLabel(in: window) ?? "nil"))")
        let selected = try await selection(in: tab)
        XCTAssertEqual(selected?.lowercased(), "needle", "The match is selected in the page")

        for expected in ["2 of 3", "3 of 3", "1 of 3"] {
            XCTAssertTrue(driver.pressElement(identifier: "aere.findNextButton", in: window))
            let stepped = await waitForMatches(expected, in: window)
            XCTAssertTrue(stepped, "Next → \(expected) (got \(matchLabel(in: window) ?? "nil"))")
        }
        XCTAssertTrue(driver.pressElement(identifier: "aere.findPrevButton", in: window))
        let wrappedBack = await waitForMatches("3 of 3", in: window)
        XCTAssertTrue(wrappedBack)
        // Return / ⌘G go forward too.
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: input))
        let viaReturn = await waitForMatches("1 of 3", in: window)
        XCTAssertTrue(viaReturn)
        driver.sendKeyEquivalent(characters: "g", modifierFlags: .command, in: window)
        let viaCommandG = await waitForMatches("2 of 3", in: window)
        XCTAssertTrue(viaCommandG)

        // Match Case: "needle" no longer matches "Needle".
        XCTAssertTrue(driver.pressElement(identifier: "aere.findCaseSensitiveToggle", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.findCaseSensitiveToggle", in: window)?.accessibilityValue() as? String, "on")
        let caseSensitive = await waitForMatches("1 of 2", in: window)
        XCTAssertTrue(caseSensitive, "Case-sensitive: 2 matches (got \(matchLabel(in: window) ?? "nil"))")
        saveSnapshot(window: window, "m5-find")

        // Zero matches.
        driver.typeText("zz-not-on-page", into: input)
        let none = await waitForMatches("No matches", in: window)
        XCTAssertTrue(none)
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.findNextButton", in: window) as? NSButton).isEnabled)

        // Esc closes the bar and clears the selection.
        driver.typeText("needle", into: input)
        let again = await waitForMatches("1 of 2", in: window)
        XCTAssertTrue(again)
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        XCTAssertFalse(browser.isFindBarVisible)
        XCTAssertNil(driver.findView(identifier: "aere.findBar", in: window))
        let cleared = await waitUntilAsync { ((try? await self.selection(in: tab)) ?? "x") == "" }
        XCTAssertTrue(cleared)

        // In Split View it searches the focused pane, and follows focus.
        let pane0 = try await openTabAndWait(fixtureURL("/find/pane0"))
        let pane1 = try await openTabAndWait(fixtureURL("/find/pane1"))
        browser.selectTab(id: pane0.id)
        XCTAssertTrue(browser.addToSplit(pane1.id))
        XCTAssertEqual(browser.selectedTabID, pane1.id)
        driver.sendKeyEquivalent(characters: "f", modifierFlags: .command, in: window)
        driver.typeText("match", into: try textField("aere.findInput", in: window))
        let inPane1 = await waitForMatches("1 of 1", in: window)
        XCTAssertTrue(inPane1, "pane1 has one match (got \(matchLabel(in: window) ?? "nil"))")
        browser.focusPane(0)
        let inPane0 = await waitForMatches("1 of 2", in: window)
        XCTAssertTrue(inPane0, "Find follows the focused pane (got \(matchLabel(in: window) ?? "nil"))")
        XCTAssertFalse(NSApp.isActive)
    }

    func dailyChromeSmoke_zoomIsPerOriginShowsAnIndicatorAndPersists() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID)
        var browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/zoom/measure"))
        let baseWidth = try await text("#zoom-width", in: tab).flatMap(Int.init)

        driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, in: window)
        XCTAssertEqual(tab.pageZoom, 1.1, accuracy: 0.001)
        let indicator = try XCTUnwrap(driver.findView(identifier: "aere.zoomIndicator", in: window))
        XCTAssertFalse(indicator.isHidden)
        XCTAssertEqual(indicator.accessibilityValue() as? String, "110 %")
        driver.sendKeyEquivalent(characters: "+", modifierFlags: [.command, .shift], in: window)
        XCTAssertEqual(tab.pageZoom, 1.25, accuracy: 0.001)
        XCTAssertEqual(indicator.accessibilityValue() as? String, "125 %")
        let zoomedNarrower = await waitUntilAsync {
            guard let base = baseWidth, let now = (try? await self.text("#zoom-width", in: tab)).flatMap({ $0.flatMap(Int.init) })
            else { return false }
            return now < base
        }
        XCTAssertTrue(zoomedNarrower, "Zooming in narrows the page's CSS width")

        // Same origin: a new tab opens at 125 %. Another origin (localhost) stays at 100 %.
        let sameOrigin = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertEqual(sameOrigin.pageZoom, 1.25, accuracy: 0.001)
        XCTAssertEqual(try webView(of: sameOrigin).pageZoom, 1.25, accuracy: 0.001)
        let otherOrigin = try await openTabAndWait(fixtureURL("/zoom/measure", secondary: true))
        XCTAssertEqual(otherOrigin.pageZoom, 1, accuracy: 0.001, "Zoom is per origin")
        driver.sendKeyEquivalent(characters: "-", modifierFlags: .command, in: window)
        XCTAssertEqual(otherOrigin.pageZoom, 0.9, accuracy: 0.001)
        XCTAssertEqual(tab.pageZoom, 1.25, accuracy: 0.001, "The other origin keeps its zoom")

        // ⌘0 resets the origin (all its tabs).
        browser.selectTab(id: tab.id)
        driver.sendKeyEquivalent(characters: "0", modifierFlags: .command, in: window)
        XCTAssertEqual(tab.pageZoom, 1, accuracy: 0.001)
        XCTAssertEqual(sameOrigin.pageZoom, 1, accuracy: 0.001)
        XCTAssertEqual(indicator.accessibilityValue() as? String, "100 %")
        driver.sendKeyEquivalent(characters: "=", modifierFlags: .command, in: window)

        // Persisted (migration v3 site_settings) and restored after relaunch.
        let stored = (try await workspace.store?.storedSiteSettings()) ?? []
        let primaryOrigin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let secondaryOrigin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/", secondary: true)))
        XCTAssertEqual(stored.first { $0.origin == primaryOrigin }?.zoom ?? 0, 1.1, accuracy: 0.001)
        XCTAssertEqual(stored.first { $0.origin == secondaryOrigin }?.zoom ?? 0, 0.9, accuracy: 0.001)
        window = relaunchSession(storageID: storageID)
        browser = try self.browser
        let profileID = browser.currentSpace.profileID
        XCTAssertEqual(try workspace.pageZoom(for: fixtureURL("/zoom/measure"), profileID: profileID), 1.1, accuracy: 0.001)
        browser.selectTab(id: tab.id)
        let restored = try XCTUnwrap(browser.selectedTab)
        let reloaded = await waitForLoad(of: restored)
        XCTAssertTrue(reloaded)
        let restoredZoom = await waitUntil { abs(restored.pageZoom - 1.1) < 0.001 }
        XCTAssertTrue(restoredZoom, "Restored tab gets its origin's zoom (got \(restored.pageZoom))")
        XCTAssertFalse(NSApp.isActive)
    }

    func dailyChromeSmoke_readerShowsTheArticleOnlyAndIsDisabledElsewhere() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let readerButton = try XCTUnwrap(driver.findView(identifier: "aere.readerModeButton", in: window) as? NSButton)
        let article = try await openTabAndWait(fixtureURL("/article"))
        let available = await waitUntil { article.state.isReaderAvailable && readerButton.isEnabled }
        XCTAssertTrue(available, "An article page enables Reader")
        XCTAssertFalse(readerButton.isHidden, "(2026-12-09) The Reader glyph shows on a readable page")

        XCTAssertTrue(driver.pressElement(identifier: "aere.readerModeButton", in: window))
        let shown = await waitUntil { self.driver.findView(identifier: "aere.readerOverlay", in: window) != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(driver.findView(identifier: "aere.readerOverlay", in: window) as? ReaderCard)
        XCTAssertEqual(card.content.title, "Aere Architecture Deep Dive")
        XCTAssertEqual(card.content.byline, "By the Aere team")
        let text = card.textView.string
        XCTAssertTrue(text.contains("READER-BODY-TEXT"))
        XCTAssertTrue(text.contains("Reparenting"))
        XCTAssertTrue(text.contains("Paper Plane"))
        for clutter in ["NAV-CLUTTER", "AD-CLUTTER", "FOOTER-CLUTTER"] {
            XCTAssertFalse(text.contains(clutter), "Reader drops \(clutter)")
        }
        saveSnapshot(window: window, "m5-reader")
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        XCTAssertNil(driver.findView(identifier: "aere.readerOverlay", in: window))

        // A page without an article: disabled, and ⇧⌘R does nothing.
        let plain = try await openTabAndWait(fixtureURL("/page-a"))
        let settled = await waitUntil { !readerButton.isEnabled }
        XCTAssertTrue(settled)
        XCTAssertTrue(readerButton.isHidden, "(2026-12-09) …and leaves the pill on a page without an article")
        XCTAssertFalse(plain.state.isReaderAvailable)
        driver.sendKeyEquivalent(characters: "r", modifierFlags: [.command, .shift], in: window)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(driver.findView(identifier: "aere.readerOverlay", in: window))
        // Back on the article tab the button follows the selection.
        browser.selectTab(id: article.id)
        let reenabled = await waitUntil { readerButton.isEnabled }
        XCTAssertTrue(reenabled)
        XCTAssertFalse(NSApp.isActive)
    }

    func dailyChromeSmoke_downloadsPopoverShowsProgressCancelsRevealsAndClears() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let downloads = browser.engine.downloads

        browser.openTab(url: fixtureURL("/download/sample.txt"))
        let small = await waitUntil { downloads.items.first { $0.filename == "aere-sample.txt" }?.status == .finished }
        XCTAssertTrue(small)
        browser.openTab(url: fixtureURL("/download/slow-large.bin"))
        let started = await waitUntil { downloads.items.contains { $0.filename == "slow-large.bin" } }
        XCTAssertTrue(started)
        let slow = try XCTUnwrap(downloads.items.first { $0.filename == "slow-large.bin" })

        browser.showDownloads()
        XCTAssertNotNil(driver.findView(identifier: "aere.libraryCard", in: window))
        let rows = await waitUntil {
            self.driver.findView(identifier: self.downloadID(.row, "slow-large.bin"), in: window) != nil
                && self.driver.findView(identifier: self.downloadID(.row, "aere-sample.txt"), in: window) != nil
        }
        XCTAssertTrue(rows)
        let progressing = await waitUntil(timeout: 8) { slow.progress > 0.02 && slow.status == .inProgress }
        XCTAssertTrue(progressing, "The slow download reports progress (got \(slow.progress))")
        let slowRow = try XCTUnwrap(driver.findView(identifier: self.downloadID(.row, "slow-large.bin"), in: window))
        let showsPercent = await waitUntil { (slowRow.accessibilityValue() as? String)?.hasSuffix("%") == true }
        XCTAssertTrue(showsPercent)
        saveSnapshot(window: window, "m5-downloads")

        XCTAssertTrue(driver.pressElement(identifier: self.downloadID(.cancel, "slow-large.bin"), in: window))
        XCTAssertEqual(slow.status, .cancelled)
        // (2026-12-14) The drawer rebuilds the row when its state changes: read the one shown now.
        let rowCancelled = await waitUntil {
            self.driver.findView(identifier: self.downloadID(.row, "slow-large.bin"), in: window)?.accessibilityValue() as? String == "Cancelled"
        }
        XCTAssertTrue(rowCancelled)
        let partialGone = await waitUntil {
            slow.destination.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true
        }
        XCTAssertTrue(partialGone, "Cancelling removes the partial file")

        XCTAssertTrue(driver.pressElement(identifier: self.downloadID(.reveal, "aere-sample.txt"), in: window))
        XCTAssertEqual(downloads.revealedURLs.last?.lastPathComponent, "aere-sample.txt")

        XCTAssertTrue(driver.pressElement(identifier: "aere.library.clearDownloads", in: window))
        let clearedRows = await waitUntil {
            self.driver.findView(identifier: self.downloadID(.row, "slow-large.bin"), in: window) == nil
                && self.driver.findView(identifier: self.downloadID(.row, "aere-sample.txt"), in: window) == nil
        }
        XCTAssertTrue(clearedRows)
        XCTAssertTrue(downloads.items.isEmpty)
        XCTAssertFalse(NSApp.isActive)
    }

    func dailyChromeSmoke_sitePermissionDecisionsAreRememberedRevocableAndInspectorIsRequested() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let tab = try await openTabAndWait(fixtureURL("/permissions-cam-mic"))
        let webKitTab = try XCTUnwrap(tab as? WebKitTab)
        let origin = try XCTUnwrap(Workspace.origin(of: fixtureURL("/")))
        let profileID = browser.currentSpace.profileID

        // The same code path WebKit's camera/microphone/location delegate calls (no real capture: a grant would
        // raise a macOS privacy prompt on the desktop running the tests).
        var answers: [Bool] = []
        webKitTab.handlePermissionRequest([.microphone], origin: origin, displayHost: "127.0.0.1") { answers.append($0) }
        let prompted = await waitUntil { self.driver.findView(identifier: "aere.permissionPrompt", in: window) != nil }
        XCTAssertTrue(prompted, "First request asks")
        // (EN-2) A permission card ignores presses in its first moment.
        await waitUntilTakesAnswers("aere.permissionDenyButton", in: window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.permissionDenyButton", in: window))
        XCTAssertEqual(answers, [false])
        XCTAssertEqual(workspace.permissionDecision(.microphone, origin: origin, profileID: profileID), false)

        webKitTab.handlePermissionRequest([.microphone], origin: origin, displayHost: "127.0.0.1") { answers.append($0) }
        XCTAssertEqual(answers, [false, false], "A remembered deny answers at once")
        XCTAssertNil(tab.state.pendingPrompt)
        let stored = await workspace.store?.storedSiteSettings() ?? []
        XCTAssertEqual(stored.first { $0.origin == origin }?.permissions[.microphone], false)

        // Site Settings shows it and revokes it.
        let settingsButton = try XCTUnwrap(driver.findView(identifier: "aere.sitePermissionsButton", in: window) as? NSButton)
        XCTAssertTrue(settingsButton.isEnabled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.sitePermissionsButton", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.sitePermissionValue.microphone", in: window)?.accessibilityValue() as? String,
                       "Blocked")
        saveSnapshot(window: window, "m5-site-permissions")
        XCTAssertTrue(driver.pressElement(identifier: "aere.sitePermissionRevoke.microphone", in: window))
        XCTAssertNil(workspace.permissionDecision(.microphone, origin: origin, profileID: profileID))
        XCTAssertNil(driver.findView(identifier: "aere.sitePermissionValue.microphone", in: window))
        browser.dismissOverlay()

        // Asked again after revoking; a prompt cancelled by navigation isn't remembered.
        webKitTab.handlePermissionRequest([.microphone], origin: origin, displayHost: "127.0.0.1") { answers.append($0) }
        let promptedAgain = await waitUntil { tab.state.pendingPrompt != nil }
        XCTAssertTrue(promptedAgain)
        tab.load(fixtureURL("/page-a"))
        let navigated = await waitUntil { answers.count == 3 }
        XCTAssertTrue(navigated)
        XCTAssertEqual(answers.last, false)
        XCTAssertNil(workspace.permissionDecision(.microphone, origin: origin, profileID: profileID))

        // ⌥⌘I asks for Web Inspector (recorded under tests; the page is inspectable).
        _ = await waitForLoad(of: tab)
        XCTAssertTrue(try webView(of: tab).isInspectable)
        driver.sendKeyEquivalent(characters: "i", modifierFlags: [.command, .option], keyCode: 34, in: window)
        XCTAssertEqual((browser.engine as? WebKitTabEngine)?.inspectorRequests.last, tab.id)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From CommandBarV2SmokeE2ETests
    // M4 / F2.5: Command Bar v2 — FTS5 history ranked by frecency, open tabs, pinned items, favorites and
    // Spaces, with history arriving asynchronously and stale answers dropped.

    func rows(in panel: NSPanel) -> [(kind: String, title: String)] {
        (0..<CommandBarSuggestion.maxRows).compactMap { index in
            guard let row = driver.findView(identifier: "aere.commandBarResult.\(index)", in: panel) as? CommandBarRowView,
                  let suggestion = row.suggestion else { return nil }
            return (suggestion.kind.rawValue, suggestion.title)
        }
    }

    func currentRows() -> [(kind: String, title: String)] {
        commandBarPanel().map { rows(in: $0) } ?? []
    }

    func commandBarV2Smoke_historyRankedByFrecencyWithPinnedSpaceAndTabRows() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(AereAppController.shared.store)

        // History: "Zebra Two" visited three times, "Zebra One" once; both tabs then closed.
        let visits = try await openTabAndWait(fixtureURL("/page-a?title=Zebra%20One"))
        for _ in 0..<3 {
            visits.load(fixtureURL("/page-a?title=Zebra%20Two"))
            let loaded = await waitForLoad(of: visits, title: "Zebra Two")
            XCTAssertTrue(loaded)
            visits.load(fixtureURL("/page-b"))
            _ = await waitForLoad(of: visits, title: "Page B")
        }
        browser.closeTab(id: visits.id)
        let recorded = await waitUntilAsync { await store.historyCount() >= 3 }
        XCTAssertTrue(recorded)
        let hits = await store.searchHistory(profileID: browser.currentSpace.profileID, text: "zebra")
        XCTAssertEqual(hits.map(\.title), ["Zebra Two", "Zebra One"], "Frecency: more visits rank higher")
        XCTAssertEqual(hits.first?.visitCount, 3)

        // A pinned "Zebra Pinned" tab, an open "Zebra Open" tab and a "Zebra Space".
        let pinned = try await openTabAndWait(fixtureURL("/page-a?title=Zebra%20Pinned"))
        try chooseMenuItem("aere.menu.pin", for: .item(pinned.id), in: browser)
        let open = try await openTabAndWait(fixtureURL("/page-c?n=1"))
        _ = try await evaluateJavaScript("document.title = 'Zebra Open'; 0", in: webView(of: open))
        let retitled = await waitUntil { open.state.title == "Zebra Open" }
        XCTAssertTrue(retitled)
        let zebraSpace = try workspace.createSpace(name: "Zebra Space", theme: .red)

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        let panel = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar("zebra")
        let merged = await waitUntil { self.rows(in: panel).contains { $0.kind == "history" } }
        XCTAssertTrue(merged, "History rows arrive after the synchronous rows")
        let shown = rows(in: panel)
        XCTAssertEqual(shown.map(\.kind), ["search", "tab", "pinned", "space", "history", "history"], "\(shown)")
        XCTAssertEqual(shown.map(\.title), ["zebra", "Zebra Open", "Zebra Pinned", "Zebra Space", "Zebra Two", "Zebra One"])
        saveSnapshot(of: try XCTUnwrap(panel.contentView), "m4-command-bar-v2")

        // ↓↓↓ to the Space row and Return switches Space.
        for _ in 0..<3 { try commandBarCommand(#selector(NSResponder.moveDown(_:))) }
        XCTAssertEqual(browser.commandBar.selectedIndex, 3)
        XCTAssertEqual(driver.findView(identifier: "aere.commandBarResult.3", in: panel)?.accessibilityValue() as? String,
                       "selected")
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(browser.currentSpaceID, zebraSpace.id)

        // Back in Home: the pinned row selects (and wakes) the pinned tab; a history row opens a new tab.
        browser.switchToSpace(try XCTUnwrap(workspace.space(named: "Home")).id)
        browser.closeTab(id: pinned.id)
        XCTAssertFalse(pinned.isLoaded, "Closing a pinned tab only unloads it")
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        try typeInCommandBar("zebra pinned")
        let pinnedRow = await waitUntil { self.currentRows().contains { $0.kind == "pinned" } }
        XCTAssertTrue(pinnedRow)
        let pinnedIndex = try XCTUnwrap(rows(in: try XCTUnwrap(commandBarPanel())).firstIndex { $0.kind == "pinned" })
        for _ in 0..<pinnedIndex { try commandBarCommand(#selector(NSResponder.moveDown(_:))) }
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(browser.selectedTabID, pinned.id)
        XCTAssertTrue(try XCTUnwrap(browser.selectedTab).isLoaded, "Selecting an unloaded pinned item wakes it")

        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        try typeInCommandBar("zebra two")
        let historyRow = await waitUntil { self.currentRows().contains { $0.kind == "history" } }
        XCTAssertTrue(historyRow)
        let historyIndex = try XCTUnwrap(rows(in: try XCTUnwrap(commandBarPanel())).firstIndex { $0.kind == "history" })
        for _ in 0..<historyIndex { try commandBarCommand(#selector(NSResponder.moveDown(_:))) }
        let before = browser.tabs.count
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(browser.tabs.count, before + 1)
        let reopened = await waitForLoad(of: try XCTUnwrap(browser.selectedTab), title: "Zebra Two")
        XCTAssertTrue(reopened)
        XCTAssertFalse(NSApp.isActive)
    }

    func commandBarV2Smoke_slowHistoryAnswersForOldTextAreDiscarded() async throws {
        let window = try await locateMainWindow()
        let browser = try browser
        let store = try XCTUnwrap(AereAppController.shared.store)
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Quokka%20Facts"))
        tab.load(fixtureURL("/page-a?title=Quoll%20Facts"))
        _ = await waitForLoad(of: tab, title: "Quoll Facts")
        browser.closeTab(id: tab.id)
        let recorded = await waitUntilAsync { await store.historyCount() >= 2 }
        XCTAssertTrue(recorded)

        browser.commandBar.historyDelayForTesting = 0.4
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: .command, in: window))
        _ = await waitUntil { self.commandBarPanel() != nil }
        let panel = try XCTUnwrap(commandBarPanel())
        try typeInCommandBar("quo")
        // Typing continues before the first answer lands: the bar never waits for history.
        XCTAssertEqual(rows(in: panel).first?.kind, "search")
        try typeInCommandBar("quoll")
        XCTAssertEqual(rows(in: panel).first?.title, "quoll", "Synchronous rows follow every keystroke at once")

        let settled = await waitUntil(timeout: 3) { !browser.commandBar.isQueryingHistory }
        XCTAssertTrue(settled)
        XCTAssertGreaterThanOrEqual(browser.commandBar.discardedHistoryResults, 1, "The answer for \"quo\" was dropped")
        let history = rows(in: panel).filter { $0.kind == "history" }.map(\.title)
        XCTAssertEqual(history, ["Quoll Facts"], "Only the answer for the current text is shown")
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        browser.commandBar.historyDelayForTesting = 0
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From AdversarialPersistenceE2ETests
    // M7 Tier 5: the database at launch. A damaged `aere.sqlite` is moved aside and a fresh one started; a file from
    // a newer Aere (higher `user_version`) is left byte-for-byte untouched; an unwritable folder still launches. In
    // every case the app opens a working window and tells the user with `aere.storeIssueCard`.

    func root(for storageID: UUID) -> URL {
        URL(fileURLWithPath: "/tmp/aere-uitest-\(storageID.uuidString)", isDirectory: true)
    }

    func prepareRoot(_ storageID: UUID) throws -> URL {
        let root = root(for: storageID)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    func issueMessage(in window: NSWindow) -> String? {
        driver.elementLabel(identifier: "aere.storeIssueMessage", in: window)
            ?? (driver.findView(identifier: "aere.storeIssueMessage", in: window) as? NSTextField)?.stringValue
    }

    /// The window works: a tab opens and loads.
    func assertBrowsingWorks() async throws {
        let tab = try await openTabAndWait(fixtureURL("/page-a?title=Still%20Works"))
        XCTAssertEqual(tab.state.title, "Still Works")
    }

    func adversarialPersistence_corruptDatabaseIsMovedAsideAndAFreshOneStarts() async throws {
        let storageID = UUID()
        let root = try prepareRoot(storageID)
        let garbage = Data(repeating: 0x5A, count: 8192) + Data("not a database".utf8)
        try garbage.write(to: root.appendingPathComponent("aere.sqlite"))

        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let shown = await waitUntil { self.driver.findView(identifier: "aere.storeIssueCard", in: window) != nil }
        XCTAssertTrue(shown, "The user is told")
        await saveComposedSnapshot(window: window, "m7-store-corrupt")
        XCTAssertEqual(AereAppController.shared.storeIssue.map { if case .corruptMovedAside = $0 { true } else { false } }, true)

        // The damaged file is kept, renamed, with its bytes intact; a new database replaced it.
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let movedName = try XCTUnwrap(files.first { $0.hasPrefix("aere.sqlite.corrupt-") }, "Moved aside: \(files)")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(movedName)), garbage, "No data was lost")
        XCTAssertTrue(issueMessage(in: window)?.contains(movedName) == true, "The notice names the kept file")
        XCTAssertNotNil(AereAppController.shared.store, "A fresh store is open")

        XCTAssertTrue(driver.pressElement(identifier: "aere.storeIssueOKButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.storeIssueCard", in: window))
        try await assertBrowsingWorks()

        // The fresh database saves: the tab is back after a relaunch, and there is no second notice.
        try browser.workspace.saveSession()
        try XCTUnwrap(AereAppController.shared.store).flush()
        let again = relaunchSession(storageID: storageID)
        XCTAssertNil(AereAppController.shared.storeIssue)
        XCTAssertNil(driver.findView(identifier: "aere.storeIssueCard", in: again))
        let restored = try browser.workspace.items.values.contains { $0.title == "Still Works" }
        XCTAssertTrue(restored, "Tabs opened after the recovery are saved")
    }

    func adversarialPersistence_newerSchemaIsLeftUntouched() async throws {
        let storageID = UUID()
        let root = try prepareRoot(storageID)
        let file = root.appendingPathComponent("aere.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE future(x); INSERT INTO future VALUES (42); PRAGMA user_version = 999;",
                                    nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let before = try digest(file)
        let downloads = root.appendingPathComponent("Finished Downloads.json")
        let finished = DownloadCenter.FinishedRecord(id: UUID(), sourceURL: nil, filename: "a.pdf", originalFilename: nil, destination: "/a.pdf",
                                                     signature: nil, profileID: UUID(), startedAt: Date())
        try JSONEncoder().encode([finished]).write(to: downloads)
        let listed = try digest(downloads)

        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let shown = await waitUntil { self.driver.findView(identifier: "aere.storeIssueCard", in: window) != nil }
        XCTAssertTrue(shown)
        XCTAssertEqual(AereAppController.shared.storeIssue, .newerSchema(found: 999, supported: AereStore.schemaVersion))
        XCTAssertNil(AereAppController.shared.store, "This session doesn't write")
        XCTAssertTrue(issueMessage(in: window)?.contains("newer version") == true)
        await saveComposedSnapshot(window: window, "m7-store-newer")
        XCTAssertTrue(driver.pressElement(identifier: "aere.storeIssueOKButton", in: window))
        try await assertBrowsingWorks()

        teardownSession(removeStorage: false)
        XCTAssertEqual(try digest(file), before, "The newer file is byte-for-byte untouched")
        XCTAssertEqual(try digest(downloads), listed, "and so is the list of downloads, whose profile wasn't known")
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(files.contains { $0.contains("corrupt") }, "Not mistaken for a damaged file: \(files)")
        _ = startSession()
    }

    func adversarialPersistence_readOnlyFolderStillLaunches() async throws {
        let storageID = UUID()
        let root = try prepareRoot(storageID)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }

        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let shown = await waitUntil { self.driver.findView(identifier: "aere.storeIssueCard", in: window) != nil }
        XCTAssertTrue(shown, "The user is told nothing will be saved")
        guard case .unavailable = AereAppController.shared.storeIssue else {
            return XCTFail("Expected .unavailable, got \(String(describing: AereAppController.shared.storeIssue))")
        }
        XCTAssertNil(AereAppController.shared.store)
        XCTAssertTrue(issueMessage(in: window)?.contains("won't be saved") == true)
        XCTAssertTrue(driver.pressElement(identifier: "aere.storeIssueOKButton", in: window))
        try await assertBrowsingWorks()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("aere.sqlite").path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    }
}

/// A counter the fixture server's handlers (any thread) and the test share.
private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() -> Int { lock.withLock { count += 1; return count } }
}
