@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (fix round 2026-12-08, "real and visible", QA) Adversarial tests for the per-tab blocked-request count on the
/// real path: real web views, the built-in compiled rule list, the fixture server. They need the lead diff that
/// forwards `contentRuleListWithIdentifier:performedAction:forURL:` and `didCommit` (`adblock-request-visible-1b`).
extension ContentBlockingE2ETests {
    private func qa_launch(_ arguments: [String] = ["-AppleInterfaceStyle", "Light"]) async throws -> NSWindow {
        let window = relaunchSession(storageID: nil, arguments: arguments)
        let services = try services()
        let ready = await waitUntil(timeout: 10) { services.isBlockingReady }
        XCTAssertTrue(ready, "Rule lists compile")
        return window
    }

    private var qa_counter: BlockedContentCounter { get throws { try services().filterLists.blockedCounter } }

    private func qa_count(_ tab: BrowserTabHandle) -> Int { (try? qa_counter.count(for: tab.id)) ?? -1 }

    private func qa_waitCount(_ tab: BrowserTabHandle, atLeast n: Int, timeout: TimeInterval = 10) async -> Bool {
        await waitUntil(timeout: timeout) { self.qa_count(tab) >= n }
    }

    private nonisolated static func qa_html(_ title: String, _ body: String) -> LocalHTTPFixtureServer.HTTPResponse {
        .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>\(title)</title></head><body>\(body)</body></html>")
    }

