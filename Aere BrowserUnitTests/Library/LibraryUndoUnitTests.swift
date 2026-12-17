@testable import Aere_Browser
import Foundation
import XCTest

/// Bug class: an Undo in the Library that brings back the row without what belongs to it, or too late, or not at all.
/// The real `Workspace` and database, without a window.
final class LibraryUndoUnitTests: WindowTabsTestCase {
    private var profileID: UUID { home.profileID }
    private let visited = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUp() async throws {
        try await super.setUp()
        ItemUndo.seconds = 1000
    }

    override func tearDownWithError() throws {
        ItemUndo.seconds = ItemUndo.standardSeconds
        try super.tearDownWithError()
    }

    // MARK: Tabs put away

    /// All of the profile's, not only what a drawer had read, and nothing else.
    func testClearPutAwayTabsTakesAllOfThisProfileAndNothingElse() async throws {
        let other = try workspace.createProfileWithSpace(name: "Work").profile
        func putAway(_ kind: String, in profile: UUID, _ title: String) -> UUID {
            let id = UUID()
            store.archive(ArchivedTabRecord(id: id, profileID: profile, spaceID: nil, url: "https://a.example/", title: title, interactionState: nil,
                                            archivedAt: Date(), lastActiveAt: Date(), kind: kind))
            return id
        }
        let listed = putAway("tab", in: profileID, "Listed"), deleted = putAway("tab", in: profileID, "Deleted just before")
        let read = await workspace.archivedTabs(for: profileID, limit: 1)
        XCTAssertEqual(read.count, 1, "a list that doesn't hold them all")
        workspace.deletions.beginTabsPutAway([deleted], in: nil)
        let late = putAway("tab", in: profileID, "Put away later")
        let note = putAway("note", in: profileID, "Note"), easel = putAway("easel", in: profileID, "Sketchbook")
        let others = putAway("tab", in: other.id, "Other profile's")

        var ids = await workspace.clearTabsPutAway(for: profileID, in: nil) { true }
        XCTAssertEqual(Set(ids), [listed, late], "each delete has its own Undo")
        var left = await workspace.archivedTabs(for: profileID)
        XCTAssertEqual(Set(left.map(\.id)), [note, easel])
        XCTAssertTrue(workspace.deletions.cancel(ids))
        left = await workspace.archivedTabs(for: profileID)
        XCTAssertEqual(Set(left.map(\.id)), [note, easel, listed, late])

        ids = await workspace.clearTabsPutAway(for: profileID, in: nil) { true }
        workspace.deletions.finishAll()
        let stored = await store.archivedTabs(profileID: profileID), storedOthers = await store.archivedTabs(profileID: other.id)
        XCTAssertEqual(Set(stored.map(\.id)), [note, easel])
        XCTAssertEqual(storedOthers.map(\.id), [others])
        ids = await workspace.clearTabsPutAway(for: profileID, in: nil) { true }
        XCTAssertEqual(ids, [])
    }

    /// The archive is read first: the window may have closed, or the profile gone, when the answer comes.
    func testClearPutAwayTabsNeedsAWindowForItsUndo() async throws {
        let work = try workspace.createProfileWithSpace(name: "Work").profile
        func putAway(in profile: UUID) -> UUID {
            let id = UUID()
            store.archive(ArchivedTabRecord(id: id, profileID: profile, spaceID: nil, url: "https://a.example/", title: "Tab", interactionState: nil,
                                            archivedAt: Date(), lastActiveAt: Date(), kind: "tab"))
            return id
        }
        let tab = putAway(in: profileID), workTab = putAway(in: work.id)
        let gate = DispatchSemaphore(value: 0)
        var isOpen = true, hasAsked = false
        store.write("hold") { _ in gate.wait() }
        let clearing = Task {
            hasAsked = true
            return await self.workspace.clearTabsPutAway(for: self.profileID, in: nil) { isOpen }
        }
        let isReading = await waitUntil { hasAsked }
        isOpen = false
        gate.signal()
        XCTAssertTrue(isReading)
        let cleared = await clearing.value
        // (It is asked once the archive was read, so the profile goes right then.)
        let clearedWork = await workspace.clearTabsPutAway(for: work.id, in: nil) {
            (try? self.workspace.deleteProfile(work.id)) != nil
        }
        XCTAssertEqual(cleared, [], "nobody could undo it")
        XCTAssertEqual(clearedWork, [], "its profile is gone")
        XCTAssertFalse(workspace.deletions.isPending(tab) || workspace.deletions.isPending(workTab))
        let left = await workspace.archivedTabs(for: profileID)
        XCTAssertEqual(left.map(\.id), [tab])
    }

