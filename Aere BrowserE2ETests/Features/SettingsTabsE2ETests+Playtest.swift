@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Play-test sweep 2026-12-13) ⌘W with Settings in front, blocking switched off for Spaces made later, and the
/// menu bar with no browser window.
@MainActor
extension SettingsTabsE2ETests {
    /// File ▸ Close Tab (⌘W) with Settings in front closes Settings, not a tab in the browser window behind it.
    func testCloseTabWithSettingsInFrontClosesSettingsNotATab() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        let workspace = try workspace
        _ = try await openTabAndWait(fixtureURL("/"))
        _ = try await openTabAndWait(fixtureURL("/?second"))
        let tabsBefore = workspace.todayItems(in: browser.currentSpace).count
        let controller = AereAppController.shared.showSettings()
        let settings = try XCTUnwrap(controller.window)
        XCTAssertTrue(settings.isVisible)

        AereAppController.shared.closeTabOrFrontWindow(keyWindow: settings)
        let closed = await waitUntil(timeout: 3) { !settings.isVisible }
        XCTAssertTrue(closed, "Settings closes")
        XCTAssertEqual(workspace.todayItems(in: browser.currentSpace).count, tabsBefore, "No tab closed behind it")

        // With the browser window in front ⌘W still closes the selected tab.
        AereAppController.shared.closeTabOrFrontWindow(keyWindow: browser.window)
        let tabClosed = await waitUntil(timeout: 3) { workspace.todayItems(in: browser.currentSpace).count == tabsBefore - 1 }
        XCTAssertTrue(tabClosed)
    }

    /// Settings' "Block ads and trackers" switched off also covers a Space made afterwards, and the switch still
    /// reads Off.
    func testBlockingSwitchedOffCoversSpacesMadeLater() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let workspace = try workspace
        let blocking = try XCTUnwrap(workspace.contentBlocking)
        let controller = AereAppController.shared.showSettings()
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.tab.privacy", in: window))
        controller.tabsView.finishTransition()
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.settings.contentBlockingToggle", in: window) as? ScribbleToggle)
        if toggle.isOn { XCTAssertTrue(driver.pressElement(identifier: "aere.settings.contentBlockingToggle", in: window)) }
        XCTAssertFalse(toggle.isOn)
        XCTAssertTrue(workspace.spaces.allSatisfy { !blocking.isEnabled(inSpace: $0.id) })

        let later = try workspace.createSpace(name: "Later", theme: .blue)
        XCTAssertFalse(blocking.isEnabled(inSpace: later.id), "A Space made after blocking was switched off doesn't block")

        // Switched back on: a new Space blocks as before.
        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.contentBlockingToggle", in: window))
        XCTAssertTrue(toggle.isOn)
        let after = try workspace.createSpace(name: "After", theme: .green)
        XCTAssertTrue(blocking.isEnabled(inSpace: after.id))
        window.orderOut(nil)
    }

    /// With the last browser window closed, the page items of the menu bar are off; a new window turns them on.
    func testPageMenuItemsAreOffWithNoBrowserWindow() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try browser
        _ = try await openTabAndWait(fixtureURL("/"))
        XCTAssertTrue(PageMenuModel.shared.pageActionsEnabled)
        browser.window?.close()
        XCTAssertTrue(app.browserControllers.isEmpty)
        XCTAssertFalse(PageMenuModel.shared.pageActionsEnabled, "Reload, Print, Copy URL… are off with no window")

        let next = try XCTUnwrap(app.openBrowserWindow())
        _ = next.openTab(url: fixtureURL("/?again"))
        let on = await waitUntil(timeout: 5) { PageMenuModel.shared.pageActionsEnabled }
        XCTAssertTrue(on, "A new window with a page turns them back on")
    }
}
