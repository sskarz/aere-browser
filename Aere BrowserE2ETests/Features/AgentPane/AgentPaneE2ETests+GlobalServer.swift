@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (2026-12-18) A chat's agent also sees its global `aere` MCP entry (Connect key, not the chat's key) and may call
/// that one. Run under the chat's agent, the REAL helper's MCP connection is bound to the chat's own session: no
/// consent card, no session of its own. The same helper outside the chat's agent is an ordinary client (a card).
extension AgentPaneE2ETests {
    func testGlobalAereServerUnderAChatsAgentUsesThatChatsSession() async throws {
        // The socket first: the pane rig turns Agents on already, which would leave nothing to start it.
        let scratch = try makeScratch()
        try await startAgentsForPane(scratch: scratch)
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let chatSessionID = try XCTUnwrap(controller.agentPaneController.chat?.openSessionID)
        let token = AgentClientTokens.newToken()
        let entry = AgentClientTokens.shared.register(token: token, name: "Antigravity", target: "test-" + UUID().uuidString, via: "mcp")
        addTeardownBlock { MainActor.assumeIsolated { AgentClientTokens.shared.revoke(clientID: entry.clientID) } }
        XCTAssertFalse(AgentPaneKeys.shared.isPaneKey(token), "a Connect key, not the chat's key")

        // Not under the chat's agent (the agent isn't this process): the ordinary consent card.
        client.fakeProcessIdentifier = nil
        let outside = BridgeMCPClient(helper: try startHelper(["mcp"], scratch: scratch, key: token))
        _ = await outside.initialize(name: "Antigravity")
        outside.send("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        let asked = await waitUntil(timeout: 10) { AgentBridgeConsent.shared.shownCard != nil }
        XCTAssertTrue(asked, "outside the chat's agent a Connect key still asks")
        AgentBridgeConsent.shared.denyAll()
        outside.helper.closeInput()
        let outsideGone = await waitUntil(timeout: 10) { outside.helper.exitCode != nil }
        XCTAssertTrue(outsideGone)

        // The chat's agent "runs" as this process, which starts the helper: the connection is the chat's.
        client.fakeProcessIdentifier = getpid()
        let helper = try startHelper(["mcp"], scratch: scratch, key: token)
        let mcp = BridgeMCPClient(helper: helper)
        _ = await mcp.initialize(name: "Antigravity")
        let tabsReply = await mcp.call("tabs")
        let reply = try XCTUnwrap(tabsReply)
        XCTAssertFalse(reply.isToolError, reply.resultText)
        XCTAssertNil(AgentBridgeConsent.shared.shownCard, "no consent card under the chat's own agent")
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs.contains(chatSessionID), true)
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs.count, 1, "no session of its own: \(AgentServices.shared.sessions?.openSessionIDs ?? [])")
        let bound = AgentMCPServer.liveServers.compactMap { $0.session?.id }
        XCTAssertEqual(bound, [chatSessionID], "the helper's MCP connection is the chat's session")
        // It keeps what the global entry always offered: the browser tools, not the chat's artifact / project tools
        // (those stay with the chat's own keyed server; any program under the agent could start this one).
        let listed = await mcp.request("tools/list")
        let names = ((listed?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertFalse(names.isEmpty)
        XCTAssertEqual(Set(names), Set(AgentMCPTools.definitions().compactMap { $0["name"] as? String }), "browser tools only: \(names)")
        let artifact = await mcp.request("tools/call", ["name": "create_artifact", "arguments": [:] as [String: Any]])
        XCTAssertNotNil(artifact?["error"], "artifact tools are refused here: \(String(describing: artifact))")

        // Closing the helper leaves the chat's session open.
        helper.closeInput()
        let gone = await waitUntil(timeout: 10) { helper.exitCode != nil }
        XCTAssertTrue(gone)
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs.contains(chatSessionID), true, "the chat's session outlives the helper")

        // Disconnect (the Connect key revoked) ends the current bound connection too: `client` is still the key's.
        let third = try startHelper(["mcp"], scratch: scratch, key: token)
        let thirdClient = BridgeMCPClient(helper: third)
        _ = await thirdClient.initialize(name: "Antigravity")
        let thirdReply = await thirdClient.call("tabs")
        XCTAssertFalse(try XCTUnwrap(thirdReply).isToolError)
        AgentClientTokens.shared.revoke(clientID: entry.clientID)
        let disconnected = await waitUntil(timeout: 10) { third.exitCode != nil }
        XCTAssertTrue(disconnected, "Disconnect ends a bound connection")

        // The chat closing (its key revoked, `AgentPaneChat` does it; the rig's keys are fakes) ends a bound connection too.
        let again = try startHelper(["mcp"], scratch: scratch, key: token)
        let second = BridgeMCPClient(helper: again)
        _ = await second.initialize(name: "Antigravity")
        let secondReply = await second.call("tabs")
        XCTAssertFalse(try XCTUnwrap(secondReply).isToolError)
        AgentPaneKeys.shared.revokeKey(for: chatSessionID)
        let ended = await waitUntil(timeout: 10) { again.exitCode != nil }
        XCTAssertTrue(ended, "a bound connection ends with the chat")
    }
}
