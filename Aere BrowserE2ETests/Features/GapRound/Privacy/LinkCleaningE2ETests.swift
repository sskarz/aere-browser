@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Privacy round 2026-12-10) Tracking-parameter stripping, as a user meets it: links clicked, opened in a new tab,
/// followed through a server redirect or typed lose `utm_*` / `fbclid` / `gclid`…, the server never sees them and
/// Back / Forward only hold the clean address; forms and fragment-only moves are never touched; a site that keeps
/// sending the parameter back can't make the tab reload forever; Copy URL (⇧⌘C) cleans too; the per-site switch
/// (real click in Site Settings) survives a relaunch; the global switch; incognito.
@MainActor
final class LinkCleaningE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        registerRoutes()
    }

    // MARK: Tests

    /// Story: on a news list I click a tracked link (`?id=7&utm_source=news&fbclid=abc&keep=yes#comments`); the article
    /// opens as `?id=7&keep=yes#comments`, and Back / Forward never show the tracked address. A redirect that adds
    /// `utm_medium`, a link that opens a new tab and an address I type with `utm_campaign` all arrive clean. A search
    /// form with a `utm_source` field keeps it (forms are the site's own data); `#top` on a tracked page doesn't reload.
    func testLinksRedirectsNewTabsAndTypedAddressesLoseTrackingParameters() async throws {
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/lc/list"))
        let web = try webView(of: tab)

        try await scenario("A clicked link: clean address, fragment kept, server never sees the parameters") {
            let clicked = try await clickElement("#tracked", in: web)
            XCTAssertTrue(clicked)
            let expected = fixtureURL("/lc/article?id=7&keep=yes#comments").absoluteString
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.absoluteString == expected && !tab.state.isLoading }
            XCTAssertTrue(loaded, "At \(String(describing: tab.state.url))")
            XCTAssertEqual(articleQueries(), ["id=7&keep=yes"], "The server only saw the clean address")
            tab.goBack()
            let back = await waitUntil(timeout: 10) { tab.state.url?.path() == "/lc/list" && !tab.state.isLoading }
            XCTAssertTrue(back)
            tab.goForward()
            let forward = await waitUntil(timeout: 10) { tab.state.url?.absoluteString == expected && !tab.state.isLoading }
            XCTAssertTrue(forward)
            let entries = web.backForwardList.backList + [web.backForwardList.currentItem].compactMap { $0 } + web.backForwardList.forwardList
            XCTAssertFalse(entries.contains { $0.url.absoluteString.contains("utm_") || $0.url.absoluteString.contains("fbclid") },
                           "Back / Forward hold only clean addresses")
            tab.goBack()
            _ = await waitUntil(timeout: 10) { tab.state.url?.path() == "/lc/list" && !tab.state.isLoading }
        }
        try await scenario("A server redirect that adds utm_medium") {
            let clicked = try await clickElement("#redirect", in: web)
            XCTAssertTrue(clicked)
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.query() == "id=9&keep=1" && !tab.state.isLoading }
            XCTAssertTrue(loaded, "At \(String(describing: tab.state.url))")
            XCTAssertFalse(articleQueries().contains { $0.contains("utm_") })
            tab.goBack()
            _ = await waitUntil(timeout: 10) { tab.state.url?.path() == "/lc/list" && !tab.state.isLoading }
        }
        try await scenario("A target=_blank link opens a clean new tab") {
            let clicked = try await clickElement("#blank", in: web)
            XCTAssertTrue(clicked)
            let found = await waitUntil(timeout: 10) {
                guard let opened = browser.selectedTab, opened.id != tab.id else { return false }
                // Loaded, not just there: the new tab has the raw address for a moment, until Aere cancels it and loads the
                // clean one (the server never gets the raw one: checked below).
                return opened.state.url?.path() == "/lc/article" && !opened.state.isLoading && opened.state.title == "Article"
            }
            XCTAssertTrue(found, "New tab: \(String(describing: browser.selectedTab?.state.url)) popups=\((tab as? WebKitTab)?.popupRequestCount ?? -1)")
            XCTAssertEqual(browser.selectedTab?.state.url?.query(), "id=8")
            XCTAssertFalse(articleQueries().contains { $0.contains("gclid") })
            browser.selectTab(id: tab.id)
            _ = await waitUntil(timeout: 5) { web.window != nil }
        }
        try await scenario("A GET form keeps its own utm_source field") {
            let clicked = try await clickElement("#go", in: web)
            XCTAssertTrue(clicked)
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.path() == "/lc/search" && !tab.state.isLoading }
            XCTAssertTrue(loaded)
            XCTAssertEqual(tab.state.url?.query(), "q=cats&utm_source=form", "Forms are never rewritten")
        }
        try await scenario("A typed address with utm_campaign") {
            browser.showCommandBar(.currentTab)
            try typeInCommandBar(fixtureURL("/lc/article?utm_campaign=spring&id=10").absoluteString)
            try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.query() == "id=10" && !tab.state.isLoading }
            XCTAssertTrue(loaded, "At \(String(describing: tab.state.url))")
        }
        try await scenario("#top on a tracked page (loaded with cleaning off) is a same-page move, not a reload") {
            AereSettings.shared.linkCleaningEnabled = false
            tab.load(fixtureURL("/lc/article?id=11&utm_source=x"))
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.query() == "id=11&utm_source=x" && !tab.state.isLoading }
            XCTAssertTrue(loaded)
            AereSettings.shared.linkCleaningEnabled = true
            let before = articleQueries().count
            let clicked = try await clickElement("#frag", in: web)
            XCTAssertTrue(clicked)
            let moved = await waitUntil(timeout: 5) { tab.state.url?.fragment() == "top" }
            XCTAssertTrue(moved)
            XCTAssertEqual(tab.state.url?.query(), "id=11&utm_source=x", "Fragment moves are left alone")
            try? await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(articleQueries().count, before, "No reload")
        }
        await scenario("A site that keeps redirecting back to the tracked address: let through, no endless reload") {
            tab.load(fixtureURL("/lc/self"))
            let settled = await waitUntil(timeout: 10) { tab.state.title == "Self" && !tab.state.isLoading }
            XCTAssertTrue(settled, "At \(String(describing: tab.state.url))")
            XCTAssertEqual(tab.state.url?.query(), "utm_source=loop")
            XCTAssertLessThanOrEqual(fixtureServer.requestCount(matchingPath: "/lc/self"), 6, "Bounded")
            XCTAssertEqual((tab as? WebKitTab)?.privacyNavigation.rewriteLoopsBroken, 1)
        }
    }

    /// Story: I switch "Remove tracking from links" off for this site (Site Settings, real click): a tracked link keeps
    /// its parameters and ⇧⌘C copies them; after a relaunch it's still off. I switch it back on: ⇧⌘C on the same page
    /// copies the clean address. With the global switch off nothing is touched. An incognito window cleans too.
    func testSiteSwitchCopyURLRelaunchGlobalSwitchAndIncognito() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage)
        defer { relaunchSession(storageID: nil) }
        var browser = try browser
        var window = try XCTUnwrap(browser.window)
        let tab = try await openTabAndWait(fixtureURL("/lc/list"))

        try await scenario("Per-site off: a tracked link keeps its parameters, ⇧⌘C copies them") {
            try setSiteSwitch(on: false, in: browser, window: window)
            let clicked = try await clickElement("#tracked", in: webView(of: tab))
            XCTAssertTrue(clicked)
            let loaded = await waitUntil(timeout: 10) { tab.state.url?.query()?.contains("utm_source=news") == true && !tab.state.isLoading }
            XCTAssertTrue(loaded, "Kept the parameters (at \(String(describing: tab.state.url)))")
            driver.sendKeyEquivalent(characters: "C", modifierFlags: [.command, .shift], keyCode: 8, in: window)
            XCTAssertEqual(URLCopier.copied.last?.query(), "id=7&utm_source=news&fbclid=abc&keep=yes")
        }
        try await scenario("Still off after a relaunch") {
            relaunchSession(storageID: storage)
            browser = try self.browser
            window = try XCTUnwrap(browser.window)
            await PrivacySiteSettings.current?.whenLoaded()
            let page = try await openTabAndWait(fixtureURL("/lc/list"))
            let clicked = try await clickElement("#tracked", in: webView(of: page))
            XCTAssertTrue(clicked)
            let loaded = await waitUntil(timeout: 10) { page.state.url?.path() == "/lc/article" && !page.state.isLoading }
            XCTAssertTrue(loaded)
            XCTAssertTrue(page.state.url?.query()?.contains("utm_source=news") ?? false, "Still off for this site")

            // Switched back on: ⇧⌘C on the same (tracked) page copies the clean address; the toast shows it too.
            try setSiteSwitch(on: true, in: browser, window: window)
            driver.sendKeyEquivalent(characters: "C", modifierFlags: [.command, .shift], keyCode: 8, in: window)
            XCTAssertEqual(URLCopier.copied.last?.query(), "id=7&keep=yes")
            XCTAssertEqual(URLCopier.copied.last?.fragment(), "comments")
            XCTAssertFalse(browser.copiedToast?.detail.contains("utm_") ?? true)
        }
        try await scenario("Global switch off: links and Copy URL are left alone") {
            AereSettings.shared.linkCleaningEnabled = false
            defer { AereSettings.shared.linkCleaningEnabled = true }
            let page = try await openTabAndWait(fixtureURL("/lc/article?id=12&gclid=g"))
            XCTAssertEqual(page.state.url?.query(), "id=12&gclid=g")
            browser.copyURL()
            XCTAssertEqual(URLCopier.copied.last?.query(), "id=12&gclid=g")
        }
        await scenario("Incognito cleans too") {
            let incognito = AereAppController.shared.openIncognitoWindow()
            defer { incognito.window?.close() }
            let privateTab = incognito.openTab(url: fixtureURL("/lc/article?id=13&msclkid=m&utm_term=t"))
            let loaded = await waitUntil(timeout: 10) { privateTab.state.url?.query() == "id=13" && !privateTab.state.isLoading }
            XCTAssertTrue(loaded, "At \(String(describing: privateTab.state.url))")
        }
    }

    // MARK: Helpers

    /// Opens Site Settings for the selected tab and clicks "Remove tracking from links" until it reads `on`.
    private func setSiteSwitch(on: Bool, in browser: BrowserWindowController, window: NSWindow) throws {
        browser.showSiteSettings()
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.sitePrivacy.linkCleaning", in: window) as? ScribbleToggle,
                                   "card=\(driver.findView(identifier: "aere.sitePermissionsCard", in: window) != nil) "
                                       + "settings=\(PrivacySiteSettings.current != nil) url=\(String(describing: browser.selectedTab?.state.url))")
        if toggle.isOn != on {
            window.layoutIfNeeded()
            let point = toggle.convert(NSPoint(x: toggle.bounds.midX, y: toggle.bounds.midY), to: nil)
            driver.clickInWindow(at: point, in: window)
        }
        XCTAssertEqual(toggle.isOn, on, "The switch reads \(on)")
        browser.dismissOverlay()
    }

    private func articleQueries() -> [String] {
        fixtureServer.recordedRequests.filter { $0.path == "/lc/article" }.map(\.query)
    }

    private func registerRoutes() {
        fixtureServer.registerRoute("/lc/list") { _ in
            .html("""
                <!doctype html><title>News</title>
                <a id="tracked" href="/lc/article?id=7&utm_source=news&fbclid=abc&keep=yes#comments">Article 7</a>
                <a id="redirect" href="/lc/redirect">Article 9</a>
                <a id="blank" target="_blank" href="/lc/article?id=8&gclid=x">Article 8</a>
                <form action="/lc/search" method="get"><input name="q" value="cats">
                <input type="hidden" name="utm_source" value="form"><button id="go">Search</button></form>
                """)
        }
        fixtureServer.registerRoute("/lc/article") { request in
            .html("<!doctype html><title>Article</title><p>\(request.query.isEmpty ? "none" : "query")</p>"
                + "<a id=\"frag\" href=\"#top\">top</a><div style=\"height:3000px\"></div>")
        }
        fixtureServer.registerRoute("/lc/redirect") { _ in
            LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                headers: ["Location": "/lc/article?id=9&utm_medium=mail&keep=1"], body: Data())
        }
        fixtureServer.registerRoute("/lc/search") { _ in .html("<!doctype html><title>Search</title>") }
        fixtureServer.registerRoute("/lc/self") { request in
            request.query.contains("utm_source=loop")
                ? .html("<!doctype html><title>Self</title>")
                : LocalHTTPFixtureServer.HTTPResponse(statusCode: 302, statusText: "Found",
                                                      headers: ["Location": "/lc/self?utm_source=loop"], body: Data())
        }
    }
}
