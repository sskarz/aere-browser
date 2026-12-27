@testable import Aere_Browser
import Foundation
import XCTest

/// (Nightly 2026-12-15, SEC-B3) A chat's MCP key works only for a helper running under that chat's own agent program.
extension AgentBridgeUnitTests {
    func testChainFollowsParentsAndStops() {
        // helper's parent 500 → claude 400 → adapter 300 → Aere 200 → launchd 1
        let table: [pid_t: pid_t] = [500: 400, 400: 300, 300: 200, 200: 1]
        XCTAssertEqual(AgentSessionCallers.chain(from: 500) { table[$0] }, [500, 400, 300, 200])
        XCTAssertEqual(AgentSessionCallers.chain(from: 500) { $0 == 400 ? nil : table[$0] }, [500, 400], "A gone process ends it")
        let loop: [pid_t: pid_t] = [10: 11, 11: 10]
        XCTAssertEqual(AgentSessionCallers.chain(from: 10) { loop[$0] }, [10, 11], "A loop ends")
        let deep = AgentSessionCallers.chain(from: 1000) { $0 + 1 }
        XCTAssertEqual(deep.count, AgentSessionCallers.maxDepth)
        XCTAssertEqual(AgentSessionCallers.chain(from: 1) { _ in 0 }, [], "launchd is never a caller")
    }

    func testPaneKeyWorksOnlyUnderTheChatsOwnAgent() {
        let table: [pid_t: pid_t] = [500: 400, 400: 300, 300: 200, 200: 1, 900: 800, 800: 200]
        let ownHelper = AgentSessionCallers.chain(from: 500) { table[$0] }
        let terminal = AgentSessionCallers.chain(from: 900) { table[$0] }
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 300, callerChain: ownHelper), .chatsOwnAgent)
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 400, callerChain: ownHelper), .chatsOwnAgent)
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 300, callerChain: terminal), .outside,
                       "Another process of the same user that read the key")
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: nil, callerChain: terminal), .unknown, "No agent known yet")
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 300, callerChain: nil), .unknown, "Caller not readable")
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 300, callerChain: []), .unknown)
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 1, callerChain: terminal), .unknown, "launchd is never an agent")
        XCTAssertEqual(AgentSessionCallers.paneKeyCaller(agentPID: 300, callerChain: AgentSessionCallers.chain(from: 1) { table[$0] }), .unknown,
                       "A helper whose starter exited belongs to launchd")
    }
}
