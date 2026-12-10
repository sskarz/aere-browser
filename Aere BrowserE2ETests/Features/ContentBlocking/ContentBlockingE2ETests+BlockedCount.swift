@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (fix round 2026-12-08, "real and visible") The per-tab "blocked on this page" count: network loads WebKit's rule
/// lists blocked (private `contentRuleListWithIdentifier:performedAction:forURL:` callback), shown in the Content
/// Blocking card. Fixture page only (the built-in `/ads/`, `/trackers/`, `/analytics/` rules); no real list.
///
/// These tests need the lead diff that forwards the callback from `WebKitTab` (they do not compile without
/// `FilterListManager.blockedCounter`, and fail without the forwarding: the count stays 0).
extension ContentBlockingE2ETests {
    /// The ad-tracker fixture page loads exactly three blocked resources: /ads/banner.js, /trackers/pixel.gif and
    /// the /analytics/collect beacon.
    private static let blockedPerAdPage = 3

    private func bc_launchAndWait() async throws -> NSWindow {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let services = try services()
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready, "Rule lists compile")
        return window
    }

    private func bc_adPageDone(_ tab: BrowserTabHandle, after token: String? = nil) async throws {
        let done = await waitUntilAsync(timeout: 10) {
            guard tab.state.title == "Ad Tracker Page Done", !tab.state.isLoading else { return false }
            guard let token else { return true }
            return (try? await self.loadToken(of: tab)) != token
        }
        XCTAssertTrue(done, "The ad page reports")
    }

    private func bc_count(_ tab: BrowserTabHandle) -> Int {
        app.contentServices?.filterLists.blockedCounter.count(for: tab.id) ?? -1
    }

    private func bc_waitForCount(_ n: Int, _ tab: BrowserTabHandle) async throws -> Bool {
        let counter = try services().filterLists.blockedCounter
        return await waitUntil(timeout: 10) { counter.count(for: tab.id) == n }
    }

    private func bc_cardCount(in window: NSWindow) throws -> (value: String, text: String) {
        let label = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerBlockedCount", in: window) as? NSTextField,
                                  "The card shows the blocked count")
        return (label.accessibilityValue() as? String ?? "", label.stringValue)
    }

    /// The count equals the blocked requests (and the fixture saw none of them), shows in the card, resets on
    /// navigation and on a reload, and is kept per tab.
    func testBlockedCountMatchesBlockedRequestsResetsOnNavigationAndIsPerTab() async throws {
        let window = try await bc_launchAndWait()
        let browser = try browser
        let tabA = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        try await bc_adPageDone(tabA)
        let reached = try await bc_waitForCount(Self.blockedPerAdPage, tabA)
        XCTAssertTrue(reached, "Three blocked loads counted, got \(bc_count(tabA)): \(app.contentServices?.filterLists.blockedCounter.recentBlockedURLs(for: tabA.id).map(\.absoluteString) ?? [])")
        for path in ["/ads/banner.js", "/trackers/pixel.gif", "/analytics/collect"] {
            XCTAssertEqual(fixtureFetchCount(path), 0, "\(path) never reached the server")
        }
        XCTAssertEqual(fixtureFetchCount("/firstparty/app.js"), 1, "An allowed request is not counted")

        // The card shows it for the focused tab.
        try runCommand("content blocking", in: browser)
        var card = try bc_cardCount(in: window)
        XCTAssertTrue(card.text.contains(": 3 requests"), card.text)
        let hosts = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerBlockedHosts", in: window) as? NSTextField)
        XCTAssertTrue(hosts.stringValue.contains("(3)"), "One host blocked three times: \(hosts.stringValue)")
        saveSnapshot(window: window, "fixround-adblock-blocked-count-card")
        browser.dismissOverlay()

        // A second tab on the other origin counts on its own.
        let tabB = browser.openTab(url: fixtureURL("/ad-tracker-page", secondary: true))
        try await bc_adPageDone(tabB)
        let reachedB = try await bc_waitForCount(Self.blockedPerAdPage, tabB)
        XCTAssertTrue(reachedB)
        XCTAssertEqual(bc_count(tabA), 3, "Tab A's count didn't change")

        // Navigating B away resets B only.
        let plain = fixtureURL("/bl/page")
        tabB.load(plain)
        let navigated = await waitUntil(timeout: 10) { tabB.state.url?.path == "/bl/page" && !tabB.state.isLoading }
        XCTAssertTrue(navigated)
        XCTAssertEqual(bc_count(tabB), 0, "A new page starts at zero")
        XCTAssertEqual(bc_count(tabA), 3)

        // The card follows the selected tab.
        browser.selectTab(id: tabA.id)
        try runCommand("content blocking", in: browser)
        card = try bc_cardCount(in: window)
        XCTAssertTrue(card.text.contains(": 3 requests"), card.text)
        browser.dismissOverlay()
        browser.selectTab(id: tabB.id)
        try runCommand("content blocking", in: browser)
        card = try bc_cardCount(in: window)
        XCTAssertTrue(card.text.contains(": 0 requests"), card.text)
        browser.dismissOverlay()

        // A reload of A counts the same three again, not six.
        browser.selectTab(id: tabA.id)
        let token = try await loadToken(of: tabA)
        tabA.reload()
        try await bc_adPageDone(tabA, after: token)
        let again = try await bc_waitForCount(Self.blockedPerAdPage, tabA)
        XCTAssertTrue(again, "After a reload: \(bc_count(tabA))")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(bc_count(tabA), 3)
    }

    /// With blocking off (per site, then per Space) nothing is blocked and the count stays 0; the card says why.
    func testBlockedCountIsZeroWithBlockingOff() async throws {
        let window = try await bc_launchAndWait()
        let browser = try browser
        let services = try services()
        let tab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        try await bc_adPageDone(tab)
        let first = try await bc_waitForCount(Self.blockedPerAdPage, tab)
        XCTAssertTrue(first)

        // Space off → the reload blocks nothing.
        let space = browser.currentSpace
        try workspace.contentBlocking.setEnabled(false, inSpace: space.id)
        let rebuilt = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(rebuilt)
        let token = try await loadToken(of: tab)
        tab.reload()
        try await bc_adPageDone(tab, after: token)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(bc_count(tab), 0)
        XCTAssertEqual(fixtureFetchCount("/ads/banner.js"), 1, "The ad request went out while blocking was off")
        try runCommand("content blocking", in: browser)
        let card = try bc_cardCount(in: window)
        XCTAssertTrue(card.text.contains("0 requests"), card.text)
        XCTAssertTrue(card.text.contains("off"), "The card says blocking is off: \(card.text)")
        browser.dismissOverlay()
    }

    /// The card's per-list rows and runtime line carry rule counts, skipped counts, dates and shards.
    func testListDetailTextCarriesCountsDatesAndShards() {
        let state = FilterListManager.ListState(url: "https://example.test/list.txt",
                                                fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                                filters: 81_792, skipped: 38)
        let source = FilterListManager.Source(name: "EasyList", url: URL(string: state.url)!)
        let text = ContentBlockingCard.detailText(for: source, state: state)
        XCTAssertTrue(text.contains("81,792 filters"), text)
        XCTAssertTrue(text.contains("38 skipped"), text)
        XCTAssertTrue(text.contains(state.fetchedAt!.formatted(.dateTime.month(.abbreviated).day())), text)
    }

    private func fixtureFetchCount(_ path: String) -> Int {
        fixtureServer.requestCount(matchingPath: path, origin: .primary)
    }
}
