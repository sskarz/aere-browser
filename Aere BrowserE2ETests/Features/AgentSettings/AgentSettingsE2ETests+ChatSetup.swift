@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Agent pane setup, beta 19) Settings no longer says a plain "Connected" for Claude Code while the Agent pane can't chat
/// with it: the row says "chat needs setup" with a Set up button, the same detection as the pane decides it, and pressing
/// Connect on Claude Code finishes the setup in the same press.
extension AgentSettingsE2ETests {
    private func setupLauncher() -> FakePaneLauncher {
        let launcher = FakePaneLauncher()
        launcher.choiceList = [AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                                    unavailableReason: "Press to finish setting up", models: [], needsSetup: true)]
        launcher.setUpDelay = 0.2
        let saved = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneServices.launcher = saved } }
        return launcher
    }

    func testConnectedClaudeWithoutChatAdapterOffersSetUp() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode || $0 == .codex, isConnected: $0 == .claudeCode || $0 == .codex)
        }
        AgentServices.shared.connectors = connector
        let launcher = setupLauncher()
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let id = "aere.settings.agents.connectStatus.claudeCode"
        let flagged = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "connectedNeedsSetup" }
        XCTAssertTrue(flagged, "value: \(agentValue(id, in: window) ?? "nil")")
        XCTAssertEqual(agentText(id, in: window), "✓ Connected · chat needs setup")
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.codex", in: window), "connected", "Codex chats without setup")
        XCTAssertTrue(isShown("aere.settings.agents.connect.claudeCode", in: window))
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect.claudeCode", in: window) as? NSButton)
        XCTAssertEqual(button.title, "Set up")

        press("aere.settings.agents.connect.claudeCode", in: window)
        let done = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "connected" }
        XCTAssertTrue(done)
        XCTAssertEqual(launcher.setUps, [.claude])
        XCTAssertTrue(connector.applied.isEmpty, "Set up doesn't reconnect the agent")
        XCTAssertFalse(isShown("aere.settings.agents.connect.claudeCode", in: window))
        XCTAssertTrue((agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("Claude Code is ready"))
    }

    func testConnectingClaudeAlsoSetsUpItsChatAndAFailureSaysWhy() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        let launcher = setupLauncher()
        launcher.setUpError = AgentAdapterInstaller.Failure.noNode
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let id = "aere.settings.agents.connectStatus.claudeCode"
        _ = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "notConnected" }

        // One press connects and tries the chat setup; without Node.js it says so, and Set up stays for another try.
        press("aere.settings.agents.connect.claudeCode", in: window)
        let failed = await waitUntil(timeout: 5) {
            (self.agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("Node.js 22")
        }
        XCTAssertTrue(failed, agentValue("aere.settings.agents.connectMessage", in: window) ?? "")
        XCTAssertEqual(connector.applied.map(\.target), [.claudeCode])
        XCTAssertEqual(launcher.setUps, [.claude])
        XCTAssertEqual(agentValue(id, in: window), "connectedNeedsSetup")
        XCTAssertTrue(isShown("aere.settings.agents.connect.claudeCode", in: window))

        launcher.setUpError = nil
        press("aere.settings.agents.connect.claudeCode", in: window)
        let ready = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "connected" }
        XCTAssertTrue(ready)
        XCTAssertEqual(launcher.setUps, [.claude, .claude])
    }
}
