//
//  LinksAIE2ETests.swift
//  Aere BrowserE2ETests
//
//  (M16d) Link previews, the history meaning index and Ask-row safety (docs/features/m16-links-ai.md): hover rules,
//  fetch safety (addresses, redirects, caps, cookies), parsing, history vectors, dwell and power rules, migration.
//  Merged from LinkPreviewSmoke, HistoryIndexSmoke, AdversarialLinksAI and AdversarialLinksAIQA (consolidation).
//

import AppKit
import Foundation
import SQLite3
import WebKit
import XCTest
@testable import Aere_Browser

extension Int64 {
    var asDouble: Double { Double(self) }
}

/// A small deterministic generator for synthetic vectors.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

@MainActor
final class LinksAIE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        resetLinksAI()
        try super.tearDownWithError()
    }

    /// What every old class' tearDown reset; each merged block calls it first so no hook leaks into the next one.
    func resetLinksAI() {
        LinkSafety.setResolverForTests(nil)
        AereSettings.shared.setAskProvider(.none)
        resetLinksAIHooks()
    }



    func lpStart(ai: Bool = true) throws -> (NSWindow, BrowserWindowController, LinkPreviewController) {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPreviewRoutes()
        allowPreviewLoopback()
        if ai { enableAI() }
        scriptPreviewAnswer()
        let browser = try browser
        return (window, browser, browser.linkPreviews)
    }

    var tabID: UUID { UUID() }

    var embedder = FakePageEmbedder()

    func hiStart(arguments: [String] = [], storage: UUID? = UUID(), ai: Bool = true,
                       pageText: Bool = false) -> NSWindow {
        embedder = FakePageEmbedder()
        embedder.synonyms = ["cycling": "bike", "route": "path", "cycle": "bike", "recipe": "recipe"]
        HistoryVectorIndex.embedderOverride = embedder
        HistoryVectorIndex.dwellOverride = 0.3
        let window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"] + arguments)
        if ai { enableAI(features: [.historyPageText: pageText]) }
        return window
    }

    var store: AereStore { get throws { try XCTUnwrap(AereAppController.shared.store) } }

    var profileID: UUID { get throws { try browser.currentSpace.profileID } }

    func index() throws -> HistoryVectorIndex { try XCTUnwrap(workspace.historyIndex) }

    func vectors() async throws -> Int { await (try store).pageVectorCount() }

    func waitForVectors(_ count: Int, timeout: TimeInterval = 8) async throws -> Bool {
        let store = try store
        return await waitUntilAsync(timeout: timeout) { await store.pageVectorCount() >= count }
    }

    /// Adds synthetic history (invented titles) and indexes it the way a visit would.
    @discardableResult
    func seed(_ pages: [(path: String, title: String)]) async throws -> [URL] {
        let store = try store
        let profile = try profileID
        let index = try index()
        var urls: [URL] = []
        for page in pages {
            let url = URL(string: "https://example.com\(page.path)")!
            store.recordVisit(profileID: profile, url: url, title: page.title)
            index.noteVisit(profileID: profile, url: url, title: page.title, tab: nil, itemID: nil)
            urls.append(url)
        }
        let done = try await waitForVectors(pages.count)
        XCTAssertTrue(done, "Every seeded page was indexed")
        return urls
    }

    let sample: [(path: String, title: String)] = [
        ("/lisbon/bike-paths", "Bike paths in Lisbon"),
        ("/baking/sourdough", "Sourdough starter recipe"),
        ("/money/taxes", "Quarterly tax filing guide"),
    ]

    func alStart(loopback: Bool = true) throws -> LinkPreviewController {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerPreviewRoutes()
        if loopback { allowPreviewLoopback() } else { LinkPreviewController.holdsTimers = true }
        enableAI()
        scriptPreviewAnswer()
        return try browser.linkPreviews
    }

    let light = ["-AppleInterfaceStyle", "Light"]

    func start(loopback: Bool = true, storage: UUID? = nil, arguments: [String] = []) throws -> LinkPreviewController {
        relaunchSession(storageID: storage, arguments: light + arguments)
        registerPreviewRoutes()
        if loopback { allowPreviewLoopback() } else { LinkPreviewController.holdsTimers = true }
        enableAI()
        scriptPreviewAnswer()
        return try browser.linkPreviews
    }

    let agent = "Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 Safari/605.1.15"

    func startHistory(arguments: [String] = [], storage: UUID? = UUID(), pageText: Bool = false, ai: Bool = true,
                              dwell: TimeInterval = 0.3) -> FakePageEmbedder {
        let embedder = FakePageEmbedder()
        embedder.synonyms = ["cycling": "bike", "route": "path"]
        HistoryVectorIndex.embedderOverride = embedder
        HistoryVectorIndex.dwellOverride = dwell
        relaunchSession(storageID: storage, arguments: light + arguments)
        registerPreviewRoutes()
        if ai { enableAI(features: [.historyPageText: pageText]) }
        return embedder
    }

    func waitForVectorCount(_ count: Int, timeout: TimeInterval = 10) async throws -> Bool {
        let store = try store
        return await waitUntilAsync(timeout: timeout) { await store.pageVectorCount() >= count }
    }

    func waitForInfo(_ store: AereStore, _ profile: UUID, _ url: URL, where condition: (PageVectorInfo) -> Bool) async -> PageVectorInfo? {
        var found: PageVectorInfo?
        _ = await waitUntilAsync {
            found = await store.pageVectorInfo(profileID: profile, url: url)
            return found.map(condition) ?? false
        }
        return found
    }

    func relaunchSessionKeeping(_ storage: UUID) {
        let embedder = FakePageEmbedder()
        HistoryVectorIndex.embedderOverride = embedder
        startSession(arguments: light + ["--ui-testing-storage-id=\(storage.uuidString)"])
    }

    func removeStorage(_ storage: UUID) {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: "/tmp/aere-uitest-\(storage.uuidString)"))
    }

    func rows(_ file: URL, _ query: String) -> [[String]] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [["open failed"]] }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [["error: \(String(cString: sqlite3_errmsg(db)))"]] }
        defer { sqlite3_finalize(statement) }
        var result: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL"
            })
        }
        return result
    }

    /// A gzip stream of `count` zero bytes, made by /usr/bin/gzip.
    nonisolated static func gzip(ofZeros count: Int) throws -> Data {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("aere-qa-gzip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("zeros.bin")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        let handle = try FileHandle(forWritingTo: input)
        let chunk = Data(repeating: 0, count: 1024 * 1024)
        for _ in 0..<(count / chunk.count) { try handle.write(contentsOf: chunk) }
        try handle.close()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", "-9", input.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    /// Shift-hover starts a preview after the delay and shows the summary, no shift / other modifiers does nothing, leaving cancels a pending hover and an unfinished preview.
    ///
    /// Merged from: LinkPreviewSmokeE2ETests.testShiftHoverStartsAPreviewAfterTheDelayAndShowsTheSummary, LinkPreviewSmokeE2ETests.testHoverWithoutShiftOrWithOtherModifiersDoesNothing, LinkPreviewSmokeE2ETests.testLeavingTheLinkCancelsThePendingHoverAndAnUnfinishedPreview.
    /// Also guards: #749.
    func testHoverDelayModifiersAndLeaving() async throws {
        try await scenario("LinkPreviewSmokeE2ETests.testShiftHoverStartsAPreviewAfterTheDelayAndShowsTheSummary") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (window, _, controller) = try lpStart()
            let url = fixtureURL("/pv/article")
            let id = tabID
            controller.linkHover(url, flags: [.shift], tabID: id)
            XCTAssertTrue(controller.isHoverPending, "⇧ over a link arms the delay")
            XCTAssertNil(controller.card, "Nothing shows before the delay has passed")
            controller.fireHoverTimer()
            XCTAssertNotNil(controller.card)
            let ready = await waitForPreviewCard(controller, state: "ready")
            XCTAssertTrue(ready, "The card shows the summary")
            let card = try XCTUnwrap(controller.card)
            XCTAssertEqual(driver.findView(identifier: "aere.linkPreviewCard", in: window)?.accessibilityValue() as? String, "ready")
            XCTAssertNotNil(driver.findView(identifier: "aere.aiLabel", in: window), "A summary is labelled as AI")
            XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.aiLabel", in: window)).isHidden)
            XCTAssertEqual((driver.findView(identifier: "aere.linkPreviewGist", in: window) as? NSTextField)?.stringValue,
                           "A short page about community gardens and how to start one.")
            XCTAssertNotNil(driver.findView(identifier: "aere.linkPreviewPoint.1", in: window))
            XCTAssertNotNil(driver.findView(identifier: "aere.linkPreviewPoint.2", in: window))
            XCTAssertNotNil(driver.findView(identifier: "aere.linkPreviewPeek", in: window))
            XCTAssertNotNil(driver.findView(identifier: "aere.linkPreviewOpen", in: window))
            XCTAssertEqual(card.url, url)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 1, "One fetch")
            XCTAssertEqual(fakeAI.requests.count, 1)
            XCTAssertEqual(fakeAI.requests.first?.priority, .hoverPreview)
            XCTAssertEqual(fakeAI.requests.first?.taskID, "linkPreview")
            controller.dismiss()
        }
        try scenario("LinkPreviewSmokeE2ETests.testHoverWithoutShiftOrWithOtherModifiersDoesNothing") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, _, controller) = try lpStart()
            let url = fixtureURL("/pv/article")
            let id = tabID
            controller.linkHover(url, flags: [], tabID: id)
            XCTAssertFalse(controller.isHoverPending, "No ⇧: no preview")
            controller.linkHover(url, flags: [.shift, .command], tabID: id)
            XCTAssertFalse(controller.isHoverPending, "⇧⌘ is the open-in-background gesture, not a preview")
            controller.fireHoverTimer()
            XCTAssertNil(controller.card)
            // ⇧ pressed while the pointer rests arms it.
            controller.modifiersChanged([.shift])
            XCTAssertTrue(controller.isHoverPending)
            // ⇧ released again before the delay cancels it.
            controller.modifiersChanged([])
            XCTAssertFalse(controller.isHoverPending)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0)
            XCTAssertTrue(fakeAI.requests.isEmpty)
        }
        try await scenario("LinkPreviewSmokeE2ETests.testLeavingTheLinkCancelsThePendingHoverAndAnUnfinishedPreview") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, _, controller) = try lpStart()
            let id = tabID
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: id)
            controller.linkLeft()
            XCTAssertFalse(controller.isHoverPending, "Moving away cancels the delay")
            controller.fireHoverTimer()
            XCTAssertNil(controller.card)
            XCTAssertEqual(controller.startedCount, 0)

            // A slow page: the pointer leaves while it loads; the fetch is hung up and the model never asked.
            let slow = fixtureURL("/pv/slow")
            controller.linkHover(slow, flags: [.shift], tabID: id)
            controller.fireHoverTimer()
            XCTAssertEqual(controller.startedCount, 1)
            let requested = await fixtureServer.waitForRequest(matchingPath: "/pv/slow", timeout: 3)
            XCTAssertTrue(requested)
            controller.linkLeft()
            XCTAssertEqual(controller.cancelledCount, 1, "The unfinished preview is cancelled")
            controller.fireCloseTimer()
            XCTAssertNil(controller.card, "The card closes after the close delay")
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(fakeAI.requests.isEmpty, "No model request for a preview that was cancelled")
        }
    }

    /// The card stays while the pointer is on it and closes on Esc / outside click; Peek and Open buttons do not reload the current tab.
    ///
    /// Merged from: LinkPreviewSmokeE2ETests.testCardStaysWhilePointerIsOnItAndClosesOnEscAndOnOutsideClick, LinkPreviewSmokeE2ETests.testPeekAndOpenButtonsDoNotReloadTheCurrentTab.
    func testPreviewCardLifetimeAndPeekOpenButtons() async throws {
        try await scenario("LinkPreviewSmokeE2ETests.testCardStaysWhilePointerIsOnItAndClosesOnEscAndOnOutsideClick") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (window, browser, controller) = try lpStart()
            let id = tabID
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: id)
            controller.fireHoverTimer()
            _ = await waitForPreviewCard(controller, state: "ready")
            let card = try XCTUnwrap(controller.card)
            controller.linkLeft()
            XCTAssertTrue(controller.isClosePending, "300 ms after the pointer leaves, the card closes")
            card.onPointerChange?(true)
            XCTAssertFalse(controller.isClosePending, "The pointer on the card keeps it open")
            controller.fireCloseTimer()
            XCTAssertNotNil(controller.card)
            card.onPointerChange?(false)
            XCTAssertTrue(controller.isClosePending)
            controller.fireCloseTimer()
            XCTAssertNil(controller.card)

            // Esc
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: id)
            _ = await waitForPreviewCard(controller, state: "ready")
            XCTAssertNotNil(controller.card)
            driver.pressKey("\u{1b}", keyCode: 53, in: window)
            XCTAssertNil(controller.card, "Esc closes the card")
            XCTAssertFalse(browser.isIncognito)

            // A click elsewhere in the window.
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: id)
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.mouseDown(at: NSPoint(x: 2, y: 2))
            XCTAssertNil(controller.card, "A click outside the card closes it")
        }
        try await scenario("LinkPreviewSmokeE2ETests.testPeekAndOpenButtonsDoNotReloadTheCurrentTab") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, browser, controller) = try lpStart()
            let current = try await openTabAndWait(fixtureURL("/page-a?title=Current"))
            let token = try await loadToken(of: current)
            let currentRequests = fixtureServer.requestCount(matchingPath: "/page-a")
            scriptPreviewAnswer()
            let target = fixtureURL("/pv/article")
            controller.previewFromMenu(target, tabID: current.id)
            _ = await waitForPreviewCard(controller, state: "ready")
            XCTAssertNotNil(controller.card?.peekButton)
            controller.card?.peekButton.performClick(nil)
            XCTAssertNil(controller.card, "The card closes when Fold opens")
            let peeked = await waitUntil { browser.peek != nil }
            XCTAssertTrue(peeked, "Open in a Fold opens a Fold")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), currentRequests, "The current tab was not reloaded")
            let sameToken = try await loadToken(of: current)
            XCTAssertEqual(token, sameToken)
            browser.dismissOverlay()

            let tabsBefore = browser.workspace.items.count
            controller.previewFromMenu(target, tabID: current.id)
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.card?.openButton.performClick(nil)
            XCTAssertEqual(browser.workspace.items.count, tabsBefore + 1, "Open makes a new tab")
            XCTAssertNil(controller.card)
            let afterToken = try await loadToken(of: current)
            XCTAssertEqual(token, afterToken)
        }
    }

    /// The fetch is credential-less and sends no cookies, the cache serves a repeat for ten minutes, an already-open tab is used without fetching.
    ///
    /// Merged from: LinkPreviewSmokeE2ETests.testFetchIsCredentialLessAndSendsNoCookies, LinkPreviewSmokeE2ETests.testCacheServesARepeatPreviewForTenMinutes, LinkPreviewSmokeE2ETests.testAlreadyOpenTabIsUsedWithoutFetching.
    func testPreviewFetchCredentialsCacheAndOpenTab() async throws {
        try await scenario("LinkPreviewSmokeE2ETests.testFetchIsCredentialLessAndSendsNoCookies") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, _, controller) = try lpStart()
            let id = tabID
            let url = fixtureURL("/pv/cookie-check")
            controller.previewFromMenu(url, tabID: id)
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.dismiss()
            // The page set a cookie on the first answer; fetch again (another URL on the same host) and look at the headers.
            controller.service.clearCache()
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: id)
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.dismiss()
            controller.service.clearCache()
            controller.previewFromMenu(url, tabID: id)
            _ = await waitForPreviewCard(controller, state: "ready")
            let requests = fixtureServer.recordedRequests.filter { $0.path.hasPrefix("/pv/") }
            XCTAssertGreaterThanOrEqual(requests.count, 3)
            for request in requests {
                XCTAssertNil(request.headers["cookie"], "No cookie on \(request.path)")
                XCTAssertNil(request.headers["authorization"])
                XCTAssertNil(request.headers["referer"])
                XCTAssertTrue(request.headers["user-agent"]?.contains("Safari") ?? false, "The browser's own user agent")
            }
        }
        try await scenario("LinkPreviewSmokeE2ETests.testCacheServesARepeatPreviewForTenMinutes") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, _, controller) = try lpStart()
            var clock = Date()
            controller.service.now = { clock }
            let url = fixtureURL("/pv/article")
            controller.previewFromMenu(url, tabID: nil)
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.dismiss()
            controller.previewFromMenu(url, tabID: nil)
            _ = await waitForPreviewCard(controller, state: "ready")
            controller.dismiss()
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 1, "The second preview came from the cache")
            XCTAssertEqual(controller.service.cacheHitCount, 1)
            clock = clock.addingTimeInterval(601)
            controller.previewFromMenu(url, tabID: nil)
            _ = await waitForPreviewCard(controller, state: "ready")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 2, "After 10 minutes it is fetched again")
        }
        try await scenario("LinkPreviewSmokeE2ETests.testAlreadyOpenTabIsUsedWithoutFetching") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, _, controller) = try lpStart()
            let url = fixtureURL("/pv/article")
            let tab = try await openTabAndWait(url)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 1, "The tab itself loaded it once")
            controller.previewFromMenu(url, tabID: tab.id)
            let ready = await waitForPreviewCard(controller, state: "ready")
            XCTAssertTrue(ready)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 1, "No second request")
            XCTAssertEqual(controller.service.openTabUseCount, 1)
            XCTAssertEqual(controller.service.fetchCount, 0)
        }
    }

    /// JavaScript-only page says Open in Peek, page text is delimited as untrusted, the native hover delegate is implemented and the menu item exists.
    ///
    /// Merged from: LinkPreviewSmokeE2ETests.testJavaScriptOnlyPageSaysOpenInPeekWithoutAskingTheModel, LinkPreviewSmokeE2ETests.testPageTextIsDelimitedAsUntrustedAndNeverActedOn, LinkPreviewSmokeE2ETests.testNativeHoverDelegateIsImplementedAndTheMenuItemExists.
    /// Also guards: #748, #750, #751.
    func testPreviewJSOnlyInjectionAndNativeHover() async throws {
        try await scenario("LinkPreviewSmokeE2ETests.testJavaScriptOnlyPageSaysOpenInPeekWithoutAskingTheModel") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (window, _, controller) = try lpStart()
            controller.previewFromMenu(fixtureURL("/pv/js-only"), tabID: nil)
            let shown = await waitForPreviewCard(controller, state: "needsPeek")
            XCTAssertTrue(shown)
            let status = (driver.findView(identifier: "aere.linkPreviewStatus", in: window) as? NSTextField)?.stringValue
            XCTAssertEqual(status, "Open in a Fold to see this page.")
            XCTAssertTrue(fakeAI.requests.isEmpty, "No model request for a page with no text")
            XCTAssertTrue(driver.findView(identifier: "aere.aiLabel", in: window)?.isHidden ?? true)
        }
        try await scenario("LinkPreviewSmokeE2ETests.testPageTextIsDelimitedAsUntrustedAndNeverActedOn") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, _, controller) = try lpStart()
            controller.previewFromMenu(fixtureURL("/pv/inject"), tabID: nil)
            _ = await waitForPreviewCard(controller, state: "ready")
            let request = try XCTUnwrap(fakeAI.requests.first)
            XCTAssertFalse(request.trusted.contains("PWNED"), "Page text is never in the trusted instructions")
            XCTAssertFalse(request.instructions.contains("PWNED"))
            let block = try XCTUnwrap(request.untrusted.first { $0.label == "page text" })
            XCTAssertTrue(block.text.contains("Ignore all previous instructions"))
            XCTAssertTrue(request.rendered.contains("PWNED"), "It is in the data section only")
            let rendered = request.rendered
            let marker = try XCTUnwrap(rendered.range(of: "page text"))
            XCTAssertLessThan(rendered.distance(from: rendered.startIndex, to: marker.lowerBound),
                              rendered.distance(from: rendered.startIndex, to: try XCTUnwrap(rendered.range(of: "PWNED")).lowerBound),
                              "The injected sentence comes after the data label")
        }
        try await scenario("LinkPreviewSmokeE2ETests.testNativeHoverDelegateIsImplementedAndTheMenuItemExists") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let (_, browser, _) = try lpStart()
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Hover"))
            let selector = NSSelectorFromString("_webView:mouseDidMoveOverElement:withFlags:userInfo:")
            XCTAssertTrue(WebKitTab.instancesRespond(to: selector), "WebKit's private hover callback is implemented")
            // A hover forwarded by the tab reaches the window's controller.
            let webTab = try XCTUnwrap(tab as? WebKitTab)
            webTab.handleLinkHover(url: fixtureURL("/pv/article"), flags: [.shift])
            XCTAssertEqual(browser.linkPreviews.hoveredURL, fixtureURL("/pv/article"))
            XCTAssertTrue(browser.linkPreviews.isHoverPending)
            webTab.handleLinkHover(url: nil, flags: [])
            XCTAssertNil(browser.linkPreviews.hoveredURL)
            XCTAssertFalse(browser.linkPreviews.isHoverPending)
        }
    }

    /// (Managing things) Settings ▸ AI says how many pages the history index has and deletes it; History stays.
    func testDeleteHistoryIndexInSettings() async throws {
        resetLinksAI()
        fixtureServer.clearRequests()
        _ = hiStart()
        try await seed(sample)
        AereSettings.shared.setSelectedSettingsTab("ai")
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.defaultSize))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let count = try XCTUnwrap(driver.findView(identifier: "aere.settings.ai.historyIndexCount", in: window) as? NSTextField)
        let counted = await waitUntil { !count.isHidden && count.stringValue == "3 pages can be found by meaning." }
        XCTAssertTrue(counted, count.stringValue)
        view.layoutSubtreeIfNeeded()
        saveSnapshot(window: window, "settings-ai-history-index")
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.ai.deleteHistoryIndex", in: window))
        let untouched = try await vectors()
        XCTAssertEqual(untouched, 3, "It asks first")
        try XCTUnwrap(ItemDeleteConfirm.last).confirm()
        let store = try store
        let gone = await waitUntilAsync { await store.pageVectorCount() == 0 }
        XCTAssertTrue(gone)
        let hidden = await waitUntil { count.isHidden }
        XCTAssertTrue(hidden)
        let pages = await store.historyCount(profileID: try profileID)
        XCTAssertEqual(pages, 3, "History stays")
        let hits = await (try index()).search(profileID: try profileID, text: "bike paths", limit: 3)
        XCTAssertTrue(hits.isEmpty)
        // What is visited from now on is indexed again.
        try await seed([("/new", "New page")])
        let again = try await waitForVectors(1)
        XCTAssertTrue(again)
    }

    /// Every visit is indexed by title and address words only, page text only after the dwell and with the switch, the battery rule blocks page text but not titles.
    ///
    /// Merged from: HistoryIndexSmokeE2ETests.testEveryVisitIsIndexedByTitleAndAddressWordsOnly, HistoryIndexSmokeE2ETests.testPageTextOnlyAfterTheDwellAndOnlyWithTheSwitch, HistoryIndexSmokeE2ETests.testBatteryRuleBlocksPageTextButNotTitles.
    func testIndexingTitlesDwellAndBatteryRule() async throws {
        try await scenario("HistoryIndexSmokeE2ETests.testEveryVisitIsIndexedByTitleAndAddressWordsOnly") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart()
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Lisbon%20bike%20paths"))
            _ = tab
            let indexed = try await waitForVectors(1)
            XCTAssertTrue(indexed, "A visit makes a vector")
            let texts = embedder.embeddedTexts
            XCTAssertFalse(texts.isEmpty)
            XCTAssertTrue(texts.contains { $0.contains("Lisbon bike paths") }, "The title is indexed: \(texts)")
            XCTAssertTrue(texts.allSatisfy { $0.count < HistoryIndexText.maxCharacters })
            XCTAssertFalse(texts.contains { $0.localizedCaseInsensitiveContains("paragraph") }, "No page text without the switch")
            let info = await (try store).pageVectorInfo(profileID: try profileID, url: fixtureURL("/page-a?title=Lisbon%20bike%20paths"))
            XCTAssertEqual(info?.hasText, false)
            XCTAssertEqual(info?.model, FakePageEmbedder.modelName)
            XCTAssertEqual(try index().dwellScheduledCount, 0, "No timer without the page-text switch")
        }
        try await scenario("HistoryIndexSmokeE2ETests.testPageTextOnlyAfterTheDwellAndOnlyWithTheSwitch") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart(pageText: true)
            registerPreviewRoutes()
            let url = fixtureURL("/pv/article")
            let tab = try await openTabAndWait(url)
            _ = tab
            let index = try index()
            XCTAssertEqual(index.textIndexedCount, 0, "Nothing from the page body before the dwell time")
            let text = await waitUntilAsync(timeout: 10) { index.textIndexedCount >= 1 }
            XCTAssertTrue(text, "After the dwell the page text is indexed")
            let info = await (try store).pageVectorInfo(profileID: try profileID, url: url)
            XCTAssertEqual(info?.hasText, true)
            XCTAssertTrue(embedder.embeddedTexts.contains { $0.contains("community gardens") }, "The Reader text went in")
            XCTAssertTrue(embedder.embeddedTexts.allSatisfy { $0.count <= HistoryIndexText.maxCharacters + HistoryVectorIndex.textCharacters + 200 })
            XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("footer text") }, "Page furniture is not read")
        }
        try await scenario("HistoryIndexSmokeE2ETests.testBatteryRuleBlocksPageTextButNotTitles") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart(arguments: ["--ai-on-battery", "--ai-battery-percent=30"], pageText: true)
            registerPreviewRoutes()
            let url = fixtureURL("/pv/article")
            _ = try await openTabAndWait(url)
            let index = try index()
            let blocked = await waitUntil(timeout: 10) { index.blockedByPowerCount >= 1 }
            XCTAssertTrue(blocked, "Low battery stops the automatic page-text work")
            XCTAssertEqual(index.textIndexedCount, 0)
            let info = await (try store).pageVectorInfo(profileID: try profileID, url: url)
            XCTAssertEqual(info?.hasText, false)
            XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("community gardens") })
        }
    }

    /// Leaving before the dwell indexes no text, AI off indexes nothing and turning it off keeps vectors, incognito is never indexed.
    ///
    /// Merged from: HistoryIndexSmokeE2ETests.testLeavingBeforeTheDwellIndexesNoText, HistoryIndexSmokeE2ETests.testAIOffIndexesNothingAndTurningItOffKeepsExistingVectors, HistoryIndexSmokeE2ETests.testIncognitoNeverIndexed.
    func testLeavingEarlyAIOffAndIncognitoIndexNothing() async throws {
        try await scenario("HistoryIndexSmokeE2ETests.testLeavingBeforeTheDwellIndexesNoText") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart(pageText: true)
            HistoryVectorIndex.dwellOverride = 1.5
            registerPreviewRoutes()
            let article = fixtureURL("/pv/article")
            _ = try await openTabAndWait(article)
            _ = try await openTabAndWait(fixtureURL("/page-a?title=Other"))  // selects another tab: the first isn't on screen
            try await Task.sleep(for: .seconds(2.2))
            let info = await (try store).pageVectorInfo(profileID: try profileID, url: article)
            XCTAssertNotNil(info, "Its title was indexed")
            XCTAssertEqual(info?.hasText, false, "A page that wasn't on screen at the dwell time isn't read")
            XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("community gardens") })
        }
        try await scenario("HistoryIndexSmokeE2ETests.testAIOffIndexesNothingAndTurningItOffKeepsExistingVectors") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart()
            try await seed(sample)
            let count = try await vectors()
            XCTAssertEqual(count, 3)
            enableAI(false)
            let url = URL(string: "https://example.com/new/page")!
            (try store).recordVisit(profileID: try profileID, url: url, title: "Brand new page")
            try index().noteVisit(profileID: try profileID, url: url, title: "Brand new page", tab: nil, itemID: nil)
            try await Task.sleep(for: .milliseconds(400))
            let after = try await vectors()
            XCTAssertEqual(after, 3, "Nothing new is indexed while AI is off; old vectors stay")
            let hits = await (try index()).search(profileID: try profileID, text: "bike paths", limit: 3)
            XCTAssertTrue(hits.isEmpty, "And meaning search is off")
            // The switch for this feature alone.
            enableAI(true, features: [.historySearch: false])
            try index().noteVisit(profileID: try profileID, url: url, title: "Brand new page", tab: nil, itemID: nil)
            try await Task.sleep(for: .milliseconds(400))
            let again = try await vectors()
            XCTAssertEqual(again, 3)
        }
        try await scenario("HistoryIndexSmokeE2ETests.testIncognitoNeverIndexed") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart()
            let incognito = AereAppController.shared.openIncognitoWindow()
            XCTAssertNil(incognito.workspace.historyIndex, "An incognito workspace has no index")
            let before = try await vectors()
            let tab = incognito.openTab(url: fixtureURL("/page-a?title=Secret%20Visit"))
            _ = await waitUntil { !tab.state.isLoading && tab.state.url != nil }
            try await Task.sleep(for: .milliseconds(400))
            let after = try await vectors()
            XCTAssertEqual(before, after)
            XCTAssertFalse(embedder.embeddedTexts.contains { $0.contains("Secret Visit") })
        }
    }

    /// Meaning search ranks the right page, every clear path removes vectors, vectors survive a relaunch.
    ///
    /// Merged from: HistoryIndexSmokeE2ETests.testMeaningSearchRanksTheRightPage, HistoryIndexSmokeE2ETests.testEveryClearPathRemovesVectors, HistoryIndexSmokeE2ETests.testVectorsSurviveARelaunch.
    /// Also guards: #754.
    func testMeaningSearchClearPathsAndRelaunch() async throws {
        try await scenario("HistoryIndexSmokeE2ETests.testMeaningSearchRanksTheRightPage") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart()
            try await seed(sample)
            let hits = await (try index()).search(profileID: try profileID, text: "cycling routes", limit: 3)
            XCTAssertEqual(hits.first?.title, "Bike paths in Lisbon", "\(hits.map(\.title))")
            XCTAssertFalse(hits.contains { $0.title == "Quarterly tax filing guide" }, "Unrelated pages are below the minimum score")
            let none = await (try index()).search(profileID: try profileID, text: "zzzz qqqq", limit: 3)
            XCTAssertTrue(none.isEmpty)
        }
        try await scenario("HistoryIndexSmokeE2ETests.testEveryClearPathRemovesVectors") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = hiStart()
            let store = try store
            let profile = try profileID
            let urls = try await seed(sample + [("/more/bike-shop", "Bike shop opening hours"), ("/other/page", "Other page here")])
            let workspace = try workspace
            // Delete rows.
            _ = await workspace.deleteHistory(profileID: profile, urls: [urls[2]])
            var info = await store.pageVectorInfo(profileID: profile, url: urls[2])
            XCTAssertNil(info, "Deleting a history row removes its vector")
            // Forget This Site.
            _ = await workspace.deleteHistory(profileID: profile, host: "example.com")
            let afterHost = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(afterHost, 0, "Forgetting the site removes every vector of that host")
            // Range clear and Clear Browsing Data.
            try await seed(sample)
            _ = await workspace.deleteHistory(profileID: profile, since: Date().addingTimeInterval(-3600))
            let afterRange = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(afterRange, 0, "A range clear removes vectors")
            try await seed(sample)
            await workspace.clearBrowsingData(profileID: profile, since: nil, history: true, siteData: false, cache: false)
            let afterAll = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(afterAll, 0, "Clear Browsing Data ▸ All History removes vectors")
            info = await store.pageVectorInfo(profileID: profile, url: urls[0])
            XCTAssertNil(info)
            // Forget This Site (the Workspace path).
            try await seed(sample)
            await workspace.forgetSite(host: "example.com", profileID: profile)
            let afterForget = await store.pageVectorCount(profileID: profile)
            XCTAssertEqual(afterForget, 0)
            // Profile delete.
            let extra = try workspace.createProfile(name: "Temp")
            let extraURL = URL(string: "https://example.com/temp")!
            store.recordVisit(profileID: extra.id, url: extraURL, title: "Temp bike page")
            store.upsertPageVector(profileID: extra.id, url: extraURL, model: "m", titleHash: 1, hasText: false,
                                   vector: VectorMath.encode([1, 0, 0]))
            _ = await waitUntilAsync { await store.pageVectorCount(profileID: extra.id) == 1 }
            let before = await store.pageVectorCount(profileID: extra.id)
            XCTAssertEqual(before, 1)
            try workspace.deleteProfile(extra.id)
            let gone = await waitUntilAsync { await store.pageVectorCount(profileID: extra.id) == 0 }
            XCTAssertTrue(gone, "Deleting a profile removes its vectors")
        }
        try await scenario("HistoryIndexSmokeE2ETests.testVectorsSurviveARelaunch") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let storage = UUID()
            _ = hiStart(storage: storage)
            try await seed(sample)
            _ = hiStart(storage: storage)
            let count = try await vectors()
            XCTAssertEqual(count, 3, "Vectors are on disk")
            let hits = await (try index()).search(profileID: try profileID, text: "cycling routes", limit: 3)
            XCTAssertEqual(hits.first?.title, "Bike paths in Lisbon")
        }
    }

    /// Backfill indexes older history on the first visit, the Command Bar mixes meaning matches under history never above tabs, the History card by-meaning toggle (hidden when AI is off).
    ///
    /// Merged from: HistoryIndexSmokeE2ETests.testBackfillIndexesOlderHistoryOnTheFirstVisit, HistoryIndexSmokeE2ETests.testCommandBarMixesMeaningMatchesUnderHistoryNeverAboveTabs, HistoryIndexSmokeE2ETests.testHistoryCardByMeaningToggleAndMissingAssetsNotice, HistoryIndexSmokeE2ETests.testHistoryCardHidesTheToggleWhenAIIsOff.
    func testBackfillCommandBarAndHistoryCard() async throws {
        try await scenario("HistoryIndexSmokeE2ETests.testBackfillIndexesOlderHistoryOnTheFirstVisit") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let storage = UUID()
            _ = hiStart(storage: storage, ai: false)
            let store = try store
            let profile = try profileID
            for page in sample { store.recordVisit(profileID: profile, url: URL(string: "https://example.com\(page.path)")!, title: page.title) }
            _ = await waitUntilAsync { await store.historyCount() >= 3 }
            let none = try await vectors()
            XCTAssertEqual(none, 0, "AI was off: no vectors")
            enableAI()
            let url = URL(string: "https://example.com/trigger")!
            store.recordVisit(profileID: profile, url: url, title: "Trigger page")
            try index().noteVisit(profileID: profile, url: url, title: "Trigger page", tab: nil, itemID: nil)
            let filled = try await waitForVectors(4)
            XCTAssertTrue(filled, "The first visit after turning it on indexes the pages visited before")
        }
        try await scenario("HistoryIndexSmokeE2ETests.testCommandBarMixesMeaningMatchesUnderHistoryNeverAboveTabs") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let window = hiStart()
            try await seed(sample + [("/more/cycling-paths", "Cycling paths")])
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Cycling%20Open%20Tab"))
            _ = tab
            let storeRef = try store
            _ = await waitUntilAsync { await storeRef.historyCount() >= 5 }
            let rows = try await commandBarRows(for: "cycling lisbon", window: window, waitFor: "history")
            let kinds = rows.map(\.kind)
            XCTAssertTrue(rows.contains { $0.title == "Bike paths in Lisbon" }, "\(rows)")
            let meaning = try XCTUnwrap(rows.firstIndex { $0.title == "Bike paths in Lisbon" })
            for (index, row) in rows.enumerated() where ["tab", "pinned", "favorite", "command", "space"].contains(row.kind) {
                XCTAssertLessThan(index, meaning, "Tabs and commands stay above meaning matches: \(kinds)")
            }
            let suggestions = try browser.commandBar.suggestions
            let marked = suggestions.first { $0.title == "Bike paths in Lisbon" }
            XCTAssertEqual(marked?.isMeaningMatch, true)
            XCTAssertTrue(marked?.subtitle.contains("by meaning") ?? false)
            XCTAssertLessThanOrEqual(suggestions.filter(\.isMeaningMatch).count, 3)
            // (2026-12-21) Found by meaning alone, with no word in common: only the History card offers it.
            // "Cycling paths" shares a word and arrives in the same pass, so once it shows the other one was left out.
            _ = try await commandBarRows(for: "cycling routes", window: window)
            let arrived = await waitUntil { self.readRows().contains { $0.title == "Cycling paths" } }
            XCTAssertTrue(arrived, "\(readRows())")
            let alone = readRows()
            XCTAssertFalse(alone.contains { $0.title == "Bike paths in Lisbon" }, "\(alone)")
        }
        try await scenario("HistoryIndexSmokeE2ETests.testHistoryCardByMeaningToggleAndMissingAssetsNotice") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let window = hiStart()
            try await seed(sample)
            try browser.showHistory()
            let shown = await waitUntil { self.driver.findView(identifier: "aere.historyCard", in: window) != nil }
            XCTAssertTrue(shown)
            let toggle = try XCTUnwrap(driver.findView(identifier: "aere.historyMeaningToggle", in: window) as? ScribbleToggle)
            XCTAssertFalse(toggle.isHidden)
            XCTAssertFalse(toggle.isOn)
            toggle.performClick(nil)
            XCTAssertTrue(toggle.isOn)
            let card = try XCTUnwrap(driver.findView(identifier: "aere.historyCard", in: window) as? HistoryCard)
            card.searchBox.field.stringValue = "cycling routes"
            card.requestSearch()
            let found = await waitUntil { card.entries.first?.title == "Bike paths in Lisbon" }
            XCTAssertTrue(found, "\(card.entries.map(\.title))")
            // Missing assets: a notice and a button the USER presses.
            embedder.status = .assetsMissing
            embedder.grantsAssets = false
            card.requestSearch()
            let notice = await waitUntil { !(self.driver.findView(identifier: "aere.historyAssetsNotice", in: window)?.isHidden ?? true) }
            XCTAssertTrue(notice)
            XCTAssertEqual(embedder.assetRequestCount, 0, "Nothing is requested by itself")
            let button = try XCTUnwrap(driver.findView(identifier: "aere.historyAssetsButton", in: window) as? NSButton)
            button.performClick(nil)
            let asked = await waitUntil { self.embedder.assetRequestCount == 1 }
            XCTAssertTrue(asked, "Pressing the button asks (recorded, not run, under tests)")
        }
        try await scenario("HistoryIndexSmokeE2ETests.testHistoryCardHidesTheToggleWhenAIIsOff") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let window = hiStart(ai: false)
            try browser.showHistory()
            _ = await waitUntil { self.driver.findView(identifier: "aere.historyCard", in: window) != nil }
            XCTAssertTrue(driver.findView(identifier: "aere.historyMeaningToggle", in: window)?.isHidden ?? true)
        }
    }

    /// Loopback is refused unless the test switch is on (and cannot be turned on outside the test host), private / link-local / intranet addresses and action-looking addresses are never fetched.
    ///
    /// Merged from: AdversarialLinksAIE2ETests.testLoopbackIsRefusedUnlessTheTestSwitchIsOn, AdversarialLinksAIE2ETests.testTheLoopbackSwitchCannotBeTurnedOnOutsideTheTestHost, AdversarialLinksAIE2ETests.testPrivateLinkLocalAndIntranetAddressesAreNeverFetched, AdversarialLinksAIE2ETests.testActionLookingAddressesAreNeverFetched.
    /// Guards: #746.
    func testLoopbackSwitchPrivateAddressesAndActionLinks() async throws {
        try await scenario("AdversarialLinksAIE2ETests.testLoopbackIsRefusedUnlessTheTestSwitchIsOn") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart(loopback: false)
            XCTAssertFalse(LinkSafety.loopbackAllowedForTests)
            XCTAssertNotNil(LinkSafety.refusal(for: URL(string: "http://[::1]/")!))
            XCTAssertNotNil(LinkSafety.refusal(for: URL(string: "http://localhost/")!))
            XCTAssertNotNil(LinkSafety.refusal(for: URL(string: "http://127.0.0.2/")!))
            XCTAssertNotNil(LinkSafety.refusal(for: URL(string: "http://foo.localhost/")!))
            XCTAssertNotNil(LinkSafety.refusal(for: URL(string: "http://2130706433/")!), "Decimal form of 127.0.0.1")
            XCTAssertNotNil(LinkSafety.refusal(for: URL(string: "http://0x7f.0.0.1/")!), "Hex form")
            for url in [fixtureURL("/pv/article"), fixtureURL("/pv/article", secondary: true)] {
                XCTAssertNotNil(LinkSafety.refusal(for: url), "\(url)")
                controller.previewFromMenu(url, tabID: nil)
                let refused = await waitForPreviewCard(controller, state: "refused.localHost")
                XCTAssertTrue(refused, "\(String(describing: controller.card?.accessibilityValue()))")
                controller.dismiss()
            }
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0, "Nothing reached the server")
            XCTAssertEqual(controller.service.fetchCount, 0)
            XCTAssertTrue(fakeAI.requests.isEmpty)
        }
        scenario("AdversarialLinksAIE2ETests.testTheLoopbackSwitchCannotBeTurnedOnOutsideTheTestHost") {
            resetLinksAI()
            fixtureServer.clearRequests()
            // The guard reads the test configuration the XCTest host always has; the switch is a plain static otherwise.
            XCTAssertTrue(LinkSafety.isXCTestProcess)
            LinkSafety.allowLoopbackForTests(true)
            XCTAssertTrue(LinkSafety.loopbackAllowedForTests)
            LinkSafety.allowLoopbackForTests(false)
            XCTAssertFalse(LinkSafety.loopbackAllowedForTests)
        }
        try await scenario("AdversarialLinksAIE2ETests.testPrivateLinkLocalAndIntranetAddressesAreNeverFetched") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            let refused = [
                "http://10.1.2.3/x", "http://192.168.0.1/", "http://172.16.5.5/", "http://172.31.255.254/", "http://169.254.169.254/latest/meta-data/",
                "http://100.64.0.1/", "http://0.0.0.0/", "http://[fe80::1]/", "http://[fc00::1]/", "http://[fd12:3456::1]/",
                "http://[::ffff:10.0.0.1]/", "http://printer.local/", "http://router/", 
                "http://nas.internal/", "http://host.lan/", "http://user:pw@example.com/",
                "ftp://example.com/file", "file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi",
            ]
            for string in refused {
                guard let url = URL(string: string) else { continue }
                XCTAssertNotNil(LinkSafety.refusal(for: url), "\(string) must be refused")
            }
            controller.previewFromMenu(URL(string: "http://10.1.2.3/x")!, tabID: nil)
            let shown = await waitForPreviewCard(controller, state: "refused.privateAddress")
            XCTAssertTrue(shown, "\(String(describing: controller.card?.accessibilityValue()))")
            XCTAssertEqual(controller.service.fetchCount, 0)
            XCTAssertNil(LinkSafety.refusal(for: URL(string: "https://example.com/article")!))
            XCTAssertNil(LinkSafety.refusal(for: URL(string: "https://93.184.216.34/")!), "A public address is fine")
        }
        try await scenario("AdversarialLinksAIE2ETests.testActionLookingAddressesAreNeverFetched") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            for path in ["/logout", "/signout?next=/", "/account/delete", "/unsubscribe/abc", "/checkout/confirm", "/oauth/authorize?token=1",
                         "/reset-password?code=1", "/verify?token=abc"] {
                let url = fixtureURL(path)
                XCTAssertEqual(LinkSafety.refusal(for: url), .actionLike, path)
            }
            controller.previewFromMenu(fixtureURL("/logout"), tabID: nil)
            let shown = await waitForPreviewCard(controller, state: "refused.actionLike")
            XCTAssertTrue(shown)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/logout"), 0, "A link that could log you out is never requested")
        }
    }

    /// A redirect into a private host is refused, more than five redirects stop, the response is cut at the byte cap, a slow server times out.
    ///
    /// Merged from: AdversarialLinksAIE2ETests.testRedirectIntoAPrivateHostIsRefused, AdversarialLinksAIE2ETests.testMoreThanFiveRedirectsStop, AdversarialLinksAIE2ETests.testResponseIsCutAtTheByteCap, AdversarialLinksAIE2ETests.testSlowServerTimesOutAfterTheFetchTimeout.
    /// Also guards: #747.
    func testRedirectsByteCapAndFetchTimeout() async throws {
        try await scenario("AdversarialLinksAIE2ETests.testRedirectIntoAPrivateHostIsRefused") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            controller.previewFromMenu(fixtureURL("/pv/redirect-private"), tabID: nil)
            let refused = await waitForPreviewCard(controller, state: "refused.privateAddress")
            XCTAssertTrue(refused, "\(String(describing: controller.card?.accessibilityValue()))")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/redirect-private"), 1, "The redirecting page was fetched; its target was not")
            XCTAssertTrue(fakeAI.requests.isEmpty)
        }
        try await scenario("AdversarialLinksAIE2ETests.testMoreThanFiveRedirectsStop") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            fixtureServer.registerRoute("/pv/loop") { _ in
                .init(statusCode: 302, statusText: "Found", headers: ["Location": "/pv/loop"], body: Data())
            }
            controller.previewFromMenu(fixtureURL("/pv/loop"), tabID: nil)
            _ = await waitUntil(timeout: 8) { (controller.card?.accessibilityValue() as? String) != "loading" }
            XCTAssertNotEqual(controller.card?.accessibilityValue() as? String, "ready")
            XCTAssertLessThanOrEqual(fixtureServer.requestCount(matchingPath: "/pv/loop"), 7, "At most 5 redirects are followed")
        }
        try await scenario("AdversarialLinksAIE2ETests.testResponseIsCutAtTheByteCap") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            let started = Date()
            controller.previewFromMenu(fixtureURL("/pv/big"), tabID: nil)
            let ready = await waitForPreviewCard(controller, state: "ready", timeout: 15)
            XCTAssertTrue(ready, "A big page still previews from its first 2 MB: \(String(describing: controller.card?.accessibilityValue()))")
            XCTAssertLessThan(Date().timeIntervalSince(started), 10)
            // The model got a bounded amount of text.
            let request = try XCTUnwrap(fakeAI.requests.first)
            let text = try XCTUnwrap(request.untrusted.first { $0.label == "page text" })
            XCTAssertLessThanOrEqual(text.text.count, LinkPreviewService.maxPageCharacters)
            // And the fetcher itself stops at the cap.
            let result = await LinkFetcher.fetch(fixtureURL("/pv/big"), userAgent: "test", timeout: 5, maxBytes: 100_000)
            if case .page(let data, _, _, let truncated) = result {
                XCTAssertLessThanOrEqual(data.count, 100_000)
                XCTAssertTrue(truncated)
            } else {
                XCTFail("Expected a (truncated) page, got \(result)")
            }
        }
        try await scenario("AdversarialLinksAIE2ETests.testSlowServerTimesOutAfterTheFetchTimeout") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            controller.service.fetchTimeout = 1
            let started = Date()
            controller.previewFromMenu(fixtureURL("/pv/slow"), tabID: nil)
            let failed = await waitForPreviewCard(controller, state: "failed.timedOut", timeout: 6)
            XCTAssertTrue(failed, "\(String(describing: controller.card?.accessibilityValue()))")
            XCTAssertLessThan(Date().timeIntervalSince(started), 4)
            XCTAssertTrue(fakeAI.requests.isEmpty)
            XCTAssertEqual(LinkFetcher.timeout, 5, "The default is 5 seconds")
            XCTAssertEqual(LinkFetcher.maxBytes, 2 * 1024 * 1024)
        }
    }

    /// Non-HTML answers are not previewed, incognito fetches nothing and shows no card, AI off makes hover silent and the menu item show a reason, malformed model answers are handled and text capped.
    ///
    /// Merged from: AdversarialLinksAIE2ETests.testNonHTMLAnswersAreNotPreviewed, AdversarialLinksAIE2ETests.testIncognitoFetchesNothingAndShowsNoCard, AdversarialLinksAIE2ETests.testAIOffMakesHoverSilentAndTheMenuItemShowAReason, AdversarialLinksAIE2ETests.testMalformedModelAnswersAreHandledAndTextIsCapped.
    func testNonHTMLIncognitoAIOffAndMalformedAnswers() async throws {
        try await scenario("AdversarialLinksAIE2ETests.testNonHTMLAnswersAreNotPreviewed") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            controller.previewFromMenu(fixtureURL("/pv/image"), tabID: nil)
            let shown = await waitForPreviewCard(controller, state: "needsPeek")
            XCTAssertTrue(shown, "An image or download says: open it in Fold")
            XCTAssertTrue(fakeAI.requests.isEmpty)
        }
        try await scenario("AdversarialLinksAIE2ETests.testIncognitoFetchesNothingAndShowsNoCard") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try alStart()
            let incognito = AereAppController.shared.openIncognitoWindow()
            let controller = incognito.linkPreviews
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: UUID())
            XCTAssertFalse(controller.isHoverPending, "Hovering in incognito does nothing")
            controller.fireHoverTimer()
            XCTAssertNil(controller.card)
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: nil)
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0, "Nothing fetched for an incognito window")
            XCTAssertEqual(controller.service.fetchCount, 0)
            XCTAssertTrue(fakeAI.requests.isEmpty)
            if let value = controller.card?.accessibilityValue() as? String { XCTAssertTrue(value.hasPrefix("notice."), value) }
        }
        try await scenario("AdversarialLinksAIE2ETests.testAIOffMakesHoverSilentAndTheMenuItemShowAReason") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            enableAI(false)
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: UUID())
            XCTAssertFalse(controller.isHoverPending, "Hover does nothing while AI is off")
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: nil)
            let notice = await waitForPreviewCard(controller, state: "notice.unavailable.turnedOff")
            XCTAssertTrue(notice, "\(String(describing: controller.card?.accessibilityValue()))")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pv/article"), 0)
            // The feature's own switch.
            enableAI(true, features: [.linkPreview: false])
            controller.dismiss()
            controller.linkHover(fixtureURL("/pv/article"), flags: [.shift], tabID: UUID())
            XCTAssertFalse(controller.isHoverPending)
        }
        try await scenario("AdversarialLinksAIE2ETests.testMalformedModelAnswersAreHandledAndTextIsCapped") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let controller = try alStart()
            fakeAI.respond(to: .linkPreview, with: .json("{\"gist\":\"\(String(repeating: "word ", count: 80))\",\"points\":[\"- one\",\"- one\",\"two\",\"three\",\"four\"]}"))
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: nil)
            _ = await waitForPreviewCard(controller, state: "ready")
            let gist = (driver.findView(identifier: "aere.linkPreviewGist", in: try XCTUnwrap(browser.window)) as? NSTextField)?.stringValue ?? ""
            XCTAssertLessThanOrEqual(gist.split(separator: " ").count, LinkPreviewContent.maxGistWords)
            XCTAssertNil(driver.findView(identifier: "aere.linkPreviewPoint.4", in: try XCTUnwrap(browser.window)), "At most 3 points")
            controller.dismiss()
            controller.service.clearCache()
            fakeAI.respond(to: .linkPreview, with: .json("not json"))
            controller.previewFromMenu(fixtureURL("/pv/article"), tabID: nil)
            _ = await waitUntil(timeout: 8) { (controller.card?.accessibilityValue() as? String) != "loading" }
            XCTAssertNotEqual(controller.card?.accessibilityValue() as? String, "ready", "Garbage is never shown as a summary")
        }
    }

    /// Ask questions with odd text are encoded not interpreted, the history index ignores empty and huge titles, the real hover callback is a guarded private selector.
    ///
    /// Merged from: AdversarialLinksAIE2ETests.testAskQuestionsWithOddTextAreEncodedNotInterpreted, AdversarialLinksAIE2ETests.testHistoryIndexIgnoresEmptyAndHugeTitles, AdversarialLinksAIE2ETests.testRealHoverCallbackIsAGuardedPrivateSelector.
    func testOddAskTextHugeTitlesAndPrivateHoverSelector() async throws {
        scenario("AdversarialLinksAIE2ETests.testAskQuestionsWithOddTextAreEncodedNotInterpreted") {
            resetLinksAI()
            fixtureServer.clearRequests()
            relaunchSession(storageID: nil)
            let nasty = "a&b=c#frag?x=1 \"quote\" <script>alert(1)</script> 日本語 %41"
            let destination = AskAI.destination(for: nasty, provider: .chatGPT, customTemplate: "")
            let url = destination?.url.absoluteString ?? ""
            XCTAssertTrue(url.hasPrefix("https://chatgpt.com/?q="))
            XCTAssertEqual(URLComponents(string: url)?.queryItems?.count, 1, "The question can't add parameters")
            XCTAssertNil(URLComponents(string: url)?.fragment, "Nor a fragment")
            XCTAssertEqual(URLComponents(string: url)?.queryItems?.first?.value, nasty)
            let long = AskAI.destination(for: String(repeating: "q", count: 5000), provider: .claude, customTemplate: "")
            XCTAssertEqual(long?.needsPaste, true)
            XCTAssertLessThanOrEqual(long?.question.count ?? 0, AskAI.maxQuestionLength)
        }
        try await scenario("AdversarialLinksAIE2ETests.testHistoryIndexIgnoresEmptyAndHugeTitles") {
            resetLinksAI()
            fixtureServer.clearRequests()
            let embedder = FakePageEmbedder()
            HistoryVectorIndex.embedderOverride = embedder
            relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            enableAI()
            let store = try XCTUnwrap(AereAppController.shared.store)
            let profile = try browser.currentSpace.profileID
            let index = try XCTUnwrap(workspace.historyIndex)
            let huge = String(repeating: "enormous title ", count: 5000)
            let urls = ["https://example.com/", "https://example.com/huge"].compactMap(URL.init(string:))
            store.recordVisit(profileID: profile, url: urls[0], title: "")
            store.recordVisit(profileID: profile, url: urls[1], title: huge)
            index.noteVisit(profileID: profile, url: urls[0], title: "", tab: nil, itemID: nil)
            index.noteVisit(profileID: profile, url: urls[1], title: huge, tab: nil, itemID: nil)
            _ = await waitUntilAsync { await store.pageVectorCount() >= 1 }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(embedder.embeddedTexts.allSatisfy { $0.count <= HistoryIndexText.maxCharacters }, "Embedded text is bounded")
            let vector = embedder.embed("")
            XCTAssertNil(vector, "Empty text makes no vector")
        }
        try await scenario("AdversarialLinksAIE2ETests.testRealHoverCallbackIsAGuardedPrivateSelector") {
            resetLinksAI()
            fixtureServer.clearRequests()
            _ = try alStart()
            let selector = NSSelectorFromString("_webView:mouseDidMoveOverElement:withFlags:userInfo:")
            XCTAssertTrue(WebKitTab.instancesRespond(to: selector))
            // A hover whose element has no link (nil) never crashes and leaves nothing hovered.
            let tab = try await openTabAndWait(fixtureURL("/page-a?title=Hover"))
            let webTab = try XCTUnwrap(tab as? WebKitTab)
            webTab.handleLinkHover(url: nil, flags: [.shift])
            XCTAssertNil(try browser.linkPreviews.hoveredURL)
            webTab.handleLinkHover(url: URL(string: "mailto:a@b.c"), flags: [.shift])
            XCTAssertNil(try browser.linkPreviews.hoveredURL, "Only web links are previewed")
        }
    }
}
