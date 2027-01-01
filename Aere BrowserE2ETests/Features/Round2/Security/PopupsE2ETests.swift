@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Round 2, 2026-12-10, security area) Pop-ups per site, the way a user meets them.
///
/// User story: a page opens a window on its own (a timer, an onload ad). Aere refuses it and shows a quiet banner in
/// the page: "Pop-up blocked — Allow Pop-ups / Open It / Dismiss". Further blocks on the same page only bump the count.
/// "Open It" opens that one window as a normal pop-up tab (the page keeps `window.opener`); "Allow Pop-ups" lets the
/// site open windows from now on, and the answer survives a relaunch. A private window's answer is never stored.
/// Windows opened from the user's own click open exactly as before, and the burst limit still holds.
@MainActor
final class PopupsE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        registerRoutes()
    }

    override func tearDownWithError() throws {
        TabNoticeView.answerDelay = 0.5
        try super.tearDownWithError()
    }

    private func registerRoutes() {
        fixtureServer.registerRoute("/pp/page") { request in
            let auto = request.query.contains("auto=")
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Popup Page</title></head><body>
            <button id="now" style="width:160px;height:40px" onclick="window.__w = window.open('/pp/child?from=now', '_blank')">Open now</button>
            <button id="later" style="width:160px;height:40px" onclick="setTimeout(() => { window.__w = window.open('/pp/child?from=later', '_blank'); }, 1600)">Open later</button>
            <button id="blank" style="width:160px;height:40px" onclick="setTimeout(() => { window.open(); }, 1600)">Blank later</button>
            <button id="hostile" style="width:160px;height:40px" onclick="setTimeout(() => { window.open('javascript:alert(1)'); }, 1600)">Hostile later</button>
            <div id="load-token"></div><script>document.getElementById('load-token').textContent = String(Math.random());</script>
            \(auto ? "<script>setTimeout(() => window.open('/pp/child?from=auto', '_blank'), 150);</script>" : "")
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/pp/child") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Child</title></head><body><p>child</p>
            <script>document.title = 'Child ' + (window.opener ? 'with opener' : 'no opener');</script></body></html>
            """)
        }
    }

    // MARK: Helpers

    private func popupPage(auto: Bool = false, secondary: Bool = false) -> URL {
        fixtureURL("/pp/page" + (auto ? "?auto=1" : ""), secondary: secondary)
    }

    private func notice(in window: NSWindow) -> TabNoticeView? {
        driver.findView(identifier: PopupBlocker.noticeIdentifier, in: window) as? TabNoticeView
    }

    private func noticeCount(in window: NSWindow) -> String? {
        notice(in: window)?.accessibilityValue() as? String
    }

    /// A real click (mouse down / up through the window) on the button `identifier` once the banner's guard is over.
    private func press(_ identifier: String, in window: NSWindow) async throws {
        await waitUntilTakesAnswers(identifier, in: window)
        window.layoutIfNeeded()
        let button = try XCTUnwrap(driver.findView(identifier: identifier, in: window), "Missing \(identifier)")
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        driver.clickInWindow(at: point, in: window)
    }

    /// Waits until the browser selects a new tab showing the child page; returns it.
    private func waitForChild(other opener: BrowserTabHandle, from: String,
                              in browser: BrowserWindowController) async -> BrowserTabHandle? {
        let found = await waitUntil(timeout: 10) {
            guard let tab = browser.selectedTab, tab.id != opener.id, tab.state.url?.path() == "/pp/child",
                  tab.state.url?.query()?.contains("from=\(from)") == true, !tab.state.isLoading,
                  tab.state.title.hasPrefix("Child ") else { return false }
            return true
        }
        return found ? browser.selectedTab : nil
    }

    private static func blocked(_ tab: BrowserTabHandle) -> Int { (tab as? WebKitTab)?.popupsBlockedWithoutGesture ?? -1 }

    // MARK: Tests

    /// Story: an onload ad window is blocked with a banner; a second block on the page bumps the count to "2 pop-ups
    /// blocked"; Allow Pop-ups stores the site's answer and the banner goes; reloading opens the window as an Aere
    /// pop-up tab that keeps `window.opener`; another site is still blocked; after a relaunch the answer holds.
    func testBlockedWindowShowsANoticeAllowIsStoredAndSurvivesARelaunch() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        registerRoutes()
        await PopupSiteSettings.current.whenLoaded()
        var browser = try browser
        var window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(popupPage(auto: true))
        let web = try webView(of: tab)

        await scenario("A window the page opens on its own is blocked with a notice") {
            let shown = await waitUntil(timeout: 5) { self.notice(in: window) != nil }
            XCTAssertTrue(shown, "The banner shows (blocked \(Self.blocked(tab)))")
            XCTAssertEqual(noticeCount(in: window), "1")
            XCTAssertEqual(notice(in: window)?.accessibilityLabel(), "Pop-up blocked")
            XCTAssertEqual(browser.selectedTab?.id, tab.id, "Nothing opened")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pp/child"), 0, "The window never loaded")
            XCTAssertTrue(notice(in: window)?.isDescendant(of: web) == true, "The banner lives in the page's own web view")
        }
        try await scenario("A second block on the page bumps the count in the same banner (#1404)") {
            TabNoticeView.answerDelay = 0.5
            let first = notice(in: window)
            do { let clicked = try await clickElement("#later", in: web); XCTAssertTrue(clicked, "Clicked #later") }
            let counted = await waitUntil(timeout: 5) { self.noticeCount(in: window) == "2" }
            XCTAssertTrue(counted, "Count \(String(describing: noticeCount(in: window)))")
            XCTAssertEqual(notice(in: window)?.accessibilityLabel(), "2 pop-ups blocked")
            // Updated in place, not rebuilt: a page calling window.open over and over can't keep restarting the
            // banner's press guard (its buttons never change under the pointer, so the guard needn't restart).
            XCTAssertTrue(notice(in: window) === first, "The same banner shows the new count")
        }
        try await scenario("Allow Pop-ups stores the answer and the next window opens as a pop-up tab with its opener") {
            try await press("aere.popupAllow", in: window)
            let gone = await waitUntil(timeout: 3) { self.notice(in: window) == nil }
            XCTAssertTrue(gone, "The banner goes")
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: tab.state.url), .allow)
            let stored = await (try XCTUnwrap(try workspace.store)).storedPopupAnswers()
            XCTAssertEqual(stored.map(\.site), [PrivacySiteSettings.siteKey(for: tab.state.url)!])
            XCTAssertEqual(stored.first?.allow, true)
            tab.reload()
            let child = await waitForChild(other: tab, from: "auto", in: browser)
            XCTAssertNotNil(child, "The allowed site's window opened")
            XCTAssertEqual(child?.state.title, "Child with opener")
            XCTAssertEqual((tab as? WebKitTab)?.popupsAllowedBySite, 1)
        }
        try await scenario("Another site is still blocked") {
            let other = try await openTabAndWait(popupPage(auto: true, secondary: true))
            let shown = await waitUntil(timeout: 5) { self.notice(in: window) != nil }
            XCTAssertTrue(shown)
            XCTAssertEqual(Self.blocked(other), 1)
        }
        try await scenario("After a relaunch the answer holds") {
            try XCTUnwrap(try workspace.store).flush()
            relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            registerRoutes()
            await PopupSiteSettings.current.whenLoaded()
            browser = try self.browser
            window = try XCTUnwrap(browser.window)
            let again = try await openTabAndWait(popupPage(auto: true))
            let child = await waitForChild(other: again, from: "auto", in: browser)
            XCTAssertNotNil(child, "Still allowed after the relaunch")
            XCTAssertEqual(child?.state.title, "Child with opener")
            XCTAssertEqual(Self.blocked(again), 0)
        }
    }

    /// Story: a window the user opens with a click opens at once with its opener (no banner, nothing counted); a
    /// window a page opens 1.6 s after the click (past WebKit's 1 s gesture forwarding) is blocked; "Open It" opens
    /// that one window once as a pop-up tab with `window.opener`, without allowing the site; a burst of clicked
    /// windows is still capped by the limiter.
    func testUserClicksStillOpenWindowsAndOpenItOpensTheBlockedOneOnce() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(popupPage())
        let web = try webView(of: tab)

        try await scenario("A click opens a window at once, with its opener") {
            do { let clicked = try await clickElement("#now", in: web); XCTAssertTrue(clicked, "Clicked #now") }
            let child = await waitForChild(other: tab, from: "now", in: browser)
            XCTAssertEqual(child?.state.title, "Child with opener")
            XCTAssertEqual(Self.blocked(tab), 0)
            XCTAssertNil(notice(in: window))
            XCTAssertEqual((tab as? WebKitTab)?.lastPopupKeptOpener, true)
            browser.selectTab(id: tab.id)
            _ = await waitUntil(timeout: 5) { web.window != nil }
        }
        try await scenario("A window opened 1.6 s after the click is blocked") {
            do { let clicked = try await clickElement("#later", in: web); XCTAssertTrue(clicked, "Clicked #later") }
            let shown = await waitUntil(timeout: 6) { self.notice(in: window) != nil }
            XCTAssertTrue(shown, "Blocked: \(Self.blocked(tab))")
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/pp/child"), 1, "Only the clicked window loaded")
            XCTAssertNotNil(driver.findView(identifier: "aere.popupOpenOnce", in: window), "Open It is offered for an http address")
        }
        try await scenario("Open It opens that window once, with its opener, without allowing the site") {
            try await press("aere.popupOpenOnce", in: window)
            let child = await waitForChild(other: tab, from: "later", in: browser)
            XCTAssertNotNil(child, "The blocked window opened")
            XCTAssertEqual(child?.state.title, "Child with opener", "Opened from the page, so it keeps its opener")
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: tab.state.url), .blockAndNotify,
                           "Open It doesn't change the site's answer")
            browser.selectTab(id: tab.id)
            _ = await waitUntil(timeout: 5) { web.window != nil }
            XCTAssertNil(notice(in: window), "The banner went with Open It")
        }
        try await scenario("A burst of clicked windows is still capped") {
            let before = (tab as? WebKitTab)?.blockedPopupCount ?? 0
            _ = try await evaluateJavaScript("for (let i = 0; i < 8; i++) { window.open('/pp/child?from=burst' + i, '_blank'); } 0", in: web)
            let capped = await waitUntil(timeout: 5) { ((tab as? WebKitTab)?.blockedPopupCount ?? 0) - before >= 4 }
            XCTAssertTrue(capped, "The burst limiter still refuses windows past its limit")
            XCTAssertNil(notice(in: window), "Burst-limited windows don't raise the pop-up banner")
        }
    }

    /// Story: after Dismiss the banner stays away for this page while later blocks are counted quietly; a new page
    /// starts over; a window opened without an address (about:blank) or with a javascript: address gets no Open It;
    /// the Site Settings row flips Allow ↔ Block and Reset; Block refuses quietly; Forget This Site drops the answer.
    func testDismissBlankAndHostileWindowsSiteSettingsRowAndForgetThisSite() async throws {
        let browser = try browser
        let window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(popupPage(auto: true))
        let web = try webView(of: tab)
        _ = await waitUntil(timeout: 5) { self.notice(in: window) != nil }

        try await scenario("Dismiss hides it for the page; later blocks are counted quietly") {
            try await press("aere.popupDismiss", in: window)
            let gone = await waitUntil(timeout: 3) { self.notice(in: window) == nil }
            XCTAssertTrue(gone)
            do { let clicked = try await clickElement("#later", in: web); XCTAssertTrue(clicked, "Clicked #later") }
            let counted = await waitUntil(timeout: 6) { Self.blocked(tab) == 2 }
            XCTAssertTrue(counted)
            XCTAssertNil(notice(in: window), "Still dismissed on this page")
            XCTAssertEqual((tab as? WebKitTab)?.popupNotice?.count, 2, "The dismissed notice keeps counting quietly")
            XCTAssertEqual((tab as? WebKitTab)?.popupNotice?.isDismissed, true)
        }
        try await scenario("A blank window and a javascript: window get no Open It") {
            tab.load(popupPage())
            _ = await waitForLoad(of: tab, title: "Popup Page")
            XCTAssertNil(notice(in: window), "A new page starts without a banner")
            do { let clicked = try await clickElement("#blank", in: web); XCTAssertTrue(clicked, "Clicked #blank") }
            let shown = await waitUntil(timeout: 6) { self.notice(in: window) != nil }
            XCTAssertTrue(shown)
            XCTAssertNil(driver.findView(identifier: "aere.popupOpenOnce", in: window), "about:blank can't be opened")
            do { let clicked = try await clickElement("#hostile", in: web); XCTAssertTrue(clicked, "Clicked #hostile") }
            let counted = await waitUntil(timeout: 6) { self.noticeCount(in: window) == "2" }
            XCTAssertTrue(counted)
            XCTAssertNil(driver.findView(identifier: "aere.popupOpenOnce", in: window), "javascript: is never opened")
            XCTAssertNil(PopupBlocker.openableURL(URL(string: "javascript:alert(1)")!))
            XCTAssertNil(PopupBlocker.openableURL(URL(string: "file:///etc/hosts")!))
            XCTAssertNil(PopupBlocker.openableURL(URL(string: "data:text/html,hi")!))
        }
        try await scenario("The Site Settings row: Allow, Block (quiet), Reset") {
            let url = tab.state.url
            var row = try XCTUnwrap(PopupSitePolicy.siteSettingsRow(profile: tab.profile, url: url))
            XCTAssertEqual(row.value, "Block and Notify")
            XCTAssertEqual(row.actionTitle, "Allow")
            XCTAssertNil(row.secondaryTitle)
            XCTAssertTrue(PopupSitePolicy.handleSiteSettingsAction("popups", profile: tab.profile, url: url))
            row = try XCTUnwrap(PopupSitePolicy.siteSettingsRow(profile: tab.profile, url: url))
            XCTAssertEqual(row.value, "Allow")
            XCTAssertEqual(row.actionTitle, "Block")
            XCTAssertTrue(PopupSitePolicy.handleSiteSettingsAction("popups", profile: tab.profile, url: url))
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: url), .block)
            XCTAssertFalse(PopupSitePolicy.handleSiteSettingsAction("camera", profile: tab.profile, url: url))
            XCTAssertNil(PopupSitePolicy.siteSettingsRow(profile: tab.profile, url: URL(string: "about:blank")))

            let before = Self.blocked(tab)
            tab.load(popupPage(auto: true))
            let quiet = await waitUntil(timeout: 5) { Self.blocked(tab) == before + 1 }
            XCTAssertTrue(quiet, "Blocked: \(Self.blocked(tab))")
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertNil(notice(in: window), "Block refuses without a banner")

            browser.showSiteSettings()
            XCTAssertTrue(driver.pressElement(identifier: "aere.sitePermissionRevoke.popups", in: window))
            browser.dismissOverlay()
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: url), .blockAndNotify)
        }
        try await scenario("Forget This Site drops the answer (stored row too)") {
            let url = tab.state.url
            PopupSiteSettings.current.set(.allow, profile: tab.profile, url: url)
            let store = try XCTUnwrap(try workspace.store)
            var stored = await store.storedPopupAnswers()
            XCTAssertEqual(stored.count, 1)
            let host = try XCTUnwrap(url?.host())
            try await workspace.forgetSite(host: host, profileID: tab.profile.id)
            XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: url), .blockAndNotify)
            stored = await store.storedPopupAnswers()
            XCTAssertTrue(stored.isEmpty, "The stored answer is gone: \(stored)")
        }
    }

    /// Story: in a private window the banner works and Allow lets the site open windows there, but nothing is stored,
    /// the normal window's profile is unaffected, and the answer ends with the private window.
    func testPrivateWindowAnswersAreNeverStored() async throws {
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let window = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: popupPage(auto: true))
        let shown = await waitUntil(timeout: 8) { self.notice(in: window) != nil }
        XCTAssertTrue(shown, "The banner shows in a private window")
        try await press("aere.popupAllow", in: window)
        XCTAssertEqual(PopupSiteSettings.current.answer(profile: tab.profile, url: tab.state.url), .allow)
        tab.reload()
        let opened = await waitUntil(timeout: 10) {
            incognito.selectedTab?.id != tab.id && incognito.selectedTab?.state.title == "Child with opener"
        }
        XCTAssertTrue(opened, "Allowed in the private window")
        let stored = await (try XCTUnwrap(try workspace.store)).storedPopupAnswers()
        XCTAssertTrue(stored.isEmpty, "Nothing written: \(stored)")
        let normal = try await openTabAndWait(popupPage(auto: true))
        let blockedNormally = await waitUntil(timeout: 5) { Self.blocked(normal) == 1 }
        XCTAssertTrue(blockedNormally, "The normal profile still blocks")
        let profileID = tab.profile.id
        incognito.window?.close()
        _ = await waitUntil(timeout: 3) { PopupSiteSettings.current.sites(profileID: profileID).isEmpty }
        XCTAssertTrue(PopupSiteSettings.current.sites(profileID: profileID).isEmpty, "Ended with the private window")
    }
}