    // MARK: Reading List

    /// Added again while its Undo runs out: the timer ends just as the add reads the list.
    func testAPageAddedAgainOutlivesItsUndo() async throws {
        ReadingList.workspaceForTests = workspace
        defer { ReadingList.resetForTests() }
        let id = UUID(), url = try XCTUnwrap(URL(string: "https://a.example/story"))
        let copy = ReadingListArchiveStore.relativePath(profileID: profileID, id: id)
        _ = await ReadingList.archives.write(Data("copy".utf8), profileID: profileID, id: id, maxItemBytes: 1_000, maxTotalBytes: 1_000_000)
        defer { ReadingList.archives.removeProfile(profileID) }
        let record = ReadingListRecord(id: id, profileID: profileID, url: url.absoluteString, title: "Story", excerpt: "It begins", addedAt: visited,
                                       readAt: nil, archivePath: copy)
        store.saveReadingListItem(record)

        // Removed before the add, or while an earlier add of the page still runs (that one can't know).
        for isAddRunning in [false, true] {
            let name = isAddRunning ? "removed while an add runs" : "removed before the add"
            let gate = DispatchSemaphore(value: 0)
            if !isAddRunning { ReadingList.remove(record, from: workspace, in: nil) }
            store.write("hold") { _ in gate.wait() }
            let adding = Task { await ReadingList.add(url: url, title: "Story", profileID: self.profileID, tab: nil, in: nil) }
            let hasStarted = await waitUntil { !ReadingList.addsInFlight.isEmpty }
            if isAddRunning {
                ReadingList.remove(record, from: workspace, in: nil)
                _ = await ReadingList.add(url: url, title: "Story", profileID: profileID, tab: nil, in: nil)
            }
            workspace.deletions.finishAll()
            gate.signal()
            XCTAssertTrue(hasStarted, name)
            let added = await adding.value
            XCTAssertEqual(added?.id, id, name)
            let items = await store.readingListItems(profileID: profileID)
            XCTAssertEqual(items.map(\.id), [id], name)
            XCTAssertEqual(items.first?.excerpt, "It begins", name)
            let data = await ReadingList.archives.read(profileID: profileID, id: id, maxBytes: 1_000)
            XCTAssertEqual(data, Data("copy".utf8), "\(name): with its saved copy")
        }

        // Not added again: it goes with its copy when the Undo is over.
        ReadingList.remove(record, from: workspace, in: nil)
        workspace.deletions.finishAll()
        let left = await store.readingListItems(profileID: profileID)
        XCTAssertTrue(left.isEmpty)
        let gone = await ReadingList.archives.read(profileID: profileID, id: id, maxBytes: 1_000)
        XCTAssertNil(gone)
    }

