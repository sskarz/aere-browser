//
//  FolderDeleteE2ETests.swift
//  Aere BrowserE2ETests
//
//  Delete Folder takes everything inside with it (owner's call 2026-12-12): tabs close, folders inside go, Easels and
//  notes go to the archive (never lost). The notice's Undo and ⇧⌘T put it all back where it was; "Remove Folder, Keep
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
        // The note's text and the drawing are kept in the archive, never lost.
        let archived = await workspace.archivedTabs(for: browser.currentSpace.profileID).map(\.id)
        XCTAssertTrue(archived.contains(ids.note) && archived.contains(ids.easel), "\(archived)")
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
        let textAfter = await storedNoteText(ids.note)
        XCTAssertEqual(textAfter?.contains("pack the charger"), true, "The note comes back with its text")

        // Delete it again, then ⇧⌘T (Reopen Closed Item) brings it back too.
        try chooseMenuItem("aere.menu.deleteFolder", for: .item(ids.outer), in: browser)
        XCTAssertNil(workspace.items[ids.outer])
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertEqual(pinnedOutline(browser), before)
        XCTAssertNil(browser.folderDeletedNotice, "Reopening it takes its notice away")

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

    /// The notice goes by itself after a while; an empty folder says only its name.
    func testNoticeWordingAndTimeout() async throws {
        _ = relaunchSession(storageID: nil, arguments: light)
        let browser = try browser
        browser.folderDeletedNoticeSeconds = 0.3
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
