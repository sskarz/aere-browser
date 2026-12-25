@testable import Aere_Browser
import AppKit
import Foundation
import SQLite3
import XCTest

/// (M14) Live Folders: a pinned folder filled from an RSS / Atom feed. Feeds come only from the loopback fixture
/// server; creation goes through the real card with real key events, refreshes through the real context menu.
@MainActor
extension LiveFoldersE2ETests {
    private func unreadDots(in window: NSWindow) -> [NSView] {
        dotViews(prefix: "aere.liveFolderUnreadDot", in: window).filter { !$0.isHidden }
    }

    /// Dots are identified per item (`aere.liveFolderUnreadDot.<id>`): all visible ones in the window.
    private func dotViews(prefix: String, in window: NSWindow) -> [NSView] {
        var found: [NSView] = []
        func walk(_ view: NSView) {
            if let id = view.identifier?.rawValue, id.hasPrefix(prefix + ".") { found.append(view) }
            view.subviews.forEach(walk)
        }
        if let root = window.contentView { walk(root) }
        return found
    }

    /// Types `address` into the New Live Folder card with key events and presses Return.
    private func createViaCard(_ address: String, in window: NSWindow, browser: BrowserWindowController) async throws {
        try runCommand("new live folder", in: browser)
        let shown = await waitUntil { self.driver.findView(identifier: "aere.liveFolderCard", in: window) != nil }
        XCTAssertTrue(shown, "The card opens from the Command Bar")
        let field = try textField("aere.liveFolderURLField", in: window)
        let focused = await waitUntil { field.currentEditor() != nil }
        XCTAssertTrue(focused, "The card focuses its address field")
        driver.typeKeys(address, in: window)
        XCTAssertEqual(field.stringValue, address)
        driver.pressReturn(in: window)
    }

    /// [testCreateFromURLViaCardFillsRowsNewestFirstAndNamesTheFolder] 
    /// [testOpeningARowClearsItsDotAndMarkAllReadClearsTheRest] 
    func testCreateFromTheCardAndReadStateOfRows() async throws {
        try await scenario("LiveFoldersSmokeE2ETests.testCreateFromURLViaCardFillsRowsNewestFirstAndNamesTheFolder") {
            let storageID = UUID()
            let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(30), title: "Fixture Daily")
            let browser = try browser
            let workspace = try workspace

            try await createViaCard(fixtureURL("/feed.xml").absoluteString, in: window, browser: browser)
            let made = await waitUntil(timeout: 10) { !workspace.liveFolders.folders.isEmpty && workspace.liveFolders.folders.values.allSatisfy { !$0.isRefreshing } && workspace.liveFolders.completedRefreshes > 0 }
            XCTAssertTrue(made)
            XCTAssertNil(driver.findView(identifier: "aere.liveFolderCard", in: window), "The card closed")

            let folderID = try liveFolderID()
            let folder = try item(folderID)
            XCTAssertEqual(folder.title, "Fixture Daily", "The folder takes the feed's name")
            XCTAssertEqual(folder.section, .pinned)
            XCTAssertEqual(workspace.liveFolders.status(for: folderID)?.lastError, nil)

            let rows = try liveRows(folderID)
            XCTAssertEqual(rows.count, LiveFeedLimits.maxItemsKept, "At most 25 rows")
            XCTAssertEqual(rows.map(\.title), (1...25).map { "Story \($0)" }, "Newest first, whatever the feed's order")
            XCTAssertEqual(rows.first?.url?.absoluteString, fixtureURL("/story/story-1").absoluteString, "Relative links resolve")
            XCTAssertTrue(rows.allSatisfy { $0.kind == .tab && $0.section == .pinned && $0.parentID == folderID })
            XCTAssertTrue(rows.allSatisfy { $0.tab == nil || ($0.tab as? WebKitTab)?.webView == nil }, "Rows are unloaded tabs")
            XCTAssertEqual(workspace.liveFolders.unreadCount(in: folderID), 25)

            // Sidebar: one folder row with the feed glyph's status, 25 rows, 25 dots.
            window.layoutIfNeeded()
            let folderRow = try XCTUnwrap(browser.rootView.sidebar.pinnedRows.compactMap { $0 as? FolderRowView }.first)
            XCTAssertNotNil(folderRow.live)
            XCTAssertTrue((folderRow.accessibilityValue() as? String ?? "").contains("25 unread"), "\(String(describing: folderRow.accessibilityValue()))")
            XCTAssertEqual(unreadDots(in: window).count, 25)
            XCTAssertEqual(unreadDots(in: window).first?.accessibilityLabel(), "Unread")

            // The request: the app's own UA, no cookies, no credentials, nothing conditional the first time.
            let request = try XCTUnwrap(fixtureServer.recordedRequests.first { $0.path == "/feed.xml" })
            XCTAssertTrue(request.headers["user-agent"]?.contains("Safari/605.1.15") ?? false, "\(request.headers)")
            XCTAssertNil(request.headers["cookie"])
            XCTAssertNil(request.headers["authorization"])
            XCTAssertNil(request.headers["if-none-match"])
            saveSnapshot(window: window, "m14-live-folder-light")
        }

