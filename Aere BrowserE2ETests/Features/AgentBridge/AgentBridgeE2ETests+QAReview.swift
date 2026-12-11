@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 review round 2026-12-11, adversarial QA, security) Attacks on the consent-identity fixes: a dropped key must
/// stop working for connections already open, and unverified programs flooding the consent queue must not keep an
/// agent with a Connect key out (docs/features/m18-agent-bridge.md "Review round (2026-12-11): adversarial QA
/// (security)").
extension AgentBridgeE2ETests {
    /// #1656: Connect again (rotation) drops the old key; an MCP connection that came in with it is closed and its
    /// session ends, instead of acting on with a key Aere no longer knows.
    func testQARotatedKeyEndsItsOpenMCPConnection() async throws {
        try await startAgents()
        let old = useAgentKey(name: "Claude Code", always: true)
        let client = try mcpClient()
        _ = await client.initialize(name: "Claude Code")
        let first = await client.call("tabs")
        XCTAssertEqual(first?.isToolError, false, "the keyed client works")
        XCTAssertEqual(AgentMCPServer.liveServers.filter { $0.client?.clientID == old.clientID }.count, 1)
        let sessionsBefore = openSessionIDs
        XCTAssertEqual(sessionsBefore.count, 1, "one session open")

        // Settings ▸ Agents ▸ Connect again: a new key for the same agent.
        let rotated = AgentClientTokens.shared.register(token: AgentClientTokens.newToken(), name: "Claude Code",
                                                        target: old.target, via: "mcp")
        XCTAssertNotEqual(rotated.clientID, old.clientID)
        let gone = await waitUntil(timeout: 5) {
            AgentMCPServer.liveServers.allSatisfy { $0.client?.clientID != old.clientID } && self.openSessionIDs.isEmpty
        }
        XCTAssertTrue(gone, "the old key's connection and session end (\(AgentMCPServer.liveServers.count) live, \(openSessionIDs))")
        let after = await client.call("tabs", timeout: 3)
        XCTAssertNil(after, "nothing answers on the old key's connection: \(String(describing: after))")
        XCTAssertNil(consent.allowedClients[old.clientID], "its Always went too")
    }

    /// #1656: revoking a command-line key ends that agent's command-line session at once.
    func testQARevokedKeyEndsItsCommandLineSession() async throws {
        try await startAgents()
        let entry = useAgentKey(name: "Codex (aere command line)", always: true, via: "cli")
        let result = try await runCLI(["tabs"])
        XCTAssertEqual(result.code, 0, result.stdout + result.stderr)
        let session = try XCTUnwrap(AgentBridgeCLI.shared.sessionIDs[entry.clientID], "the key's command-line session")
        XCTAssertTrue(openSessionIDs.contains(session))
        AgentClientTokens.shared.revoke(clientID: entry.clientID)
        XCTAssertNil(AgentBridgeCLI.shared.sessionIDs[entry.clientID], "the session is no longer the key's")
        let closed = await waitUntil(timeout: 5) { !self.openSessionIDs.contains(session) }
        XCTAssertTrue(closed, "the session ended")
    }

    /// #1657: unverified programs fill the consent queue with made-up names; an agent with a Connect key still gets
    /// its card (not refused at once) and is asked right after the card on screen.
    func testQAUnverifiedFloodCantKeepAKeyedAgentOut() async throws {
        try await startAgents()
        AgentBridgeConsent.maxQueued = 2
        addTeardownBlock { @MainActor in AgentBridgeConsent.maxQueued = 8 }
        func unverified(_ name: String) -> Task<AgentBridgeConsent.Answer, Never> {
            Task { @MainActor in
                await AgentBridgeConsent.shared.request(.init(clientID: "mcp-once:" + UUID().uuidString.lowercased(),
                                                              displayName: name, verified: false, startedBy: nil))
            }
        }
        let floods = [unverified("Flood A"), unverified("Flood B")]
        _ = try await waitForConsentCard()
        _ = await waitUntil(timeout: 5) { self.consent.queuedCount == 2 }
        let third = unverified("Flood C")
        let refused = await third.value
        XCTAssertEqual(refused, .deny, "unverified questions are still capped")

        let keyed = useAgentKey(name: "Claude Code")
        let verified = Task { @MainActor in
            await AgentBridgeConsent.shared.request(.init(clientID: keyed.clientID, displayName: "Claude Code", verified: true,
                                                          startedBy: nil))
        }
        let queued = await waitUntil(timeout: 5) { self.consent.queuedCount == 3 }
        XCTAssertTrue(queued, "the keyed question waits instead of being refused (\(consent.queuedCount), refused \(consent.refusedQuestions))")
        XCTAssertEqual(consent.refusedQuestions, 1)
        // Deny the card on screen (Flood A): the keyed agent's card comes next, before Flood B.
        try await pressConsent("aere.agentConsent.deny")
        let next = await waitUntil(timeout: 5) { self.consent.shownCard?.isVerified == true }
        XCTAssertTrue(next, "the keyed agent is asked next")
        try await pressConsent("aere.agentConsent.once")
        let answer = await verified.value
        XCTAssertEqual(answer, .once)
        consent.denyAll()
        for flood in floods { _ = await flood.value }
    }
}
