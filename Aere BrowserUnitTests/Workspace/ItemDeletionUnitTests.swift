@testable import Aere_Browser
import AppKit
import XCTest

/// Bug class: a deleted note or drawing that can't be brought back, comes back empty or elsewhere, or stays on disk after its
/// Undo is over. The real `Workspace` and database; `ItemDeletions` says what happens when.
final class ItemDeletionUnitTests: WindowTabsTestCase {
    override func setUp() async throws {
        try await super.setUp()
        ItemUndo.seconds = 1000  // nothing is final before a test says so
    }

    override func tearDownWithError() throws {
        ItemUndo.seconds = ItemUndo.standardSeconds
        try super.tearDownWithError()
    }

    private func makeNote(_ text: String) throws -> UUID {
        let id = try XCTUnwrap(workspace.newNote(in: home)).id
        workspace.updateNote(id, document: NoteDocument(blocks: [.init(runs: [.init(text: text)])]))
        return id
    }

    /// What the window's Delete does, without its toast.
    private func delete(_ id: UUID) throws -> DeletedItem {
        let item = try XCTUnwrap(workspace.items[id])
        let deleted = try XCTUnwrap(window.tabs.delete(id))
        workspace.deletions.begin(id, kind: item.kind, profileID: item.profileID, in: nil)
        return deleted
    }

    private func text(_ id: UUID) -> String { workspace.noteDocument(id).blocks.map(\.text).joined() }

    /// The row follows the typing before the text is saved; the save then took the title for an old one and left it out.
    func testANotesNameIsSavedWithItsText() async throws {
        let note = try XCTUnwrap(workspace.newNote(in: home)).id
        workspace.noteTitleChanged(note, to: "Pack the charger")
        workspace.updateNote(note, document: NoteDocument(blocks: [.init(runs: [.init(text: "Pack the charger")])]))
        store.flush()
        let (second, saved) = try await AereStore.open(at: store.url)
        second.close()
        XCTAssertEqual(saved.items.first { $0.id == note }?.title, "Pack the charger")
    }

    func testANoteThatLostItsNameGetsItBack() async throws {
        let note = try makeNote("Pack the charger")
        func loseTheName() throws {
            let item = try XCTUnwrap(workspace.items[note])
            item.title = NoteDocument.untitled
            store.saveItems([item.record])
        }
        try loseTheName()
        try await relaunch()
        XCTAssertEqual(workspace.items[note]?.title, "Pack the charger", "at the start")
        try loseTheName()
        workspace.archive(note)
        let restored = await workspace.restoreArchived(note, into: home)
        XCTAssertEqual(restored?.title, "Pack the charger", "from the tabs put away")
    }

    func testANoteThatCantBeReadKeepsItsName() async throws {
        let note = try makeNote("Pack the charger")
        store.saveNote(NoteRecord(id: note, profileID: home.profileID, title: NoteDocument.untitled, body: Data("damaged".utf8),
                                  createdAt: Date(), updatedAt: Date()))
        try await relaunch()
        XCTAssertEqual(workspace.items[note]?.title, "Pack the charger")
    }

