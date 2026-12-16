@testable import Aere_Browser
import Foundation
import XCTest

/// One window without views on a real `Workspace` and database, with a fake web engine.
class WindowTabsTestCase: AereUnitTestCase {
    private let storage = FileManager.default.temporaryDirectory.appendingPathComponent("window-tabs-\(UUID().uuidString)", isDirectory: true)
    private(set) var store: AereStore!
    private(set) var engine: FakeTabEngine!
    private(set) var workspace: Workspace!
    private(set) var window: FakeWindow!
    var home: Space { workspace.defaultSpace }

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try await launch()
    }

    private func launch() async throws {
        let opened = try await AereStore.open(at: storage.appendingPathComponent("aere.sqlite"))
        store = opened.0
        engine = FakeTabEngine()
        workspace = Workspace(store: opened.0, snapshot: opened.1, engine: engine, hibernationThreshold: 1800, archiveThreshold: 43200)
        window = FakeWindow(workspace: workspace)
    }

    // Not the async `tearDown` (see `WorkspaceRandomTestCase`).
    override func tearDownWithError() throws {
        workspace?.shutdown()
        store?.close()
        AereArtifacts.resetForTests()
        UnitTestDefaults.remove([OpenedNameAddresses.defaultsKey])
        try? FileManager.default.removeItem(at: storage)
        try super.tearDownWithError()
    }

    /// A new tab at the top of Today.
    func open(_ number: Int, in space: Space? = nil) -> UUID {
        let item = workspace.openTab(url: URL(string: "https://site.example/\(number)")!, in: space ?? home, after: nil, load: true)
        engine.finishLoads()
        return item.id
    }

    /// Quits and starts again from the database.
    func relaunch() async throws {
        workspace.shutdown()
        store.close()
        try await launch()
    }
}

/// Bug class: a window that shows the wrong thing, or nothing, after a close, a delete or ⇧⌘T. The real `WindowTabs` and
/// `Workspace` with a fake web engine: the rules the random test can't name one by one, and the bugs it led to.
final class WindowTabsUnitTests: WindowTabsTestCase {
    // MARK: docs/bugs-and-lessons.md 2216 to 2218

    func testDeletingTheSpaceInFrontShowsATabOfTheNextOne() throws {
        let tab = open(1)
        let space = try workspace.createSpace(name: "Second", theme: SpaceTheme.allCases[0], profileID: home.profileID)
        window.switchToSpace(space.id)
        window.select(open(2, in: space))
        workspace.hibernationSweep(now: Date().addingTimeInterval(3600))
        XCTAssertEqual(workspace.items[tab]?.tab?.isLoaded, false)
        try workspace.deleteSpace(space.id)
        XCTAssertEqual(window.currentSpaceID, home.id)
        XCTAssertEqual(window.selectedItemID, tab, "the window is empty")
        XCTAssertEqual(workspace.items[tab]?.tab?.isLoaded, true)
    }

    func testADeletedFolderComesBackAfterItsSpaceMovedToAnotherProfile() async throws {
        let tab = open(1)
        let folder = workspace.newFolder(in: home, parentID: nil, containing: tab)
        XCTAssertNotNil(window.tabs.deleteFolder(folder.id))
        let other = try workspace.createProfileWithSpace(name: "Work").profile
        try workspace.updateSpace(home.id, name: home.name, theme: home.theme, profileID: other.id)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertNotNil(workspace.items[folder.id], "⇧⌘T doesn't find the folder")
        XCTAssertEqual(workspace.items[tab]?.profileID, other.id)
    }

    func testAPinnedNoteComesBackAfterItsSpaceMovedToAnotherProfile() async throws {
        _ = open(1)
        let note = try XCTUnwrap(workspace.newNote(in: home)).id
        workspace.pin(note)
        window.close(note)
        let other = try workspace.createProfileWithSpace(name: "Work").profile
        try workspace.updateSpace(home.id, name: home.name, theme: home.theme, profileID: other.id)
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertEqual(window.selectedItemID, note)
    }

    func testAPinnedTabClosedInOneWindowLoadsAgainInTheOther() {
        _ = open(2)
        let tab = open(1)
        workspace.pin(tab)
        window.select(tab)
        let other = FakeWindow(workspace: workspace)
        other.select(tab)
        window.close(tab)
        XCTAssertEqual(other.selectedItemID, tab)
        XCTAssertEqual(workspace.items[tab]?.tab?.isLoaded, true, "the other window shows an empty page")
    }

    func testTheTabOnScreenLoadsAgainWhenItsSpaceChangesProfile() throws {
        let tab = open(1)
        window.select(tab)
        let other = try workspace.createProfileWithSpace(name: "Work").profile
        try workspace.updateSpace(home.id, name: home.name, theme: home.theme, profileID: other.id)
        XCTAssertEqual(window.selectedItemID, tab)
        XCTAssertEqual(workspace.items[tab]?.tab?.isLoaded, true, "the window shows an empty page")
    }

