@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-11, owner: "there is no button that is obvious to me on how to spawn the ai agent stuff") The pane has a
/// visible way in: the sidebar footer's Agent button toggles it (and shows when it is open), it is hidden in private
/// windows, and with Agents off the pane offers "Turn on Agents" right there.
extension AgentPaneE2ETests {
    func testSidebarAgentButtonOpensAndClosesThePane() async throws {
        _ = paneRig()
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: AgentPaneButton.everOpenedKey) }
        let (controller, window) = try paneWindow()
        let button = try XCTUnwrap(driver.findView(identifier: "aere.agentPaneButton", in: window) as? AgentPaneButton)
        controller.rootView.layoutSubtreeIfNeeded()
        XCTAssertFalse(button.isHiddenOrHasHiddenAncestor, "the button is in the footer")
        XCTAssertFalse(button.frame.isEmpty)
        let sidebar = controller.rootView.sidebar
        XCTAssertFalse(button.frame.intersects(sidebar.downloadsButton.frame), "beside Downloads, not over it")
        // (2026-12-13) The footer's one row: Agent at the left end, then the Spaces, Downloads' place and "+".
        XCTAssertLessThan(button.frame.midX, sidebar.newSpaceButton.frame.minX, "left of the +")
        XCTAssertEqual(button.frame.midY, sidebar.newSpaceButton.frame.midY, accuracy: 0.5, "on the +'s row")
        XCTAssertEqual(button.accessibilityValue() as? String, "closed")
        XCTAssertFalse(button.isSayingHello, "no hello under tests")

        button.performClick(nil)
        XCTAssertTrue(controller.isAgentPaneOpen)
        XCTAssertEqual(button.accessibilityValue() as? String, "open")
        XCTAssertTrue(UserDefaults.standard.bool(forKey: AgentPaneButton.everOpenedKey))
        await paneSnapshot(window, "agent-pane-footer-button-open")

        button.performClick(nil)
        controller.rootView.landAgentPaneMotion()
        XCTAssertFalse(controller.isAgentPaneOpen)
        XCTAssertEqual(button.accessibilityValue() as? String, "closed")

        // ⇧⌘A keeps the button in step.
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertEqual(button.accessibilityValue() as? String, "open")
        controller.agentPaneController.close(animated: false)
        XCTAssertEqual(button.accessibilityValue() as? String, "closed")

        // A private window has no Agent button.
        let incognito = AereAppController.shared.openIncognitoWindow()
        addTeardownBlock { MainActor.assumeIsolated { incognito.window?.close() } }
        XCTAssertTrue(incognito.rootView.sidebar.agentButton.isHidden)
    }

    func testAgentsOffPaneOffersTurnOn() async throws {
        let rig = paneRig(agentsOn: false)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: AgentPaneButton.everOpenedKey) }
        let (controller, window) = try paneWindow()
        controller.rootView.sidebar.agentButton.performClick(nil)
        let pane = try paneView(controller)
        XCTAssertEqual(pane.mode, .unavailable)
        pane.layoutSubtreeIfNeeded()
        let turnOn = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.turnOn", in: window) as? ScribbleNSButton)
        XCTAssertFalse(turnOn.isHidden)
        XCTAssertTrue(rig.launcher.clients.isEmpty, "nothing runs before the switch")
        await paneSnapshot(window, "agent-pane-turn-on")

        turnOn.performClick(nil)
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        // (Agents redesign PR 2) A new chat starts with the first ready agent.
        _ = await waitUntil(timeout: 3) { pane.mode == .chat && controller.agentPaneController.chat != nil }
        XCTAssertEqual(pane.mode, .chat)
        pane.layoutSubtreeIfNeeded()
        XCTAssertTrue(turnOn.isHidden, "gone once Agents are on")
    }
}
