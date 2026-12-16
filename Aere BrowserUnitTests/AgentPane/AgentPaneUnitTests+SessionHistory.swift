@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Session history) The parsing of an agent's own session list and which reopen failures count as a stale last chat.
/// From `AgentPaneE2ETests+SessionHistory`, whose chats against the fake agent (with Agents on) stay in the E2E tier.
extension AgentPaneUnitTests {
    func testSessionSummariesAreCleanedAndBounded() {
        let long = String(repeating: "word ", count: 100)
        let summary = AgentChatSessionParsing.summary(id: "s1", title: "Fix\u{202E}the\nbug\u{0007} " + long, cwd: "/tmp",
                                                      updatedAt: "2026-12-01T10:20:30.250Z")
        XCTAssertEqual(summary?.title.hasPrefix("Fix the bug"), true, summary?.title ?? "")
        XCTAssertLessThanOrEqual(summary?.title.count ?? 999, AgentChatSessionParsing.maxTitleCharacters)
        XCTAssertFalse(summary?.title.unicodeScalars.contains { $0.properties.generalCategory == .format } ?? true, "no bidi controls")
        XCTAssertEqual(summary?.updatedAt?.timeIntervalSince1970 ?? 0, 1_796_120_430.25, accuracy: 0.01, "fractional ISO 8601")
        XCTAssertEqual(AgentChatSessionParsing.date("2026-12-01T10:20:30Z")?.timeIntervalSince1970, 1_796_120_430)
        XCTAssertEqual(AgentChatSessionParsing.date(1_700_000_000)?.timeIntervalSince1970, 1_700_000_000, "codex: seconds")
        XCTAssertNil(AgentChatSessionParsing.date(true))
        XCTAssertNil(AgentChatSessionParsing.summary(id: "", title: "x", cwd: nil, updatedAt: nil), "an empty id is dropped")
        XCTAssertNil(AgentChatSessionParsing.summary(id: 42, title: "x", cwd: nil, updatedAt: nil))
        XCTAssertEqual(AgentChatSessionParsing.summary(id: "s2", title: nil, cwd: "", updatedAt: nil),
                       AgentChatSessionSummary(id: "s2", title: "", cwd: nil, updatedAt: nil))
        XCTAssertNil(AgentChatSessionParsing.cursor(""))
        XCTAssertEqual(AgentChatSessionParsing.cursor("abc"), "abc")
        XCTAssertFalse(AgentChatResumeFolder.isAereChatFolder(URL(fileURLWithPath: "/tmp/aere-agent-chat-../x")))
        XCTAssertFalse(AgentChatResumeFolder.isAereChatFolder(URL(fileURLWithPath: "/Users/x/aere-agent-chat-\(UUID().uuidString)")))
        XCTAssertTrue(AgentChatResumeFolder.isAereChatFolder(
            FileManager.default.temporaryDirectory.appendingPathComponent("aere-agent-chat-\(UUID().uuidString.lowercased())")))
    }

    func testOnlyAMissingSessionCountsAsAStaleLastChat() {
        XCTAssertTrue(AgentPaneChat.isMissingSession(AgentChatError.agentError("Resource not found")), "Claude Code's adapter")
        XCTAssertTrue(AgentPaneChat.isMissingSession(AgentChatError.protocolError("Resource not found")))
        XCTAssertTrue(AgentPaneChat.isMissingSession(AgentChatError.agentError("Session not found: abc")))
        XCTAssertTrue(AgentPaneChat.isMissingSession(AgentChatError.agentError("No conversation found with session ID abc")))
        XCTAssertTrue(AgentPaneChat.isMissingSession(AgentChatError.agentError("no rollout found for thread id thr-1")), "Codex")
        XCTAssertFalse(AgentPaneChat.isMissingSession(AgentChatError.protocolError("timed out")))
        XCTAssertFalse(AgentPaneChat.isMissingSession(AgentChatError.agentError("Internal error")))
        XCTAssertFalse(AgentPaneChat.isMissingSession(AgentChatError.notSignedIn("Sign in first")))
        XCTAssertFalse(AgentPaneChat.isMissingSession(AgentChatError.closed))
    }
}

/// (2026-12-16) "Delete Chat…": the agents delete one of their own sessions through their own API (ACP `session/delete`
/// when advertised, Codex `thread/delete`); one without it is never asked.
extension AgentPaneUnitTests {
    func testAgentsDeleteTheirOwnSessionsThroughTheirOwnAPI() async throws {
        let scratch = try makeScratch()
        let store = scratch.folder.appendingPathComponent("sessions.json").path

        // ACP, advertising sessionCapabilities.delete.
        let (acp, _, info) = try await startFake(["--sessions", store], scratch: scratch)
        XCTAssertTrue(info.canDeleteSessions)
        let listed = try await acp.listSessions(cursor: nil).sessions  // (XCTUnwrap's autoclosure can't await)
        let id = try XCTUnwrap(listed.first?.id)
        try await acp.deleteSession(id)
        let left = try await acp.listSessions(cursor: nil).sessions
        XCTAssertFalse(left.contains { $0.id == id }, "it no longer lists the session")
        try await acp.deleteSession("never-was")  // already gone: a success, as the spec says
        await acp.close()

        // ACP without the capability: never asked.
        let (plain, _, plainInfo) = try await startFake(["--sessions", store, "--no-delete"], scratch: scratch)
        XCTAssertFalse(plainInfo.canDeleteSessions)
        do {
            try await plain.deleteSession("anything")
            XCTFail("an agent that doesn't advertise delete is never asked")
        } catch {
            XCTAssertEqual(error as? AgentChatError, .protocolError("This agent can't delete its sessions."))
        }
        await plain.close()

        // Codex: thread/delete.
        let (codex, _, codexInfo) = try await startFake(codex: true, ["--sessions", store], scratch: scratch)
        XCTAssertTrue(codexInfo.canDeleteSessions)
        let listedThreads = try await codex.listSessions(cursor: nil).sessions
        let thread = try XCTUnwrap(listedThreads.first { $0.id.hasPrefix("thr-") }?.id)
        try await codex.deleteSession(thread)
        let threads = try await codex.listSessions(cursor: nil).sessions
        XCTAssertFalse(threads.contains { $0.id == thread })
        await codex.close()

        // An older Codex without thread/delete: said as "can't delete".
        let (old, _, _) = try await startFake(codex: true, ["--sessions", store, "--no-delete"], scratch: scratch)
        do {
            try await old.deleteSession("thr-9")
            XCTFail("Method not found")
        } catch {
            XCTAssertEqual(error as? AgentChatError, .protocolError("This agent can't delete its sessions."))
        }
        await old.close()
    }
}
