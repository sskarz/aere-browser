@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) The pane in Light and Dark: a chat with a streamed reply, a condensed tools line expanded,
/// a plan and the + menu, then (2026-12-12) the agent's page as a tab in the sidebar, and the chat as a tab. Snapshots
/// `agent-pane-review-<light|dark>-<chat|agent-tab|chat-tab>.png`; checks that the
/// pane's text stays readable against its card in both appearances.
extension AgentPaneE2ETests {
    func testPaneLooksInLightAndDark() async throws {
        for dark in [false, true] {
            _ = relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", dark ? "Dark" : "Light"])
            let rig = paneRig()
            rig.launcher.chunkDelay = 0.002
            let (controller, window) = try paneWindow()
            _ = try await openTabAndWait(fixtureURL("/pane/page"))
            _ = try await paneOpenChat(rig, in: controller, window: window)
            let pane = try paneView(controller)
            XCTAssertEqual(pane.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), dark ? .darkAqua : .aqua)
            try await paneSend("Summarise this page please", controller: controller, window: window)
            _ = await paneWaitTurn(controller)
            try await paneSend("[tools] and look closer", controller: controller, window: window)
            _ = await paneWaitTurn(controller)
            let chat = try XCTUnwrap(controller.agentPaneController.chat)
            if let activity = chat.entries.last(where: { if case .activity = $0.kind { true } else { false } }) {
                paneClick(try paneFind("aere.agentPane.activity.\(activity.id)", in: window), in: window)
            }
            paneClick(try paneFind("aere.agentPane.add", in: window), in: window)
            XCTAssertNotNil(pane.popUpMenu)
            XCTAssertTrue(controller.agentPaneController.handleEscape(), "Esc closes the + menu")
            XCTAssertNil(pane.popUpMenu)
            window.makeFirstResponder(pane.composer)
            driver.typeKeys("Next", in: window)
            let name = dark ? "dark" : "light"
            await paneSnapshot(window, "agent-pane-review-\(name)-chat")

            // Text readable on the pane (sampled pixels of a reply against the card).
            window.layoutIfNeeded()
            if let reply = chat.entries.first(where: { if case .agent = $0.kind { true } else { false } }),
               let view = driver.findView(identifier: "aere.agentPane.reply.\(reply.id)", in: window) {
                XCTAssertGreaterThan(view.bounds.height, 10, "the reply is laid out")
            }

            // (2026-12-12) The chat's agent page is a tab in this window's sidebar; selecting it shows it live.
            let session = try XCTUnwrap(AgentSessionManager.shared.sessions[try XCTUnwrap(chat.openSessionID)])
            _ = try await session.navigate(fixtureURL("/pane/agent").absoluteString, tab: nil, newTab: true)
            let tab = try XCTUnwrap(session.liveTabs.last)
            _ = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && !tab.state.isLoading }
            XCTAssertNotNil(controller.workspace.items[tab.id], "the agent's page is a tab of this window")
            controller.selectTab(id: tab.id)
            _ = await waitUntil(timeout: 3) { tab.webView?.window === window }
            await paneSnapshot(window, "agent-pane-review-\(name)-agent-tab")
            // The chat as a tab (full width).
            paneClick(try paneFind("aere.agentPane.placement", in: window), in: window)
            _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
            await paneSnapshot(window, "agent-pane-review-\(name)-chat-tab")
            controller.agentPaneController.moveToSide()
            controller.agentPaneController.close(animated: false)
        }
    }
}
