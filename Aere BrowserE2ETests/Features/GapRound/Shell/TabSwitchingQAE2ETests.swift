@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10 QA) The three tab-switching features attacked the way a user would: a rebound ⌃Tab key (⌘ chord,
/// repeats), a Space with thousands of tabs, Peek / Command Bar open, a second window; Duplicate Tab on a page that is
/// still loading and copies of copies; Handoff with hostile titles and addresses and a storm of navigations.
@MainActor
final class TabSwitchingQAE2ETests: AereE2ETestCase {
    private var handoff: HandoffController { HandoffController.shared }

    override func setUpWithError() throws {
        try super.setUpWithError()
        handoff.resetForTests()
        HandoffController.debounce = 0.02
    }

    override func tearDownWithError() throws {
        handoff.resetForTests()
        TabSwitcherController.showDelay = 0.2
        AereSettings.shared.shortcuts.resetAll()
        try super.tearDownWithError()
    }

    private func registerPages() {
        fixtureServer.registerRoute("/qa/page") { request in
            let n = URLComponents(string: "http://x/?\(request.query)")?.queryItems?.first { $0.name == "n" }?.value ?? "1"
            return .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>QA \(n)</title></head><body><a id=\"next\" href=\"/qa/page?n=\(n)x\">next</a></body></html>")
        }
        fixtureServer.registerRoute("/qa/slow") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("<!doctype html><title>Slow</title><p>slow</p>".utf8), delay: 1.5)
        }
    }

    private func url(_ n: Int) -> URL { fixtureURL("/qa/page?n=\(n)") }

    private func flags(_ flags: NSEvent.ModifierFlags, in window: NSWindow) {
        let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                     keyCode: 55)
        window.sendEvent(try! XCTUnwrap(event))
    }

    private func card(in window: NSWindow) -> TabSwitcherCard? {
        driver.findView(identifier: "aere.tabSwitcherCard", in: window) as? TabSwitcherCard
    }

    // MARK: ⌃Tab

    /// Rebound to a ⌘⌥ chord: repeating the chord cycles (not cancels), letting go of either modifier opens the
    /// highlight, and the old ⌃Tab session rules still hold afterwards (Dark card too).
    func testReboundChordCyclesAndEndsWhenItsModifiersGo() async throws {
        TabSwitcherController.showDelay = 0.02
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Dark"])
        registerPages()
        let browser = try browser
        var ids: [UUID] = []
        for n in 1...4 { ids.append(try await openTabAndWait(url(n)).id) }  // recent: 4 3 2 1
        let chord: NSEvent.ModifierFlags = [.command, .option]
        XCTAssertNil(AereSettings.shared.shortcuts.bind(KeyCombo("j", [.command, .option]), to: .recentTabs))

        flags(chord, in: window)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: chord, keyCode: 38, in: window))
        let shown = await waitUntil { self.card(in: window) != nil }
        XCTAssertTrue(shown)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: chord, keyCode: 38, in: window))
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: chord, keyCode: 38, in: window))
        XCTAssertTrue(browser.tabSwitcher.isActive, "The chord's own key moves the highlight, it does not cancel")
        XCTAssertEqual(card(in: window)?.accessibilityValue() as? String, "3")
        saveSnapshot(window: window, "tab-switcher-card-dark")
        flags([.command, .option, .shift], in: window)  // an extra modifier changes nothing
        XCTAssertTrue(browser.tabSwitcher.isActive, "Adding ⇧ does not end the session")
        flags(.option, in: window)  // ⌘ let go; ⌥ still down
        XCTAssertFalse(browser.tabSwitcher.isActive, "Letting go of ⌘ ends it")
        XCTAssertEqual(browser.selectedItemID, ids[0])
        flags([], in: window)
        XCTAssertEqual(browser.selectedItemID, ids[0])

        // A ⌃⌥ chord reaches `sendEvent` (not a key equivalent): pressing it again cycles, it must not cancel.
        let control: NSEvent.ModifierFlags = [.control, .option]
        XCTAssertNil(AereSettings.shared.shortcuts.bind(KeyCombo("k", [.control, .option]), to: .recentTabs))
        flags(control, in: window)
        driver.pressKey("k", keyCode: 40, modifiers: control, in: window)
        driver.pressKey("k", keyCode: 40, modifiers: control, in: window)
        XCTAssertTrue(browser.tabSwitcher.isActive, "Repeating the rebound key keeps the session")
        XCTAssertEqual(browser.tabSwitcher.index, 2)
        flags([], in: window)
        XCTAssertFalse(browser.tabSwitcher.isActive)
        XCTAssertEqual(browser.selectedItemID, ids[2])
    }

    /// A Space with thousands of tabs: the card stays at nine rows and ⌃Tab costs next to nothing.
    func testThousandsOfTabsStayNineRowsAndFast() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let workspace = try workspace
        let space = browser.currentSpace
        workspace.performBatch {
            for n in 0..<3000 { _ = workspace.openTab(url: URL(string: "https://aere.test/qa/\(n)"), in: space, load: false) }
        }
        let ids = workspace.todayItems(in: space).map(\.id)
        browser.recentTabs.noteSelected(ids[2999])
        let start = CFAbsoluteTimeGetCurrent()
        var list: [UUID] = []
        for _ in 0..<20 { list = browser.recentTabs.candidates(in: workspace, space: space, selected: browser.selectedItemID) }
        let each = (CFAbsoluteTimeGetCurrent() - start) / 20
        XCTAssertLessThanOrEqual(list.count, RecentTabsList.visibleLimit)
        XCTAssertLessThan(each, 0.05, "Candidates for 3,000 tabs took \(each * 1000) ms")
        print("TABSWITCH-QA-METRIC candidates(3000 tabs) = \(String(format: "%.2f", each * 1000)) ms")
        _ = window
    }

    /// Command Bar open: ⌃Tab closes it and switches; a Peek open: a session leaves the page card consistent;
    /// the other window's list is its own.
    func testCommandBarPeekAndSecondWindow() async throws {
        TabSwitcherController.showDelay = 0.02
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let a = try await openTabAndWait(url(1))
        let b = try await openTabAndWait(url(2))

        browser.showCommandBar(.newTab)
        XCTAssertNotNil(commandBarPanel())
        flags(.control, in: window)
        driver.pressKey("\t", keyCode: 48, modifiers: .control, in: window)
        flags([], in: window)
        XCTAssertNil(commandBarPanel(), "The Command Bar closed")
        XCTAssertEqual(browser.selectedItemID, a.id)
        XCTAssertFalse(browser.tabSwitcher.isActive)

        browser.showPeek(url(3), from: a.id)
        flags(.control, in: window)
        driver.pressKey("\t", keyCode: 48, modifiers: .control, in: window)
        flags([], in: window)
        XCTAssertFalse(browser.tabSwitcher.isActive)
        XCTAssertNil(card(in: window), "No stuck card")
        browser.dismissOverlay()
        XCTAssertNotNil(browser.selectedItemID)

        let second = try XCTUnwrap(AereAppController.shared.openBrowserWindow(urls: []))
        defer { second.window?.close() }
        let secondWindow = try XCTUnwrap(second.window)
        _ = b
        flags(.control, in: secondWindow)
        driver.pressKey("\t", keyCode: 48, modifiers: .control, in: secondWindow)
        flags([], in: secondWindow)
        XCTAssertFalse(second.tabSwitcher.isActive)
        XCTAssertFalse(browser.tabSwitcher.isActive)
    }

    // MARK: Duplicate Tab

    /// A tab still loading, a copy of a copy, ten rapid copies: the original keeps its page and history, every copy
    /// is a tab of the same Space right after its source, nothing crashes.
    func testDuplicateWhileLoadingCopyOfCopyAndRapidCopies() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let workspace = try workspace
        let tab = try await openTabAndWait(url(1))
        let clicked = try await clickElement("#next", in: webView(of: tab))
        XCTAssertTrue(clicked)
        _ = await waitForLoad(of: tab, title: "QA 1x")

        // Mid-navigation: start a slow load, duplicate while it is pending.
        let id = try item(tab.id).id
        tab.load(fixtureURL("/qa/slow"))
        let copyID = try XCTUnwrap(browser.duplicateTab(id: id))
        let copy = try XCTUnwrap(workspace.tab(for: try item(copyID)))
        let settled = await waitUntil(timeout: 8) { copy.state.title == "Slow" || copy.state.title == "QA 1x" }
        XCTAssertTrue(settled, "The copy settles on a real page (\(copy.state.title))")
        let originalDone = await waitForLoad(of: tab, title: "Slow")
        XCTAssertTrue(originalDone, "The original finishes its own navigation")
        XCTAssertTrue(tab.state.canGoBack)

        // Copy of a copy keeps counting history and order.
        let again = try XCTUnwrap(browser.duplicateTab(id: copyID))
        let today = workspace.todayItems(in: browser.currentSpace).map(\.id)
        let at = try XCTUnwrap(today.firstIndex(of: copyID))
        XCTAssertEqual(today[at + 1], again)

        for _ in 0..<10 { _ = browser.duplicateTab(id: again) }
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).filter { $0.kind == .tab }.count, 13)
        XCTAssertEqual(browser.recentTabs.order.first, browser.selectedItemID)
        XCTAssertNil(browser.duplicateTab(id: UUID()), "An unknown id does nothing")
    }

    // MARK: Handoff

    /// Hostile titles are cleaned; hostile addresses never leave; a storm of navigations publishes a handful of times.
    func testHostileTitlesAddressesAndANavigationStorm() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        HandoffPolicy.allowsLoopbackForTests = true
        browser.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))

        XCTAssertEqual(HandoffPolicy.cleanedTitle("a\nb\u{202E}c\t\u{0}d"), "a b c d")
        XCTAssertEqual(HandoffPolicy.cleanedTitle(String(repeating: "x", count: 500)).count, 120)
        XCTAssertEqual(HandoffPolicy.cleanedTitle("  \n "), "")

        let tab = try await openTabAndWait(url(1))
        _ = try await evaluateJavaScript("document.title = 'Line1\\nLine2\\u202Eevil ' + 'y'.repeat(400); 0", in: webView(of: tab))
        let cleaned = await waitUntil { (self.handoff.recorder?.current?.title.hasPrefix("Line1 Line2")) == true }
        XCTAssertTrue(cleaned)
        let title = try XCTUnwrap(handoff.recorder?.current?.title)
        XCTAssertLessThanOrEqual(title.count, 120)
        XCTAssertFalse(title.contains("\n") || title.contains("\u{202E}"))

        HandoffPolicy.allowsLoopbackForTests = false
        for raw in ["http://intranet/", "http://2130706433/", "http://0x7f.1/", "http://[::ffff:10.0.0.1]/", "http://printer.local./",
                    "https://192.168.1.5:8443/a", "http://169.254.169.254/latest", "http://[fe80::1]/", "ftp://example.com/",
                    "https:///nohost", "javascript:alert(1)", "http://xn--/"] {
            XCTAssertNil(HandoffPolicy.shareableURL(URL(string: raw)), raw)
        }
        let ok = try XCTUnwrap(HandoffPolicy.shareableURL(URL(string: "HTTPS://user:pw@Example.com/p?q=1#f")))
        XCTAssertNil(ok.user)
        XCTAssertNil(ok.password)
        XCTAssertEqual(ok.host()?.lowercased(), "example.com")

        // A storm: thirty navigations through the page's own history API.
        HandoffPolicy.allowsLoopbackForTests = true
        _ = await waitUntil { self.handoff.recorder?.current != nil }
        try await Task.sleep(for: .milliseconds(100))
        let before = handoff.publishCount
        _ = try await evaluateJavaScript("for (let i = 0; i < 30; i++) { history.pushState({}, '', '/qa/page?n=s' + i); document.title = 'S' + i } 0", in: webView(of: tab))
        try await Task.sleep(for: .milliseconds(400))
        let published = handoff.publishCount - before
        XCTAssertLessThanOrEqual(published, 4, "A synchronous storm publishes a handful of times, not thirty (\(published))")
        XCTAssertEqual(handoff.recorder?.current?.title, "S29")
        XCTAssertEqual(handoff.recorder?.current?.url.query, "n=s29")
    }
}
