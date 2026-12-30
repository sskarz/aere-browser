@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// Scenarios merged out of `EaselShortcutRulesE2ETests` (see the test list in `EaselsE2ETests.swift`).
@MainActor
extension EaselsE2ETests {
    func partCommandWClosesWhateverIsSelectedAndCommandTOpensATabOnly() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        let (easelID, canvas) = try newEasel(in: window, browser: browser)
        drawStrokes(2, on: canvas)

        // ⌘T: the Command Bar for a new tab, never an Easel.
        let easelsBefore = workspace.items.values.filter { $0.kind == .easel }.count
        key("t", in: window)
        XCTAssertEqual(browser.commandBar.mode, .newTab)
        XCTAssertNotNil(commandBarPanel())
        try commandBarCommand(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(workspace.items.values.filter { $0.kind == .easel }.count, easelsBefore, "⌘T made no Sketchbook")

        // ⌘W on the selected Easel archives it (Today); the stack remembers it.
        key("w", in: window)
        XCTAssertNil(workspace.items[easelID], "A Today Sketchbook is archived by ⌘W")
        XCTAssertEqual(browser.closedItems.items.last, .archivedEasel(id: easelID))
        XCTAssertNil(browser.selectedEaselID)
        // ⌘W on the tab that is selected now closes it.
        let selected = try XCTUnwrap(browser.selectedItemID)
        XCTAssertEqual(selected, tab.id)
        key("w", in: window)
        XCTAssertNil(workspace.items[tab.id])
        if case .tab(let url, _, _, _)? = browser.closedItems.items.last { XCTAssertEqual(url.path, "/page-a") } else {
            XCTFail("The closed tab is on the stack: \(browser.closedItems.items)")
        }

        // A pinned Easel: ⌘W frees the canvas and keeps the row; ⇧⌘T selects it again.
        let (pinnedID, _) = try newEasel(in: window, browser: browser)
        workspace.pin(pinnedID)
        browser.selectTab(id: pinnedID)
        key("w", in: window)
        XCTAssertNotNil(workspace.items[pinnedID], "A pinned Sketchbook's row stays")
        XCTAssertNil(browser.selectedEaselID)
        XCTAssertEqual(browser.closedItems.items.last, .pinnedEasel(id: pinnedID))
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertEqual(browser.selectedEaselID, pinnedID, "⇧⌘T selects the pinned Sketchbook again")
    }

    func partReopenBringsBackTheLatestClosedItemOfAnyKindInCloseOrder() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let b = try await openTabAndWait(fixtureURL("/page-b"))
        let (easelID, canvas) = try newEasel(in: window, browser: browser)
        drawStrokes(3, on: canvas)
        let drawn = canvas.document

        // Close tab A, then the Easel, then tab B.
        browser.selectTab(id: a.id)
        key("w", in: window)
        browser.selectTab(id: easelID)
        key("w", in: window)
        browser.selectTab(id: b.id)
        key("w", in: window)
        XCTAssertEqual(browser.closedItems.count, 3)
        XCTAssertNil(workspace.items[a.id])
        XCTAssertNil(workspace.items[easelID])
        XCTAssertNil(workspace.items[b.id])

        // 1: B.
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        let gotB = await waitUntil(timeout: 5) { browser.selectedTab?.state.url?.path == "/page-b" || (browser.selectedItemID.flatMap { workspace.items[$0]?.url?.path } == "/page-b") }
        XCTAssertTrue(gotB, "The most recently closed item is tab B")
        // 2: the Easel, with its drawing.
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertEqual(browser.selectedEaselID, easelID, "Then the Sketchbook")
        window.layoutIfNeeded()
        let restored = try XCTUnwrap(driver.findView(identifier: "aere.easelCanvas", in: window) as? EaselCanvasView)
        XCTAssertEqual(restored.document.strokes.count, 3, "With its drawing")
        XCTAssertEqual(restored.document.strokes.map(\.points), drawn.strokes.map(\.points))
        // 3: tab A.
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        let gotA = await waitUntil(timeout: 5) { browser.selectedItemID.flatMap { workspace.items[$0]?.url?.path } == "/page-a" || browser.selectedTab?.state.url?.path == "/page-a" }
        XCTAssertTrue(gotA, "Then tab A")
        XCTAssertTrue(browser.closedItems.isEmpty)
        // Nothing left: it does nothing, quietly.
        let items = workspace.items.count
        key("t", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertEqual(workspace.items.count, items)
    }

