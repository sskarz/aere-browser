@testable import Aere_Browser
import AppKit
import XCTest

/// Clear Browsing Data with the browsing history: ⇧⌘T, and an Undo still on screen, don't bring back a page closed in the time
/// that was cleared. Notes and Sketchbooks are no browsing history. The real `WindowTabs`, `Workspace` and database.
final class ClearClosedPagesUnitTests: WindowTabsTestCase {
    override func setUp() async throws {
        try await super.setUp()
        ItemUndo.seconds = 1000
    }

    override func tearDownWithError() throws {
        ItemUndo.seconds = ItemUndo.standardSeconds
        try super.tearDownWithError()
    }

    private func clear(_ profileID: UUID? = nil, since: Date? = nil, history: Bool = true) async {
        await workspace.clearBrowsingData(profileID: profileID ?? home.profileID, since: since, history: history, siteData: !history, cache: !history)
    }

    /// ⇧⌘T until nothing comes back: the addresses that did, newest first.
    private func reopenAll(in window: FakeWindow? = nil) async -> [String] {
        let tabs = (window ?? self.window).tabs
        var urls: [String] = []
        while !tabs.closedItems.isEmpty {
            let before = Set(workspace.items.keys), count = tabs.closedItems.count
            tabs.reopenClosed()
            await tabs.waitForReopens()
            let back = workspace.items.values.filter { !before.contains($0.id) }
            urls += back.compactMap { ($0.tab?.state.url ?? $0.url)?.lastPathComponent }
            if tabs.closedItems.count == count { break }
        }
        return urls
    }

    private func pinnedTab(_ number: Int) -> UUID {
        let id = open(number)
        workspace.pin(id)
        return id
    }

    func testClosedPagesAreGoneOnlyWhenTheHistoryIsCleared() async throws {
        let pinned = pinnedTab(3), folder = workspace.newFolder(in: home, parentID: nil, containing: pinnedTab(4)).id
        window.close(open(1))
        window.tabs.archive(open(2))
        XCTAssertNotNil(window.tabs.delete(pinned))
        XCTAssertNotNil(window.tabs.delete(folder))
        XCTAssertEqual(window.tabs.closedItems.count, 4)
        await clear(history: false)
        XCTAssertEqual(window.tabs.closedItems.count, 4, "cookies and cached files only")
        await clear()
        XCTAssertTrue(window.tabs.closedItems.isEmpty)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertTrue(workspace.items.isEmpty)
        window.close(open(5))
        let back = await reopenAll()
        XCTAssertEqual(back, ["5"], "one closed after the clear")
    }

    func testARangeTakesWhatWasClosedInIt() async throws {
        window.close(open(1))
        let since = Date()
        window.close(open(2))
        XCTAssertNotNil(window.tabs.delete(pinnedTab(3)))
        await clear(since: since)
        let back = await reopenAll()
        XCTAssertEqual(back, ["1"])

        var stack = ClosedItemsStack()
        for minutes in [90, 59, 10] { stack.push(.tab(url: URL(string: "https://site.example/\(minutes)")!), profileID: home.profileID, at: Date().addingTimeInterval(-60 * Double(minutes))) }
        stack.clear(profileID: home.profileID, since: Workspace.ClearRange.lastHour.since())
        XCTAssertEqual(stack.tabURLs.map(\.lastPathComponent), ["90"])
    }

    /// Every window, and only the profile that was cleared, also in a window that showed both.
    func testOnlyTheClearedProfileInEveryWindow() async throws {
        // (`home` is the Space last shown.)
        let personal = home.profileID, second = FakeWindow(workspace: workspace)
        let work = try workspace.createProfileWithSpace(name: "Work").space
        window.close(open(1))
        second.close(open(2))
        window.switchToSpace(work.id)
        window.close(open(3, in: work))
        await clear(personal)
        XCTAssertTrue(second.tabs.closedItems.isEmpty)
        let back = await reopenAll()
        XCTAssertEqual(back, ["3"])
        window.close(open(4, in: work))
        await clear(work.profileID)
        XCTAssertTrue(window.tabs.closedItems.isEmpty)
    }

