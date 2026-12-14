@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Spaces and the sidebar: Space editor and switching, pinning / folders / moves, session restore, hibernation, the archive,
/// sidebar drag and drop, and rapid-fire stress.
@MainActor
final class SpacesSidebarE2ETests: AereE2ETestCase {
    /// Space editor creates a Space and switching swaps sidebar and bezel; pin / favorite / folders / move-to-Space through context menus.
    ///
    /// Merged from: SpacesSidebarSmokeE2ETests.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel, SpacesSidebarSmokeE2ETests.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus.
    func testSpaceEditorPinningFoldersAndMoves() async throws {
        try await freshScenario("SpacesSidebarSmoke.testSpaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel", first: true) { try await self.spacesSidebarSmoke_spaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel() }
        try await freshScenario("SpacesSidebarSmoke.testPinFavoriteFoldersAndMoveToSpaceThroughContextMenus") { try await self.spacesSidebarSmoke_pinFavoriteFoldersAndMoveToSpaceThroughContextMenus() }
    }

    /// Session restore loads lazily keeping back / forward; an idle background tab hibernates and rehydrates.
    ///
    /// Merged from: SpacesSidebarSmokeE2ETests.testSessionRestoreLoadsLazilyAndKeepsBackForwardHistory, HibernationArchiveSmokeE2ETests.testIdleBackgroundTabHibernatesAndRehydratesWithBackForward.
    func testSessionRestoreAndHibernation() async throws {
        try await freshScenario("SpacesSidebarSmoke.testSessionRestoreLoadsLazilyAndKeepsBackForwardHistory", first: true) { try await self.spacesSidebarSmoke_sessionRestoreLoadsLazilyAndKeepsBackForwardHistory() }
        try await freshScenario("HibernationArchiveSmoke.testIdleBackgroundTabHibernatesAndRehydratesWithBackForward") { try await self.hibernationArchiveSmoke_idleBackgroundTabHibernatesAndRehydratesWithBackForward() }
    }

    /// Playing media keeps a tab awake (skips when WebKit doesn't start the fixture audio).
    ///
    /// Merged from: HibernationArchiveSmokeE2ETests.testPlayingMediaKeepsATabAwake.
    func testPlayingMediaKeepsATabAwake() async throws {
        try await freshScenario("HibernationArchiveSmoke.testPlayingMediaKeepsATabAwake", first: true) { try await self.hibernationArchiveSmoke_playingMediaKeepsATabAwake() }
    }

    /// The archive sweep and drawer restore; real mouse drags reorder / pin / file into folders; favorites drop slots and Space-dot moves.
    ///
    /// Merged from: HibernationArchiveSmokeE2ETests.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem, SidebarDragDropSmokeE2ETests.testRealMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload, SidebarDragDropSmokeE2ETests.testFavoritesDropSlotReorderAndSpaceDotMove.
    func testArchiveSweepAndSidebarDragAndDrop() async throws {
        try await freshScenario("HibernationArchiveSmoke.testArchiveSweepMovesStaleTodayTabsAndDrawerRestoresThem", first: true) { try await self.hibernationArchiveSmoke_archiveSweepMovesStaleTodayTabsAndDrawerRestoresThem() }
        try await freshScenario("SidebarDragDropSmoke.testRealMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload") { try await self.sidebarDragDropSmoke_realMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload() }
        try await freshScenario("SidebarDragDropSmoke.testFavoritesDropSlotReorderAndSpaceDotMove") { try await self.sidebarDragDropSmoke_favoritesDropSlotReorderAndSpaceDotMove() }
    }

    /// A hundred rounds of Spaces, tabs, splits and Peek.
    ///
    /// Merged from: AdversarialRapidFireE2ETests.testHundredRoundsOfSpacesTabsSplitsAndPeek.
    func testHundredRoundsOfSpacesTabsSplitsAndPeek() async throws {
        try await freshScenario("AdversarialRapidFire.testHundredRoundsOfSpacesTabsSplitsAndPeek", first: true) { try await self.adversarialRapidFire_hundredRoundsOfSpacesTabsSplitsAndPeek() }
    }

    /// Closing a tab under transient surfaces and the active tab under an extension popup.
    ///
    /// Merged from: AdversarialRapidFireE2ETests.testClosingATabUnderItsTransientSurfaces, AdversarialRapidFireE2ETests.testClosingTheActiveTabUnderAnExtensionPopup.
    func testClosingTabsUnderTransientSurfaces() async throws {
        try await freshScenario("AdversarialRapidFire.testClosingATabUnderItsTransientSurfaces", first: true) { try await self.adversarialRapidFire_closingATabUnderItsTransientSurfaces() }
        try await freshScenario("AdversarialRapidFire.testClosingTheActiveTabUnderAnExtensionPopup") { try await self.adversarialRapidFire_closingTheActiveTabUnderAnExtensionPopup() }
    }

    /// Deleting a profile with splits, Easels, Peek and Little Arc open.
    ///
    /// Merged from: AdversarialRapidFireE2ETests.testDeletingAProfileWithOpenSplitsEaselsPeekAndLittleArc.
    func testDeletingAProfileWithOpenSplitsEaselsPeekAndLittleArc() async throws {
        try await freshScenario("AdversarialRapidFire.testDeletingAProfileWithOpenSplitsEaselsPeekAndLittleArc", first: true) { try await self.adversarialRapidFire_deletingAProfileWithOpenSplitsEaselsPeekAndLittleArc() }
    }

    // MARK: - From SpacesSidebarSmokeE2ETests
    // M4 / F2.3: Spaces (name, theme, profile, their own tabs), the sidebar hierarchy (Favorites grid, Pinned
    // with nested folders, Today), context-menu operations, and session restore across a relaunch.

    func spacesSidebarSmoke_spaceEditorCreatesSpaceAndSwitchingSwapsSidebarAndBezel() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let bezel = try XCTUnwrap(driver.findView(identifier: "aere.spaceBezel", in: window))
        let homeTab = try await openTabAndWait(fixtureURL("/page-a"))