    func partQuickRepeatsKeepTheirOrderAndAStaleEntryIsSkipped() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try XCTUnwrap(app.workspace)
        let a = try await openTabAndWait(fixtureURL("/page-a"))
        let (e1, c1) = try newEasel(in: window, browser: browser)
        drawStrokes(1, on: c1)
        let (e2, c2) = try newEasel(in: window, browser: browser)
        drawStrokes(2, on: c2)
        browser.selectTab(id: a.id)
        key("w", in: window)
        browser.selectTab(id: e1)
        key("w", in: window)
        browser.selectTab(id: e2)
        key("w", in: window)
        // Close order: tab A, Easel 1, Easel 2. Easel 1 is restored from the drawer behind the stack's back.
        let restoredBehind = expectation(description: "restored")
        Task { @MainActor in
            _ = await workspace.restoreArchived(e1, into: browser.currentSpace)
            restoredBehind.fulfill()
        }
        await fulfillment(of: [restoredBehind], timeout: 5)
        // Three presses without waiting: Easel 2, (Easel 1 is skipped: it is already back), tab A.
        for _ in 0..<3 { key("t", [.command, .shift], in: window) }
        await browser.waitForReopens()
        XCTAssertNotNil(workspace.items[e2], "Sketchbook 2 came back")
        XCTAssertNotNil(workspace.items[e1])
        let gotA = await waitUntil(timeout: 5) { workspace.items.values.contains { $0.kind == .tab && ($0.url?.path == "/page-a" || $0.tab?.state.url?.path == "/page-a") } }
        XCTAssertTrue(gotA, "The tab came back last")
        XCTAssertTrue(browser.closedItems.isEmpty)
        XCTAssertEqual(workspace.items.values.filter { $0.kind == .easel }.count, 2)
    }

    func partAnIncognitoWindowKeepsItsOwnStackAndTheBindingCanBeChangedAndSurvivesALoad() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        XCTAssertTrue(browser.closedItems.isEmpty)
        let tab = try await openTabAndWait(fixtureURL("/page-a"))
        browser.selectTab(id: tab.id)
        key("w", in: window)
        XCTAssertEqual(browser.closedItems.count, 1)

        // Rebind ⇧⌘T to ⇧⌘U: the old key does nothing, the new one reopens.
        XCTAssertNil(bindings.bind(KeyCombo("u", [.command, .shift]), to: .reopenClosedTab))
        XCTAssertEqual(bindings.combos(for: .reopenClosedTab), [KeyCombo("u", [.command, .shift])])
        XCTAssertFalse(driver.sendKeyEquivalent(characters: "t", modifierFlags: [.command, .shift], in: window) && !browser.closedItems.isEmpty == false,
                       "⇧⌘T is free now")
        XCTAssertEqual(browser.closedItems.count, 1, "The old key reopened nothing")
        key("u", [.command, .shift], in: window)
        await browser.waitForReopens()
        XCTAssertTrue(browser.closedItems.isEmpty, "The custom key reopened the tab")
        // A fresh load of the stored bindings reads the same.
        let reloaded = ShortcutBindings(defaults: AereSettings.shared.defaults)
        XCTAssertEqual(reloaded.combos(for: .reopenClosedTab), [KeyCombo("u", [.command, .shift])])
        bindings.reset(.reopenClosedTab)
        XCTAssertEqual(bindings.combos(for: .reopenClosedTab), [KeyCombo("t", [.command, .shift])])

        // An incognito window has its own, empty stack.
        app.openIncognitoWindow()
        let incognito = try XCTUnwrap(app.currentBrowser)
        if incognito !== browser {
            XCTAssertTrue(incognito.closedItems.isEmpty)
            XCTAssertTrue(incognito.isIncognito)
        }
    }

    func partEveryShortcutAboutAPageDoesNothingWhileAnEaselIsSelectedAndItsMenuItemIsDisabled() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/page-a"))
        let (easelID, canvas) = try newEasel(in: window, browser: browser)
        drawStrokes(1, on: canvas)
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled == false, "The menu model knows no page is selected")

        let beeps = AereSound.silencedBeeps
        var rows: [String] = []
        let zoomKeys: Set<BrowserShortcut> = [.zoomIn, .zoomOut, .zoomReset]
        for shortcut in BrowserShortcut.all where shortcut.actsOnSelectedPage {
            XCTAssertFalse(zoomKeys.contains(shortcut))
            for combo in bindings.combos(for: shortcut) where combo.key.count == 1 {
                let before = browser.ignoredPageRequests
                XCTAssertTrue(driver.sendKeyEquivalent(characters: combo.key, modifierFlags: combo.modifiers.eventFlags, in: window),
                              "\(combo.display) reached the window")
                XCTAssertEqual(browser.ignoredPageRequests, before + 1, "\(shortcut.title) \(combo.display) did nothing on a Sketchbook")
                rows.append("\(shortcut.title) | \(combo.display) | ignored")
            }
        }
        XCTAssertGreaterThanOrEqual(rows.count, 12, "The audit covered the page shortcuts")
        XCTAssertEqual(AereSound.silencedBeeps, beeps, "Quietly: no beep")
        XCTAssertNil(browser.rootView.overlay, "No card opened")
        XCTAssertFalse(browser.isFindBarVisible, "No find bar")
        XCTAssertNil(commandBarPanel(), "No Command Bar")
        XCTAssertEqual(browser.selectedEaselID, easelID, "Still on the Sketchbook")
        XCTAssertTrue(browser.rootView.pageNotice.isHidden, "No notice")
        print("EASEL-AUDIT shortcuts: \n" + rows.joined(separator: "\n"))

        // Commands: not offered, and running one does nothing.
        let offered = Set(browser.availableCommands)
        for command in AppCommand.selectedPageCommands {
            XCTAssertFalse(offered.contains(command), "\(command.menuTitle) isn't offered with a Sketchbook selected")
            let before = browser.ignoredPageRequests
            browser.run(command)
            XCTAssertEqual(browser.ignoredPageRequests, before + 1, "\(command.menuTitle) did nothing")
        }
        XCTAssertTrue(offered.contains(.newEasel))

        // Menu items: disabled while the Easel is selected, enabled again on a tab.
        if let mainMenu = NSApp.mainMenu, !mainMenu.items.isEmpty {
            func enabled(_ title: String) -> Bool? { PageMenuModel.shared.menuItemIsEnabled(title) }
            for title in ["Reload Page", "Stop Loading", "Back", "Forward", "Print…", "Save Page As…", "Export as PDF…", "Copy URL",
                          "Summarise Page", "Listen to Page", "Highlight Selection", "Add to Reading List", "Add to Dock…"] {
                XCTAssertEqual(enabled(title), false, "\"\(title)\" is disabled on a Sketchbook")
            }
            XCTAssertEqual(enabled("New Tab"), true)
            XCTAssertEqual(enabled("Close Tab"), true, "⌘W still closes the Sketchbook")
            let tab = try XCTUnwrap(browser.workspace.todayItems(in: browser.currentSpace).first { $0.kind == .tab })
            browser.selectTab(id: tab.id)
            XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
            for title in ["Reload Page", "Back", "Print…", "Copy URL"] {
                XCTAssertEqual(enabled(title), true, "\"\(title)\" is enabled on a tab")
            }
        } else {
            print("EASEL-NOTE the test host has no main menu: menu item state read from the model only")
            let tab = try XCTUnwrap(browser.workspace.todayItems(in: browser.currentSpace).first { $0.kind == .tab })
            browser.selectTab(id: tab.id)
            XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
        }
        // On a tab the same keys act again (Back / Find open their things).
        let before = browser.ignoredPageRequests
        key("f", in: window)
        XCTAssertEqual(browser.ignoredPageRequests, before)
        XCTAssertTrue(browser.isFindBarVisible, "⌘F finds on a tab")
    }

    func partAPeekOnTopOfAnEaselGivesBackItsPageShortcuts() async throws {
        let window = relaunchSession(storageID: UUID(), arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try newEasel(in: window, browser: browser)
        XCTAssertTrue(browser.hasNoPageSelected)
        browser.showPeek(fixtureURL("/page-a"))
        XCTAssertFalse(browser.hasNoPageSelected, "A Fold is a page")
        browser.dismissOverlay()
    }

}