    /// Both panes of a Split View, closed one after the other.
    func testASplitView() async throws {
        let left = open(1), right = open(2)
        window.select(left)
        _ = try workspace.addToSplit(right, joining: left, in: home, at: nil, layout: SplitLayout.allCases[0])
        window.close(right)
        window.close(left)
        XCTAssertEqual(window.tabs.closedItems.count, 2)
        await clear()
        XCTAssertTrue(window.tabs.closedItems.isEmpty)
    }

    func testNotesAndSketchbooksCanStillBeReopened() async throws {
        let note = try XCTUnwrap(workspace.newNote(in: home)).id, sketchbook = workspace.newEasel(in: home).id
        window.close(note)
        window.close(sketchbook)
        await clear()
        window.tabs.reopenClosed()
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertNotNil(workspace.items[note])
        XCTAssertNotNil(workspace.items[sketchbook])
    }

    /// A deleted folder with pages and a note in it comes back with the note alone.
    func testADeletedFolderKeepsItsNotes() async throws {
        let note = try XCTUnwrap(workspace.newNote(in: home)).id, page = pinnedTab(1)
        workspace.pin(note)
        let outer = workspace.newFolder(in: home, parentID: nil, containing: page).id
        let inner = workspace.newFolder(in: home, parentID: outer, containing: note).id, empty = workspace.newFolder(in: home, parentID: outer, containing: nil).id
        let deleted = try XCTUnwrap(window.tabs.delete(outer))
        XCTAssertEqual(deleted.rows.count, 5)
        await clear()
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(Set(workspace.items.keys), [outer, inner, note])
        XCTAssertEqual(workspace.items[note]?.parentID, inner)
        XCTAssertNil(workspace.items[empty])
    }

    // MARK: Clearing beats Undo

    func testUndoBringsNoPageBackThatWasClearedSince() async throws {
        let before = try XCTUnwrap(window.tabs.delete(pinnedTab(1)))
        let since = Date()
        let inRange = try XCTUnwrap(window.tabs.delete(pinnedTab(2)))
        await clear(since: since)
        var isBack = await window.tabs.undoDelete(inRange)
        XCTAssertFalse(isBack)
        XCTAssertNil(workspace.items[inRange.id])
        isBack = await window.tabs.undoDelete(before)
        XCTAssertTrue(isBack, "deleted before the range")
        let after = try XCTUnwrap(window.tabs.delete(pinnedTab(3)))
        isBack = await window.tabs.undoDelete(after)
        XCTAssertTrue(isBack, "deleted after the clear")
    }

    /// The history is cleared while a restore waits for the database: right after `takes`-th row left the archive.
    private func clearWhileTheArchiveIsRead(at takes: Int = 1) {
        var count = 0
        workspace.archivedTabWasTaken = { [unowned self] in
            count += 1
            if count == takes { await clear() }
        }
    }

    /// What Tabs put away holds of `id`, all of it (and it stays there).
    private func putAway(_ id: UUID) async -> ArchivedTabRecord? {
        guard let record = await store.takeArchivedTab(id) else { return nil }
        store.archive(record)
        return record
    }

    /// Undo was pressed and waits for the database when the history is cleared: nothing comes back, not even through the way
    /// back for a tab whose Space is gone, and Tabs put away keeps it as it was.
    func testAClearWhileUndoReadsTheDatabaseKeepsThePageAway() async throws {
        for takes in [1, 2] {
            let space = try workspace.createSpace(name: "Other \(takes)", theme: SpaceTheme.allCases[0], profileID: home.profileID)
            let id = open(takes, in: space)
            workspace.pin(id)
            let deleted = try XCTUnwrap(window.tabs.delete(id))
            let before = await putAway(id)
            XCTAssertNotNil(before)
            // The second time its Space is gone: the first take is Undo's own, the second the one for the Space in front.
            if takes == 2 { try workspace.deleteSpace(space.id) }
            clearWhileTheArchiveIsRead(at: takes)
            let isBack = await window.tabs.undoDelete(deleted)
            XCTAssertFalse(isBack, "take \(takes)")
            XCTAssertNil(workspace.items[id], "take \(takes)")
            let after = await putAway(id)
            XCTAssertEqual(after, before, "take \(takes): unchanged in Tabs put away")
            let note = await window.tabs.clearedNote(on: deleted, isBack: false)
            XCTAssertEqual(note, "The history was cleared, so “\(deleted.title)” stays in Tabs put away.")
        }
    }

