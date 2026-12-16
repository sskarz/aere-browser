@testable import Aere_Browser
import Foundation
import XCTest

/// (Owner 2026-12-12) A tab closed from a Today folder comes back with ⇧⌘T ("Reopen Closed Item") in that folder, at the
/// same place; the folder its close emptied away comes back with it. When the folder can't take it (moved to another
/// Space, removed on purpose since) the tab opens at the top of Today, as any closed tab does.
///
/// Moved from `FolderTabReopenE2ETests` (2026-12-15): the same steps and checks, without a window. The ⇧⌘T key itself is
/// pressed by `NotesE2ETests.testClosedItemsStackPushesOrdersAndSkipsDeletedNotes`.
final class FolderTabReopenUnitTests: WindowTabsTestCase {
    /// Today folder "Box" holding tabs 1, 2, 3 (in that order), plus a loose Today tab.
    private func makeFolder() -> (folder: UUID, tabs: [UUID], loose: UUID) {
        let tabs = [open(1), open(2), open(3)], loose = open(4)
        window.select(loose)
        let folder = workspace.newTodayFolder(in: home, name: "Box")
        for (index, id) in tabs.enumerated() { XCTAssertTrue(workspace.drop(id, on: .intoFolder(folder.id, index: index), in: home)) }
        XCTAssertEqual(order(in: folder.id), tabs)
        return (folder.id, tabs, loose)
    }

    private func order(in folderID: UUID) -> [UUID] {
        workspace.items.values.filter { $0.parentID == folderID }.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
    }

    /// ⇧⌘T; what is selected afterwards.
    private func reopen() async throws -> SidebarItem {
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        return try XCTUnwrap(window.selectedItemID.flatMap { workspace.items[$0] })
    }

    func testAClosedFolderTabComesBackInItsFolderAtTheSamePlace() async throws {
        let made = makeFolder()
        let middleURL = workspace.items[made.tabs[1]]?.tab?.state.url

        // The middle tab closes and comes back between its neighbours, selected, with its page.
        window.close(made.tabs[1])
        XCTAssertEqual(order(in: made.folder), [made.tabs[0], made.tabs[2]])
        let back = try await reopen()
        XCTAssertEqual(back.parentID, made.folder, "Back in its folder")
        XCTAssertEqual(back.section, .today)
        XCTAssertEqual(order(in: made.folder), [made.tabs[0], back.id, made.tabs[2]], "At the same place")
        XCTAssertEqual(back.url, middleURL)

        // A collapsed folder opens to show the tab that came back.
        workspace.setFolderExpanded(made.folder, false)
        window.close(made.tabs[0])
        let first = try await reopen()
        XCTAssertEqual(order(in: made.folder).first, first.id, "The first tab comes back first")
        XCTAssertEqual(workspace.items[made.folder]?.isExpanded, true)

        // A loose tab still comes back at the top of Today.
        window.close(made.loose)
        let loose = try await reopen()
        XCTAssertNil(loose.parentID)
        XCTAssertEqual(workspace.todayTree(in: home, visibleOnly: false).first?.item.id, loose.id)
    }

    func testClosingEveryTabOfAFolderAndReopeningBringsTheFolderBack() async throws {
        let space = home
        let made = makeFolder()
        let before = workspace.todayTree(in: space, visibleOnly: false).filter { $0.item.kind == .folder }.map(\.item.id)
        let folderIndex = workspace.todayTree(in: space, visibleOnly: false).filter { $0.depth == 0 }
            .firstIndex { $0.item.id == made.folder }

        for id in made.tabs { window.close(id) }
        XCTAssertNil(workspace.items[made.folder], "The emptied folder goes")

        // The last tab closed comes back first, and its folder with it, in the folder's old place, with its name.
        let last = try await reopen()
        XCTAssertEqual(last.parentID, made.folder)
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box")
        XCTAssertEqual(workspace.todayTree(in: space, visibleOnly: false).filter { $0.item.kind == .folder }.map(\.item.id), before)
        XCTAssertEqual(workspace.todayTree(in: space, visibleOnly: false).filter { $0.depth == 0 }
            .firstIndex { $0.item.id == made.folder }, folderIndex, "The folder is back where it was")
        let middle = try await reopen()
        let first = try await reopen()
        XCTAssertEqual(order(in: made.folder), [first.id, middle.id, last.id], "All three, in their old order")
        XCTAssertEqual([first.id, middle.id, last.id], made.tabs, "Each under its old id")
        let urls = order(in: made.folder).compactMap { workspace.items[$0]?.url?.path }
        XCTAssertEqual(urls, ["/1", "/2", "/3"])

        // What came back is saved.
        try await relaunch()
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box")
        XCTAssertEqual(order(in: made.folder), [first.id, middle.id, last.id])
    }

