@testable import Aere_Browser
import AppKit
import Darwin
import Foundation
import SQLite3
import WebKit
import XCTest

/// Split View: panes, focus, dividers, stacked / grid layouts, drops on the page card, stored layouts and migrations.
@MainActor
final class SplitViewE2ETests: AereE2ETestCase {
    /// Up to four live panes with focus and Command Bar targeting, divider drag / clamp / swap / close / unsplit, staying live across Space switches and a relaunch.
    ///
    /// Merged from: SplitViewSmokeE2ETests.testSplitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting, SplitViewSmokeE2ETests.testDividerDragClampSwapCloseAndUnsplitKeepPagesLive, SplitViewSmokeE2ETests.testSplitStaysLiveAcrossSpaceSwitchAndIsRestoredAfterRelaunch.
    func testPanesDividersAndRelaunch() async throws {
        try await freshScenario("SplitViewSmoke.testSplitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting", first: true) { try await self.splitViewSmoke_splitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting() }
        try await freshScenario("SplitViewSmoke.testDividerDragClampSwapCloseAndUnsplitKeepPagesLive") { try await self.splitViewSmoke_dividerDragClampSwapCloseAndUnsplitKeepPagesLive() }
        try await freshScenario("SplitViewSmoke.testSplitStaysLiveAcrossSpaceSwitchAndIsRestoredAfterRelaunch") { try await self.splitViewSmoke_splitStaysLiveAcrossSpaceSwitchAndIsRestoredAfterRelaunch() }
    }

    /// Stacked / grid layouts dragged in both axes and persisted; a sidebar tab dropped at the card edge splits; a drop on a pane's middle replaces it.
    ///
    /// Merged from: SplitLayoutsSmokeE2ETests.testStackedAndGridLayoutsDragInBothAxesKeepPagesLiveAndPersist, SplitLayoutsSmokeE2ETests.testDraggingASidebarTabIntoThePageCardSplitsAtTheDropEdge, SplitLayoutsSmokeE2ETests.testDroppingATabOnAPanesMiddleReplacesThatPane.
    func testStackedGridLayoutsAndDropsOnThePageCard() async throws {
        try await freshScenario("SplitLayoutsSmoke.testStackedAndGridLayoutsDragInBothAxesKeepPagesLiveAndPersist", first: true) { try await self.splitLayoutsSmoke_stackedAndGridLayoutsDragInBothAxesKeepPagesLiveAndPersist() }
        try await freshScenario("SplitLayoutsSmoke.testDraggingASidebarTabIntoThePageCardSplitsAtTheDropEdge") { try await self.splitLayoutsSmoke_draggingASidebarTabIntoThePageCardSplitsAtTheDropEdge() }
        try await freshScenario("SplitLayoutsSmoke.testDroppingATabOnAPanesMiddleReplacesThatPane") { try await self.splitLayoutsSmoke_droppingATabOnAPanesMiddleReplacesThatPane() }
    }

    /// Rapid layout switching under loads, dialogs, crashes and Peek; dividers and fractions at the extremes in a tiny window.
    ///
    /// Merged from: AdversarialM15aE2ETests.testLayoutSwitchingUnderLoadsDialogsCrashesAndPeekNeverReloads, AdversarialM15aE2ETests.testDividersAndFractionsAtTheExtremesInATinyWindow.
    /// Guards lessons: #310 #399.
    func testLayoutSwitchingUnderLoadAndTinyWindowExtremes() async throws {
        try await freshScenario("AdversarialM15a.testLayoutSwitchingUnderLoadsDialogsCrashesAndPeekNeverReloads", first: true) { try await self.adversarialM15a_layoutSwitchingUnderLoadsDialogsCrashesAndPeekNeverReloads() }
        try await freshScenario("AdversarialM15a.testDividersAndFractionsAtTheExtremesInATinyWindow (#310, #399)") { try await self.adversarialM15a_dividersAndFractionsAtTheExtremesInATinyWindow() }
    }

    /// Hostile split_groups rows fall back; v13 stores migrate and a v14 store opens twice.
    ///
    /// Merged from: AdversarialM15aE2ETests.testHostileSplitRowsInTheDatabaseFallBack, AdversarialM15aE2ETests.testVersion13SplitsMigrateAndAVersion14StoreOpensTwice.
    /// Guards lessons: #310 #311.
    func testHostileStoredSplitRowsAndMigrations() async throws {
        try await freshScenario("AdversarialM15a.testHostileSplitRowsInTheDatabaseFallBack (#310, #311)", first: true) { try await self.adversarialM15a_hostileSplitRowsInTheDatabaseFallBack() }
        try await freshScenario("AdversarialM15a.testVersion13SplitsMigrateAndAVersion14StoreOpensTwice") { try await self.adversarialM15a_version13SplitsMigrateAndAVersion14StoreOpensTwice() }
    }

    /// Drops on the page card (refusals, edges, cancels, layouts) and replace drops (refusals, rapid back and forth, relaunch).
    ///
    /// Merged from: AdversarialM15aE2ETests.testPageCardDropsRefusalsEdgesCancelsAndLayouts, AdversarialM15aE2ETests.testReplaceDropsRefusalsRapidBackAndForthAndRelaunch.
    func testPageCardAndReplaceDropEdgeCases() async throws {
        try await freshScenario("AdversarialM15a.testPageCardDropsRefusalsEdgesCancelsAndLayouts", first: true) { try await self.adversarialM15a_pageCardDropsRefusalsEdgesCancelsAndLayouts() }
        try await freshScenario("AdversarialM15a.testReplaceDropsRefusalsRapidBackAndForthAndRelaunch") { try await self.adversarialM15a_replaceDropsRefusalsRapidBackAndForthAndRelaunch() }
    }

    /// (Split staples) A split's tabs share one sidebar card: grouping rules, focus cursor, resting look, a third pane,
    /// leaving the split, the grow / stitch / hop / fold motion and Reduce Motion.
    func testSidebarStapledSplitCard() async throws {
        splitStaples_groupingRules()
        try await freshScenario("SplitStaples.cardGroupsShowsFocusAndRestsAndLeaves", first: true) { try await self.splitStaples_cardGroupsShowsFocusAndRestsAndLeaves() }
        try await freshScenario("SplitStaples.motionGrowsStitchesHopsAndFolds") { try await self.splitStaples_motionGrowsStitchesHopsAndFolds() }
        try await freshScenario("SplitStaples.reduceMotionFadesOnly") { try await self.splitStaples_reduceMotionFadesOnly() }
    }

    // MARK: - From SplitViewSmokeE2ETests
    // M5 / F3.1 Split View: 2–4 live tabs side by side in the page card. Every check that matters proves the
    // web views were reparented, not reloaded: `#load-token`, typed input values and the fixture request log.

    func splitView(in window: NSWindow) throws -> SplitContainerView {
        try XCTUnwrap(driver.findView(identifier: "aere.splitContainer", in: window) as? SplitContainerView)
    }

    func pane(_ index: Int, in window: NSWindow) throws -> SplitPaneView {
        try XCTUnwrap(driver.findView(identifier: "aere.splitPane.\(index)", in: window) as? SplitPaneView,
                      "Missing aere.splitPane.\(index)")
    }

