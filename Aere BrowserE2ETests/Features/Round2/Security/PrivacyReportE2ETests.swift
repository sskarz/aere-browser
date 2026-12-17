@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Round 2, 2026-12-10, security area) The Privacy Report, the way a user meets it.
///
/// User story: I read a news site and a shop that both embed the same ad network, and the news site also loads a
/// tracking pixel. Later I open Content Blocking ▸ Privacy Report…: it says 3 tracker requests were blocked in the last
/// 30 days, the ad network is the top tracker and was seen on both sites, and the news site had the most trackers.
/// A blocked load of the site's own ad folder isn't a tracker following me and isn't counted. The report is still
/// there after a relaunch; Clear Browsing Data empties it; Forget This Site removes that site's rows; a private window
/// adds nothing and its report card says so; a day older than 30 days is pruned.
@MainActor
final class PrivacyReportE2ETests: AereE2ETestCase {
    private var port: Int { fixtureServer.primaryBaseURL.port ?? 0 }

    override func setUpWithError() throws {
        try super.setUpWithError()
        registerRoutes()
    }

    override func tearDownWithError() throws {
        PrivacyReportRecorder.shared.now = { Date() }
        try super.tearDownWithError()
    }

    nonisolated private static func page(_ title: String, _ images: [String]) -> LocalHTTPFixtureServer.HTTPResponse {
        let tags = images.map { "<img src=\"\($0)\" width=\"1\" height=\"1\">" }.joined()
        return .html("""
        <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title></head><body><h1>\(title)</h1>\(tags)
        <script>addEventListener('load', () => { document.title = '\(title) Done'; });</script></body></html>
        """)
    }

    private func registerRoutes() {
        let port = port
        fixtureServer.registerRoute("/pr/news") { _ in
            Self.page("News", ["http://ads.trackerco.localhost:\(port)/ads/a.gif",
                          "http://px.pixelnet.localhost:\(port)/trackers/p.gif",
                          "http://news.localhost:\(port)/ads/self.gif"])
        }
        fixtureServer.registerRoute("/pr/shop") { _ in
            Self.page("Shop", ["http://ads.trackerco.localhost:\(port)/ads/b.gif"])
        }
    }

    private func siteURL(_ host: String, _ path: String) -> URL {
        URL(string: "http://\(host).localhost:\(port)\(path)")!
    }

    private var recorder: PrivacyReportRecorder { PrivacyReportRecorder.shared }

