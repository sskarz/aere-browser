@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import SQLite3
import WebKit
import XCTest

/// Peek and Little Arc: shift-click peeks, expand / discard, external links, promotion into Spaces and other profiles, incognito.
@MainActor
final class PeekLittleArcE2ETests: AereE2ETestCase {
    /// Shift-click peeks on the Space's profile and Expand keeps the live page; Esc / backdrop / ⌘W / button discard and rapid peeks replace; a real shift-click event and Open Link in Peek.
    ///
    /// Merged from: PeekSmokeE2ETests.testShiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage, PeekSmokeE2ETests.testEscBackdropCommandWAndCloseButtonDiscardPeekAndRapidPeeksReplace, PeekSmokeE2ETests.testRealShiftClickEventAndOpenLinkInPeekMenuItem.
    func testPeekOpensExpandsAndDiscards() async throws {
        try await freshScenario("PeekSmoke.testShiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage", first: true) { try await self.peekSmoke_shiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage() }
        try await freshScenario("PeekSmoke.testEscBackdropCommandWAndCloseButtonDiscardPeekAndRapidPeeksReplace") { try await self.peekSmoke_escBackdropCommandWAndCloseButtonDiscardPeekAndRapidPeeksReplace() }
        try await freshScenario("PeekSmoke.testRealShiftClickEventAndOpenLinkInPeekMenuItem") { try await self.peekSmoke_realShiftClickEventAndOpenLinkInPeekMenuItem() }
    }

    /// An external link opens Little Arc without focus and promotes the live page; shortcut, Space picker, promote into another Space, close discards, no-window fallback.
    ///
    /// Merged from: LittleArcSmokeE2ETests.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage, LittleArcSmokeE2ETests.testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback.
    func testLittleArcOpensAndPromotes() async throws {
        try await freshScenario("LittleArcSmoke.testExternalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage", first: true) { try await self.littleArcSmoke_externalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage() }
        try await freshScenario("LittleArcSmoke.testShortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback") { try await self.littleArcSmoke_shortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback() }
    }

