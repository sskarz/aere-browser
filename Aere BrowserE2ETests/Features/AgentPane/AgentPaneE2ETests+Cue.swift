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
        XCTAssertLessThanOrEqual(pane.transcript.restingEnd, ledge.point.y - CuePerchView.room, "the last line stays clear of him")
        XCTAssertEqual(pane.transcript.frame.maxY, ledge.point.y + AgentPaneTranscriptView.behind, "the chat goes on behind him")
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

    /// (2026-12-25) No bar behind him: words go down to the box, a press beside or on him is theirs, and he makes way for the pointer.
    func testTheChatGoesOnBehindCueAndHeMakesWay() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller), cue = pane.cue
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        for index in 0..<6 {
            XCTAssertTrue(chat.send("message \(index): " + String(repeating: "Words that fill several lines of the chat. ", count: 12), context: [], contextNames: nil))
            let ended = await paneWaitTurn(controller)
            XCTAssertTrue(ended)
        }
        chat.flush()
        window.layoutIfNeeded()
        let transcript = pane.transcript, clip = transcript.contentView
        let document = try XCTUnwrap(transcript.documentView), ledge = try XCTUnwrap(pane.cueLedge)
        let end = document.frame.height - clip.bounds.height
        XCTAssertGreaterThan(end, 200)
        XCTAssertEqual(clip.bounds.minY, end, accuracy: 1, "at the end")
        let him = CGPoint(x: ledge.point.x, y: ledge.point.y - 18)
        func point() throws {
            cue.mouseMoved(with: try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: cue.convert(him, to: nil), modifierFlags: [], timestamp: 0,
                                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        try point()
        XCTAssertFalse(cue.isAside, "nothing is behind him at the end")

        // Scrolled up, with the pointer still there.
        clip.scroll(to: NSPoint(x: 0, y: end - 150))
        transcript.reflectScrolledClipView(clip)
        XCTAssertTrue(cue.isAside)
        for x in [him.x, him.x + 120] {
            let spot = pane.convert(CGPoint(x: x, y: him.y), to: nil)
            let hit = window.contentView?.hitTest(try XCTUnwrap(window.contentView?.superview).convert(spot, from: nil))
            XCTAssertTrue(hit?.isDescendant(of: transcript) == true, "\(String(describing: hit))")
        }
        await paneSnapshot(window, "agent-pane-cue-aside")

        clip.scroll(to: NSPoint(x: 0, y: end))
        transcript.reflectScrolledClipView(clip)
        let isBack = await waitUntil(timeout: 2) { !cue.isAside }
        XCTAssertTrue(isBack)
    }
}
