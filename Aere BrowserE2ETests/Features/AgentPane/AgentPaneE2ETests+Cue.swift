@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (docs/features/cue-mascot.md) Cue in a chat, and on the sidebar's Agents button, through a real turn.
extension AgentPaneE2ETests {
    func testCueStandsOnTheBoxAndShowsWhatTheAgentDoes() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller), button = controller.rootView.sidebar.agentButton
        window.layoutIfNeeded()

        // A new chat: large, between the heading and the box.
        let new = try XCTUnwrap(pane.cueLedge)
        XCTAssertTrue(new.isNew)
        XCTAssertEqual(new.point.y, pane.composerCard.frame.minY)
        XCTAssertGreaterThan(new.point.y - new.up, pane.empty.frame.maxY, "he doesn't stand in the heading")
        XCTAssertTrue(button.peek.isSelected)

        // At work: small, on the box, clear of the chat.
        client.chunkDelay = 0.05
        try await paneSend("[slow]", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { pane.cue.mood == .work && button.peek.agents == .working }
        XCTAssertEqual(pane.cue.mood, .work)
        XCTAssertEqual(button.peek.agents, .working)
        window.layoutIfNeeded()
        let ledge = try XCTUnwrap(pane.cueLedge)
        XCTAssertFalse(ledge.isNew)
        XCTAssertEqual(ledge.point.y, pane.composerCard.frame.minY)
        XCTAssertLessThanOrEqual(pane.transcript.frame.maxY, ledge.point.y - CuePerchView.room)
        controller.agentPaneController.chat?.cancel()
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(pane.cue.mood, .rest, "stopped, not done")

        // A question: he looks over its card.
        try await paneSend("[ask] may I", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { pane.permissionCard != nil && button.peek.agents == .needYou }
        window.layoutIfNeeded()
        XCTAssertEqual(pane.cue.mood, .ask)
        XCTAssertEqual(button.peek.agents, .needYou)
        let card = try XCTUnwrap(pane.permissionCard)
        XCTAssertEqual(try XCTUnwrap(pane.cueLedge).point.y, card.frame.minY + card.sheetRect.minY)
        await paneSnapshot(window, "agent-pane-cue-asks")
    }
}
