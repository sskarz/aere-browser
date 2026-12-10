@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10 QA) Developer mode and Favorites previews / unread badges, attacked as a user would: the narrowest
/// sidebar, the collapsed (floating) sidebar, the sidebar on the right, a page that rewrites its title hundreds of
/// times (some of them megabytes long), a preview over a collapsed sidebar, two profiles and a private window.
@MainActor
final class DevModeFavoritesQAE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        FavoritePreviewController.hoverDelay = 0
        DevMode.automaticUnderTests = true  // (#1142)
    }

    override func tearDownWithError() throws {
        FavoritePreviewController.hoverDelay = 0.35
        DevMode.automaticUnderTests = false
        DevMode.sessionAnswers.removeAll()
        AereSettings.shared.setDevModeEnabled(true)
        AereSettings.shared.setSidebarOnRight(false)
        AereSettings.shared.setSidebarWidth(SidebarWidth.default)
        try super.tearDownWithError()
    }

    private var port: Int { fixtureServer.primaryBaseURL.port ?? 0 }

    private func registerPages() {
        fixtureServer.registerRoute("/qa/app") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>QA App</title></head><body style=\"background:#fed\"><h1>app</h1></body></html>")
        }
        fixtureServer.registerRoute("/qa/mail") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Inbox</title></head><body style=\"background:#cde\"><h1>Inbox</h1></body></html>")
        }
    }

    private func movePointer(to point: NSPoint, in browser: BrowserWindowController) {
        let root = browser.rootView
        guard let window = root.window,
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: root.convert(point, to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        window.sendEvent(event)
    }

    private func hover(_ tile: NSView, entering: Bool = true, in window: NSWindow) {
        guard let event = NSEvent.enterExitEvent(with: entering ? .mouseEntered : .mouseExited,
                                                 location: tile.convert(NSPoint(x: 10, y: 10), to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 trackingNumber: 0, userData: nil) else { return }
        if entering { tile.mouseEntered(with: event) } else { tile.mouseExited(with: event) }
    }

    /// Everything of the developer face sits inside the pill / strip / sidebar (or the window, when floating).
    private func assertDevFaceFits(_ browser: BrowserWindowController, _ note: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let sidebar = browser.rootView.sidebar
        sidebar.layoutSubtreeIfNeeded()
        sidebar.devModeBar.layoutSubtreeIfNeeded()
        let bar = sidebar.devModeBar
        let pill = sidebar.addressPill
        XCTAssertFalse(bar.isHidden, note, file: file, line: line)
        for button in bar.buttons {
            XCTAssertTrue(bar.bounds.contains(button.frame), "\(note): \(button.devAction) inside the strip \(button.frame) / \(bar.bounds)", file: file, line: line)
        }
        let badge = bar.portBadge
        XCTAssertLessThanOrEqual(badge.frame.maxX, bar.buttons[0].frame.minX + 0.5, "\(note): the badge doesn't run under the buttons", file: file, line: line)
        XCTAssertTrue(sidebar.bounds.contains(bar.frame), "\(note): the strip is inside the sidebar", file: file, line: line)
        XCTAssertTrue(pill.frame.contains(sidebar.sitePermissionsButton.frame), "\(note): Site Settings inside the pill", file: file, line: line)
        if let lock = driverView("aere.securityIndicator", under: pill) {
            XCTAssertTrue(pill.bounds.contains(lock.frame), "\(note): the lock inside the pill", file: file, line: line)
            if let label = pill.subviews.compactMap({ $0 as? NSTextField }).first {
                XCTAssertLessThanOrEqual(label.frame.maxX, lock.frame.minX + 0.5, "\(note): the address stops before the lock", file: file, line: line)
            }
        }
        XCTAssertGreaterThanOrEqual(sidebar.favoritesGrid.frame.minY, bar.frame.maxY - 0.5, "\(note): nothing under the strip", file: file, line: line)
    }

    private func driverView(_ id: String, under view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == id || view.identifier?.rawValue == id { return view }
        for sub in view.subviews { if let found = driverView(id, under: sub) { return found } }
        return nil
    }

    // MARK: Developer mode

    /// A long, hostile dev address at the narrowest sidebar, with the sidebar on the right, and collapsed.
    func testDevFaceFitsNarrowRightAndCollapsedSidebars() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let path = "/qa/app/" + String(repeating: "very-long-segment/", count: 40)
        fixtureServer.registerRoute(String(path.dropLast())) { _ in .html("<!doctype html><title>Deep</title>") }
        _ = try await openTabAndWait(URL(string: "http://user:secret@127.0.0.1:\(port)\(path.dropLast())?token=abcdefghijklmnopqrstuvwxyz&b=\(String(repeating: "x", count: 600))#frag")!)
        let shown = await waitUntil { browser.rootView.sidebar.addressPill.isDeveloper }
        XCTAssertTrue(shown)
        let pill = browser.rootView.sidebar.addressPill
        XCTAssertFalse(pill.shownText.contains("secret"), "Credentials never show")
        XCTAssertFalse(pill.shownText.contains("frag"))
        XCTAssertLessThanOrEqual(pill.shownText.count, 300)

        for width in [SidebarWidth.default, SidebarWidth.minimum] {
            browser.rootView.sidebarWidth = width
            window.layoutIfNeeded()
            try assertDevFaceFits(browser, "left, width \(width)")
        }
        saveSnapshot(of: browser.rootView.sidebar, "devmode-narrow")

        AereSettings.shared.setSidebarOnRight(true)
        window.layoutIfNeeded()
        try assertDevFaceFits(browser, "sidebar on the right")
        XCTAssertGreaterThan(browser.rootView.sidebar.frame.midX, browser.rootView.bounds.midX)

        // Collapsed: the floating sidebar comes in from the edge with the strip in it, inside the window.
        browser.rootView.setSidebarCollapsed(true, animated: false)
        movePointer(to: NSPoint(x: browser.rootView.bounds.width - 0.5, y: browser.rootView.bounds.midY), in: browser)
        XCTAssertTrue(browser.rootView.isSidebarRevealed)
        window.layoutIfNeeded()
        try assertDevFaceFits(browser, "collapsed, right")
        XCTAssertTrue(browser.rootView.bounds.contains(browser.rootView.sidebar.frame))
        AereSettings.shared.setSidebarOnRight(false)
        movePointer(to: NSPoint(x: 0.5, y: browser.rootView.bounds.midY), in: browser)
        window.layoutIfNeeded()
        try assertDevFaceFits(browser, "collapsed, left")
        saveSnapshot(window: window, "devmode-collapsed")
    }

    /// A page rewriting its title hundreds of times (some megabytes long) doesn't make the developer face or the
    /// badge re-evaluate per change, and the parser never walks a whole title.
    func testTitleChurnCausesNoPerChangeWork() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/qa/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(tab.id), in: browser)
        // The churning Favorite is in front (a hidden page's timers are throttled), so the pill and the tile both watch it.
        try await Task.sleep(for: .milliseconds(100))
        let evaluationsBefore = browser.devMode.evaluations
        let started = Date()
        _ = try await evaluateJavaScript("""
            (function () { var big = 'x'.repeat(1000000); var i = 0;
              var t = setInterval(function () { document.title = (i % 7 === 0 ? '(' + (i % 50 + 1) + ') ' + big : '(' + (i % 50 + 1) + ') Inbox ' + i); if (++i > 300) { clearInterval(t); window.__done = true; } }, 1); })(); 0
            """, in: webView(of: tab))
        var done = false
        for _ in 0..<300 where !done {
            let value = try await evaluateJavaScript("window.__done === true", in: webView(of: tab))
            done = (value as? Bool) == true
            if !done { try await Task.sleep(for: .milliseconds(100)) }
        }
        XCTAssertTrue(done, "The page finished its churn")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(browser.devMode.evaluations, evaluationsBefore, "Title changes never re-evaluate the developer face")
        XCTAssertLessThan(Date().timeIntervalSince(started), 25, "The app stayed responsive")
        // The badge shows the last count; the ends of a 2 MB title are all that is ever read.
        let badge = driver.findView(identifier: "aere.unreadBadge.\(tab.id.uuidString)", in: window)
        XCTAssertEqual(badge?.accessibilityValue() as? String, UnreadCount.parse(title: tab.state.title)?.text ?? "")

        // The parser alone: a 6 MB title of spaces, of text, and with a count at either end, many times over.
        let huge = String(repeating: "word ", count: 1_200_000)
        let spaces = String(repeating: " ", count: 6_000_000)
        let leading = "(4) " + huge, trailing = huge + "(6)"
        let begin = Date()
        for _ in 0..<100 {
            XCTAssertNil(UnreadCount.parse(title: huge))
            XCTAssertNil(UnreadCount.parse(title: spaces))
        }
        XCTAssertEqual(UnreadCount.parse(title: leading)?.text, "4")
        XCTAssertEqual(UnreadCount.parse(title: trailing)?.text, "6")
        XCTAssertLessThan(Date().timeIntervalSince(begin), 1.0, "Only the ends of a title are read")
    }

    /// Two profiles keep their own answers; a private window's answer disappears with its window.
    func testAnswersStayInTheirProfileAndPrivateOnesDieWithTheWindow() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let firstProfile = browser.currentSpace.profileID
        let tab = try await openTabAndWait(fixtureURL("/qa/app"))
        let shown = await waitUntil { browser.rootView.sidebar.devModeBar.isHidden == false }
        XCTAssertTrue(shown)
        browser.toggleDeveloperModeForSite()
        XCTAssertTrue(browser.rootView.sidebar.devModeBar.isHidden)

        let made = try browser.workspace.createProfileWithSpace(name: "Work")
        browser.switchToSpace(made.space.id)
        XCTAssertNotEqual(browser.currentSpace.profileID, firstProfile)
        _ = try await openTabAndWait(fixtureURL("/qa/app"))
        let second = await waitUntil { browser.rootView.sidebar.devModeBar.isHidden == false }
        XCTAssertTrue(second, "The other profile has no answer for this site: automatic")
        XCTAssertTrue(AereSettings.shared.devModeAnswers(profileID: browser.currentSpace.profileID).isEmpty)
        XCTAssertEqual(AereSettings.shared.devModeAnswers(profileID: firstProfile).count, 1)
        browser.switchToSpace(browser.workspace.spaces.first { $0.profileID == firstProfile }!.id)
        browser.selectTab(id: tab.id)
        let back = await waitUntil { browser.rootView.sidebar.devModeBar.isHidden }
        XCTAssertTrue(back, "…and the first profile still says off")

        // A private window: its answer lives in memory and is gone when the window closes.
        let before = DevMode.sessionAnswers.count
        let incognito = AereAppController.shared.openIncognitoWindow()
        let profile = incognito.currentSpace.profileID
        _ = incognito.openTab(url: fixtureURL("/qa/app"))
        let up = await waitUntil { incognito.rootView.sidebar.devModeBar.isHidden == false }
        XCTAssertTrue(up)
        incognito.toggleDeveloperModeForSite()
        XCTAssertEqual(DevMode.sessionAnswers[profile]?.count, 1)
        XCTAssertNil(AereSettings.shared.defaults.data(forKey: AereSettings.devModeSitesKey).flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.contains(profile.uuidString) ? $0 : nil })
        incognito.window?.close()
        XCTAssertNil(DevMode.sessionAnswers[profile], "A closed private window leaves no answer behind")
        XCTAssertEqual(DevMode.sessionAnswers.count, before)
    }

    // MARK: Previews

    /// A preview over a collapsed sidebar must not pin it open: after the card goes and the pointer leaves, it hides.
    func testPreviewDoesNotHoldACollapsedSidebarOpen() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let mail = try await openTabAndWait(fixtureURL("/qa/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
        _ = try await openTabAndWait(fixtureURL("/qa/app"))
        let root = browser.rootView
        root.setSidebarCollapsed(true, animated: false)
        movePointer(to: NSPoint(x: 0.5, y: root.bounds.midY), in: browser)
        XCTAssertTrue(root.isSidebarRevealed)
        window.layoutIfNeeded()
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        let requests = fixtureServer.requestCount(matchingPath: "/qa/mail")
        hover(tile, in: window)
        XCTAssertTrue(browser.favoritePreviews.isShowing)
        XCTAssertTrue(root.bounds.contains(try XCTUnwrap(browser.favoritePreviews.card).frame))
        hover(tile, entering: false, in: window)
        XCTAssertFalse(browser.favoritePreviews.isShowing)
        movePointer(to: NSPoint(x: root.bounds.width - 40, y: root.bounds.midY), in: browser)
        let hidden = await waitUntil(timeout: 3) { !root.isSidebarRevealed }
        XCTAssertTrue(hidden, "The sidebar goes once the pointer has left, as without a preview")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/qa/mail"), requests)
    }

    /// The card in Light and in Dark: its face follows the appearance and its title is drawn; rapid tile-to-tile
    /// moves and a sidebar rebuild never leave a card behind.
    func testPreviewCardInLightAndDarkAndRapidMoves() async throws {
        for style in ["Light", "Dark"] {
            let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", style])
            registerPages()
            let browser = try browser
            let mail = try await openTabAndWait(fixtureURL("/qa/mail"))
            try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
            let app = try await openTabAndWait(fixtureURL("/qa/app"))
            try chooseMenuItem("aere.menu.addToFavorites", for: .item(app.id), in: browser)
            _ = try await openTabAndWait(fixtureURL("/qa/mail?third=1"))
            _ = await waitUntil(timeout: 8) { browser.favoritePreviews.cachedIDs.count >= 2 }
            window.layoutIfNeeded()
            let tiles = (0..<2).compactMap { driver.findView(identifier: "aere.favoriteTile.\($0)", in: window) }
            XCTAssertEqual(tiles.count, 2)
            let previews = browser.favoritePreviews
            for _ in 0..<20 {
                for tile in tiles { hover(tile, in: window); hover(tile, entering: false, in: window) }
            }
            XCTAssertFalse(previews.isShowing, "\(style): nothing left behind")
            hover(tiles[0], in: window)
            hover(tiles[1], in: window)
            XCTAssertTrue(previews.isShowing)
            XCTAssertEqual(previews.shownItemID, (tiles[1] as? FavoriteTileView)?.tab.id)
            let card = try XCTUnwrap(previews.card)
            XCTAssertEqual(card.titleText.isEmpty, false)
            let bitmap = try XCTUnwrap(driver.captureBitmap(for: card))
            let face = try XCTUnwrap(driver.srgbColor(in: bitmap, x: 222, y: 46))
            let luminance = 0.299 * face.redComponent + 0.587 * face.greenComponent + 0.114 * face.blueComponent
            if style == "Dark" { XCTAssertLessThan(luminance, 0.5, "Dark card face") } else { XCTAssertGreaterThan(luminance, 0.5, "Light card face") }
            saveSnapshot(of: browser.rootView, "favorite-preview-\(style.lowercased())")
            // A rebuild that removes the tile (removing the Favorite) takes the card with it.
            try chooseMenuItem("aere.menu.removeFromFavorites", for: .item(app.id), in: browser)
            let gone = await waitUntil { !previews.isShowing || previews.shownItemID != app.id }
            XCTAssertTrue(gone, "\(style): a card for a tile that is gone goes")
        }
    }
}
