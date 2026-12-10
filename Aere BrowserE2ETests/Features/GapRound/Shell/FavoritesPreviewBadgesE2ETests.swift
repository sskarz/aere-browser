@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (2026-12-10) Favorites hover previews and unread badges. User story: my mail tab is a Favorite. While I read
/// another page its title goes from "Inbox" to "(3) Inbox" and a small "3" appears on its tile; when I read the mail
/// it goes away. I rest the pointer on the tile and a card shows the mail page as it was; on a tab that is asleep or
/// not loaded yet it says so, without loading it. A pinned tab shows the same badge on its row. A private window shows
/// no badges. Titles a page makes up (years, prices, 999999, right-to-left tricks) never make junk.
@MainActor
final class FavoritesPreviewBadgesE2ETests: AereE2ETestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        FavoritePreviewController.hoverDelay = 0
    }

    override func tearDownWithError() throws {
        FavoritePreviewController.hoverDelay = 0.35
        try super.tearDownWithError()
    }

    private func registerPages() {
        // A page with a button that raises its own count in the title, like a mail tab receiving mail.
        fixtureServer.registerRoute("/fav/mail") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>Inbox</title></head><body style="background:#cde">
            <h1>Inbox</h1><button id="more" onclick="n=(window.n||0)+1;document.title='('+n+') Inbox'">new mail</button>
            <button id="read" onclick="window.n=0;document.title='Inbox'">read</button></body></html>
            """)
        }
        fixtureServer.registerRoute("/fav/other") { _ in
            .html("<!doctype html><html><head><meta charset=\"utf-8\"><title>Other</title></head><body>other</body></html>")
        }
    }

    private func badge(_ id: UUID, in window: NSWindow) -> NSView? {
        driver.findView(identifier: "aere.unreadBadge.\(id.uuidString)", in: window)
    }

    private func badgeText(_ id: UUID, in window: NSWindow) -> String {
        guard let view = badge(id, in: window), !view.isHidden else { return "" }
        return view.accessibilityValue() as? String ?? ""
    }

    /// Sets the page's title from its own script; returns the title WebKit reports (it may normalize page text).
    @discardableResult
    private func setTitle(_ title: String, in tab: BrowserTabHandle) async throws -> String {
        let json = try String(data: JSONEncoder().encode(title), encoding: .utf8) ?? "\"\""
        let before = tab.state.title
        _ = try await evaluateJavaScript("document.title = \(json); 0", in: webView(of: tab))
        let changed = await waitUntil { tab.state.title != before || title == before }
        XCTAssertTrue(changed, "The tab's title changed to \(title.prefix(30))")
        try await Task.sleep(for: .milliseconds(60))
        return tab.state.title
    }

    private func hover(_ tile: NSView, entering: Bool = true, in window: NSWindow) {
        guard let event = NSEvent.enterExitEvent(with: entering ? .mouseEntered : .mouseExited,
                                                 location: tile.convert(NSPoint(x: 10, y: 10), to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                 trackingNumber: 0, userData: nil) else { return }
        if entering { tile.mouseEntered(with: event) } else { tile.mouseExited(with: event) }
    }

    // MARK: Parsing

    func testTitleRuleAcceptsCountsAndRefusesLookalikes() {
        let counts: [(String, String)] = [
            ("(3) Inbox", "3"), ("(12) Inbox - me@example.com", "12"), ("Inbox (12)", "12"), ("(99+) Chat", "99+"),
            ("(150) Feed", "99+"), ("(1) a", "1"), ("  (7) padded", "7"), ("Inbox (9999)", "99+"), ("(1899) Page", "99+"),
        ]
        for (title, expected) in counts { XCTAssertEqual(UnreadCount.parse(title: title)?.text, expected, title) }
        let none = [
            "Inbox", "", "()", "(0) Inbox", "(-1) Inbox", "(1e3) Inbox", "(999999) Inbox", "(1/3) Inbox", "($5) Sale", "(2026) Report",
            "Report (2026)", "Report (1999)", "(3)", "(3)Inbox", "Inbox(12)", "Inbox (99+)", "(٣) Inbox", "(０３) Inbox", "(03) Inbox",
            "\u{202E}(3) Inbox", "Python (3) docs", "Docs (v3)", "(3 ) Inbox", "( 3) Inbox", "(3)(4)", "Item (12) of 40",
            "(" + String(repeating: "9", count: 5000) + ") x",
        ]
        for title in none where title != "Python (3) docs" && title != "Item (12) of 40" {
            XCTAssertNil(UnreadCount.parse(title: title), "No count in \(title.prefix(40))")
        }
        // The long title with a count at its very end is still read (only the ends are examined).
        XCTAssertEqual(UnreadCount.parse(title: String(repeating: "x", count: 10_000) + " (5)")?.text, "5")
        XCTAssertNil(UnreadCount.parse(title: "Python (3) docs"), "Only the very start or end counts")
        XCTAssertNil(UnreadCount.parse(title: "Item (12) of 40"))
    }

    // MARK: Badges

    /// The story: new mail arrives while I'm on another tab; the Favorite's tile and a pinned tab's row show it live.
    func testBadgeFollowsThePageTitleOnFavoriteAndPinned() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let mail = try await openTabAndWait(fixtureURL("/fav/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
        let pinnedTab = try await openTabAndWait(fixtureURL("/fav/mail?pinned=1"))
        try chooseMenuItem("aere.menu.pin", for: .item(pinnedTab.id), in: browser)
        let today = try await openTabAndWait(fixtureURL("/fav/mail?today=1"))
        XCTAssertEqual(browser.selectedTab?.id, today.id)
        XCTAssertEqual(badgeText(mail.id, in: window), "", "No count yet")

        // New mail, from a real click on the page (the Favorite is in the background, so drive the page's own script).
        for expected in ["1", "2", "3"] {
            _ = try await evaluateJavaScript("document.getElementById('more').click(); 0", in: webView(of: mail))
            let shown = await waitUntil { self.badgeText(mail.id, in: window) == expected }
            XCTAssertTrue(shown, "The tile shows \(expected)")
        }
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        XCTAssertEqual(tile.accessibilityValue() as? String, "unread 3")
        let badgeView = try XCTUnwrap(badge(mail.id, in: window))
        XCTAssertTrue(tile.bounds.insetBy(dx: -2, dy: -2).contains(badgeView.frame), "The badge is on its tile")
        saveSnapshot(of: browser.rootView.sidebar, "favorite-badges")

        // The pinned row shows its own count at its end, between the title and the close button.
        try await setTitle("(12) Pinned inbox", in: pinnedTab)
        XCTAssertEqual(badgeText(pinnedTab.id, in: window), "12")
        let row = try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(pinnedTab.id.uuidString)", in: window))
        let rowBadge = try XCTUnwrap(badge(pinnedTab.id, in: window))
        XCTAssertTrue(row.bounds.contains(rowBadge.frame))
        // A Today tab never shows one.
        try await setTitle("(8) Today inbox", in: today)
        XCTAssertNil(badge(today.id, in: window).flatMap { $0.isHidden ? nil : $0 }, "Today tabs have no badges")

        // Reading clears it; a big number reads 99+; the tile's label is still the title.
        try await setTitle("(150) Inbox", in: mail)
        XCTAssertEqual(badgeText(mail.id, in: window), "99+")
        try await setTitle("Inbox", in: mail)
        XCTAssertEqual(badgeText(mail.id, in: window), "", "No count in the title, no badge")
        XCTAssertEqual(tile.accessibilityValue() as? String, "")
    }

    /// A page can't make junk: years, prices, huge or odd numbers, right-to-left tricks and a 10,000-character title.
    func testHostileTitlesShowNothingAndKeepTheTileWorking() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let mail = try await openTabAndWait(fixtureURL("/fav/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
        _ = try await openTabAndWait(fixtureURL("/fav/other"))
        for title in ["(2026) Annual report", "(999999) Inbox", "(-1) Inbox", "(1e3) Inbox", "\u{202E}(5) Inbox", "(0) Inbox",
                      "(1/3) Inbox", String(repeating: "A", count: 10_000), "(" + String(repeating: "9", count: 4000) + ") x"] {
            let reported = try await setTitle(title, in: mail)
            // Whatever WebKit reports as the title, the badge is exactly what the rule reads from it.
            XCTAssertEqual(badgeText(mail.id, in: window), UnreadCount.parse(title: reported)?.text ?? "", "For \(title.prefix(24))")
            if !title.contains("\u{202E}") { XCTAssertEqual(badgeText(mail.id, in: window), "", "Nothing for \(title.prefix(24))") }
        }
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.favoriteTile.0", in: window))
        XCTAssertEqual(browser.selectedTab?.id, mail.id, "The tile still selects its tab")
        XCTAssertEqual(tile.accessibilityValue() as? String, "selected")
        // A count with a real click on the page's own button while it is in front.
        try await setTitle("Inbox", in: mail)
        let clicked = try await clickElement("#more", in: webView(of: mail))
        XCTAssertTrue(clicked)
        let shown = await waitUntil { self.badgeText(mail.id, in: window) == "1" }
        XCTAssertTrue(shown)
        XCTAssertEqual(tile.accessibilityValue() as? String, "selected, unread 1")
    }

    /// A private window shows no badges, even on a pinned row.
    func testIncognitoShowsNoBadges() async throws {
        _ = relaunchSession(storageID: nil)
        registerPages()
        let incognito = AereAppController.shared.openIncognitoWindow()
        defer { incognito.window?.close() }
        let window = try XCTUnwrap(incognito.window)
        let tab = incognito.openTab(url: fixtureURL("/fav/mail"))
        let loaded = await waitForLoad(of: tab, title: "Inbox")
        XCTAssertTrue(loaded)
        try chooseMenuItem("aere.menu.pin", for: .item(tab.id), in: incognito)
        try await setTitle("(4) Inbox", in: tab)
        XCTAssertEqual(badgeText(tab.id, in: window), "", "No badge in a private window")
        XCTAssertNotNil(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window), "…but the row is there")
    }

    // MARK: Previews

    /// Pointer on a tile: after the rest, a card with title, host and the page as it was; it goes when the pointer
    /// leaves, a tile is pressed, the window resigns key or the Space changes. Tiles of the tab in front are live.
    func testHoverShowsSnapshotCardAndDismissals() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let mail = try await openTabAndWait(fixtureURL("/fav/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
        let other = try await openTabAndWait(fixtureURL("/fav/other"))
        XCTAssertEqual(browser.selectedTab?.id, other.id)
        let previews = browser.favoritePreviews
        // The Favorite left the front: its picture was taken as it left.
        let kept = await waitUntil(timeout: 8) { previews.cachedIDs.contains(mail.id) }
        XCTAssertTrue(kept, "A picture of the page was kept when it left the front")

        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        let requests = fixtureServer.requestCount(matchingPath: "/fav/mail")
        hover(tile, in: window)
        let appeared = await waitUntil { previews.isShowing }
        XCTAssertTrue(appeared)
        let card = try XCTUnwrap(previews.card)
        XCTAssertEqual(card.identifier?.rawValue, "aere.favoritePreviewCard")
        XCTAssertEqual(card.titleText, "Inbox")
        XCTAssertEqual(card.hostText, "127.0.0.1")
        XCTAssertTrue(card.hasSnapshot)
        XCTAssertEqual(card.accessibilityValue() as? String, "snapshot")
        XCTAssertTrue(browser.rootView.bounds.contains(card.frame), "The card is inside the window")
        XCTAssertGreaterThanOrEqual(card.frame.minY, tile.convert(tile.bounds, to: browser.rootView).maxY - 1, "…below its tile")
        saveSnapshot(of: browser.rootView, "favorite-preview-card")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/fav/mail"), requests, "Hovering loads nothing")

        // Leaving the tile closes it; hovering again and pressing the tile closes it and selects the tab.
        hover(tile, entering: false, in: window)
        XCTAssertFalse(previews.isShowing)
        hover(tile, in: window)
        XCTAssertTrue(previews.isShowing)
        XCTAssertTrue(driver.pressElement(identifier: "aere.favoriteTile.0", in: window))
        driver.clickInWindow(at: windowCenter(of: tile), in: window)
        XCTAssertFalse(previews.isShowing, "A press closes the card")
        // The page in front is snapshotted live while the pointer rests on its own tile.
        let before = previews.snapshotRequests
        hover(tile, in: window)
        XCTAssertTrue(previews.isShowing)
        XCTAssertGreaterThan(previews.snapshotRequests, before)
        // Window resigning key, and a Space switch.
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(previews.isShowing, "The card goes when the window resigns key")
        hover(tile, in: window)
        XCTAssertTrue(previews.isShowing)
        let second = try browser.workspace.createSpace(name: "Second", theme: .paper, profileID: browser.currentSpace.profileID)
        browser.switchToSpace(second.id)
        XCTAssertFalse(previews.isShowing, "A Space switch closes it")
    }

    /// A tab that isn't loaded shows "Not loaded" and is never woken or fetched by hovering; a tab that sleeps keeps
    /// its last picture. The card keeps at most 12 pictures.
    func testNotLoadedPlaceholderNeverLoadsAndCacheIsBounded() async throws {
        let storage = UUID()
        _ = relaunchSession(storageID: storage)
        registerPages()
        var browser = try browser
        let mail = try await openTabAndWait(fixtureURL("/fav/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
        _ = try await openTabAndWait(fixtureURL("/fav/other"))
        _ = await waitUntil(timeout: 8) { browser.favoritePreviews.cachedIDs.contains(mail.id) }

        // Asleep: no web content, but the last picture is still shown.
        browser.workspace.hibernateAll()
        XCTAssertFalse(mail.isLoaded)
        let window = try XCTUnwrap(browser.window)
        var tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        var requests = fixtureServer.requestCount(matchingPath: "/fav/mail")
        hover(tile, in: window)
        XCTAssertTrue(browser.favoritePreviews.isShowing)
        XCTAssertTrue(try XCTUnwrap(browser.favoritePreviews.card).hasSnapshot, "A sleeping tab shows its last picture")
        XCTAssertFalse(mail.isLoaded, "…without waking")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/fav/mail"), requests)
        hover(tile, entering: false, in: window)

        // After a relaunch the Favorite is not loaded and there is no picture: a placeholder, still nothing loads.
        _ = relaunchSession(storageID: storage)
        registerPages()
        browser = try self.browser
        let window2 = try XCTUnwrap(browser.window)
        tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window2))
        let restored = try XCTUnwrap(browser.workspace.favorites(for: browser.currentSpace.profileID).first.flatMap { browser.workspace.tab(for: $0) })
        requests = fixtureServer.requestCount(matchingPath: "/fav/mail")
        hover(tile, in: window2)
        let card = try XCTUnwrap(browser.favoritePreviews.card)
        XCTAssertTrue(browser.favoritePreviews.isShowing)
        XCTAssertFalse(card.hasSnapshot)
        XCTAssertEqual(card.accessibilityValue() as? String, "not-loaded")
        XCTAssertEqual(card.placeholderText, "Not loaded")
        XCTAssertFalse(restored.isLoaded, "Hovering didn't wake it")
        XCTAssertEqual(browser.favoritePreviews.snapshotRequests, 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/fav/mail"), requests, "…and nothing was fetched")

        // The cache is bounded and drops pictures of tabs that are gone.
        let image = NSImage(size: NSSize(width: 20, height: 12))
        let previews = browser.favoritePreviews
        let ids = (0..<15).map { _ in UUID() }
        for id in ids { previews.remember(image, for: id) }
        XCTAssertEqual(previews.cachedIDs.count, FavoritePreviewController.maxSnapshots)
        XCTAssertEqual(previews.cachedIDs, Array(ids.suffix(FavoritePreviewController.maxSnapshots)), "Oldest out first")
        previews.sidebarDidReload(favorites: Set([ids[14]]))
        XCTAssertEqual(previews.cachedIDs, [ids[14]])
    }

    /// The tile's hover is delayed like a tooltip, and a quick pass over a tile shows nothing.
    func testHoverRestDelay() async throws {
        let window = relaunchSession(storageID: nil)
        registerPages()
        let browser = try browser
        let mail = try await openTabAndWait(fixtureURL("/fav/mail"))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(mail.id), in: browser)
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        FavoritePreviewController.hoverDelay = 0.35
        hover(tile, in: window)
        XCTAssertFalse(browser.favoritePreviews.isShowing, "Not at once")
        hover(tile, entering: false, in: window)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(browser.favoritePreviews.isShowing, "A quick pass shows nothing")
        hover(tile, in: window)
        let shown = await waitUntil(timeout: 2) { browser.favoritePreviews.isShowing }
        XCTAssertTrue(shown, "A rest shows it")
    }
}
