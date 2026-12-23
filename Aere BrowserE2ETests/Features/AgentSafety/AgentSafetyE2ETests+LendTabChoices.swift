@testable import Aere_Browser
import Foundation
import XCTest

/// (SEC-H3) "Let an Agent Use This Tab" never offers a session no Connect key vouches for: an MCP client that only
/// named itself or a key-less `aere` command line / script. Their names are only what they claimed, and the menu's
/// 40-character cut could drop the " (unverified)" / " (aere command line)" mark.
extension AgentSafetyE2ETests {
    private func openIdentitySession(_ identity: AgentIdentity) async throws -> AgentSession {
        let provider = try XCTUnwrap(AgentServices.shared.sessions, "sessions are installed")
        let handle = try await provider.openSession(for: identity)
        return try XCTUnwrap(handle as? AgentSession)
    }

    func testLendChoicesLeaveOutUnverifiedClientsAndKeylessCommandLines() async throws {
        _ = realRig()
        let verified = try await openAgentSession()
        let claimed = String(repeating: "Claude Code ", count: 5) + "(unverified)"
        let unverifiedMCP = try await openIdentitySession(
            AgentIdentity(displayName: claimed, clientID: "mcp-once:test", kind: .mcp, version: nil, isUnverified: true))
        let keylessCLI = try await openIdentitySession(
            AgentIdentity(displayName: "zsh (aere command line)", clientID: "cli-once:test", kind: .cli, version: nil,
                          isUnverified: true))
        let keyedCLI = try await openIdentitySession(
            AgentIdentity(displayName: "Codex (aere command line)", clientID: "codex-key", kind: .cli, version: nil))

        let choices = AgentSessionManager.shared.lendChoices()
        XCTAssertEqual(choices.map(\.session.id), [verified.id, keyedCLI.id], "only the sessions a Connect key vouches for")
        XCTAssertFalse(choices.contains { $0.session === unverifiedMCP || $0.session === keylessCLI })

        // Lending to one directly is refused too, and the tab stays the person's.
        let tab = try await personsTab()
        await expectLendRefused(tab, to: unverifiedMCP, .blocked)
        await expectLendRefused(tab, to: keylessCLI, .blocked)
        try await AgentSessionManager.shared.lend(tab, to: keyedCLI)
        XCTAssertTrue(keyedCLI.isLent(tab.id))
    }
}
