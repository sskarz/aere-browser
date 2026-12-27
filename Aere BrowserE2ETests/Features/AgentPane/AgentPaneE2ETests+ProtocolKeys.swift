@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) Per-chat MCP keys end to end: the fake agent (a real child process) starts the REAL built
/// `aere` helper with the chat's key, the helper talks to the app's real socket, and the calls land in the chat's own
/// `AgentSession` (safety, grants, audit). No consent card: the person started the chat.
extension AgentPaneE2ETests {
    func testChatKeyAttachesTheHelperToTheChatsSessionWithoutConsent() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let launcher = AgentPaneLauncher.shared
        let mcp = try launcher.mcpServer(for: session.id, of: nil)
        XCTAssertEqual(mcp.arguments, ["mcp"])
        XCTAssertEqual(mcp.environment["AERE_HELPER_NO_LAUNCH"], "1")
        XCTAssertEqual(mcp.environment["AERE_SOCKET"], paneSocketPath)
        let key = try XCTUnwrap(mcp.environment[AgentClientTokens.environmentName])
        XCTAssertTrue(key.hasPrefix("aere_"))
        XCTAssertEqual(AgentPaneKeys.shared.session(forKey: key), session.id)
        // Memory only: never in the stored client tokens.
        XCTAssertNil(AgentClientTokens.shared.entry(forToken: key))

