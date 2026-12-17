//
//  SpacesSidebarE2ETests+Playtest.swift
//  Aere BrowserE2ETests
//
//  (Playtest 2026-12-12, area A: tabs and Spaces) Probes for bugs a code-reading pass suspected, each first seen to
//  fail on the unchanged code: ⇧⌘T keeps the closed tab's back / forward list; Delete Space asks first when the Space
//  holds anything; Move to Space keeps a pinned tab pinned; a Today folder left empty by a pin / move goes; the tab
//  row's Copy URL; folder names cleaned like Space names; Archive Tab from the row menu picks the neighbour.
//

@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

extension SpacesSidebarE2ETests {
    private var playtestLight: [String] { ["-AppleInterfaceStyle", "Light"] }

    /// ⇧⌘T brings a closed Today tab back with its back / forward list (as Duplicate and the archive do), loose and
    /// from inside a Today folder.
    func testReopenClosedTabKeepsBackForwardHistory() async throws {
        _ = relaunchSession(storageID: nil, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace

        // A loose Today tab: A, then B in the same tab.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        tab.load(fixtureURL("/page-b"))
        let onB = await waitUntil { tab.state.url?.path == "/page-b" && !tab.state.isLoading && tab.state.canGoBack }
        XCTAssertTrue(onB, "Positive control: the tab has history")
        browser.closeTab(id: tab.id)
        XCTAssertNil(workspace.items[tab.id])
        browser.reopenClosedTab()
        await browser.waitForReopens()
        let reopened = try XCTUnwrap(browser.selectedTab, "The reopened tab is selected")
        let loaded = await waitUntil { reopened.state.url?.path == "/page-b" && !reopened.state.isLoading }
        XCTAssertTrue(loaded, "It shows the page it closed on: \(String(describing: reopened.state.url))")
        let hasBack = await waitUntil { reopened.state.canGoBack }
        XCTAssertTrue(hasBack, "⇧⌘T keeps the back list")
        reopened.goBack()
        let backToA = await waitUntil { reopened.state.url?.path == "/page-a" && !reopened.state.isLoading }
        XCTAssertTrue(backToA, "Back goes to the page before: \(String(describing: reopened.state.url))")

        // A tab inside a Today folder (reopens through its spot).
        let first = try await openTabAndWait(fixtureURL("/page-c"))
        let inFolder = try await openTabAndWait(fixtureURL("/page-a"))
        let folder = workspace.newTodayFolder(in: browser.currentSpace, containing: first.id, name: "Trip")
        workspace.move(inFolder.id, to: .today, parentID: folder.id, index: nil, in: browser.currentSpace)
        inFolder.load(fixtureURL("/page-b"))
        let folderOnB = await waitUntil { inFolder.state.url?.path == "/page-b" && !inFolder.state.isLoading && inFolder.state.canGoBack }
        XCTAssertTrue(folderOnB)
        browser.closeTab(id: inFolder.id)
        browser.reopenClosedTab()
        await browser.waitForReopens()
        let again = try XCTUnwrap(browser.selectedTab)
        XCTAssertEqual(workspace.items[again.id]?.parentID, folder.id, "Back in its folder")
        let againBack = await waitUntil { again.state.canGoBack && again.state.url?.path == "/page-b" }
        XCTAssertTrue(againBack, "…with its back list")
    }

    /// (Playtest review) A tab closed while a navigation is still pending comes back on the page it was going to (loaded
    /// plainly, not a back / forward list that ends on the old page or holds nothing); the back / forward list only
    /// follows into the profile it was closed in; only the newest closed tabs keep a list.
    func testReopenClosedTabDuringAPendingNavigationAndAcrossProfiles() async throws {
        _ = relaunchSession(storageID: nil, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace
        fixtureServer.registerRoute("/playtest-slow") { _ in
            LocalHTTPFixtureServer.HTTPResponse(body: Data("<!doctype html><title>Slow</title><h1>SLOW</h1>".utf8), delay: 2)
        }
        let slow = fixtureURL("/playtest-slow")

        // A: on page A, a slow link is pending when the tab closes.
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        tab.load(slow)
        let pending = await waitUntil { tab.state.isLoading && tab.state.url?.path == "/playtest-slow" }
        XCTAssertTrue(pending, "Positive control: the navigation is still pending")
        browser.closeTab(id: tab.id)
        browser.reopenClosedTab()
        await browser.waitForReopens()
        let reopened = try XCTUnwrap(browser.selectedTab)
        let onSlow = await waitUntil(timeout: 10) {
            reopened.state.url?.path == "/playtest-slow" && !reopened.state.isLoading && reopened.state.title == "Slow"
        }
        XCTAssertTrue(onSlow, "It loads the page it was going to: \(String(describing: reopened.state.url)) \(reopened.state.title)")

        // B: a new tab closed before anything committed.
        let fresh = try browser.openTab(url: slow)
        let freshPending = await waitUntil { fresh.state.isLoading }
        XCTAssertTrue(freshPending)
        browser.closeTab(id: fresh.id)
        browser.reopenClosedTab()
        await browser.waitForReopens()
        let again = try XCTUnwrap(browser.selectedTab)
        let notBlank = await waitUntil(timeout: 10) { again.state.title == "Slow" && !again.state.isLoading }
        XCTAssertTrue(notBlank, "Not a blank page: \(String(describing: again.state.url)) \(again.state.title)")

        // The back / forward list doesn't follow into another profile's Space switched to before the reopen runs.
        let personal = browser.currentSpace
        let made = try workspace.createProfileWithSpace(name: "Work")
        browser.switchToSpace(personal.id)
        let withHistory = try await openTabAndWait(fixtureURL("/page-a"))
        withHistory.load(fixtureURL("/page-b"))
        let onB = await waitUntil { withHistory.state.url?.path == "/page-b" && !withHistory.state.isLoading && withHistory.state.canGoBack }
        XCTAssertTrue(onB)
        browser.closeTab(id: withHistory.id)
        browser.reopenClosedTab()  // takes Personal's entry; the reopen itself runs a turn later
        browser.switchToSpace(made.space.id)
        await browser.waitForReopens()
        let crossed = try XCTUnwrap(workspace.todayItems(in: made.space).first)
        XCTAssertEqual(crossed.profileID, made.profile.id)
        let crossedTab = try XCTUnwrap(workspace.tab(for: crossed))
        browser.selectTab(id: crossed.id)
        let crossedLoaded = await waitUntil { crossedTab.state.url?.path == "/page-b" && !crossedTab.state.isLoading }
        XCTAssertTrue(crossedLoaded)
        XCTAssertFalse(crossedTab.state.canGoBack, "Personal's back list stays out of the Work profile")

        // Only the newest closed tabs keep their back / forward list.
        var stack = ClosedItemsStack()
        for index in 0..<(ClosedItemsStack.historyLimit + 3) {
            stack.push(.tab(url: URL(string: "https://example.com/\(index)")!, history: Data([UInt8(index)])))
        }
        let kept = stack.items.map { item -> Bool in if case .tab(_, _, let history, _) = item { history != nil } else { false } }
        XCTAssertEqual(kept, Array(repeating: false, count: 3) + Array(repeating: true, count: ClosedItemsStack.historyLimit))
    }

    /// (Managing things) New, edit and delete a Space without its dot, and rename it from the dot.
    func testSpacesFromTheCommandBarAndRenameOnTheDot() async throws {
        let browser = try browser, window = try XCTUnwrap(browser.window)
        let workspace = browser.workspace
        let only = browser.currentSpace
        try runCommand("delete space", in: browser)
        XCTAssertEqual(browser.rootView.pageNotice.message, "“\(only.name)” is the only Space, so it stays.")
        XCTAssertEqual(workspace.visibleSpaces.count, 1)

        try runCommand("new space", in: browser)
        let name = try textField("aere.spaceNameInput", in: window)
        driver.typeText("Trips", into: name)
        XCTAssertTrue(driver.performTextCommand(#selector(NSResponder.insertNewline(_:)), in: name))
        let trips = try XCTUnwrap(workspace.visibleSpaces.first { $0.name == "Trips" })
        XCTAssertEqual(browser.currentSpaceID, trips.id)

        try runCommand("edit space", in: browser)
        XCTAssertEqual(try textField("aere.spaceNameInput", in: window).stringValue, "Trips")
        browser.dismissOverlay()

        try chooseMenuItem("aere.menu.renameSpace", for: .space(trips.id), in: browser)
        let rename = try textField("aere.renameInput", in: window)
        XCTAssertEqual(rename.stringValue, "Trips")
        driver.typeText(only.name, into: rename)
        XCTAssertTrue(driver.pressElement(identifier: "aere.renameSaveButton", in: window))
        XCTAssertEqual(workspace.space(trips.id)?.name, "Trips", "Names are unique: the card says so and stays")
        driver.typeText("Journeys", into: rename)
        XCTAssertTrue(driver.pressElement(identifier: "aere.renameSaveButton", in: window))
        XCTAssertEqual(workspace.space(trips.id)?.name, "Journeys")
        XCTAssertEqual(workspace.space(trips.id)?.theme, trips.theme, "Only the name changed")

        try runCommand("delete space", in: browser)
        XCTAssertNotNil(workspace.space(trips.id), "An empty Space has a name, a colour and settings to lose: it asks too")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteConfirm", in: window))
        XCTAssertNil(workspace.space(trips.id))
        XCTAssertEqual(browser.currentSpaceID, only.id)
    }

    /// Delete Space asks first (its pinned tabs, notes and Sketchbooks go with it); Cancel keeps it, Delete removes it. An empty
    /// Space asks too. The Space editor's Delete asks the same way.
    func testDeleteSpaceAsksFirst() async throws {
        let window = relaunchSession(storageID: nil, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace

        let full = try workspace.createSpace(name: "Doomed", theme: .blue)
        browser.switchToSpace(full.id)
        let pinned = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.pin(pinned.id)
        browser.switchToSpace(home.id)

        // The menu asks; Cancel keeps everything.
        try chooseMenuItem("aere.menu.deleteSpace", for: .space(full.id), in: browser)
        XCTAssertNotNil(workspace.space(full.id), "A Space with a pinned tab isn't deleted without asking")
        XCTAssertNotNil(workspace.items[pinned.id])
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceDeleteCard", in: window), "The confirm card shows")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteCancel", in: window))
        let cancelled = await waitUntil { self.driver.findView(identifier: "aere.spaceDeleteCard", in: window) == nil }
        XCTAssertTrue(cancelled)
        XCTAssertNotNil(workspace.space(full.id), "Cancel keeps the Space")
        XCTAssertNotNil(workspace.items[pinned.id], "…and its pinned tab")

        // The editor's Delete Space asks too; Delete removes it.
        browser.showSpaceEditor(editing: full.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteButton", in: window))
        XCTAssertNotNil(workspace.space(full.id), "The editor's Delete asks first too")
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceDeleteCard", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteConfirm", in: window))
        XCTAssertNil(workspace.space(full.id), "Delete removes it")
        XCTAssertNil(workspace.items[pinned.id])
        let closed = await waitUntil { self.driver.findView(identifier: "aere.spaceDeleteCard", in: window) == nil }
        XCTAssertTrue(closed)

        // An empty one asks as well: it can't be undone.
        let empty = try workspace.createSpace(name: "Empty", theme: .red)
        try chooseMenuItem("aere.menu.deleteSpace", for: .space(empty.id), in: browser)
        XCTAssertNotNil(workspace.space(empty.id))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceDeleteConfirm", in: window))
        XCTAssertNil(workspace.space(empty.id))
    }

    /// Move to Space keeps a pinned tab pinned (at the top of the target's Pinned, top level, even from a folder); a
    /// Today tab still lands at the top of the target's Today.
    func testMoveToSpaceKeepsAPinnedTabPinned() async throws {
        _ = relaunchSession(storageID: nil, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace
        let home = browser.currentSpace
        let other = try workspace.createSpace(name: "Other", theme: .blue)
        browser.switchToSpace(other.id)
        let there = try await openTabAndWait(fixtureURL("/page-c"))
        workspace.pin(there.id)
        browser.switchToSpace(home.id)

        let pinned = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.pin(pinned.id)
        try chooseMenuItem("aere.menu.moveToSpace.Other", for: .item(pinned.id), in: browser)
        XCTAssertEqual(try item(pinned.id).spaceID, other.id)
        XCTAssertEqual(try item(pinned.id).section, .pinned, "A pinned tab stays pinned")
        XCTAssertNil(try item(pinned.id).parentID)
        XCTAssertEqual(workspace.pinnedTree(in: other, visibleOnly: false).first?.item.id, pinned.id, "At the top of Pinned")
        // (2026-12-14, owner's ask) The window follows the tab to Other, the tab selected.
        XCTAssertEqual(browser.currentSpaceID, other.id, "Move to Space follows the tab")
        XCTAssertEqual(browser.selectedTabID, pinned.id)
        browser.switchToSpace(home.id)

        // From a pinned folder: top level of the target's Pinned.
        let nested = try await openTabAndWait(fixtureURL("/page-b"))
        workspace.pin(nested.id)
        let box = workspace.newFolder(in: home, containing: nested.id, name: "Box")
        XCTAssertEqual(try item(nested.id).parentID, box.id)
        try chooseMenuItem("aere.menu.moveToSpace.Other", for: .item(nested.id), in: browser)
        XCTAssertEqual(try item(nested.id).section, .pinned)
        XCTAssertNil(try item(nested.id).parentID, "Out of its folder (the folder isn't in that Space)")
        XCTAssertEqual(try item(nested.id).spaceID, other.id)
        XCTAssertEqual(workspace.pinnedTree(in: other, visibleOnly: false).first?.item.id, nested.id)
        browser.switchToSpace(home.id)

        // A Today tab still goes to Today.
        let loose = try await openTabAndWait(fixtureURL("/page-a?today"))
        try chooseMenuItem("aere.menu.moveToSpace.Other", for: .item(loose.id), in: browser)
        XCTAssertEqual(try item(loose.id).section, .today)
        XCTAssertEqual(workspace.todayItems(in: other).first?.id, loose.id)
    }

    /// A Today folder whose last tab leaves by Pin, Add to Favorites, Move to Space or a move into another folder goes
    /// (as it does when its last tab closes or is archived).
    func testTodayFolderEmptiedByAMoveGoes() async throws {
        _ = relaunchSession(storageID: nil, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace
        let space = browser.currentSpace
        let other = try workspace.createSpace(name: "Other", theme: .blue)
        let keep = try await openTabAndWait(fixtureURL("/page-c"))  // keeps Today non-empty

        func folderWithOneTab(_ name: String) async throws -> (folder: UUID, tab: UUID) {
            let tab = try await openTabAndWait(fixtureURL("/page-a?\(name)"))
            let folder = workspace.newTodayFolder(in: space, containing: tab.id, name: name)
            XCTAssertEqual(workspace.items[tab.id]?.parentID, folder.id)
            return (folder.id, tab.id)
        }

        let pinned = try await folderWithOneTab("Pinned")
        try chooseMenuItem("aere.menu.pin", for: .item(pinned.tab), in: browser)
        XCTAssertNil(workspace.items[pinned.folder], "Pin: the emptied folder goes")

        let favorite = try await folderWithOneTab("Favorite")
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(favorite.tab), in: browser)
        XCTAssertNil(workspace.items[favorite.folder], "Add to Favorites: the emptied folder goes")

        let moved = try await folderWithOneTab("Moved")
        try chooseMenuItem("aere.menu.moveToSpace.Other", for: .item(moved.tab), in: browser)
        XCTAssertNil(workspace.items[moved.folder], "Move to Space: the emptied folder goes")
        XCTAssertEqual(workspace.items[moved.tab]?.spaceID, other.id)
        XCTAssertEqual(browser.currentSpaceID, other.id, "Move to Space follows the tab")
        browser.switchToSpace(space.id)

        let left = try await folderWithOneTab("Left")
        let target = try await folderWithOneTab("Target")
        try chooseMenuItem("aere.menu.moveToTodayFolder.Target", for: .item(left.tab), in: browser)
        XCTAssertEqual(workspace.items[left.tab]?.parentID, target.folder)
        XCTAssertNil(workspace.items[left.folder], "Move to Folder: the emptied folder goes")
        XCTAssertNotNil(workspace.items[target.folder], "The folder it went into stays")

        // A drop out of the folder (the drag's path) too.
        let dragged = try await folderWithOneTab("Dragged")
        XCTAssertTrue(workspace.drop(dragged.tab, on: .before(keep.id), in: space))
        XCTAssertNil(workspace.items[dragged.folder], "Drag out: the emptied folder goes")

        // An empty folder made on purpose (New Folder in Today with nothing) is left alone by moves elsewhere.
        let made = workspace.newTodayFolder(in: space, name: "Fresh")
        let other2 = try await folderWithOneTab("Other2")
        try chooseMenuItem("aere.menu.pin", for: .item(other2.tab), in: browser)
        XCTAssertNotNil(workspace.items[made.id], "Only the folder the tab left is removed")
    }

    /// The tab row's menu has Copy URL (the same copy as ⇧⌘C: the private test pasteboard, credentials dropped), for
    /// a tab that isn't selected and for an unloaded pinned tab.
    func testTabRowMenuCopiesTheTabsURL() async throws {
        _ = relaunchSession(storageID: nil, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace
        let a = try await openTabAndWait(fixtureURL("/page-a?row=1"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        XCTAssertEqual(browser.selectedTabID, b.id)
        XCTAssertTrue(menuIdentifiers(for: .item(a.id), in: browser).contains("aere.menu.copyURL"),
                      "\(menuIdentifiers(for: .item(a.id), in: browser))")
        try chooseMenuItem("aere.menu.copyURL", for: .item(a.id), in: browser)
        XCTAssertEqual(URLCopier.copied.last?.absoluteString, a.state.url?.absoluteString, "The row's tab, not the selected one")
        XCTAssertEqual(URLCopier.pasteboard.string(forType: .string), a.state.url?.absoluteString)

        // An unloaded pinned tab copies its address.
        workspace.pin(a.id)
        browser.closeTab(id: a.id)  // unloads it
        XCTAssertNotEqual(workspace.items[a.id]?.tab?.isLoaded, true, "Unloaded")
        try chooseMenuItem("aere.menu.copyURL", for: .item(a.id), in: browser)
        XCTAssertEqual(URLCopier.copied.last?.path, "/page-a")
        XCTAssertNotEqual(workspace.items[a.id]?.tab?.isLoaded, true, "Copying doesn't load it")
    }

    /// Archive Tab from the row menu moves the selection to the neighbour (as Close Tab does) and saves it.
    func testArchiveTabFromTheMenuSelectsTheNeighbour() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID, arguments: playtestLight)
        let browser = try browser
        let workspace = browser.workspace
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        let c = try await openTabAndWait(fixtureURL("/page-c"))
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).map(\.id), [c.id, b.id, a.id])
        browser.selectTab(id: b.id)
        try chooseMenuItem("aere.menu.archive", for: .item(b.id), in: browser)
        XCTAssertNil(workspace.items[b.id])
        XCTAssertEqual(browser.selectedTabID, a.id, "The neighbour below takes the selection, as with Close Tab")
        XCTAssertEqual(browser.currentSpace.selectedItemID, a.id, "…and it is saved")
    }
}
