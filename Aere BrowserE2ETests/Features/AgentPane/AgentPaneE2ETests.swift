@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 5) The Agent pane. One class; topics are extension files: `+Protocol*.swift` (the ACP / codex clients
/// against the fake agent script, per-chat MCP keys; acp-client stream) and `+Pane*.swift` (the docked pane, chat,
/// chips, permission card, Watch mode; pane-ui stream). Helpers live in `Harness/AgentPane*.swift`. A topic that sets
/// a static hook of its own resets it with `addTeardownBlock` (this file is shared; don't edit it from a stream).
@MainActor
final class AgentPaneE2ETests: AereE2ETestCase {
    override func tearDownWithError() throws {
        AgentPaneServices.resetForTests()
        AgentSessionsFeature.resetForTests()
        // Bug class: a connection one test leaves open fails a later test that counts them. This names the one that did it.
        XCTAssertTrue(AgentMCPServer.liveServers.isEmpty, "the test left \(AgentMCPServer.liveServers.count) agent connection(s) open")
        try super.tearDownWithError()
    }

    /// With Agents off nothing of the pane is installed beyond its (closure-only) service slots.
    func testNoPaneProcessesWithoutAChat() throws {
        XCTAssertNil(AgentPaneServices.testLaunchOverride)
    }
}