    func splitViewSmoke_splitCombinesUpToFourLivePanesWithFocusAndCommandBarTargeting() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let tokenA = try await loadToken(of: a)
        try await setInputValue("#pane-input", "kept-a", in: a)
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)

        // Context menu on B while A is selected: A and B side by side, B focused.
        XCTAssertTrue(menuIdentifiers(for: .item(b.id), in: browser).contains("aere.menu.addToSplit"))
        XCTAssertFalse(menuIdentifiers(for: .item(a.id), in: browser).contains("aere.menu.addToSplit"),
                       "A tab can't be split with itself")
        try chooseMenuItem("aere.menu.addToSplit", for: .item(b.id), in: browser)
        let split = try splitView(in: window)
        XCTAssertFalse(split.isHidden)
        XCTAssertEqual(split.panes.count, 2)
        let webA = try webView(of: a), webB = try webView(of: b)
        XCTAssertTrue(webA.isDescendant(of: try pane(0, in: window)), "Pane 0 hosts A's live web view")
        XCTAssertTrue(webB.isDescendant(of: try pane(1, in: window)))
        XCTAssertEqual(browser.selectedTabID, b.id)
        XCTAssertEqual(try pane(1, in: window).accessibilityValue() as? String, "focused")
        let tokenAfter = try await loadToken(of: a)
        XCTAssertEqual(tokenAfter, tokenA, "Joining a split doesn't reload")
        let typed = try await inputValue("#pane-input", in: a)
        XCTAssertEqual(typed, "kept-a")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1)
        XCTAssertEqual(Set(browser.displayedItemIDs), [a.id, b.id])
        XCTAssertEqual(driver.findView(identifier: "aere.tabRow.\(a.id.uuidString)", in: window)?.accessibilityHelp(), "split")

        // ⌃⇧= opens the Command Bar in split mode; Return opens the address as a third pane.
        driver.sendKeyEquivalent(characters: "+", modifierFlags: [.control, .shift], keyCode: 24, in: window)
        XCTAssertNotNil(commandBarPanel())
        XCTAssertEqual(browser.commandBar.mode, .splitPane)
        try typeInCommandBar(fixtureURL("/split/pane-c").absoluteString)
        try commandBarCommand(#selector(NSResponder.insertNewline(_:)))
        let three = await waitUntil { split.panes.count == 3 }
        XCTAssertTrue(three)
        let c = try XCTUnwrap(browser.selectedTab)
        let cLoaded = await waitForLoad(of: c, title: "Pane C")
        XCTAssertTrue(cLoaded)

        // A fourth through the menu; a fifth is refused (menu item disabled, nothing changes).
        let d = try XCTUnwrap(browser.openTab(url: fixtureURL("/split/pane-d"), inBackground: true) as BrowserTabHandle?)
        try chooseMenuItem("aere.menu.addToSplit", for: .item(d.id), in: browser)
        XCTAssertEqual(split.panes.count, 4)
        let dLoaded = await waitForLoad(of: d, title: "Pane D")
        XCTAssertTrue(dLoaded)
        for index in 0..<4 { XCTAssertNotNil(driver.findView(identifier: "aere.splitPane.\(index)", in: window)) }
        for index in 0..<3 { XCTAssertNotNil(driver.findView(identifier: "aere.splitDivider.\(index)", in: window)) }
        let e = browser.openTab(url: fixtureURL("/split/pane-e"), inBackground: true)
        let menu = try XCTUnwrap(browser.menu(for: .item(e.id)))
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.addToSplit")?.isEnabled, false, "Full split: item disabled")
        XCTAssertFalse(browser.addToSplit(e.id))
        XCTAssertEqual(split.panes.count, 4, "At most four panes")
        XCTAssertThrowsError(try workspace.addToSplit(a.id, joining: b.id, in: browser.currentSpace)) { error in
            XCTAssertEqual(error as? WorkspaceError, .alreadyInSplit)
        }
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs.count, 4, "Duplicates are rejected")
        for (index, pane) in split.panes.enumerated() {
            XCTAssertGreaterThanOrEqual(pane.frame.width, SplitContainerView.minPaneWidth - 0.5, "pane \(index)")
        }

        // Focus follows a click into a pane's page; ⌘L targets the focused pane.
        let paneZero = try pane(0, in: window)
        driver.click(at: windowCenter(of: paneZero.content), in: window)
        XCTAssertEqual(browser.selectedTabID, a.id)
        XCTAssertEqual(paneZero.accessibilityValue() as? String, "focused")
        XCTAssertEqual(split.focusedIndex, 0)
        driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, in: window)
        let panel = try XCTUnwrap(commandBarPanel())
        let input = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: panel) as? NSTextField)
        XCTAssertEqual(input.stringValue, a.state.url?.absoluteString)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        driver.click(at: windowCenter(of: try pane(1, in: window).content), in: window)
        XCTAssertEqual(browser.selectedTabID, b.id)
        driver.sendKeyEquivalent(characters: "l", modifierFlags: .command, in: window)
        let input2 = try XCTUnwrap(driver.findView(identifier: "aere.commandBarInput", in: try XCTUnwrap(commandBarPanel())) as? NSTextField)
        XCTAssertEqual(input2.stringValue, b.state.url?.absoluteString)
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))

        // ⌘R reloads only the focused pane.
        let aRequests = fixtureServer.requestCount(matchingPath: "/split/pane-a")
        let bRequests = fixtureServer.requestCount(matchingPath: "/split/pane-b")
        driver.sendKeyEquivalent(characters: "r", modifierFlags: .command, in: window)
        let reloaded = await fixtureServer.waitForRequest(matchingPath: "/split/pane-b", minimumCount: bRequests + 1)
        XCTAssertTrue(reloaded)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), aRequests)

        saveSnapshot(window: window, "m5-split-view-4-panes")
        XCTAssertFalse(NSApp.isActive)
    }

    func splitViewSmoke_dividerDragClampSwapCloseAndUnsplitKeepPagesLive() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let split = try splitView(in: window)
        let tokenA = try await loadToken(of: a), tokenB = try await loadToken(of: b)
        let before = try pane(0, in: window).frame.width

        // Drag divider 0 by +120 pt with real mouse events.
        let divider = try XCTUnwrap(driver.findView(identifier: "aere.splitDivider.0", in: window))
        drag(from: windowCenter(of: divider), by: 120, in: window)
        let widened = try pane(0, in: window).frame.width
        XCTAssertGreaterThanOrEqual(widened - before, 80, "Pane 0 widens with the drag")
        XCTAssertLessThan(try pane(1, in: window).frame.width, before, "Pane 1 narrows")

        // Extreme drags clamp at the minimum pane width.
        drag(from: windowCenter(of: divider), by: -2000, in: window)
        XCTAssertEqual(try pane(0, in: window).frame.width, SplitContainerView.minPaneWidth, accuracy: 1)
        drag(from: windowCenter(of: divider), by: 4000, in: window)
        XCTAssertEqual(try pane(1, in: window).frame.width, SplitContainerView.minPaneWidth, accuracy: 1)
        let saved = try XCTUnwrap(workspace.splitGroup(containing: a.id)?.fractions)
        XCTAssertGreaterThan(saved[0], saved[1], "Widths are kept on the group")
        drag(from: windowCenter(of: divider), by: -(split.paneWidths()[0] - split.paneWidths()[1]) / 2, in: window)

        // Swap: B moves left, A right — same web views, no reload.
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitSwapButton", in: window))
        XCTAssertTrue(try webView(of: b).isDescendant(of: try pane(0, in: window)))
        XCTAssertTrue(try webView(of: a).isDescendant(of: try pane(1, in: window)))
        let swappedA = try await loadToken(of: a), swappedB = try await loadToken(of: b)
        XCTAssertEqual([swappedA, swappedB], [tokenA, tokenB])

        // Unsplit: both tabs stay as separate rows; the focused one is shown full-card.
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitUnsplitButton", in: window))
        XCTAssertNil(workspace.splitGroup(containing: a.id))
        XCTAssertTrue(split.isHidden)
        XCTAssertNotNil(driver.findView(identifier: "aere.tabRow.\(a.id.uuidString)", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.tabRow.\(b.id.uuidString)", in: window))
        XCTAssertTrue(try webView(of: try XCTUnwrap(browser.selectedTab)).superview === browser.rootView.container.primaryPane)

        // Closing a pane collapses the split to the other tab, full width, without reloading it.
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitClosePaneButton.1", in: window))
        XCTAssertNil(workspace.items[b.id], "The Today tab in that pane closed")
        XCTAssertTrue(split.isHidden)
        XCTAssertEqual(browser.selectedTabID, a.id)
        XCTAssertTrue(try webView(of: a).superview === browser.rootView.container.primaryPane)
        let collapsedA = try await loadToken(of: a)
        XCTAssertEqual(collapsedA, tokenA)

        // ⌘W on the focused pane does the same.
        let c = try await openTabAndWait(fixtureURL("/split/pane-c"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(c.id))
        XCTAssertEqual(browser.selectedTabID, c.id)
        driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, in: window)
        XCTAssertNil(workspace.items[c.id])
        XCTAssertTrue(split.isHidden)
        XCTAssertEqual(browser.selectedTabID, a.id)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1, "A never reloaded")
        XCTAssertFalse(NSApp.isActive)
    }

    func splitViewSmoke_splitStaysLiveAcrossSpaceSwitchAndIsRestoredAfterRelaunch() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID)
        var browser = try browser
        var workspace = try workspace
        let form = try await openTabAndWait(fixtureURL("/form"))
        try await setInputValue("#name-input", "split-typed", in: form)
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: form.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let formWebView = try webView(of: form)

        // Another Space and back: the same split, same web views, the typed text intact.
        let work = try workspace.createSpace(name: "Work", theme: .blue)
        browser.switchToSpace(work.id)
        XCTAssertTrue(try splitView(in: window).isHidden)
        _ = try await openTabAndWait(fixtureURL("/page-c"))
        browser.switchToSpace(try XCTUnwrap(workspace.space(named: "Home")).id)
        XCTAssertFalse(try splitView(in: window).isHidden)
        XCTAssertEqual(try splitView(in: window).panes.count, 2)
        XCTAssertTrue(try webView(of: form) === formWebView)
        let typed = try await inputValue("#name-input", in: form)
        XCTAssertEqual(typed, "split-typed")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/form"), 1)

        // Panes of a shown split are never hibernated (only selected/displayed tabs are exempt).
        XCTAssertTrue(workspace.selectedItemIDs.isSuperset(of: [form.id, b.id]))

        // Relaunch: the group comes back from SQLite and the window shows it again.
        let stored = await workspace.store?.storedSplitGroups() ?? []
        XCTAssertEqual(stored.first?.itemIDs, [form.id, b.id])
        window = relaunchSession(storageID: storageID)
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertEqual(workspace.splitGroup(containing: form.id)?.itemIDs, [form.id, b.id])
        let restored = try splitView(in: window)
        XCTAssertFalse(restored.isHidden)
        XCTAssertEqual(restored.panes.count, 2)
        let restoredForm = try XCTUnwrap(workspace.items[form.id].flatMap { workspace.tab(for: $0) })
        let loaded = await waitForLoad(of: restoredForm, title: "Fixture Form")
        XCTAssertTrue(loaded)
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From SplitLayoutsSmokeE2ETests
    // M15a / Split View: stacked and grid layouts besides side by side (Command Bar, View menu, the split's context
    // menu, the header's layout button), dividers dragged in both axes with real mouse events, the layout saved per
    // split group (schema v14), and a sidebar tab dragged into the page card opening as a pane at the drop edge.
    // Every move is a reparent: `#load-token`, the fixture request log and web view identity prove no reload.

    func divider(_ name: String, in window: NSWindow) throws -> SplitDividerView {
        try XCTUnwrap(driver.findView(identifier: "aere.splitDivider.\(name)", in: window) as? SplitDividerView,
                      "Missing aere.splitDivider.\(name)")
    }

    /// A point inside `view` (window coordinates): `fx`/`fy` are fractions of its width/height from its top-left.
    func point(in view: NSView, fx: CGFloat = 0.5, fy: CGFloat = 0.5) -> NSPoint {
        let local = NSPoint(x: view.bounds.width * fx,
                            y: view.isFlipped ? view.bounds.height * fy : view.bounds.height * (1 - fy))
        return view.convert(local, to: nil)
    }

    /// A real drag of a divider by `dx` / `dy` points (window coordinates: +dy is up), grabbed at `at` of its
    /// length (the grid's column divider is crossed by the row divider in its middle).
    func dragDivider(_ divider: NSView, dx: CGFloat = 0, dy: CGFloat = 0, at: CGFloat = 0.5, in window: NSWindow) {
        let start = point(in: divider, fx: divider.bounds.width > divider.bounds.height ? at : 0.5,
                          fy: divider.bounds.width > divider.bounds.height ? 0.5 : at)
        driver.dragPath(from: start, to: NSPoint(x: start.x + dx, y: start.y + dy), steps: 6, in: window)
    }

    /// A View-menu item by title, if the test host has a main menu.
    func mainMenuItem(_ title: String) -> NSMenuItem? {
        guard let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty else { return nil }
        mainMenu.update()
        func walk(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.title == title { return item }
                if let sub = item.submenu, let found = walk(sub) { return found }
            }
            return nil
        }
        return walk(mainMenu)
    }

    func splitLayoutsSmoke_stackedAndGridLayoutsDragInBothAxesKeepPagesLiveAndPersist() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        let tabs = [
            try await openTabAndWait(fixtureURL("/split/pane-a")),
            try await openTabAndWait(fixtureURL("/split/pane-b")),
            try await openTabAndWait(fixtureURL("/split/pane-c")),
            try await openTabAndWait(fixtureURL("/split/pane-d")),
        ]
        let (a, b, c, d) = (tabs[0], tabs[1], tabs[2], tabs[3])
        var tokens: [String?] = []
        for tab in tabs { tokens.append(try await loadToken(of: tab)) }
        try await setInputValue("#pane-input", "typed-a", in: a)
        let webViews = try tabs.map { try webView(of: $0) }
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let split = try splitView(in: window)
        XCTAssertEqual(split.kind, .horizontal)
        XCTAssertEqual(split.accessibilityValue() as? String, "horizontal", "Side by side is still the default")
        XCTAssertEqual(try divider("0", in: window).accessibilityValue() as? String, "vertical")

        // 1. Stacked, from the Command Bar: same panes and web views, one above the other, full width.
        try runCommand("split stacked", in: browser)
        XCTAssertEqual(split.kind, .vertical)
        XCTAssertEqual(split.accessibilityValue() as? String, "vertical")
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.layout, .vertical)
        var top = try pane(0, in: window), bottom = try pane(1, in: window)
        XCTAssertLessThanOrEqual(top.frame.maxY, bottom.frame.minY + 0.5, "Pane 0 is above pane 1")
        XCTAssertEqual(top.frame.width, split.bounds.width, accuracy: 0.5)
        XCTAssertEqual(bottom.frame.width, split.bounds.width, accuracy: 0.5)
        XCTAssertTrue(webViews[0].isDescendant(of: top) && webViews[1].isDescendant(of: bottom))
        XCTAssertEqual(try divider("0", in: window).accessibilityValue() as? String, "horizontal")
        saveSnapshot(window: window, "m15a-split-stacked")

        // A horizontal divider drags up / down with real mouse events, clamped at the minimum pane height.
        let topBefore = top.frame.height
        dragDivider(try divider("0", in: window), dy: -90, in: window)
        XCTAssertEqual(top.frame.height - topBefore, 90, accuracy: 3, "Dragging down grows the top pane")
        dragDivider(try divider("0", in: window), dy: -3000, in: window)
        XCTAssertEqual(bottom.frame.height, SplitContainerView.minPaneHeight, accuracy: 1)
        dragDivider(try divider("0", in: window), dy: 3000, in: window)
        XCTAssertEqual(top.frame.height, SplitContainerView.minPaneHeight, accuracy: 1)
        dragDivider(try divider("0", in: window), dy: -150, in: window)
        let stackedFractions = try XCTUnwrap(workspace.splitGroup(containing: a.id)?.fractions)
        XCTAssertEqual(stackedFractions.reduce(0, +), 1, accuracy: 0.001)
        XCTAssertEqual(stackedFractions[0], Double(top.frame.height / (split.bounds.height - SplitContainerView.dividerWidth)),
                       accuracy: 0.01, "The heights are saved on the group")

        // 2. The split's context menu: three layouts (the current one checked), swap, unsplit → Grid.
        let menu = try XCTUnwrap(browser.splitMenu())
        XCTAssertEqual(menu.items.compactMap { $0.identifier?.rawValue },
                       ["aere.menu.splitLayout.horizontal", "aere.menu.splitLayout.vertical", "aere.menu.splitLayout.grid",
                        "aere.menu.splitSwap", "aere.menu.unsplit"])
        XCTAssertEqual(menu.item(withIdentifier: "aere.menu.splitLayout.vertical")?.state, .on)
        XCTAssertNotNil(try pane(1, in: window).header.menuProvider?(), "Right-click on a header has it too")
        let gridItem = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.splitLayout.grid"))
        menu.performActionForItem(at: menu.index(of: gridItem))
        XCTAssertEqual(split.kind, .grid)
        XCTAssertNotNil(driver.findView(identifier: "aere.splitDivider.column", in: window))
        XCTAssertNil(driver.findView(identifier: "aere.splitDivider.row", in: window), "Two panes: one row")

        // Four panes make a 2 × 2 grid, row by row.
        XCTAssertTrue(browser.addToSplit(c.id))
        XCTAssertTrue(browser.addToSplit(d.id))
        let panes = try (0..<4).map { try pane($0, in: window) }
        XCTAssertEqual(panes[0].frame.minY, panes[1].frame.minY, accuracy: 0.5)
        XCTAssertEqual(panes[2].frame.minY, panes[3].frame.minY, accuracy: 0.5)
        XCTAssertLessThan(panes[0].frame.maxX, panes[1].frame.minX + 0.5)
        XCTAssertLessThan(panes[0].frame.maxY, panes[2].frame.minY + 0.5)
        XCTAssertEqual(panes[0].frame.width, panes[2].frame.width, accuracy: 0.5, "Columns are shared by both rows")
        for (index, view) in webViews.enumerated() { XCTAssertTrue(view.isDescendant(of: panes[index]), "pane \(index)") }
        let column = try divider("column", in: window), row = try divider("row", in: window)
        XCTAssertEqual(column.accessibilityValue() as? String, "vertical")
        XCTAssertEqual(row.accessibilityValue() as? String, "horizontal")
        saveSnapshot(window: window, "m15a-split-grid")

        // The column divider moves both rows' panes; the row divider both columns'; both clamp.
        let leftBefore = panes[0].frame.width, topRowBefore = panes[0].frame.height
        dragDivider(column, dx: 70, at: 0.25, in: window)
        XCTAssertEqual(panes[0].frame.width - leftBefore, 70, accuracy: 3)
        XCTAssertEqual(panes[2].frame.width, panes[0].frame.width, accuracy: 0.5)
        dragDivider(try divider("row", in: window), dy: 40, at: 0.25, in: window)
        XCTAssertEqual(topRowBefore - panes[0].frame.height, 40, accuracy: 3, "Dragging up shrinks the top row")
        XCTAssertEqual(panes[1].frame.height, panes[0].frame.height, accuracy: 0.5)
        dragDivider(try divider("column", in: window), dx: -3000, at: 0.25, in: window)
        XCTAssertEqual(panes[0].frame.width, SplitContainerView.minPaneWidth, accuracy: 1)
        dragDivider(try divider("column", in: window), dx: 120, at: 0.25, in: window)
        let grid = try XCTUnwrap(workspace.splitGroup(containing: a.id)?.gridFractions)
        XCTAssertEqual(grid[0], Double(panes[0].frame.width / (split.bounds.width - SplitContainerView.dividerWidth)),
                       accuracy: 0.01)
        XCTAssertLessThan(grid[1], 0.5, "The row split was saved")

        // 3. The focused header's layout button cycles grid → side by side → stacked → grid.
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitLayoutButton", in: window))
        XCTAssertEqual(split.kind, .horizontal)
        XCTAssertEqual(try divider("2", in: window).accessibilityValue() as? String, "vertical")
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitLayoutButton", in: window))
        XCTAssertEqual(split.kind, .vertical)
        XCTAssertTrue(driver.pressElement(identifier: "aere.splitLayoutButton", in: window))
        XCTAssertEqual(split.kind, .grid)

        // 4. The View menu's items (when the test host has a main menu).
        if let sideBySide = mainMenuItem("Split Side by Side"), let gridMenuItem = mainMenuItem("Split Grid") {
            XCTAssertNotNil(mainMenuItem("Split Stacked"))
            XCTAssertTrue(AereAppController.shared.currentBrowser === browser)
            sideBySide.menu?.performActionForItem(at: sideBySide.menu!.index(of: sideBySide))
            XCTAssertEqual(split.kind, .horizontal)
            gridMenuItem.menu?.performActionForItem(at: gridMenuItem.menu!.index(of: gridMenuItem))
            XCTAssertEqual(split.kind, .grid)
        }

        // Nothing reloaded through all of it; typed text survived.
        for (index, tab) in tabs.enumerated() {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[index], "Pane \(index) never reloaded")
            XCTAssertTrue(try webView(of: tab) === webViews[index])
        }
        for letter in ["a", "b", "c", "d"] {
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-\(letter)"), 1, letter)
        }
        let typed = try await inputValue("#pane-input", in: a)
        XCTAssertEqual(typed, "typed-a")

        // 5. The layout and both grid fractions come back after a relaunch (schema v14).
        XCTAssertGreaterThanOrEqual(AereStore.schemaVersion, 14)
        let saved = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        let savedGrid = saved.gridFractions
        let stored = await workspace.store?.storedSplitGroups() ?? []
        XCTAssertEqual(stored.first?.layout, "grid")
        XCTAssertEqual(stored.first?.gridFractions.count, 2)
        workspace.saveSession()
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        workspace = try self.workspace
        let restored = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        XCTAssertEqual(restored.layout, .grid)
        XCTAssertEqual(restored.gridFractions[0], savedGrid[0], accuracy: 0.0001)
        XCTAssertEqual(restored.gridFractions[1], savedGrid[1], accuracy: 0.0001)
        browser.selectTab(id: a.id)
        let restoredSplit = try splitView(in: window)
        XCTAssertEqual(restoredSplit.kind, .grid)
        XCTAssertEqual(restoredSplit.panes.count, 4)

        // 6. No split: the layout commands refuse with a notice (and change nothing).
        browser.unsplitCurrent()
        let refused = browser.refusedLayoutRequests
        try runCommand("split grid", in: browser)
        XCTAssertEqual(browser.refusedLayoutRequests, refused + 1)
        XCTAssertFalse(browser.rootView.pageNotice.isHidden)
        XCTAssertNil(workspace.splitGroup(containing: a.id))
        XCTAssertFalse(NSApp.isActive)
    }

    func splitLayoutsSmoke_draggingASidebarTabIntoThePageCardSplitsAtTheDropEdge() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        let letters = ["a", "b", "c", "d", "e"]
        var tabs: [BrowserTabHandle] = []
        for letter in letters { tabs.append(try await openTabAndWait(fixtureURL("/split/pane-\(letter)"))) }
        let (a, b, c, d, e) = (tabs[0], tabs[1], tabs[2], tabs[3], tabs[4])
        var tokens: [String?] = []
        for tab in tabs { tokens.append(try await loadToken(of: tab)) }
        let webViews = try tabs.map { try webView(of: $0) }
        let container = browser.rootView.container
        let zone = container.dropZone
        func row(_ tab: BrowserTabHandle) throws -> NSView {
            try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window))
        }
        browser.selectTab(id: a.id)
        XCTAssertTrue(zone.isHidden, "No drag: no drop zone")

        // 1. B to the right edge of the card: the right half is marked, then B opens on the right, side by side.
        let rightEdge = point(in: zone, fx: 0.94, fy: 0.5)
        driver.pressAndDrag(from: point(in: try row(b)), through: [point(in: zone, fx: 0.5, fy: 0.45), rightEdge], in: window)
        XCTAssertFalse(zone.isHidden, "A sidebar drag arms the zone")
        XCTAssertEqual(zone.accessibilityValue() as? String, "right")
        let marked = try XCTUnwrap(zone.target?.zone)
        XCTAssertEqual(marked.minX, zone.frame.midX, accuracy: 1, "The right half")
        saveSnapshot(window: window, "m15a-split-drop-zone")
        driver.release(at: rightEdge, in: window)
        XCTAssertTrue(zone.isHidden, "The zone goes away on drop")
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [a.id, b.id])
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.layout, .horizontal)
        XCTAssertEqual(browser.selectedTabID, b.id, "The dropped tab is focused")
        XCTAssertTrue(webViews[1].isDescendant(of: try pane(1, in: window)))

        // 2. With the split shown, a tab already in it isn't offered; a third goes left of pane 0.
        driver.pressAndDrag(from: point(in: try row(a)), through: [point(in: try pane(1, in: window), fx: 0.8)], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "", "A pane's own tab can't be dropped in again")
        driver.release(at: point(in: try pane(1, in: window), fx: 0.8), in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [a.id, b.id])
        let leftOfA = point(in: try pane(0, in: window), fx: 0.2)
        driver.pressAndDrag(from: point(in: try row(c)), through: [leftOfA], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:0:left")
        driver.release(at: leftOfA, in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [c.id, a.id, b.id])
        XCTAssertEqual(browser.selectedTabID, c.id)
        browser.unsplitCurrent()

        // 3. One tab shown: the top edge makes a stacked split with the new tab on top.
        browser.selectTab(id: a.id)
        let topEdge = point(in: zone, fx: 0.5, fy: 0.05)
        driver.pressAndDrag(from: point(in: try row(d)), through: [topEdge], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "top")
        driver.release(at: topEdge, in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [d.id, a.id])
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.layout, .vertical)
        // Stacked: halves are top / bottom of the pane under the pointer.
        let belowA = point(in: try pane(1, in: window), fy: 0.85)
        driver.pressAndDrag(from: point(in: try row(e)), through: [belowA], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:1:bottom")
        driver.release(at: belowA, in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [d.id, a.id, e.id])
        XCTAssertEqual(try splitView(in: window).kind, .vertical, "An existing split keeps its layout")
        XCTAssertTrue(browser.addToSplit(c.id))

        // 4. A full split takes no more: no zone, and dropping there changes nothing.
        let overFull = point(in: try pane(0, in: window), fy: 0.2)
        driver.pressAndDrag(from: point(in: try row(b)), through: [overFull], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "")
        driver.release(at: overFull, in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs.count, 4)
        XCTAssertNil(workspace.splitGroup(containing: b.id))

        // Every page moved live: no reload, same web views.
        for (index, tab) in tabs.enumerated() {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[index], "\(letters[index]) never reloaded")
            XCTAssertTrue(try webView(of: tab) === webViews[index])
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-\(letters[index])"), 1)
        }
        XCTAssertFalse(NSApp.isActive)
    }

    /// A tab dropped on the middle of a pane takes that pane's place, as in Arc: same slot, layout and sizes, the
    /// dropped tab focused, the replaced tab back to a normal tab in the sidebar and still loaded. Edges still add a
    /// pane; a full 4-pane grid offers only replacements. Nothing reloads.
    func splitLayoutsSmoke_droppingATabOnAPanesMiddleReplacesThatPane() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setFrame(NSRect(x: 60, y: 80, width: 1100, height: 760), display: true)
        let browser = try browser
        let workspace = try workspace
        let letters = ["a", "b", "c", "d", "e", "f"]
        var tabs: [BrowserTabHandle] = []
        for letter in letters { tabs.append(try await openTabAndWait(fixtureURL("/split/pane-\(letter)"))) }
        let (a, b, c, d, e, f) = (tabs[0], tabs[1], tabs[2], tabs[3], tabs[4], tabs[5])
        var tokens: [String?] = []
        for tab in tabs { tokens.append(try await loadToken(of: tab)) }
        let webViews = try tabs.map { try webView(of: $0) }
        let container = browser.rootView.container
        let zone = container.dropZone
        func row(_ tab: BrowserTabHandle) throws -> NSView {
            try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(tab.id.uuidString)", in: window))
        }
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        dragDivider(try divider("0", in: window), dx: 90, in: window)
        let group = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        let fractions = group.fractions
        XCTAssertGreaterThan(fractions[0], 0.55, "Uneven widths, to see that they are kept")

        // 1. An edge of a pane still adds one; its middle replaces it. Taken back to the sidebar: nothing happens.
        driver.pressAndDrag(from: point(in: try row(f)), through: [point(in: try pane(0, in: window), fx: 0.1)], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:0:left")
        driver.moveDrag(to: point(in: try pane(0, in: window)), in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:0:replace")
        driver.moveDrag(to: point(in: try row(f)), in: window)
        driver.release(at: point(in: try row(f)), in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [a.id, b.id])

        // 2. C on the middle of pane 1 (B): the whole pane is marked, then C takes B's place.
        let middle1 = point(in: try pane(1, in: window), fx: 0.5, fy: 0.5)
        driver.pressAndDrag(from: point(in: try row(c)), through: [point(in: try pane(1, in: window), fx: 0.9), middle1], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:1:replace")
        let marked = try XCTUnwrap(zone.target?.zone)
        let pane1 = try pane(1, in: window)
        let paneRect = container.convert(pane1.bounds, from: pane1)
        XCTAssertEqual(marked.minX, paneRect.minX, accuracy: 1, "The whole pane")
        XCTAssertEqual(marked.width, paneRect.width, accuracy: 1)
        XCTAssertEqual(marked.height, paneRect.height, accuracy: 1)
        saveSnapshot(window: window, "split-drop-replace-zone")
        driver.release(at: middle1, in: window)
        XCTAssertTrue(zone.isHidden)
        XCTAssertTrue(workspace.splitGroup(containing: a.id) === group, "The same split")
        XCTAssertEqual(group.itemIDs, [a.id, c.id])
        XCTAssertEqual(group.layout, .horizontal)
        XCTAssertEqual(group.fractions[0], fractions[0], accuracy: 0.0001, "The widths are kept")
        XCTAssertEqual(browser.selectedTabID, c.id, "The dropped tab is focused")
        XCTAssertTrue(webViews[2].isDescendant(of: try pane(1, in: window)))
        XCTAssertTrue(webViews[0].isDescendant(of: try pane(0, in: window)))
        XCTAssertNil(workspace.splitGroup(containing: b.id), "B left the split")
        XCTAssertNil(webViews[1].window, "B is off screen")
        XCTAssertTrue(b.isLoaded, "B stays open")
        XCTAssertFalse(b.state.isHibernated)
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).map(\.id).contains(b.id), true, "B is in Today")
        XCTAssertNil(try row(b).accessibilityHelp(), "B's row is a normal tab again")
        XCTAssertEqual(try row(a).accessibilityHelp(), "split")

        // 3. The focused pane itself (C, pane 1) replaced by D.
        driver.pressAndDrag(from: point(in: try row(d)), through: [middle1], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:1:replace")
        driver.release(at: middle1, in: window)
        XCTAssertEqual(group.itemIDs, [a.id, d.id])
        XCTAssertEqual(browser.selectedTabID, d.id)
        XCTAssertEqual(browser.displayedItemIDs, [a.id, d.id])
        XCTAssertNil(webViews[2].window, "C is off screen")
        XCTAssertTrue(c.isLoaded)

        // 4. A full 2 × 2 grid takes no more panes but still replaces: E takes pane 2's place.
        XCTAssertTrue(browser.addToSplit(b.id))
        XCTAssertTrue(browser.addToSplit(c.id))
        browser.setSplitLayout(.grid)
        dragDivider(try divider("row", in: window), dy: 60, at: 0.25, in: window)
        let grid = group.gridFractions
        XCTAssertEqual(group.itemIDs, [a.id, d.id, b.id, c.id])
        let edgeOfFull = point(in: try pane(0, in: window), fx: 0.1)
        driver.pressAndDrag(from: point(in: try row(e)), through: [edgeOfFull], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "", "A full split takes no more panes")
        let middle2 = point(in: try pane(2, in: window))
        driver.moveDrag(to: middle2, in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:2:replace")
        saveSnapshot(window: window, "split-drop-replace-grid")
        driver.release(at: middle2, in: window)
        XCTAssertEqual(group.itemIDs, [a.id, d.id, e.id, c.id])
        XCTAssertEqual(group.layout, .grid)
        XCTAssertNotEqual(grid[1], 0.5, accuracy: 0.01, "A moved row divider, to see that it is kept")
        XCTAssertEqual(group.gridFractions[0], grid[0], accuracy: 0.0001, "The grid's sizes are kept")
        XCTAssertEqual(group.gridFractions[1], grid[1], accuracy: 0.0001)
        XCTAssertEqual(try splitView(in: window).kind, .grid)
        XCTAssertEqual(browser.selectedTabID, e.id)
        XCTAssertTrue(webViews[4].isDescendant(of: try pane(2, in: window)))
        XCTAssertNil(workspace.splitGroup(containing: b.id))
        XCTAssertTrue(b.isLoaded)

        // 5. The replaced tab, selected again, is the same live page.
        browser.selectTab(id: b.id)
        XCTAssertFalse(container.isShowingSplit, "B is a normal tab")
        XCTAssertTrue(webViews[1].window === window)
        for (index, tab) in tabs.enumerated() {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[index], "\(letters[index]) never reloaded")
            XCTAssertTrue(try webView(of: tab) === webViews[index])
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-\(letters[index])"), 1)
        }
        XCTAssertFalse(NSApp.isActive)
    }

    // MARK: - From AdversarialM15aE2ETests
    // (M15a QA) Trying to break Split View layouts, drops into the page card, drags between windows, the Space colour
    // picker's hex field / eyedropper / crossfade, and Little Arc's "Open in Space" for another profile.
    //
    // Layouts: rapid switching while panes load, show a JS dialog, crash, or sit under a Peek; grids of 2, 3 and 4
    // panes taken apart pane by pane; dividers dragged far past the edges in tiny windows; fractions that are NaN,
    // infinite, zero, negative or overflow when summed; hostile `split_groups` rows (unknown layouts, junk and huge
    // fraction text, duplicate panes); a v13 store with splits migrating to v14; a v14 store opened twice.
    // Page-card drops: folders, Easels, the shown tab itself, tabs closed mid-drag, exact card corners and NaN
    // points, cancelled drags, compact mode, the sidebar on the right, incognito. Between windows: a page with a JS
    // dialog, playing video (auto picture in picture on), a split pane, the last tab of a window, folders, a 4,000
    // character right-to-left title, incognito both ways (the drag payload of a private tab), another profile (the
    // reload banner, owner's default). Colour: hostile hex text, NaN / black / white / Display P3 eyedropper answers
    // and the 7 : 1 guard, fades interrupted by a Space switch or a closed window, no timer left. Little Arc: POST
    // results, about:blank, data:, blob:, a crashed page, a page mid-download, Little Arc from an incognito window.
    //
    // Fixture server only; real mouse events through `window.sendEvent`; drags tracked in-process (#77).

    var app: AereAppController { AereAppController.shared }

    func row(_ id: UUID, in window: NSWindow) throws -> NSView {
        try XCTUnwrap(driver.findView(identifier: "aere.tabRow.\(id.uuidString)", in: window), "No row for \(id)")
    }

    /// Every pane and divider has a finite, non-negative frame inside the split, and panes don't overlap.
    func assertSaneGeometry(_ split: SplitContainerView, _ label: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        split.layoutSubtreeIfNeeded()
        let bounds = split.bounds.insetBy(dx: -0.5, dy: -0.5)
        for view in split.panes as [NSView] + split.dividers as [NSView] {
            let f = view.frame
            XCTAssertTrue([f.minX, f.minY, f.width, f.height].allSatisfy(\.isFinite), "\(label): finite \(f)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(f.width, 0, "\(label): \(f)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(f.height, 0, "\(label): \(f)", file: file, line: line)
            XCTAssertTrue(bounds.contains(f), "\(label): \(f) inside \(split.bounds)", file: file, line: line)
        }
        for (i, a) in split.panes.enumerated() {
            XCTAssertGreaterThan(a.frame.width, 1, "\(label): pane \(i) has width", file: file, line: line)
            XCTAssertGreaterThan(a.frame.height, 1, "\(label): pane \(i) has height", file: file, line: line)
            for b in split.panes[(i + 1)...] {
                XCTAssertFalse(a.frame.insetBy(dx: 0.5, dy: 0.5).intersects(b.frame.insetBy(dx: 0.5, dy: 0.5)),
                               "\(label): panes overlap", file: file, line: line)
            }
        }
    }

    func firstView(prefixed prefix: String, in window: NSWindow) -> NSView? {
        func walk(_ view: NSView) -> NSView? {
            if view.identifier?.rawValue.hasPrefix(prefix) == true { return view }
            for sub in view.subviews { if let found = walk(sub) { return found } }
            return nil
        }
        return window.contentView.flatMap(walk)
    }

    func crash(_ tab: BrowserTabHandle) async throws {
        let pid = try XCTUnwrap(try webView(of: tab).value(forKey: "_webProcessIdentifier") as? Int32)
        XCTAssertGreaterThan(pid, 0)
        XCTAssertEqual(Darwin.kill(pid, SIGKILL), 0)
        let crashed = await waitUntil(timeout: 10) { tab.state.isCrashed }
        XCTAssertTrue(crashed, "The tab's web process crashed")
    }

    /// Starts an alert in `tab` without waiting on it (#21) and waits for the tab's prompt.
    func openAlert(in tab: BrowserTabHandle) async throws {
        _ = try await evaluateJavaScript("setTimeout(function () { document.getElementById('btn-alert').click(); }, 0); 0",
                                         in: webView(of: tab))
        let shown = await waitUntil(timeout: 5) { tab.state.pendingPrompt != nil }
        XCTAssertTrue(shown, "The alert is pending")
    }

    func movePointer(to point: NSPoint, in browser: BrowserWindowController) {
        let root = browser.rootView
        guard let window = root.window else { return }
        let location = root.convert(point, to: nil)
        guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 0, pressure: 0) else { return }
        window.sendEvent(event)
    }

    func sqlite(_ file: URL, _ sql: String, file sourceFile: StaticString = #filePath, line: UInt = #line) {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK, file: sourceFile, line: line)
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &error)
        XCTAssertEqual(rc, SQLITE_OK, error.map { String(cString: $0) } ?? "", file: sourceFile, line: line)
        sqlite3_free(error)
        sqlite3_close(db)
    }

    func userVersion(_ file: URL) -> Int {
        var db: OpaquePointer?
        guard sqlite3_open(file.path, &db) == SQLITE_OK else { return -1 }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int(statement, 0)) : -1
    }

    /// Thirty layout switches in a row, then more while a pane loads, shows an alert, has crashed and sits under a
    /// Peek; a grid taken apart from 4 panes to 1; a Space switch and back. Nothing reloads, nothing overlaps.
    func adversarialM15a_layoutSwitchingUnderLoadsDialogsCrashesAndPeekNeverReloads() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        window.setFrame(NSRect(x: 60, y: 80, width: 1100, height: 760), display: true)
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/dialogs"))
        let c = try await openTabAndWait(fixtureURL("/split/pane-c"))
        let d = try await openTabAndWait(fixtureURL("/split/pane-d"))
        let tokenA = try await loadToken(of: a), tokenC = try await loadToken(of: c)
        try await setInputValue("#pane-input", "typed-a", in: a)
        let webA = try webView(of: a), webB = try webView(of: b), webC = try webView(of: c)
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        XCTAssertTrue(browser.addToSplit(c.id))
        XCTAssertTrue(browser.addToSplit(d.id))
        let split = try splitView(in: window)
        let group = try XCTUnwrap(workspace.splitGroup(containing: a.id))

        // Thirty switches back to back: the last one wins, the panes are where that layout puts them.
        for i in 0..<30 { browser.setSplitLayout(SplitLayout.allCases[i % 3]) }
        XCTAssertEqual(split.kind, SplitLayout.allCases[29 % 3])
        XCTAssertEqual(group.layout, split.kind)
        assertSaneGeometry(split, "after 30 switches")

        // A pane loading (a page that never answers), an alert in another, a crash in a third.
        c.load(fixtureURL("/hang"))
        let loading = await waitUntil(timeout: 3) { c.state.isLoading }
        XCTAssertTrue(loading)
        try await openAlert(in: b)
        try await crash(d)
        for layout in [SplitLayout.grid, .vertical, .horizontal, .grid, .vertical] {
            browser.setSplitLayout(layout)
            XCTAssertEqual(split.kind, layout)
            assertSaneGeometry(split, "\(layout) with load / alert / crash")
            XCTAssertTrue(webA.isDescendant(of: split.panes[0]))
            XCTAssertTrue(webB.isDescendant(of: split.panes[1]))
            XCTAssertTrue(webC.isDescendant(of: split.panes[2]))
            XCTAssertNotNil(driver.findView(identifier: "aere.jsDialogSheet", in: window), "The alert stays in its pane")
            XCTAssertNotNil(driver.findView(identifier: "aere.crashBanner", in: window), "The crash notice stays")
        }
        XCTAssertNotNil(b.state.pendingPrompt)
        XCTAssertTrue(d.state.isCrashed)
        c.stopLoading()
        XCTAssertTrue(driver.pressElement(identifier: "aere.jsDialogConfirmButton", in: window))
        let answered = await waitUntilAsync { (try? await self.text("#dialog-result", in: b)) == "alert-ok" }
        XCTAssertTrue(answered, "The alert answered after five layout changes")
        browser.focusPane(0)

        // Under a Peek: the layout changes behind it; the Peek's page and the panes are untouched.
        browser.workspace(workspace, peek: fixtureURL("/peek-target"), from: a.id)
        let peek = try XCTUnwrap(browser.peek)
        let peekLoaded = await waitForLoad(of: peek.tab, title: "Fold Target")
        XCTAssertTrue(peekLoaded)
        browser.setSplitLayout(.grid)
        browser.cycleSplitLayout()
        XCTAssertEqual(split.kind, .horizontal)
        XCTAssertNotNil(browser.peek, "The Fold stays open")
        XCTAssertNil(browser.splitDropTarget(for: d.id, atWindowPoint: point(in: split.panes[0])),
                     "No drops into the card under a Fold")
        browser.dismissOverlay()
        let peekGone = await waitUntil(timeout: 3) { browser.peek == nil }
        XCTAssertTrue(peekGone)

        // A grid taken apart: 4 → 3 (the third spans both columns) → 2 (one row) → 1 (no split).
        XCTAssertEqual(browser.selectedTabID, a.id, "Still on A after the Fold")
        XCTAssertEqual(browser.displayedItemIDs, [a.id, b.id, c.id, d.id])
        XCTAssertTrue(browser.rootView.container.isShowingSplit)
        browser.setSplitLayout(.grid)
        workspace.removeFromSplit(d.id)
        XCTAssertEqual(browser.displayedItemIDs, [a.id, b.id, c.id])
        XCTAssertEqual(split.panes.count, 3)
        assertSaneGeometry(split, "grid of 3")
        XCTAssertEqual(split.panes[2].frame.width, split.bounds.width, accuracy: 0.5, "The third pane spans the row")
        let column = try XCTUnwrap(driver.findView(identifier: "aere.splitDivider.column", in: window))
        XCTAssertEqual(column.frame.maxY, split.panes[0].frame.maxY, accuracy: 0.5, "The column divider is the top row's")
        XCTAssertNotNil(driver.findView(identifier: "aere.splitDivider.row", in: window))
        workspace.removeFromSplit(c.id)
        XCTAssertEqual(split.panes.count, 2)
        assertSaneGeometry(split, "grid of 2")
        XCTAssertNil(driver.findView(identifier: "aere.splitDivider.row", in: window), "Two panes: one row")
        XCTAssertEqual(split.panes[0].frame.height, split.bounds.height, accuracy: 0.5)
        workspace.removeFromSplit(b.id)
        XCTAssertNil(workspace.splitGroup(containing: a.id))
        XCTAssertFalse(browser.rootView.container.isShowingSplit)
        XCTAssertTrue(webA.isDescendant(of: browser.rootView.container), "A is shown alone")

        // A grid survives a Space switch and back (the panes come back live).
        XCTAssertTrue(browser.addToSplit(c.id))
        browser.setSplitLayout(.grid)
        let work = try workspace.createSpace(name: "Work", theme: .green)
        browser.switchToSpace(work.id)
        XCTAssertFalse(browser.rootView.container.isShowingSplit)
        browser.switchToSpace(browser.workspace.spaces[0].id)
        browser.selectTab(id: a.id)
        XCTAssertEqual(try splitView(in: window).kind, .grid)
        XCTAssertTrue(webA.isDescendant(of: try splitView(in: window).panes[0]))

        let tokenAfterA = try await loadToken(of: a), tokenAfterC = try await loadToken(of: c)
        XCTAssertEqual(tokenAfterA, tokenA, "A never reloaded")
        XCTAssertEqual(tokenAfterC, tokenC, "C's stopped load left its page")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-c"), 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/dialogs"), 1)
        let typed = try await inputValue("#pane-input", in: a)
        XCTAssertEqual(typed, "typed-a")
        XCTAssertFalse(NSApp.isActive)
    }

    /// Dividers dragged thousands of points past every edge in the smallest window; fractions that are NaN,
    /// infinite, zero, negative, or so large their sum overflows. Every pane keeps a real size.
    func adversarialM15a_dividersAndFractionsAtTheExtremesInATinyWindow() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        var tabs: [BrowserTabHandle] = []
        for letter in ["a", "b", "c", "d"] { tabs.append(try await openTabAndWait(fixtureURL("/split/pane-\(letter)"))) }
        browser.selectTab(id: tabs[0].id)
        for tab in tabs.dropFirst() { XCTAssertTrue(browser.addToSplit(tab.id)) }
        let group = try XCTUnwrap(workspace.splitGroup(containing: tabs[0].id))
        let split = try splitView(in: window)

        // Smaller than the window's minimum size (only code can do that; the user stops at 560 × 420): every layout
        // still gives each pane a real, finite frame.
        window.setFrame(NSRect(x: 80, y: 80, width: 200, height: 150), display: true)
        window.layoutIfNeeded()
        for layout in SplitLayout.allCases {
            browser.setSplitLayout(layout)
            assertSaneGeometry(split, "below the minimum, \(layout)")
        }
        // At the minimum size, every divider dragged 5,000 points each way (a press that would land on the
        // window's own resize edge is skipped: AppKit would wait there for the real mouse).
        window.setFrame(NSRect(x: 80, y: 80, width: window.minSize.width, height: window.minSize.height), display: true)
        window.layoutIfNeeded()
        let content = try XCTUnwrap(window.contentView).bounds.insetBy(dx: 12, dy: 12)
        var drags = 0
        for layout in SplitLayout.allCases {
            browser.setSplitLayout(layout)
            assertSaneGeometry(split, "minimum \(layout)")
            for divider in split.dividers {
                for delta: CGFloat in [-5000, 5000, -5000] {
                    let start = point(in: divider, fx: 0.3, fy: 0.3)
                    guard content.contains(start) else { continue }
                    let horizontalBar = divider.bounds.width > divider.bounds.height
                    let end = horizontalBar ? NSPoint(x: start.x, y: start.y + delta) : NSPoint(x: start.x + delta, y: start.y)
                    driver.dragPath(from: start, to: end, steps: 4, in: window)
                    drags += 1
                    assertSaneGeometry(split, "minimum \(layout) after a \(delta) drag")
                }
            }
        }
        XCTAssertGreaterThan(drags, 6, "Dividers were dragged")

        // Bad fractions from any caller: normalised to real widths.
        window.setFrame(NSRect(x: 80, y: 80, width: 1100, height: 760), display: true)
        browser.setSplitLayout(.horizontal)
        let hostile: [[Double]] = [[.nan, 1, 1, 1], [.infinity, 1, 1, 1], [0, 0, 1, 1], [-1, 1, 1, 1],
                                   [1e308, 1e308, 1e308, 1e308], [.leastNonzeroMagnitude, 1, 1, 1], [1, 2]]
        for fractions in hostile {
            workspace.setSplitFractions(group.id, fractions)
            XCTAssertEqual(group.fractions.count, 4, "\(fractions)")
            XCTAssertTrue(group.fractions.allSatisfy { $0 > 0 && $0.isFinite }, "\(fractions) → \(group.fractions)")
            XCTAssertEqual(group.fractions.reduce(0, +), 1, accuracy: 1e-9, "\(fractions) → \(group.fractions)")
            browser.selectTab(id: tabs[1].id)
            browser.selectTab(id: tabs[0].id)
            assertSaneGeometry(split, "fractions \(fractions)")
        }
        for (column, row) in [(Double.nan, Double.infinity), (-5, 5), (-.infinity, .nan), (0.5, 0.5)] {
            workspace.setSplitGridFractions(group.id, column: column, row: row)
            XCTAssertTrue(group.gridFractions.allSatisfy { SplitGroup.gridFractionRange.contains($0) },
                          "(\(column), \(row)) → \(group.gridFractions)")
        }
        XCTAssertEqual(group.gridFractions, [0.5, 0.5])
        workspace.setSplitGridFractions(group.id, column: -5, row: 5)
        XCTAssertEqual(group.gridFractions, [0.15, 0.85])
        browser.setSplitLayout(.grid)
        assertSaneGeometry(split, "grid at the clamps")
        XCTAssertFalse(NSApp.isActive)
    }

    /// Hostile `split_groups` rows: an unknown and an injected layout string, junk / infinite / overflowing /
    /// enormous fraction text, a duplicated pane. The launch falls back for each, never crashes, shows real panes.
    func adversarialM15a_hostileSplitRowsInTheDatabaseFallBack() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        var tabs: [BrowserTabHandle] = []
        for letter in ["a", "b", "c", "d", "e", "f"] { tabs.append(try await openTabAndWait(fixtureURL("/split/pane-\(letter)"))) }
        var groups: [UUID] = []
        for pair in stride(from: 0, to: 6, by: 2) {
            browser.selectTab(id: tabs[pair].id)
            XCTAssertTrue(browser.addToSplit(tabs[pair + 1].id))
            groups.append(try XCTUnwrap(workspace.splitGroup(containing: tabs[pair].id)).id)
        }
        workspace.saveSession()
        let file = app.launchOptions.databaseURL
        try XCTUnwrap(app.store).flush()
        teardownSession(removeStorage: false)

        let ids = tabs.map(\.id.uuidString)
        let huge = String(repeating: "0.5,", count: 50_000)
        sqlite(file, """
            UPDATE split_groups SET layout = 'GRID', grid_fractions = 'nan,inf', fractions = '1e308,1e308' WHERE id = '\(groups[0].uuidString)';
            UPDATE split_groups SET layout = '', grid_fractions = '1e309,-1e309', fractions = 'abc,',
                item_ids = '\(ids[2]),\(ids[2]),\(ids[3])' WHERE id = '\(groups[1].uuidString)';
            UPDATE split_groups SET layout = 'grid'' OR 1=1 --', grid_fractions = '\(huge)', fractions = '-1,2'
                WHERE id = '\(groups[2].uuidString)';
            """)

        let window = startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertNil(app.storeIssue)
        for (index, id) in groups.enumerated() {
            let group = try XCTUnwrap(workspace.splitGroup(id), "group \(index) kept")
            XCTAssertEqual(group.layout, .horizontal, "group \(index): unknown layouts read as side by side")
            XCTAssertEqual(group.gridFractions, [0.5, 0.5], "group \(index)")
            XCTAssertEqual(group.fractions.count, group.itemIDs.count)
            XCTAssertTrue(group.fractions.allSatisfy { $0 > 0.05 }, "group \(index): \(group.fractions)")
            XCTAssertEqual(Set(group.itemIDs).count, group.itemIDs.count, "group \(index): no pane twice \(group.itemIDs)")
        }
        for pair in stride(from: 0, to: 6, by: 2) {
            browser.selectTab(id: tabs[pair].id)
            let split = try splitView(in: window)
            XCTAssertEqual(split.panes.count, 2, "pair \(pair)")
            XCTAssertEqual(Set(split.panes.compactMap { $0.tab.map(ObjectIdentifier.init) }).count, 2, "Two different tabs")
            assertSaneGeometry(split, "stored pair \(pair)")
        }

        // The fallback values are what gets written back.
        workspace.setSplitLayout(groups[2], .vertical)
        let store = try XCTUnwrap(app.store)
        let written = await waitUntilAsync { await store.storedSplitGroups().first { $0.id == groups[2] }?.layout == "vertical" }
        XCTAssertTrue(written)
        let stored = await store.storedSplitGroups().first { $0.id == groups[2] }
        XCTAssertEqual(stored?.gridFractions, [0.5, 0.5])
        XCTAssertFalse(NSApp.isActive)
    }

    /// A v13 store with a split group opens as v14: the split is side by side with its widths and grid halves. A
    /// v14 store opened a second time (while open, and again after a relaunch) changes nothing.
    func adversarialM15a_version13SplitsMigrateAndAVersion14StoreOpensTwice() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        browser.selectTab(id: a.id)
        XCTAssertTrue(browser.addToSplit(b.id))
        let group = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        workspace.setSplitFractions(group.id, [0.3, 0.7])
        workspace.saveSession()
        let file = app.launchOptions.databaseURL
        try XCTUnwrap(app.store).flush()
        teardownSession(removeStorage: false)
        sqlite(file, "ALTER TABLE split_groups DROP COLUMN grid_fractions; ALTER TABLE split_groups DROP COLUMN layout; PRAGMA user_version = 13;")
        XCTAssertEqual(userVersion(file), 13)

        startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        browser = try self.browser
        workspace = try self.workspace
        XCTAssertNil(app.storeIssue)
        XCTAssertEqual(userVersion(file), AereStore.schemaVersion)
        let migrated = try XCTUnwrap(workspace.splitGroup(group.id))
        XCTAssertEqual(migrated.itemIDs, [a.id, b.id])
        XCTAssertEqual(migrated.layout, .horizontal)
        XCTAssertEqual(migrated.fractions[0], 0.3, accuracy: 0.0001)
        XCTAssertEqual(migrated.gridFractions, [0.5, 0.5])

        // Opened a second time while this session has it open: no migration, the same rows.
        workspace.setSplitLayout(group.id, .grid)
        try XCTUnwrap(app.store).flush()
        let (second, snapshot) = try await AereStore.open(at: file)
        XCTAssertEqual(snapshot.splitGroups.first { $0.id == group.id }?.layout, "grid")
        second.close()
        XCTAssertEqual(userVersion(file), AereStore.schemaVersion)

        // And again after a relaunch.
        workspace.saveSession()
        try XCTUnwrap(app.store).flush()
        teardownSession(removeStorage: false)
        let window = startSession(arguments: ["-AppleInterfaceStyle", "Light", "--ui-testing-storage-id=\(storage.uuidString)"])
        XCTAssertNil(app.storeIssue)
        XCTAssertEqual(userVersion(file), AereStore.schemaVersion)
        let reopened = try XCTUnwrap(try self.workspace.splitGroup(group.id))
        XCTAssertEqual(reopened.layout, .grid)
        try self.browser.selectTab(id: a.id)
        XCTAssertEqual(try splitView(in: window).kind, .grid)
        XCTAssertFalse(NSApp.isActive)
    }

    /// What the card refuses (a folder, an Easel, the tab it shows, a tab closed mid-drag, NaN points), exact edges
    /// and corners, drags cancelled over the sidebar or outside the window, and drops with compact mode, the sidebar
    /// on the right and in an incognito window.
    func adversarialM15a_pageCardDropsRefusalsEdgesCancelsAndLayouts() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setFrame(NSRect(x: 60, y: 80, width: 1100, height: 760), display: true)
        let browser = try browser
        let workspace = try workspace
        let a = try await openTabAndWait(fixtureURL("/split/pane-a"))
        let b = try await openTabAndWait(fixtureURL("/split/pane-b"))
        let c = try await openTabAndWait(fixtureURL("/split/pane-c"))
        let closing = try await openTabAndWait(fixtureURL("/page-a"))
        let tokenA = try await loadToken(of: a)
        let folder = workspace.newFolder(in: browser.currentSpace, name: "Box")
        let easelID = try XCTUnwrap(browser.newEasel())
        browser.selectTab(id: a.id)
        let container = browser.rootView.container
        let zone = container.dropZone
        window.layoutIfNeeded()

        // A folder, an Easel and the shown tab are never offered.
        let folderRow = try XCTUnwrap(driver.findView(identifier: "aere.folderRow.Box", in: window))
        let easelRow = try XCTUnwrap(firstView(prefixed: "aere.easelRow.", in: window), "A Sketchbook row")
        let right = point(in: zone, fx: 0.95, fy: 0.5)
        for (label, source) in [("folder", folderRow), ("easel", easelRow), ("shown tab", try row(a.id, in: window))] {
            driver.pressAndDrag(from: point(in: source), through: [point(in: zone), right], in: window)
            XCTAssertEqual(zone.accessibilityValue() as? String, "", "\(label) isn't offered")
            driver.release(at: right, in: window)
            XCTAssertNil(workspace.splitGroup(containing: a.id), label)
            XCTAssertTrue(zone.isHidden, "\(label): the zone goes with the drag")
        }
        XCTAssertNotNil(workspace.items[folder.id])
        XCTAssertNotNil(workspace.items[easelID])
        XCTAssertNil(browser.splitDropTarget(for: folder.id, atWindowPoint: right))
        XCTAssertNil(browser.splitDropTarget(for: easelID, atWindowPoint: right))

        // Exact corners and edges of the card, and non-numbers. (The centre, where all four edges are equally near,
        // is the card's middle: one tab shown full-card, a drop there does nothing, by the owner's decision.)
        let card = container.convert(zone.frame, to: nil)
        // (The card's rect is half-open, as every NSRect: its far edges belong to what is next to it.)
        for p in [NSPoint(x: card.minX + 0.01, y: card.minY + 0.01), NSPoint(x: card.minX + 0.01, y: card.maxY - 0.01),
                  NSPoint(x: card.maxX - 0.01, y: card.minY + 0.01), NSPoint(x: card.maxX - 0.01, y: card.maxY - 0.01)] {
            let target = browser.splitDropTarget(for: b.id, atWindowPoint: p)
            XCTAssertNotNil(target, "\(p) is on the card")
            XCTAssertTrue(target.map { card.insetBy(dx: -1, dy: -1).contains(container.convert($0.zone, to: nil)) } ?? false)
        }
        for p in [NSPoint(x: card.maxX + 0.5, y: card.midY), NSPoint(x: card.minX - 0.5, y: card.midY),
                  NSPoint(x: card.midX, y: card.midY),
                  NSPoint(x: CGFloat.nan, y: card.midY), NSPoint(x: CGFloat.infinity, y: CGFloat.infinity),
                  NSPoint(x: -CGFloat.greatestFiniteMagnitude, y: 0)] {
            XCTAssertNil(browser.splitDropTarget(for: b.id, atWindowPoint: p), "\(p) is off the card or its middle")
        }

        // Cancelled: over the card, then back over the sidebar and let go there; then over the card and let go far
        // outside the window.
        driver.pressAndDrag(from: point(in: try row(b.id, in: window)), through: [right], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "right")
        let backOverSidebar = point(in: try row(c.id, in: window))
        driver.moveDrag(to: backOverSidebar, in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "", "Back over the sidebar: the zone clears")
        driver.release(at: backOverSidebar, in: window)
        XCTAssertTrue(zone.isHidden)
        XCTAssertNil(workspace.splitGroup(containing: a.id))
        driver.pressAndDrag(from: point(in: try row(b.id, in: window)), through: [right], in: window)
        let outside = NSPoint(x: window.frame.width + 400, y: -300)
        driver.moveDrag(to: outside, in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "")
        driver.release(at: outside, in: window)
        XCTAssertTrue(zone.isHidden)
        XCTAssertNil(workspace.splitGroup(containing: a.id), "A drag let go outside changes nothing")

        // The dragged tab closes mid-drag: the drop does nothing (and doesn't crash). (Its row leaves the window, so
        // the in-process path's later mouse events have no view; the window's drag routing is asked directly, as
        // the row would, and the sidebar ends the drag as the real dragging session's end would.)
        driver.pressAndDrag(from: point(in: try row(closing.id, in: window)), through: [right], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "right")
        browser.closeTab(id: closing.id)
        XCTAssertFalse(browser.routeSidebarDrag(closing.id, to: point(in: zone, fx: 0.96, fy: 0.4), drop: false))
        XCTAssertEqual(zone.accessibilityValue() as? String, "", "A closed tab isn't offered any more")
        XCTAssertFalse(browser.routeSidebarDrag(closing.id, to: point(in: zone, fx: 0.96, fy: 0.4), drop: true))
        browser.rootView.sidebar.cancelDrag()
        XCTAssertNil(workspace.items[closing.id])
        XCTAssertNil(workspace.splitGroup(containing: a.id))
        XCTAssertTrue(zone.isHidden)

        // Compact mode: the floating sidebar's drag still reaches the card.
        setCollapsedEverywhere(true)
        let root = browser.rootView
        window.layoutIfNeeded()
        movePointer(to: NSPoint(x: 3, y: root.bounds.midY), in: browser)
        XCTAssertFalse(root.sidebar.isHidden, "Revealed")
        let compactRight = point(in: zone, fx: 0.94, fy: 0.5)
        driver.pressAndDrag(from: point(in: try row(b.id, in: window)), through: [compactRight], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "right")
        driver.release(at: compactRight, in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [a.id, b.id])
        browser.unsplitCurrent()
        setCollapsedEverywhere(false)

        // The sidebar on the right: the card's left edge is free and takes the drop.
        AereSettings.shared.setSidebarOnRight(true)
        browser.selectTab(id: a.id)
        window.layoutIfNeeded()
        let left = point(in: zone, fx: 0.04, fy: 0.5)
        driver.pressAndDrag(from: point(in: try row(c.id, in: window)), through: [left], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "left")
        driver.release(at: left, in: window)
        XCTAssertEqual(workspace.splitGroup(containing: a.id)?.itemIDs, [c.id, a.id])
        AereSettings.shared.setSidebarOnRight(false)
        let tokenAfter = try await loadToken(of: a)
        XCTAssertEqual(tokenAfter, tokenA)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-a"), 1)

        // Incognito: its own tabs split in its own workspace.
        let incognito = app.openIncognitoWindow()
        let windowI = try XCTUnwrap(incognito.window)
        windowI.setFrame(NSRect(x: 100, y: 100, width: 1000, height: 700), display: true)
        let i1 = incognito.openTab(url: fixtureURL("/split/pane-x"))
        _ = await waitForLoad(of: i1)
        let i2 = incognito.openTab(url: fixtureURL("/split/pane-y"))
        _ = await waitForLoad(of: i2)
        incognito.selectTab(id: i1.id)
        windowI.layoutIfNeeded()
        let zoneI = incognito.rootView.container.dropZone
        let rightI = point(in: zoneI, fx: 0.95, fy: 0.5)
        driver.pressAndDrag(from: point(in: try row(i2.id, in: windowI)), through: [rightI], in: windowI)
        XCTAssertEqual(zoneI.accessibilityValue() as? String, "right")
        driver.release(at: rightI, in: windowI)
        XCTAssertEqual(incognito.workspace.splitGroup(containing: i1.id)?.itemIDs, [i1.id, i2.id])
        XCTAssertNil(workspace.splitGroup(containing: i1.id), "Nothing in the persistent workspace")
        XCTAssertNil(incognito.workspace.store)
        XCTAssertFalse(NSApp.isActive)
    }

    /// Drops on the middle of a pane, as in Arc: refused for the pane's own tab, the other pane's tab, a folder, an
    /// Easel, and with one tab full-card; a tab taken out of another split of the Space; twenty replacements back and
    /// forth with real drags, on both panes (one split, the same web views, no reload); the last one saved and shown
    /// again after a relaunch.
    func adversarialM15a_replaceDropsRefusalsRapidBackAndForthAndRelaunch() async throws {
        let storageID = UUID()
        var window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        window.setFrame(NSRect(x: 60, y: 80, width: 1100, height: 760), display: true)
        var browser = try browser
        var workspace = try workspace
        let letters = ["a", "b", "c", "d"]
        var tabs: [BrowserTabHandle] = []
        for letter in letters { tabs.append(try await openTabAndWait(fixtureURL("/split/pane-\(letter)"))) }
        let (a, b, c, d) = (tabs[0], tabs[1], tabs[2], tabs[3])
        var tokens: [String?] = []
        for tab in tabs { tokens.append(try await loadToken(of: tab)) }
        let webViews = try tabs.map { try webView(of: $0) }
        let folder = workspace.newFolder(in: browser.currentSpace, name: "Crate")
        let easelID = try XCTUnwrap(browser.newEasel())
        let space = browser.currentSpace
        let container = browser.rootView.container
        let zone = container.dropZone

        // One tab full-card: its middle does nothing (a real drag and the target), an edge still splits.
        browser.selectTab(id: a.id)
        window.layoutIfNeeded()
        XCTAssertNil(browser.splitDropTarget(for: b.id, atWindowPoint: point(in: zone)))
        let nearMiddle = point(in: zone, fx: 0.55, fy: 0.45)
        driver.pressAndDrag(from: point(in: try row(b.id, in: window)), through: [nearMiddle], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "", "No replacement without a split")
        driver.release(at: nearMiddle, in: window)
        XCTAssertNil(workspace.splitGroup(containing: a.id))
        XCTAssertEqual(browser.selectedTabID, a.id)
        XCTAssertEqual(browser.splitDropTarget(for: b.id, atWindowPoint: point(in: zone, fx: 0.95))?.description, "right")

        // A split [A, B]: a pane's own tab, the other pane's tab, a folder and an Easel are refused on both middles.
        XCTAssertTrue(browser.addToSplit(b.id))
        let group = try XCTUnwrap(workspace.splitGroup(containing: a.id))
        let split = try splitView(in: window)
        window.layoutIfNeeded()
        for (label, id) in [("A", a.id), ("B", b.id), ("folder", folder.id), ("easel", easelID)] {
            for index in 0..<2 {
                XCTAssertNil(browser.splitDropTarget(for: id, atWindowPoint: point(in: split.panes[index])),
                             "\(label) on pane \(index)'s middle")
            }
        }
        driver.pressAndDrag(from: point(in: try row(a.id, in: window)), through: [point(in: split.panes[0])], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "", "A tab can't replace its own pane")
        driver.release(at: point(in: split.panes[0]), in: window)
        XCTAssertEqual(group.itemIDs, [a.id, b.id])
        XCTAssertThrowsError(try workspace.replaceInSplit(a.id, with: a.id, in: space)) {
            XCTAssertEqual($0 as? WorkspaceError, .alreadyInSplit)
        }
        XCTAssertThrowsError(try workspace.replaceInSplit(a.id, with: b.id, in: space)) {
            XCTAssertEqual($0 as? WorkspaceError, .alreadyInSplit)
        }
        XCTAssertThrowsError(try workspace.replaceInSplit(a.id, with: folder.id, in: space)) {
            XCTAssertEqual($0 as? WorkspaceError, .notFound)
        }
        XCTAssertThrowsError(try workspace.replaceInSplit(c.id, with: d.id, in: space), "C isn't in a split") {
            XCTAssertEqual($0 as? WorkspaceError, .notFound)
        }
        XCTAssertEqual(group.itemIDs, [a.id, b.id])

        // C is in another split of this Space ([C, D]): dropped on B's middle it leaves that one, which dissolves.
        browser.selectTab(id: c.id)
        XCTAssertTrue(browser.addToSplit(d.id))
        let other = try XCTUnwrap(workspace.splitGroup(containing: c.id))
        browser.selectTab(id: a.id)
        window.layoutIfNeeded()
        XCTAssertEqual(browser.displayedItemIDs, [a.id, b.id])
        driver.pressAndDrag(from: point(in: try row(c.id, in: window)), through: [point(in: split.panes[1])], in: window)
        XCTAssertEqual(zone.accessibilityValue() as? String, "pane:1:replace")
        driver.release(at: point(in: split.panes[1]), in: window)
        XCTAssertEqual(group.itemIDs, [a.id, c.id])
        XCTAssertFalse(workspace.splitGroups.contains { $0 === other }, "C's old split dissolved")
        XCTAssertNil(workspace.splitGroup(containing: d.id))
        XCTAssertNil(workspace.splitGroup(containing: b.id))
        XCTAssertEqual(browser.selectedTabID, c.id)

        // Twenty replacements back and forth, alternating panes, each with the first tab not on screen.
        for round in 0..<20 {
            let paneIndex = round % 2
            let shown = browser.displayedItemIDs
            let incoming = try XCTUnwrap((0..<4).map { tabs[(round + $0) % 4] }.first { !shown.contains($0.id) })
            let target = point(in: split.panes[paneIndex], fx: 0.4 + 0.02 * CGFloat(round % 5), fy: 0.6)
            driver.pressAndDrag(from: point(in: try row(incoming.id, in: window)), through: [target], in: window)
            XCTAssertEqual(zone.accessibilityValue() as? String, "pane:\(paneIndex):replace", "round \(round)")
            driver.release(at: target, in: window)
            XCTAssertEqual(group.itemIDs.count, 2, "round \(round)")
            XCTAssertEqual(group.itemIDs[paneIndex], incoming.id, "round \(round)")
            XCTAssertEqual(group.itemIDs[1 - paneIndex], shown[1 - paneIndex], "round \(round): the other pane stays")
            XCTAssertEqual(browser.selectedTabID, incoming.id)
            XCTAssertEqual(workspace.splitGroups.filter { $0.spaceID == space.id }.count, 1, "round \(round)")
            let incomingWebView = try webView(of: incoming)
            XCTAssertTrue(incomingWebView.isDescendant(of: split.panes[paneIndex]), "round \(round)")
            XCTAssertTrue(tabs.allSatisfy(\.isLoaded), "round \(round): every tab stays open")
            XCTAssertTrue(zone.isHidden)
        }
        for (index, tab) in tabs.enumerated() {
            let token = try await loadToken(of: tab)
            XCTAssertEqual(token, tokens[index], "\(letters[index]) never reloaded")
            XCTAssertTrue(try webView(of: tab) === webViews[index])
            XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/split/pane-\(letters[index])"), 1, letters[index])
        }

        // Saved: the split comes back after a relaunch with the tabs the last drops put in it.
        browser.setSplitLayout(.vertical)
        let final = group.itemIDs
        let stored = await workspace.store?.storedSplitGroups() ?? []
        XCTAssertEqual(stored.map(\.itemIDs), [final])
        workspace.saveSession()
        window = relaunchSession(storageID: storageID, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        workspace = try self.workspace
        let restored = try XCTUnwrap(workspace.splitGroup(containing: final[0]))
        XCTAssertEqual(restored.itemIDs, final)
        XCTAssertEqual(restored.layout, .vertical)
        for tab in tabs where !final.contains(tab.id) {
            XCTAssertNotNil(workspace.items[tab.id], "A replaced tab is still in the sidebar")
            XCTAssertNil(workspace.splitGroup(containing: tab.id))
        }
        browser.selectTab(id: final[1])
        XCTAssertEqual(browser.displayedItemIDs, final)
        XCTAssertEqual(try splitView(in: window).panes.count, 2)
        let shownTab = try XCTUnwrap(workspace.items[final[1]].flatMap { workspace.tab(for: $0) })
        let letter = try XCTUnwrap(tabs.firstIndex { $0.id == final[1] }.map { letters[$0].uppercased() })
        let loaded = await waitForLoad(of: shownTab, title: "Pane \(letter)")
        XCTAssertTrue(loaded, "Pane 1 shows the tab dropped there last")
        XCTAssertFalse(NSApp.isActive)
    }
}