    private func qa_registerRoutes() {
        let secondary = fixtureServer.secondaryBaseURL.absoluteString
        // A page that keeps requesting new blocked addresses (a slow script / beacon loop).
        fixtureServer.registerRoute("/bqa/ticker") { _ in
            Self.qa_html("Ticker", "<script>let i = 0; setInterval(() => { fetch('/ads/tick-' + (i++) + '.gif', {mode: 'no-cors'}).catch(() => {}); }, 60);</script>")
        }
        fixtureServer.registerRoute("/bqa/slow") { _ in
            let response = Self.qa_html("Slow B", "slow")
            return LocalHTTPFixtureServer.HTTPResponse(contentType: response.contentType, body: response.body, delay: 1.5)
        }
        fixtureServer.registerRoute("/bqa/nocontent") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 204, statusText: "No Content", contentType: "text/plain", body: Data())
        }
        fixtureServer.registerRoute("/bqa/file") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                                                headers: ["Content-Disposition": "attachment; filename=\"bqa.bin\""],
                                                body: Data(repeating: 7, count: 64))
        }
        fixtureServer.registerRoute("/bqa/plain") { _ in Self.qa_html("Plain", "plain") }
        fixtureServer.registerRoute("/bqa/frames") { _ in
            Self.qa_html("Frames", "<img src=\"/ads/main.gif\"><iframe id=\"f1\" src=\"/bqa/frame1\"></iframe><iframe id=\"f2\" src=\"\(secondary)/bqa/frame2\"></iframe>")
        }
        for n in 1...3 {
            fixtureServer.registerRoute("/bqa/frame\(n)") { _ in Self.qa_html("Frame \(n)", "<img src=\"/ads/f\(n).gif\">") }
        }
        fixtureServer.registerRoute("/bqa/one") { _ in Self.qa_html("One", "<img src=\"/ads/one.gif\">") }
        fixtureServer.registerRoute("/bqa/dupes") { _ in
            Self.qa_html("Dupes", "<script>for (let i = 0; i < 5; i++) { fetch('/ads/same.gif', {mode: 'no-cors', cache: 'no-store'}).catch(() => {}); } for (let i = 0; i < 5; i++) { fetch('/ads/u.gif?n=' + i, {mode: 'no-cors'}).catch(() => {}); }</script>")
        }
        fixtureServer.registerRoute("/bqa/popup") { _ in Self.qa_html("Popup", "<img src=\"/ads/p1.gif\"><img src=\"/ads/p2.gif\">") }
    }

    /// The count describes the page on screen: late loads of the old page stay with it, a new page starts at zero
    /// when it commits (not when it starts), and a navigation that never commits keeps the old page's count.
    func testBlockedCountFollowsThePageOnScreenNotTheNavigation() async throws {
        _ = try await qa_launch()
        qa_registerRoutes()
        let browser = try browser
        let tab = browser.openTab(url: fixtureURL("/bqa/ticker"))
        let started = await qa_waitCount(tab, atLeast: 25, timeout: 15)
        XCTAssertTrue(started, "The ticker page's blocked requests are counted: \(qa_count(tab))")

        // A slow navigation: until B commits, the ticker is still on screen and keeps its count.
        let before = qa_count(tab)
        tab.load(fixtureURL("/bqa/slow"))
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertGreaterThanOrEqual(qa_count(tab), before, "The old page's count survives the start of a navigation")
        XCTAssertEqual(tab.state.title, "Ticker", "The old page is still on screen")
        let committed = await waitForLoad(of: tab, title: "Slow B", timeout: 10)
        XCTAssertTrue(committed)
        XCTAssertEqual(qa_count(tab), 0, "The new page starts at zero, whatever the old page loaded while it was pending")
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(qa_count(tab), 0, "The old page is gone: nothing more is counted")

        // Navigations that never commit leave the page on screen, and its count, alone.
        tab.load(fixtureURL("/bqa/ticker"))
        let again = await qa_waitCount(tab, atLeast: 25, timeout: 15)
        XCTAssertTrue(again)
        for (label, url) in [("204 No Content", fixtureURL("/bqa/nocontent")),
                             ("download", fixtureURL("/bqa/file")),
                             ("connection refused", URL(string: "http://127.0.0.1:9/")!)] {
            let floor = qa_count(tab)
            tab.load(url)
            try await Task.sleep(nanoseconds: 700_000_000)
            XCTAssertGreaterThanOrEqual(qa_count(tab), floor, "\(label): the page on screen keeps its count")
            XCTAssertEqual(tab.state.title, "Ticker", "\(label): the ticker is still on screen")
        }
        // The user's Stop.
        let floor = qa_count(tab)
        tab.load(fixtureURL("/bqa/slow"))
        try await Task.sleep(nanoseconds: 300_000_000)
        tab.stopLoading()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertGreaterThanOrEqual(qa_count(tab), floor, "Stop keeps the count of the page on screen")
    }

    /// Blocked loads in a same-origin and a cross-origin frame count for the tab; a frame navigating by itself
    /// adds to the count and never resets it. A fragment / pushState change keeps the count too.
    func testBlockedCountIncludesFramesAndSubframeNavigationDoesNotReset() async throws {
        _ = try await qa_launch()
        qa_registerRoutes()
        let browser = try browser
        let tab = browser.openTab(url: fixtureURL("/bqa/frames"))
        let counted = await qa_waitCount(tab, atLeast: 3)
        XCTAssertTrue(counted, "Main page + same-origin frame + cross-origin frame: \(qa_count(tab)) \((try? qa_counter.recentBlockedURLs(for: tab.id).map(\.absoluteString)) ?? [])")
        XCTAssertEqual(qa_count(tab), 3)
        _ = try await driver.evaluateJavaScript("document.getElementById('f1').src = '/bqa/frame3'; 0", in: webView(of: tab))
        let more = await qa_waitCount(tab, atLeast: 4)
        XCTAssertTrue(more, "The frame's new page adds its blocked load: \(qa_count(tab))")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(qa_count(tab), 4, "A subframe navigation never resets the count")
        _ = try await driver.evaluateJavaScript("location.hash = 'x'; history.pushState({}, '', '/bqa/pushed'); 0", in: webView(of: tab))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(qa_count(tab), 4, "Same-document navigation keeps the count")
    }

    /// Counts land on the right tab: two tabs, a popup, an incognito window, a woken tab; closed tabs are
    /// forgotten; the same address counts once, distinct addresses each count, and the per-tab cap holds.
    func testBlockedCountIsPerTabAcrossPopupIncognitoHibernationAndClosing() async throws {
        _ = try await qa_launch()
        qa_registerRoutes()
        let browser = try browser
        let counter = try qa_counter
        let tabA = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        let a = await qa_waitCount(tabA, atLeast: 3)
        XCTAssertTrue(a)

        // A popup counts for itself, not for its opener.
        _ = try await driver.evaluateJavaScript("window.open('/bqa/popup'); 0", in: webView(of: tabA))
        let popupShown = await waitUntil(timeout: 10) { browser.selectedTab?.state.title == "Popup" }
        XCTAssertTrue(popupShown)
        let popup = try XCTUnwrap(browser.selectedTab)
        let p = await qa_waitCount(popup, atLeast: 2)
        XCTAssertTrue(p)
        XCTAssertEqual(qa_count(popup), 2)
        XCTAssertEqual(qa_count(tabA), 3, "The opener's count is unchanged")

        // Incognito: its own tab, its own count.
        let incognito = app.openIncognitoWindow()
        let incognitoTab = incognito.openTab(url: fixtureURL("/ad-tracker-page"))
        let i = await qa_waitCount(incognitoTab, atLeast: 3)
        XCTAssertTrue(i, "Incognito counts blocked loads too")
        XCTAssertEqual(qa_count(incognitoTab), 3)
        XCTAssertEqual(qa_count(tabA), 3)
        incognito.window?.close()

        // A tab that sleeps and wakes counts the woken page once, not on top of the old count.
        browser.selectTab(id: popup.id)
        tabA.hibernate()
        tabA.wake()
        let woke = await waitUntil(timeout: 10) { !tabA.state.isLoading && tabA.state.title == "Ad Tracker Page Done" }
        XCTAssertTrue(woke)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(qa_count(tabA), 3, "After wake: \(qa_count(tabA))")

        // Same address ×5 counts once; five distinct addresses count five.
        let dupes = browser.openTab(url: fixtureURL("/bqa/dupes"))
        let d = await qa_waitCount(dupes, atLeast: 6)
        XCTAssertTrue(d, "1 + 5: \(qa_count(dupes))")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(qa_count(dupes), 6, "The same address counts once per page; distinct ones count each")

        // The per-tab cap: 5,100 distinct addresses record 5,000.
        let webTab = try XCTUnwrap(dupes as? WebKitTab)
        for n in 0..<5100 { counter.record(tab: webTab, url: URL(string: "https://cap.example/ads/\(n)")!) }
        XCTAssertEqual(qa_count(dupes), 5000)
        XCTAssertLessThanOrEqual(counter.recentBlockedURLs(for: dupes.id).count, 40)
        XCTAssertLessThanOrEqual(counter.topHosts(for: dupes.id).count, 3)

        // 20 tabs opened and closed leave nothing behind once the next tab records.
        for _ in 0..<20 {
            let t = browser.openTab(url: fixtureURL("/ad-tracker-page"))
            _ = await qa_waitCount(t, atLeast: 1, timeout: 15)
            browser.closeTab(id: t.id)
        }
        let last = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        let l = await qa_waitCount(last, atLeast: 3, timeout: 15)
        XCTAssertTrue(l)
        XCTAssertLessThanOrEqual(counter.trackedTabCount, 6, "Closed tabs are forgotten: \(counter.trackedTabCount) tracked")
    }

    /// The card: a count that changes while it is open updates live, observers are per card (two cards, one
    /// closed) and released on dismissal, singular / thousands labels, long hosts stay inside the card.
    func testBlockedCountCardUpdatesLiveAndObserversAreReleased() async throws {
        let window = try await qa_launch()
        qa_registerRoutes()
        let browser = try browser
        let counter = try qa_counter

        // Observers are a set: removing one leaves the other.
        var firedA = 0, firedB = 0
        let tokenA = counter.addObserver { firedA += 1 }
        let tokenB = counter.addObserver { firedB += 1 }
        XCTAssertEqual(counter.observerCount, 2)
        let tab = browser.openTab(url: fixtureURL("/bqa/one"))
        let one = await qa_waitCount(tab, atLeast: 1)
        XCTAssertTrue(one)
        XCTAssertGreaterThan(firedA, 0)
        XCTAssertEqual(firedA, firedB)
        counter.removeObserver(tokenA)
        let beforeB = firedB
        let webTab = try XCTUnwrap(tab as? WebKitTab)
        counter.record(tab: webTab, url: URL(string: "https://x.example/ads/1")!)
        XCTAssertEqual(firedA, beforeB, "A removed observer no longer fires")
        XCTAssertGreaterThan(firedB, beforeB, "The other keeps working")
        counter.removeObserver(tokenB)
        XCTAssertEqual(counter.observerCount, 0)

        // The card registers one observer and releases it when dismissed.
        try runCommand("content blocking", in: browser)
        XCTAssertEqual(counter.observerCount, 1)
        var label = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerBlockedCount", in: window) as? NSTextField)
        XCTAssertEqual(label.stringValue, "Blocked on this page: 2 requests")
        // Singular and thousands.
        let fresh = browser.openTab(url: fixtureURL("/bqa/one"))
        _ = await qa_waitCount(fresh, atLeast: 1)
        browser.dismissOverlay()
        XCTAssertEqual(counter.observerCount, 0, "Dismissing the card releases its observer")
        try runCommand("content blocking", in: browser)
        label = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerBlockedCount", in: window) as? NSTextField)
        XCTAssertEqual(label.stringValue, "Blocked on this page: 1 request")

        // Live update while the card is open: a ticker page keeps counting.
        browser.dismissOverlay()
        let ticker = browser.openTab(url: fixtureURL("/bqa/ticker"))
        _ = await waitForLoad(of: ticker, title: "Ticker")
        try runCommand("content blocking", in: browser)
        let first = qa_count(ticker)
        let live = await waitUntil(timeout: 10) {
            guard let l = self.driver.findView(identifier: "aere.contentBlockerBlockedCount", in: window) as? NSTextField else { return false }
            let n = Int(l.stringValue.filter(\.isNumber)) ?? 0
            return n > first + 3
        }
        XCTAssertTrue(live, "The open card follows the page's count")
        browser.dismissOverlay()

        // 1,234 requests and a very long host stay inside the card, in Light and Dark.
        let longHost = String(repeating: "a", count: 55) + "." + String(repeating: "b", count: 55) + ".example"
        for n in 0..<1234 { counter.record(tab: try XCTUnwrap(ticker as? WebKitTab), url: URL(string: "https://\(longHost)/ads/z\(n)")!) }
        for appearance in ["Light", "Dark"] {
            window.appearance = NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
            try runCommand("content blocking", in: try self.browser)
            let l = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerBlockedCount", in: window) as? NSTextField)
            let h = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockerBlockedHosts", in: window) as? NSTextField)
            XCTAssertTrue(l.stringValue.contains("1,2"), "\(appearance): \(l.stringValue)")
            XCTAssertTrue(l.stringValue.hasSuffix("requests"), l.stringValue)
            let card = try XCTUnwrap(driver.findView(identifier: "aere.contentBlockingCard", in: window))
            let inCard = card.convert(h.bounds, from: h)
            XCTAssertLessThanOrEqual(inCard.maxX, card.bounds.maxX + 1, "\(appearance): the host line stays inside the card")
            XCTAssertGreaterThanOrEqual(inCard.minX, -1)
            saveSnapshot(window: window, "fixround-adblock-blocked-count-long-\(appearance.lowercased())")
            try self.browser.dismissOverlay()
        }
    }

    /// Back to a page after leaving it: documents what the count shows (a bfcache restore loads nothing).
    func testBlockedCountAfterBackNavigation() async throws {
        _ = try await qa_launch()
        qa_registerRoutes()
        let browser = try browser
        let tab = browser.openTab(url: fixtureURL("/ad-tracker-page"))
        let a = await qa_waitCount(tab, atLeast: 3)
        XCTAssertTrue(a)
        tab.load(fixtureURL("/bqa/plain"))
        _ = await waitForLoad(of: tab, title: "Plain")
        XCTAssertEqual(qa_count(tab), 0)
        tab.goBack()
        _ = await waitForLoad(of: tab, title: "Ad Tracker Page Done")
        try await Task.sleep(nanoseconds: 800_000_000)
        let n = qa_count(tab)
        // Either the page reloaded (3 again) or WebKit restored it from its page cache and loaded nothing (0):
        // a known limit, recorded in docs/features/fixround-2026-12-08-adblock.md. Never more than the page's own.
        XCTAssertTrue(n == 3 || n == 0, "After Back: \(n)")
        print("BQA-METRIC count after Back = \(n)")
    }
}
