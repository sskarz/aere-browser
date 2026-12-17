@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: an item of a feed that comes back after it was closed, and a deleted Feed Folder that comes back without its
/// feed. The real `Workspace`, model and database; the feed is handed over, nothing is fetched.
final class LiveFolderUndoUnitTests: WindowTabsTestCase {
    private var feeds: LiveFolderModel { workspace.liveFolders }

    /// A folder whose feed was read just now, so nothing asks the network.
    private func makeFeedFolder() async throws -> UUID {
        let folder = workspace.newFolder(in: home, name: "News").id
        store.saveLiveFolder(LiveFolderRecord(folderID: folder, feedURL: "https://feeds.example/a.xml", etag: "\"1\"", lastModified: nil,
                                              lastRefreshAt: Date(), lastError: nil))
        try await relaunch()
        return folder
    }

    private func answer(_ numbers: ClosedRange<Int>, to folder: UUID) {
        let items = numbers.map { ParsedFeedItem(guid: "story-\($0)", title: "Story \($0)", url: URL(string: "https://news.example/\($0)")!,
                                                 published: Date(timeIntervalSince1970: Double(1_000 - $0))) }
        feeds.apply(.updated(ParsedFeed(items: items, title: nil, skipped: 0), etag: "\"2\"", lastModified: nil), to: folder)
    }

    private func titles(_ folder: UUID) -> [String] { feeds.liveItemIDs(in: folder).compactMap { workspace.items[$0]?.title } }

    private func row(_ title: String) throws -> UUID { try XCTUnwrap(workspace.items.values.first { $0.title == title }).id }

