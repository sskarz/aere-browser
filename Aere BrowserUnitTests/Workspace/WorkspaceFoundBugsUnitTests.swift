@testable import Aere_Browser
import Foundation
import SQLite3
import XCTest

/// Bug class: the bugs the random test found (`WorkspaceRandomUnitTests`), each as the few steps that show it, so they are
/// checked on every run whatever the seeds do. docs/bugs-and-lessons.md 2206 to 2211.
final class WorkspaceFoundBugsUnitTests: AereUnitTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-found-\(UUID().uuidString)", isDirectory: true)
    private var store: AereStore!
    private var engine: FakeTabEngine!
    private var workspace: Workspace!

    // Not the async `tearDown` (see `WorkspaceRandomTestCase`).
    override func tearDownWithError() throws {
        workspace?.shutdown()
        store?.close()
        AereArtifacts.resetForTests()
        UnitTestDefaults.remove([OpenedNameAddresses.defaultsKey])
        try? FileManager.default.removeItem(at: folder)
        try super.tearDownWithError()
    }

    /// Opens the database; when one is open, as after a force quit (nothing is saved on the way out).
    private func launch() async throws {
        if let workspace {
            store.flush()
            store.close()
            workspace.shutdown()
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let opened = try await AereStore.open(at: folder.appendingPathComponent("aere.sqlite"))
        store = opened.0
        engine = FakeTabEngine()
        workspace = Workspace(store: opened.0, snapshot: opened.1, engine: engine, hibernationThreshold: 1800, archiveThreshold: 43200)
    }

    private func open(_ number: Int, in space: Space) -> SidebarItem {
        let item = workspace.openTab(url: page(number), in: space, after: nil, load: true)
        engine.finishLoads()
        return item
    }

    private func page(_ number: Int) -> URL { URL(string: "https://site.example/\(number)")! }

    private func visit(_ number: Int, in item: SidebarItem) {
        item.tab?.load(page(number))
        engine.finishLoads()
    }

    private func draw(in easel: SidebarItem) {
        var document = EaselDocument()
        document.texts = [.init(x: 10, y: 10, text: "Plan")]
        workspace.updateEasel(easel.id, document: document)
    }

    func testRemovingAFolderKeepsItsTabsBackForwardList() async throws {
        try await launch()
        let tab = open(1, in: workspace.defaultSpace)
        let folder = workspace.newFolder(in: workspace.defaultSpace, parentID: nil, containing: tab.id)
        visit(2, in: tab)
        workspace.hibernationSweep(now: Date().addingTimeInterval(3600))  // asleep: its list is saved
        workspace.ungroupFolder(folder.id)
        try await launch()
        let saved = try XCTUnwrap(workspace.items[tab.id]?.interactionState, "the back/forward list is gone")
        XCTAssertEqual(try JSONDecoder().decode(FakeTab.History.self, from: saved).current, page(2))
    }

    // Found by the force-quit test, not the random one: docs/bugs-and-lessons.md 2215.

    func testAMoveWithinAPageIsSavedWithoutAQuit() async throws {
        try await launch()
        workspace.placeSaveDelay = 0.01
        let today = open(1, in: workspace.defaultSpace), pinned = open(2, in: workspace.defaultSpace)
        workspace.pin(pinned.id)
        for item in [today, pinned] { try XCTUnwrap(item.tab as? FakeTab).moveWithinPage(to: page(3)) }
        let saved = await waitUntil { [today, pinned].allSatisfy { $0.placeSave.delay > 0 } }
        XCTAssertTrue(saved)
        try await launch()
        XCTAssertEqual(workspace.items[today.id]?.url, page(3))
        XCTAssertEqual(workspace.items[pinned.id]?.url, page(2), "a pinned tab keeps its address")
        for id in [today.id, pinned.id] {
            let list = try XCTUnwrap(workspace.items[id]?.interactionState)
            XCTAssertEqual(try JSONDecoder().decode(FakeTab.History.self, from: list).current, page(3))
        }
    }

    func testATabThatFallsAsleepRightAfterAMoveKeepsItsAddress() async throws {
        try await launch()
        workspace.placeSaveDelay = 600
        let tab = open(1, in: workspace.defaultSpace)
        try XCTUnwrap(tab.tab as? FakeTab).moveWithinPage(to: page(3))
        XCTAssertNotNil(tab.placeSave.pendingFor)
        workspace.hibernationSweep(now: Date().addingTimeInterval(3600))
        XCTAssertNil(tab.placeSave.pendingFor)
        try await launch()
        XCTAssertEqual(workspace.items[tab.id]?.url, page(3))
    }

    func testAPageThatKeepsMovingIsSavedLessAndLessOften() {
        func next(_ since: TimeInterval, _ last: TimeInterval) -> TimeInterval {
            Workspace.nextPlaceSaveDelay(sinceLast: since, lastDelay: last, first: 2)
        }
        XCTAssertEqual(next(.infinity, 0), 2)
        XCTAssertEqual(next(0.1, 2), 4)
        XCTAssertEqual(next(0.1, 8), 10)
        XCTAssertEqual(next(0.1, 10), 10)
        XCTAssertEqual(next(11, 10), 2, "quiet for a while: quick again")
    }

    func testUndoingATidyBringsBackARemovedFolderForGood() async throws {
        try await launch()
        let space = workspace.defaultSpace
        let tab = open(1, in: space)
        let folder = workspace.newTodayFolder(in: space, containing: tab.id)
        let record = try workspace.applyTidy(groups: [(name: "Work", itemIDs: [tab.id])], ungrouped: [], candidateIDs: [tab.id], in: space)
        XCTAssertTrue(workspace.undoTidy(record))
        XCTAssertEqual(workspace.items[tab.id]?.parentID, folder.id)
        try await launch()
        XCTAssertEqual(workspace.items[tab.id]?.parentID, folder.id)
        XCTAssertNotNil(workspace.items[folder.id])
    }

    func testAnArchivedSketchbookOutlivesItsSpace() async throws {
        try await launch()
        let profileID = workspace.defaultSpace.profileID
        let going = try workspace.createSpace(name: "Going", theme: SpaceTheme.allCases[0], profileID: profileID)
        let easel = try XCTUnwrap(workspace.newEasel(in: going))
        draw(in: easel)
        workspace.archive(easel.id)
        try workspace.deleteSpace(going.id)
        try await launch()
        let restored = await workspace.restoreArchived(easel.id, into: workspace.defaultSpace)
        XCTAssertNotNil(restored, "the drawing went with the Space")
        XCTAssertEqual(workspace.easelDocument(easel.id).texts.map(\.text), ["Plan"])
    }

    func testAnArchivedSketchbookOutlivesTheProfileItsSpaceMovedTo() async throws {
        try await launch()
        let home = workspace.defaultSpace.profileID
        let other = try workspace.createProfileWithSpace(name: "Other").profile
        let moving = try workspace.createSpace(name: "Moving", theme: SpaceTheme.allCases[0], profileID: home)
        let easel = try XCTUnwrap(workspace.newEasel(in: moving))
        draw(in: easel)
        workspace.archive(easel.id)
        try workspace.updateSpace(moving.id, name: "Moving", theme: moving.theme, profileID: other.id)
        try workspace.deleteProfile(other.id)
        try await launch()
        let space = try XCTUnwrap(workspace.spaces.first { $0.profileID == home })
        let restored = await workspace.restoreArchived(easel.id, into: space)
        XCTAssertNotNil(restored, "the drawing went with the other profile")
        XCTAssertEqual(workspace.easelDocument(easel.id).texts.map(\.text), ["Plan"])
    }

    /// Bug class: a drawing that can't be read was replaced by an empty one when it came back.
    func testADrawingThatCannotBeReadKeepsItsBytesWhenItComesBack() async throws {
        try await launch()
        let space = workspace.defaultSpace
        let alone = try XCTUnwrap(workspace.newEasel(in: space)), inFolder = try XCTUnwrap(workspace.newEasel(in: space))
        let folder = workspace.newFolder(in: space, parentID: nil, containing: inFolder.id)
        for easel in [alone, inFolder] { draw(in: easel) }
        store.flush()
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(self.folder.appendingPathComponent("aere.sqlite").path, &database), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(database, "UPDATE easels SET document = CAST('{\"texts\":[' AS BLOB)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(database)
        try await launch()

        workspace.archive(alone.id)
        let restored = await workspace.restoreArchived(alone.id, into: workspace.defaultSpace)
        XCTAssertNotNil(restored)
        let deleted = try XCTUnwrap(workspace.delete(folder.id))
        let back = await workspace.restoreDeleted(deleted)
        XCTAssertNotNil(back)
        for easel in [alone, inFolder] {
            let stored = await store.storedEasel(easel.id)
            XCTAssertEqual(stored?.damagedDocument, Data(#"{"texts":["#.utf8))
            XCTAssertEqual(stored?.spaceID, space.id)
        }
    }

    func testDeletingAProfileDeletesTheDrawingsThatOutlivedTheirSpace() async throws {
        try await launch()
        let other = try workspace.createProfileWithSpace(name: "Other").profile
        let going = try workspace.createSpace(name: "Going", theme: SpaceTheme.allCases[0], profileID: other.id)
        let easel = try XCTUnwrap(workspace.newEasel(in: going))
        draw(in: easel)
        workspace.archive(easel.id)
        try workspace.deleteSpace(going.id)
        let kept = await store.storedEasel(easel.id)
        XCTAssertNotNil(kept)
        try workspace.deleteProfile(other.id)
        let left = await store.storedEasel(easel.id)
        XCTAssertNil(left, "a deleted profile leaves nothing behind")
    }

    func testAFolderBroughtBackJoinsItsSpacesNewProfile() async throws {
        try await launch()
        let space = workspace.defaultSpace
        let other = try workspace.createProfileWithSpace(name: "Other").profile
        let tab = open(1, in: space)
        let folder = workspace.newFolder(in: space, parentID: nil, containing: tab.id)
        let deleted = try XCTUnwrap(workspace.delete(folder.id))
        try workspace.updateSpace(space.id, name: space.name, theme: space.theme, profileID: other.id)
        _ = await workspace.restoreDeleted(deleted)
        XCTAssertEqual(workspace.items[folder.id]?.profileID, other.id)
        XCTAssertEqual(workspace.items[tab.id]?.profileID, other.id)
    }

    func testATabArchivedSinceStaysInTheArchiveWhenItsDeletedItemComesBack() async throws {
        try await launch()
        let space = workspace.defaultSpace
        let tab = open(1, in: space), other = open(2, in: space)
        let folder = workspace.newTodayFolder(in: space, containing: tab.id, name: "Box")
        XCTAssertTrue(workspace.drop(other.id, on: .intoFolder(folder.id, index: 1), in: space))
        let deleted = try XCTUnwrap(workspace.delete(folder.id))
        _ = await workspace.restoreDeleted(deleted)  // ⇧⌘T
        workspace.archive(tab.id)
        workspace.archive(other.id)  // …and the emptied folder goes
        XCTAssertNil(workspace.items[folder.id])
        let again = await workspace.restoreDeleted(deleted)  // the notice's Undo, still on screen
        XCTAssertNil(again, "An empty folder comes back")
        XCTAssertNil(workspace.items[folder.id])
        XCTAssertNil(workspace.items[tab.id], "The tab is in the sidebar and in the archive")
        let archived = await workspace.archivedTabs(for: space.profileID)
        XCTAssertEqual(Set(archived.map(\.id)), [tab.id, other.id])
    }

    func testAFolderComesBackAfterItsOldProfileIsDeleted() async throws {
        try await launch()
        let old = try workspace.createProfileWithSpace(name: "Old")
        let tab = open(1, in: old.space)
        let folder = workspace.newFolder(in: old.space, parentID: nil, containing: tab.id)
        let deleted = try XCTUnwrap(workspace.delete(folder.id))
        let home = workspace.defaultSpace.profileID == old.profile.id
            ? try XCTUnwrap(workspace.profiles.first { $0.id != old.profile.id }).id : workspace.defaultSpace.profileID
        try workspace.updateSpace(old.space.id, name: old.space.name, theme: old.space.theme, profileID: home)
        try workspace.deleteProfile(old.profile.id)
        _ = await workspace.restoreDeleted(deleted)
        XCTAssertEqual(workspace.items[tab.id]?.parentID, folder.id)
        XCTAssertEqual(workspace.items[tab.id]?.profileID, home)
    }

    func testAFavoriteSplitInOneSpaceCanBeSplitInAnother() async throws {
        try await launch()
        let home = workspace.defaultSpace
        let second = try workspace.createSpace(name: "Second", theme: SpaceTheme.allCases[0], profileID: home.profileID)
        let favorite = open(1, in: home), here = open(2, in: home), there = open(3, in: second)
        workspace.addToFavorites(favorite.id)
        try workspace.addToSplit(there.id, joining: favorite.id, in: second)
        try workspace.addToSplit(here.id, joining: favorite.id, in: home)
        XCTAssertEqual(workspace.splitGroups.map(\.spaceID), [home.id])
        XCTAssertEqual(Set(workspace.splitGroups.first?.itemIDs ?? []), [favorite.id, here.id])
    }

    func testAPinnedTabKeepsItsAddressInAnotherProfile() async throws {
        try await launch()
        let home = workspace.defaultSpace
        let other = try workspace.createProfileWithSpace(name: "Other")
        let moved = open(1, in: home), stays = open(2, in: home), unpinned = open(3, in: home)
        for tab in [moved, stays, unpinned] {
            workspace.pin(tab.id)
            visit(9, in: tab)
        }
        let dropped = open(4, in: home)
        workspace.pin(dropped.id)
        visit(9, in: dropped)
        XCTAssertTrue(workspace.drop(dropped.id, on: .section(.favorite, index: nil), in: other.space, foreign: true))  // from another window
        XCTAssertEqual(dropped.url, page(4))
        workspace.moveToSpace(moved.id, spaceID: other.space.id)
        workspace.unpin(unpinned.id, to: other.space)
        try workspace.updateSpace(home.id, name: home.name, theme: home.theme, profileID: other.profile.id)
        XCTAssertEqual(moved.url, page(1))
        XCTAssertEqual(stays.url, page(2))
        XCTAssertEqual(unpinned.url, page(9), "a tab that lands in Today is on the page it showed")
    }
}
