@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13, agent lists; Agents redesign PR 1) Settings ▸ AI Agents holds no agents of its own: "Your agents" is
/// the roster (Claude Code, Codex, Antigravity, GitHub Copilot, OpenCode; Cursor is gone) under the roster's names, in its
/// order, and "Agents that connect without asking" (under More) only agents connected through Connect. The old "Agent
/// programs on this Mac" list is folded into "Your agents".
///
/// Guards: #1941.
extension AgentSettingsE2ETests {
    func testAdvancedListsOnlyTheRostersAgentsUnderTheirNames() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentServices.shared.connectors = FakeAgentConnector()
        AgentConnectFlow.autoConnect = false
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings(advanced: true)
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.installed", in: window), "No separate programs list")
        // "Your agents" has a row for every agent of the roster, in its order.
        let connect = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect", in: window) as? AgentsConnectSection)
        let loaded = await waitUntil(timeout: 5) { connect.shownRows.allSatisfy { $0.state != "checking" } }
        XCTAssertTrue(loaded, "\(connect.shownRows.map { "\($0.agent) \($0.state)" })")
        XCTAssertEqual(connect.shownRows.map(\.agent), AereAgent.allCases)
        XCTAssertEqual(connect.shownRows.map(\.name), AereAgent.allCases.map(\.displayName))
        XCTAssertFalse(connect.shownRows.contains { $0.name == "Cursor" })
        XCTAssertNil(driver.findView(identifier: "aere.settings.agents.connectStatus.cursor", in: window))
    }
}
