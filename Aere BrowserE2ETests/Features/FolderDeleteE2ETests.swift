//
//  FolderDeleteE2ETests.swift
//  Aere BrowserE2ETests
//
//  Delete Folder takes everything inside with it (owner's call 2026-12-12): tabs close, folders inside go, Easels and
//  notes go to the archive (kept 30 days). The notice's Undo and ⇧⌘T put it all back where it was; "Remove Folder, Keep
//  Tabs" keeps the old behaviour (contents move up). Pinned folders (nested) and Today folders (Tidy Tabs) alike.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class FolderDeleteE2ETests: AereE2ETestCase {
    private var light: [String] { ["-AppleInterfaceStyle", "Light"] }

    /// Pinned "Trips" ▸ tab A, "Rome" ▸ (tab B, a note, a Sketchbook). Returns the ids.
    private func makeNestedFolders(in browser: BrowserWindowController)
        async throws -> (outer: UUID, inner: UUID, a: UUID, b: UUID, note: UUID, easel: UUID) {
        let workspace = browser.workspace
        let space = browser.currentSpace
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(a.id)
        workspace.pin(b.id)
        let outer = workspace.newFolder(in: space, containing: a.id, name: "Trips")
        let inner = workspace.newFolder(in: space, parentID: outer.id, containing: b.id, name: "Rome")
        let note = try XCTUnwrap(workspace.newNote(in: space))
        var doc = NoteDocument()
        doc.blocks = [.init(kind: .body, checked: false, runs: [.init(text: "pack the charger")])]
        workspace.updateNote(note.id, document: doc)
        workspace.pin(note.id)
        workspace.move(note.id, to: .pinned, parentID: inner.id, index: nil, in: space)
        let easel = workspace.newEasel(in: space)
        workspace.pin(easel.id)
        workspace.move(easel.id, to: .pinned, parentID: inner.id, index: nil, in: space)
        XCTAssertEqual(workspace.items[note.id]?.parentID, inner.id)
        XCTAssertEqual(workspace.items[easel.id]?.parentID, inner.id)
        return (outer.id, inner.id, a.id, b.id, note.id, easel.id)
    }

    /// "  Rome" for a folder one level in, and so on: the pinned tree as text (ids checked separately).
    private func pinnedOutline(_ browser: BrowserWindowController) -> [String] {
        browser.workspace.pinnedTree(in: browser.currentSpace, visibleOnly: false).map {
            String(repeating: "  ", count: $0.depth) + "\($0.item.kind):\($0.item.displayTitle)"
        }
    }

    /// The note's text as stored (`storedNote(_:)` leaves `plainText` empty; `storedNotes()` fills it).
    private func storedNoteText(_ id: UUID) async -> String? {
        await app.store?.storedNotes().first { $0.id == id }?.plainText
    }

    func testDeletingAFolderDeletesEverythingInsideAndUndoBringsItBack() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let window = try mainWindow(of: browser)
        let ids = try await makeNestedFolders(in: browser)
        let keeper = try await openTabAndWait(fixtureURL("/page-c"))  // a Today tab outside the folder
        let saved = await waitUntilAsync { (await self.storedNoteText(ids.note))?.contains("pack the charger") == true }
        XCTAssertTrue(saved)
        let before = pinnedOutline(browser)
        let aURL = workspace.items[ids.a]?.tab?.state.url

        // Delete Folder (the context menu): the folder and everything in it go, at every depth.
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(ids.outer), in: browser)
        for id in [ids.outer, ids.inner, ids.a, ids.b, ids.note, ids.easel] {
            XCTAssertNil(workspace.items[id], "Everything inside the folder is deleted with it")
        }
        XCTAssertNotNil(workspace.items[keeper.id], "What was outside the folder stays")
        XCTAssertTrue(pinnedOutline(browser).isEmpty, "\(pinnedOutline(browser))")
        // The note's text and the drawing are kept in the archive (for 30 days).
        let archived = await workspace.archivedTabs(for: browser.currentSpace.profileID).map(\.id)
        XCTAssertTrue(archived.contains(ids.note) && archived.contains(ids.easel), "\(archived)")
        // (Owner 2026-12-12) The pinned tabs go to the archive too, at the page they showed.
        XCTAssertTrue(archived.contains(ids.a) && archived.contains(ids.b), "Pinned tabs are archived: \(archived)")
        let archivedA = await workspace.archivedTabs(for: browser.currentSpace.profileID).first { $0.id == ids.a }
        XCTAssertEqual(archivedA?.url, aURL?.absoluteString)
        let text = await storedNoteText(ids.note)
        XCTAssertEqual(text?.contains("pack the charger"), true)
        let notice = try XCTUnwrap(browser.folderDeletedNotice, "A notice says what went, with Undo")
        XCTAssertEqual(notice.message, "Deleted “Trips” and 4 items")

        // Undo: all of it comes back where it was.
        XCTAssertTrue(driver.pressElement(identifier: "aere.folderDeletedUndo", in: window))
        let back = await waitUntil { workspace.items[ids.easel] != nil && workspace.items[ids.note] != nil }
        XCTAssertTrue(back)
        XCTAssertNil(browser.folderDeletedNotice)
        XCTAssertEqual(pinnedOutline(browser), before)
        XCTAssertEqual(workspace.items[ids.a]?.parentID, ids.outer)
        XCTAssertEqual(workspace.items[ids.inner]?.parentID, ids.outer)
        XCTAssertEqual(workspace.items[ids.b]?.parentID, ids.inner)
        XCTAssertEqual(workspace.items[ids.note]?.parentID, ids.inner)
        XCTAssertEqual(workspace.items[ids.easel]?.parentID, ids.inner)
        XCTAssertEqual(workspace.tab(for: try XCTUnwrap(workspace.items[ids.a]))?.state.url ?? workspace.items[ids.a]?.url,
                       aURL, "The tab comes back at its page")
        let archivedAfter = await workspace.archivedTabs(for: browser.currentSpace.profileID).map(\.id)
        XCTAssertFalse(archivedAfter.contains(ids.note) || archivedAfter.contains(ids.easel), "Taken back out of the archive")
        XCTAssertFalse(archivedAfter.contains(ids.a) || archivedAfter.contains(ids.b), "No archive copy is left behind")
        let textAfter = await storedNoteText(ids.note)
        XCTAssertEqual(textAfter?.contains("pack the charger"), true, "The note comes back with its text")

        // Delete it again, then ⇧⌘T (Reopen Closed Item) brings it back too.
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(ids.outer), in: browser)
        XCTAssertNil(workspace.items[ids.outer])
        let other = browser.showUndoToast("Deleted something else") { true }
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertEqual(pinnedOutline(browser), before)
        XCTAssertNil(browser.folderDeletedNotice, "Reopening it takes its notice away")
        XCTAssertEqual(browser.undoToasts, [other], "…and no other toast")
        other.removeFromSuperview()

        // What came back is saved: it is all there after a relaunch.
        _ = relaunchSession(storageID: storageID, arguments: light)
        let relaunched = try self.browser
        XCTAssertEqual(pinnedOutline(relaunched), before)
        XCTAssertEqual(relaunched.workspace.items[ids.note]?.parentID, ids.inner)

        // "Remove Folder, Keep Tabs" still takes only the folder away: its contents move up in its place.
        try chooseMenuItem("aere.menu.ungroupFolder", for: .item(ids.inner), in: relaunched)
        XCTAssertNil(relaunched.workspace.items[ids.inner])
        for id in [ids.b, ids.note, ids.easel] {
            XCTAssertEqual(relaunched.workspace.items[id]?.parentID, ids.outer, "Moved up into Trips")
        }
        XCTAssertNil(relaunched.folderDeletedNotice, "Nothing was deleted, so there is nothing to undo")
    }

    /// (Owner 2026-12-12) A pinned tab of a deleted folder can come back from the archive after Undo is gone; a later
    /// Undo / ⇧⌘T then brings the folder back without it (never twice), and the archive keeps no copy.
    func testAPinnedTabOfADeletedFolderComesBackFromTheArchive() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let ids = try await makeNestedFolders(in: browser)
        let aURL = workspace.items[ids.a]?.tab?.state.url
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(ids.outer), in: browser)
        let archived = await workspace.archivedTabs(for: space.profileID).map(\.id)
        XCTAssertTrue(archived.contains(ids.a), "\(archived)")

        // From the archive (Library ▸ Archive): back at the top of Today, at its page.
        let restored = await workspace.restoreArchived(ids.a, into: space)
        XCTAssertEqual(restored?.id, ids.a)
        XCTAssertEqual(workspace.items[ids.a]?.section, .today)
        XCTAssertEqual(workspace.items[ids.a]?.url, aURL)

        // ⇧⌘T then brings the folder back with the rest, and the tab is not doubled.
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertNotNil(workspace.items[ids.outer])
        XCTAssertEqual(workspace.items[ids.b]?.parentID, ids.inner)
        XCTAssertEqual(workspace.items[ids.a]?.section, .today, "Stays where the archive put it")
        XCTAssertNotEqual(workspace.items[ids.a]?.parentID, ids.outer, "…not put back in the folder a second time")
        let left = await workspace.archivedTabs(for: space.profileID).map(\.id)
        XCTAssertFalse([ids.a, ids.b, ids.note, ids.easel].contains { left.contains($0) }, "\(left)")
    }

    /// (Review) Clearing the archive before ⇧⌘T: the pinned tabs still come back with the folder (the snapshot is all a
    /// tab needs); the note and Sketchbook went with the cleared archive.
    func testPinnedTabsComeBackEvenAfterTheArchiveIsCleared() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let profileID = browser.currentSpace.profileID
        let ids = try await makeNestedFolders(in: browser)
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(ids.outer), in: browser)
        workspace.clearArchive(for: profileID)
        let cleared = await waitUntilAsync { await workspace.archivedTabs(for: profileID).isEmpty }
        XCTAssertTrue(cleared)
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertEqual(workspace.items[ids.a]?.parentID, ids.outer)
        XCTAssertEqual(workspace.items[ids.b]?.parentID, ids.inner)
        XCTAssertNil(workspace.items[ids.note], "Cleared with the archive")
        XCTAssertNil(workspace.items[ids.easel], "Cleared with the archive")
    }

    /// A Today folder made by Tidy Tabs (or by hand): deleting it, from the menu or by closing its row, closes its tabs.
    func testDeletingATodayFolderClosesItsTabsAndUndoReopensThem() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let tabs = try addTodayTabs()
        let folder = workspace.newTodayFolder(in: space, containing: tabs[1].id, name: "Travel")
        workspace.move(tabs[0].id, to: .today, parentID: folder.id, index: nil, in: space)
        let before = try todayOutline()
        XCTAssertEqual(before.filter { $0.hasPrefix("  ") }.count, 2)
        browser.selectTab(id: tabs[0].id)

        try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
        XCTAssertNil(workspace.items[folder.id])
        XCTAssertNil(workspace.items[tabs[0].id])
        XCTAssertNil(workspace.items[tabs[1].id])
        XCTAssertNotNil(workspace.items[tabs[2].id], "Tabs outside the folder stay")
        XCTAssertNotEqual(browser.selectedItemID, tabs[0].id, "The selection moved off the deleted tab")
        XCTAssertEqual(browser.selectedItemID, tabs[2].id, "…to the Today neighbour that stays")
        XCTAssertEqual(space.selectedItemID, browser.selectedItemID, "…and the Space remembers it (as closing a tab does)")
        XCTAssertEqual(browser.folderDeletedNotice?.message, "Deleted “Travel” and 2 tabs")

        XCTAssertTrue(driver.pressElement(identifier: "aere.folderDeletedUndo", in: try mainWindow(of: browser)))
        let back = await waitUntil { workspace.items[folder.id] != nil }
        XCTAssertTrue(back)
        XCTAssertEqual(try todayOutline(), before)

        // Closing a Today folder's row (`closeTab` on its id) deletes it the same way.
        browser.closeTab(id: folder.id)
        XCTAssertNil(workspace.items[folder.id])
        XCTAssertNil(workspace.items[tabs[0].id])
        XCTAssertNotNil(browser.folderDeletedNotice)
    }

    /// (Review) A live folder in the tree: its feed rows go for good, but the user's own tabs in it and around it come
    /// back with Undo (the live folder as a plain folder holding them), instead of being deleted with no Undo.
    func testAFolderHoldingALiveFolderStillComesBackWithTheUsersTabs() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let window = try mainWindow(of: browser)

        // A live folder holding one of the user's own tabs, deleted on its own.
        let live = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, name: "News",
                                                              in: space))
        let mine = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.pin(mine.id)
        workspace.move(mine.id, to: .pinned, parentID: live.id, index: nil, in: space)
        XCTAssertEqual(workspace.items[mine.id]?.parentID, live.id)
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(live.id), in: browser)
        XCTAssertNil(workspace.items[live.id])
        XCTAssertNil(workspace.items[mine.id])
        XCTAssertNotNil(browser.folderDeletedNotice, "The user's tab can come back, so there is an Undo")
        XCTAssertTrue(driver.pressElement(identifier: "aere.folderDeletedUndo", in: window))
        let back = await waitUntil { workspace.items[mine.id] != nil }
        XCTAssertTrue(back)
        XCTAssertEqual(workspace.items[mine.id]?.parentID, live.id, "Back inside the folder it was in")
        XCTAssertEqual(workspace.items[live.id]?.kind, .folder)
        XCTAssertFalse(workspace.liveFolders.isLiveFolder(live.id), "It comes back as a plain folder (the feed is gone)")

        // A live folder nested in a normal folder that also holds a tab of the user's.
        let outer = workspace.newFolder(in: space, name: "Reading")
        let nested = try XCTUnwrap(workspace.liveFolders.create(feedURL: fixtureURL("/feed.xml").absoluteString, name: "Feed",
                                                                in: space))
        workspace.move(nested.id, to: .pinned, parentID: outer.id, index: nil, in: space)
        let beside = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(beside.id)
        workspace.move(beside.id, to: .pinned, parentID: outer.id, index: nil, in: space)
        let inLive = try await openTabAndWait(fixtureURL("/page-c"))
        workspace.pin(inLive.id)
        workspace.move(inLive.id, to: .pinned, parentID: nested.id, index: nil, in: space)
        XCTAssertEqual(workspace.items[nested.id]?.parentID, outer.id)
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(outer.id), in: browser)
        for id in [outer.id, nested.id, beside.id, inLive.id] { XCTAssertNil(workspace.items[id]) }
        XCTAssertTrue(driver.pressElement(identifier: "aere.folderDeletedUndo", in: window))
        let nestedBack = await waitUntil { workspace.items[inLive.id] != nil }
        XCTAssertTrue(nestedBack)
        XCTAssertEqual(workspace.items[beside.id]?.parentID, outer.id)
        XCTAssertEqual(workspace.items[nested.id]?.parentID, outer.id)
        XCTAssertEqual(workspace.items[inLive.id]?.parentID, nested.id)
    }

    /// (Review) A private window has no store to archive into: Undo still brings a Sketchbook back with its drawing.
    func testUndoInAPrivateWindowKeepsTheSketchbooksDrawing() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let incognito = app.openIncognitoWindow()
        let workspace = incognito.workspace
        XCTAssertTrue(workspace.isIncognito)
        let space = incognito.currentSpace
        let folder = workspace.newFolder(in: space, name: "Sketches")
        let easel = workspace.newEasel(in: space)
        workspace.pin(easel.id)
        workspace.move(easel.id, to: .pinned, parentID: folder.id, index: nil, in: space)
        var document = EaselDocument()
        document.texts.append(.init(x: 10, y: 20, text: "keep me"))
        workspace.updateEasel(easel.id, document: document)
        XCTAssertEqual(workspace.easels[easel.id]?.document.texts.first?.text, "keep me")

        incognito.deleteFolder(folder.id)
        XCTAssertNil(workspace.items[easel.id])
        let deleted = try XCTUnwrap(incognito.folderDeletedNotice, "Undo is offered")
        _ = deleted
        incognito.reopenClosedTab()
        await incognito.waitForReopens()
        XCTAssertEqual(workspace.items[easel.id]?.parentID, folder.id)
        XCTAssertEqual(workspace.easels[easel.id]?.document.texts.first?.text, "keep me", "The drawing comes back too")
    }

    /// The notice goes by itself after a while; an empty folder says only its name.
    func testNoticeWordingAndTimeout() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        ItemUndo.seconds = 0.3
        addTeardownBlock { MainActor.assumeIsolated { ItemUndo.seconds = ItemUndo.standardSeconds } }
        let folder = browser.workspace.newFolder(in: browser.currentSpace, name: "Empty")
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(folder.id), in: browser)
        XCTAssertEqual(browser.folderDeletedNotice?.message, "Deleted “Empty”")
        let gone = await waitUntil(timeout: 3) { browser.folderDeletedNotice == nil }
        XCTAssertTrue(gone)
        let plain = browser.workspace.newFolder(in: browser.currentSpace, name: "Plain")
        let offered = menuIdentifiers(for: .item(plain.id), in: browser)
        XCTAssertTrue(offered.contains("aere.menu.ungroupFolder") && offered.contains("aere.menu.deleteFolder"), "\(offered)")
    }
}