        // "+" opens the editor next to the footer; Save creates the Space and switches to it.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.newSpace", in: window), "+ offers New Space")
        let editor = try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorPopover", in: window))
        XCTAssertEqual(try textField("aere.spaceNameInput", in: window).stringValue, "Space", "Suggests a free name")
        XCTAssertEqual(driver.findView(identifier: "aere.spaceProfileOption.Personal", in: window)?.accessibilityValue() as? String,
                       "selected")
        driver.typeText("Research", into: try textField("aere.spaceNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceThemeOption.green", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.spaceThemeOption.green", in: window)?.accessibilityValue() as? String,
                       "selected")
        saveSnapshot(of: editor, "m4-space-editor")
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.spaceEditorPopover", in: window))

        let research = try XCTUnwrap(try workspace.space(named: "Research"))
        XCTAssertEqual(research.theme, .green)
        XCTAssertEqual(browser.currentSpaceID, research.id)
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.green.rawValue)
        XCTAssertEqual(driver.findView(identifier: "aere.spaceButton.Research", in: window)?.accessibilityValue() as? String,
                       "selected")
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(homeTab.id.uuidString)", in: window),
                     "Home's tabs leave the sidebar")
        XCTAssertNotNil(driver.findView(identifier: "aere.heroMark", in: window), "A new Space starts on the start page")

        let researchTab = try await openTabAndWait(fixtureURL("/page-b"))
        XCTAssertEqual(browser.tabs.map(\.id), [researchTab.id])
        saveSnapshot(window: window, "m4-space-research")

        // Back to Home: its tab and selection return, the bezel goes back to paper.
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceButton.Home", in: window))
        XCTAssertEqual(bezel.accessibilityValue() as? String, SpaceTheme.paper.rawValue)
        XCTAssertEqual(browser.tabs.map(\.id), [homeTab.id])
        XCTAssertEqual(browser.selectedTabID, homeTab.id)
        XCTAssertNotNil(driver.findView(identifier: "aere.tabRow.\(homeTab.id.uuidString)", in: window))
        XCTAssertTrue(try webView(of: homeTab).superview != nil)

        // Duplicate names are refused in the editor; Edit Space (context menu on the dot) renames.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.menu.newSpace", in: window), "+ offers New Space")
        driver.typeText("research", into: try textField("aere.spaceNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        let error = try XCTUnwrap(driver.findView(identifier: "aere.spaceEditorError", in: window) as? NSTextField)
        XCTAssertFalse(error.isHidden)
        XCTAssertEqual(try workspace.spaces.count, 2)
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceCancelButton", in: window))

        try chooseMenuItem("aere.menu.editSpace", for: .space(research.id), in: browser)
        driver.typeText("Lab", into: try textField("aere.spaceNameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceThemeOption.red", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.spaceSaveButton", in: window))
        XCTAssertEqual(research.name, "Lab")
        XCTAssertEqual(research.theme, .red)
        XCTAssertNotNil(driver.findView(identifier: "aere.spaceButton.Lab", in: window))
        XCTAssertEqual(browser.currentSpaceID, try workspace.space(named: "Home")?.id, "Editing doesn't switch")
        XCTAssertFalse(NSApp.isActive)
    }

    func spacesSidebarSmoke_pinFavoriteFoldersAndMoveToSpaceThroughContextMenus() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/page-a?title=Alpha"))
        let b = try await openTabAndWait(fixtureURL("/page-a?title=Bravo"))
        let c = try await openTabAndWait(fixtureURL("/page-a?title=Charlie"))
        let d = try await openTabAndWait(fixtureURL("/page-a?title=Delta"))

        // Today row menu offers the M4 actions.
        let menu = menuIdentifiers(for: .item(a.id), in: browser)
        for identifier in ["aere.menu.pin", "aere.menu.addToFavorites", "aere.menu.newFolder", "aere.menu.archive",
                           "aere.menu.close"] {
            XCTAssertTrue(menu.contains(identifier), "Missing \(identifier) in \(menu)")
        }

        // Pin A → Pinned section.
        try chooseMenuItem("aere.menu.pin", for: .item(a.id), in: browser)
        XCTAssertEqual(try item(a.id).section, .pinned)
        let pinned = try XCTUnwrap(driver.findView(identifier: "aere.pinnedSection", in: window))
        XCTAssertTrue(try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(a.id.uuidString)", in: window)).isDescendant(of: pinned))
        XCTAssertFalse(browser.tabs.contains { $0.id == a.id }, "Pinned tabs leave Today")

        // Favorite B → the grid's first tile; pressing the tile selects it.
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(b.id), in: browser)
        XCTAssertEqual(try item(b.id).section, .favorite)
        XCTAssertNotNil(driver.findView(identifier: "aere.favoritesGrid", in: window))
        let tile = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        XCTAssertEqual(tile.accessibilityLabel(), "Bravo")
        XCTAssertTrue(driver.pressElement(identifier: "aere.favoriteTile.0", in: window))
        XCTAssertEqual(browser.selectedTabID, b.id)
        XCTAssertEqual(tile.accessibilityValue() as? String, "selected")

        // New Folder with C → folder in Pinned holding C (one level deep); rename through the card.
        try chooseMenuItem("aere.menu.newFolder", for: .item(c.id), in: browser)
        let folderItem = try XCTUnwrap(workspace.items.values.first { $0.kind == .folder })
        XCTAssertEqual(try item(c.id).parentID, folderItem.id)
        XCTAssertEqual(try item(c.id).section, .pinned)
        XCTAssertEqual(driver.findView(identifier: "aere.folderRow.Folder", in: window)?.accessibilityValue() as? String,
                       "expanded")
        try chooseMenuItem("aere.menu.renameFolder", for: .item(folderItem.id), in: browser)
        XCTAssertNotNil(driver.findView(identifier: "aere.renameCard", in: window))
        driver.typeText("Reading", into: try textField("aere.renameInput", in: window))
        XCTAssertTrue(driver.pressElement(identifier: "aere.renameSaveButton", in: window))
        XCTAssertEqual(folderItem.title, "Reading")
        XCTAssertNotNil(driver.findView(identifier: "aere.folderRow.Reading", in: window))

        // Nested: a subfolder inside Reading, and A moved into it.
        try chooseMenuItem("aere.menu.newSubfolder", for: .item(folderItem.id), in: browser)
        let subfolder = try XCTUnwrap(workspace.items.values.first { $0.kind == .folder && $0.parentID == folderItem.id })
        try chooseMenuItem("aere.menu.moveToFolder.\(subfolder.title)", for: .item(a.id), in: browser)
        XCTAssertEqual(try item(a.id).parentID, subfolder.id)
        let tree = workspace.pinnedTree(in: browser.currentSpace).map { ($0.item.id, $0.depth) }
        XCTAssertEqual(tree.map(\.0), [folderItem.id, c.id, subfolder.id, a.id])
        XCTAssertEqual(tree.map(\.1), [0, 1, 1, 2])
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window)), "m4-sidebar-sections")

        // Collapsing hides the folder's rows.
        XCTAssertTrue(driver.pressElement(identifier: "aere.folderRow.Reading", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.folderRow.Reading", in: window)?.accessibilityValue() as? String,
                       "collapsed")
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(c.id.uuidString)", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(a.id.uuidString)", in: window))

        // Move to Space: D goes to a new Space and is shown there.
        let other = try workspace.createSpace(name: "Other", theme: .blue)
        try chooseMenuItem("aere.menu.moveToSpace.Other", for: .item(d.id), in: browser)
        XCTAssertEqual(try item(d.id).spaceID, other.id)
        // (2026-12-14, owner's ask) The window follows D to Other, D selected.
        XCTAssertEqual(browser.currentSpaceID, other.id)
        XCTAssertEqual(browser.selectedTabID, d.id)
        XCTAssertNotNil(driver.findView(identifier: "aere.tabRow.\(d.id.uuidString)", in: window))
        XCTAssertEqual(browser.tabs.map(\.id), [d.id])
        XCTAssertNotNil(driver.findView(identifier: "aere.favoriteTile.0", in: window),
                        "Favorites are per profile, so Other (same profile) shows them too")
        browser.switchToSpace(try XCTUnwrap(workspace.space(named: "Home")).id)

        // Unpin C back to Today; remove B from favorites.
        try chooseMenuItem("aere.menu.unpin", for: .item(c.id), in: browser)
        XCTAssertEqual(try item(c.id).section, .today)
        try chooseMenuItem("aere.menu.removeFromFavorites", for: .item(b.id), in: browser)
        XCTAssertEqual(try item(b.id).section, .today)
        XCTAssertNil(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        try chooseMenuItem("aere.menu.addToFavorites", for: .item(b.id), in: browser)

        // Everything survives a relaunch; tabs come back unloaded except the selected one.
        let selectedBefore = try XCTUnwrap(browser.selectedTabID)
        let relaunched = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        // (`browser`/`workspace` above are the previous launch's; read the new ones from the controller.)
        let restored = try XCTUnwrap(AereAppController.shared.browserControllers.first)
        let ws = try XCTUnwrap(AereAppController.shared.workspace)
        XCTAssertFalse(restored === browser)
        XCTAssertEqual(ws.spaces.map(\.name), ["Home", "Other"])
        XCTAssertEqual(ws.items[a.id]?.parentID, subfolder.id)
        XCTAssertEqual(ws.items[b.id]?.section, .favorite)
        XCTAssertEqual(ws.items[folderItem.id]?.title, "Reading")
        XCTAssertEqual(ws.items[folderItem.id]?.isExpanded, false)
        XCTAssertEqual(ws.items[d.id]?.spaceID, other.id)
        XCTAssertEqual(restored.selectedTabID, selectedBefore)
        let loaded = restored.visibleTabs.filter(\.isLoaded).map(\.id)
        XCTAssertEqual(loaded, [selectedBefore], "Only the selected tab loads at launch")
        XCTAssertNotNil(driver.findView(identifier: "aere.folderRow.Reading", in: relaunched))
        saveSnapshot(window: relaunched, "m4-sidebar-restored")
        XCTAssertFalse(NSApp.isActive)
    }

    func spacesSidebarSmoke_sessionRestoreLoadsLazilyAndKeepsBackForwardHistory() async throws {
        let storageID = UUID()
        _ = relaunchSession(storageID: storageID)
        let first = try await openTabAndWait(fixtureURL("/page-a"))
        _ = try await evaluateJavaScript("document.getElementById('to-b').click(); 0", in: webView(of: first))
        let atB = await waitForLoad(of: first, title: "Page B")
        XCTAssertTrue(atB)
        let second = try await openTabAndWait(fixtureURL("/page-c"))
        let firstID = first.id, secondID = second.id

        let window = relaunchSession(storageID: storageID)
        let restored = try browser
        XCTAssertEqual(restored.tabs.map(\.id), [secondID, firstID])
        XCTAssertEqual(restored.selectedTabID, secondID)
        let selected = try XCTUnwrap(restored.selectedTab)
        let selectedLoaded = await waitForLoad(of: selected, title: "Page C")
        XCTAssertTrue(selectedLoaded)
        let background = try XCTUnwrap(restored.tabs.first { $0.id == firstID })
        XCTAssertFalse(background.isLoaded, "Background tabs restore unloaded")
        XCTAssertEqual(background.state.title, "Page B", "…but keep their title and URL for the sidebar")
        XCTAssertEqual(background.state.url?.path(), "/page-b")
        XCTAssertEqual(driver.findView(identifier: "aere.tabRow.\(firstID.uuidString)", in: window)?.accessibilityLabel(),
                       "Page B")

        // No request for the unloaded tab until it is selected.
        let bRequests = fixtureServer.requestCount(matchingPath: "/page-b")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-b"), bRequests)
        XCTAssertTrue(driver.pressElement(identifier: "aere.tabRow.\(firstID.uuidString)", in: window))
        XCTAssertTrue(background.isLoaded)
        let rehydrated = await waitForLoad(of: background, title: "Page B")
        XCTAssertTrue(rehydrated)
        let canGoBack = await waitUntil { background.state.canGoBack }
        XCTAssertTrue(canGoBack, "The back/forward list comes back from interactionState")
        background.goBack()
        let wentBack = await waitForLoad(of: background, title: "Page A")
        XCTAssertTrue(wentBack)
        XCTAssertTrue(background.state.canGoForward)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From HibernationArchiveSmokeE2ETests
    // M4 / F2.4: idle background tabs free their WKWebView (keeping interactionState) and rehydrate on
    // selection; stale Today tabs move to the archive, which restores them. Thresholds are shortened with
    // `--hibernation-threshold-seconds` / `--archive-threshold-seconds`.

    func hibernationArchiveSmoke_idleBackgroundTabHibernatesAndRehydratesWithBackForward() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["--hibernation-threshold-seconds=1"])
        let browser = try browser
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        for (link, title) in [("to-b", "Page B"), ("to-c", "Page C")] {
            _ = try await evaluateJavaScript("document.getElementById('\(link)').click(); 0", in: webView(of: tab))
            let arrived = await waitForLoad(of: tab, title: title)
            XCTAssertTrue(arrived)
        }
        let selected = try await openTabAndWait(fixtureURL("/page-a?title=Foreground"))

        let hibernated = await waitUntil(timeout: 6) { !tab.isLoaded }
        XCTAssertTrue(hibernated, "An idle background tab drops its web view")
        XCTAssertTrue(tab.state.isHibernated)
        XCTAssertNil(tab.contentView)
        XCTAssertEqual(tab.state.title, "Page C", "The sidebar keeps its title")
        XCTAssertTrue(selected.isLoaded, "The selected tab is never hibernated")
        XCTAssertEqual(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window)?.accessibilityLabel(),
                       "Page C")

        // Hibernated tabs make no requests until they are selected.
        let cRequests = fixtureServer.requestCount(matchingPath: "/page-c")
        // Negative wait: the hibernation sweep runs every max(0.25, threshold / 4) = 0.25 s (Workspace.swift, schedule(every:)),
        // so 0.6 s spans two further sweeps (was 1.5 s); a wake by a sweep would show as a request within one of them.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-c"), cRequests)
        XCTAssertTrue(selected.isLoaded, "Still selected, still loaded")

        XCTAssertTrue(driver.pressElement(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window))
        XCTAssertEqual(browser.selectedTabID, tab.id)
        XCTAssertTrue(tab.isLoaded)
        XCTAssertTrue(try webView(of: tab).superview != nil, "The new web view is hosted in the card")
        let back = await waitForLoad(of: tab, title: "Page C")
        XCTAssertTrue(back)
        let canGoBack = await waitUntil { tab.state.canGoBack }
        XCTAssertTrue(canGoBack)
        tab.goBack()
        let atB = await waitForLoad(of: tab, title: "Page B")
        XCTAssertTrue(atB, "Back/forward survives hibernate → rehydrate")
        tab.goBack()
        let atA = await waitForLoad(of: tab, title: "Page A")
        XCTAssertTrue(atA)
        tab.goForward()
        let forward = await waitForLoad(of: tab, title: "Page B")
        XCTAssertTrue(forward)
        XCTAssertFalse(NSApp.isActive)
    }

    func hibernationArchiveSmoke_playingMediaKeepsATabAwake() async throws {
        _ = relaunchSession(storageID: nil, arguments: ["--hibernation-threshold-seconds=1"])
        let media = try await openTabAndWait(fixtureURL("/media"))
        let webView = try webView(of: media)
        _ = try await evaluateJavaScript("document.getElementById('player').play().catch(() => {}); 0", in: webView)
        let playing = await waitUntilAsync(timeout: 5) {
            await withCheckedContinuation { continuation in
                webView.requestMediaPlaybackState { continuation.resume(returning: $0 == .playing) }
            }
        }
        guard playing else {
            throw XCTSkip("WebKit didn't start the fixture audio under the test host; the media guard is covered by code review only")
        }
        let other = try await openTabAndWait(fixtureURL("/page-b"))
        let quiet = try await openTabAndWait(fixtureURL("/page-c"))
        XCTAssertEqual(try browser.selectedTabID, quiet.id)
        let otherSlept = await waitUntil(timeout: 6) { !other.isLoaded }
        XCTAssertTrue(otherSlept, "A silent background tab hibernates")
        XCTAssertTrue(media.isLoaded, "A tab playing audio is never hibernated")
        _ = try await evaluateJavaScript("document.getElementById('player').pause(); 0", in: webView)
        let mediaSlept = await waitUntil(timeout: 6) { !media.isLoaded }
        XCTAssertTrue(mediaSlept, "…and hibernates once it stops")
    }

    func hibernationArchiveSmoke_archiveSweepMovesStaleTodayTabsAndDrawerRestoresThem() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["--archive-threshold-seconds=2",
                                                                 "-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let stale = try await openTabAndWait(fixtureURL("/page-a?title=Stale"))
        let pinned = try await openTabAndWait(fixtureURL("/page-b"))
        try chooseMenuItem("aere.menu.pin", for: .item(pinned.id), in: browser)
        let current = try await openTabAndWait(fixtureURL("/page-c"))

        let archived = await waitUntil(timeout: 8) { workspace.items[stale.id] == nil }
        XCTAssertTrue(archived, "A Today tab idle past the threshold is archived")
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(stale.id.uuidString)", in: window))
        XCTAssertFalse(stale.isLoaded)
        XCTAssertEqual(workspace.items[pinned.id]?.section, .pinned, "Pinned tabs are never archived")
        XCTAssertNotNil(workspace.items[current.id], "The selected tab is never archived")
        XCTAssertEqual(browser.selectedTabID, current.id)

        // The drawer lists it; Restore brings it back into Today, selected, with its history.
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window) && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        let drawerShown = await waitUntil { self.driver.findView(identifier: "aere.archiveDrawer", in: window) != nil }
        XCTAssertTrue(drawerShown)
        let drawer = try XCTUnwrap(driver.findView(identifier: "aere.archiveDrawer", in: window))
        XCTAssertEqual(driver.findView(identifier: "aere.archivedRow.0", in: window)?.accessibilityLabel(), "Stale")
        saveSnapshot(of: drawer, "m4-archive-drawer")
        XCTAssertTrue(driver.pressElement(identifier: "aere.archivedRestoreButton.0", in: window))
        let restored = await waitUntil { workspace.items[stale.id] != nil && browser.selectedTabID == stale.id }
        XCTAssertTrue(restored)
        XCTAssertEqual(workspace.items[stale.id]?.section, .today)
        XCTAssertNil(driver.findView(identifier: "aere.archiveDrawer", in: window))
        let reloaded = await waitForLoad(of: try XCTUnwrap(browser.selectedTab), title: "Stale")
        XCTAssertTrue(reloaded)
        let remaining = await workspace.archivedTabs(for: browser.currentSpace.profileID)
        XCTAssertFalse(remaining.contains { $0.id == stale.id })

        // Clear empties the archive.
        workspace.archive(current.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.newSpaceButton", in: window) && driver.pressElement(identifier: "aere.menu.archivedTabs", in: window), "+ ▸ Archived Tabs")
        let listed = await waitUntil { self.driver.findView(identifier: "aere.archivedRow.0", in: window) != nil }
        XCTAssertTrue(listed)
        XCTAssertTrue(driver.pressElement(identifier: "aere.archiveClearButton", in: window))
        let cleared = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).isEmpty }
        XCTAssertTrue(cleared)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From SidebarDragDropSmokeE2ETests
    // M9 / F9.1: sidebar drag and drop. Real mouse drags (mouseDown → mouseDragged → mouseUp through
    // `window.sendEvent`) reorder Today, pin into Pinned, drop into folders, add to and reorder Favorites, and move a
    // tab to another Space through its dot — without reloading the live tab. The order persists across a relaunch.
    // The Workspace drop rules are checked through the same API the sidebar calls.

    func row(_ id: UUID, in window: NSWindow) throws -> NSView {
        try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window), "No row for \(id)")
    }

    func indicator(in window: NSWindow) throws -> SidebarDropIndicatorView {
        try XCTUnwrap(driver.findView(identifier: "aere.sidebarDropIndicator", in: window) as? SidebarDropIndicatorView)
    }

    /// A point inside `view` (window coordinates): `fx`/`fy` are fractions of its width/height from its top-left.
    func point(in view: NSView, fx: CGFloat = 0.5, fy: CGFloat) -> NSPoint {
        let local = NSPoint(x: view.bounds.width * fx,
                            y: view.isFlipped ? view.bounds.height * fy : view.bounds.height * (1 - fy))
        return view.convert(local, to: nil)
    }

    func sidebarDragDropSmoke_realMouseDragsReorderTodayPinAndFileIntoFoldersWithoutReload() async throws {
        let storageID = UUID()
        let window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = browser.currentSpace
        let a = try await openTabAndWait(fixtureURL("/page-a?title=Alpha"))
        let b = try await openTabAndWait(fixtureURL("/page-a?title=Bravo"))
        let c = try await openTabAndWait(fixtureURL("/page-a?title=Charlie"))
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [c.id, b.id, a.id], "New tabs open at the top")
        let tokenA = try await loadToken(of: a)
        let loadsBefore = fixtureServer.requestCount(matchingPath: "/page-a")
        let webA = try webView(of: a)

        // 1. Drag A (bottom) above C (top): Today becomes A, C, B. A is live and is not reloaded.
        let start = point(in: try row(a.id, in: window), fy: 0.5)
        let aboveC = point(in: try row(c.id, in: window), fy: 0.2)
        // Hold the drag over C to look at (and snapshot) the drop indicator before releasing.
        driver.pressAndDrag(from: start, through: [aboveC], in: window)
        let shown = try indicator(in: window)
        XCTAssertFalse(shown.isHidden, "The indicator shows while dragging")
        XCTAssertEqual(shown.accessibilityValue() as? String, "before:\(c.id.uuidString)")
        XCTAssertEqual(try row(a.id, in: window).alphaValue, 0.45, accuracy: 0.01, "The dragged row is dimmed")
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window)), "m9-sidebar-drop-indicator")
        driver.release(at: aboveC, in: window)
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [a.id, c.id, b.id])
        XCTAssertTrue(shown.isHidden, "The indicator goes away on drop")
        XCTAssertEqual(try row(a.id, in: window).alphaValue, 1)
        XCTAssertEqual(workspace.todayItems(in: space).map(\.sortOrder), [0, 1, 2], "One clean sequence")
        XCTAssertNotEqual(browser.selectedTabID, a.id, "A drag is not a click: it doesn't select")

        // 2. Drag C into the empty Pinned section: it becomes pinned (keeping its page) and leaves Today.
        let placeholder = try XCTUnwrap(driver.findView(identifier: "aere.pinnedSection", in: window))
        driver.dragPath(from: point(in: try row(c.id, in: window), fy: 0.5), to: point(in: placeholder, fy: 0.75),
                        in: window)
        XCTAssertEqual(try item(c.id).section, .pinned)
        XCTAssertEqual(try item(c.id).title, "Charlie")
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [a.id, b.id])

        // 3. A folder in Pinned; drag B onto the folder row's middle → into the folder; then A below C.
        let folder = workspace.newFolder(in: space, name: "Reading")
        try await Task.sleep(for: .milliseconds(50))
        let folderRow = try XCTUnwrap(driver.findView(identifier: "aere.folderRow.Reading", in: window))
        driver.dragPath(from: point(in: try row(b.id, in: window), fy: 0.5), to: point(in: folderRow, fy: 0.5),
                        in: window)
        XCTAssertEqual(try item(b.id).parentID, folder.id)
        XCTAssertEqual(try item(b.id).section, .pinned)
        driver.dragPath(from: point(in: try row(a.id, in: window), fy: 0.5), to: point(in: try row(c.id, in: window), fy: 0.8),
                        in: window)
        let tree = workspace.pinnedTree(in: space).map { ($0.item.id, $0.depth) }
        XCTAssertEqual(tree.map(\.0), [c.id, a.id, folder.id, b.id])
        XCTAssertEqual(tree.map(\.1), [0, 0, 0, 1])

        // 4. Drag the folder above C: folders reorder within Pinned and take their contents along.
        let folderRowNow = try XCTUnwrap(driver.findView(identifier: "aere.folderRow.Reading", in: window))
        driver.dragPath(from: point(in: folderRowNow, fy: 0.5), to: point(in: try row(c.id, in: window), fy: 0.1),
                        in: window)
        XCTAssertEqual(workspace.pinnedTree(in: space).map(\.item.id), [folder.id, b.id, c.id, a.id])
        XCTAssertEqual(folder.isExpanded, true, "A drag doesn't toggle the folder")
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window)), "m9-sidebar-after-drops")

        // No reload: same web view, same load token, no new request for A's page.
        XCTAssertTrue(try webView(of: a) === webA)
        let tokenAfter = try await loadToken(of: a)
        XCTAssertEqual(tokenAfter, tokenA)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-a"), loadsBefore)

        // 5. The new order survives a relaunch.
        workspace.saveSession()
        _ = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        let restored = try self.workspace
        let restoredSpace = try XCTUnwrap(restored.space(space.id))
        XCTAssertEqual(restored.pinnedTree(in: restoredSpace).map(\.item.id), [folder.id, b.id, c.id, a.id])
        XCTAssertEqual(restored.items[b.id]?.parentID, folder.id)
        XCTAssertTrue(restored.todayItems(in: restoredSpace).isEmpty)
    }

    func sidebarDragDropSmoke_favoritesDropSlotReorderAndSpaceDotMove() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let space = browser.currentSpace
        let a = try await openTabAndWait(fixtureURL("/page-a?title=Alpha"))
        let b = try await openTabAndWait(fixtureURL("/page-a?title=Bravo"))
        let c = try await openTabAndWait(fixtureURL("/page-a?title=Charlie"))
        let d = try await openTabAndWait(fixtureURL("/page-a?title=Delta"))
        let grid = try XCTUnwrap(driver.findView(identifier: "aere.favoritesGrid", in: window))
        XCTAssertEqual(grid.frame.height, 0, "No favorites: no grid")

        // 1. An ordinary drag doesn't open the Favorites slot (rows don't jump); aiming at the top of the sidebar
        //    does, and dropping on it adds the first favorite.
        let startA = point(in: try row(a.id, in: window), fy: 0.5)
        let rowCBefore = try row(c.id, in: window).frame
        driver.pressAndDrag(from: startA, through: [point(in: try row(c.id, in: window), fy: 0.3)], in: window)
        XCTAssertEqual(grid.accessibilityValue() as? String, "", "No slot for a reorder")
        XCTAssertEqual(try row(c.id, in: window).frame, rowCBefore)
        let pill = try XCTUnwrap(driver.findView(identifier: "aere.addressDisplay", in: window))
        let belowPill = point(in: pill, fy: 1)
        driver.moveDrag(to: NSPoint(x: belowPill.x, y: belowPill.y - 6), in: window)
        XCTAssertEqual(grid.accessibilityValue() as? String, "drop-slot")
        XCTAssertGreaterThan(grid.frame.height, 30)
        let slot = point(in: grid, fy: 0.5)
        driver.moveDrag(to: slot, in: window)
        XCTAssertEqual(try indicator(in: window).accessibilityValue() as? String, "favorite:end")
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.sidebar", in: window)), "m9-sidebar-favorites-slot")
        driver.release(at: slot, in: window)
        XCTAssertEqual(try item(a.id).section, .favorite)
        XCTAssertEqual(grid.accessibilityValue() as? String, "")

        // 2. More favorites through the same API the sidebar uses, then reorder by dragging tile 2 before tile 0.
        XCTAssertTrue(workspace.drop(b.id, on: .section(.favorite, index: nil), in: space))
        XCTAssertTrue(workspace.drop(c.id, on: .after(b.id), in: space))
        XCTAssertEqual(workspace.favorites(for: space.profileID).map(\.id), [a.id, b.id, c.id])
        let tile2 = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.2", in: window))
        let tile0 = try XCTUnwrap(driver.findView(identifier: "aere.favoriteTile.0", in: window))
        driver.dragPath(from: point(in: tile2, fy: 0.5), to: point(in: tile0, fx: 0.2, fy: 0.5), in: window)
        XCTAssertEqual(workspace.favorites(for: space.profileID).map(\.id), [c.id, a.id, b.id])
        XCTAssertEqual(workspace.favorites(for: space.profileID).map(\.sortOrder), [0, 1, 2])

        // 3. Drag D onto another Space's dot: it moves to the top of that Space's Today, keeping its web view.
        let work = try workspace.createSpace(name: "Work", theme: .green)
        try await Task.sleep(for: .milliseconds(50))
        let webD = try webView(of: d)
        let tokenD = try await loadToken(of: d)
        let dot = try XCTUnwrap(driver.findView(identifier: "aere.spaceButton.Work", in: window))
        let startD = point(in: try row(d.id, in: window), fy: 0.5)
        driver.pressAndDrag(from: startD, through: [point(in: dot, fy: 0.5)], in: window)
        XCTAssertEqual(try indicator(in: window).accessibilityValue() as? String, "space:\(work.id.uuidString)")
        driver.release(at: point(in: dot, fy: 0.5), in: window)
        XCTAssertEqual(try item(d.id).spaceID, work.id)
        XCTAssertEqual(workspace.todayItems(in: work).first?.id, d.id)
        XCTAssertTrue(try webView(of: d) === webD)
        let tokenAfter = try await loadToken(of: d)
        XCTAssertEqual(tokenAfter, tokenD)
        // (2026-12-14, owner's ask) Dropping on a dot follows the tab to that Space, D selected (was: stays here).
        let followed = await waitUntil { browser.currentSpaceID == work.id }
        XCTAssertTrue(followed, "Dropping on a dot follows the tab")
        XCTAssertEqual(browser.selectedTabID, d.id)
        browser.switchToSpace(space.id)
        XCTAssertNil(driver.findView(identifier: "aere.tabRow.\(d.id.uuidString)", in: window), "D left this Space")

        // 4. Drop rules.
        let folder = workspace.newFolder(in: space, name: "Box")
        let inner = workspace.newFolder(in: space, parentID: folder.id, name: "Inner")
        let easel = workspace.newEasel(in: space)
        XCTAssertFalse(workspace.canDrop(folder.id, on: .section(.favorite, index: nil), in: space), "Folders aren't favorites")
        XCTAssertFalse(workspace.canDrop(folder.id, on: .section(.today, index: 0), in: space), "Folders stay in Pinned")
        XCTAssertFalse(workspace.canDrop(folder.id, on: .intoFolder(folder.id, index: nil), in: space), "Not into itself")
        XCTAssertFalse(workspace.canDrop(folder.id, on: .intoFolder(inner.id, index: nil), in: space),
                       "Not into its own subfolder")
        XCTAssertTrue(workspace.canDrop(easel.id, on: .section(.today, index: nil), in: space), "Sketchbooks may be in Today")
        XCTAssertFalse(workspace.canDrop(easel.id, on: .section(.favorite, index: nil), in: space), "Sketchbooks aren't favorites")
        XCTAssertFalse(workspace.canDrop(easel.id, on: .space(work.id), in: space), "Only tabs move to other Spaces")
        XCTAssertFalse(workspace.canDrop(c.id, on: .space(space.id), in: space), "Not onto the current Space")
        XCTAssertFalse(workspace.canDrop(d.id, on: .section(.today, index: 0), in: space), "D isn't in this Space")
        XCTAssertTrue(workspace.canDrop(easel.id, on: .intoFolder(folder.id, index: 0), in: space))
        XCTAssertTrue(workspace.drop(easel.id, on: .intoFolder(folder.id, index: 0), in: space))
        XCTAssertEqual(workspace.pinnedTree(in: space).filter { $0.item.parentID == folder.id }.map(\.item.id),
                       [easel.id, inner.id])
        // A favorite dragged back to Today (between nothing: the end) becomes a Today tab of this Space.
        XCTAssertTrue(workspace.drop(a.id, on: .section(.today, index: nil), in: space))
        XCTAssertEqual(try item(a.id).section, .today)
        XCTAssertEqual(try item(a.id).spaceID, space.id)
        // Reordering inside one container keeps a clean 0…n sequence (the old renumber bug reordered it again).
        XCTAssertTrue(workspace.drop(b.id, on: .after(a.id), in: space))
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [a.id, b.id])
        XCTAssertTrue(workspace.drop(b.id, on: .before(a.id), in: space))
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [b.id, a.id])
        XCTAssertEqual(workspace.todayItems(in: space).map(\.sortOrder), [0, 1])
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From AdversarialRapidFireE2ETests
    // M7 Tier 5: rapid-fire UI. 100 rounds of switching Spaces and tabs, splitting and peeking; closing a tab while
    // its Peek, find bar, dialog, popup child, extension popup or a Little Arc is open; deleting a profile that has
    // open splits, Easels and a Peek. Afterwards every web view is in exactly one place and nothing reloaded.

    /// Every live `WKWebView` inside `window`.
    func webViews(in window: NSWindow) -> [WKWebView] {
        var found: [WKWebView] = []
        func walk(_ view: NSView) {
            if let web = view as? WKWebView { found.append(web) } else { view.subviews.forEach(walk) }
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    func adversarialRapidFire_hundredRoundsOfSpacesTabsSplitsAndPeek() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = browser.workspace
        let home = browser.currentSpace
        let work = try workspace.createSpace(name: "Work", theme: .blue)
        var homeTabs: [BrowserTabHandle] = []
        for path in ["/page-a?title=H1", "/page-b", "/page-c"] { homeTabs.append(try await openTabAndWait(fixtureURL(path))) }
        browser.switchToSpace(work.id)
        var workTabs: [BrowserTabHandle] = []
        for path in ["/split/pane-a", "/split/pane-b"] { workTabs.append(try await openTabAndWait(fixtureURL(path))) }
        var tokens: [UUID: String] = [:]
        for tab in homeTabs + workTabs { tokens[tab.id] = try await loadToken(of: tab) }
        let requestsBefore = fixtureServer.requestCount(matchingPath: "/page-b")

        let start = Date()
        for round in 0..<100 {
            let inWork = round % 2 == 0
            browser.switchToSpace(inWork ? work.id : home.id)
            let tabs = inWork ? workTabs : homeTabs
            browser.selectTab(id: tabs[round % tabs.count].id)
            switch round % 10 {
            case 3 where !inWork:
                if browser.currentSplitGroup == nil { _ = browser.addToSplit(homeTabs[(round + 1) % 3].id) }
            case 5 where !inWork:
                if browser.currentSplitGroup != nil { browser.unsplitCurrent() }
            case 7:
                browser.showPeek(fixtureURL("/peek-source"), from: tabs[0].id)
            case 8:
                browser.dismissOverlay()
            default:
                break
            }
            if round % 25 == 0 { try await Task.sleep(for: .milliseconds(20)) }
        }
        browser.dismissOverlay()
        let elapsed = Date().timeIntervalSince(start)
        print("M7-METRIC rapidFire100 elapsed=\(String(format: "%.3f", elapsed))s")
        window.contentView?.layoutSubtreeIfNeeded()

        // Each web view is hosted once, and only the displayed tabs are in the window.
        let hosted = webViews(in: window)
        XCTAssertEqual(Set(hosted.map(ObjectIdentifier.init)).count, hosted.count, "No web view is hosted twice")
        let displayed = Set(browser.displayedItemIDs)
        for tab in homeTabs + workTabs {
            guard let web = (tab as? WebKitTab)?.webView else { continue }
            let inWindow = web.window === window
            XCTAssertEqual(inWindow, displayed.contains(tab.id), "Tab \(tab.state.title) hosted iff displayed")
        }
        XCTAssertNil(browser.peek, "No Fold left behind")
        XCTAssertTrue(workspace.splitGroups.allSatisfy { $0.itemIDs.count >= 2 })
        // Nothing reloaded.
        for tab in homeTabs + workTabs {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[tab.id], "\(tab.state.title) kept its page")
        }
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/page-b"), requestsBefore)
        // Peek tabs were all closed: only the five tabs are open.
        let engine = try XCTUnwrap(browser.engine as? WebKitTabEngine)
        let settled = await waitUntil { engine.openTabs.count == 5 }
        XCTAssertTrue(settled, "Open tabs: \(engine.openTabs.count)")
    }

    func adversarialRapidFire_closingATabUnderItsTransientSurfaces() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let keeper = try await openTabAndWait(fixtureURL("/page-c"))

        // Peek opened from a tab that then closes: the Peek still works and expands without its opener.
        let source = try await openTabAndWait(fixtureURL("/page-a?title=Source"))
        browser.showPeek(fixtureURL("/page-b"), from: source.id)
        let peekTab = try XCTUnwrap(browser.peek?.tab)
        _ = await waitForLoad(of: peekTab, title: "Page B")
        browser.closeTab(id: source.id)
        browser.expandPeek()
        XCTAssertNil(browser.peek)
        XCTAssertEqual(browser.selectedTab?.state.title, "Page B", "Expanded into a tab")
        XCTAssertNotNil(browser.workspace.items[peekTab.id])

        // Find bar open on a tab that closes: it follows the next selected tab.
        let findTab = try await openTabAndWait(fixtureURL("/find/pane0"))
        browser.showFind()
        driver.typeText("alpha-match", into: try textField("aere.findInput", in: window))
        _ = await waitUntil { (self.driver.findView(identifier: "aere.findMatchLabel", in: window) as? NSTextField)?.stringValue == "1 of 2" }
        browser.closeTab(id: findTab.id)
        XCTAssertTrue(browser.findSession.tab === (browser.selectedTab as? WebKitTab) || !browser.isFindBarVisible)
        browser.closeFind()

        // A JavaScript dialog waiting in a tab that closes: answered, no card left behind.
        let dialogTab = try await openTabAndWait(fixtureURL("/dialogs"))
        _ = try await driver.evaluateJavaScript("setTimeout(() => alert('pending'), 0); 0", in: webView(of: dialogTab))
        let pending = await waitUntil { dialogTab.state.pendingPrompt != nil }
        XCTAssertTrue(pending)
        browser.closeTab(id: dialogTab.id)
        XCTAssertNil(dialogTab.state.pendingPrompt)
        XCTAssertNil(driver.findView(identifier: "aere.jsDialogSheet", in: window))

        // A popup's opener closes: the popup keeps working.
        let opener = try await openTabAndWait(fixtureURL("/page-a?title=Opener"))
        _ = try await driver.evaluateJavaScript("window.open('/page-a?title=Child'); 0", in: webView(of: opener))
        let childOpened = await waitUntil { browser.selectedTab?.state.title == "Child" }
        XCTAssertTrue(childOpened)
        let child = try XCTUnwrap(browser.selectedTab)
        browser.closeTab(id: opener.id)
        child.load(fixtureURL("/page-a?title=Child%20Still%20Works"))
        let childWorks = await waitForLoad(of: child, title: "Child Still Works")
        XCTAssertTrue(childWorks)
        let openerGone = try await driver.evaluateJavaScript("window.opener === null || window.opener.closed", in: webView(of: child))
        XCTAssertEqual(openerGone as? Bool, true)

        // Little Arc is independent of the window's tabs: closing all of them doesn't touch it, and it can still
        // be promoted into the Space.
        let app = AereAppController.shared
        let littleArc = try XCTUnwrap(app.openLittleArc(url: fixtureURL("/page-a?title=Little")))
        _ = await waitForLoad(of: littleArc.tab, title: "Little")
        for tab in browser.tabs { browser.closeTab(id: tab.id) }
        XCTAssertTrue(browser.tabs.isEmpty)
        XCTAssertEqual(littleArc.tab.state.title, "Little")
        XCTAssertNotNil(littleArc.promote())
        XCTAssertEqual(browser.selectedTab?.state.title, "Little")
        _ = keeper
    }

    func adversarialRapidFire_closingTheActiveTabUnderAnExtensionPopup() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let scratch = try makeScratchDirectory("rapid-ext")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let record = try await installAndAllow(try dittoZip(try writeTestExtension(in: scratch, name: "Rapid", key: "rapid")),
                                               named: "Rapid", in: browser)
        let tab = try await openTabAndWait(fixtureURL("/extension-target"))
        let card = try await openExtensionPopup(record.id, in: window)
        let popup = try XCTUnwrap(card.popupWebView)
        let answered = await waitUntilAsync {
            ((try? await popup.evaluateJavaScript("document.getElementById('tab-title').textContent")) as? String) != "pending"
        }
        XCTAssertTrue(answered)
        browser.closeTab(id: tab.id)
        // The popup asks about tabs again after its tab is gone: no crash, an answer comes back.
        let reply = try await popup.callAsyncJavaScript("""
            try { return String((await (globalThis.browser || globalThis.chrome).tabs.query({})).length); }
            catch (e) { return 'error'; }
            """, contentWorld: .page) as? String
        XCTAssertNotNil(reply)
        browser.dismissOverlay()
        XCTAssertNil(driver.findView(identifier: "aere.extensionPopup", in: window))
        let again = try await openTabAndWait(fixtureURL("/extension-target"))
        XCTAssertEqual(again.state.title, "Extension Target")
    }

    func adversarialRapidFire_deletingAProfileWithOpenSplitsEaselsPeekAndLittleArc() async throws {
        let browser = try browser
        let window = try mainWindow(of: browser)
        let workspace = browser.workspace
        let homeSpace = browser.currentSpace
        _ = try await openTabAndWait(fixtureURL("/page-c"))

        let doomed = try workspace.createProfile(name: "Doomed")
        let space = try workspace.createSpace(name: "Doomed Space", theme: .red, profileID: doomed.id)
        browser.switchToSpace(space.id)
        let left = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let right = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: left.id)
        XCTAssertTrue(browser.addToSplit(right.id))
        let easelID = try XCTUnwrap(browser.newEasel())
        var document = EaselDocument()
        document.texts.append(.init(x: 40, y: 40, text: "Doomed note"))
        workspace.updateEasel(easelID, document: document)
        browser.selectTab(id: left.id)
        browser.showPeek(fixtureURL("/page-b"), from: left.id)
        let peekTab = try XCTUnwrap(browser.peek?.tab as? WebKitTab)
        let littleArc = try XCTUnwrap(AereAppController.shared.openLittleArc(url: fixtureURL("/page-a?title=LA"), spaceID: space.id))
        _ = await waitForLoad(of: littleArc.tab, title: "LA")
        let doomedTabs = [left, right].compactMap { $0 as? WebKitTab }
        let groupID = try XCTUnwrap(workspace.splitGroup(containing: left.id)?.id)

        var removalError: Error?
        var removed = false
        try workspace.deleteProfile(doomed.id) { error in
            removalError = error
            removed = true
        }
        // The window left the deleted Space and dropped everything that was open over it.
        XCTAssertNotEqual(browser.currentSpaceID, space.id)
        XCTAssertEqual(browser.currentSpaceID, homeSpace.id)
        XCTAssertNil(browser.peek)
        XCTAssertTrue(peekTab.isClosed, "The Fold's tab closed with its profile")
        XCTAssertNil(driver.findView(identifier: "aere.peekOverlay", in: window))
        XCTAssertTrue(doomedTabs.allSatisfy(\.isClosed))
        XCTAssertNil(workspace.splitGroup(groupID))
        XCTAssertNil(workspace.easels[easelID], "The Sketchbook record went with its Space")
        XCTAssertNil(workspace.items[easelID])
        let littleArcClosed = await waitUntil { littleArc.window == nil || littleArc.window?.isVisible == false }
        XCTAssertTrue(littleArcClosed, "A Paper Plane on the deleted profile closes")
        XCTAssertTrue((littleArc.tab as? WebKitTab)?.isClosed == true)

        let finished = await waitUntil(timeout: 10) { removed }
        XCTAssertTrue(finished, "The data store removal finished")
        XCTAssertNil(removalError, "The data store was removed: \(String(describing: removalError))")
        let store = try XCTUnwrap(AereAppController.shared.store)
        store.flush()
        let tab = browser.openTab(url: fixtureURL("/page-a?title=After"))
        let after = await waitForLoad(of: tab, title: "After")
        XCTAssertTrue(after, "The window keeps working: url=\(tab.state.url?.absoluteString ?? "nil") failure=\(String(describing: tab.state.navigationFailure)) space=\(browser.currentSpace.name) profile=\(String(describing: browser.currentProfile?.name))")
    }
}
