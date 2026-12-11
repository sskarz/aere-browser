@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Review round 2026-12-11, #1692) Settings ▸ Agents reads the accounts (a Keychain query) only while the page is in a
/// window and Agents are on, not on every settings change anywhere.
extension AgentSettingsE2ETests {
    func testReviewAccountsRefreshOnlyInAWindowWithAgentsOn() throws {
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        let page = AgentsSettingsPageView(frame: NSRect(x: 0, y: 0, width: AereSettingsTabsView.pageWidth, height: 600))
        // The section reads once when it is built (it is also used on its own); the page adds nothing out of a window.
        let base = page.accounts.refreshCount
        XCTAssertLessThanOrEqual(base, 1, "built out of a window: no extra accounts reads")
        AereSettings.shared.setAgentsConsoleCapture(false)  // any setting change
        AereSettings.shared.setAgentsConsoleCapture(true)
        XCTAssertEqual(page.accounts.refreshCount, base)

        let window = NSWindow(contentRect: page.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = page
        window.orderBack(nil)
        uiWindows.append(window)
        XCTAssertEqual(page.accounts.refreshCount, base, "in a window but Agents off: still none")

        AereSettings.shared.setAgentsEnabled(true)
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsEnabled(false) }
        let afterOn = page.accounts.refreshCount
        XCTAssertGreaterThan(afterOn, base, "Agents on with the page shown: the accounts are read")

        window.contentView = NSView(frame: page.frame)
        AereSettings.shared.setAgentsConsoleCapture(false)
        AereSettings.shared.setAgentsConsoleCapture(true)
        XCTAssertEqual(page.accounts.refreshCount, afterOn, "out of the window again: settings changes don't read them")
    }
}
