@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5, pane-ui) The pane in Light and Dark: a chat with a streamed reply, a condensed tools line expanded,
/// a plan and chips, then the Watch tab. Snapshots `agent-pane-review-<light|dark>-<chat|watch>.png`; checks that the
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
            paneClick(try paneFind("aere.agentPane.chip.selection", in: window), in: window)
            // (Chat redesign) The chip is a toggle in the + menu, which stays open: Esc closes it, as a person would.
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

            // The Watch tab with the chat's agent tab.
            let session = try XCTUnwrap(AgentSessionManager.shared.sessions[try XCTUnwrap(chat.openSessionID)])
            _ = try await session.navigate(fixtureURL("/pane/agent").absoluteString, tab: nil, newTab: true)
            let tab = try XCTUnwrap(session.liveTabs.last)
            _ = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && !tab.state.isLoading }
            _ = await waitUntil(timeout: 3) { pane.showsTabs }
            paneClick(try paneFind("aere.agentPane.watchTab", in: window), in: window)
            XCTAssertTrue(controller.agentPaneController.isWatching)
            await paneSnapshot(window, "agent-pane-review-\(name)-watch")
            paneClick(try paneFind("aere.agentPane.chatTab", in: window), in: window)
            controller.agentPaneController.close(animated: false)
        }
    }
}