    func testAWindowBehindDoesntChangeWhatTheSpaceRemembers() throws {
        let kept = open(1), closed = open(2)
        _ = open(3)
        let behind = FakeWindow(workspace: workspace)
        behind.select(closed)
        window.select(kept)
        window.close(closed)
        XCTAssertNotEqual(behind.selectedItemID, closed)
        XCTAssertEqual(home.selectedItemID, kept, "the Space remembers what the window behind fell back to")
    }

    /// A tab shown on purpose without its page (Aere opens a link first) stays that way until it is told to load.
    func testARestoredSelectionThatWaitsIsNotLoadedByAChange() {
        let tab = open(1)
        workspace.hibernationSweep(now: Date().addingTimeInterval(3600))
        window.tabs.selectWithoutWaking(tab)
        _ = open(2)
        XCTAssertEqual(workspace.items[tab]?.tab?.isLoaded, false)
        window.tabs.wakeSelection()
        XCTAssertEqual(workspace.items[tab]?.tab?.isLoaded, true)
    }

    // MARK: What a close or a delete selects

    func testASpaceWithoutASelectionShowsATabThatIsInSight() throws {
        let shown = open(1)
        let hidden = open(2)
        let folder = workspace.newTodayFolder(in: home, containing: hidden)
        workspace.setFolderExpanded(folder.id, false)
        XCTAssertEqual(workspace.todayItems(in: home).map(\.id), [hidden, shown])
        let space = try workspace.createSpace(name: "Second", theme: SpaceTheme.allCases[0], profileID: home.profileID)
        let first = home.id
        window.switchToSpace(space.id)
        window.switchToSpace(first)
        XCTAssertEqual(window.selectedItemID, shown, "the selected tab is in a closed folder")
        XCTAssertEqual(workspace.space(first)?.selectedItemID, shown, "the Space doesn't remember it")
    }

    func testClosingSelectsTheTabBelowThenTheOneAbove() {
        let last = open(1), middle = open(2), first = open(3)
        window.select(middle)
        window.close(middle)
        XCTAssertEqual(window.selectedItemID, last)
        window.close(last)
        XCTAssertEqual(window.selectedItemID, first)
        window.close(first)
        XCTAssertNil(window.selectedItemID)
    }

    func testClosingAPopupSelectsItsOpener() throws {
        let opener = open(1)
        _ = open(2)
        let tab = try XCTUnwrap(workspace.items[opener]?.tab as? FakeTab)
        let popup = engine.makePopup(of: tab, url: URL(string: "https://site.example/popup")!)
        workspace.tab(tab, didOpen: popup, inBackground: true)
        _ = open(3)
        window.select(popup.id)
        window.close(popup.id)
        XCTAssertEqual(window.selectedItemID, opener)
    }

    func testDeletingTheSketchbookOnTopSelectsTheTabBelowIt() throws {
        let tab = open(1)
        let sketchbook = try XCTUnwrap(workspace.newEasel(in: home)).id
        window.select(sketchbook)
        XCTAssertEqual(workspace.todayItems(in: home).first?.id, sketchbook)
        window.tabs.leaveBeforeDeleting(sketchbook)
        XCTAssertEqual(window.selectedItemID, tab)
        XCTAssertEqual(home.selectedItemID, tab, "the Space remembers a Sketchbook that is gone")
    }

    func testAPaneThatCantBeReplacedStaysSelected() throws {
        let left = open(1), right = open(2)
        window.select(left)
        _ = try workspace.addToSplit(right, joining: left, in: home, at: nil, layout: SplitLayout.allCases[0])
        XCTAssertThrowsError(try window.tabs.replaceInSplit(left, with: right))
        XCTAssertEqual(window.selectedItemID, left)
    }

    // MARK: ⇧⌘T

    /// A note comes back from the archive, which takes a moment; a tab comes back at once. Two quick ⇧⌘T keep their order.
    func testQuickReopensComeBackInTheOrderTheyWereClosed() async throws {
        let tab = open(1)
        let note = try XCTUnwrap(workspace.newNote(in: home)).id
        let page = workspace.items[tab]?.tab?.state.url
        window.close(tab)
        window.close(note)
        XCTAssertNil(workspace.items[note])
        window.tabs.reopenClosed()
        window.tabs.reopenClosed()
        await window.tabs.waitForReopens()
        XCTAssertNotNil(workspace.items[note])
        XCTAssertEqual(window.selectedItemID.flatMap { workspace.items[$0]?.tab?.state.url }, page, "the tab came back last, so it is selected")
        XCTAssertEqual(workspace.todayItems(in: home).count, 2)
    }
}