    /// The Undo ended while an add from before it still runs: the next add isn't taken for the same one.
    func testAPageAddedAgainAfterItsUndoIsKeptWhileAnEarlierAddRuns() async throws {
        ReadingList.workspaceForTests = workspace
        defer { ReadingList.resetForTests() }
        let url = try XCTUnwrap(URL(string: "https://a.example/story"))
        let record = ReadingListRecord(id: UUID(), profileID: profileID, url: url.absoluteString, title: "Story", excerpt: "", addedAt: visited,
                                       readAt: nil, archivePath: nil)
        store.saveReadingListItem(record)
        let gate = DispatchSemaphore(value: 0)
        store.write("hold") { _ in gate.wait() }
        let earlier = Task { await ReadingList.add(url: url, title: "Story", profileID: self.profileID, tab: nil, in: nil) }
        let hasStarted = await waitUntil { !ReadingList.addsInFlight.isEmpty }
        let first = ReadingList.addsInFlight
        ReadingList.remove(record, from: workspace, in: nil)
        workspace.deletions.finishAll()
        let again = Task { await ReadingList.add(url: url, title: "Story again", profileID: self.profileID, tab: nil, in: nil) }
        let hasStartedAgain = await waitUntil { !ReadingList.addsInFlight.isEmpty && ReadingList.addsInFlight != first }
        gate.signal()
        XCTAssertTrue(hasStarted)
        XCTAssertTrue(hasStartedAgain, "its own add")
        let ended = await earlier.value, added = await again.value
        XCTAssertNil(ended, "deleted meanwhile")
        XCTAssertNotNil(added)
        let items = await store.readingListItems(profileID: profileID)
        XCTAssertEqual(items.map(\.id), [added?.id])
        XCTAssertEqual(items.map(\.title), ["Story again"])
        XCTAssertTrue(ReadingList.addsInFlight.isEmpty)
    }

    /// "Remove Reading List items after reading": what is added again stays when the tab it was opened in closes, during the add or after.
    func testAPageAddedAgainStaysWhenItsTabCloses() async throws {
        ReadingList.workspaceForTests = workspace
        ReadingList.attach(workspace)
        AereSettings.shared.setReadingListRemovesAfterReading(true)
        defer {
            AereSettings.shared.setReadingListRemovesAfterReading(false)
            ReadingList.resetForTests()
        }
        for (number, when) in [(1, "never"), (2, "during"), (3, "after")] {
            let address = "https://site.example/\(number)", url = try XCTUnwrap(URL(string: address))
            let tab = open(number)
            let record = ReadingListRecord(id: UUID(), profileID: profileID, url: address, title: "Story", excerpt: "", addedAt: visited, readAt: visited,
                                           archivePath: nil)
            store.saveReadingListItem(record)
            ReadingList.watch(try XCTUnwrap(workspace.items[tab]?.tab), record: record, of: workspace, in: nil)
            if when != "never" {
                await ReadingList.add(url: url, title: "Story", profileID: profileID, in: nil) { _ in
                    if when == "during" { self.workspace.closeItem(tab) }
                    return nil
                }
            }
            if when != "during" { workspace.closeItem(tab) }
            XCTAssertNil(workspace.items[tab], when)
            let items = await store.readingListItems(profileID: profileID)
            XCTAssertEqual(items.contains { $0.id == record.id }, when != "never", "added again: \(when)")
        }
    }

