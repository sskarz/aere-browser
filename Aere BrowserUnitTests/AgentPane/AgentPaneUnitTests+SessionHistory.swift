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
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        XCTAssertTrue(AgentChatResumeFolder.isAereChatFolder(home.appendingPathComponent(".aere/chats/aere-agent-chat-\(UUID().uuidString)")))
        XCTAssertFalse(AgentChatResumeFolder.isAereChatFolder(home.appendingPathComponent(".aere/aere-agent-chat-\(UUID().uuidString)")))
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

/// (2026-12-16, a check against the real programs) Codex lists and deletes its threads signed out; OpenCode gives a cursor
/// on every page.
extension AgentPaneUnitTests {
    private func writeSessions(_ ids: [String], to store: String) throws {
        let sessions = ids.enumerated().map { index, id in
            ["id": id, "cwd": "/tmp", "title": "Chat \(id)", "updatedAt": 1_700_000_000 + index, "turns": []] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: ["sessions": sessions]).write(to: URL(fileURLWithPath: store))
    }

    /// Signed out, a start only to delete gets as far as the delete, and the thread goes; a chat's start still says
    /// "not signed in".
    func testASignedOutCodexStillDeletesItsThreads() async throws {
        let scratch = try makeScratch()
        let store = scratch.folder.appendingPathComponent("sessions.json").path
        try writeSessions(["thr-a", "thr-b"], to: store)
        let launch = try fakeLaunch(codex: true, ["--auth-required", "--sessions", store], scratch: scratch)

        let chat = CodexAppServerClient(launch: launch)
        do {
            _ = try await chat.start()
            XCTFail("a chat needs a sign-in")
        } catch {
            guard case .notSignedIn? = error as? AgentChatError else { return XCTFail("\(error)") }
        }
        await chat.close()

        // Through the wrapper the launcher hands out, as `AgentChatRemoval.deleteFromAgent` gets it.
        let deleter = AgentPaneDeferredClient { .init(client: CodexAppServerClient(launch: launch), cleanup: {}) }
        let info = try await deleter.startForSessions()
        XCTAssertTrue(info.canDeleteSessions)
        try await deleter.deleteSession("thr-a")
        let left = try await deleter.listSessions(cursor: nil).sessions.map(\.id)
        XCTAssertEqual(left, ["thr-b"])
        await deleter.close()
    }

    /// (Play-test, #2354) A reopened Codex chat: messages that followed each other stay apart.
    func testAReopenedCodexChatKeepsItsMessagesApart() async throws {
        let scratch = try makeScratch()
        let store = scratch.folder.appendingPathComponent("sessions.json").path
        let turns: [[String: Any]] = [["user": "Ask me", "agent": ["I'll ask.", "Sun or rain?\n\n- Sun\n- Rain", "OK"]],
                                      ["user": "Thanks", "agent": "Bye", "plan": "# Go out"]]
        try JSONSerialization.data(withJSONObject: ["sessions": [["id": "thr-1", "cwd": "/tmp", "title": "Weather", "updatedAt": 1_700_000_000,
                                                                  "turns": turns] as [String: Any]]]).write(to: URL(fileURLWithPath: store))
        let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--sessions", store], scratch: scratch))
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.loadSession("thr-1", cwd: nil, options: AgentChatSessionOptions(
            mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:])))
        _ = await waitUntil { log.events.contains(.historyLoaded) }
        XCTAssertEqual(log.text, "I'll ask.\n\nSun or rain?\n\n- Sun\n- Rain\n\nOKBye\n\n# Go out",
                       "the person's words stand between OK and Bye; a plan made in Plan mode is there too")
        // (2026-12-26) Without an answer in between, two of the person's messages would be one.
        let after = zip(log.events, log.events.dropFirst()).compactMap { if case .userMessageChunk = $0 { $1 } else { nil } }
        XCTAssertEqual(after, [.messageEnded, .messageEnded])
        await client.close()
    }

    /// An agent that gives a cursor with every page: the first empty page ends the list.
    func testAnEmptyPageEndsTheList() async throws {
        let scratch = try makeScratch()
        let store = scratch.folder.appendingPathComponent("sessions.json").path
        try writeSessions(["s-1", "s-2"], to: store)
        let launch = try fakeLaunch(["--sessions", store, "--page-size", "2", "--always-cursor"], scratch: scratch)
        let client = ACPClient(launch: launch)
        _ = try await client.start()
        let first = try await client.listSessions(cursor: nil)
        XCTAssertEqual(first.sessions.count, 2)
        let cursor = try XCTUnwrap(first.nextCursor, "it says there may be more")
        let last = try await client.listSessions(cursor: cursor)
        XCTAssertEqual(last.sessions, [])
        XCTAssertNil(last.nextCursor, "nothing more is asked")
        await client.close()
        XCTAssertNil(AgentChatSessionParsing.cursor("3", after: []))
    }
}