    func testADeletedItemStaysAwayAndUndoBringsItBack() async throws {
        let folder = try await makeFeedFolder()
        answer(1...3, to: folder)
        let second = try row("Story 2")
        feeds.markRead(second)
        let deleted = try XCTUnwrap(window.tabs.delete(second))
        answer(1...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 1", "Story 3"])

        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertTrue(feeds.isLiveItem(second), "it is the feed's row again")
        XCTAssertFalse(feeds.isUnread(second), "and still read")
        answer(1...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 1", "Story 2", "Story 3"], "once, in its place")
        let key = await store.storedMeta("feed_dismissed_\(folder.uuidString)")
        XCTAssertNil(key)
    }

    func testItStaysAwayAfterARelaunch() async throws {
        let folder = try await makeFeedFolder()
        answer(1...3, to: folder)
        _ = window.tabs.delete(try row("Story 1"))
        try await relaunch()
        answer(1...4, to: folder)
        XCTAssertEqual(titles(folder), ["Story 2", "Story 3", "Story 4"])
    }

    /// Moved out to Today and closed there: it is closed too.
    func testAnItemTakenOutAndClosedStaysAway() async throws {
        let folder = try await makeFeedFolder()
        answer(1...3, to: folder)
        let first = try row("Story 1")
        workspace.unpin(first, to: home)
        answer(1...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 2", "Story 3"])
        window.tabs.close(first)
        XCTAssertNil(workspace.items[first])
        answer(1...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 2", "Story 3"])
    }

    /// "story-1" of another feed is another story. Until the new address answers nothing is forgotten: it may be a typo.
    func testAnotherFeedStartsFresh() async throws {
        let folder = try await makeFeedFolder()
        feeds.shutDown()  // a new address is asked at once: not from here
        answer(1...3, to: folder)
        let opened = try row("Story 2"), closed = try row("Story 1")
        feeds.markRead(opened)
        let deleted = try XCTUnwrap(window.tabs.delete(closed))
        let old = try XCTUnwrap(feeds.folders[folder]?.feedURL), new = URL(string: "https://other.example/b.xml")!
        XCTAssertTrue(feeds.setSource(folder, to: new))
        feeds.apply(.failed("No answer"), to: folder)
        XCTAssertTrue(feeds.setSource(folder, to: old))
        answer(1...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 2", "Story 3"], "back to the first address: nothing changed")
        XCTAssertFalse(feeds.isUnread(opened))

        XCTAssertTrue(feeds.setSource(folder, to: new))
        let items = (1...2).map { ParsedFeedItem(guid: "story-\($0)", title: "Other \($0)", url: URL(string: "https://other.example/\($0)")!,
                                                 published: Date(timeIntervalSince1970: Double(2_000 - $0))) }
        feeds.apply(.updated(ParsedFeed(items: items, title: nil, skipped: 0), etag: nil, lastModified: nil), to: folder)
        XCTAssertEqual(titles(folder), ["Other 1", "Other 2", "Story 2"], "the closed one hides nothing, the opened one stays itself")
        XCTAssertEqual(feeds.unreadCount(in: folder), 2)
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[closed]?.title, "Story 1")
        try await relaunch()
        feeds.apply(.updated(ParsedFeed(items: items, title: nil, skipped: 0), etag: nil, lastModified: nil), to: folder)
        XCTAssertEqual(Set(titles(folder)), ["Other 1", "Other 2", "Story 2"])
    }

    /// Aere quits before the new address answered: at the next launch the rows are still known to be the old feed's.
    func testAnotherFeedStartsFreshAlsoAfterAQuit() async throws {
        let folder = try await makeFeedFolder()
        feeds.shutDown()
        answer(1...3, to: folder)
        feeds.markRead(try row("Story 2"))
        _ = window.tabs.delete(try row("Story 1"))
        let old = try XCTUnwrap(feeds.folders[folder]?.feedURL)
        XCTAssertTrue(feeds.setSource(folder, to: try XCTUnwrap(URL(string: "https://other.example/b.xml"))))
        try await relaunch()
        feeds.shutDown()
        XCTAssertEqual(feeds.folders[folder]?.rowsFrom, old)
        answer(1...2, to: folder)
        XCTAssertEqual(Set(titles(folder)), ["Story 1", "Story 2"])
        XCTAssertEqual(titles(folder).count, 3, "both stories of the new feed, and the opened one of the old")
        XCTAssertEqual(feeds.unreadCount(in: folder), 2)
        var key = await store.storedMeta("feed_rows_from_\(folder.uuidString)")
        XCTAssertNil(key, "it answered")

        // A deleted folder leaves nothing of it.
        XCTAssertTrue(feeds.setSource(folder, to: old))
        key = await store.storedMeta("feed_rows_from_\(folder.uuidString)")
        XCTAssertNotNil(key)
        _ = window.tabs.delete(folder)
        key = await store.storedMeta("feed_rows_from_\(folder.uuidString)")
        XCTAssertNil(key)
    }

    /// The same repository's pull requests by another filter: what was closed stays closed.
    func testAnotherFilterOfTheSameRepositoryKeepsWhatWasClosed() async throws {
        let folder = try await makeFeedFolder()
        feeds.shutDown()
        func source(_ text: String) throws -> URL { try XCTUnwrap(URL(string: text)) }
        XCTAssertTrue(feeds.setSource(folder, to: try source("aere-github:apple/swift?state=open")))
        answer(1...2, to: folder)
        _ = window.tabs.delete(try row("Story 1"))
        XCTAssertTrue(feeds.setSource(folder, to: try source("aere-github:Apple/swift?state=assigned")))
        answer(1...2, to: folder)
        XCTAssertEqual(titles(folder), ["Story 2"])
        XCTAssertTrue(feeds.setSource(folder, to: try source("aere-github:apple/swift-nio?state=open")))
        answer(1...2, to: folder)
        XCTAssertEqual(Set(titles(folder)), ["Story 1", "Story 2"])
    }

    /// What left the feed goes by itself: that is no closing, and it may come again.
    func testAnItemThatLeftTheFeedMayReturn() async throws {
        let folder = try await makeFeedFolder()
        answer(1...3, to: folder)
        answer(2...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 2", "Story 3"])
        answer(1...3, to: folder)
        XCTAssertEqual(titles(folder), ["Story 1", "Story 2", "Story 3"])
    }

    func testOnlyTheNewestClosedOnesAreRemembered() async throws {
        let folder = try await makeFeedFolder()
        for start in stride(from: 1, through: 230, by: 25) {
            answer(start...(start + 24), to: folder)
            for id in feeds.liveItemIDs(in: folder) { _ = window.tabs.delete(id) }
        }
        XCTAssertEqual(feeds.folders[folder]?.dismissed.count, LiveFolderPolicy.maxDismissed)
        answer(226...250, to: folder)
        XCTAssertEqual(titles(folder), [])
    }

    func testUndoOfDeleteFolderBringsTheFeedBack() async throws {
        let folder = try await makeFeedFolder()
        answer(1...4, to: folder)
        let ids = feeds.liveItemIDs(in: folder)
        feeds.markRead(ids[0])
        _ = window.tabs.delete(ids[3])
        let mine = open(9)
        workspace.pin(mine)
        workspace.move(mine, to: .pinned, parentID: folder, index: nil, in: home)

        let deleted = try XCTUnwrap(window.tabs.delete(folder))
        XCTAssertTrue(feeds.folders.isEmpty)
        XCTAssertNil(workspace.items[ids[0]])
        let gone = await store.storedLiveFolders()
        XCTAssertTrue(gone.folders.isEmpty && gone.items.isEmpty)

        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        func check(_ when: String) {
            XCTAssertTrue(feeds.isLiveFolder(folder), when)
            XCTAssertEqual(feeds.status(for: folder)?.feedURL.absoluteString, "https://feeds.example/a.xml", when)
            XCTAssertEqual(feeds.folders[folder]?.etag, "\"2\"", when)
            XCTAssertEqual(feeds.liveItemIDs(in: folder), Array(ids[..<3]), when)
            XCTAssertEqual(feeds.unreadCount(in: folder), 2, when)
            XCTAssertEqual(workspace.items[mine]?.parentID, folder, when)
        }
        check("after Undo")
        let key = await store.storedMeta("feed_dismissed_\(folder.uuidString)")
        XCTAssertNotNil(key, "written again")
        answer(1...4, to: folder)
        check("after a refresh")
        try await relaunch()
        check("after a relaunch")
        answer(1...4, to: folder)
        XCTAssertEqual(titles(folder), ["Story 1", "Story 2", "Story 3"], "the one closed before stays away")
    }

    /// The feed goes with the folder it is in.
    func testUndoOfAnOuterFolderBringsTheFeedBack() async throws {
        let folder = try await makeFeedFolder()
        answer(1...2, to: folder)
        let outer = workspace.newFolder(in: home, name: "Reading").id
        workspace.move(folder, to: .pinned, parentID: outer, index: nil, in: home)
        let deleted = try XCTUnwrap(window.tabs.delete(outer))
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[folder]?.parentID, outer)
        XCTAssertEqual(titles(folder), ["Story 1", "Story 2"])
    }
}
