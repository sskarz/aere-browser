@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselSidebarSmokeE2ETests` (see the test list in `EaselsE2ETests.swift`).
@MainActor
extension EaselsE2ETests {
    func partNewEaselButtonSitsBesideTodayAndOpensInToday() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let sidebar = browser.rootView.sidebar
        let today = browser.currentSpace

        let button = try XCTUnwrap(driver.findView(identifier: "aere.newEaselButton", in: window))
        XCTAssertTrue(button.isDescendant(of: sidebar.todaySection), "The Sketchbook glyph sits on the Today header")
        XCTAssertFalse(button.isDescendant(of: sidebar.pinnedSection))
        let folder = try XCTUnwrap(driver.findView(identifier: "aere.newFolderButton", in: window))
        XCTAssertTrue(folder.isDescendant(of: sidebar.pinnedSection), "Folders stay on Pinned")

        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        XCTAssertTrue(driver.pressElement(identifier: "aere.newEaselButton", in: window))
        let first = try XCTUnwrap(browser.selectedEaselID, "The new Sketchbook is selected")
        XCTAssertEqual(workspace.items[first]?.section, .today)
        XCTAssertEqual(workspace.todayItems(in: today).first?.id, first, "At the top of Today, like a new tab")
        XCTAssertEqual(workspace.todayItems(in: today).map(\.id), [first, tab.id])
        XCTAssertNotNil(sidebar.todayRows.first { ($0 as? EaselRowView)?.itemID == first })
        XCTAssertTrue(sidebar.pinnedRows.isEmpty, "Nothing was pinned")
        _ = try shownCanvas(in: window)

        // The Command Bar's New Easel lands in Today too.
        try runCommand("New Sketchbook", in: browser)
        let second = try XCTUnwrap(browser.selectedEaselID)
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(workspace.items[second]?.section, .today)
        XCTAssertEqual(workspace.todayItems(in: today).first?.id, second)
        XCTAssertEqual(workspace.items[second]?.title, "Sketchbook 2")
        await saveComposedSnapshot(window: window, "easel-sidebar-after-new-easel-in-today")
        saveSnapshot(of: sidebar, "easel-sidebar-after-new-easel-in-today-sidebar")
        XCTAssertFalse(NSApp.isActive)
    }

    func partEaselPinsAndUnpinsLikeATab() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let space = browser.currentSpace
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let id = try XCTUnwrap(browser.newEasel())
        XCTAssertEqual(menuIdentifiers(for: .item(id), in: browser).filter { $0.hasPrefix("aere.menu.pin") || $0 == "aere.menu.unpin" },
                       ["aere.menu.pin"])

        try chooseMenuItem("aere.menu.pin", for: .item(id), in: browser)
        XCTAssertEqual(workspace.items[id]?.section, .pinned)
        XCTAssertNotNil(browser.rootView.sidebar.pinnedRows.first { ($0 as? EaselRowView)?.itemID == id })
        XCTAssertEqual(browser.selectedEaselID, id, "Pinning keeps it selected")
        XCTAssertTrue(menuIdentifiers(for: .item(id), in: browser).contains("aere.menu.unpin"))

        try chooseMenuItem("aere.menu.unpin", for: .item(id), in: browser)
        XCTAssertEqual(workspace.items[id]?.section, .today)
        XCTAssertEqual(workspace.todayItems(in: space).first?.id, id, "Unpinned to the top of Today")
        XCTAssertNotNil(browser.rootView.sidebar.todayRows.first { ($0 as? EaselRowView)?.itemID == id })

        // Dragging: a Today Easel may be dropped in Pinned, a pinned one back in Today, never in Favorites.
        XCTAssertTrue(workspace.canDrop(id, on: .section(.pinned, index: nil), in: space))
        XCTAssertTrue(workspace.drop(id, on: .section(.pinned, index: nil), in: space))
        XCTAssertEqual(workspace.items[id]?.section, .pinned)
        XCTAssertFalse(workspace.canDrop(id, on: .section(.favorite, index: nil), in: space))
        XCTAssertTrue(workspace.drop(id, on: .before(tab.id), in: space))
        XCTAssertEqual(workspace.items[id]?.section, .today)
        XCTAssertEqual(workspace.todayItems(in: space).map(\.id), [id, tab.id])
        XCTAssertFalse(NSApp.isActive)
        _ = window
    }

    func partCloseButtonOnATodayEaselArchivesItAndRestoreKeepsTheDrawing() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        var workspace = try XCTUnwrap(app.workspace)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let id = try XCTUnwrap(browser.newEasel())
        try draw(in: window)
        let drawn = try shownCanvas(in: window).document
        XCTAssertEqual(workspace.easelDocument(id), drawn, "Saved with every stroke")

        // The × shows on the selected row and does what × does for a Today tab: the row leaves Today.
        let close = try XCTUnwrap(closeButton(id, in: window), "A selected Sketchbook row has a ×")
        XCTAssertFalse(close.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelCloseButton.\(id.uuidString)", in: window))
        XCTAssertNil(workspace.items[id], "A closed Today Sketchbook leaves the sidebar")
        XCTAssertNil(driver.findView(identifier: "aere.easelRow.Sketchbook", in: window))
        XCTAssertEqual(browser.selectedTabID, tab.id, "Selection moves to the neighbour, as for a tab")
        let archived = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == id } }
        XCTAssertTrue(archived)
        let record = await workspace.archivedTabs(for: browser.currentSpace.profileID).first { $0.id == id }
        XCTAssertEqual(record?.kind, "easel")
        XCTAssertEqual(record?.title, "Sketchbook")
        XCTAssertNil(driver.findView(identifier: "aere.easelCanvas", in: window), "The canvas is gone")

        // Restore from the drawer in this session.
        let listed = await openArchive(in: window)
        XCTAssertTrue(listed)
        XCTAssertEqual(driver.findView(identifier: "aere.archivedRow.0", in: window)?.accessibilityLabel(), "Sketchbook")
        saveSnapshot(of: try XCTUnwrap(driver.findView(identifier: "aere.archiveDrawer", in: window)), "easel-sidebar-archive-drawer")
        XCTAssertTrue(driver.pressElement(identifier: "aere.archivedRestoreButton.0", in: window))
        let back = await waitUntil { workspace.items[id] != nil && browser.selectedEaselID == id }
        XCTAssertTrue(back, "Restored, in Today, selected")
        XCTAssertEqual(workspace.items[id]?.section, .today)
        XCTAssertEqual(workspace.items[id]?.kind, .easel)
        XCTAssertEqual(try shownCanvas(in: window).document, drawn, "The same drawing")
        XCTAssertEqual(workspace.easelDocument(id), drawn)

        // Close again, relaunch on the same storage, restore: the drawing is still the same.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelCloseButton.\(id.uuidString)", in: window))
        let archivedAgain = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == id } }
        XCTAssertTrue(archivedAgain)
        // (The store writes in order, so a read answered above has seen the archive.)
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        workspace = try XCTUnwrap(app.workspace)
        XCTAssertNil(workspace.items[id], "Still archived after a relaunch")
        let listedAfter = await openArchive(in: window)
        XCTAssertTrue(listedAfter)
        XCTAssertTrue(driver.pressElement(identifier: "aere.archivedRestoreButton.0", in: window))
        let afterRelaunch = await waitUntil { workspace.items[id] != nil && browser.selectedEaselID == id }
        XCTAssertTrue(afterRelaunch)
        XCTAssertEqual(try shownCanvas(in: window).document, drawn, "The drawing survives archive + relaunch + restore")
        XCTAssertEqual(workspace.easelDocument(id), drawn)

        // Clearing the archive ends an archived Easel for good (its document goes with it).
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelCloseButton.\(id.uuidString)", in: window))
        let archivedThird = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == id } }
        XCTAssertTrue(archivedThird)
        workspace.clearArchive(for: browser.currentSpace.profileID)
        let stored = await waitUntilAsync { await workspace.store?.storedEasels().contains { $0.id == id } == false }
        XCTAssertTrue(stored, "Clear Archive drops an archived Sketchbook's document")
        XCTAssertFalse(NSApp.isActive)
    }

    /// (Owner's decision, 2026-12-04) A Today Easel nobody has looked at for the archive threshold (12 h) is
    /// archived like a Today tab, and Restore brings its drawing back. Pinned and selected Easels stay.
    func partIdleTodayEaselIsAutoArchivedLikeATabAndRestoresItsDrawing() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        XCTAssertEqual(workspace.archiveThreshold, 12 * 3600, "The same 12 h clock as tabs")
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let idle = try XCTUnwrap(browser.newEasel())
        try draw(in: window)
        let drawn = try shownCanvas(in: window).document
        let pinned = try XCTUnwrap(browser.newEasel())
        try chooseMenuItem("aere.menu.pin", for: .item(pinned), in: browser)
        XCTAssertEqual(workspace.items[pinned]?.section, .pinned)
        let selectedEasel = try XCTUnwrap(browser.newEasel())
        XCTAssertEqual(browser.selectedEaselID, selectedEasel)

        // 13 hours later: the idle Today Easel goes, the pinned one and the one on screen stay.
        workspace.archiveSweep(now: Date().addingTimeInterval(13 * 3600))
        let gone = await waitUntil { workspace.items[idle] == nil }
        XCTAssertTrue(gone, "The idle Today Sketchbook is archived")
        XCTAssertNotNil(workspace.items[pinned], "A pinned Sketchbook is never archived")
        XCTAssertNotNil(workspace.items[selectedEasel], "The Sketchbook on screen is never archived")
        let tabGone = await waitUntil { workspace.items[tab.id] == nil }
        XCTAssertTrue(tabGone, "The idle Today tab went the same way")
        XCTAssertNil(browser.rootView.sidebar.todayRows.first { ($0 as? EaselRowView)?.itemID == idle })
        let archived = await waitUntilAsync {
            await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == idle && $0.kind == "easel" }
        }
        XCTAssertTrue(archived, "It is in the archive as a Sketchbook")

        // An hour after that, nothing else is old enough.
        workspace.archiveSweep(now: Date().addingTimeInterval(3600))
        XCTAssertNotNil(workspace.items[selectedEasel])

        // Restore: back in Today with the same drawing.
        let restored = await workspace.restoreArchived(idle, into: browser.currentSpace)
        XCTAssertEqual(restored?.kind, .easel)
        XCTAssertEqual(restored?.section, .today)
        XCTAssertEqual(workspace.easelDocument(idle), drawn, "The drawing survives auto-archive and restore")
        XCTAssertFalse(NSApp.isActive)
    }

    func partCloseButtonOnAPinnedEaselKeepsItPinnedWithItsDocument() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let site = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.pin(site.id)
        let id = try XCTUnwrap(browser.newEasel())
        try draw(in: window)
        let drawn = try shownCanvas(in: window).document
        workspace.pin(id)

        // The same × on a pinned site: unloads it and leaves the row pinned. An Easel does the same.
        browser.selectTab(id: site.id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.tabCloseButton.\(site.id.uuidString)", in: window))
        XCTAssertEqual(workspace.items[site.id]?.section, .pinned, "A pinned site stays pinned")
        XCTAssertFalse(site.isLoaded, "…and unloaded")

        browser.selectTab(id: id)
        XCTAssertEqual(browser.selectedEaselID, id)
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelCloseButton.\(id.uuidString)", in: window))
        XCTAssertEqual(workspace.items[id]?.section, .pinned, "A pinned Sketchbook stays pinned")
        XCTAssertNotNil(driver.findView(identifier: "aere.easelRow.Sketchbook", in: window))
        XCTAssertNotEqual(browser.selectedItemID, id, "Deselected")
        XCTAssertNil(driver.findView(identifier: "aere.easelCanvas", in: window), "The canvas is closed")
        XCTAssertEqual(workspace.easelDocument(id), drawn, "The document is kept")
        let archived = await workspace.archivedTabs(for: browser.currentSpace.profileID)
        XCTAssertFalse(archived.contains { $0.id == id }, "Pinned Sketchbooks aren't archived")

        // Selecting it again shows the same drawing.
        XCTAssertTrue(driver.pressElement(identifier: "aere.easelRow.Sketchbook", in: window))
        XCTAssertEqual(try shownCanvas(in: window).document, drawn)
        XCTAssertFalse(NSApp.isActive)
    }

    func partCommandWClosesAnEaselLikeItsCloseButton() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        _ = try await openTabAndWait(fixtureURL("/page-a"))

        // Today: ⌘W archives.
        let todayEasel = try XCTUnwrap(browser.newEasel())
        try draw(in: window)
        let drawn = try shownCanvas(in: window).document
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        XCTAssertNil(workspace.items[todayEasel])
        let archived = await waitUntilAsync { await workspace.archivedTabs(for: browser.currentSpace.profileID).contains { $0.id == todayEasel } }
        XCTAssertTrue(archived, "⌘W on a Today Sketchbook archives it")

        // Pinned: ⌘W unloads, the row stays.
        let pinnedEasel = try XCTUnwrap(browser.newEasel())
        try draw(in: window)
        workspace.pin(pinnedEasel)
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "w", modifierFlags: .command, keyCode: 13, in: window))
        XCTAssertEqual(workspace.items[pinnedEasel]?.section, .pinned)
        XCTAssertNotEqual(browser.selectedItemID, pinnedEasel)
        XCTAssertEqual(workspace.easelDocument(pinnedEasel).strokes.count, 2)

        // And the archived one comes back whole.
        let listed = await openArchive(in: window)
        XCTAssertTrue(listed)
        XCTAssertTrue(driver.pressElement(identifier: "aere.archivedRestoreButton.0", in: window))
        let back = await waitUntil { browser.selectedEaselID == todayEasel }
        XCTAssertTrue(back)
        XCTAssertEqual(try shownCanvas(in: window).document, drawn)
        XCTAssertFalse(NSApp.isActive)
    }

    func partSettingsSwitchHidesTheEaselButtonEverywhereAndSticks() async throws {
        let storage = UUID()
        var window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        var browser = try browser
        func buttonHidden(_ controller: BrowserWindowController) -> Bool {
            controller.rootView.sidebar.newEaselButton.isHidden
        }
        let second = try XCTUnwrap(app.openBrowserWindow())
        XCTAssertFalse(buttonHidden(browser))
        XCTAssertFalse(buttonHidden(second))
        XCTAssertTrue(AereSettings.shared.showsEaselButton, "On by default")

        let pane = AereSettingsPaneView(frame: NSRect(x: 0, y: 0, width: 480, height: AereSettingsPaneView.height))
        let settingsWindow = NSWindow(contentRect: pane.frame, styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.animationBehavior = .none
        settingsWindow.appearance = NSAppearance(named: .aqua)
        settingsWindow.contentView = pane
        settingsWindow.orderBack(nil)
        pane.layoutSubtreeIfNeeded()
        XCTAssertTrue(pane.showEaselButtonToggle.isOn)
        saveSnapshot(window: settingsWindow, "easel-sidebar-settings-on")

        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.showEaselButtonToggle", in: settingsWindow))
        XCTAssertFalse(pane.showEaselButtonToggle.isOn)
        XCTAssertFalse(AereSettings.shared.showsEaselButton)
        XCTAssertTrue(buttonHidden(browser), "Hidden in the first window…")
        XCTAssertTrue(buttonHidden(second), "…and the second")
        let sidebar = browser.rootView.sidebar
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertEqual(sidebar.todaySection.subviews.first { $0 is SectionHeaderView }?.frame.width ?? 0,
                       sidebar.newTabButton.frame.width + AereTheme.compactShadowOffset
                       - (sidebar.tidyTabsButton.isHidden ? 0 : 30), accuracy: 1,
                       "The Today header takes the freed room (less the Tidy button's, when shown): no gap")
        saveSnapshot(of: sidebar, "easel-sidebar-button-off")
        saveSnapshot(window: settingsWindow, "easel-sidebar-settings-off")

        // New Easel is still there from the Command Bar.
        try runCommand("New Sketchbook", in: browser)
        XCTAssertNotNil(browser.selectedEaselID)
        let created = try XCTUnwrap(browser.selectedEaselID)
        XCTAssertEqual(try XCTUnwrap(app.workspace).items[created]?.section, .today)

        // It sticks across a relaunch (the same defaults) and shows again when switched back on.
        settingsWindow.close()
        window = relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        browser = try self.browser
        XCTAssertFalse(AereSettings.shared.showsEaselButton, "Saved")
        XCTAssertTrue(buttonHidden(browser))
        XCTAssertNil(driver.findView(identifier: "aere.newEaselButton", in: window).flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0 })
        AereSettings.shared.setShowsEaselButton(true)
        XCTAssertFalse(buttonHidden(browser))
        XCTAssertFalse(NSApp.isActive)
    }

    /// Pinned site + pinned Easel + Today Easel, hovered / selected, for the screenshots.
    func partHoverShowsTheCloseButtonOnEaselRowsInBothSections() async throws {
        let window = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let sidebar = browser.rootView.sidebar
        let site = try await openTabAndWait(fixtureURL("/page-a"))
        workspace.pin(site.id)
        let pinnedEasel = try XCTUnwrap(browser.newEasel())
        workspace.pin(pinnedEasel)
        let todayEasel = try XCTUnwrap(browser.newEasel())
        browser.selectTab(id: site.id)
        sidebar.layoutSubtreeIfNeeded()

        let pinnedRow = try XCTUnwrap(sidebar.pinnedRows.first { ($0 as? EaselRowView)?.itemID == pinnedEasel } as? EaselRowView)
        let todayRow = try XCTUnwrap(sidebar.todayRows.first { ($0 as? EaselRowView)?.itemID == todayEasel } as? EaselRowView)
        XCTAssertTrue(pinnedRow.closeButton.isHidden, "Not shown at rest")
        XCTAssertTrue(todayRow.closeButton.isHidden)
        hover(pinnedRow, in: window)
        XCTAssertFalse(pinnedRow.closeButton.isHidden, "Shown on hover, as on a site row")
        saveSnapshot(of: sidebar, "easel-sidebar-hover-pinned-easel")
        hover(pinnedRow, in: window, entering: false)
        XCTAssertTrue(pinnedRow.closeButton.isHidden)
        hover(todayRow, in: window)
        XCTAssertFalse(todayRow.closeButton.isHidden)
        saveSnapshot(of: sidebar, "easel-sidebar-hover-today-easel")
        hover(todayRow, in: window, entering: false)

        browser.selectTab(id: todayEasel)
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertFalse(todayRow.closeButton.isHidden, "Shown while selected")
        saveSnapshot(of: sidebar, "easel-sidebar-selected-today-easel")
        browser.selectTab(id: pinnedEasel)
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertFalse(pinnedRow.closeButton.isHidden)
        saveSnapshot(of: sidebar, "easel-sidebar-selected-pinned-easel")
        XCTAssertFalse(NSApp.isActive)
    }

}
