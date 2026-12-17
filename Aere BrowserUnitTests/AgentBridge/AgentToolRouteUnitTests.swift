@testable import Aere_Browser
import Foundation
import XCTest

/// (Lean agent tools, step 3) One browser route per Aere chat, and the command line run by a chat's own agent belongs
/// to that chat.
@MainActor
final class AgentToolRouteUnitTests: XCTestCase {
    override func tearDown() {
        AgentToolRoute.hasSkillOverride = nil
        super.tearDown()
    }

    func testOnlyAgentsWithAShellAndTheirSkillUseTheCommandLine() {
        AgentToolRoute.hasSkillOverride = { _ in true }
        XCTAssertTrue(AgentToolRoute.usesCommandLine(kind: .claude))
        XCTAssertTrue(AgentToolRoute.usesCommandLine(kind: .antigravity))
        // Codex's sandbox blocks the command line's socket; OpenCode and Copilot have no skill of Aere's.
        XCTAssertFalse(AgentToolRoute.usesCommandLine(kind: .codex))
        XCTAssertFalse(AgentToolRoute.usesCommandLine(kind: .opencode))
        XCTAssertFalse(AgentToolRoute.usesCommandLine(kind: .copilot))
        // Without the skill an agent keeps the MCP browser tools.
        AgentToolRoute.hasSkillOverride = { $0 == .antigravity }
        XCTAssertFalse(AgentToolRoute.usesCommandLine(kind: .claude))
        XCTAssertTrue(AgentToolRoute.usesCommandLine(kind: .antigravity))
    }

    func testAnythingButAnAereChatKeepsTheBrowserTools() {
        AgentToolRoute.hasSkillOverride = { _ in true }
        XCTAssertFalse(AgentToolRoute.usesCommandLine(nil))
        XCTAssertFalse(AgentToolRoute.usesCommandLine(AgentSessionID(rawValue: "no-such-chat")))
        let names = AgentMCPServer.toolDefinitions(for: nil).compactMap { $0["name"] as? String }
        XCTAssertTrue(names.contains("browser_script") && names.contains("browser_act"), "\(names)")
        XCTAssertEqual(AgentMCPServer.instructions(for: nil), AgentMCPServer.instructions)
    }

    func testTheCommandLineUnderAChatsAgentIsThatChats() {
        // Claude Code's adapter (100) → claude (101) → zsh (102) → aere's parent: the chain runs 102, 101, 100, 1.
        let chain: [pid_t] = [102, 101, 100, 1]
        XCTAssertEqual(AgentSessionCallers.chatIndex(callerChain: chain, agentPIDs: [nil, 300, 100]), 2)
        // The nearest chat's agent wins (an agent started by another chat's agent is its own chat's).
        XCTAssertEqual(AgentSessionCallers.chatIndex(callerChain: chain, agentPIDs: [100, 101]), 1)
        // Terminal, or a chat whose agent isn't running: no chat.
        XCTAssertNil(AgentSessionCallers.chatIndex(callerChain: [500, 400, 1], agentPIDs: [100, nil]))
        XCTAssertNil(AgentSessionCallers.chatIndex(callerChain: chain, agentPIDs: []))
        // launchd is never an agent.
        XCTAssertNil(AgentSessionCallers.chatIndex(callerChain: [1], agentPIDs: [1]))
        XCTAssertNil(AgentSessionCallers.chatSession(underCaller: nil))
        XCTAssertNil(AgentSessionCallers.chatSession(underCaller: getpid()), "the test host runs no chat")
    }
}