    func testATabWhoseFolderWasRemovedOnPurposeOpensAtTheTopOfToday() async throws {
        let space = home
        let made = makeFolder()

        // "Remove Folder, Keep Tabs" after the close: the folder is not brought back.
        window.close(made.tabs[0])
        workspace.ungroupFolder(made.folder)
        let back = try await reopen()
        XCTAssertNil(workspace.items[made.folder], "A folder removed on purpose stays removed")
        XCTAssertNil(back.parentID)
        XCTAssertEqual(workspace.todayTree(in: space, visibleOnly: false).first?.item.id, back.id)
    }

    func testAFolderEmptiedByAnArchiveComesBackWithTheTab() async throws {
        let space = home
        let made = makeFolder()

        // Close one tab while the folder still holds others; then the rest are archived (as auto-archive does), which
        // takes the emptied folder away without this window closing anything.
        window.close(made.tabs[0])
        XCTAssertNotNil(workspace.items[made.folder])
        for id in made.tabs.dropFirst() { workspace.archive(id) }
        XCTAssertNil(workspace.items[made.folder], "The emptied folder goes")

        let back = try await reopen()
        XCTAssertEqual(back.parentID, made.folder, "The folder comes back with the tab")
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box")
        XCTAssertEqual(workspace.items[made.folder]?.section, .today)
        XCTAssertEqual(order(in: made.folder), [made.tabs[0]])
    }

    func testAFolderNameTakenSinceGetsANumber() async throws {
        let space = home
        let made = makeFolder()
        for id in made.tabs { window.close(id) }
        XCTAssertNil(workspace.items[made.folder])
        let newBox = workspace.newTodayFolder(in: space, containing: open(5), name: "Box")
        XCTAssertEqual(newBox.title, "Box")

        let back = try await reopen()
        XCTAssertEqual(back.parentID, made.folder)
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box 2", "Two folders never share a name")
        XCTAssertEqual(workspace.items[newBox.id]?.title, "Box")
    }

    func testADeletedFolderComesBackFirstThenItsClosedTabInsideIt() async throws {
        let made = makeFolder()

        window.close(made.tabs[0])
        XCTAssertNotNil(window.tabs.deleteFolder(made.folder))
        XCTAssertNil(workspace.items[made.folder])

        // ⇧⌘T: the folder comes back with what it held when deleted; ⇧⌘T again: the tab closed before goes back in.
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertEqual(order(in: made.folder), [made.tabs[1], made.tabs[2]])
        let back = try await reopen()
        XCTAssertEqual(back.parentID, made.folder)
        XCTAssertEqual(order(in: made.folder), made.tabs, "Back at its old place")
    }

    func testReopeningInAnotherSpaceOpensTheTabLooseThere() async throws {
        let home = home
        let made = makeFolder()
        let other = try workspace.createSpace(name: "Elsewhere", theme: .blue, profileID: home.profileID)

        window.close(made.tabs[1])
        window.switchToSpace(other.id)
        XCTAssertEqual(window.currentSpaceID, other.id)
        let back = try await reopen()
        XCTAssertNil(back.parentID, "Opens loose in the Space in front")
        XCTAssertEqual(back.spaceID, other.id)
        XCTAssertEqual(workspace.todayTree(in: other, visibleOnly: false).first?.item.id, back.id)
        XCTAssertEqual(order(in: made.folder), [made.tabs[0], made.tabs[2]], "The folder is left as it was")
    }

    /// Renaming a folder cleans the name as Space and profile names are (control and bidi characters out, line breaks to
    /// spaces) and keeps it under the same length.
    func testFolderRenameCleansTheNameLikeSpaceNames() throws {
        let tab = open(1)
        workspace.pin(tab)
        let folder = workspace.newFolder(in: home, containing: tab, name: "Box")
        try workspace.renameFolder(folder.id, to: "  Tri\u{202E}ps\n\u{0007}2026  ")
        XCTAssertEqual(folder.title, "Trips 2026", "Cleaned like a Space name")
        XCTAssertThrowsError(try workspace.renameFolder(folder.id, to: String(repeating: "x", count: Workspace.maxNameLength + 1)))
        XCTAssertEqual(folder.title, "Trips 2026", "A too-long name is refused")
        XCTAssertThrowsError(try workspace.renameFolder(folder.id, to: "\u{202E}\u{200B}"), "Only invisible characters: empty")
    }
}
