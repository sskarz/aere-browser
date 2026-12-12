@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10) Handoff (outbound). User story: the page I'm looking at in Aere shows up on my iPhone's app
/// switcher; it follows me as I change tabs, follow links, move to another window; it disappears when I'm in a
/// private window, on an Easel or Note, on the start page, in another app, or when I switch it off in Settings; it
/// never carries a local, private or non-web address, and never a password in the address.
///
/// The system activity is replaced by `RecordingHandoffSink` (no `NSUserActivity` ever becomes current under tests);
/// "this window became key" is the window delegate call AppKit makes, because the test host's windows sit behind
/// other apps and are never really key.
@MainActor
final class HandoffE2ETests: AereE2ETestCase {
    private var handoff: HandoffController { HandoffController.shared }
    private var sink: RecordingHandoffSink { handoff.recorder! }

    override func setUpWithError() throws {
        try super.setUpWithError()
        handoff.resetForTests()
        HandoffController.debounce = 0.02
        HandoffPolicy.allowsLoopbackForTests = true
    }

    override func tearDownWithError() throws {
        handoff.resetForTests()
        try super.tearDownWithError()
    }

    private func registerPages() {
        fixtureServer.registerRoute("/ho/page") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Hand \(n)</title></head>
            <body><a id="next" href="/ho/page?n=\(n)0">next</a></body></html>
            """)
        }
    }

    private func page(_ n: Int) -> URL { fixtureURL("/ho/page?n=\(n)") }

    private func becomeKey(_ controller: BrowserWindowController) {
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    }

    private func resignKey(_ controller: BrowserWindowController) {
        controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    }

    private func waitForCurrent(_ url: URL?, title: String? = nil, timeout: TimeInterval = 5) async -> Bool {
        await waitUntil(timeout: timeout) {
            if let url {
                guard let current = self.sink.current, current.url == url else { return false }
                return title == nil || current.title == title
            }
            return self.sink.current == nil
        }
    }

    /// Tabs, links, titles, rapid switching, Peek, Easel, Note, no tab.
    func testFollowsTheShownPageAndClearsWhereNothingShouldBeShared() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        becomeKey(browser)
        let a = try await openTabAndWait(page(1))
        var published = await waitForCurrent(page(1), title: "Hand 1")
        XCTAssertTrue(published, "The shown page is published with its title")
        let b = try await openTabAndWait(page(2))
        published = await waitForCurrent(page(2), title: "Hand 2")
        XCTAssertTrue(published, "A new tab")

        // Switching tabs.
        browser.selectTab(id: a.id)
        published = await waitForCurrent(page(1))
        XCTAssertTrue(published, "A tab switch")

        // A real link click.
        let clicked = try await clickElement("#next", in: webView(of: a))
        XCTAssertTrue(clicked)
        published = await waitForCurrent(fixtureURL("/ho/page?n=10"), title: "Hand 10")
        XCTAssertTrue(published, "A committed navigation")

        // A title change on the same page republishes with the new title.
        _ = try await evaluateJavaScript("document.title = 'Renamed'; 0", in: webView(of: a))
        published = await waitForCurrent(fixtureURL("/ho/page?n=10"), title: "Renamed")
        XCTAssertTrue(published, "A title change")

        // A burst of switches publishes once, the last page.
        try await Task.sleep(for: .milliseconds(150))
        let before = handoff.publishCount
        for id in [b.id, a.id, b.id, a.id, b.id] { browser.selectTab(id: id) }
        published = await waitForCurrent(page(2))
        XCTAssertTrue(published)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(handoff.publishCount, before + 1, "Five quick switches, one publish")

        // A Peek's page, then back to the tab.
        browser.showPeek(page(3), from: b.id)
        published = await waitForCurrent(page(3))
        XCTAssertTrue(published, "While a Fold is open its page is the one shown")
        browser.dismissOverlay()
        published = await waitForCurrent(page(2))
        XCTAssertTrue(published, "The Fold closes: back to the tab")

        // An Easel, a Note: nothing is shared.
        let easel = try XCTUnwrap(browser.newEasel())
        var cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "A Sketchbook shows no page")
        browser.selectTab(id: b.id)
        published = await waitForCurrent(page(2))
        XCTAssertTrue(published)
        let note = try XCTUnwrap(browser.newNote())
        cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "A Note shows no page")
        browser.closeTab(id: note)
        browser.closeTab(id: easel)
        // No tab at all: the start page.
        for id in browser.workspace.todayItems(in: browser.currentSpace).map(\.id) { browser.closeTab(id: id) }
        XCTAssertNil(browser.selectedItemID)
        cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "The start page shows no page")
        XCTAssertNil(sink.current)
        XCTAssertEqual(sink.events.last, .clear)
    }

    /// Windows: the key one counts; an incognito one never does; closing or leaving the app clears; Settings off.
    func testKeyWindowIncognitoAppLeavingSettingsAndClose() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        becomeKey(browser)
        _ = try await openTabAndWait(page(1))
        var published = await waitForCurrent(page(1))
        XCTAssertTrue(published)

        // A second window: while it isn't key its pages are not published.
        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow())
        let secondTab = second.openTab(url: page(5))
        _ = await waitForLoad(of: secondTab, title: "Hand 5")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sink.current?.url, page(1), "A window that isn't key publishes nothing")
        resignKey(browser)
        becomeKey(second)
        published = await waitForCurrent(page(5))
        XCTAssertTrue(published, "The second window took over")

        // An incognito window: cleared, and its pages are never published.
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        resignKey(second)
        becomeKey(incognito)
        let privateTab = incognito.openTab(url: page(7))
        _ = await waitForLoad(of: privateTab, title: "Hand 7")
        var cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "A private window shares nothing")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(sink.publishedURLs.contains(page(7)), "…ever")
        resignKey(incognito)
        becomeKey(browser)
        published = await waitForCurrent(page(1))
        XCTAssertTrue(published, "Back in the normal window")

        // The app goes to the background (the key window resigns), and comes back.
        resignKey(browser)
        cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "No key window, nothing shared")
        becomeKey(browser)
        published = await waitForCurrent(page(1))
        XCTAssertTrue(published)

        // Settings ▸ Allow Handoff off, on again.
        AereSettings.shared.setHandoffEnabled(false)
        cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "Switched off")
        let off = handoff.publishCount
        _ = try await openTabAndWait(page(2))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(handoff.publishCount, off, "Nothing published while it is off")
        AereSettings.shared.setHandoffEnabled(true)
        published = await waitForCurrent(page(2))
        XCTAssertTrue(published, "Switched on again")

        // Closing the key window clears.
        resignKey(browser)
        becomeKey(second)
        published = await waitForCurrent(page(5))
        XCTAssertTrue(published)
        second.window?.close()
        cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "The key window closed")
    }

    /// What may leave the Mac: web pages only, no passwords in the address, nothing local or private.
    func testAddressPolicyAndLoopbackPagesAreNeverSharedOutsideTests() async throws {
        let allowed = [
            ("https://example.com/a?b=1#c", "https://example.com/a?b=1#c"),
            ("http://example.org/", "http://example.org/"),
            ("https://user:secret@example.com/path", "https://example.com/path"),
            ("https://8.8.8.8/", "https://8.8.8.8/"),
        ]
        HandoffPolicy.allowsLoopbackForTests = false
        for (input, expected) in allowed {
            XCTAssertEqual(HandoffPolicy.shareableURL(URL(string: input))?.absoluteString, expected, input)
        }
        let refused = [
            "file:///Users/me/secret.html", "data:text/html,hello", "about:blank", "blob:https://example.com/x",
            "ftp://example.com/", "javascript:alert(1)", "http://localhost:8080/", "http://127.0.0.1/", "http://[::1]/",
            "http://app.localhost/", "http://10.0.0.5/", "http://192.168.1.2/", "http://172.16.0.1/",
            "http://169.254.1.1/", "http://printer/", "http://nas.local/", "http://site.test/", "http://router.lan/",
        ]
        for input in refused { XCTAssertNil(HandoffPolicy.shareableURL(URL(string: input)), input) }
        XCTAssertNotNil(HandoffPolicy.shareableURL(URL(string: "https://example.com")))
        XCTAssertNil(HandoffPolicy.shareableURL(nil))

        // A real loopback tab with the test allowance off: nothing is published. With it on: it is.
        _ = relaunchSession(storageID: nil)
        registerPages()
        handoff.resetForTests()
        HandoffController.debounce = 0.02
        let browser = try browser
        becomeKey(browser)
        let tab = try await openTabAndWait(page(1))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(sink.current, "A local address is not shared")
        XCTAssertTrue(sink.publishedURLs.isEmpty)
        HandoffPolicy.allowsLoopbackForTests = true
        browser.selectTab(id: tab.id)
        _ = try await openTabAndWait(page(2))
        let published = await waitForCurrent(page(2))
        XCTAssertTrue(published, "The allowance is the only difference")
        // A data: page in the shown tab is not shared either.
        let dataTab = try browser.openTab(url: URL(string: "data:text/html,<title>d</title>hello")!)
        _ = await waitForLoad(of: dataTab)
        let cleared = await waitForCurrent(nil)
        XCTAssertTrue(cleared, "A data: page clears")
    }
}