    func testUndoGivesBackANoteWhereItWas() async throws {
        let above = open(1), note = try makeNote("Pack the charger"), top = open(2)
        let deleted = try delete(note)
        XCTAssertNil(workspace.items[note])
        XCTAssertEqual(deleted.deletedMessage, "Deleted “\(deleted.title)”")
        let listed = await workspace.archivedTabs(for: home.profileID)
        XCTAssertEqual(listed.map(\.id), [], "Tabs put away doesn't list what was just deleted")
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.todayItems(in: home).map(\.id), [top, note, above])
        XCTAssertEqual(text(note), "Pack the charger")
        XCTAssertFalse(workspace.deletions.isPending(note))
        try await relaunch()
        XCTAssertEqual(text(note), "Pack the charger", "it stays over a relaunch")
    }

    func testAPinnedSketchbookComesBackInItsFolder() async throws {
        let folder = workspace.newFolder(in: home, name: "Trips")
        let sketchbook = workspace.newEasel(in: home).id
        workspace.pin(sketchbook)
        workspace.move(sketchbook, to: .pinned, parentID: folder.id, index: nil, in: home)
        var drawing = EaselDocument()
        drawing.texts = [.init(x: 10, y: 10, text: "Harbour")]
        workspace.updateEasel(sketchbook, document: drawing)
        let deleted = try delete(sketchbook)
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[sketchbook]?.parentID, folder.id)
        XCTAssertEqual(workspace.items[sketchbook]?.section, .pinned)
        XCTAssertEqual(workspace.easelDocument(sketchbook).texts.map(\.text), ["Harbour"])
    }

    /// The last note of a Today folder takes the folder with it, and brings it back.
    func testANoteBringsBackTheTodayFolderItEmptied() async throws {
        let note = try makeNote("Alone")
        let folder = workspace.newTodayFolder(in: home, containing: note, name: "Plans").id
        let deleted = try delete(note)
        XCTAssertNil(workspace.items[folder])
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[note]?.parentID, folder)
    }

    func testWhenTheTimeIsOverNothingIsLeft() async throws {
        let note = try makeNote("Secret"), sketchbook = workspace.newEasel(in: home).id
        let deleted = try delete(note)
        _ = try delete(sketchbook)
        workspace.deletions.finish(note)
        workspace.deletions.finish(sketchbook)
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertFalse(isBack)
        let notes = await store.storedNotes(), drawings = await store.storedEasels(), archived = await store.archivedTabs(profileID: home.profileID)
        XCTAssertTrue(notes.isEmpty && drawings.isEmpty && archived.isEmpty)
        let rows = await store.noteIndexRowCount()
        XCTAssertEqual(rows, 0, "the note search forgot it")
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertTrue(workspace.items.isEmpty, "⇧⌘T skips it")
    }

    func testAQuitEndsTheUndo() async throws {
        let note = try makeNote("Secret")
        _ = try delete(note)
        try await relaunch()
        let notes = await store.storedNotes(), archived = await store.archivedTabs(profileID: home.profileID)
        XCTAssertTrue(notes.isEmpty && archived.isEmpty)
    }

    /// Nothing is lost, and nothing is left that can't be seen.
    func testACrashLeavesItInTabsPutAway() async throws {
        let note = try makeNote("Still here")
        _ = try delete(note)
        store.flush()
        store.close()  // nothing the old session does from here on is saved
        workspace.shutdown()
        try await launch()
        let archived = await workspace.archivedTabs(for: home.profileID)
        XCTAssertEqual(archived.map(\.id), [note])
        let restored = await workspace.restoreArchived(note, into: home)
        XCTAssertNotNil(restored)
        XCTAssertEqual(text(note), "Still here")
    }

    /// Its window closes: its own deletes are final, another window's go on.
    func testAClosingWindowEndsItsOwnOnly() throws {
        let first = NSWindow(), second = NSWindow()
        let a = try makeNote("a"), b = try makeNote("b")
        for (id, window) in [(a, first), (b, second)] {
            XCTAssertNotNil(workspace.delete(id))
            workspace.deletions.begin(id, kind: .note, profileID: home.profileID, in: window)
        }
        workspace.deletions.finishAll(in: first)
        XCTAssertFalse(workspace.deletions.isPending(a))
        XCTAssertTrue(workspace.deletions.isPending(b))
    }

    func testTheTimeRunsOut() async throws {
        ItemUndo.seconds = 0.05
        let note = try makeNote("Gone")
        _ = try delete(note)
        let deadline = ContinuousClock.now + .seconds(10)
        while workspace.deletions.isPending(note), ContinuousClock.now < deadline { await Task.yield() }
        let notes = await store.storedNotes()
        XCTAssertTrue(notes.isEmpty)
    }

    // MARK: Pinned tabs and favorites

    func testADeletedPinnedTabGoesToTabsPutAwayAndComesBack() async throws {
        let tab = open(1), other = open(2)
        workspace.pin(tab)
        window.select(tab)
        let deleted = try delete(tab)
        XCTAssertEqual(window.selectedItemID, other)
        XCTAssertFalse(workspace.deletions.isPending(tab), "a tab stays put away")
        let archived = await workspace.archivedTabs(for: home.profileID)
        XCTAssertEqual(archived.map(\.id), [tab])
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[tab]?.section, .pinned)
        XCTAssertNil(window.tabs.delete(other), "a Today tab is closed, never deleted")
    }

    /// Its Space is gone: it comes back in the one in front.
    func testUndoAfterTheSpaceWentUsesTheSpaceInFront() async throws {
        let space = try workspace.createSpace(name: "Second", theme: SpaceTheme.allCases[0], profileID: home.profileID)
        window.switchToSpace(space.id)
        let tab = open(1, in: space)
        workspace.pin(tab)
        let deleted = try delete(tab)
        window.switchToSpace(home.id)
        try workspace.deleteSpace(space.id)
        let isBack = await window.tabs.undoDelete(deleted)
        XCTAssertTrue(isBack)
        XCTAssertEqual(workspace.items[tab]?.spaceID, home.id)
    }

    /// ⇧⌘T does what Undo does when the Space is gone.
    func testReopenAfterTheSpaceWentUsesTheSpaceInFront() async throws {
        let space = try workspace.createSpace(name: "Second", theme: SpaceTheme.allCases[0], profileID: home.profileID)
        window.switchToSpace(space.id)
        let easel = workspace.newEasel(in: space).id
        _ = try delete(easel)
        window.switchToSpace(home.id)
        try workspace.deleteSpace(space.id)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertEqual(workspace.items[easel]?.spaceID, home.id)
        XCTAssertEqual(window.selectedItemID, easel)
    }

    /// Another profile is in front: it goes to a Space of its own, never into the other one, and the window says where. Without
    /// one it stays in the archive.
    func testUndoAfterTheSpaceWentStaysInItsProfile() async throws {
        let (profile, work) = try workspace.createProfileWithSpace(name: "Work")
        let side = try workspace.createSpace(name: "Side", theme: SpaceTheme.allCases[0], profileID: profile.id)
        window.switchToSpace(side.id)
        let easel = workspace.newEasel(in: side).id, tab = open(1, in: side), last = open(2, in: side)
        workspace.pin(tab)
        workspace.pin(last)
        let deleted = [try delete(easel), try delete(tab)], lastDeleted = try delete(last)
        window.switchToSpace(home.id)
        try workspace.deleteSpace(side.id)
        for item in deleted {
            let isBack = await window.tabs.undoDelete(item)
            XCTAssertTrue(isBack)
            XCTAssertEqual(workspace.items[item.id]?.spaceID, work.id)
            XCTAssertEqual(workspace.items[item.id]?.profileID, profile.id)
        }
        XCTAssertEqual(window.putBackElsewhere, [work.id, work.id])

        try workspace.deleteSpace(work.id)
        XCTAssertFalse(workspace.spaces.contains { $0.profileID == profile.id })
        let isBack = await window.tabs.undoDelete(lastDeleted)
        XCTAssertFalse(isBack)
        XCTAssertNil(workspace.items[last])
        let kept = await store.archivedDate(last)
        XCTAssertNotNil(kept, "Still in Tabs put away")
    }

    /// Unpinned meanwhile, it is a Today tab, which is never deleted: the selection doesn't move either.
    func testATodayTabIsNotDeleted() throws {
        let first = open(1)
        _ = open(2)
        window.select(first)
        XCTAssertNil(window.tabs.delete(first))
        XCTAssertEqual(window.selectedItemID, first)
    }

    // MARK: Archive Tab on the ⇧⌘T stack

    func testReopenBringsBackAnArchivedTabInItsFolder() async throws {
        let first = open(1), tab = open(2), last = open(3)
        let folder = workspace.newTodayFolder(in: home, containing: last, name: "Work").id
        workspace.move(tab, to: .today, parentID: folder, index: nil, in: home)
        workspace.move(first, to: .today, parentID: folder, index: nil, in: home)
        window.tabs.archive(tab)
        XCTAssertNil(workspace.items[tab])
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertEqual(workspace.itemsInside(folder: folder).map(\.id), [last, tab, first])
        XCTAssertEqual(window.selectedItemID, tab)
        let archived = await workspace.archivedTabs(for: home.profileID)
        XCTAssertTrue(archived.isEmpty)
    }
}
