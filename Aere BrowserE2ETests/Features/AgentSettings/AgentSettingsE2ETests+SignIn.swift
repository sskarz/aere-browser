@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Nightly review, 2026-12-14, A1) The Agent pane's "isn't signed in" notice sends people to Settings ▸ AI Agents. That
/// row now says the agent is signed out and its button reads "Sign in…": it opens the agent's own sign-in (Terminal),
/// or says how when there is nothing to open, and the pane offers the agent again.
extension AgentSettingsE2ETests {
    func testSignedOutAgentSignsInFromSettings() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode, isConnected: $0 == .claudeCode)
        }
        AgentServices.shared.connectors = connector
        let launcher = FakePaneLauncher()
        launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
        launcher.signInOpens = true
        let saved = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneServices.launcher = saved
                AgentPaneSignInMemory.clear()
            }
        }
        // As after the pane's chats with Claude Code and Copilot said they weren't signed in.
        AgentPaneSignInMemory.set(.claude, needsSignIn: true)
        AgentPaneSignInMemory.set(.copilot, needsSignIn: true)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()

        let id = "aere.settings.agents.connectStatus.claudeCode"
        let shown = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "signedOut" }
        XCTAssertTrue(shown, "value: \(agentValue(id, in: window) ?? "nil")")
        XCTAssertEqual(agentText(id, in: window), "Signed out · sign in to use it")
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect.claudeCode", in: window) as? NSButton)
        XCTAssertEqual(button.title, "Sign in…")
        XCTAssertTrue(isShown("aere.settings.agents.connect.claudeCode", in: window))
        XCTAssertTrue(AgentPaneSignInMemory.load().isEmpty, "opening Settings offers every agent in the pane again")
        saveSnapshot(window: window, "agent-settings-signed-out")

        // Sign in…: the agent's own sign-in opens, once; the row is ready again.
        press("aere.settings.agents.connect.claudeCode", in: window)
        XCTAssertEqual(launcher.signIns, [.claude])
        XCTAssertTrue((agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("Terminal"))
        let ready = await waitUntil(timeout: 3) { self.agentValue(id, in: window) == "connected" }
        XCTAssertTrue(ready, "value: \(agentValue(id, in: window) ?? "nil")")
        XCTAssertFalse(AgentPaneSignInMemory.signedOutInSettings.contains(.claude))

        // The person's own copy (nothing for Aere to open): a plain line says how.
        launcher.signInOpens = false
        let copilot = "aere.settings.agents.connectStatus.copilot"
        XCTAssertEqual(agentValue(copilot, in: window), "signedOut")
        press("aere.settings.agents.connect.copilot", in: window)
        XCTAssertEqual(launcher.signIns, [.claude, .copilot])
        XCTAssertEqual(agentValue("aere.settings.agents.connectMessage", in: window),
                       "Open Terminal, type copilot and sign in there, then start a new chat.")
        XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.isEmpty)
    }
}
