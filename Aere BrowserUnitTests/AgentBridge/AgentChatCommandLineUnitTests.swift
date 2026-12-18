@testable import Aere_Browser
import Foundation
import XCTest

/// (Lean agent tools, step 3) The command line run by an Aere chat's own agent belongs to that chat.
@MainActor
final class AgentChatCommandLineUnitTests: XCTestCase {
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

    /// (2026-12-18) The agent's global `aere mcp` server is bound like the command line; unknown modes never are.
    func testTheGlobalMCPServerIsBoundLikeTheCommandLine() {
        XCTAssertTrue(AgentSessionCallers.modeBindsToChat("cli"))
        XCTAssertTrue(AgentSessionCallers.modeBindsToChat("script"))
        XCTAssertTrue(AgentSessionCallers.modeBindsToChat("mcp"))
        XCTAssertFalse(AgentSessionCallers.modeBindsToChat(""))
        XCTAssertFalse(AgentSessionCallers.modeBindsToChat("MCP"))
    }
}
