//
//  Beta60UXUnitTests.swift
//  Aere BrowserUnitTests
//
//  Unit tests for Beta 60 UX/parity items:
//  - a5 Phase 1: RemoteChatView.queueRows + AgentPaneQueueView canEdit gating
//  - a6 Option A: AgentMessageReply metadata, persistence, RemoteOut/RemoteIn round-trip, composer reply bar
//  - a8 Option A: PermissionHistory Whisper Fold Line grouping & leaving active pending cards untouched
//

@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

@MainActor
final class Beta60UXUnitTests: AereUnitTestCase {
    // MARK: - a5 Phase 1: Remote Mac queued messages

    func testRemoteQueueRowsMapsHeldHandedOverAndSending() {
        var state = RemoteChatState(title: "Test", agent: "claude", agentName: "Claude Code", status: "working", turnSeconds: 12,
                                    waiting: ["First held", "Already handed over", "Truncated or local files"])
        let fileID = UUID()
        state.held = [
            RemoteHeld(id: 11, hasMore: nil, files: [fileID]),
            nil,
            RemoteHeld(id: 13, hasMore: true, files: nil),
        ]
        let built = RemoteChatView.queueRows(for: state, sending: [(UUID(), "Just pressed send")])
        XCTAssertEqual(built.rows.count, 4)

        XCTAssertEqual(built.rows[0].id, 11)
        XCTAssertEqual(built.rows[0].tag, "Queued")
        XCTAssertEqual(built.rows[0].files, 1)
        XCTAssertTrue(built.rows[0].held)
        XCTAssertTrue(built.rows[0].canEdit)
        XCTAssertEqual(built.held[11]?.text, "First held")

        XCTAssertEqual(built.rows[1].tag, "Sent · Claude Code reads it next")
        XCTAssertFalse(built.rows[1].held)
        XCTAssertNil(built.held[built.rows[1].id])

        XCTAssertEqual(built.rows[2].id, 13)
        XCTAssertTrue(built.rows[2].held)
        XCTAssertFalse(built.rows[2].canEdit, "hasMore hides Edit so truncated/local-only context isn't lost")

        XCTAssertEqual(built.rows[3].tag, "Sending…")
        XCTAssertFalse(built.rows[3].held)
    }

    func testRemoteQueueRowsHandlesOlderHostWithoutHeldArray() {
        let state = RemoteChatState(title: "Old", agent: "codex", agentName: "Codex", status: "working", turnSeconds: 5,
                                    waiting: ["Waiting message"])
        let built = RemoteChatView.queueRows(for: state, sending: [])
        XCTAssertEqual(built.rows.count, 1)
        XCTAssertEqual(built.rows[0].tag, "Queued")
        XCTAssertFalse(built.rows[0].held)
        XCTAssertTrue(built.held.isEmpty)
    }

    // MARK: - a6 Option A: Reply to Specific Message

    func testReplyMetadataRoundTripsWireAndStore() throws {
        let reply = AgentMessageReply(messageID: 42, speaker: "Claude Code", excerpt: "First line\n\nSecond line with   spaces")
        XCTAssertEqual(reply.excerpt, "First line Second line with spaces")

        var localEntry = AgentPaneEntry(id: 43, kind: .user(text: "Sounds good", context: nil))
        localEntry.replyTo = reply

        let wire = RemoteOut.entry(localEntry)
        XCTAssertEqual(wire.replyTo, reply)
        let decodedWire = try JSONDecoder().decode(RemoteEntry.self, from: JSONEncoder().encode(wire))
        XCTAssertEqual(decodedWire.replyTo, reply)
        let roundTripped = RemoteIn.entry(decodedWire)
        XCTAssertEqual(roundTripped.replyTo, reply)

        let stored = ProjectChatStore.stored([localEntry])
        XCTAssertEqual(stored.first?.replyTo, reply)
        let restored = ProjectChatStore.kinds(stored)
        XCTAssertEqual(restored.first?.replyTo, reply)
    }