    private func launchAndWait(storageID: UUID? = nil) async throws {
        relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        let services = try XCTUnwrap(AereAppController.shared.contentServices)
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready, "Rule lists compile")
    }

    private func blockedCount(_ tab: BrowserTabHandle) -> Int {
        AereAppController.shared.contentServices?.filterLists.blockedCounter.count(for: tab.id) ?? -1
    }

    /// Opens the news page and the shop page; waits until their blocked loads are counted.
    @discardableResult
    private func browseBothSites(in browser: BrowserWindowController) async throws -> [BrowserTabHandle] {
        let news = browser.openTab(url: siteURL("news", "/pr/news"))
        let newsDone = await waitUntil(timeout: 10) { news.state.title == "News Done" && self.blockedCount(news) == 3 }
        XCTAssertTrue(newsDone, "News: \(news.state.title), blocked \(blockedCount(news))")
        let shop = browser.openTab(url: siteURL("shop", "/pr/shop"))
        let shopDone = await waitUntil(timeout: 10) { shop.state.title == "Shop Done" && self.blockedCount(shop) == 1 }
        XCTAssertTrue(shopDone, "Shop: \(shop.state.title), blocked \(blockedCount(shop))")
        return [news, shop]
    }

    private func card(in window: NSWindow) -> PrivacyReportCard? {
        driver.findView(identifier: "aere.privacyReportCard", in: window) as? PrivacyReportCard
    }

    private func value(_ identifier: String, in window: NSWindow) -> String? {
        driver.findView(identifier: identifier, in: window)?.accessibilityValue() as? String
    }

    /// Opens Content Blocking from the Command Bar and clicks "Privacy Report…" (a real click); waits for the card.
    private func openReportFromContentBlocking(in browser: BrowserWindowController) async throws -> NSWindow {
        let window = try XCTUnwrap(browser.window)
        try runCommand("content blocking", in: browser)
        let shown = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.privacyReportButton", in: window) != nil }
        XCTAssertTrue(shown, "The Content Blocking card has the Privacy Report button")
        window.layoutIfNeeded()
        let button = try XCTUnwrap(driver.findView(identifier: "aere.privacyReportButton", in: window))
        driver.clickInWindow(at: button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil), in: window)
        let ready = await waitUntil(timeout: 5) {
            guard let value = self.card(in: window)?.accessibilityValue() as? String else { return false }
            return value != "loading"
        }
        XCTAssertTrue(ready, "The report card shows")
        return window
    }

    private func rows(profileID: UUID) async throws -> [PrivacyReportRow] {
        await (try XCTUnwrap(try workspace.store)).privacyReportRows(profileID: profileID, sinceDay: "0000-00-00")
    }

    // MARK: Tests

    /// Story: browse two sites, open the report from Content Blocking (real clicks): totals, the top tracker with the
    /// sites it was seen on, the sites list, today's bar; writes are batched; a relaunch keeps it; another profile
    /// has its own (empty) report.
    func testReportCountsTrackersPerSiteFromRealBrowsingAndSurvivesARelaunch() async throws {
        let storage = UUID()
        try await launchAndWait(storageID: storage)
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let flushesBefore = recorder.flushCount
        let recordedBefore = recorder.recordedCount
        var opened: [BrowserTabHandle] = []

        try await scenario("Blocked loads are counted in memory first, then written in one batch") {
            PrivacyReportRecorder.flushDelay = 30
            defer { PrivacyReportRecorder.flushDelay = 2 }
            opened = try await browseBothSites(in: browser)
            XCTAssertEqual(recorder.recordedCount - recordedBefore, 3, "Third-party loads only (the news site's own /ads/ isn't a tracker)")
            XCTAssertEqual(recorder.pendingCount, 3, "Nothing written per request")
            XCTAssertEqual(recorder.flushCount, flushesBefore)
            recorder.flush()
            XCTAssertEqual(recorder.flushCount, flushesBefore + 1, "One write for all of them")
            let stored = try await rows(profileID: profileID)
            XCTAssertEqual(stored.reduce(0) { $0 + $1.count }, 3)
            XCTAssertEqual(Set(stored.map(\.tracker)), ["trackerco.localhost", "pixelnet.localhost"])
            XCTAssertFalse(stored.contains { $0.tracker == "news.localhost" })
            XCTAssertEqual(Set(stored.map(\.day)), [PrivacyReportRecorder.dayString(Date())])
        }
        try await scenario("The card: total, top tracker and its sites, sites with most trackers, today's bar") {
            let window = try await openReportFromContentBlocking(in: browser)
            XCTAssertEqual(card(in: window)?.accessibilityValue() as? String, "ready")
            XCTAssertEqual(value("aere.privacyReportTotal", in: window), "3")
            XCTAssertEqual(value("aere.privacyReportSummary", in: window), "2", "Two different trackers")
            XCTAssertEqual(value("aere.privacyReportTracker.0", in: window), "trackerco.localhost|2|news.localhost,shop.localhost")
            XCTAssertEqual(value("aere.privacyReportTracker.1", in: window), "pixelnet.localhost|1|news.localhost")
            XCTAssertEqual(value("aere.privacyReportSite.0", in: window), "news.localhost|2|2")
            XCTAssertEqual(value("aere.privacyReportSite.1", in: window), "shop.localhost|1|1")
            let days = try XCTUnwrap(value("aere.privacyReportDays", in: window)).split(separator: ",")
            XCTAssertEqual(days.count, 30)
            XCTAssertEqual(days.last, "3", "Today's bar")
            XCTAssertNil(driver.findView(identifier: "aere.privacyReportEmpty", in: window).flatMap { $0.isHidden ? nil : $0 })
            saveSnapshot(window: window, "round2-privacy-report")
            browser.dismissOverlay()
        }
        try await scenario("A relaunch keeps the report") {
            // Close the pages first: a restored, selected page would load again and block its trackers again.
            for tab in opened { browser.closeTab(id: tab.id) }
            recorder.flush()
            try XCTUnwrap(try workspace.store).flush()
            try await launchAndWait(storageID: storage)
            let window = try await openReportFromContentBlocking(in: try self.browser)
            XCTAssertEqual(value("aere.privacyReportTotal", in: window), "3")
            XCTAssertEqual(value("aere.privacyReportTracker.0", in: window), "trackerco.localhost|2|news.localhost,shop.localhost")
        }
        try await scenario("Another profile has its own report") {
            let other = try workspace.createProfileWithSpace(name: "Work")
            let summary = await PrivacyReport.summary(profileID: other.profile.id)
            XCTAssertEqual(summary.total, 0)
            let mine = await PrivacyReport.summary(profileID: profileID)
            XCTAssertEqual(mine.total, 3)
        }
    }

    /// Story: Forget This Site removes the rows where the site is the page or the tracker; Clear Browsing Data empties
    /// the report and the card shows its empty state; a day older than 30 days is pruned and never shown.
    func testForgetThisSiteClearBrowsingDataAndThirtyDayRetention() async throws {
        let storage = UUID()
        try await launchAndWait(storageID: storage)
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let opened = try await browseBothSites(in: browser)
        recorder.flush()
        // Close the pages: a page restored by the relaunch below would load again and block its trackers again.
        for tab in opened { browser.closeTab(id: tab.id) }

        try await scenario("Forget This Site (the page's site, then a tracker's)") {
            try await workspace.forgetSite(host: "shop.localhost", profileID: profileID)
            var stored = try await rows(profileID: profileID)
            XCTAssertFalse(stored.contains { $0.site == "shop.localhost" })
            XCTAssertEqual(stored.reduce(0) { $0 + $1.count }, 2)
            try await workspace.forgetSite(host: "px.pixelnet.localhost", profileID: profileID)
            stored = try await rows(profileID: profileID)
            XCTAssertEqual(stored.map(\.tracker), ["trackerco.localhost"], "Rows where it was the tracker go too")
        }
        try await scenario("Clear Browsing Data empties the report") {
            try await workspace.clearBrowsingData(profileID: profileID, since: nil, history: true, siteData: false, cache: false)
            let stored = try await rows(profileID: profileID)
            XCTAssertTrue(stored.isEmpty, "\(stored)")
            let window = try await openReportFromContentBlocking(in: browser)
            XCTAssertEqual(card(in: window)?.accessibilityValue() as? String, "empty")
            XCTAssertEqual(value("aere.privacyReportTotal", in: window), "0")
            XCTAssertEqual(driver.findView(identifier: "aere.privacyReportEmpty", in: window)?.isHidden, false)
            browser.dismissOverlay()
        }
        try await scenario("A day older than 30 days is never shown and is pruned") {
            let store = try XCTUnwrap(try workspace.store)
            let old = PrivacyReportRecorder.dayString(Date().addingTimeInterval(-40 * 86_400))
            let first = PrivacyReportRecorder.firstDay(of: Date())
            store.addPrivacyReportCounts([PrivacyReportIncrement(profileID: profileID, day: old, site: "old.localhost",
                                                                 tracker: "ancient.localhost"): 5,
                                          PrivacyReportIncrement(profileID: profileID, day: first, site: "edge.localhost",
                                                                 tracker: "kept.localhost"): 1])
            var summary = await PrivacyReport.summary(profileID: profileID)
            XCTAssertEqual(summary.total, 1, "Only the last 30 days count (the first of them included)")
            store.flush()
            try await launchAndWait(storageID: storage)
            summary = await PrivacyReport.summary(profileID: profileID)
            XCTAssertEqual(summary.total, 1)
            try XCTUnwrap(try workspace.store).flush()
            let stored = try await rows(profileID: profileID)
            XCTAssertEqual(stored.map(\.tracker), ["kept.localhost"], "The old day was pruned from the store")
        }
    }

    /// (Polish 2026-12-13, I3 GAP) Story: I browse a news site and a shop, both with trackers, and visited both days
    /// ago too. On the shop I open Site Settings and press Forget This Site twice (real clicks): the Privacy Report
    /// loses the shop's rows only (today's and older), the news site's stay and the report card still shows them.
    /// Then Clear Browsing Data for "Today" removes today's counts and keeps the older days (it used to empty the
    /// whole 30-day report whatever the range).
    func testForgetThisSiteKeepsOtherSitesAndARangeClearKeepsOlderDays() async throws {
        try await launchAndWait(storageID: UUID())
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let profileID = browser.currentSpace.profileID
        let store = try XCTUnwrap(try workspace.store)
        _ = try await browseBothSites(in: browser)
        recorder.flush()
        let older = PrivacyReportRecorder.dayString(Date().addingTimeInterval(-5 * 86_400))
        store.addPrivacyReportCounts([
            PrivacyReportIncrement(profileID: profileID, day: older, site: "news.localhost", tracker: "olden.localhost"): 4,
            PrivacyReportIncrement(profileID: profileID, day: older, site: "shop.localhost", tracker: "olden.localhost"): 2,
        ])
        let before = try await rows(profileID: profileID)
        XCTAssertEqual(before.reduce(0) { $0 + $1.count }, 9, "\(before)")

        try await scenario("Site Settings ▸ Forget This Site on the shop: only the shop's rows go") {
            XCTAssertEqual(browser.selectedTab?.state.url?.host(), "shop.localhost")
            browser.showSiteSettings()
            window.layoutIfNeeded()
            let forget = try XCTUnwrap(driver.findView(identifier: "aere.siteForgetButton", in: window) as? NSButton)
            @MainActor func click() {
                window.layoutIfNeeded()
                driver.clickInWindow(at: forget.convert(NSPoint(x: forget.bounds.midX, y: forget.bounds.midY), to: nil), in: window)
            }
            click()
            XCTAssertNotNil(driver.findView(identifier: "aere.sitePermissionsCard", in: window), "It asks first")
            ItemDeleteConfirm.last?.confirm()
            let done = await waitUntil(timeout: 10) { !browser.isForgettingSite }
            XCTAssertTrue(done)
            store.flush()
            let stored = try await rows(profileID: profileID)
            XCTAssertFalse(stored.contains { $0.site == "shop.localhost" || $0.tracker == "shop.localhost" }, "\(stored)")
            XCTAssertEqual(Set(stored.map(\.site)), ["news.localhost"])
            XCTAssertEqual(stored.reduce(0) { $0 + $1.count }, 6, "News today (2) and its older day (4) stay: \(stored)")
            let summary = await PrivacyReport.summary(profileID: profileID)
            XCTAssertEqual(summary.total, 6)
            let card = try await openReportFromContentBlocking(in: browser)
            XCTAssertEqual(value("aere.privacyReportTotal", in: card), "6", "The report still shows the other site")
            browser.dismissOverlay()
        }

        try await scenario("Clear Browsing Data for Today keeps the older days") {
            let today = Calendar.current.startOfDay(for: Date())
            try await workspace.clearBrowsingData(profileID: profileID, since: today, history: true, siteData: true, cache: false)
            store.flush()
            let stored = try await rows(profileID: profileID)
            XCTAssertEqual(stored.map(\.day), [older], "\(stored)")
            XCTAssertEqual(stored.map(\.count), [4])
        }

        try await scenario("History alone for a range also clears those days; All History empties it") {
            recorder.now = { Date() }
            store.addPrivacyReportCounts([PrivacyReportIncrement(profileID: profileID, day: PrivacyReportRecorder.dayString(Date()),
                                                                 site: "news.localhost", tracker: "fresh.localhost"): 1])
            try await workspace.clearBrowsingData(profileID: profileID, since: Date().addingTimeInterval(-3600), history: true,
                                              siteData: false, cache: false)
            store.flush()
            var stored = try await rows(profileID: profileID)
            XCTAssertEqual(stored.map(\.tracker), ["olden.localhost"], "Last Hour removes today's counts, keeps the older day")
            try await workspace.clearBrowsingData(profileID: profileID, since: nil, history: true, siteData: false, cache: false)
            store.flush()
            stored = try await rows(profileID: profileID)
            XCTAssertTrue(stored.isEmpty, "\(stored)")
        }
    }

    /// Story: in a private window trackers are still blocked but nothing reaches the report, and the report card
    /// opened there says private windows keep none (it never shows the normal profile's report).
    func testPrivateWindowAddsNothingAndItsCardSaysSo() async throws {
        try await launchAndWait()
        let browser = try browser
        let profileID = browser.currentSpace.profileID
        let recordedBefore = recorder.recordedCount
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let tab = incognito.openTab(url: siteURL("news", "/pr/news"))
        let blocked = await waitUntil(timeout: 10) { tab.state.title == "News Done" && self.blockedCount(tab) == 3 }
        XCTAssertTrue(blocked, "Still blocked in the private window (\(blockedCount(tab)))")
        XCTAssertEqual(recorder.recordedCount, recordedBefore, "Nothing recorded")
        XCTAssertEqual(recorder.pendingCount, 0)
        recorder.flush()
        let stored = try await rows(profileID: profileID)
        XCTAssertTrue(stored.isEmpty)

        let window = try XCTUnwrap(incognito.window)
        PrivacyReport.perform(in: incognito)
        let shown = await waitUntil(timeout: 5) { self.card(in: window) != nil }
        XCTAssertTrue(shown)
        XCTAssertEqual(card(in: window)?.accessibilityValue() as? String, "incognito")
        XCTAssertEqual(value("aere.privacyReportTotal", in: window), "0")
        incognito.dismissOverlay()
    }
}