        let (client, log, _) = try await startFake(scratch: scratch, mcp: mcp)
        AgentPaneKeys.shared.noteAgent(client, of: session.id)
        try await ask(client, "mcp:tabs")
        let done = await waitUntil(timeout: 20) { log.text.contains("mcp result:") }
        XCTAssertTrue(done, log.text)
        XCTAssertFalse(log.text.contains("mcp error"), log.text)
        XCTAssertNil(AgentBridgeConsent.shared.shownCard, "no consent card for a chat's own key")
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs ?? [], [session.id], "the call used the chat's session, no new one")

        let entries = await paneAuditEntries()
        let tabsEntry = try XCTUnwrap(entries.first { $0.tool == .tabs }, "\(entries)")
        XCTAssertEqual(tabsEntry.sessionID, session.id, "the audit row carries the chat's session id")
        XCTAssertEqual(tabsEntry.agent, "Codex")

        // Another program that read the key: a shell starts the helper, or starts it and exits, which hides who it was.
        for line in ["\"$0\" mcp; true", "(\"$0\" mcp <&3 &) 3<&0; sleep 3"] {
            let taken = BridgeMCPClient(helper: try startHelper([], by: line, scratch: scratch, key: key))
            _ = await taken.initialize()
            let reply = await taken.request("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
            let error = try XCTUnwrap(reply?["error"] as? [String: Any], "\(String(describing: reply))")
            XCTAssertTrue((error["message"] as? String ?? "").contains("only for its own agent"), "\(error)")
        }
        await client.close()
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testChatsSessionSurvivesTheMCPConnectionClosing() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let key = AgentPaneKeys.shared.issueKey(for: session.id)
        let helper = try startHelper(["mcp"], scratch: scratch, key: key)
        let mcp = BridgeMCPClient(helper: helper)
        _ = await mcp.initialize()
        let tabsReply = await mcp.call("tabs")
        let reply = try XCTUnwrap(tabsReply)
        XCTAssertFalse(reply.isToolError, reply.resultText)
        helper.closeInput()
        let gone = await waitUntil(timeout: 10) { helper.exitCode != nil }
        XCTAssertTrue(gone)
        let ended = await waitUntil(timeout: 5) { AgentMCPServer.liveServers.isEmpty }
        XCTAssertTrue(ended)
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs ?? [], [session.id], "the chat's session outlives the helper")
        // A second helper with the same key attaches again.
        let again = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await again.initialize()
        let secondReply = await again.call("tabs")
        let second = try XCTUnwrap(secondReply)
        XCTAssertFalse(second.isToolError, second.resultText)
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testChatCallsAskTheGrantCardForThatSession() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let key = AgentPaneKeys.shared.issueKey(for: session.id)
        let mcp = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await mcp.initialize()
        let url = fixtureURL("/bridge/page").absoluteString
        fixtureServer.registerRoute("/bridge/page") { _ in .html("<html><head><title>Pane Page</title></head><body>hi</body></html>") }
        mcp.send("tools/call", ["name": "navigate", "arguments": ["url": url]])
        let safety = try XCTUnwrap(AgentSafety.shared)
        let shown = await waitUntil(timeout: 15) { safety.presenter.shownCard != nil }
        XCTAssertTrue(shown, "the grant card appears for the chat's navigation")
        XCTAssertNil(AgentBridgeConsent.shared.shownCard)
        // Deny it: the call fails and the audit row is the chat's.
        let card = try XCTUnwrap(safety.presenter.shownCard)
        try await Task.sleep(for: .milliseconds(150))
        let window = try XCTUnwrap(card.window)
        let deny = try XCTUnwrap(driver.findViews(identifier: "aere.agentGrant.deny", in: window).first as? NSControl,
                                 "the card has a Deny button")
        deny.performClick(nil)
        let maybeReply = await mcp.response(2, timeout: 20)
        let reply = try XCTUnwrap(maybeReply)
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertTrue(result.isToolError, result.resultText)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/bridge/page"), 0, "nothing was loaded")
        let entries = await paneAuditEntries()
        XCTAssertTrue(entries.contains { $0.sessionID == session.id && $0.tool == .navigate && $0.decision.hasPrefix("denied") }, "\(entries)")
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testRevokedAndEndedKeysAreRefused() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let key = AgentPaneKeys.shared.issueKey(for: session.id)

        // Revoking ends the open connection.
        let live = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
        _ = await live.initialize()
        let okReply = await live.call("tabs")
        let ok = try XCTUnwrap(okReply)
        XCTAssertFalse(ok.isToolError)
        XCTAssertEqual(AgentMCPServer.liveServers.count, 1)
        AgentPaneKeys.shared.revokeKey(for: session.id)
        let ended = await waitUntil(timeout: 10) { live.helper.exitCode != nil || AgentMCPServer.liveServers.isEmpty }
        XCTAssertTrue(ended, "revoking the key ends the helper's connection")
        XCTAssertNil(AgentPaneKeys.shared.session(forKey: key))
        XCTAssertTrue(AgentPaneKeys.shared.isRevoked(key))

        // A new helper with the revoked key is refused: its fallback server answers every tool with the reason, and
        // there is no consent card and no session.
        func refusal(_ key: String) async throws -> String {
            let client = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: key))
            _ = await client.initialize()
            let reply = await client.request("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
            let error = try XCTUnwrap(reply?["error"] as? [String: Any], "\(String(describing: reply))")
            return (error["message"] as? String ?? "").lowercased()
        }
        let revokedText = try await refusal(key)
        XCTAssertTrue(revokedText.contains("chat has ended"), revokedText)
        XCTAssertNil(AgentBridgeConsent.shared.shownCard, "a revoked key doesn't fall back to a consent card")

        // A key whose session ended is refused too.
        let second = try await openPaneSession(name: "Gemini")
        let key2 = AgentPaneKeys.shared.issueKey(for: second.id)
        AgentServices.shared.sessions?.closeSession(second.id)
        let endedText = try await refusal(key2)
        XCTAssertTrue(endedText.contains("chat has ended"), endedText)
        XCTAssertNil(AgentBridgeConsent.shared.shownCard)
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testChatKeyIsNotUsableForTheCommandLineAndABogusKeyAsksConsent() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let key = AgentPaneKeys.shared.issueKey(for: session.id)

        let cli = try startHelper(["tabs"], scratch: scratch, key: key)
        let cliGone = await waitUntil(timeout: 10) { cli.exitCode != nil }
        XCTAssertTrue(cliGone)
        XCTAssertNotEqual(cli.exitCode, 0, "the command line doesn't accept a chat key")
        XCTAssertNil(AgentBridgeConsent.shared.shownCard)
        XCTAssertNil(AgentMCPServer.liveServers.first?.session, "no session was attached")

        // A made-up key is just an unverified client: the normal consent card.
        let bogus = "aere_" + String(repeating: "z", count: 43)
        XCTAssertFalse(AgentPaneKeys.shared.isPaneKey(bogus))
        let mcp = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: bogus))
        _ = await mcp.initialize(name: "Bogus Agent")
        mcp.send("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        let shown = await waitUntil(timeout: 10) { AgentBridgeConsent.shared.shownCard != nil }
        XCTAssertTrue(shown, "an unknown key gets the ordinary consent card")
        AgentBridgeConsent.shared.denyAll()
        AgentServices.shared.sessions?.closeSession(session.id)
    }

    func testKeyIssuingReplacesTheEarlierKeyOfTheSameChat() async throws {
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let session = try await openPaneSession()
        let first = AgentPaneKeys.shared.issueKey(for: session.id)
        let second = AgentPaneKeys.shared.issueKey(for: session.id)
        XCTAssertNotEqual(first, second)
        XCTAssertNil(AgentPaneKeys.shared.session(forKey: first))
        XCTAssertEqual(AgentPaneKeys.shared.session(forKey: second), session.id)
        XCTAssertEqual(AgentPaneKeys.shared.liveKeyCount, 1)
        AgentServices.shared.sessions?.closeSession(session.id)
    }
}
