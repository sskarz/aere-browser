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

    /// (Agent setup, beta 20) Not fully set up: the page sets it up by itself, no press, with its progress in plain words.
    func testConnectedClaudeWithoutChatAdapterIsSetUpWithoutAPress() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode || $0 == .codex, isConnected: $0 == .claudeCode || $0 == .codex)
        }
        AgentServices.shared.connectors = connector
        let launcher = setupLauncher()
        launcher.setUpDelay = 0.6
        launcher.progressLines = ["Downloading Node.js, which it runs on… 40%"]
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let id = "aere.settings.agents.connectStatus.claudeCode"
        let working = await waitUntil(timeout: 5) { self.agentText(id, in: window) == "Setting up…" }
        XCTAssertTrue(working, "value: \(agentValue(id, in: window) ?? "nil")")
        let progress = await waitUntil(timeout: 3) {
            (self.agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("Downloading Node.js")
        }
        XCTAssertTrue(progress, agentValue("aere.settings.agents.connectMessage", in: window) ?? "")
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.codex", in: window), "connected", "Codex chats without setup")
        saveSnapshot(window: window, "agent-settings-auto-setup")

        let done = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "connected" }
        XCTAssertTrue(done)
        XCTAssertEqual(launcher.setUps, [.claude], "set up once, by itself")
        XCTAssertTrue(connector.applied.isEmpty, "setting up doesn't reconnect the agent")
        XCTAssertFalse(isShown("aere.settings.agents.connect.claudeCode", in: window))
        XCTAssertTrue((agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("Claude Code is ready"))
    }

    /// A setup that failed by itself leaves "chat needs setup" and a Set up button that tries again.
    func testAutomaticSetupFailureLeavesSetUpForARetry() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode, isConnected: $0 == .claudeCode)
        }
        AgentServices.shared.connectors = connector
        let launcher = setupLauncher()
        launcher.setUpError = AgentNodeRuntime.Failure.checksumMismatch
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let id = "aere.settings.agents.connectStatus.claudeCode"
        let flagged = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "connectedNeedsSetup" && launcher.setUps.count == 1 }
        XCTAssertTrue(flagged, "value: \(agentValue(id, in: window) ?? "nil")")
        XCTAssertEqual(agentText(id, in: window), "✓ Connected · chat needs setup")
        XCTAssertTrue((agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("didn't match"))
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect.claudeCode", in: window) as? NSButton)
        XCTAssertEqual(button.title, "Set up")

        launcher.setUpError = nil
        press("aere.settings.agents.connect.claudeCode", in: window)
        let done = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "connected" }
        XCTAssertTrue(done)
        XCTAssertEqual(launcher.setUps, [.claude, .claude])
    }

    func testConnectingClaudeAlsoSetsUpItsChatAndAFailureSaysWhy() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        let launcher = setupLauncher()
        launcher.setUpError = AgentAdapterInstaller.Failure.noNode
        AgentConnectFlow.autoConnect = false   // presses Connect itself (automatic connecting has its own test)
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

    /// (2026-12-12) "Connect agents automatically" (on by default): every agent found on this Mac that isn't connected yet
    /// is connected without a press, one at a time, once per launch; switched off, nothing connects by itself. Connecting
    /// opens no window of any kind (a demo showed an empty floating panel over Settings after Connect).
    func testAutoConnectConnectsFoundAgentsOnceAndOpensNoWindow() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode || $0 == .codex, isConnected: false)
        }
        AgentServices.shared.connectors = connector
        let launcher = setupLauncher()
        XCTAssertTrue(AgentConnectFlow.autoConnect, "on by default")
        let before = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        AereSettings.shared.setAgentsEnabled(true)
        let (window, page) = openAgentsSettings()
        XCTAssertTrue(isShown("aere.settings.agents.autoConnect", in: window))
        let both = await waitUntil(timeout: 8) {
            self.agentValue("aere.settings.agents.connectStatus.claudeCode", in: window) == "connected"
                && self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "connected"
        }
        XCTAssertTrue(both, "applied: \(connector.applied.map(\.target))")
        XCTAssertEqual(Set(connector.applied.map(\.target)), [.claudeCode, .codex])
        XCTAssertEqual(connector.applied.count, 2, "each once")
        XCTAssertEqual(launcher.setUps, [.claude], "Claude Code's chat set up in the same go")
        await pause(0.8)
        let stray = NSApp.windows.filter { $0.isVisible && !before.contains(ObjectIdentifier($0)) && $0 !== window }
        XCTAssertTrue(stray.isEmpty, "no window appears after connecting: \(stray.map { "\(type(of: $0)) \($0.identifier?.rawValue ?? "-") \($0.frame)" })")
        saveSnapshot(window: window, "agent-settings-auto-connect")
        _ = page

        // Off: a new agent found later isn't connected by itself.
        closeUIWindows()
        AgentConnectFlow.resetForTests()
        AgentConnectFlow.autoConnect = false
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 != .cursor, isConnected: $0 == .claudeCode || $0 == .codex)
        }
        let (second, _) = openAgentsSettings()
        _ = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.connect.antigravity", in: second) }
        await pause(0.6)
        XCTAssertEqual(connector.applied.count, 2, "nothing connects by itself while the switch is off")
        XCTAssertEqual(agentValue("aere.settings.agents.autoConnect", in: second), "off")
    }
}
