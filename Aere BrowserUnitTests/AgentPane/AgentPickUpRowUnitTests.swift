@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (2026-12-27) The line where another agent picks a chat up (`AgentPickUpRow`), and whose sessions the chat then has.
@MainActor
final class AgentPickUpRowUnitTests: AereUnitTestCase {
    private func note(_ agent: String, asked: String = "Fix it", ending: String = AgentPickUp.personFollows) -> String {
        "\(AgentPickUp.start)Export\" (\(agent)).\n\n\(AgentPickUp.asked)\(asked)\n\n\(EarlierChatTool.pointer)\n\n\(ending)"
    }

    private func entry(_ id: Int, _ text: String, from: String? = nil) -> AgentPaneEntry {
        AgentPaneEntry(id: id, kind: .user(text: text, context: nil), from: from)
    }

    func testOnlyAeresWholeNoteIsALine() {
        XCTAssertTrue(AgentPickUpRow.isPickUp(entry(1, note("Codex"), from: "your chat with Codex")))
        XCTAssertTrue(AgentPickUpRow.isPickUp(entry(1, note("Codex", ending: AgentPickUp.carryOn), from: "Export (hand-off)")))
        XCTAssertFalse(AgentPickUpRow.isPickUp(entry(1, note("Codex"))), "the person's own words")
        XCTAssertFalse(AgentPickUpRow.isPickUp(entry(1, note("Codex") + "\n\nAnd make it blue", from: "your chat with Codex")), "a message is in it")
        XCTAssertFalse(AgentPickUpRow.isPickUp(entry(1, "Hello", from: "your chat with Codex")))
    }

    func testEachLineHasTheAgentThatTookOverThere() {
        let entries = [entry(1, "Fix it"), entry(2, note("Claude Code"), from: "your chat with Claude Code"), entry(3, "And blue"),
                       entry(4, note("Codex"), from: "your chat with Codex")]
        XCTAssertEqual(AgentPickUpRow.agents(in: entries, now: "OpenCode"),
                       [1: .init(before: "Claude Code", now: "Codex"), 3: .init(before: "Codex", now: "OpenCode")])
        XCTAssertEqual(AgentPickUpRow.agents(in: [entry(1, "Fix it")], now: "Codex"), [:])
    }

    func testTheLineOpensToWhatTheAgentWasTold() {
        let row = AgentPickUpRow(entry: entry(1, note("Claude Code", asked: "Fix the export button\n\nin the toolbar"), from: "your chat with Claude Code"))
        row.agents = .init(before: "Claude Code", now: "Codex")
        XCTAssertEqual(row.line, "Codex picks up")
        XCTAssertEqual(row.height(forWidth: 400), AgentPickUpRow.lineHeight)
        XCTAssertEqual(row.toggle.accessibilityLabel(), "Codex picks up from Claude Code")
        row.toggle.performClick(nil)
        XCTAssertTrue(row.isOpen)
        XCTAssertEqual(row.told.map(\.text), ["Fix the export button in the toolbar"])
        XCTAssertGreaterThan(row.height(forWidth: 400), AgentPickUpRow.lineHeight)
        row.toggle.performClick(nil)
        XCTAssertEqual(row.height(forWidth: 400), AgentPickUpRow.lineHeight)
    }

    /// The transcript goes on: what was said stays, the line comes in, and going back takes it away.
    func testTheTranscriptGoesOnAsTheNextAgentsChat() {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 400, height: 500))
        final class Chat {}
        let old = Chat(), new = Chat(), said = [entry(1, "Fix it"), entry(2, "Now")]
        transcript.agentName = "Claude Code"
        transcript.reload(said, chat: ObjectIdentifier(old))
        transcript.goesOn(as: ObjectIdentifier(new))
        transcript.agentName = "Codex"
        transcript.reload(said + [entry(3, note("Claude Code"), from: "your chat with Claude Code")], chat: ObjectIdentifier(new))
        XCTAssertEqual(transcript.rows.count, 3)
        XCTAssertEqual(transcript.pickUpRows.map(\.line), ["Codex picks up"])
        XCTAssertEqual(transcript.shownChat, ObjectIdentifier(new))
        transcript.goesOn(as: ObjectIdentifier(old))
        transcript.agentName = "Claude Code"
        transcript.reload(said, chat: ObjectIdentifier(old))
        XCTAssertEqual(transcript.rows.count, 2)
        XCTAssertTrue(transcript.pickUpRows.isEmpty)
    }

    /// The chat's row knows every agent's session, also one written before there could be two agents.
    func testASavedChatKeepsTheSessionsOfEveryAgent() throws {
        var chat = AgentPaneLastChat(kind: .codex, sessionID: "now", cwd: nil, title: nil)
        chat.sessionsBefore = [.init(kind: .claude, id: "a"), .init(kind: .codex, id: "b")]
        XCTAssertEqual(chat.earlierSessions, ["b"])
        let read = try JSONDecoder().decode(AgentPaneLastChat.self, from: JSONEncoder().encode(chat))
        XCTAssertEqual(Set(read.sessionsBefore.map(\.id)), ["a", "b"])
        XCTAssertEqual(read.sessionsBefore.first { $0.id == "a" }?.kind, .claude)
        chat.otherSessions = nil
        XCTAssertEqual(chat.sessionsBefore, [.init(kind: .codex, id: "b")])
        chat.sessionsBefore = []
        XCTAssertNil(chat.earlierSessions)
    }
}
