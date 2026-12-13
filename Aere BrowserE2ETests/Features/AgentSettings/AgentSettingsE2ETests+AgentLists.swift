@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13, agent lists) Settings ▸ AI Agents ▸ Advanced holds no agents of its own (no custom or other agent can be
/// set up there): "Agent programs on this Mac" lists the programs of the roster's agents and their chat adapters,
/// "Agents that connect without asking" only agents connected through Connect. This proves every agent Advanced can
/// show is one of the roster's, under the roster's name, so it is in "Your agents" and the Agent pane's chooser too.
///
/// Guards: #1941.
extension AgentSettingsE2ETests {
    func testAdvancedListsOnlyTheRostersAgentsUnderTheirNames() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentServices.shared.connectors = FakeAgentConnector()
        AgentConnectFlow.autoConnect = false
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings(advanced: true)
        let section = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.installed", in: window) as? AgentsInstalledSection)
        for program in AgentDetector.programNames {
            let agent = try XCTUnwrap(AgentsInstalledSection.programAgents[program], "\(program) belongs to no agent of the roster")
            let name = try XCTUnwrap(AgentsInstalledSection.displayNames[program])
            XCTAssertTrue(name.hasPrefix(agent.displayName), "\(program): \(name)")
            XCTAssertTrue(section.subviews.contains { ($0 as? NSTextField)?.stringValue == name }, "\(name) is on the page")
        }
        // "Your agents" has a row for every agent of the roster, in its order.
        let connect = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect", in: window) as? AgentsConnectSection)
        let loaded = await waitUntil(timeout: 5) { connect.shownRows.allSatisfy { $0.state != "checking" } }
        XCTAssertTrue(loaded, "\(connect.shownRows.map { "\($0.agent) \($0.state)" })")
        XCTAssertEqual(connect.shownRows.map(\.agent), AereAgent.allCases)
        XCTAssertEqual(connect.shownRows.map(\.name), AereAgent.allCases.map(\.displayName))
    }
}