    /// ⌘W in a Paper Plane closes it and leaves the tabs of the browser window behind it alone.
    /// Guards lesson #2223.
    func testCommandWClosesThePaperPlaneInFrontAndNoTab() async throws {
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let selected = try await openTabAndWait(fixtureURL("/page-b"))
        let today = browser.workspace.todayItems(in: browser.currentSpace).map(\.id)

        func plane() async throws -> (LittleArcWindowController, NSWindow) {
            let controller = try XCTUnwrap(app.openLittleArc(url: fixtureURL("/form")))
            let loaded = await waitForLoad(of: controller.tab, title: "Fixture Form")
            XCTAssertTrue(loaded)
            return (controller, try panel(of: controller))
        }
        func assertClosed(_ plane: (LittleArcWindowController, NSWindow), _ how: String) {
            XCTAssertFalse(plane.1.isVisible, "\(how) closes the Paper Plane")
            XCTAssertFalse(plane.0.tab.isLoaded, how)
            XCTAssertTrue(app.littleArcControllers.isEmpty, how)
            XCTAssertEqual(browser.workspace.todayItems(in: browser.currentSpace).map(\.id), today, "\(how) closes no tab")
            XCTAssertEqual(browser.selectedTabID, selected.id, how)
        }

        // With the keyboard in the page, then in the address field.
        var open = try await plane()
        XCTAssertTrue(open.1.makeFirstResponder(try webView(of: open.0.tab)))
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: open.1)
        assertClosed(open, "⌘W")
        open = try await plane()
        XCTAssertTrue(open.1.makeFirstResponder(try textField("aere.littleArcAddressInput", in: open.1)))
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: open.1)
        assertClosed(open, "⌘W in the address field")
        // Close Window, and Close Tab picked from the File menu with the mouse.
        open = try await plane()
        driver.sendKeyEquivalent(characters: "W", modifierFlags: [.command, .shift], keyCode: 13, in: open.1)
        assertClosed(open, "⇧⌘W")
        open = try await plane()
        app.closeTabOrFrontWindow(keyWindow: open.1)
        assertClosed(open, "File ▸ Close Tab")

        // (Basics) ⌘R, ⌘[ and ⌘← are about its own page too, not the tab behind it.
        open = try await plane()
        XCTAssertTrue(open.1.makeFirstResponder(try webView(of: open.0.tab)))
        let forms = fixtureServer.requestCount(matchingPath: "/form"), pages = fixtureServer.requestCount(matchingPath: "/page-b")
        driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, keyCode: 15, in: open.1)
        let again = await waitUntil { self.fixtureServer.requestCount(matchingPath: "/form") > forms }
        XCTAssertTrue(again)
        open.0.tab.load(fixtureURL("/page-a"))
        let moved = await waitForLoad(of: open.0.tab, title: "Page A")
        XCTAssertTrue(moved)
        driver.sendKeyEquivalent(characters: "[", modifierFlags: .command, keyCode: 33, in: open.1)
        let back = await waitForLoad(of: open.0.tab, title: "Fixture Form")
        XCTAssertTrue(back)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-b"), pages, "The tab behind it isn't loaded again")
        XCTAssertEqual(browser.selectedTabID, selected.id)
        XCTAssertEqual(browser.selectedTab?.state.url?.path, "/page-b")
        open.1.performClose(nil)
    }

    /// (Basics 2) A file's address from another app saves the file and leaves no empty Paper Plane; one that is asked about where it
    /// goes keeps its window until the answer. A Fold goes too.
    func testAWindowOpenedOnlyForADownloadCloses() async throws {
        let browser = try browser, downloads = browser.engine.downloads
        let below = try await openTabAndWait(fixtureURL("/page-a"))
        func finished() -> Int { downloads.items.filter { $0.status == .finished }.count }

        let plane = try XCTUnwrap(app.openLittleArc(url: fixtureURL("/download/sample.txt")))
        let closed = await waitUntil(timeout: 15) { self.app.littleArcControllers.isEmpty }
        XCTAssertTrue(closed)
        XCTAssertFalse(plane.window?.isVisible ?? false)
        let saved = await waitUntil(timeout: 15) { finished() == 1 }
        XCTAssertTrue(saved, "The file still comes")

        // The save panel may hang on the window: it stays until the panel is answered.
        let presenter = downloads.savePanelPresenter, asks = AereSettings.shared.askWhereToSaveDownloads
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-plane-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            downloads.savePanelPresenter = presenter
            AereSettings.shared.setAskWhereToSaveDownloads(asks)
            try? FileManager.default.removeItem(at: folder)
        }
        AereSettings.shared.setAskWhereToSaveDownloads(true)
        var answer: (@MainActor (URL?) -> Void)?
        downloads.savePanelPresenter = { _, _, completion in answer = completion }
        for isKept in [true, false] {
            let asking = try XCTUnwrap(app.openLittleArc(url: fixtureURL("/download/sample.txt")))
            let asked = await waitUntil(timeout: 15) { answer != nil && (asking.tab as? WebKitTab)?.hadOnlyADownload == true }
            XCTAssertTrue(asked)
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(app.littleArcControllers.count, 1, "The panel's window stays")
            answer?(isKept ? folder.appendingPathComponent("kept.txt") : nil)
            answer = nil
            let left = await waitUntil(timeout: 15) { self.app.littleArcControllers.isEmpty }
            XCTAssertTrue(left, isKept ? "Saved" : "Cancelled")
        }
        let kept = await waitUntil(timeout: 15) { finished() == 2 }
        XCTAssertTrue(kept)
        AereSettings.shared.setAskWhereToSaveDownloads(false)

        browser.selectTab(id: below.id)
        XCTAssertTrue(browser.showPeek(fixtureURL("/download/sample.txt"), from: below.id))
        let gone = await waitUntil(timeout: 15) { browser.peek == nil && finished() == 3 }
        XCTAssertTrue(gone)
        XCTAssertEqual(browser.selectedTabID, below.id)

        // Without a browser window one opens: nothing else would say that a file came.
        browser.window?.performClose(nil)
        let none = await waitUntil { self.app.openBrowserControllers.isEmpty }
        XCTAssertTrue(none)
        XCTAssertNotNil(app.openLittleArc(url: fixtureURL("/download/sample.txt")))
        let shown = await waitUntil(timeout: 15) { self.app.littleArcControllers.isEmpty && !self.app.openBrowserControllers.isEmpty }
        XCTAssertTrue(shown)
    }

    /// Open in another profile's Space reloads with history and a banner; odd pages promote; Little Arc from incognito stays private.
    ///
    /// Merged from: LittleArcProfilesSmokeE2ETests.testOpenInAnotherProfilesSpaceReloadsThereWithHistoryAndABanner, AdversarialM15aE2ETests.testLittleArcPromotionsOfOddPagesIntoAnotherProfile, M15FollowUpsE2ETests.testLittleArcFromIncognitoIsPrivateAndOpensOnlyIntoItsIncognitoWindow.
    /// Guards lessons: #312 #361 #518.
    func testLittleArcAcrossProfilesOddPagesAndIncognito() async throws {
        try await freshScenario("LittleArcProfilesSmoke.testOpenInAnotherProfilesSpaceReloadsThereWithHistoryAndABanner", first: true) { try await self.littleArcProfilesSmoke_openInAnotherProfilesSpaceReloadsThereWithHistoryAndABanner() }
        try await freshScenario("AdversarialM15a.testLittleArcPromotionsOfOddPagesIntoAnotherProfile (#312, #361, #518)") { try await self.adversarialM15a_littleArcPromotionsOfOddPagesIntoAnotherProfile() }
        try await freshScenario("M15FollowUps.testLittleArcFromIncognitoIsPrivateAndOpensOnlyIntoItsIncognitoWindow") { try await self.m15FollowUps_littleArcFromIncognitoIsPrivateAndOpensOnlyIntoItsIncognitoWindow() }
    }

    // MARK: - From PeekSmokeE2ETests
    // M5 / F3.2 Peek: ⇧-click (or "Open Link in Peek") shows a link in an in-window card with its own web view on
    // the Space's profile; Esc / backdrop / ⌘W / close discard it, "Expand to Tab" keeps the live page.

    /// A real ⇧-click NSEvent on the element `selector` of the tab's page.
    func shiftClick(_ selector: String, in tab: BrowserTabHandle) async throws {
        let webView = try webView(of: tab)
        let center = try await evaluateJavaScript("""
            (() => { const r = document.querySelector('\(selector)').getBoundingClientRect();
                     return [r.left + r.width / 2, r.top + r.height / 2]; })()
            """, in: webView) as? [Double]
        let point = try XCTUnwrap(center, "No element \(selector)")
        driver.clickDirectly(webView, at: webView.convert(NSPoint(x: point[0], y: point[1]), to: nil), modifiers: .shift)
    }

    func openPeek(from tab: BrowserTabHandle, link: String = "#peek-same") async throws -> PeekSession {
        let browser = try browser
        try await shiftClick(link, in: tab)
        let opened = await waitUntil { browser.peek != nil }
        XCTAssertTrue(opened, "⇧-click should open Fold")
        let session = try XCTUnwrap(browser.peek)
        let loaded = await waitForLoad(of: session.tab, title: "Fold Target")
        XCTAssertTrue(loaded)
        return session
    }

    func peekSmoke_shiftClickPeeksOnTheSpaceProfileAndExpandKeepsTheLivePage() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        _ = try await openTabAndWait(fixtureURL("/cookie-set?name=peekc&val=shared"))
        let source = try await openTabAndWait(fixtureURL("/peek-source"))
        let sourceToken = try await loadToken(of: source)
        let todayBefore = workspace.todayItems(in: browser.currentSpace).count

        let session = try await openPeek(from: source)
        XCTAssertNotNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.peekBackdrop", in: window))
        let peekWebView = try webView(of: session.tab)
        XCTAssertTrue(peekWebView.isDescendant(of: try XCTUnwrap(driver.findView(identifier: "aere.peekOverlay", in: window))))
        XCTAssertNotIdentical(peekWebView, try webView(of: source), "Fold has its own web view")
        XCTAssertEqual(source.state.url?.path(), "/peek-source", "The page under Fold didn't navigate")
        let sourceTokenAfter = try await loadToken(of: source)
        XCTAssertEqual(sourceTokenAfter, sourceToken)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, todayBefore, "Fold adds no sidebar row")
        XCTAssertNil(workspace.items[session.tab.id])
        // Same profile: the cookie set by another tab of this Space is visible inside Peek.
        let cookie = try await text("#peek-cookie", in: session.tab)
        XCTAssertTrue(cookie?.contains("peekc=shared") == true, "Fold cookie: \(cookie ?? "nil")")
        XCTAssertEqual(session.tab.profile, try XCTUnwrap(browser.currentProfile).tabProfile)

        // Its own back/forward list.
        _ = try await evaluateJavaScript("document.getElementById('to-step2').click(); 0", in: peekWebView)
        let step2 = await waitForLoad(of: session.tab, title: "Fold Step 2")
        XCTAssertTrue(step2)
        XCTAssertTrue(try XCTUnwrap(driver.findView(identifier: "aere.peekBackButton", in: window) as? NSButton).isEnabled)
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekBackButton", in: window))
        let back = await waitForLoad(of: session.tab, title: "Fold Target")
        XCTAssertTrue(back)
        XCTAssertFalse(source.state.canGoBack, "Fold navigation never touches the source tab's history")

        // target=_blank inside Peek stays in Peek.
        _ = try await evaluateJavaScript("document.getElementById('blank-step2').click(); 0", in: peekWebView)
        let inPlace = await waitForLoad(of: session.tab, title: "Fold Step 2")
        XCTAssertTrue(inPlace, "target=_blank loads inside Fold")
        XCTAssertTrue(browser.peek === session)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, todayBefore)
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekBackButton", in: window))
        let backAgain = await waitForLoad(of: session.tab, title: "Fold Target")
        XCTAssertTrue(backAgain)
        try await setInputValue("#peek-input", "peek-typed", in: session.tab)
        let peekToken = try await loadToken(of: session.tab)
        let targetRequests = fixtureServer.requestCount(matchingPath: "/peek-target")
        saveSnapshot(window: window, "m5-peek")

        // Expand to Tab: same web view, same document, now a Today tab right after its source.
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekExpandButton", in: window))
        XCTAssertNil(browser.peek)
        XCTAssertNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertEqual(browser.selectedTabID, session.tab.id)
        let today = workspace.todayItems(in: browser.currentSpace).map(\.id)
        XCTAssertEqual(today.count, todayBefore + 1)
        XCTAssertEqual(today.firstIndex(of: session.tab.id), today.firstIndex(of: source.id).map { $0 + 1 })
        XCTAssertIdentical(try webView(of: try XCTUnwrap(browser.selectedTab)), peekWebView)
        XCTAssertTrue(peekWebView.superview === browser.rootView.container.primaryPane)
        let expandedToken = try await loadToken(of: session.tab)
        XCTAssertEqual(expandedToken, peekToken, "Expanding doesn't reload")
        let typed = try await inputValue("#peek-input", in: session.tab)
        XCTAssertEqual(typed, "peek-typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/peek-target"), targetRequests)
        // As a normal tab, target=_blank opens a tab again.
        XCTAssertFalse((session.tab as? WebKitTab)?.opensNewWindowsInPlace ?? true)
        XCTAssertFalse(NSApp.isActive)
    }

    func peekSmoke_escBackdropCommandWAndCloseButtonDiscardPeekAndRapidPeeksReplace() async throws {
        let window = relaunchSession(storageID: nil)
        let browser = try browser
        let workspace = try workspace
        let source = try await openTabAndWait(fixtureURL("/peek-source"))
        let todayBefore = workspace.todayItems(in: browser.currentSpace).count

        func assertDiscarded(_ session: PeekSession, _ how: String) {
            XCTAssertNil(browser.peek, "\(how) closes Fold")
            XCTAssertNil(driver.findView(identifier: "aere.peekOverlay", in: window), how)
            XCTAssertFalse(session.tab.isLoaded, "\(how) discards the Fold's web view")
            XCTAssertNil(workspace.items[session.tab.id])
            XCTAssertNotNil(workspace.items[source.id], "\(how) leaves the source tab open")
            XCTAssertEqual(browser.selectedTabID, source.id)
            XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, todayBefore)
        }

        var session = try await openPeek(from: source)
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        assertDiscarded(session, "Esc")

        session = try await openPeek(from: source)
        let backdrop = try XCTUnwrap(driver.findView(identifier: "aere.peekBackdrop", in: window))
        let card = try XCTUnwrap(driver.findView(identifier: "aere.peekOverlay", in: window))
        let outside = backdrop.convert(NSPoint(x: (card.frame.minX) / 2, y: backdrop.bounds.midY), to: nil)
        driver.click(at: outside, in: window)
        assertDiscarded(session, "A backdrop click")

        session = try await openPeek(from: source)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, in: window)
        assertDiscarded(session, "⌘W")

        session = try await openPeek(from: source)
        XCTAssertTrue(driver.pressElement(identifier: "aere.peekCloseButton", in: window))
        assertDiscarded(session, "The close button")

        // Rapid Peeks: each replaces the last; only one card, earlier tabs released.
        browser.showPeek(fixtureURL("/peek-step2"))
        let first = try XCTUnwrap(browser.peek)
        browser.showPeek(fixtureURL("/page-a"))
        let second = try XCTUnwrap(browser.peek)
        browser.showPeek(fixtureURL("/peek-target"))
        let third = try XCTUnwrap(browser.peek)
        XCTAssertFalse(first.tab.isLoaded)
        XCTAssertFalse(second.tab.isLoaded)
        XCTAssertTrue(third.tab.isLoaded)
        let overlays = driver.findViews(identifier: "aere.peekOverlay", in: window)
        XCTAssertEqual(overlays.count, 1, "One Fold at a time")
        let loaded = await waitForLoad(of: third.tab, title: "Fold Target")
        XCTAssertTrue(loaded)
        driver.sendKeyEquivalent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, in: window)
        assertDiscarded(third, "Esc after rapid Peeks")
        XCTAssertFalse(NSApp.isActive)
    }

    func peekSmoke_realShiftClickEventAndOpenLinkInPeekMenuItem() async throws {
        _ = relaunchSession(storageID: nil)
        let browser = try browser
        let source = try await openTabAndWait(fixtureURL("/peek-source"))
        let sourceWebView = try webView(of: source)

        // A page can't fake it: a script-dispatched click with shiftKey reaches WebKit without modifiers
        // (WebKit only trusts modifier keys of real events), so it navigates normally instead of peeking.
        _ = try await evaluateJavaScript("""
            setTimeout(() => document.getElementById('peek-same').dispatchEvent(
              new MouseEvent('click', {bubbles: true, cancelable: true, view: window, shiftKey: true})), 0); 0
            """, in: sourceWebView)
        let navigated = await waitForLoad(of: source, title: "Fold Target")
        XCTAssertTrue(navigated)
        XCTAssertNil(browser.peek, "Synthetic ⇧-clicks don't open Fold")
        source.goBack()
        let returned = await waitForLoad(of: source, title: "Fold Source")
        XCTAssertTrue(returned)

        // A real ⇧-click NSEvent on the target=_blank link reaches WebKit as a link activation with ⇧.
        try await shiftClick("#peek-link", in: source)
        let opened = await waitUntil { browser.peek != nil }
        XCTAssertTrue(opened, "A real ⇧-click opens Fold")
        if let session = browser.peek {
            let loaded = await waitForLoad(of: session.tab, title: "Fold Target")
            XCTAssertTrue(loaded)
            XCTAssertEqual(source.state.url?.path(), "/peek-source")
        }
        browser.dismissOverlay()
        XCTAssertNil(browser.peek)

        // Context menu: the page script reports the link under the right-click, and the menu WebKit builds
        // gets "Open Link in Peek" right after "Open Link in New Window".
        let webKitTab = try XCTUnwrap(source as? WebKitTab)
        _ = try await evaluateJavaScript("""
            document.getElementById('peek-link').dispatchEvent(
              new MouseEvent('contextmenu', {bubbles: true, cancelable: true, view: window})); 0
            """, in: sourceWebView)
        let reported = await waitUntil { webKitTab.contextLinkURL?.path() == "/peek-target" }
        XCTAssertTrue(reported)
        let menu = NSMenu()
        let newWindow = NSMenuItem(title: "Open Link in New Window", action: nil, keyEquivalent: "")
        newWindow.identifier = NSUserInterfaceItemIdentifier(AereWebView.openLinkInNewWindowIdentifier)
        menu.addItem(NSMenuItem(title: "Open Link", action: nil, keyEquivalent: ""))
        menu.addItem(newWindow)
        menu.addItem(NSMenuItem(title: "Copy Link", action: nil, keyEquivalent: ""))
        webKitTab.decorateContextMenu(menu)
        XCTAssertEqual(menu.items[2].identifier?.rawValue, "aere.menu.openLinkInPeek")
        menu.performActionForItem(at: 2)
        let peeked = await waitUntil { browser.peek != nil }
        XCTAssertTrue(peeked)
        let session = try XCTUnwrap(browser.peek)
        XCTAssertEqual(session.tab.state.url?.path(), "/peek-target")
        // Not over a link: no Peek item.
        _ = try await evaluateJavaScript("""
            document.querySelector('h1').dispatchEvent(new MouseEvent('contextmenu', {bubbles: true})); 0
            """, in: sourceWebView)
        let cleared = await waitUntil { webKitTab.contextLinkURL == nil }
        XCTAssertTrue(cleared)
        let plain = NSMenu()
        webKitTab.decorateContextMenu(plain)
        XCTAssertNil(plain.item(withIdentifier: "aere.menu.openLinkInPeek"))
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From LittleArcSmokeE2ETests
    // M5 / F3.3 Little Arc: links from other apps (and ⌥⌘N) open in a compact window with its own tab; "Open in
    // Space" moves the live web view into a Space's Today list, closing the window discards it.

    func panel(of controller: LittleArcWindowController) throws -> NSWindow {
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(window.identifier?.rawValue, "aere.littleArcPanel")
        return window
    }

    func littleArcSmoke_externalLinkOpensLittleArcWithoutFocusAndPromotesTheLivePage() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let todayBefore = workspace.todayItems(in: browser.currentSpace).count

        driver.openExternalURL(fixtureURL("/split/pane-a"))
        XCTAssertEqual(app.littleArcControllers.count, 1, "A web link from another app opens Paper Plane")
        let littleArc = try XCTUnwrap(app.littleArcControllers.first)
        let panel = try panel(of: littleArc)
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertFalse(NSApp.isActive, "Paper Plane never steals focus under tests")
        XCTAssertTrue(driver.window(identifier: "aere.littleArcPanel") === panel)
        let loaded = await waitForLoad(of: littleArc.tab, title: "Pane A")
        XCTAssertTrue(loaded)
        XCTAssertTrue(try webView(of: littleArc.tab).isDescendant(of: try XCTUnwrap(panel.contentView)))
        XCTAssertNil(workspace.items[littleArc.tab.id], "No sidebar item while in Paper Plane")
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, todayBefore)
        XCTAssertEqual(littleArc.tab.profile, try XCTUnwrap(browser.currentProfile).tabProfile)
        let address = try textField("aere.littleArcAddressInput", in: panel)
        XCTAssertEqual(address.stringValue, fixtureURL("/split/pane-a").absoluteString)
        for id in ["aere.littleArcPromoteButton", "aere.littleArcSpacePicker", "aere.littleArcCopyURLButton",
                   "aere.littleArcCloseButton"] {
            XCTAssertNotNil(driver.findView(identifier: id, in: panel), id)
        }
        XCTAssertEqual((driver.findView(identifier: "aere.littleArcPromoteButton", in: panel) as? NSButton)?.title,
                       "Open in Home")

        // Its own address field and back/forward.
        driver.typeText(fixtureURL("/page-a").absoluteString, into: address)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: address))
        let pageA = await waitUntil { littleArc.tab.state.url?.path() == "/page-a" && !littleArc.tab.state.isLoading }
        XCTAssertTrue(pageA)
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcBackButton", in: panel))
        let back = await waitForLoad(of: littleArc.tab, title: "Pane A")
        XCTAssertTrue(back)
        try await setInputValue("#pane-input", "little-typed", in: littleArc.tab)
        let token = try await loadToken(of: littleArc.tab)

        // Copy URL goes to the (test) pasteboard, never the user's clipboard.
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcCopyURLButton", in: panel))
        XCTAssertEqual(littleArc.pasteboard.string(forType: .string), fixtureURL("/split/pane-a").absoluteString)
        XCTAssertNotEqual(littleArc.pasteboard.name, NSPasteboard.general.name)
        saveSnapshot(window: panel, "m5-little-arc")

        // Open in Space: same web view, same document, now the selected Today tab of the browser window.
        let liveWebView = try webView(of: littleArc.tab)
        let requests = fixtureServer.requestCount(matchingPath: "/split/pane-a")
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcPromoteButton", in: panel))
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(browser.selectedTabID, littleArc.tab.id)
        XCTAssertEqual(workspace.items[littleArc.tab.id]?.section, .today)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, todayBefore + 1)
        XCTAssertIdentical(try webView(of: try XCTUnwrap(browser.selectedTab)), liveWebView)
        XCTAssertTrue(liveWebView.superview === browser.rootView.container.primaryPane)
        let promotedToken = try await loadToken(of: littleArc.tab)
        XCTAssertEqual(promotedToken, token, "Promotion doesn't reload")
        let typed = try await inputValue("#pane-input", in: littleArc.tab)
        XCTAssertEqual(typed, "little-typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), requests)
        XCTAssertTrue(littleArc.tab.host === workspace)
        XCTAssertFalse(NSApp.isActive)
    }

    func littleArcSmoke_shortcutSpacePickerPromoteIntoAnotherSpaceCloseDiscardsAndNoWindowFallback() async throws {
        let window = relaunchSession(storageID: nil)
        var browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let work = try workspace.createSpace(name: "Work", theme: .blue)
        XCTAssertEqual(browser.currentSpaceID, home.id)

        // ⌥⌘N: an empty Little Arc on the current Space.
        driver.sendKeyEquivalent(characters: "n", modifierFlags: [.command, .option], keyCode: 45, in: window)
        let littleArc = try XCTUnwrap(app.littleArcControllers.last)
        let panel = try panel(of: littleArc)
        XCTAssertNil(littleArc.tab.state.url)
        XCTAssertEqual(littleArc.targetSpaceID, home.id)
        XCTAssertFalse(NSApp.isActive)
        let address = try textField("aere.littleArcAddressInput", in: panel)
        driver.typeText(fixtureURL("/form").absoluteString, into: address)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: address))
        let loaded = await waitForLoad(of: littleArc.tab, title: "Fixture Form")
        XCTAssertTrue(loaded)
        try await setInputValue("#name-input", "arc-typed", in: littleArc.tab)

        // Pick "Work" (same profile) and open there: the window switches to Work and shows the live page.
        let menu = littleArc.spaceMenu()
        XCTAssertNotNil(menu.item(withIdentifier: "aere.littleArcSpaceOption.Home"))
        let option = try XCTUnwrap(menu.item(withIdentifier: "aere.littleArcSpaceOption.Work"))
        menu.performActionForItem(at: menu.index(of: option))
        XCTAssertEqual(littleArc.targetSpaceID, work.id)
        XCTAssertEqual((driver.findView(identifier: "aere.littleArcPromoteButton", in: panel) as? NSButton)?.title,
                       "Open in Work")
        let live = try webView(of: littleArc.tab)
        XCTAssertNotNil(littleArc.promote())
        XCTAssertEqual(browser.currentSpaceID, work.id)
        XCTAssertEqual(browser.selectedTabID, littleArc.tab.id)
        XCTAssertEqual(workspace.items[littleArc.tab.id]?.spaceID, work.id)
        XCTAssertIdentical(try webView(of: littleArc.tab), live)
        let typed = try await inputValue("#name-input", in: littleArc.tab)
        XCTAssertEqual(typed, "arc-typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/form"), 1)

        // Closing a Little Arc discards its tab.
        driver.openExternalURL(fixtureURL("/page-a"))
        let discarded = try XCTUnwrap(app.littleArcControllers.last)
        let discardedLoaded = await waitUntil { discarded.tab.state.url != nil && !discarded.tab.state.isLoading }
        XCTAssertTrue(discardedLoaded)
        let itemCount = workspace.items.count
        XCTAssertTrue(driver.pressElement(identifier: "aere.littleArcCloseButton", in: try self.panel(of: discarded)))
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        XCTAssertFalse(discarded.tab.isLoaded, "Closing Paper Plane discards the page")
        XCTAssertEqual(workspace.items.count, itemCount)

        // With no browser window open, promotion opens one (behind other apps under tests).
        browser.window?.close()
        XCTAssertTrue(app.browserControllers.isEmpty)
        driver.openExternalURL(fixtureURL("/peek-target"))
        let lonely = try XCTUnwrap(app.littleArcControllers.last)
        XCTAssertEqual(lonely.targetSpaceID, workspace.defaultSpace.id)
        let lonelyLoaded = await waitForLoad(of: lonely.tab, title: "Fold Target")
        XCTAssertTrue(lonelyLoaded)
        let created = try XCTUnwrap(lonely.promote())
        XCTAssertEqual(app.browserControllers.count, 1)
        browser = created
        XCTAssertEqual(browser.selectedTabID, lonely.tab.id)
        XCTAssertTrue(try webView(of: lonely.tab).window === browser.window)
        XCTAssertFalse(NSApp.isActive, "The new window doesn't take focus under tests")
    }

    // MARK: - From LittleArcProfilesSmokeE2ETests
    // M15a / Little Arc "Open in Space" into a Space of another profile. WebKit can't move a live page between
    // website data stores, so the page is loaded again in the target profile: same address, its back/forward list,
    // none of the old profile's cookies, and a banner (`aere.profileReloadNotice`) that says so until it is dismissed
    // or the tab goes to another page.

    func cookies(of tab: BrowserTabHandle) async throws -> String {
        try await evaluateJavaScript("document.cookie", in: webView(of: tab)) as? String ?? ""
    }

    func littleArcProfilesSmoke_openInAnotherProfilesSpaceReloadsThereWithHistoryAndABanner() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let home = browser.currentSpace
        let homeProfile = try XCTUnwrap(workspace.profile(home.profileID))
        let second = try workspace.createProfile(name: "Second")
        let elsewhere = try workspace.createSpace(name: "Elsewhere", theme: .blue, profileID: second.id)

        // A Little Arc on Home's profile with two pages of history, a cookie and typed text.
        driver.openExternalURL(fixtureURL("/page-a"))
        let littleArc = try XCTUnwrap(app.littleArcControllers.last)
        let firstLoaded = await waitForLoad(of: littleArc.tab, title: "Page A")
        XCTAssertTrue(firstLoaded)
        littleArc.tab.load(fixtureURL("/form"))
        let formLoaded = await waitForLoad(of: littleArc.tab, title: "Fixture Form")
        XCTAssertTrue(formLoaded)
        _ = try await evaluateJavaScript("document.cookie = 'arc=1; path=/'; 0", in: webView(of: littleArc.tab))
        try await setInputValue("#name-input", "arc-typed", in: littleArc.tab)
        let arcCookies = try await cookies(of: littleArc.tab)
        XCTAssertTrue(arcCookies.contains("arc=1"))
        let formRequests = fixtureServer.requestCount(matchingPath: "/form")

        littleArc.selectSpace(elsewhere.id)
        let oldTab = littleArc.tab
        XCTAssertNotNil(littleArc.promote())
        XCTAssertTrue(littleArc.reloadedInOtherProfile)
        XCTAssertTrue(app.littleArcControllers.isEmpty)
        XCTAssertFalse(oldTab.isLoaded, "The old profile's page is closed")
        XCTAssertNil(workspace.items[oldTab.id])

        // A new tab of Elsewhere (profile Second), selected in the window, loading the same address again.
        XCTAssertEqual(browser.currentSpaceID, elsewhere.id)
        let itemID = try XCTUnwrap(browser.selectedTabID)
        let item = try XCTUnwrap(workspace.items[itemID])
        XCTAssertEqual(item.spaceID, elsewhere.id)
        XCTAssertEqual(item.profileID, second.id)
        let tab = try XCTUnwrap(workspace.tab(for: item))
        XCTAssertEqual(tab.profile, second.tabProfile)
        let reloaded = await waitForLoad(of: tab, title: "Fixture Form")
        XCTAssertTrue(reloaded)
        XCTAssertEqual(tab.state.url?.path(), "/form")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/form"), formRequests + 1, "Loaded again, once")
        XCTAssertTrue(tab.state.canGoBack, "The back/forward list came along")
        let secondCookies = try await cookies(of: tab)
        XCTAssertFalse(secondCookies.contains("arc=1"), "The other profile's cookies stay behind")
        let typed = try await inputValue("#name-input", in: tab)
        print("M15A-METRIC little arc cross-profile form value after reload: '\(typed ?? "nil")'")
        XCTAssertNotEqual(typed, "arc-typed", "Typed text doesn't survive a reload in another profile")

        // The banner says what happened.
        let banner = try XCTUnwrap(driver.findView(identifier: "aere.profileReloadNotice", in: window))
        XCTAssertEqual(banner.accessibilityValue() as? String, "Second")
        let message = try XCTUnwrap(driver.findView(identifier: "aere.profileReloadMessage", in: window) as? NSTextField)
        XCTAssertTrue(message.stringValue.contains("loaded again in Second"), message.stringValue)
        XCTAssertTrue(message.stringValue.contains("stayed in \(homeProfile.name)"), message.stringValue)
        XCTAssertEqual(tab.state.profileMoveNotice?.toProfile, "Second")
        await saveComposedSnapshot(window: window, "m15a-little-arc-other-profile")

        // Going back is the same tab's history: the banner goes with the page it described.
        tab.goBack()
        let back = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(back)
        XCTAssertNil(tab.state.profileMoveNotice)
        let gone = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.profileReloadNotice", in: window) == nil }
        XCTAssertTrue(gone)

        // A second promotion: "OK" dismisses the banner.
        driver.openExternalURL(fixtureURL("/page-b"))
        let another = try XCTUnwrap(app.littleArcControllers.last)
        XCTAssertEqual(another.tab.profile.id, browser.currentSpace.profileID,
                       "Paper Plane opens on the window's current Space")
        another.selectSpace(home.id)
        _ = await waitForLoad(of: another.tab, title: "Page B")
        XCTAssertNotNil(another.promote())
        XCTAssertTrue(another.reloadedInOtherProfile)
        XCTAssertEqual(browser.currentSpaceID, home.id)
        let homeTab = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(homeTab.profile, homeProfile.tabProfile)
        _ = await waitForLoad(of: homeTab, title: "Page B")
        XCTAssertNotNil(driver.findView(identifier: "aere.profileReloadNotice", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.profileReloadNoticeDismiss", in: window))
        XCTAssertNil(homeTab.state.profileMoveNotice)
        let dismissed = await waitUntil(timeout: 2) { self.driver.findView(identifier: "aere.profileReloadNotice", in: window) == nil }
        XCTAssertTrue(dismissed)

        // The same profile keeps the live page: no banner.
        driver.openExternalURL(fixtureURL("/page-c"))
        let same = try XCTUnwrap(app.littleArcControllers.last)
        _ = await waitForLoad(of: same.tab)
        XCTAssertNotNil(same.promote())
        XCTAssertFalse(same.reloadedInOtherProfile)
        XCTAssertNil(same.tab.state.profileMoveNotice)
        XCTAssertNil(driver.findView(identifier: "aere.profileReloadNotice", in: window))
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From AdversarialM15aE2ETests
    // (M15a QA) Trying to break Split View layouts, drops into the page card, drags between windows, the Space colour
    // picker's hex field / eyedropper / crossfade, and Little Arc's "Open in Space" for another profile.
    //
    // Layouts: rapid switching while panes load, show a JS dialog, crash, or sit under a Peek; grids of 2, 3 and 4
    // panes taken apart pane by pane; dividers dragged far past the edges in tiny windows; fractions that are NaN,
    // infinite, zero, negative or overflow when summed; hostile `split_groups` rows (unknown layouts, junk and huge
    // fraction text, duplicate panes); a v13 store with splits migrating to v14; a v14 store opened twice.
    // Page-card drops: folders, Easels, the shown tab itself, tabs closed mid-drag, exact card corners and NaN
    // points, cancelled drags, compact mode, the sidebar on the right, incognito. Between windows: a page with a JS
    // dialog, playing video (auto picture in picture on), a split pane, the last tab of a window, folders, a 4,000
    // character right-to-left title, incognito both ways (the drag payload of a private tab), another profile (the
    // reload banner, owner's default). Colour: hostile hex text, NaN / black / white / Display P3 eyedropper answers
    // and the 7 : 1 guard, fades interrupted by a Space switch or a closed window, no timer left. Little Arc: POST
    // results, about:blank, data:, blob:, a crashed page, a page mid-download, Little Arc from an incognito window.
    //
    // Fixture server only; real mouse events through `window.sendEvent`; drags tracked in-process (#77).

    /// POST results, about:blank, data:, blob:, a crashed page and a page mid-download promoted into another
    /// profile's Space; the banner and its page; Little Arc opened from an incognito window.
    func adversarialM15a_littleArcPromotionsOfOddPagesIntoAnotherProfile() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        registerM15aRoutes()
        let browser = try browser
        let workspace = try workspace
        let second = try workspace.createProfile(name: "Second")
        let elsewhere = try workspace.createSpace(name: "Elsewhere", theme: .blue, profileID: second.id)

        let home = browser.currentSpace
        func littleArc(_ url: URL, title: String?) async throws -> LittleArcWindowController {
            // Little Arc opens on the window's Space: back on Home's profile for each one.
            browser.switchToSpace(home.id)
            driver.openExternalURL(url)
            let controller = try XCTUnwrap(app.littleArcControllers.last)
            let loaded = await waitForLoad(of: controller.tab, title: title)
            XCTAssertTrue(loaded, "\(url) loaded in Paper Plane")
            return controller
        }
        func promote(_ controller: LittleArcWindowController) throws -> BrowserTabHandle {
            controller.selectSpace(elsewhere.id)
            XCTAssertNotNil(controller.promote())
            XCTAssertTrue(controller.reloadedInOtherProfile)
            let tab = try XCTUnwrap(browser.selectedTab)
            XCTAssertEqual(tab.profile.id, second.id)
            XCTAssertNotNil(tab.state.profileMoveNotice)
            return tab
        }

        // A POST result: the other profile must not send the form again on its own.
        let form = try await littleArc(fixtureURL("/m15a/post-form"), title: "Order Form")
        _ = try await evaluateJavaScript("document.getElementById('order').submit(); 0", in: webView(of: form.tab))
        let posted = await waitForLoad(of: form.tab, title: "Posted")
        XCTAssertTrue(posted)
        let postsBefore = fixtureServer.recordedRequests.filter { $0.path == "/m15a/posted" && $0.method == "POST" }.count
        XCTAssertEqual(postsBefore, 1)
        let postTab = try promote(form)
        // Positive wait for the fallback GET (the app refuses the restored POST first), then a short margin for a
        // stray POST (was a fixed 1.5 s).
        _ = await waitUntil(timeout: 5) {
            self.fixtureServer.recordedRequests.contains { $0.path == "/m15a/posted" && $0.method == "GET" }
        }
        try await Task.sleep(for: .milliseconds(300))
        let posts = fixtureServer.recordedRequests.filter { $0.path == "/m15a/posted" && $0.method == "POST" }.count
        let gets = fixtureServer.recordedRequests.filter { $0.path == "/m15a/posted" && $0.method == "GET" }.count
        print("M15A-QA-METRIC post result promoted across profiles: POSTs \(posts), GETs \(gets), url \(postTab.state.url?.absoluteString ?? "nil"), title '\(postTab.state.title)'")
        XCTAssertEqual(posts, 1, "The order isn't submitted again in the other profile")
        XCTAssertEqual((postTab as? WebKitTab)?.refusedRestoredFormResubmissions, 1)
        XCTAssertEqual(gets, 1, "The address is loaded with a GET instead")

        // about:blank, then a data: page.
        let blank = try await littleArc(fixtureURL("/page-a"), title: "Page A")
        blank.tab.load(try XCTUnwrap(URL(string: "about:blank")))
        _ = await waitUntil(timeout: 5) { blank.tab.state.url?.absoluteString == "about:blank" && !blank.tab.state.isLoading }
        let blankTab = try promote(blank)
        _ = await waitUntil(timeout: 5) { !blankTab.state.isLoading }
        XCTAssertFalse(blankTab.state.isCrashed)
        let data = try await littleArc(fixtureURL("/page-b"), title: "Page B")
        data.tab.load(try XCTUnwrap(URL(string: "data:text/html,%3Ctitle%3EData%20Page%3C%2Ftitle%3Edata")))
        let dataLoaded = await waitForLoad(of: data.tab, title: "Data Page")
        print("M15A-QA-METRIC little arc data: url loaded: \(dataLoaded)")
        let dataTab = try promote(data)
        _ = await waitUntil(timeout: 5) { !dataTab.state.isLoading }
        XCTAssertFalse(dataTab.state.isCrashed)

        // A blob: page (its blob lives only in the old page's process).
        let blob = try await littleArc(fixtureURL("/page-c"), title: "Page C")
        _ = try await evaluateJavaScript("""
            location.href = URL.createObjectURL(new Blob(['<title>Blob Page</title><p>blob</p>'], {type: 'text/html'})); 0
            """, in: webView(of: blob.tab))
        let blobLoaded = await waitForLoad(of: blob.tab, title: "Blob Page", timeout: 5)
        print("M15A-QA-METRIC little arc blob: url loaded: \(blobLoaded) \(blob.tab.state.url?.scheme ?? "nil")")
        let blobTab = try promote(blob)
        _ = await waitUntil(timeout: 5) { !blobTab.state.isLoading }
        XCTAssertFalse(blobTab.state.isCrashed)
        print("M15A-QA-METRIC blob promoted: url \(blobTab.state.url?.scheme ?? "nil") failure \(String(describing: blobTab.state.navigationFailure))")

        // A crashed page: loaded fresh in the other profile, not crashed there.
        let crashed = try await littleArc(fixtureURL("/form"), title: "Fixture Form")
        try await crash(crashed.tab)
        let crashedTab = try promote(crashed)
        let fresh = await waitForLoad(of: crashedTab, title: "Fixture Form")
        XCTAssertTrue(fresh)
        XCTAssertFalse(crashedTab.state.isCrashed)
        XCTAssertEqual(crashedTab.state.profileMoveNotice?.toProfile, "Second")

        // A page that started a download: the download carries on (or ends cleanly) after the promotion.
        let downloads = browser.engine.downloads
        // The built-in route trickles the body over 12 s; the same body over 3 s keeps the download in flight while
        // the page is promoted and still ends on its own.
        fixtureServer.registerRoute("/download/slow-large.bin") { _ in
            LocalHTTPFixtureServer.HTTPResponse(contentType: "application/octet-stream",
                         headers: ["Content-Disposition": "attachment; filename=\"slow-large.bin\""],
                         body: LocalHTTPFixtureServer.slowDownloadBody, trickle: 3, chunks: 30)
        }
        let downloader = try await littleArc(fixtureURL("/page-a?title=Downloader"), title: "Downloader")
        downloader.tab.load(fixtureURL("/download/slow-large.bin"))
        let started = await waitUntil(timeout: 5) { downloads.items.contains { $0.filename == "slow-large.bin" } }
        XCTAssertTrue(started)
        let inFlight = try XCTUnwrap(downloads.items.last { $0.filename == "slow-large.bin" })
        XCTAssertEqual(inFlight.status, .inProgress, "The 3 s trickle is still in flight when the page is promoted (#518)")
        let downloadTab = try promote(downloader)
        let item = try XCTUnwrap(downloads.items.last { $0.filename == "slow-large.bin" })
        let settled = await waitUntil(timeout: 20) { item.status != .inProgress }
        print("M15A-QA-METRIC download across a Paper Plane promotion: \(item.status)")
        XCTAssertTrue(settled)
        XCTAssertNotEqual(downloadTab.state.url?.lastPathComponent, "slow-large.bin", "The download isn't loaded as a page")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/download/slow-large.bin"), 1, "Not downloaded twice")

        // (M15 follow-up, #361) Little Arc from an incognito window is private, and its promotion lands only in that
        // incognito window (no reload, no profile banner). M15b QA had recorded the old, non-private behaviour here.
        let incognito = app.openIncognitoWindow()
        let windowI = try XCTUnwrap(incognito.window)
        XCTAssertTrue(incognito.perform(.newLittleArc))
        let fromIncognito = try XCTUnwrap(app.littleArcControllers.last)
        XCTAssertTrue(fromIncognito.tab.profile.isIncognito, "Paper Plane from incognito is private")
        fromIncognito.tab.load(fixtureURL("/page-a?title=Private"))
        _ = await waitForLoad(of: fromIncognito.tab, title: "Private")
        XCTAssertTrue(fromIncognito.promote() === incognito)
        XCTAssertNotNil(incognito.workspace.items[fromIncognito.tab.id])
        XCTAssertNil(driver.findView(identifier: "aere.profileReloadNotice", in: windowI))
        _ = window
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From M15FollowUpsE2ETests
    // M15 follow-ups (lessons #360–#369): a private Little Arc from an incognito window (#361), damaged Easel documents kept
    // (#362), Air Traffic Control leaves `rel="opener"` links alone (#363), and "Resend the form?" before a form is sent
    // again (#364).

    func m15FollowUps_littleArcFromIncognitoIsPrivateAndOpensOnlyIntoItsIncognitoWindow() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let store = try XCTUnwrap(app.store)
        let normalSpace = browser.currentSpace
        let normalItems = Set(workspace.items.keys)

        // The incognito window has a cookie of its own.
        let incognito = app.openIncognitoWindow()
        let incognitoWindow = try XCTUnwrap(incognito.window)
        let privateTab = incognito.openTab(url: fixtureURL("/page-a"))
        let privateLoaded = await waitForLoad(of: privateTab, title: "Page A")
        XCTAssertTrue(privateLoaded)
        _ = try await driver.evaluateJavaScript("document.cookie = 'm15lane=private; path=/'; 0", in: webView(of: privateTab))
        let incognitoProfile = try XCTUnwrap(incognito.workspace.profiles.first)

        // ⌥⌘N in the incognito window: a private Little Arc on that window's store and private extension controller.
        driver.sendKeyEquivalent(characters: "n", modifierFlags: [.command, .option], keyCode: 45, in: incognitoWindow)
        let littleArc = try XCTUnwrap(app.littleArcControllers.last)
        XCTAssertTrue(littleArc.isPrivate)
        XCTAssertTrue(littleArc.workspace === incognito.workspace)
        XCTAssertTrue(littleArc.tab.profile.isIncognito)
        XCTAssertEqual(littleArc.tab.profile, incognitoProfile.tabProfile)
        XCTAssertEqual(littleArc.window?.accessibilityValue() as? String, "private")
        littleArc.tab.load(fixtureURL("/page-b?private-little-arc"))
        let loaded = await waitForLoad(of: littleArc.tab, title: "Page B")
        XCTAssertTrue(loaded)
        let littleWeb = try webView(of: littleArc.tab)
        let privateWeb = try webView(of: privateTab)
        XCTAssertFalse(littleWeb.configuration.websiteDataStore.isPersistent, "Non-persistent")
        XCTAssertTrue(littleWeb.configuration.websiteDataStore === privateWeb.configuration.websiteDataStore,
                      "The incognito window's own store")
        XCTAssertNotNil(littleWeb.configuration.webExtensionController)
        XCTAssertTrue(littleWeb.configuration.webExtensionController === privateWeb.configuration.webExtensionController,
                      "The private extension controller")
        let cookie = try await driver.evaluateJavaScript("document.cookie", in: littleWeb) as? String
        XCTAssertTrue(cookie?.contains("m15lane=private") == true, "Shares the incognito window's cookies: \(cookie ?? "nil")")
        let normalTab = try await openTabAndWait(fixtureURL("/page-a"))
        let normalCookie = try await driver.evaluateJavaScript("document.cookie", in: webView(of: normalTab)) as? String
        XCTAssertFalse(normalCookie?.contains("m15lane") == true, "Never in the normal profile")

        // "Open in" lists only the incognito Space; a normal Space can't be chosen.
        let options = littleArc.spaceMenu().items.compactMap { $0.identifier?.rawValue }
        XCTAssertEqual(options, ["aere.littleArcSpaceOption.Private"])
        littleArc.selectSpace(normalSpace.id)
        XCTAssertEqual(littleArc.targetSpaceID, incognito.currentSpaceID)
        let panel = try XCTUnwrap(littleArc.window)
        XCTAssertEqual((driver.findView(identifier: "aere.littleArcPromoteButton", in: panel) as? NSButton)?.title,
                       "Open in Private Window")

        // Opened into the incognito window (the live page), never the normal workspace.
        let promoted = littleArc.promote()
        XCTAssertTrue(promoted === incognito)
        XCTAssertEqual(incognito.selectedTabID, littleArc.tab.id)
        XCTAssertNotNil(incognito.workspace.items[littleArc.tab.id])
        XCTAssertNil(workspace.items[littleArc.tab.id])
        XCTAssertTrue(try webView(of: littleArc.tab) === littleWeb, "No reload")

        // An external link while the incognito window is in front: private too; it closes with that window.
        app.noteActiveBrowser(incognito)
        driver.openExternalURL(fixtureURL("/page-a?external-private"))
        let external = try XCTUnwrap(app.littleArcControllers.last)
        XCTAssertTrue(external.isPrivate)
        XCTAssertTrue(external.workspace === incognito.workspace)
        let externalLoaded = await waitForLoad(of: external.tab, title: "Page A")
        XCTAssertTrue(externalLoaded)
        let externalCookie = try await driver.evaluateJavaScript("document.cookie", in: webView(of: external.tab)) as? String
        XCTAssertTrue(externalCookie?.contains("m15lane=private") == true)
        incognitoWindow.close()
        XCTAssertTrue(app.littleArcControllers.isEmpty, "A private Paper Plane ends with its incognito window")
        XCTAssertFalse(external.tab.isLoaded)

        // Nothing of the private browsing was recorded: history, favicons, items.
        store.flush()
        let privateHistory = await store.historyEntries(profileID: incognitoProfile.id)
        XCTAssertTrue(privateHistory.isEmpty)
        let normalHistory = await store.historyEntries(profileID: normalSpace.profileID)
        XCTAssertFalse(normalHistory.contains { $0.url.query()?.contains("private") == true },
                       "\(normalHistory.map(\.url))")
        let faviconFolder = app.launchOptions.isolatedStorageRoot
            .appendingPathComponent("Favicons", isDirectory: true).appendingPathComponent(incognitoProfile.id.uuidString)
        XCTAssertFalse(FileManager.default.fileExists(atPath: faviconFolder.path))
        XCTAssertEqual(Set(workspace.items.keys).subtracting(normalItems), [normalTab.id])

        // With the normal window in front, links from other apps open a normal Little Arc again.
        app.noteActiveBrowser(browser)
        driver.openExternalURL(fixtureURL("/page-b"))
        let normal = try XCTUnwrap(app.littleArcControllers.last)
        XCTAssertFalse(normal.isPrivate)
        XCTAssertEqual(normal.tab.profile, try XCTUnwrap(browser.currentProfile).tabProfile)
        normal.window?.close()
    }
}