    /// ⇧⌘T waits for the database to take a tab out of Tabs put away when the history is cleared.
    func testAClearWhileReopenReadsTheDatabaseKeepsAnArchivedTabPutAway() async throws {
        let id = open(1)
        window.tabs.archive(id)
        let before = await putAway(id)
        XCTAssertNotNil(before)
        clearWhileTheArchiveIsRead()
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertNil(workspace.items[id])
        let after = await putAway(id)
        XCTAssertEqual(after, before)
    }

    /// (Review) ⇧⌘T waits for the database when the history is cleared, and then a tab is closed and a Today folder with a note
    /// deleted: ⇧⌘T goes on to those, and they weren't cleared. The clear doesn't reach what was closed after it.
    func testWhatIsClosedAfterAClearThatAReopenWaitedThroughIsKept() async throws {
        let putAway = open(1)
        window.tabs.archive(putAway)
        let note = try XCTUnwrap(workspace.newNote(in: home)).id, page = open(2)
        let folder = workspace.newTodayFolder(in: home, containing: page).id
        workspace.move(note, to: .today, parentID: folder, index: nil, in: home)
        var closed = (tab: UUID(), folder: nil as DeletedItem?)
        var count = 0
        workspace.archivedTabWasTaken = { [unowned self] in
            count += 1
            guard count == 1 else { return }
            await clear()
            closed.tab = open(3)
            window.close(closed.tab)
            closed.folder = window.tabs.delete(folder)
        }
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertNil(workspace.items[putAway], "cleared")
        XCTAssertNotNil(closed.folder)
        XCTAssertEqual(workspace.items[page]?.parentID, folder, "the folder is back whole, with its Today tab")
        XCTAssertEqual(workspace.items[note]?.parentID, folder)
        let back = await reopenAll()
        XCTAssertEqual(back, ["3"], "the tab closed after the clear")

        // A tab alone: ⇧⌘T goes on to it and brings it back, instead of dropping it as cleared.
        let again = open(4)
        window.tabs.archive(again)
        count = 0
        var later = UUID()
        workspace.archivedTabWasTaken = { [unowned self] in
            count += 1
            guard count == 1 else { return }
            await clear()
            later = open(5)
            window.close(later)
        }
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertNil(workspace.items[again])
        XCTAssertEqual(workspace.todayItems(in: home).compactMap { ($0.tab?.state.url ?? $0.url)?.lastPathComponent }.filter { $0 == "5" }, ["5"])
        XCTAssertTrue(window.tabs.closedItems.isEmpty)
    }

    /// A folder with a page and a note, Undo waiting for the database when the history is cleared: the folder comes back with
    /// its note, the pinned tab stays in Tabs put away.
    func testAMixedFolderCaughtByAClearComesBackWithItsNotes() async throws {
        let note = try XCTUnwrap(workspace.newNote(in: home)).id, page = pinnedTab(1)
        workspace.pin(note)
        let folder = workspace.newFolder(in: home, parentID: nil, containing: page).id
        workspace.move(note, to: .pinned, parentID: folder, index: nil, in: home)
        let deleted = try XCTUnwrap(window.tabs.delete(folder))
        XCTAssertEqual(deleted.rows.count, 3)
        clearWhileTheArchiveIsRead()
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(Set(workspace.items.keys), [folder, note])
        XCTAssertEqual(workspace.items[note]?.parentID, folder)
        let kept = await putAway(page)
        XCTAssertNotNil(kept)
        let said = await window.tabs.clearedNote(on: deleted, isBack: true)
        XCTAssertEqual(said, "“\(deleted.title)” is back without its tabs: the history was cleared. Its pinned tabs are in Tabs put away.")
    }

    /// The same folder, cleared before ⇧⌘T.
    func testAMixedFolderThroughReopen() async throws {
        let note = try XCTUnwrap(workspace.newNote(in: home)).id, page = pinnedTab(1)
        workspace.pin(note)
        let folder = workspace.newFolder(in: home, parentID: nil, containing: page).id
        workspace.move(note, to: .pinned, parentID: folder, index: nil, in: home)
        XCTAssertNotNil(window.tabs.delete(folder))
        await clear()
        XCTAssertEqual(window.tabs.closedItems.count, 1)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertEqual(Set(workspace.items.keys), [folder, note])
        let kept = await putAway(page)
        XCTAssertNotNil(kept)
    }