    /// Added again, the tab it was opened in still shows the saved copy, the new one, when it can't reach the site.
    func testAPageAddedAgainStillShowsItsCopyOffline() async throws {
        ReadingList.workspaceForTests = workspace
        defer { ReadingList.resetForTests() }
        let personal = profileID
        defer { ReadingList.archives.removeProfile(personal) }
        let address = "https://site.example/1", url = try XCTUnwrap(URL(string: address)), id = open(1)
        let tab = try XCTUnwrap(workspace.items[id]?.tab)
        let record = ReadingListRecord(id: UUID(), profileID: profileID, url: address, title: "Story", excerpt: "", addedAt: visited, readAt: visited,
                                       archivePath: nil)
        store.saveReadingListItem(record)
        ReadingList.watch(tab, record: record, of: workspace, in: nil)
        await ReadingList.add(url: url, title: "Story", profileID: profileID, in: nil) { _ in
            .init(title: nil, excerpt: nil, archive: Data("copy".utf8))
        }
        let watch = try XCTUnwrap(ReadingList.watches[id])
        XCTAssertEqual(watch.record.archivePath, ReadingListArchiveStore.relativePath(profileID: profileID, id: record.id))
        tab.state.navigationFailure = NavigationFailure(title: "", message: "", failingURL: url, domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let isAsked = await waitUntil { watch.viewerShown }
        XCTAssertTrue(isAsked, "it asks for the copy")
    }

    /// Its copy would stay on disk with no row and no profile.
    func testADeletedProfileEndsItsAdds() async throws {
        ReadingList.workspaceForTests = workspace
        defer { ReadingList.resetForTests() }
        let work = try workspace.createProfileWithSpace(name: "Work").profile.id, personal = profileID
        defer { ReadingList.archives.removeProfile(personal) }
        let url = try XCTUnwrap(URL(string: "https://a.example/story"))
        let added = await ReadingList.add(url: url, title: "Story", profileID: work, in: nil) { _ in
            try? self.workspace.deleteProfile(work)
            return .init(title: nil, excerpt: nil, archive: Data("copy".utf8))
        }
        XCTAssertNil(workspace.profile(work))
        XCTAssertNil(added)
        ReadingList.archives.drain()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ReadingList.archives.folder(profileID: work).path))
        let other = await ReadingList.add(url: url, title: "Story", profileID: personal, in: nil) { _ in
            let doomed = try? self.workspace.createProfileWithSpace(name: "Third").profile.id
            if let doomed { try? self.workspace.deleteProfile(doomed) }
            return .init(title: nil, excerpt: nil, archive: Data("copy".utf8))
        }
        XCTAssertNotNil(other?.archivePath, "another profile's add goes on")
    }

    // MARK: History

    private func visit(_ address: String, _ title: String, at date: Date) -> URL {
        let url = URL(string: address)!
        store.recordVisit(profileID: profileID, url: url, title: title, at: date)
        return url
    }

    func testAPageOfHistoryComesBackWhole() async throws {
        let url = visit("https://a.example/bikes", "Bicycle lanes", at: visited.addingTimeInterval(-60))
        _ = visit("https://a.example/bikes", "Bicycle lanes", at: visited)
        _ = visit("https://b.example/", "Other", at: visited)
        store.upsertPageVector(profileID: profileID, url: url, model: "m", titleHash: 7, hasText: true, vector: Data([1, 2, 3, 4]))
        let before = await store.historyEntries(profileID: profileID).first { $0.url == url }

        let taken = await store.takeHistory(profileID: profileID, .page(url))
        XCTAssertEqual(taken.map(\.hit), [before])
        let left = await store.historyEntries(profileID: profileID)
        XCTAssertEqual(left.map(\.title), ["Other"])
        let found = await store.searchHistory(profileID: profileID, text: "bicycle")
        XCTAssertTrue(found.isEmpty)
        let vectors = await store.pageVectorCount()
        XCTAssertEqual(vectors, 0)

        store.restoreHistory(profileID: profileID, taken)
        let after = await store.historyEntries(profileID: profileID).first { $0.url == url }
        XCTAssertEqual(after, before, "title, visits, time and rank")
        let foundAgain = await store.searchHistory(profileID: profileID, text: "bicycle")
        XCTAssertEqual(foundAgain.map(\.url), [url], "search finds it again")
        let info = await store.pageVectorInfo(profileID: profileID, url: url)
        XCTAssertEqual(info, PageVectorInfo(model: "m", hasText: true, titleHash: 7))
    }

    func testASiteGoesWithItsSubdomainsAndComesBack() async throws {
        for address in ["https://example.com/1", "https://www.example.com/2", "https://notexample.com/", "https://example.org/"] {
            _ = visit(address, address, at: visited)
        }
        let taken = await store.takeHistory(profileID: profileID, .site("example.com"))
        XCTAssertEqual(taken.count, 2)
        store.restoreHistory(profileID: profileID, taken)
        let all = await store.historyCount()
        XCTAssertEqual(all, 4)
    }

    /// Visited again before Undo: one row with both.
    func testAPageVisitedAgainMeanwhileKeepsBoth() async throws {
        let url = visit("https://a.example/", "Old title", at: visited)
        let taken = await store.takeHistory(profileID: profileID, .page(url))
        _ = visit("https://a.example/", "", at: visited.addingTimeInterval(60))
        store.restoreHistory(profileID: profileID, taken)
        let entries = await store.historyEntries(profileID: profileID)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.title, "Old title")
        XCTAssertEqual(entries.first?.visitCount, 2)
        XCTAssertEqual(entries.first?.lastVisitAt, visited.addingTimeInterval(60))
    }

    // MARK: Clearing beats Undo

    private enum Clear: CaseIterable { case all, range, site }

    private func clear(_ clear: Clear) async {
        switch clear {
        case .all, .range:
            await workspace.clearBrowsingData(profileID: profileID, since: clear == .all ? nil : visited, history: true, siteData: false, cache: false)
        case .site: await workspace.forgetSite(host: "www.example.com", profileID: profileID)
        }
    }

    /// Two sites' pages, deleted page by page; `visited` and later is the range.
    private func deletedPages() -> [TakenPages] {
        [visit("https://www.example.com/new", "New", at: visited), visit("https://example.com/old", "Old", at: visited.addingTimeInterval(-60)),
         visit("https://b.example/new", "Other new", at: visited)].map { workspace.takeHistory(profileID: profileID, .page($0)) }
    }

    private func titlesLeft(after clear: Clear) -> Set<String> {
        switch clear {
        case .all: []
        case .range: ["Old"]
        case .site: ["Other new"]
        }
    }

    func testUndoDoesNotBringBackWhatWasClearedMeanwhile() async throws {
        for way in Clear.allCases {
            let deleted = deletedPages()
            for pages in deleted { await pages.arrive() }
            await clear(way)
            var restored = 0
            for pages in deleted where await workspace.putBack(pages) { restored += 1 }
            let left = await store.historyEntries(profileID: profileID)
            XCTAssertEqual(Set(left.map(\.title)), titlesLeft(after: way), "\(way)")
            XCTAssertEqual(restored, left.count, "\(way): the rest says that nothing is left")
            let found = await store.searchHistory(profileID: profileID, text: "new")
            XCTAssertEqual(found.count, way == .site ? 1 : 0, "\(way)")
            _ = await store.deleteHistory(profileID: profileID, since: nil)
        }
    }

    /// Undo is pressed, and then the clear, while the store is still taking the pages out.
    func testAClearReachesAnUndoThatStillWaitsForItsPages() async throws {
        for way in Clear.allCases {
            let gate = DispatchSemaphore(value: 0)
            let pages = [visit("https://www.example.com/new", "New", at: visited), visit("https://b.example/new", "Other new", at: visited)]
            store.write("hold") { _ in gate.wait() }
            let deleted = pages.map { workspace.takeHistory(profileID: profileID, .page($0)) }
            let undos = deleted.map { pages in Task { await self.workspace.putBack(pages) } }
            for _ in 0..<20 { await Task.yield() }
            let clearing = Task { await self.clear(way) }
            for _ in 0..<20 { await Task.yield() }
            gate.signal()
            await clearing.value
            var answers: [Bool] = []
            for undo in undos { answers.append(await undo.value) }
            XCTAssertEqual(answers, [false, way == .site], "\(way)")
            let left = await store.historyEntries(profileID: profileID)
            XCTAssertEqual(left.map(\.title), way == .site ? ["Other new"] : [], "\(way)")
            _ = await store.deleteHistory(profileID: profileID, since: nil)
        }
    }

    /// Sites on a shared domain are their own sites here too: for "Delete All from This Site", and for what clearing drops.
    func testASiteOnASharedDomainTakesNoNeighbourWithIt() async throws {
        let alice = visit("https://alice.github.io/", "Alice", at: visited), bob = visit("https://bob.github.io/", "Bob", at: visited)
        _ = visit("https://www.alice.github.io/", "Alice's other", at: visited)
        let site = workspace.takeHistory(profileID: profileID, .site(Workspace.site(ofHost: "www.alice.github.io")))
        await site.arrive()
        var left = await store.historyEntries(profileID: profileID)
        XCTAssertEqual(left.map(\.title), ["Bob"])
        _ = await workspace.putBack(site)

        let deleted = [alice, bob].map { workspace.takeHistory(profileID: profileID, .page($0)) }
        await workspace.forgetSite(host: "alice.github.io", profileID: profileID)
        var answers: [Bool] = []
        for pages in deleted { answers.append(await workspace.putBack(pages)) }
        XCTAssertEqual(answers, [false, true])
        left = await store.historyEntries(profileID: profileID)
        XCTAssertEqual(left.map(\.title), ["Bob"])
    }

    func testAnotherProfilesClearLeavesTheUndoAlone() async throws {
        let other = try workspace.createProfileWithSpace(name: "Work").profile
        let pages = workspace.takeHistory(profileID: profileID, .page(visit("https://a.example/", "Mine", at: visited)))
        await workspace.clearBrowsingData(profileID: other.id, since: nil, history: true, siteData: false, cache: false)
        let isBack = await workspace.putBack(pages)
        XCTAssertTrue(isBack)
        let again = await workspace.putBack(pages)
        XCTAssertFalse(again, "once")
        let count = await store.historyCount(profileID: profileID)
        XCTAssertEqual(count, 1)
    }

    /// Nothing but the toast keeps them.
    func testPagesGoWithTheirUndo() async throws {
        var pages: TakenPages? = workspace.takeHistory(profileID: profileID, .page(visit("https://a.example/", "Mine", at: visited)))
        await pages?.arrive()
        weak var kept = pages
        pages = nil
        let isGone = await waitUntil { kept == nil }
        XCTAssertTrue(isGone)
    }

    // MARK: Tabs put away

    private func putAway(_ count: Int) async -> [UUID] {
        let ids = (1...count).map { open($0) }
        ids.forEach { window.tabs.archive($0) }
        return ids
    }

    private func listed() async -> Set<UUID> { Set(await workspace.archivedTabs(for: profileID).map(\.id)) }

    func testTabsPutAwayLeaveTogetherAndComeBackTogether() async throws {
        let ids = await putAway(3)
        workspace.deletions.beginTabsPutAway(ids, in: nil)
        var now = await listed()
        XCTAssertEqual(now, [])
        let stored = await store.archivedTabs(profileID: profileID)
        XCTAssertEqual(stored.count, 3, "nothing is gone yet: a crash leaves them in the list")
        XCTAssertTrue(workspace.deletions.cancel(ids))
        now = await listed()
        XCTAssertEqual(now, Set(ids))
        XCTAssertFalse(workspace.deletions.cancel(ids))
    }

    /// One of them is restored another way: the rest still goes.
    func testOneBroughtBackLeavesTheBatch() async throws {
        let ids = await putAway(3)
        workspace.deletions.beginTabsPutAway(ids, in: nil)
        let restored = await workspace.restoreArchived(ids[0], into: home)
        XCTAssertNotNil(restored)
        workspace.deletions.finish(ids[1])
        XCTAssertFalse(workspace.deletions.isPending(ids[2]))
        XCTAssertNotNil(workspace.items[ids[0]])
        let stored = await store.archivedTabs(profileID: profileID)
        XCTAssertTrue(stored.isEmpty)
    }

    func testAQuitEndsTheUndo() async throws {
        let ids = await putAway(2)
        workspace.deletions.beginTabsPutAway([ids[0]], in: nil)
        try await relaunch()
        let now = await listed()
        XCTAssertEqual(now, [ids[1]])
    }

    func testASketchbookPutAwayCanBeRenamed() async throws {
        let sketchbook = workspace.newEasel(in: home).id
        window.tabs.close(sketchbook)
        XCTAssertNil(workspace.items[sketchbook])
        try workspace.renameEasel(sketchbook, to: "  Harbour  ")
        let archived = await workspace.archivedTabs(for: profileID)
        XCTAssertEqual(archived.map(\.title), ["Harbour"])
        let restored = await workspace.restoreArchived(sketchbook, into: home)
        XCTAssertEqual(restored?.title, "Harbour")
        let stored = await store.storedEasel(sketchbook)
        XCTAssertEqual(stored?.title, "Harbour")
    }

    // MARK: Captures, highlights

    func testACaptureIsRenamedInItsOwnFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("captures-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let captures = CaptureStore(root: root)
        let saved = captures.save(png: Data([1, 2, 3]), profileID: profileID, sourceURL: "https://a.example/", title: "A page", pixelWidth: 1,
                                  pixelHeight: 1, kind: .region, date: visited)
        captures.rename(profileID: profileID, id: saved.id, to: "Receipt\nMay")
        var expected = saved
        expected.title = "Receipt May"
        XCTAssertEqual(captures.list(profileID: profileID), [expected])
        XCTAssertEqual(CaptureStore(root: root).list(profileID: profileID), [expected])
        captures.delete(profileID: profileID, id: saved.id)
        captures.rename(profileID: profileID, id: saved.id, to: "Back?")
        XCTAssertEqual(captures.list(profileID: profileID), [], "one that is gone stays gone")
    }

    func testHighlightsOfEveryPageNewestFirst() async throws {
        let ids = (1...3).map { number in
            let record = HighlightRecord(id: UUID(), profileID: profileID, pageKey: "https://a.example/\(number)", url: "https://a.example/\(number)",
                                         pageTitle: "Page", text: "Text \(number)", prefix: "", suffix: "", color: .yellow, note: "",
                                         createdAt: visited.addingTimeInterval(Double(number)))
            store.saveHighlight(record)
            return record.id
        }
        let all = await store.highlights(profileID: profileID)
        XCTAssertEqual(all.map(\.id), ids.reversed())
        let none = await store.highlights(profileID: UUID())
        XCTAssertTrue(none.isEmpty)
    }

    /// The Edit Highlight card of a highlight whose page isn't loaded, and that was removed in another window: typing on
    /// must not bring it back. One that is there changes.
    func testAnEditDoesNotBringARemovedHighlightBack() async throws {
        let controller = HighlightsController.shared
        controller.storeOverride = store
        defer { controller.storeOverride = nil }
        var record = HighlightRecord(id: UUID(), profileID: profileID, pageKey: "https://a.example/edit", url: "https://a.example/edit",
                                     pageTitle: "Page", text: "Text", prefix: "", suffix: "", color: .yellow, note: "", createdAt: visited)
        store.saveHighlight(record)
        record.note = "Mine"
        controller.updateStored(record)
        var all = await store.highlights(profileID: profileID)
        XCTAssertEqual(all, [record])
        controller.removeStored(record)
        record.note = "Mine, and more"
        controller.updateStored(record)
        all = await store.highlights(profileID: profileID)
        XCTAssertEqual(all, [])
    }

    // MARK: The history index

    func testDeletingTheHistoryIndexKeepsHistory() async throws {
        let url = visit("https://a.example/", "A page", at: visited)
        store.upsertPageVector(profileID: profileID, url: url, model: "m", titleHash: 1, hasText: false, vector: Data([1, 2]))
        workspace.deleteHistoryIndex()
        let vectors = await store.pageVectorCount(), pages = await store.historyCount()
        XCTAssertEqual(vectors, 0)
        XCTAssertEqual(pages, 1)
    }

    func testAPageDeletedBeforeTheIndexWasComesBackWithoutItsPlaceInIt() async throws {
        let url = visit("https://a.example/", "A page", at: visited)
        store.upsertPageVector(profileID: profileID, url: url, model: "m", titleHash: 1, hasText: false, vector: Data([1, 2]))
        let pages = workspace.takeHistory(profileID: profileID, .page(url))
        await pages.arrive()
        workspace.deleteHistoryIndex()
        let isBack = await workspace.putBack(pages)
        XCTAssertTrue(isBack)
        let vectors = await store.pageVectorCount(), count = await store.historyCount()
        XCTAssertEqual(vectors, 0)
        XCTAssertEqual(count, 1)
    }

    /// The next launches don't make the deleted index again from the old pages.
    func testADeletedIndexIsFilledOnlyFromPagesVisitedSince() async throws {
        _ = visit("https://a.example/old", "Old", at: Date().addingTimeInterval(-60))
        let before = await store.pagesWithoutVectors(profileID: profileID, limit: 10)
        XCTAssertEqual(before.map(\.title), ["Old"])
        workspace.deleteHistoryIndex()
        try await relaunch()
        _ = visit("https://a.example/new", "New", at: Date().addingTimeInterval(1))
        let after = await store.pagesWithoutVectors(profileID: profileID, limit: 10)
        XCTAssertEqual(after.map(\.title), ["New"])
    }

    // MARK: The lists on screen

    /// ↓ goes to the list before the answer to a search came: the mark is on a page that goes, and never on the one that
    /// takes its place.
    func testTheMarkDoesNotMoveToAnotherSearchsAnswer() throws {
        func hits(_ names: [String]) -> [HistoryHit] {
            names.map { HistoryHit(url: URL(string: "https://\($0).example/")!, title: $0, visitCount: 1, lastVisitAt: visited, frecency: 0) }
        }
        let card = HistoryCard()
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        host.contentView?.addSubview(card)
        card.frame = NSRect(x: 0, y: 0, width: 500, height: 560)
        card.requestSearch()
        card.show(hits(["a", "b", "c"]), for: "", generation: card.generation)
        card.layoutSubtreeIfNeeded()
        card.searchBox.field.stringValue = "b"
        card.requestSearch()
        XCTAssertTrue(card.list.keyboard.focus())
        XCTAssertEqual(card.list.keyboard.entryID, "https://a.example/")
        card.show(hits(["b"]), for: "b", generation: card.generation)
        XCTAssertNil(card.list.keyboard.entryID)
        // ↓ starts at the top, and is used up: nothing else hears it.
        let behind = KeySpy()
        card.list.keyboard.nextResponder = behind
        func press(_ key: String, _ code: UInt16) throws {
            card.list.keyboard.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: host.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
        }
        try press("\u{7F}", 51)
        XCTAssertEqual(behind.keys, [51], "⌫ is about no page")
        try press("\u{F701}", 125)
        XCTAssertEqual(behind.keys, [51])
        XCTAssertEqual(card.list.keyboard.entryID, "https://b.example/")
        // The same search again (an Undo): it stays on its page.
        card.requestSearch()
        card.show(hits(["z", "b"]), for: "b", generation: card.generation)
        XCTAssertEqual(card.list.keyboard.entryID, "https://b.example/")
    }

    private final class KeySpy: NSResponder {
        var keys: [UInt16] = []
        override func keyDown(with event: NSEvent) { keys.append(event.keyCode) }
    }

    /// Clear on many tabs put away: the list is built again once, not once for each tab.
    func testManyTabsLeaveTheLibraryInOneUpdate() throws {
        let card = LibraryCard(isPrivate: false, section: .history)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        host.contentView?.addSubview(card)
        card.frame = NSRect(x: 0, y: 0, width: 380, height: 600)
        card.hasStoredContent = true
        let entries = (1...60).map { number in
            LibraryArchivedEntry(record: ArchivedTabRecord(id: UUID(), profileID: profileID, spaceID: nil, url: "https://a.example/\(number)",
                                                           title: "Tab \(number)", interactionState: nil, archivedAt: visited, lastActiveAt: visited),
                                 spaceName: "")
        }
        card.updateContent { $0.archived = entries }
        card.layoutSubtreeIfNeeded()
        let before = card.list.builtCellCount, shown = card.list.cells.count
        XCTAssertGreaterThan(shown, 3)
        card.remove(Set(entries.prefix(40).map(\.id)))
        card.layoutSubtreeIfNeeded()
        XCTAssertEqual(card.content.archived.map(\.id), entries.suffix(20).map(\.id))
        XCTAssertLessThanOrEqual(card.list.builtCellCount - before, shown * 2)
    }
}
