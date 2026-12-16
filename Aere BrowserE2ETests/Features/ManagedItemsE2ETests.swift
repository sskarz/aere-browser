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
            ("Today tab", .item(today.id), [.rename, .close], ["has no rename"]),  // PR 2: Today / pinned tabs
            ("Pinned tab", .item(pinned.id), [.rename, .close, .delete],
             ["has no rename", "has no delete"]),  // PR 2: Today / pinned tabs
            ("Favorite", .item(favorite.id), [.rename, .close, .delete],
             ["has no rename", "has no delete"]),  // PR 2: Today / pinned tabs
            ("Folder", .item(folder.id), [.rename, .delete], []),
            ("Note", .item(note.id), [.close, .delete], []),
            ("Sketchbook", .item(easel.id), [.rename, .close, .delete], []),
            ("Space", .space(space.id), [.rename, .delete],
             ["has no rename", "no separator before “Delete Space”"]),  // PR 2: Spaces
        ]
        for entry in menus {
            let menu = try XCTUnwrap(browser.menu(for: entry.target), "\(entry.name) has no right-click menu")
            XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: entry.needs), entry.problems,
                           "\(entry.name): \(menu.items.map(\.title))")
        }
    }
}