    /// A Feed Folder with a note comes back with its feed and the note, without what was read in it and where its tabs had gone.
    func testAFeedFolderWithANote() async throws {
        let folder = workspace.newFolder(in: home, name: "News").id
        store.saveLiveFolder(LiveFolderRecord(folderID: folder, feedURL: "https://feeds.example/a.xml", etag: "\"1\"", lastModified: nil,
                                              lastRefreshAt: Date(), lastError: nil))
        try await relaunch()
        let feeds: LiveFolderModel = workspace.liveFolders
        feeds.shutDown()  // nothing is fetched
        let items = (1...2).map { ParsedFeedItem(guid: "story-\($0)", title: "Story \($0)", url: URL(string: "https://news.example/\($0)")!,
                                                 published: Date(timeIntervalSince1970: Double(1_000 - $0))) }
        feeds.apply(.updated(ParsedFeed(items: items, title: nil, skipped: 0), etag: "\"2\"", lastModified: nil), to: folder)
        let rows = feeds.liveItemIDs(in: folder)
        XCTAssertEqual(rows.count, 2)
        feeds.markRead(rows[0])
        let note = try XCTUnwrap(workspace.newNote(in: home)).id
        workspace.pin(note)
        workspace.move(note, to: .pinned, parentID: folder, index: nil, in: home)
        let deleted = try XCTUnwrap(window.tabs.delete(folder))
        XCTAssertEqual(deleted.feeds.first?.rows.count, 2)
        await clear()
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[note]?.parentID, folder)
        XCTAssertEqual(feeds.folders[folder]?.feedURL.absoluteString, "https://feeds.example/a.xml", "the feed stays")
        XCTAssertNil(feeds.folders[folder]?.lastRefreshAt, "it asks for its items again")
        XCTAssertEqual(feeds.liveItemIDs(in: folder), [])
        for row in rows { XCTAssertNil(workspace.items[row]) }
        let stored = await store.storedLiveFolders()
        XCTAssertEqual(stored.items.filter { $0.folderID == folder }, [], "nothing read in it")
        XCTAssertEqual(stored.folders.first { $0.folderID == folder }?.etag, nil)
    }

    /// (Review) A page is in the history of the profile it was closed in: its Space moving to another profile since doesn't
    /// change whose clearing takes it.
    func testThePageIsInTheHistoryOfTheProfileItWasClosedIn() async throws {
        let personal = home.profileID
        let work = try workspace.createProfileWithSpace(name: "Work")
        let space = try workspace.createSpace(name: "Moves", theme: SpaceTheme.allCases[0], profileID: personal)
        let id = open(1, in: space)
        workspace.pin(id)
        let deleted = try XCTUnwrap(window.tabs.delete(id))
        try workspace.updateSpace(space.id, name: "Moves", theme: SpaceTheme.allCases[0], profileID: work.profile.id)
        await clear(work.profile.id)
        XCTAssertEqual(workspace.afterClearing(deleted), deleted, "Work's clearing")
        await clear(personal)
        XCTAssertNil(workspace.afterClearing(deleted), "Personal's clearing")
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertFalse(isBack)
    }

    /// The list is in memory only. What was deleted is in the database until it is restored or expires.
    func testNothingComesBackAfterARelaunch() async throws {
        window.close(open(1))
        let pinned = try XCTUnwrap(window.tabs.delete(pinnedTab(2)))
        await clear()
        try await relaunch()
        XCTAssertTrue(window.tabs.closedItems.isEmpty)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertTrue(workspace.items.isEmpty)
        let putAway = await workspace.archivedTabs(for: home.profileID)
        XCTAssertEqual(putAway.map(\.id), [pinned.id], "Tabs put away isn't browsing history: it stays, as before")
    }

    func testTheCardsWordsFit() throws {
        let card = ClearBrowsingDataCard(showsAgentActivity: true)
        card.frame = NSRect(origin: .zero, size: card.preferredSize(maxWidth: 360))
        card.layoutSubtreeIfNeeded()
        let labels = card.subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(labels.contains { $0.stringValue.contains("closed tabs") })
        for label in labels where label.frame.height == 16 { XCTAssertLessThanOrEqual(ceil(label.fittingSize.width), label.frame.width, label.stringValue) }
    }
}
