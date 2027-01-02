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

        let targetEntry = AgentPaneEntry(id: 42, kind: .agent(text: "First line\n\nSecond line with   spaces"))
        let stored = ProjectChatStore.stored([targetEntry, localEntry])
        let expectedStoredReply = AgentMessageReply(messageID: 0, speaker: reply.speaker, excerpt: reply.excerpt)
        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored[1].replyTo, expectedStoredReply)
        let restored = ProjectChatStore.kinds(stored)
        XCTAssertEqual(restored[1].replyTo, expectedStoredReply)
        XCTAssertEqual(ProjectChatStore.stored([localEntry]).first?.replyTo?.messageID, AgentMessageReply.discardedMessageID)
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

    // MARK: - PR 535 Review Regression Tests

    func testRemoteQueueEditDelayedAckRestoresToOriginDraftWithoutStealingFocus() {
        let macA = UUID(), macB = UUID(), chatA = UUID(), chatB = UUID(), project = UUID()
        var drafts: [String: String] = [:]

        // User navigated to chat B on the same Mac before chat A's take-back ack arrived.
        let awayResult = RemoteChatView.applyTakenBackQueueText(
            "From chat A",
            originMachine: macA,
            originChat: chatA,
            sameLink: true,
            currentPlace: RemoteChatView.Place(machine: macA, project: project, chat: chatB, isCoordinator: false),
            currentText: "Typing in B",
            drafts: &drafts
        )
        XCTAssertNil(awayResult.updatedCurrentText, "must not overwrite visible chat B's composer")
        XCTAssertFalse(awayResult.shouldFocus, "must not steal focus while viewing chat B")
        XCTAssertEqual(drafts[RemoteChatView.draftKey(machine: macA, id: chatA)], "From chat A")

        // User switched to a different Mac entirely (same UUID would still be isolated by machine key).
        let otherMacResult = RemoteChatView.applyTakenBackQueueText(
            "Earlier from A",
            originMachine: macA,
            originChat: chatA,
            sameLink: false,
            currentPlace: RemoteChatView.Place(machine: macB, project: project, chat: chatA, isCoordinator: false),
            currentText: "Mac B draft",
            drafts: &drafts
        )
        XCTAssertNil(otherMacResult.updatedCurrentText)
        XCTAssertFalse(otherMacResult.shouldFocus)
        XCTAssertEqual(drafts[RemoteChatView.draftKey(machine: macA, id: chatA)], "Earlier from A\nFrom chat A")

        // Still viewing the exact same machine, chat, and link: prepend directly and focus.
        let sameResult = RemoteChatView.applyTakenBackQueueText(
            "Queued line",
            originMachine: macA,
            originChat: chatA,
            sameLink: true,
            currentPlace: RemoteChatView.Place(machine: macA, project: project, chat: chatA, isCoordinator: false),
            currentText: "Newer draft",
            drafts: &drafts
        )
        XCTAssertEqual(sameResult.updatedCurrentText, "Queued line\nNewer draft")
        XCTAssertTrue(sameResult.shouldFocus)
    }

    func testRemoteMachinePredecessorsFollowsReplacementChainsAndIsolatesOtherHosts() {
        RemoteMachines.shared.resetForTests()
        defer { RemoteMachines.shared.resetForTests() }

        var first = RemoteMachine(name: "Mini", address: "mini.local")
        first.host = "host-1"
        RemoteMachines.shared.add(first, link: nil)

        var second = RemoteMachine(name: "Mini", address: "mini.local")
        second.host = "host-1"
        RemoteMachines.shared.add(second, link: nil)

        var third = RemoteMachine(name: "Mini", address: "mini.local")
        third.host = "host-1"
        RemoteMachines.shared.add(third, link: nil)

        var other = RemoteMachine(name: "Air", address: "air.local")
        other.host = "host-2"
        RemoteMachines.shared.add(other, link: nil)

        XCTAssertEqual(RemoteMachines.shared.predecessors(of: third.id), [second.id, first.id])
        XCTAssertEqual(RemoteMachines.shared.predecessors(of: other.id), [])
    }

    func testRemoteQueueRowsDisablesEditWhenPreviewIsClipped() {
        let clipped = String(repeating: "a", count: RemoteWire.maxToolCharacters) + RemoteWire.clippedSuffix
        var state = RemoteChatState(title: "Test", agent: "claude", agentName: "Claude Code", status: "working", turnSeconds: 5,
                                    waiting: [clipped])
        // Even if an older host left `hasMore == nil`, the clipped suffix must disable Edit.
        state.held = [RemoteHeld(id: 21, hasMore: nil, files: nil)]
        let built = RemoteChatView.queueRows(for: state, sending: [])
        XCTAssertEqual(built.rows.count, 1)
        XCTAssertTrue(built.rows[0].held)
        XCTAssertFalse(built.rows[0].canEdit)
    }

    func testStoredAndRestoredRepliesRemapAfterTrimAndDisableDiscardedTargets() {
        let eOld = AgentPaneEntry(id: 99, kind: .user(text: "Oldest message", context: nil))
        let e0 = AgentPaneEntry(id: 100, kind: .user(text: "Very old message", context: nil))
        let e1 = AgentPaneEntry(id: 101, kind: .agent(text: "Surviving target"))
        var e2 = AgentPaneEntry(id: 102, kind: .user(text: "Replies to surviving", context: nil))
        e2.replyTo = AgentMessageReply(messageID: 101, speaker: "Claude Code", excerpt: "Surviving target")
        var e3 = AgentPaneEntry(id: 103, kind: .user(text: "Replies to trimmed away", context: nil))
        e3.replyTo = AgentMessageReply(messageID: 100, speaker: "You", excerpt: "Very old message")

        // Limit 4 with 5 entries puts the trimmed notice at index 0, drops eOld/e0, and shifts e1 -> 1, e2 -> 2, e3 -> 3.
        let stored = ProjectChatStore.stored([eOld, e0, e1, e2, e3], limit: 4)
        XCTAssertEqual(stored.count, 4)
        XCTAssertEqual(stored[0].type, "notice")
        XCTAssertEqual(stored[2].replyTo?.messageID, 1, "surviving target must remap to new stored index")
        XCTAssertEqual(stored[3].replyTo?.messageID, AgentMessageReply.discardedMessageID, "discarded target must become non-navigable")

        let restored = ProjectChatStore.kinds(stored)
        XCTAssertEqual(restored[2].replyTo?.isNavigable, true)
        XCTAssertEqual(restored[3].replyTo?.isNavigable, false)

        let deadChip = AgentPaneQuoteChipView(reply: restored[3].replyTo!, identifier: "aere.test.deadQuote")
        XCTAssertEqual(deadChip.accessibilityRole(), .group)
        XCTAssertFalse(deadChip.accessibilityPerformPress())
    }

    func testQueuedBatchNeverCollapsesDistinctQuotedReplies() {
        let r1 = AgentMessageReply(messageID: 1, speaker: "Claude Code", excerpt: "First")
        let r2 = AgentMessageReply(messageID: 2, speaker: "Claude Code", excerpt: "Second")
        var q = AgentPaneMessageQueue()
        q.add("plain 1", files: [], delivery: .afterTurn)
        q.add("plain 2", files: [], delivery: .afterTurn)
        q.add("reply 1", files: [], delivery: .afterTurn, replyTo: r1)
        q.add("reply 2", files: [], delivery: .afterTurn, replyTo: r2)

        let b1 = AgentPaneMessageQueue.nextBatch(from: q.items, sendsTogether: true, isResting: false)
        XCTAssertEqual(b1.map(\.text), ["plain 1", "plain 2"], "contiguous unquoted items batch cleanly")

        let rest1 = Array(q.items.dropFirst(b1.count))
        let b2 = AgentPaneMessageQueue.nextBatch(from: rest1, sendsTogether: true, isResting: false)
        XCTAssertEqual(b2.map(\.text), ["reply 1"], "quoted reply delivers standalone")
        XCTAssertEqual(b2.first?.replyTo, r1)

        let rest2 = Array(rest1.dropFirst(b2.count))
        let b3 = AgentPaneMessageQueue.nextBatch(from: rest2, sendsTogether: true, isResting: false)
        XCTAssertEqual(b3.map(\.text), ["reply 2"], "second quoted reply delivers separately with its own quote")
        XCTAssertEqual(b3.first?.replyTo, r2)
    }

    func testConsecutiveDenialsStayIndividuallyVisibleAndAuditTextIsUnclipped() {
        let thread = UUID()
        let longDenied = "python3 scripts/deploy.py --env staging --flag " + String(repeating: "--extra-option ", count: 14) + "--confirm"
        func permEntry(_ id: Int, tool: String, answer: String) -> AgentPaneEntry {
            let card = AgentPaneCard(kind: .permission(thread: thread, threadTitle: "t2", requestID: "req-\(id)",
                                                       tool: tool, toolKind: "execute", offersAlways: false, answer: answer))
            return AgentPaneEntry(id: id, kind: .card(card))
        }
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 640, height: 800))
        transcript.reload([
            permEntry(1, tool: "git status", answer: "Allowed once"),
            permEntry(2, tool: "git diff", answer: "Allowed once"),
            permEntry(3, tool: longDenied, answer: "Denied"),
            permEntry(4, tool: "ls", answer: "Allowed once"),
        ])

        let visible = transcript.permissionHistoryRows.filter { !$0.isFoldedIntoGroup }
        XCTAssertEqual(visible.count, 3, "approvals fold together while the denial stays individually visible")
        XCTAssertEqual(PermissionHistory.summaryLine(for: visible[0].group), "Allowed 2 actions")
        XCTAssertTrue(PermissionHistory.hasDenial(in: visible[1].group))
        XCTAssertEqual(visible[1].group.count, 1)
        XCTAssertTrue(visible[1].group[0].detailLine.contains("--confirm"), "expanded audit view must keep full unclipped action")
        XCTAssertEqual(PermissionHistory.summaryLine(for: visible[2].group), "Allowed bash · ls")
    }

    func testDiskLoadRemapsRepliesAcrossMergedFragmentsAndDroppedRows() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("beta60-reply-load-\(UUID().uuidString)", isDirectory: true)
        ProjectChatStore.folderOverride = folder
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectChatStore.flushNow()
                ProjectChatStore.resetForTests()
                ProjectChatStore.folderOverride = nil
            }
            try? FileManager.default.removeItem(at: folder)
        }

        var record = ProjectChatRecord(key: UUID(), projectID: UUID(), role: .thread, kind: .opencode, updatedAt: Date())
        record.entries = [
            .init(type: "user", text: "Question"),                                   // 0
            .init(type: "agent", text: "off"),                                       // 1 (fragment 1)
            .init(type: "activity", text: "Thought 1 s"),                            // 2 (dropped by mended)
            .init(type: "agent", text: "er"),                                        // 3 (fragment 2 -> merges into 1)
            .init(type: "activity", text: "Thought 1 s"),                            // 4 (dropped by mended)
            .init(type: "agent", text: " a"),                                        // 5 (fragment 3 -> merges into 1)
            .init(type: "activity", text: "Thought 1 s"),                            // 6 (dropped by mended)
            .init(type: "agent", text: " b"),                                        // 7 (fragment 4 -> merges into 1)
            .init(type: "activity", text: ""),                                       // 8 (dropped by kinds)
            .init(type: "user", text: "Follow up"),                                  // 9 (later surviving row)
            .init(type: "user", text: "Quote fragment 2",
                  replyTo: AgentMessageReply(messageID: 3, speaker: "OpenCode", excerpt: "er")),
            .init(type: "user", text: "Quote later row",
                  replyTo: AgentMessageReply(messageID: 9, speaker: "You", excerpt: "Follow up")),
            .init(type: "user", text: "Quote dropped thought",
                  replyTo: AgentMessageReply(messageID: 2, speaker: "OpenCode", excerpt: "Thought 1 s")),
            .init(type: "user", text: "Quote dropped empty activity",
                  replyTo: AgentMessageReply(messageID: 8, speaker: "OpenCode", excerpt: "Empty")),
        ]
        ProjectChatStore.save(record)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()

        let loaded = try XCTUnwrap(ProjectChatStore.record(record.key))
        XCTAssertEqual(loaded.entries.count, 8)
        XCTAssertEqual(loaded.entries[1].text, "offer a b")
        XCTAssertEqual(loaded.entries[4].replyTo?.messageID, 1, "fragment 2 quote resolves to merged answer")
        XCTAssertEqual(loaded.entries[5].replyTo?.messageID, 3, "later-row quote tracks shift from dropped thoughts")
        XCTAssertEqual(loaded.entries[6].replyTo?.messageID, AgentMessageReply.discardedMessageID)
        XCTAssertEqual(loaded.entries[6].replyTo?.speaker, "OpenCode")
        XCTAssertEqual(loaded.entries[6].replyTo?.excerpt, "Thought 1 s")

        let restored = ProjectChatStore.kinds(loaded.entries)
        XCTAssertEqual(restored.count, 7)
        if case .user(let text, _) = restored[2].kind {
            XCTAssertEqual(text, "Follow up")
        } else {
            XCTFail("expected Follow up at restored index 2")
        }
        XCTAssertEqual(restored[3].replyTo?.messageID, 1, "fragment 2 quote still resolves to merged answer after kinds()")
        XCTAssertEqual(restored[3].replyTo?.isNavigable, true)
        XCTAssertEqual(restored[4].replyTo?.messageID, 2, "later-row quote remaps past empty activity dropped by kinds()")
        XCTAssertEqual(restored[4].replyTo?.isNavigable, true)
        XCTAssertEqual(restored[5].replyTo?.messageID, AgentMessageReply.discardedMessageID)
        XCTAssertEqual(restored[5].replyTo?.isNavigable, false)
        XCTAssertEqual(restored[6].replyTo?.messageID, AgentMessageReply.discardedMessageID)
        XCTAssertEqual(restored[6].replyTo?.isNavigable, false)
        XCTAssertEqual(restored[6].replyTo?.speaker, "OpenCode")
        XCTAssertEqual(restored[6].replyTo?.excerpt, "Empty")
    }

    func testExpandedPermissionHistoryWrapsLongDecisionBadgeWithoutClipping() throws {
        let card = AgentPaneCard(kind: .permission(thread: UUID(), threadTitle: "t1", requestID: "req-wrap",
                                                   tool: "git status", toolKind: "execute", offersAlways: true,
                                                   answer: "Always allowed in this project"))
        let row = AgentPanePermissionHistoryRow(entry: AgentPaneEntry(id: 1, kind: .card(card)))
        row.setExpanded(true)
        let narrowWidth: CGFloat = 220
        let totalHeight = row.height(forWidth: narrowWidth)
        row.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: totalHeight)
        row.layoutSubtreeIfNeeded()

        let badge = try XCTUnwrap(row.detailBadges.first)
        let neededBadgeHeight = AgentPaneRowView.textHeight(badge, width: badge.frame.width)
        XCTAssertGreaterThan(neededBadgeHeight, row.style.room(16), "long decision wraps onto multiple lines at narrow width")
        XCTAssertGreaterThanOrEqual(badge.frame.height, neededBadgeHeight, "decision badge frame must fit full wrapped text")
        XCTAssertGreaterThanOrEqual(totalHeight, row.style.room(AgentPanePermissionHistoryRow.lineHeight) + 4 + neededBadgeHeight)
    }

    func testDelayedUploadFailureAfterChatSwitchRestoresOriginDraftWithoutTouchingActiveComposer() throws {
        let machine = UUID(), project = UUID(), chatA = UUID(), chatB = UUID()
        let placeA = RemoteChatView.Place(machine: machine, project: project, chat: chatA, isCoordinator: false)
        let placeB = RemoteChatView.Place(machine: machine, project: project, chat: chatB, isCoordinator: false)

        let tempFileA = FileManager.default.temporaryDirectory.appendingPathComponent("upload-fail-a-\(UUID().uuidString).txt")
        let tempFileB = FileManager.default.temporaryDirectory.appendingPathComponent("upload-fail-b-\(UUID().uuidString).txt")
        try Data("file A".utf8).write(to: tempFileA)
        try Data("file B".utf8).write(to: tempFileB)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempFileA)
            try? FileManager.default.removeItem(at: tempFileB)
        }

        let fileA = AgentPaneAttachment(id: UUID(), name: "spec.txt", mimeType: "text/plain", byteCount: 6, fileURL: tempFileA)
        let fileB = AgentPaneAttachment(id: UUID(), name: "notes.txt", mimeType: "text/plain", byteCount: 6, fileURL: tempFileB)
        let replyA = AgentMessageReply(messageID: 10, speaker: "Claude Code", excerpt: "Earlier question in chat A")
        let replyB = AgentMessageReply(messageID: 20, speaker: "Codex", excerpt: "Active question in chat B")

        let view = RemoteChatView(isThread: false)
        view.show(placeA, link: nil)

        // User switches to chat B before chat A's delayed upload failure arrives.
        view.show(placeB, link: nil)
        view.composerCard.textView.string = "Typing in B"
        view.composerCard.replyTo = replyB
        view.restoreFailedSend(raw: "", reply: nil, files: [fileB], origin: placeB)

        // Delayed upload failure for chat A arrives while chat B is open.
        view.restoreFailedSend(raw: "From chat A", reply: replyA, files: [fileA], origin: placeA)

        // Chat B's active composer must remain completely untouched.
        XCTAssertEqual(view.composerCard.textView.string, "Typing in B")
        XCTAssertEqual(view.composerCard.replyTo, replyB)
        XCTAssertEqual(view.pendingFiles, [fileB])

        // Switching back to chat A restores its text, reply target, and attachments.
        view.show(placeA, link: nil)
        XCTAssertEqual(view.composerCard.textView.string, "From chat A")
        XCTAssertEqual(view.composerCard.replyTo, replyA)
        XCTAssertEqual(view.pendingFiles, [fileA])
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempFileA.path))

        // Switching back to chat B preserves chat B's own draft and attachment too.
        view.show(placeB, link: nil)
        XCTAssertEqual(view.composerCard.textView.string, "Typing in B")
        XCTAssertEqual(view.composerCard.replyTo, replyB)
        XCTAssertEqual(view.pendingFiles, [fileB])
    }

    func testUploadFailureAfterLinkReplacementRestoresIntoSameOpenConversationAndHandlesChatSwitch() async throws {
        let project = UUID(), chatA = UUID(), chatB = UUID()
        let machine = RemoteMachine(name: "Mac mini", address: "mini.local")
        let link1 = RemoteMachineLink(machine: machine)
        let link2 = RemoteMachineLink(machine: machine)
        let placeA = RemoteChatView.Place(machine: machine.id, project: project, chat: chatA, isCoordinator: false)
        let placeB = RemoteChatView.Place(machine: machine.id, project: project, chat: chatB, isCoordinator: false)

        let tempFileA = FileManager.default.temporaryDirectory.appendingPathComponent("upload-relink-a-\(UUID().uuidString).txt")
        let tempFileC = FileManager.default.temporaryDirectory.appendingPathComponent("upload-relink-c-\(UUID().uuidString).txt")
        try Data("file A".utf8).write(to: tempFileA)
        try Data("file C".utf8).write(to: tempFileC)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempFileA)
            try? FileManager.default.removeItem(at: tempFileC)
        }

        let fileA = AgentPaneAttachment(id: UUID(), name: "spec.txt", mimeType: "text/plain", byteCount: 6, fileURL: tempFileA)
        let fileC = AgentPaneAttachment(id: UUID(), name: "extra.txt", mimeType: "text/plain", byteCount: 6, fileURL: tempFileC)
        let replyA = AgentMessageReply(messageID: 10, speaker: "Claude Code", excerpt: "Keep this reply")

        let view = RemoteChatView(isThread: false)
        view.show(placeA, link: link1)

        var heldDone: ((String?) -> Void)?
        view.uploadOverride = { _, _, _, done in heldDone = done }

        // Start a real attachment upload on link1, then replace the link while the same chat stays open.
        view.uploadPendingFiles(raw: "From old link", reply: replyA, filesToSend: [fileA], origin: placeA, link: link1, sendID: UUID()) { _ in
            XCTFail("Expected upload to fail")
        }
        let capturedFirst = await waitUntil(timeout: 2) { heldDone != nil }
        XCTAssertTrue(capturedFirst)

        view.show(placeA, link: link2)
        view.composerCard.textView.string = "Typed after reconnect"
        heldDone?("Connection dropped")

        // Recovery must merge directly into the active composer (not hide behind the draft key exit would overwrite).
        XCTAssertEqual(view.composerCard.textView.string, "From old link\nTyped after reconnect")
        XCTAssertEqual(view.composerCard.replyTo, replyA)
        XCTAssertEqual(view.pendingFiles, [fileA])
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempFileA.path))

        // Leaving and returning must preserve the merged text, reply, and attachment intact.
        view.show(placeB, link: link2)
        XCTAssertEqual(view.composerCard.textView.string, "")
        XCTAssertNil(view.composerCard.replyTo)
        XCTAssertEqual(view.pendingFiles, [])

        view.show(placeA, link: link2)
        XCTAssertEqual(view.composerCard.textView.string, "From old link\nTyped after reconnect")
        XCTAssertEqual(view.composerCard.replyTo, replyA)
        XCTAssertEqual(view.pendingFiles, [fileA])

        // Second upload fails after switching to chat B: chat B must stay untouched while chat A gets its draft back.
        heldDone = nil
        view.uploadPendingFiles(raw: "Away send", reply: replyA, filesToSend: [fileC], origin: placeA, link: link2, sendID: UUID()) { _ in
            XCTFail("Expected second upload to fail")
        }
        let capturedSecond = await waitUntil(timeout: 2) { heldDone != nil }
        XCTAssertTrue(capturedSecond)

        view.show(placeB, link: link2)
        view.composerCard.textView.string = "Chat B words"
        heldDone?("Upload refused")

        XCTAssertEqual(view.composerCard.textView.string, "Chat B words")
        XCTAssertNil(view.composerCard.replyTo)
        XCTAssertEqual(view.pendingFiles, [])

        view.show(placeA, link: link2)
        XCTAssertTrue(view.composerCard.textView.string.hasPrefix("Away send\n"), view.composerCard.textView.string)
        XCTAssertEqual(view.composerCard.replyTo, replyA)
        XCTAssertEqual(view.pendingFiles.first, fileC)
    }

    // MARK: - a9 Option A · Ink Tether (Mac local + remote rendering & layout)

    func testUserRowPreservesMetadataFreeTextAndStripsWithTrustedReplyMetadata() throws {
        // Without trusted replyTo provenance: NEVER strip or fabricate a trimmed tether.
        let ambiguous = "Replying to your question:\n> What changed?\n\nHere is my answer."
        let plainRow = AgentPaneUserRow(entry: AgentPaneEntry(id: 10, kind: .user(text: ambiguous, context: nil)))
        XCTAssertEqual(plainRow.shownBubbleText, ambiguous)
        XCTAssertNil(plainRow.quoteChip)

        // With trusted remote wire envelope (even with legacy Markdown drift): strips prefix cleanly and renders tether.
        let raw = "Replying to Antigravity:\n> ### Already shipped **Beta 60**\n\nYes to your follow ups!"
        var replied = AgentPaneEntry(id: 11, kind: .user(text: raw, context: nil))
        replied.replyTo = AgentMessageReply(messageID: AgentMessageReply.discardedMessageID, speaker: "Antigravity", excerpt: "Already shipped Beta 60")
        replied.hasWireEnvelope = true
        let row = AgentPaneUserRow(entry: replied)
        XCTAssertEqual(row.shownBubbleText, "Yes to your follow ups!")
        let tether = try XCTUnwrap(row.quoteChip)
        XCTAssertEqual(tether.reply.speaker, "Antigravity")
        XCTAssertEqual(tether.reply.excerpt, "Already shipped Beta 60")
        XCTAssertFalse(tether.isTargetAvailable)
        XCTAssertEqual(tether.accessibilityRole(), .group)
        XCTAssertFalse(tether.accessibilityPerformPress())
        XCTAssertTrue(tether.accessibilityLabel()?.contains("trimmed") == true)

        // Sender-attributed wire row: trusted leading reply prefix strips BEFORE prepending the "From …" banner.
        var attributed = AgentPaneEntry(id: 12, kind: .user(text: "Replying to Codex:\n> ---\n\nThanks", context: nil))
        attributed.from = "thread t2"
        attributed.replyTo = AgentMessageReply(messageID: AgentMessageReply.discardedMessageID, speaker: "Codex", excerpt: "")
        attributed.hasWireEnvelope = true
        let attributedRow = AgentPaneUserRow(entry: attributed)
        XCTAssertTrue(attributedRow.shownBubbleText.hasPrefix("From thread t2 (an agent, not the person):"))
        XCTAssertTrue(attributedRow.shownBubbleText.hasSuffix("\nThanks"))
        XCTAssertFalse(attributedRow.shownBubbleText.contains("Replying to Codex:"))
        XCTAssertEqual(attributedRow.quoteChip?.reply.excerpt, "---")

        // Local typed body with bold-wrapped normalized-equal quote stays 100% verbatim at display time too.
        let reply = AgentMessageReply(messageID: 5, speaker: "Codex", excerpt: "Build status for Friday\u{2026}")
        let typed = "Replying to Codex:\n> **Build status for Friday\u{2026}**\n\nMy actual answer"
        let target = AgentPaneEntry(id: 5, kind: .agent(text: "Build status for Friday\u{2026}"))
        var localEntry = AgentPaneEntry(id: 13, kind: .user(text: typed, context: nil))
        localEntry.replyTo = reply

        let directRow = AgentPaneUserRow(entry: localEntry)
        XCTAssertEqual(directRow.shownBubbleText, typed)
        XCTAssertEqual(directRow.quoteChip?.reply.excerpt, "Build status for Friday\u{2026}")

        let stored = ProjectChatStore.stored([target, localEntry])
        let restored = ProjectChatStore.kinds(stored)
        guard case .user(let restoredText, _) = restored[1].kind else {
            return XCTFail("expected restored user entry")
        }
        XCTAssertEqual(restoredText, typed)

        var rebuilt = AgentPaneEntry(id: 13, kind: restored[1].kind)
        rebuilt.replyTo = restored[1].replyTo
        let rebuiltRow = AgentPaneUserRow(entry: rebuilt)
        XCTAssertEqual(rebuiltRow.shownBubbleText, typed)
        XCTAssertEqual(rebuiltRow.quoteChip?.reply.excerpt, "Build status for Friday\u{2026}")

        // Production remote round-trip: plain host body with attached replyTo keeps `hasReplyEnvelope = false`.
        let wirePlain = RemoteOut.entry(localEntry)
        XCTAssertEqual(wirePlain.hasReplyEnvelope, false)
        let decodedPlain = try JSONDecoder().decode(RemoteEntry.self, from: JSONEncoder().encode(wirePlain))
        XCTAssertEqual(decodedPlain.hasReplyEnvelope, false)
        let mappedPlain = RemoteIn.entry(decodedPlain)
        XCTAssertFalse(mappedPlain.hasWireEnvelope)
        let remotePlainRow = AgentPaneUserRow(entry: mappedPlain)
        XCTAssertEqual(remotePlainRow.shownBubbleText, typed)
        XCTAssertEqual(remotePlainRow.quoteChip?.reply.excerpt, "Build status for Friday\u{2026}")

        // Backwards compatibility: older pre-fix host omitting `hasReplyEnvelope` still strips trusted wire envelope.
        let legacyJSON = #"{"id":14,"kind":"user","text":"Replying to Codex:\n> Build status for Friday\n\nHi","replyTo":{"messageID":5,"speaker":"Codex","excerpt":"Build status for Friday"}}"#
        let decodedLegacy = try JSONDecoder().decode(RemoteEntry.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decodedLegacy.hasReplyEnvelope)
        let mappedLegacy = RemoteIn.entry(decodedLegacy)
        XCTAssertTrue(mappedLegacy.hasWireEnvelope)
        XCTAssertEqual(AgentPaneUserRow(entry: mappedLegacy).shownBubbleText, "Hi")
    }

    func testTranscriptMarksMissingReplyTargetAsTrimmedAndKeepsLiveTargetNavigable() throws {
        let target = AgentPaneEntry(id: 1, kind: .agent(text: "Here's where everything stands at 9:52 AM PT"))
        var liveReplyEntry = AgentPaneEntry(id: 2, kind: .user(text: "Yes, keep going", context: nil))
        liveReplyEntry.replyTo = AgentMessageReply(messageID: 1, speaker: "Antigravity", excerpt: "Here's where everything stands")
        var trimmedReplyEntry = AgentPaneEntry(id: 3, kind: .user(text: "Also check docs", context: nil))
        trimmedReplyEntry.replyTo = AgentMessageReply(messageID: 999, speaker: "Claude Code", excerpt: "Old trimmed message")

        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 320, height: 600))
        transcript.reload([target, liveReplyEntry, trimmedReplyEntry])

        let liveRow = try XCTUnwrap(transcript.rows.first { $0.entry.id == 2 } as? AgentPaneUserRow)
        let liveTether = try XCTUnwrap(liveRow.quoteChip)
        XCTAssertTrue(liveTether.isTargetAvailable)
        XCTAssertEqual(liveTether.accessibilityRole(), .button)
        XCTAssertEqual(liveRow.shownBubbleText, "Yes, keep going")

        let trimmedRow = try XCTUnwrap(transcript.rows.first { $0.entry.id == 3 } as? AgentPaneUserRow)
        let trimmedTether = try XCTUnwrap(trimmedRow.quoteChip)
        XCTAssertFalse(trimmedTether.isTargetAvailable)
        XCTAssertEqual(trimmedTether.accessibilityRole(), .group)
        XCTAssertFalse(trimmedTether.accessibilityPerformPress())
        XCTAssertTrue(trimmedTether.accessibilityLabel()?.contains("trimmed") == true)
    }

    func testRemoteUserEntryWithTrustedReplyStripsWirePrefixAndClampsVeryNarrowWidth() throws {
        var wire = RemoteEntry(
            id: 42,
            kind: "user",
            text: "Replying to Codex:\n> **Refactor** the `parser` helper first\n\nSounds good, go ahead."
        )
        wire.replyTo = AgentMessageReply(messageID: 7, speaker: "Codex", excerpt: "Refactor the parser helper first")
        let mapped = RemoteIn.entry(wire)
        XCTAssertEqual(mapped.replyTo, wire.replyTo)

        let narrowWidth: CGFloat = 60
        let row = AgentPaneUserRow(entry: mapped)
        let h = row.height(forWidth: narrowWidth)
        row.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: h)
        row.layoutSubtreeIfNeeded()

        XCTAssertEqual(row.shownBubbleText, "Sounds good, go ahead.")
        let tether = try XCTUnwrap(row.quoteChip)
        XCTAssertEqual(tether.reply.excerpt, "Refactor the parser helper first")
        XCTAssertGreaterThan(tether.frame.width, 0)
        XCTAssertLessThanOrEqual(tether.frame.maxX, narrowWidth, "tether must not overflow even below 80pt")
        XCTAssertGreaterThanOrEqual(tether.frame.minX, 0)
        XCTAssertLessThan(tether.frame.maxY, row.bubbleRect.minY, "tether must stay strictly above the bubble")
        XCTAssertFalse(tether.frame.intersects(row.bubbleRect), "tether must not overlap the bubble frame")
        XCTAssertLessThanOrEqual(row.bubbleRect.maxY, h)
    }

    func testInkTetherSitsStrictlyAboveBubbleAcrossSizesAndZooms() throws {
        let reply = AgentMessageReply(messageID: 1, speaker: "Antigravity", excerpt: "On it — I pulled your earlier Claude screen")
        let trimmed = AgentMessageReply(messageID: AgentMessageReply.discardedMessageID, speaker: "Codex", excerpt: "Earlier note")
        let cases: [(text: String, from: String?, reply: AgentMessageReply, checkFlatTop: Bool)] = [
            ("Yes publish it", nil, reply, true),
            ("Line one of a longer sent message\nwith enough text to span multiple lines across the bubble.", nil, reply, true),
            ("Hi", nil, reply, false),
            ("Yes publish it", nil, trimmed, true),
            ("Replying to your note from thread t2.", "thread t2", reply, true),
        ]
        let styles: [AgentPaneStyle] = [
            AgentPaneStyle(kind: .side, tint: nil, scale: 0.75),
            AgentPaneStyle(kind: .side, tint: nil, scale: 1.0),
            AgentPaneStyle(kind: .panel, tint: nil, scale: 1.0),
            AgentPaneStyle(kind: .page, tint: nil, scale: 1.0),
            AgentPaneStyle(kind: .side, tint: nil, scale: 1.5),
            AgentPaneStyle(kind: .page, tint: nil, scale: 2.0),
        ]
        let width: CGFloat = 380

        for style in styles {
            for sample in cases {
                var entry = AgentPaneEntry(id: 20, kind: .user(text: sample.text, context: nil))
                entry.from = sample.from
                entry.replyTo = sample.reply
                let row = AgentPaneUserRow(entry: entry)
                row.style = style
                let h = row.height(forWidth: width)
                row.frame = NSRect(x: 0, y: 0, width: width, height: h)
                row.layoutSubtreeIfNeeded()

                let tether = try XCTUnwrap(row.quoteChip)
                XCTAssertFalse(row.bubbleRect.isEmpty)
                XCTAssertLessThan(tether.frame.maxY, row.bubbleRect.minY, "tether must sit strictly above bubble for \(sample.text) at \(style.kind) \(style.scale)x")
                XCTAssertFalse(tether.frame.intersects(row.bubbleRect), "tether frame must not overlap bubble frame")
                XCTAssertLessThanOrEqual(row.bubbleRect.maxY, h)

                let arrowH = Double(tether.arrowSize.height)
                let stemBottomInRow = Double(tether.frame.maxY) - arrowH + AgentMessageReply.InkTetherLayout.stemBottomY(inBoxHeight: arrowH)
                let paintedGap = Double(row.bubbleRect.minY) - stemBottomInRow
                XCTAssertGreaterThanOrEqual(paintedGap, 2.0, "painted stem gap must stay >= 2 pt at \(style.kind) \(style.scale)x")

                let sx = Double(tether.arrowSize.width) / AgentMessageReply.InkTetherLayout.arrowWidth
                let stemOffsetFromArrowEdge = Double(tether.arrowSize.width) - AgentMessageReply.InkTetherLayout.stemEndX * sx
                let stemCenterX = row.isFromAgent
                    ? Double(tether.frame.minX + tether.trailingInset) + stemOffsetFromArrowEdge
                    : Double(tether.frame.maxX - tether.trailingInset) - stemOffsetFromArrowEdge
                XCTAssertGreaterThan(stemCenterX, Double(row.bubbleRect.minX))
                XCTAssertLessThan(stemCenterX, Double(row.bubbleRect.maxX))
                if sample.checkFlatTop {
                    let r = Double(style.bubbleRadius)
                    XCTAssertGreaterThanOrEqual(stemCenterX, Double(row.bubbleRect.minX) + r, "stem should clear leading corner radius")
                    XCTAssertLessThanOrEqual(stemCenterX, Double(row.bubbleRect.maxX) - r, "stem should clear trailing corner radius")
                }
            }
        }
    }

    func testReplyPulseHighlightWorksWithReduceMotionAndReplacesPreviousLayers() {
        let row = AgentPaneAgentRow(entry: AgentPaneEntry(id: 5, kind: .agent(text: "Target message")))
        row.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
        row.pulseHighlight()
        row.pulseHighlight()
        let washCount = row.layer?.sublayers?.filter { $0.name == "aere.replyHighlightWash" }.count ?? 0
        let edgeCount = row.layer?.sublayers?.filter { $0.name == "aere.replyHighlightEdge" }.count ?? 0
        XCTAssertEqual(washCount, 1)
        XCTAssertEqual(edgeCount, 1)
    }

    func testQueuedRepliesRenderWithInkTetherOnLocalAndRemoteMac() throws {
        let reply = AgentMessageReply(
            messageID: 12,
            speaker: "Antigravity",
            excerpt: "All three interactive Cue mockups are ready to review and pick"
        )
        let rawWire = reply.formattedMessage("Yes publish beta")
        XCTAssertTrue(rawWire.hasPrefix("Replying to Antigravity:\n> "))

        // Local Mac queue: both a locally queued reply (plain body) and a remote-queued reply (wire envelope)
        // strip any trusted wire prefix and render the exact `AgentPaneQuoteChipView` (`a9` Ink Tether).
        var queue = AgentPaneMessageQueue()
        queue.add("Yes publish beta", files: [], delivery: .afterTurn, isFromAfar: false, replyTo: reply)
        queue.add(rawWire, files: [], delivery: .afterTurn, isFromAfar: true, replyTo: reply)
        queue.add("Plain follow-up", files: [], delivery: .afterTurn, isFromAfar: false, replyTo: nil)

        let rows = AgentPaneQueueView.rows(
            for: queue,
            style: .of(.antigravity),
            canSteer: true,
            agentName: "Antigravity",
            availableEntryIDs: [12]
        )
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].text, "Yes publish beta")
        XCTAssertEqual(rows[0].replyTo, reply)
        XCTAssertTrue(rows[0].isReplyTargetAvailable)

        XCTAssertEqual(rows[1].text, "Yes publish beta")
        XCTAssertEqual(rows[1].replyTo, reply)
        XCTAssertTrue(rows[1].isReplyTargetAvailable)

        XCTAssertEqual(rows[2].text, "Plain follow-up")
        XCTAssertNil(rows[2].replyTo)

        // Queue view renders `AgentPaneQuoteChipView` above reply rows, adds tether height, and wires jump callback.
        let view = AgentPaneQueueView(frame: NSRect(x: 0, y: 0, width: 380, height: 200))
        var jumpedTo: Int?
        view.onJumpToMessage = { jumpedTo = $0 }
        view.show(rows)
        let h = view.height(forWidth: 380)
        view.frame = NSRect(x: 0, y: 0, width: 380, height: h)
        view.layoutSubtreeIfNeeded()

        let plainView = AgentPaneQueueView(frame: NSRect(x: 0, y: 0, width: 380, height: 100))
        plainView.show([rows[2]])
        XCTAssertGreaterThan(h, plainView.height(forWidth: 380) * 3 - 20, "reply rows add height for the Ink Tether")

        let chip0 = try XCTUnwrap(view.quoteChip(at: 0))
        XCTAssertEqual(chip0.reply.excerpt, reply.excerpt)
        XCTAssertTrue(chip0.isTargetAvailable)
        XCTAssertEqual(view.displayedText(at: 0), "Yes publish beta")
        XCTAssertEqual(view.displayedText(at: 1), "Yes publish beta")
        XCTAssertFalse(view.displayedText(at: 1)?.contains("Replying to Antigravity:") == true)
        XCTAssertNil(view.quoteChip(at: 2))
        chip0.onPress?()
        XCTAssertEqual(jumpedTo, 12)

        // Remote Mac queueRows strips wire prefix via `state.waitingReplies` while keeping raw wire text in `held` for host edits.
        var state = RemoteChatState(title: "Test", agent: "antigravity", agentName: "Antigravity", status: "working", turnSeconds: 10,
                                    waiting: [rawWire, "Plain next"])
        state.held = [RemoteHeld(id: 21), RemoteHeld(id: 22)]
        state.waitingReplies = [reply, nil]
        let sendingID = UUID()
        let built = RemoteChatView.queueRows(
            for: state,
            sending: [(sendingID, "On its way")],
            sendingReplies: [sendingID: reply],
            availableEntryIDs: [99]  // 12 missing -> trimmed
        )
        XCTAssertEqual(built.rows.count, 3)
        XCTAssertEqual(built.rows[0].text, "Yes publish beta")
        XCTAssertEqual(built.rows[0].replyTo, reply)
        XCTAssertFalse(built.rows[0].isReplyTargetAvailable, "missing target renders trimmed tether")
        XCTAssertEqual(built.held[21]?.text, rawWire, "held wire text stays verbatim for RemoteQueueEdit matching")
        XCTAssertEqual(built.held[21]?.replyTo, reply)

        XCTAssertEqual(built.rows[1].text, "Plain next")
        XCTAssertNil(built.rows[1].replyTo)

        XCTAssertEqual(built.rows[2].text, "On its way")
        XCTAssertEqual(built.rows[2].replyTo, reply)
    }

    func testTakeBackQueuedReplyPreservesStructuredReplyAcrossActiveOffscreenAndExistingDrafts() throws {
        let machine = UUID(), otherMachine = UUID()
        let project = UUID()
        let originChat = UUID(), otherChat = UUID()
        let replyA = AgentMessageReply(messageID: 12, speaker: "Antigravity", excerpt: "All three Cue mockups are ready")
        let replyB = AgentMessageReply(messageID: 19, speaker: "Codex", excerpt: "Existing draft reply target")
        let wireReplyA = replyA.formattedMessage("Yes publish beta")

        var drafts: [String: String] = [:]
        var replyDrafts: [String: AgentMessageReply] = [:]
        let originPlace = RemoteChatView.Place(machine: machine, project: project, chat: originChat, isCoordinator: false)
        let otherPlace = RemoteChatView.Place(machine: machine, project: project, chat: otherChat, isCoordinator: false)

        // 1. Active composer with no draft: strips wire envelope and restores structured reply.
        let activeEmpty = RemoteChatView.applyTakenBackQueueItem(
            wireReplyA,
            reply: replyA,
            originMachine: machine,
            originChat: originChat,
            sameLink: true,
            currentPlace: originPlace,
            currentText: "",
            currentReply: nil,
            drafts: &drafts,
            replyDrafts: &replyDrafts
        )
        XCTAssertEqual(activeEmpty.updatedCurrentText, "Yes publish beta")
        XCTAssertEqual(activeEmpty.updatedCurrentReply, replyA)
        XCTAssertTrue(activeEmpty.shouldFocus)

        // 2. Active composer with existing plain draft: prepends clean body and adopts taken-back reply.
        let activePlainDraft = RemoteChatView.applyTakenBackQueueItem(
            wireReplyA,
            reply: replyA,
            originMachine: machine,
            originChat: originChat,
            sameLink: true,
            currentPlace: originPlace,
            currentText: "Also check notes",
            currentReply: nil,
            drafts: &drafts,
            replyDrafts: &replyDrafts
        )
        XCTAssertEqual(activePlainDraft.updatedCurrentText, "Yes publish beta\nAlso check notes")
        XCTAssertEqual(activePlainDraft.updatedCurrentReply, replyA)

        // 3. Active composer with conflicting reply target B: never silently attributes A's words to B;
        // clears the single replyTo slot and preserves both explicit reply targets.
        let activeConflict = RemoteChatView.applyTakenBackQueueItem(
            wireReplyA,
            reply: replyA,
            originMachine: machine,
            originChat: originChat,
            sameLink: true,
            currentPlace: originPlace,
            currentText: "My other reply",
            currentReply: replyB,
            drafts: &drafts,
            replyDrafts: &replyDrafts
        )
        XCTAssertNil(activeConflict.updatedCurrentReply, "must not attach A's words to B's reply target")
        XCTAssertEqual(
            activeConflict.updatedCurrentText,
            AgentMessageReply.mergedConflictingDraft(
                takenBody: "Yes publish beta", takenReply: replyA,
                existingBody: "My other reply", existingReply: replyB
            )
        )

        // 3b. Active composer already replying to the SAME target A: merges cleanly under replyA.
        let activeSameTarget = RemoteChatView.applyTakenBackQueueItem(
            wireReplyA,
            reply: replyA,
            originMachine: machine,
            originChat: originChat,
            sameLink: true,
            currentPlace: originPlace,
            currentText: "And ship it",
            currentReply: replyA,
            drafts: &drafts,
            replyDrafts: &replyDrafts
        )
        XCTAssertEqual(activeSameTarget.updatedCurrentText, "Yes publish beta\nAnd ship it")
        XCTAssertEqual(activeSameTarget.updatedCurrentReply, replyA)

        // 4. Switched to another chat before take-back completes: restores BOTH stripped text AND replyDrafts[key] without stealing focus.
        let originKey = RemoteChatView.draftKey(machine: machine, id: originChat)
        drafts[originKey] = "Draft already waiting"
        let switchedAway = RemoteChatView.applyTakenBackQueueItem(
            wireReplyA,
            reply: replyA,
            originMachine: machine,
            originChat: originChat,
            sameLink: true,
            currentPlace: otherPlace,
            currentText: "Typing in other chat",
            currentReply: nil,
            drafts: &drafts,
            replyDrafts: &replyDrafts
        )
        XCTAssertNil(switchedAway.updatedCurrentText)
        XCTAssertNil(switchedAway.updatedCurrentReply)
        XCTAssertFalse(switchedAway.shouldFocus)
        XCTAssertEqual(drafts[originKey], "Yes publish beta\nDraft already waiting")
        XCTAssertEqual(replyDrafts[originKey], replyA)

        // 5. Switched to another Mac while originating chat already has a conflicting replyDraft B:
        // clears replyDrafts[key] and preserves both explicit reply targets instead of attaching A to B.
        drafts[originKey] = "Draft for B"
        replyDrafts[originKey] = replyB
        let switchedMacConflict = RemoteChatView.applyTakenBackQueueItem(
            wireReplyA,
            reply: replyA,
            originMachine: machine,
            originChat: originChat,
            sameLink: false,
            currentPlace: RemoteChatView.Place(machine: otherMachine, project: project, chat: originChat, isCoordinator: false),
            currentText: "Other Mac",
            currentReply: nil,
            drafts: &drafts,
            replyDrafts: &replyDrafts
        )
        XCTAssertFalse(switchedMacConflict.shouldFocus)
        XCTAssertNil(replyDrafts[originKey], "must not keep B as the sole target for A's words")
        XCTAssertEqual(
            drafts[originKey],
            AgentMessageReply.mergedConflictingDraft(
                takenBody: "Yes publish beta", takenReply: replyA,
                existingBody: "Draft for B", existingReply: replyB
            )
        )

        // 6. Local Mac `AgentPaneChat.editQueued` refuses when composer already replies to a conflicting target B
        // (keeping queued item A intact), and strips wire envelope + restores replyA once unconflicted.
        let choice = AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: true, unavailableReason: nil, models: [])
        let localChat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory), isProjectChat: false)
        addTeardownBlock { MainActor.assumeIsolated { localChat.close() } }
        XCTAssertTrue(localChat.queue(wireReplyA, delivery: .afterTurn, takesFiles: false, afar: [], replyTo: replyA))
        let itemID = try XCTUnwrap(localChat.personQueue.items.first?.id)
        XCTAssertFalse(localChat.editQueued(itemID, existingReply: replyB), "must refuse conflicting reply target B")
        XCTAssertEqual(localChat.personQueue.count, 1, "queued reply A stays intact on conflict")
        XCTAssertNil(localChat.draftToRestore)

        XCTAssertTrue(localChat.editQueued(itemID, existingReply: nil))
        let restored = try XCTUnwrap(localChat.takeDraftToRestore())
        XCTAssertEqual(restored.text, "Yes publish beta")
        XCTAssertEqual(restored.replyTo, replyA)
    }
}