        try await scenario("LiveFoldersSmokeE2ETests.testOpeningARowClearsItsDotAndMarkAllReadClearsTheRest") {
            let storageID = UUID()
            let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(6))
            let browser = try browser
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 6 }
            XCTAssertTrue(filled)
            window.layoutIfNeeded()
            XCTAssertEqual(unreadDots(in: window).count, 6)

            let rows = try liveRows(folder.id)
            browser.selectTab(id: rows[2].id)
            XCTAssertFalse(workspace.liveFolders.isUnread(rows[2].id), "Opened = read")
            XCTAssertEqual(workspace.liveFolders.unreadCount(in: folder.id), 5)
            window.layoutIfNeeded()
            XCTAssertEqual(unreadDots(in: window).count, 5)
            XCTAssertEqual(browser.selectedItemID, rows[2].id)
            XCTAssertNotNil(workspace.items[rows[2].id]?.tab, "Opening loads it like any unloaded pinned tab")

            try chooseMenuItem("aere.menu.liveFolderMarkAllRead", for: .item(folder.id), in: browser)
            XCTAssertEqual(workspace.liveFolders.unreadCount(in: folder.id), 0)
            window.layoutIfNeeded()
            XCTAssertEqual(unreadDots(in: window).count, 0)
            XCTAssertFalse(try XCTUnwrap(browser.menu(for: .item(folder.id))?.item(withIdentifier: "aere.menu.liveFolderMarkAllRead")).isEnabled,
                           "Nothing left to mark")

            // Read state is stored and survives a relaunch with the same storage.
            let stored = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
            XCTAssertEqual(stored.items.count, 6)
            XCTAssertTrue(stored.items.allSatisfy(\.isRead))
        }

    }

    /// [testRefreshOnDemandAddsNewItemsKeepsOpenedOnesAndDropsUnreadLeavers] 
    /// [testConditionalGetSendsValidatorsAndA304KeepsTheItems] 
    /// [testTimerRefreshesWithoutAnyAction] 
    func testRefreshConditionalGetAndTimer() async throws {
        try await scenario("LiveFoldersSmokeE2ETests.testRefreshOnDemandAddsNewItemsKeepsOpenedOnesAndDropsUnreadLeavers") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(25))
            let browser = try browser
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 25 }
            XCTAssertTrue(filled)

            // Open Story 25 (the oldest), then go back to Story 1; the feed now lists only stories 1–20.
            let rows = try liveRows(folder.id)
            let oldest = rows[24]
            XCTAssertEqual(oldest.title, "Story 25")
            browser.selectTab(id: oldest.id)
            browser.selectTab(id: rows[0].id)
            feed.set(stories(20))
            var before = workspace.liveFolders.completedRefreshes
            try chooseMenuItem("aere.menu.liveFolderRefresh", for: .item(folder.id), in: browser)
            XCTAssertTrue(workspace.liveFolders.status(for: folder.id)?.isRefreshing ?? false, "The folder shows it is refreshing")
            var done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            var titles = try liveRows(folder.id).map(\.title)
            XCTAssertEqual(Array(titles.prefix(20)), (1...20).map { "Story \($0)" })
            XCTAssertTrue(titles.contains("Story 25"), "An opened row that left the feed stays: \(titles)")
            for gone in 21...24 { XCTAssertFalse(titles.contains("Story \(gone)"), "Unread rows that left the feed go") }
            XCTAssertEqual(titles.count, 21)
            XCTAssertEqual(workspace.liveFolders.unreadCount(in: folder.id), 19, "20 feed rows, Story 1 opened; Story 25 is read")
            XCTAssertEqual(workspace.items[oldest.id]?.title, "Story 25")

            // Five new stories: 25 feed rows + the opened leftover is one over the cap, so the leftover goes.
            var items = stories(20)
            items.append(contentsOf: (1...5).map { FixtureFeedItem("Fresh \($0)", age: -$0 * 60) })
            feed.set(items)
            before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            titles = try liveRows(folder.id).map(\.title)
            XCTAssertEqual(Array(titles.prefix(5)), ["Fresh 5", "Fresh 4", "Fresh 3", "Fresh 2", "Fresh 1"], "Newest first: \(titles)")
            XCTAssertEqual(titles.count, 25, "Never more than 25 rows")
            XCTAssertFalse(titles.contains("Story 25"), "Over the cap, the oldest opened leftover goes")
            XCTAssertNil(workspace.items[oldest.id])
        }

        try await scenario("LiveFoldersSmokeE2ETests.testConditionalGetSendsValidatorsAndA304KeepsTheItems") {
            let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            _ = window
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(5))
            let browser = try browser
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 5 }
            XCTAssertTrue(filled)
            let ids = try liveRows(folder.id).map(\.id)

            let before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            let done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            let second = try XCTUnwrap(fixtureServer.recordedRequests.filter { $0.path == "/feed.xml" }.last)
            XCTAssertEqual(second.headers["if-none-match"], "\"v\(feed.version)\"", "The ETag comes back as If-None-Match")
            XCTAssertEqual(second.headers["if-modified-since"], "Mon, 01 Jan 2026 00:00:00 GMT")
            XCTAssertEqual(try liveRows(folder.id).map(\.id), ids, "304: same rows, same ids")
            let status = try XCTUnwrap(workspace.liveFolders.status(for: folder.id))
            XCTAssertNil(status.lastError)
            XCTAssertNotNil(status.lastRefreshAt)
            XCTAssertTrue(status.summary.hasPrefix("Refreshed"), status.summary)
        }

        try await scenario("LiveFoldersSmokeE2ETests.testTimerRefreshesWithoutAnyAction") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light", "--live-folder-refresh-seconds=1"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(3))
            let browser = try browser
            let workspace = try workspace
            XCTAssertEqual(workspace.liveFolders.refreshInterval, 1)
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 3 }
            XCTAssertTrue(filled)
            feed.set(stories(3) + [FixtureFeedItem("Late Story", age: -1)])
            let arrived = await waitUntil(timeout: 8) { (try? self.liveRows(folder.id).first?.title) == "Late Story" }
            XCTAssertTrue(arrived, "The timer picked up the new item")
            XCTAssertGreaterThanOrEqual(fixtureServer.requestCount(matchingPath: "/feed.xml"), 2)
        }

    }

    func testAutodiscoveryOffersTheCommandOnlyWhenThePageAdvertisesAValidFeed() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        _ = window
        let feed = serve(FixtureFeed(atom: true), at: "/blog/atom.xml")
        feed.set(stories(4), title: "Blog Atom")
        // The first alternate is not a web address; the second is a relative Atom link (the first valid one wins).
        fixtureServer.registerRoute("/blog/") { _ in
            .html("""
            <!doctype html><html><head><meta charset="utf-8"><title>The Blog</title>
            <link rel="alternate" type="application/rss+xml" href="javascript:alert(1)">
            <link rel="stylesheet" type="application/rss+xml" href="/not-a-feed.css">
            <link rel="alternate" type="application/atom+xml" href="atom.xml"></head><body>Blog</body></html>
            """)
        }
        fixtureServer.registerRoute("/plain/") { _ in
            .html("<!doctype html><title>Plain</title><link rel=\"alternate\" type=\"application/rss+xml\" href=\"data:text/xml,x\"><body>No feed</body>")
        }
        let browser = try browser
        let workspace = try workspace

        let plain = try await openTabAndWait(fixtureURL("/plain/"))
        _ = plain
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(browser.discoveredFeedURL)
        XCTAssertFalse(browser.availableCommands.contains(.makeLiveFolder), "Not offered without a valid feed")
        browser.run(.makeLiveFolder)
        XCTAssertTrue(workspace.liveFolders.folders.isEmpty, "A page without a feed makes no folder")

        let blog = try await openTabAndWait(fixtureURL("/blog/"))
        _ = blog
        let discovered = await waitUntil { browser.discoveredFeedURL != nil }
        XCTAssertTrue(discovered)
        XCTAssertEqual(browser.discoveredFeedURL?.absoluteString, fixtureURL("/blog/atom.xml").absoluteString)
        XCTAssertTrue(browser.availableCommands.contains(.makeLiveFolder))

        browser.run(.makeLiveFolder)
        let made = await waitUntil(timeout: 10) { !workspace.liveFolders.folders.isEmpty }
        XCTAssertTrue(made)
        let folderID = try liveFolderID()
        let filled = await waitUntil { (try? self.liveRows(folderID).count) == 4 }
        XCTAssertTrue(filled)
        XCTAssertEqual(try item(folderID).title, "Blog Atom")
        XCTAssertEqual(try liveRows(folderID).first?.title, "Story 1", "Atom entries: the alternate link, newest first")
        XCTAssertEqual(try liveRows(folderID).first?.url?.absoluteString, fixtureURL("/story/story-1").absoluteString)
    }

    /// [testFoldersRowsReadStateAndValidatorsSurviveARelaunch] 
    /// [testDeletingTheFolderRemovesItsRowsAndAnItemTakenOutStaysAsAPinnedTab] 
    /// [testDeletingAProfileRemovesItsLiveFolders] 
    func testRelaunchAndDeletionOfFoldersAndProfiles() async throws {
        try await scenario("LiveFoldersSmokeE2ETests.testFoldersRowsReadStateAndValidatorsSurviveARelaunch") {
            let storageID = UUID()
            var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(5))
            var browser = try browser
            var workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 5 }
            XCTAssertTrue(filled)
            let ids = try liveRows(folder.id).map(\.id)
            browser.selectTab(id: ids[1])
            // Let the writes reach the store before the session ends.
            _ = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
            let stored = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
            XCTAssertEqual(stored.folders.first?.etag, "\"v\(feed.version)\"")

            window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Dark"])
            serve(feed, at: "/feed.xml")
            browser = try self.browser
            workspace = try self.workspace
            XCTAssertEqual(workspace.liveFolders.folders.count, 1)
            XCTAssertEqual(try liveRows(folder.id).map(\.id), ids, "The same rows, in the same order")
            XCTAssertFalse(workspace.liveFolders.isUnread(ids[1]))
            XCTAssertTrue(workspace.liveFolders.isUnread(ids[0]))
            XCTAssertEqual(workspace.liveFolders.unreadCount(in: folder.id), 4)
            XCTAssertNotNil(workspace.liveFolders.status(for: folder.id)?.lastRefreshAt)
            window.layoutIfNeeded()
            XCTAssertEqual(unreadDots(in: window).count, 4)
            saveSnapshot(window: window, "m14-live-folder-dark")

            // The ETag came back from the store: the next refresh is conditional and a 304 keeps everything.
            let before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            let done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            let last = try XCTUnwrap(fixtureServer.recordedRequests.filter { $0.path == "/feed.xml" }.last)
            XCTAssertEqual(last.headers["if-none-match"], "\"v\(feed.version)\"")
            XCTAssertEqual(try liveRows(folder.id).map(\.id), ids)
            _ = browser
        }

        try await scenario("LiveFoldersSmokeE2ETests.testDeletingTheFolderRemovesItsRowsAndAnItemTakenOutStaysAsAPinnedTab") {
            let storageID = UUID()
            _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(5))
            let browser = try browser
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 5 }
            XCTAssertTrue(filled)
            let rows = try liveRows(folder.id)
            let kept = rows[1]
            // Delete Tab on a row, the feed read again: it stays away. Undo: it is the feed's row again.
            try chooseMenuItem("aere.menu.deleteTab", for: .item(rows[3].id), in: browser)
            XCTAssertNil(workspace.items[rows[3].id])
            var before = workspace.liveFolders.completedRefreshes
            feed.set(stories(5))
            workspace.liveFolders.refresh(folder.id)
            var read = await waitForRefresh(after: before)
            XCTAssertTrue(read)
            XCTAssertEqual(try liveRows(folder.id).map(\.title), ["Story 1", "Story 2", "Story 3", "Story 5"], "It stays away")
            try XCTUnwrap(browser.undoToasts.last).onUndo?()
            let isBack = await waitUntil { workspace.items[rows[3].id] != nil }
            XCTAssertTrue(isBack)
            XCTAssertTrue(workspace.liveFolders.isUnread(rows[3].id), "With its dot")
            before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            read = await waitForRefresh(after: before)
            XCTAssertTrue(read)
            XCTAssertEqual(try liveRows(folder.id).map(\.id), rows.map(\.id), "Once, in its place")

            // Drag one out to the top level of Pinned: an ordinary pinned tab, no dot, never touched by refreshes.
            XCTAssertTrue(workspace.drop(kept.id, on: .section(.pinned, index: nil), in: browser.currentSpace))
            XCTAssertNil(kept.parentID)
            XCTAssertFalse(workspace.liveFolders.isLiveItem(kept.id))
            XCTAssertFalse(workspace.liveFolders.isUnread(kept.id))
            var items = stories(5).filter { $0.title != kept.title }
            items.append(FixtureFeedItem("Brand New", age: -10))
            feed.set(items)
            before = workspace.liveFolders.completedRefreshes
            workspace.liveFolders.refresh(folder.id)
            let done = await waitForRefresh(after: before)
            XCTAssertTrue(done)
            XCTAssertNotNil(workspace.items[kept.id], "A row taken out of the folder is never removed")
            XCTAssertEqual(try liveRows(folder.id).count, 5, "4 old rows + the new one")
            XCTAssertFalse(try liveRows(folder.id).contains { $0.title == kept.title }, "Not added a second time while in the feed")

            // Deleting the folder removes its feed rows, not the one taken out.
            let doomedIDs = try liveRows(folder.id).map(\.id)
            workspace.delete(folder.id)
            XCTAssertNil(workspace.items[folder.id])
            XCTAssertTrue(doomedIDs.allSatisfy { workspace.items[$0] == nil }, "Feed rows go with their folder")
            XCTAssertNotNil(workspace.items[kept.id])
            XCTAssertTrue(workspace.liveFolders.folders.isEmpty)
            let stored = await (try XCTUnwrap(workspace.store)).storedLiveFolders()
            let gone = await waitUntilAsync {
                let stored = await workspace.store?.storedLiveFolders() ?? (folders: [], items: [])
                return stored.folders.isEmpty && stored.items.isEmpty
            }
            XCTAssertTrue(gone, "\(stored)")
        }

        try await scenario("LiveFoldersSmokeE2ETests.testDeletingAProfileRemovesItsLiveFolders") {
            _ = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(3))
            let workspace = try workspace
            let work = try workspace.createProfile(name: "Work")
            let office = try workspace.createSpace(name: "Office", theme: .blue, profileID: work.id)
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: office))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 3 }
            XCTAssertTrue(filled)
            let rowIDs = try liveRows(folder.id).map(\.id)

            try workspace.deleteProfile(work.id)
            XCTAssertNil(workspace.items[folder.id])
            XCTAssertTrue(rowIDs.allSatisfy { workspace.items[$0] == nil })
            let gone = await waitUntilAsync {
                let stored = await workspace.store?.storedLiveFolders() ?? (folders: [], items: [])
                return stored.folders.isEmpty && stored.items.isEmpty
            }
            XCTAssertTrue(gone, "The profile's live folders and rows are deleted with it")
            workspace.liveFolders.refreshAll()
            XCTAssertNil(workspace.liveFolders.status(for: folder.id))
        }

    }

    /// [testIncognitoWindowsRefuseLiveFolders] 
    /// [testCardIsLaidOutAndRejectsBadAddressesInLightAndDark] 
    /// [testStoredSchemaHasTheLiveFolderTablesWithCascades] 
    func testIncognitoRefusesTheCardLayoutAndTheSchema() async throws {
        try scenario("LiveFoldersSmokeE2ETests.testIncognitoWindowsRefuseLiveFolders") {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
            fixtureServer.clearRequests()  // the parts of one test share a server: count only this part's own requests
            let incognito = AereAppController.shared.openIncognitoWindow()
            let window = try XCTUnwrap(incognito.window)
            XCTAssertFalse(incognito.availableCommands.contains(.newLiveFolder))
            XCTAssertFalse(incognito.availableCommands.contains(.makeLiveFolder))
            incognito.run(.newLiveFolder)
            XCTAssertEqual(incognito.refusedLiveFolderRequests, 1)
            XCTAssertNil(driver.findView(identifier: "aere.liveFolderCard", in: window), "No card in a private window")
            XCTAssertNotNil(driver.findView(identifier: "aere.pageNotice", in: window), "A notice says why")
            XCTAssertNil(incognito.workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: incognito.currentSpace))
            XCTAssertTrue(incognito.workspace.liveFolders.folders.isEmpty)
            incognito.run(.refreshLiveFolders)
            XCTAssertEqual(incognito.refusedLiveFolderRequests, 2)
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/feed.xml"), 0)
        }

        try await scenario("LiveFoldersSmokeE2ETests.testCardIsLaidOutAndRejectsBadAddressesInLightAndDark") {
            for style in ["Light", "Dark"] {
                let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", style])
                let browser = try browser
                browser.run(.newLiveFolder)
                let shown = await waitUntil { self.driver.findView(identifier: "aere.liveFolderCard", in: window) != nil }
                XCTAssertTrue(shown)
                let card = try XCTUnwrap(driver.findView(identifier: "aere.liveFolderCard", in: window) as? LiveFolderCard)
                window.layoutIfNeeded()
                card.layoutSubtreeIfNeeded()
                XCTAssertTrue(card.urlBox.frame.maxX <= card.bounds.width && card.createButton.frame.maxX <= card.bounds.width)
                XCTAssertTrue(card.createButton.frame.maxY <= card.bounds.height, "The button is inside the card")
                XCTAssertGreaterThan(card.urlBox.frame.height, 30)

                // Empty, then not a web address: the card stays and says why; nothing is created.
                XCTAssertTrue(driver.pressElement(identifier: "aere.liveFolderCreateButton", in: window))
                XCTAssertFalse(card.errorLabel.isHidden)
                card.urlBox.field.stringValue = "ftp://example.com/feed"
                XCTAssertTrue(driver.pressElement(identifier: "aere.liveFolderCreateButton", in: window))
                XCTAssertTrue(card.errorLabel.stringValue.contains("web address"), card.errorLabel.stringValue)
                window.contentView?.layoutSubtreeIfNeeded()
                XCTAssertTrue(card.errorLabel.frame.maxY <= card.createButton.frame.minY, "The error sits above the button")
                XCTAssertTrue(card.createButton.frame.maxY <= card.bounds.height, "The card grew with the error")
                XCTAssertTrue(try workspace.liveFolders.folders.isEmpty)
                saveSnapshot(of: card, "m14-live-folder-card-\(style.lowercased())")
                XCTAssertTrue(card.cancelButton.frame.minX >= 0 && card.cancelButton.frame.maxX < card.createButton.frame.minX)
                XCTAssertTrue(driver.pressElement(identifier: "aere.liveFolderCancelButton", in: window))
                let gone = await waitUntil { self.driver.findView(identifier: "aere.liveFolderCard", in: window) == nil }
                XCTAssertTrue(gone)
            }
        }

        try await scenario("LiveFoldersSmokeE2ETests.testStoredSchemaHasTheLiveFolderTablesWithCascades") {
            let storage = UUID()
            _ = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            let feed = serve(FixtureFeed(), at: "/feed.xml")
            feed.set(stories(3))
            let workspace = try workspace
            let folder = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, in: try browser.currentSpace))
            let filled = await waitUntil { workspace.liveFolders.unreadCount(in: folder.id) == 3 }
            XCTAssertTrue(filled)
            let file = AereAppController.shared.launchOptions.databaseURL
            try XCTUnwrap(AereAppController.shared.store).flush()
            teardownSession(removeStorage: false)

            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
            func scalar(_ sql: String) -> Int {
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, sqlite3_step(statement) == SQLITE_ROW else { return -1 }
                return Int(sqlite3_column_int(statement, 0))
            }
            XCTAssertEqual(scalar("SELECT count(*) FROM sqlite_master WHERE name IN ('live_folders', 'live_folder_items')"), 2)
            XCTAssertEqual(scalar("PRAGMA user_version"), AereStore.schemaVersion)
            XCTAssertEqual(scalar("SELECT count(*) FROM live_folders"), 1)
            XCTAssertEqual(scalar("SELECT count(*) FROM live_folder_items"), 3)
            // Foreign keys are enforced on this connection only if asked; the cascade is part of the schema, so check it.
            XCTAssertEqual(sqlite3_exec(db, "PRAGMA foreign_keys = ON; DELETE FROM sidebar_items WHERE id = '\(folder.id.uuidString)'", nil, nil, nil), SQLITE_OK)
            XCTAssertEqual(scalar("SELECT count(*) FROM live_folders"), 0, "A folder's settings go with its sidebar row")
            XCTAssertEqual(scalar("SELECT count(*) FROM live_folder_items"), 0, "So do its items' rows")
            sqlite3_close(db)
            startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        }

    }

}
