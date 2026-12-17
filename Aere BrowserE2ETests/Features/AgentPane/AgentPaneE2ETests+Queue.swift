@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-17, "Add message queueing and interrupt to agent chats") Writing while the agent works, with real keys, the
/// way each harness's own terminal does it: Claude Code (Return queues, ↑ takes back, ⌃Return sends now) and Codex
/// (Return steers, Tab queues, ⌥↑ takes back the last, Esc puts the queue back into the box). Every harness's rules
/// are unit-tested in AgentPaneQueueUnitTests.
extension AgentPaneE2ETests {
    func testQueueWhileClaudeCodeWorksWithItsOwnKeys() async throws {
        let rig = paneRig()
        rig.launcher.steeringByKind[.claude] = .steeringRequest
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)

        try await paneSend("[slow] go", controller: controller, window: window)
        // (The turn shows as running at once; its prompt reaches the agent once the chat's picks are in.)
        let running = await waitUntil(timeout: 5) { chat.isRunning && pane.isTurnRunning && client.prompts.count == 1 }
        XCTAssertTrue(running)
        XCTAssertEqual(pane.composerCard.hint.stringValue, "return queues · ⌃return sends now · esc stops")
        XCTAssertEqual(pane.composer.placeholder, "Queue a message for Claude Code…")

        // Return queues: a grey row above the box; nothing goes while the agent only writes (no step runs).
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("next please", in: window)
        window.layoutIfNeeded()
        XCTAssertFalse(try paneFind("aere.agentPane.send", in: window).isHidden, "Send shows beside Stop with a draft")
        XCTAssertFalse(try paneFind("aere.agentPane.stop", in: window).isHidden)
        driver.pressReturn(in: window)
        let queued = await waitUntil(timeout: 3) { panes.queuedMessages == 1 }
        XCTAssertTrue(queued)
        XCTAssertEqual(pane.composer.string, "")
        window.layoutIfNeeded()
        XCTAssertTrue(try paneFind("aere.agentPane.send", in: window).isHidden, "an empty box: only Stop")
        XCTAssertFalse(pane.queueView.isHidden)
        XCTAssertEqual(pane.queueView.rows.map(\.text), ["next please"])
        XCTAssertEqual(pane.queueView.rows.map(\.tag), ["Queued"])
        XCTAssertNoThrow(try paneFind("aere.agentPane.queue.0.edit", in: window))
        XCTAssertEqual(client.prompts.count, 1)
        XCTAssertEqual(client.steers, [], "Claude Code takes it at its next step")

        // ↑ on the first line takes it back into the box.
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertEqual(pane.composer.string, "next please")
        XCTAssertTrue(chat.personQueue.isEmpty)
        window.layoutIfNeeded()
        XCTAssertTrue(pane.queueView.isHidden)

        // Queued again, then ⌃Return: the turn stops and the queue goes at once.
        driver.pressReturn(in: window)
        let again = await waitUntil(timeout: 3) { panes.queuedMessages == 2 }
        XCTAssertTrue(again)
        driver.pressKey("\r", keyCode: 36, modifiers: .control, in: window)
        let sent = await waitUntil(timeout: 5) { client.prompts.count == 2 }
        XCTAssertTrue(sent, "⌃Return sent the queued message")
        let done = await paneWaitTurn(controller)
        XCTAssertTrue(done)
        let text = paneTranscriptText(controller)
        XCTAssertTrue(text.contains("U: next please"), text)
        XCTAssertTrue(text.contains("A: You said: next please."), text)
        XCTAssertEqual(client.cancels, 1)
        XCTAssertTrue(chat.personQueue.isEmpty)

        // Esc with a message queued: the turn stops and it goes right away (Claude Code).
        try await paneSend("[slow] again", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { chat.isRunning && client.prompts.count == 3 }
        driver.typeKeys("after esc", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 3) { panes.queuedMessages == 3 }
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let afterEsc = await waitUntil(timeout: 5) { client.prompts.count == 4 }
        XCTAssertTrue(afterEsc, "Esc stops and the queue goes")
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(paneTranscriptText(controller).contains("A: You said: after esc."))
    }

    func testCodexSteersWithReturnAndQueuesWithTab() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentKind.claude, .codex].map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: kind == .codex ? "Codex" : "Claude Code", isAvailable: true,
                                 unavailableReason: nil, models: [])
        }
        rig.launcher.steeringByKind[.codex] = .codexTurnSteer
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await panePickAgent(.codex, window: window)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.choice.kind, .codex)
        let client = try XCTUnwrap(rig.launcher.clients.last)
        let pane = try paneView(controller)

        try await paneSend("[slow] go", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { chat.isRunning && client.prompts.count == 1 }
        XCTAssertEqual(pane.composerCard.hint.stringValue, "return steers · tab queues · esc stops")
        XCTAssertEqual(pane.composer.placeholder, "Steer Codex…")

        // Return steers into the running turn; once Codex reads it, it shows where it was taken.
        driver.typeKeys("use the b file", in: window)
        driver.pressReturn(in: window)
        let steered = await waitUntil(timeout: 3) { client.steers == ["use the b file"] }
        XCTAssertTrue(steered)
        let read = await waitUntil(timeout: 3) { chat.personQueue.isEmpty && self.paneTranscriptText(controller).contains("U: use the b file") }
        XCTAssertTrue(read)
        XCTAssertEqual(client.prompts.count, 1, "a steer is not a new turn")

        // Tab queues for after the turn; ⌥↑ takes the last one back.
        driver.typeKeys("then this", in: window)
        driver.pressKey("\t", keyCode: 48, in: window)
        let queued = await waitUntil(timeout: 3) { chat.personQueue.count == 1 }
        XCTAssertTrue(queued)
        XCTAssertEqual(pane.queueView.rows.map(\.tag), ["Queued"])
        XCTAssertEqual(pane.composer.string, "", "Tab sent it to the queue, not a tab character into the box")
        driver.pressKey("\u{F700}", keyCode: 126, modifiers: .option, in: window)
        XCTAssertEqual(pane.composer.string, "then this")
        driver.pressKey("\t", keyCode: 48, in: window)
        _ = await waitUntil(timeout: 3) { chat.personQueue.count == 1 }

        // Esc stops the turn and puts what was queued back into the box, unsent.
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        let stopped = await paneWaitTurn(controller)
        XCTAssertTrue(stopped)
        let restored = await waitUntil(timeout: 3) { pane.composer.string == "then this" }
        XCTAssertTrue(restored, "back in the box: \(pane.composer.string)")
        XCTAssertEqual(client.prompts.count, 1)
        XCTAssertTrue(chat.personQueue.isEmpty)

        // Return now sends it as a new message.
        driver.pressReturn(in: window)
        let sent = await waitUntil(timeout: 3) { client.prompts.count == 2 }
        XCTAssertTrue(sent)
        _ = await paneWaitTurn(controller)
    }
}