    func testReplyFormattedMessageIsIdempotentAndStripsForDisplay() {
        let reply = AgentMessageReply(messageID: 5, speaker: "Codex", excerpt: "Let's keep the helper small")
        let formatted = reply.formattedMessage("Agreed, let's ship it.")
        XCTAssertEqual(formatted, "Replying to Codex:\n> Let's keep the helper small\n\nAgreed, let's ship it.")
        XCTAssertEqual(reply.formattedMessage(formatted), formatted, "must never double-prefix")
        XCTAssertEqual(reply.displayText(from: formatted), "Agreed, let's ship it.")
        XCTAssertEqual(reply.displayText(from: "Unrelated text"), "Unrelated text")
    }

    func testComposerReplyBarChangesHeightAndClears() {
        let composer = AgentPaneComposerView(frame: NSRect(x: 0, y: 0, width: 480, height: 120))
        let baseHeight = composer.height(forWidth: 480)
        XCTAssertTrue(composer.replyBar.isHidden)
        XCTAssertFalse(composer.hasContent)

        composer.replyTo = AgentMessageReply(messageID: 9, speaker: "You", excerpt: "Check the footer spacing")
        XCTAssertFalse(composer.replyBar.isHidden)
        XCTAssertTrue(composer.hasContent)
        XCTAssertGreaterThan(composer.height(forWidth: 480), baseHeight)

        var cleared = false
        composer.onClearReply = { cleared = true }
        composer.replyBar.clearButton.performClick(nil)
        XCTAssertTrue(cleared)
    }

    // MARK: - a8 Option A: Whisper Fold Line for resolved permission history

    func testTranscriptFoldsConsecutiveResolvedPermissionsAndKeepsPendingCard() {
        let thread = UUID()
        func permEntry(_ id: Int, tool: String, answer: String?) -> AgentPaneEntry {
            let card = AgentPaneCard(kind: .permission(thread: thread, threadTitle: "t1", requestID: "req-\(id)",
                                                       tool: tool, toolKind: "execute", offersAlways: false, answer: answer))
            return AgentPaneEntry(id: id, kind: .card(card))
        }
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 640, height: 800))
        transcript.reload([
            permEntry(1, tool: "git status", answer: "Allowed once"),
            permEntry(2, tool: "swift test", answer: "Always allowed in this project"),
            AgentPaneEntry(id: 3, kind: .notice(text: "Allowed once: ls", isProblem: false)),
            AgentPaneEntry(id: 4, kind: .agent(text: "All checks passed.")),
            permEntry(5, tool: "rm -rf build", answer: "Denied"),
            permEntry(6, tool: "git push", answer: nil),
        ])

        let permRows = transcript.permissionHistoryRows
        XCTAssertEqual(permRows.count, 4, "3 allowed + 1 denied resolved rows; pending row 6 stays an AgentPaneCardRow")
        XCTAssertFalse(permRows[0].isFoldedIntoGroup)
        XCTAssertEqual(permRows[0].group.count, 3)
        XCTAssertTrue(permRows[1].isFoldedIntoGroup)
        XCTAssertTrue(permRows[2].isFoldedIntoGroup)
        XCTAssertEqual(PermissionHistory.summaryLine(for: permRows[0].group), "Allowed 3 actions")

        XCTAssertFalse(permRows[3].isFoldedIntoGroup)
        XCTAssertEqual(permRows[3].group.count, 1)
        XCTAssertTrue(PermissionHistory.hasDenial(in: permRows[3].group))
        XCTAssertEqual(PermissionHistory.summaryLine(for: permRows[3].group), "Denied bash · rm -rf build")

        XCTAssertEqual(transcript.cardRows.count, 1, "active pending permission card must remain untouched")
    }

    func testPermissionHistoryRowHeightIsWhisperCompactWhenCollapsed() {
        let entry = AgentPaneEntry(id: 1, kind: .notice(text: "Allowed once: git status", isProblem: false))
        let row = AgentPanePermissionHistoryRow(entry: entry)
        XCTAssertFalse(row.isExpanded)
        let collapsed = row.height(forWidth: 600)
        XCTAssertEqual(collapsed, AgentPanePermissionHistoryRow.lineHeight)
        row.setExpanded(true)
        XCTAssertTrue(row.isExpanded)
        XCTAssertGreaterThan(row.height(forWidth: 600), collapsed)
    }
}
