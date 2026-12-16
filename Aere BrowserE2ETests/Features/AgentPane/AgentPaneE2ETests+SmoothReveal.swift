@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (2026-12-14, smooth reveal) Line-sized chunks (Antigravity sends ~70 characters every ~150 ms) are typed out word
/// by word over the time until the next chunk; (2026-12-16) token-sized chunks (Claude Code) are paced too, so text flows
/// a few characters a frame instead of in bursts. Only text that
/// arrived is shown, every character of it, in the agent's order (a tool call between two lines stays between them),
/// and all of it is on screen when the turn ends.
extension AgentPaneE2ETests {
    func testSmoothRevealTypesOutLineSizedChunksInOrder() async throws {
        AgentPaneChat.smoothReveal = true
        defer { AgentPaneChat.smoothReveal = false }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let client = try await paneOpenChat(rig, in: controller, window: window)
        client.lineDelay = 0.15
        let chat = try XCTUnwrap(controller.agentPaneController.chat)

        try await paneSend("[lines]", controller: controller, window: window)
        // While the first line types out, part of it is shown and the rest waits (never more than arrived).
        let paced = await waitUntil(timeout: 5, pollIntervalMilliseconds: 5) {
            chat.pendingRevealCharacters > 0 && self.shownAnswer(chat).count > 0
        }
        XCTAssertTrue(paced, "a line-sized chunk is typed out, not shown at once")
        let partial = shownAnswer(chat)
        XCTAssertTrue(FakePaneChatClient.sampleLines.joined().hasPrefix(partial), "only text that arrived, in order: \(partial)")

        let finished = await paneWaitTurn(controller)
        XCTAssertTrue(finished)
        XCTAssertEqual(chat.pendingRevealCharacters, 0, "everything is on screen when the turn ends")
        XCTAssertGreaterThan(chat.revealStepCount, FakePaneChatClient.sampleLines.count, "several steps per line")
        let lines = FakePaneChatClient.sampleLines
        let text = paneTranscriptText(controller)
        let expected = "A: " + lines[0..<3].joined() + "\nT: Read the page\nA: " + lines[3...].joined()
        XCTAssertTrue(text.contains(expected), "every character, with the tool call between the lines it came between:\n\(text)")
    }

    func testSmoothRevealPacesTokenSizedChunksToo() async throws {
        AgentPaneChat.smoothReveal = true
        defer { AgentPaneChat.smoothReveal = false }
        let rig = paneRig()
        rig.launcher.chunkDelay = 0.01
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)

        try await paneSend("hello reveal", controller: controller, window: window)
        let finished = await paneWaitTurn(controller)
        XCTAssertTrue(finished)
        XCTAssertGreaterThan(chat.revealStepCount, 0, "small chunks flow out too")
        XCTAssertEqual(chat.pendingRevealCharacters, 0, "everything is on screen when the turn ends")
        XCTAssertTrue(paneTranscriptText(controller).contains("A: You said: hello reveal."))
    }

    func testSmoothRevealShowsWaitingTextWhenStopped() async throws {
        AgentPaneChat.smoothReveal = true
        defer { AgentPaneChat.smoothReveal = false }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        let client = try await paneOpenChat(rig, in: controller, window: window)
        client.lineDelay = 2
        let chat = try XCTUnwrap(controller.agentPaneController.chat)

        try await paneSend("[lines]", controller: controller, window: window)
        let arrived = await waitUntil(timeout: 5, pollIntervalMilliseconds: 2) {
            chat.chunkCount >= 1 && chat.pendingRevealCharacters > 0
        }
        XCTAssertTrue(arrived, "the first line is still typing out when the chat closes")
        // Closing the chat mid-line shows the rest of what arrived (nothing is lost).
        chat.close()
        XCTAssertEqual(chat.pendingRevealCharacters, 0)
        XCTAssertEqual(shownAnswer(chat), FakePaneChatClient.sampleLines[0])
    }

    /// (2026-12-16, smooth streaming) While an answer streams, no Markdown syntax is ever drawn (no `**` before the
    /// bold appears, no `#`, no table row as a paragraph of pipes); once it ends, the row keeps the answer as sent.
    func testStreamingAnswerNeverDrawsRawMarkdown() async throws {
        AgentPaneChat.smoothReveal = true
        AgentPaneChat.settlesStreamingText = true
        defer {
            AgentPaneChat.smoothReveal = false
            AgentPaneChat.settlesStreamingText = false
        }
        let rig = paneRig()
        rig.launcher.chunkDelay = 0.03
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)

        try await paneSend("[markdown]", controller: controller, window: window)
        _ = await waitUntil(timeout: 5, pollIntervalMilliseconds: 5) { chat.chunkCount > 0 }
        // Every poll (about a frame apart) while the turn runs: no raw Markdown on screen.
        var streamingFrames = 0
        var rawSeen: [String] = []
        let ended = await waitUntil(timeout: 20, pollIntervalMilliseconds: 16) {
            window.layoutIfNeeded()
            if let row = self.lastAnswerRow(pane) {
                if chat.entries.last?.isStreaming == true { streamingFrames += 1 }
                for case let text as AgentPaneTextBlockView in row.markdown.blockViews {
                    for raw in ["**", "](", "# ", "| ", "``"] where text.string.contains(raw) {
                        rawSeen.append("\(raw) in \(text.string)")
                    }
                }
            }
            return chat.phase != .running
        }
        XCTAssertTrue(ended, "the turn ended")
        XCTAssertEqual(rawSeen, [], "raw Markdown drawn while streaming")
        XCTAssertGreaterThan(streamingFrames, 5, "the answer was seen while it streamed")
        _ = await paneWaitTurn(controller)
        _ = await waitUntil(timeout: 3) { self.lastAnswerRow(pane)?.text == FakePaneChatClient.sampleMarkdown }
        let row = try XCTUnwrap(lastAnswerRow(pane))
        XCTAssertEqual(row.text, FakePaneChatClient.sampleMarkdown, "the finished row is the answer as sent")
        XCTAssertFalse(chat.entries.contains { $0.isStreaming }, "nothing is left streaming")
        XCTAssertTrue(row.markdown.blockViews.contains { $0 is AgentPaneTableBlockView })
    }

    private func lastAnswerRow(_ pane: AgentPaneView) -> AgentPaneAgentRow? {
        pane.transcript.rows.last { $0 is AgentPaneAgentRow } as? AgentPaneAgentRow
    }

    /// The answer text on screen so far (every answer row, joined).
    private func shownAnswer(_ chat: AgentPaneChat) -> String {
        chat.entries.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }.joined()
    }
}
