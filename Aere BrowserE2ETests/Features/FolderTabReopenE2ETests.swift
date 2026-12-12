//
//  FolderTabReopenE2ETests.swift
//  Aere BrowserE2ETests
//
//  (Owner 2026-12-12) A tab closed from a Today folder comes back with ⇧⌘T ("Reopen Closed Item") in that folder, at
//  the same place; the folder its close emptied away comes back with it. When the folder can't take it (moved to
//  another Space, removed on purpose since) the tab opens at the top of Today, as any closed tab does.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class FolderTabReopenE2ETests: AereE2ETestCase {
    private var light: [String] { ["-AppleInterfaceStyle", "Light"] }

    /// Today folder "Box" holding tabs a, b, c (in that order), plus a loose Today tab. Returns the ids.
    private func makeFolder(in browser: BrowserWindowController) async throws -> (folder: UUID, tabs: [UUID], loose: UUID) {
        let workspace = browser.workspace
        let space = browser.currentSpace
        var tabs: [UUID] = []
        for path in ["/page-a", "/page-b", "/page-c"] { tabs.append(try await openTabAndWait(fixtureURL(path)).id) }
        let loose = try await openTabAndWait(fixtureURL("/form")).id
        let folder = workspace.newTodayFolder(in: space, name: "Box")
        for (index, id) in tabs.enumerated() {
            XCTAssertTrue(workspace.drop(id, on: .intoFolder(folder.id, index: index), in: space))
        }
        XCTAssertEqual(order(in: folder.id, browser), tabs)
        return (folder.id, tabs, loose)
    }

    private func order(in folderID: UUID, _ browser: BrowserWindowController) -> [UUID] {
        browser.workspace.items.values.filter { $0.parentID == folderID }.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
    }

    private func reopen(_ browser: BrowserWindowController) async -> SidebarItem? {
        browser.reopenClosedTab()
        await browser.waitForReopens()
        return browser.selectedItemID.flatMap { browser.workspace.items[$0] }
    }

    func testAClosedFolderTabComesBackInItsFolderAtTheSamePlace() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let made = try await makeFolder(in: browser)
        let middleURL = workspace.items[made.tabs[1]]?.tab?.state.url

        // The middle tab closes and comes back between its neighbours, selected, with its page.
        browser.closeTab(id: made.tabs[1])
        XCTAssertEqual(order(in: made.folder, browser), [made.tabs[0], made.tabs[2]])
        let reopened1 = await reopen(browser)
        let back = try XCTUnwrap(reopened1)
        XCTAssertEqual(back.parentID, made.folder, "Back in its folder")
        XCTAssertEqual(back.section, .today)
        XCTAssertEqual(order(in: made.folder, browser), [made.tabs[0], back.id, made.tabs[2]], "At the same place")
        XCTAssertEqual(back.url, middleURL)

        // A collapsed folder opens to show the tab that came back.
        workspace.setFolderExpanded(made.folder, false)
        browser.closeTab(id: made.tabs[0])
        let reopened2 = await reopen(browser)
        let first = try XCTUnwrap(reopened2)
        XCTAssertEqual(order(in: made.folder, browser).first, first.id, "The first tab comes back first")
        XCTAssertEqual(workspace.items[made.folder]?.isExpanded, true)

        // A loose tab still comes back at the top of Today.
        browser.closeTab(id: made.loose)
        let reopened3 = await reopen(browser)
        let loose = try XCTUnwrap(reopened3)
        XCTAssertNil(loose.parentID)
        XCTAssertEqual(workspace.todayTree(in: browser.currentSpace, visibleOnly: false).first?.item.id, loose.id)
    }

    func testClosingEveryTabOfAFolderAndReopeningBringsTheFolderBack() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let made = try await makeFolder(in: browser)
        let before = workspace.todayTree(in: space, visibleOnly: false).filter { $0.item.kind == .folder }.map(\.item.id)
        let folderIndex = workspace.todayTree(in: space, visibleOnly: false).filter { $0.depth == 0 }
            .firstIndex { $0.item.id == made.folder }

        for id in made.tabs { browser.closeTab(id: id) }
        XCTAssertNil(workspace.items[made.folder], "The emptied folder goes")

        // The last tab closed comes back first, and its folder with it, in the folder's old place, with its name.
        let reopened4 = await reopen(browser)
        let last = try XCTUnwrap(reopened4)
        XCTAssertEqual(last.parentID, made.folder)
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box")
        XCTAssertEqual(workspace.todayTree(in: space, visibleOnly: false).filter { $0.item.kind == .folder }.map(\.item.id), before)
        XCTAssertEqual(workspace.todayTree(in: space, visibleOnly: false).filter { $0.depth == 0 }
            .firstIndex { $0.item.id == made.folder }, folderIndex, "The folder is back where it was")
        let reopened5 = await reopen(browser)
        let middle = try XCTUnwrap(reopened5)
        let reopened6 = await reopen(browser)
        let first = try XCTUnwrap(reopened6)
        XCTAssertEqual(order(in: made.folder, browser), [first.id, middle.id, last.id], "All three, in their old order")
        XCTAssertEqual([first.id, middle.id, last.id], made.tabs, "Each under its old id")
        let urls = order(in: made.folder, browser).compactMap { workspace.items[$0]?.url?.path }
        XCTAssertEqual(urls, ["/page-a", "/page-b", "/page-c"])

        // What came back is saved.
        _ = relaunchSession(storageID: storageID, arguments: light)
        let relaunched = try self.browser
        XCTAssertEqual(relaunched.workspace.items[made.folder]?.title, "Box")
        XCTAssertEqual(order(in: made.folder, relaunched), [first.id, middle.id, last.id])
    }

    func testATabWhoseFolderWasRemovedOnPurposeOpensAtTheTopOfToday() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let made = try await makeFolder(in: browser)

        // "Remove Folder, Keep Tabs" after the close: the folder is not brought back.
        browser.closeTab(id: made.tabs[0])
        workspace.ungroupFolder(made.folder)
        let reopened7 = await reopen(browser)
        let back = try XCTUnwrap(reopened7)
        XCTAssertNil(workspace.items[made.folder], "A folder removed on purpose stays removed")
        XCTAssertNil(back.parentID)
        XCTAssertEqual(workspace.todayTree(in: space, visibleOnly: false).first?.item.id, back.id)
    }

    func testAFolderEmptiedByAnArchiveComesBackWithTheTab() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let made = try await makeFolder(in: browser)

        // Close one tab while the folder still holds others; then the rest are archived (as auto-archive does), which
        // takes the emptied folder away without this window closing anything.
        browser.closeTab(id: made.tabs[0])
        XCTAssertNotNil(workspace.items[made.folder])
        for id in made.tabs.dropFirst() { workspace.archive(id) }
        XCTAssertNil(workspace.items[made.folder], "The emptied folder goes")

        let reopened = await reopen(browser)
        let back = try XCTUnwrap(reopened)
        XCTAssertEqual(back.parentID, made.folder, "The folder comes back with the tab")
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box")
        XCTAssertEqual(workspace.items[made.folder]?.section, .today)
        XCTAssertEqual(order(in: made.folder, browser), [made.tabs[0]])
        _ = space
    }

    func testAFolderNameTakenSinceGetsANumber() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let made = try await makeFolder(in: browser)
        for id in made.tabs { browser.closeTab(id: id) }
        XCTAssertNil(workspace.items[made.folder])
        let other = try await openTabAndWait(fixtureURL("/form"))
        let newBox = workspace.newTodayFolder(in: space, containing: other.id, name: "Box")
        XCTAssertEqual(newBox.title, "Box")

        let reopened = await reopen(browser)
        let back = try XCTUnwrap(reopened)
        XCTAssertEqual(back.parentID, made.folder)
        XCTAssertEqual(workspace.items[made.folder]?.title, "Box 2", "Two folders never share a name")
        XCTAssertEqual(workspace.items[newBox.id]?.title, "Box")
    }

    func testADeletedFolderComesBackFirstThenItsClosedTabInsideIt() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let made = try await makeFolder(in: browser)

        browser.closeTab(id: made.tabs[0])
        browser.deleteFolder(made.folder)
        XCTAssertNil(workspace.items[made.folder])

        // ⇧⌘T: the folder comes back with what it held when deleted; ⇧⌘T again: the tab closed before goes back in.
        browser.reopenClosedTab()
        await browser.waitForReopens()
        XCTAssertEqual(order(in: made.folder, browser), [made.tabs[1], made.tabs[2]])
        let reopened = await reopen(browser)
        let back = try XCTUnwrap(reopened)
        XCTAssertEqual(back.parentID, made.folder)
        XCTAssertEqual(order(in: made.folder, browser), made.tabs, "Back at its old place")
    }

    func testReopeningInAnotherSpaceOpensTheTabLooseThere() async throws {
        _ = relaunchSession(storageID: UUID(), arguments: light)
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace
        let made = try await makeFolder(in: browser)
        let other = try workspace.createSpace(name: "Elsewhere", theme: .blue, profileID: home.profileID)

        browser.closeTab(id: made.tabs[1])
        browser.switchToSpace(other.id)
        XCTAssertEqual(browser.currentSpaceID, other.id)
        let reopened = await reopen(browser)
        let back = try XCTUnwrap(reopened)
        XCTAssertNil(back.parentID, "Opens loose in the Space in front")
        XCTAssertEqual(back.spaceID, other.id)
        XCTAssertEqual(workspace.todayTree(in: other, visibleOnly: false).first?.item.id, back.id)
        XCTAssertEqual(order(in: made.folder, browser), [made.tabs[0], made.tabs[2]], "The folder is left as it was")
    }
}
