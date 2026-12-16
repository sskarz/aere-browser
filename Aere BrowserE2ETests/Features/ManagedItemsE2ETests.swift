//
//  ManagedItemsE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Managing things, docs/design/managing-things.md) One of each thing the sidebar holds, made in the real app, and its
//  real right-click menu read against the rule (`ItemMenuRule`). What is still wrong is written down here exactly, so a
//  fix takes its line out and a new mistake fails. What isn't in the sidebar is in `ManagedItemsUnitTests`.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class ManagedItemsE2ETests: AereE2ETestCase {
    func testSidebarMenusFollowTheRule() async throws {
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let today = try await openTabAndWait(fixtureURL("/page-a"))
        let pinned = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(pinned.id)
        let favorite = try await openTabAndWait(fixtureURL("/page-c"))
        workspace.addToFavorites(favorite.id)
        let folder = workspace.newFolder(in: space, containing: nil, name: "Trips")
        let note = try XCTUnwrap(workspace.newNote(in: space))
        let easel = workspace.newEasel(in: space)
        _ = try workspace.createSpace(name: "Work", theme: .blue)  // the last Space can't be deleted, so a second one

        // A note has no Rename: its name is the first line of its text. A Today tab needs no Delete: closing removes it.
        let menus: [(name: String, target: SidebarMenuTarget, needs: Set<ItemMenuRule.Part>, problems: [String])] = [
            ("Today tab", .item(today.id), [.rename, .close], []),
            ("Pinned tab", .item(pinned.id), [.rename, .close, .delete], []),
            ("Favorite", .item(favorite.id), [.rename, .close, .delete], []),
            ("Folder", .item(folder.id), [.rename, .delete], []),
            ("Note", .item(note.id), [.close, .delete], []),
            ("Sketchbook", .item(easel.id), [.rename, .close, .delete], []),
            ("Space", .space(space.id), [.rename, .delete], []),
        ]
        for entry in menus {
            let menu = try XCTUnwrap(browser.menu(for: entry.target), "\(entry.name) has no right-click menu")
            XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: entry.needs), entry.problems,
                           "\(entry.name): \(menu.items.map(\.title))")
        }
    }

    /// ⌫ on each item's row, Undo, ⌫ again and the 8 s over: it comes back whole, then it is really gone, from the list and
    /// from the store.
    func testBackspaceUndoAndGoneForEverySidebarItem() async throws {
        let storageID = UUID().uuidString
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try self.browser
        let workspace = browser.workspace, space = browser.currentSpace
        let stays = try await openTabAndWait(fixtureURL("/page-a"))
        let today = try await openTabAndWait(fixtureURL("/page-b"))
        let pinned = try await openTabAndWait(fixtureURL("/page-c"))
        workspace.pin(pinned.id)
        let folder = workspace.newFolder(in: space, containing: nil, name: "Trips")
        let note = try XCTUnwrap(workspace.newNote(in: space))
        let easel = workspace.newEasel(in: space)
        browser.selectTab(id: stays.id)
        let ids = [("Today tab", today.id), ("Pinned tab", pinned.id), ("Folder", folder.id), ("Note", note.id), ("Sketchbook", easel.id)]

        func pressBackspace() throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}",
                isARepeat: false, keyCode: 51))
            window.sendEvent(event)
        }
        let keyboard = browser.rootView.sidebar.keyboard
        for (name, id) in ids {
            let place = try XCTUnwrap(workspace.items[id]).spaceID
            keyboard.focus(on: .item(id))
            XCTAssertEqual(keyboard.target, .item(id), name)
            try pressBackspace()
            XCTAssertNil(workspace.items[id], "\(name): ⌫ takes it out of the sidebar")
            XCTAssertTrue(keyboard.isFocused, "\(name): the keyboard stays in the sidebar")
            if id == today.id {
                XCTAssertTrue(browser.undoToasts.isEmpty, "Closing a tab needs no toast: ⇧⌘T brings it back")
                XCTAssertTrue(driver.sendKeyEquivalent(characters: "t", modifierFlags: [.command, .shift], keyCode: 17, in: window))
                let reopened = await waitUntil { workspace.visibleTabItems(in: space).contains { ($0.tab?.state.url ?? $0.url)?.path == "/page-b" } }
                XCTAssertTrue(reopened)
                continue
            }
            let toast = try XCTUnwrap(browser.undoToasts.last, "\(name): no Undo toast")
            toast.onUndo?()
            let back = await waitUntil { workspace.items[id] != nil }
            XCTAssertTrue(back, "\(name): Undo brings it back")
            XCTAssertEqual(workspace.items[id]?.spaceID, place, name)
            keyboard.focus(on: .item(id))
            try pressBackspace()
            XCTAssertNil(workspace.items[id], name)
        }

        // Quitting ends the 8 s. After a relaunch none of them is in the sidebar, and no note or drawing is in the store.
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        for (name, id) in ids where id != today.id { XCTAssertNil(browser.workspace.items[id], "\(name) came back after a relaunch") }
        XCTAssertNotNil(browser.workspace.items[stays.id])
        XCTAssertTrue(browser.workspace.items.values.allSatisfy { $0.kind == .tab })
        let store = try XCTUnwrap(browser.workspace.store)
        let notes = await store.storedNotes(), easels = await store.storedEasels()
        XCTAssertEqual(notes.map(\.id), [], "The note is deleted, not put away")
        XCTAssertEqual(easels.map(\.id), [], "The drawing too")
    }
}
