@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Media in chats, 2026-12-25) Pictures and sounds of an answer and of a step in a real window, with real clicks.
extension AgentPaneE2ETests {
    func testPaneShowsThePicturesAndSoundsOfAnAnswer() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        let kept = AgentPaneMediaDesk.folder(of: chat.projectKey)
        addTeardownBlock { try? FileManager.default.removeItem(at: kept) }
        try await paneSend("[media]", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        func views() -> [AgentPaneMediaView] {
            (pane.transcript.rows.last { $0 is AgentPaneAgentRow } as? AgentPaneAgentRow)?.markdown.blockViews.compactMap { $0 as? AgentPaneMediaView } ?? []
        }
        func tiles() -> [AgentPaneMediaTile] { views().flatMap(\.tiles) }
        let drawn = await waitUntil(timeout: 5) { tiles().count == 3 && tiles()[0].picture != nil && tiles()[2].found == .asks }
        XCTAssertTrue(drawn, "\(tiles().map { "\($0.item.words) \(String(describing: $0.found))" })")
        window.layoutIfNeeded()
        XCTAssertEqual(tiles()[0].frame.width / tiles()[0].frame.height, 1.6, accuracy: 0.05, "its own shape")
        for (above, below) in zip(pane.transcript.rows, pane.transcript.rows.dropFirst()) where below.frame.height > 0 {
            XCTAssertLessThanOrEqual(above.frame.maxY, below.frame.minY + 0.5, "nothing lies over what follows")
        }

        // The sound plays in its place, and stops when the row goes.
        let sound = tiles()[1]
        sound.scrollToVisible(sound.bounds)
        paneClick(sound, in: window)
        XCTAssertNotNil(sound.player, "a press plays it")
        AgentPaneMediaPlayer.stopAll()
        XCTAssertNil(sound.player)

        // A web picture from a site the agent didn't read waits for a press, and is asked for only then.
        let waiting = tiles()[2]
        waiting.scrollToVisible(waiting.bounds)
        LinkSafety.setResolverForTests { _ in nil }
        defer { LinkSafety.setResolverForTests(nil) }
        paneClick(waiting, in: window)
        let asked = await waitUntil(timeout: 5) { waiting.found == .offline }
        XCTAssertTrue(asked, "\(String(describing: waiting.found))")

        // The step's picture is in the step.
        let row = try XCTUnwrap(pane.transcript.rows.compactMap { $0 as? AgentPaneActivityRow }.first)
        if !row.isExpanded { paneClick(row.toggle, in: window) }
        window.layoutIfNeeded()
        let step = try XCTUnwrap(row.steps.first)
        step.scrollToVisible(step.bounds)
        paneClick(step.header, in: window)
        let opened = await waitUntil(timeout: 5) { step.mediaView?.tiles.first?.picture != nil }
        XCTAssertTrue(opened)
    }
}
