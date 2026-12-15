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

    /// The page drawn between its two detections (a refresh does that) never shows half an answer: an agent Aere can set up
    /// said "install it, then press Check again" until the second one came back.
    ///
    /// Bug class: a row that flips from a wrong state to the right one.
    func testRowsWaitForBothDetections() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentServices.shared.connectors = FakeAgentConnector()
        AgentConnectFlow.autoConnect = false
        let launcher = setupLauncher()
        launcher.choiceList = [AgentPaneLauncher.installChoice(.antigravity, "Antigravity")]
        launcher.holdsChoices = true
        addTeardownBlock { MainActor.assumeIsolated { launcher.answerChoices() } }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let id = "aere.settings.agents.connectStatus.antigravity"
        let asked = await waitUntil(timeout: 5) { launcher.isAskedForChoices }
        XCTAssertTrue(asked)
        let section = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect", in: window) as? AgentsConnectSection)
        section.refresh()
        XCTAssertNotEqual(agentText(id, in: window), "Not on this Mac yet · install it, then press Check again")
        XCTAssertNotEqual(agentValue("aere.settings.agents.connectStatus.codex", in: window), "connected", "nothing is shown before both are in")
        launcher.answerChoices()
        let shown = await waitUntil(timeout: 5) { self.agentText(id, in: window) == "Not on this Mac yet" }
        XCTAssertTrue(shown, agentText(id, in: window) ?? "no text")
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
        XCTAssertEqual(agentText(id, in: window), "On this Mac · needs a one-time setup")
        XCTAssertTrue((agentValue("aere.settings.agents.connectMessage", in: window) ?? "").contains("didn't match"))
        let button = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect.claudeCode", in: window) as? NSButton)
        XCTAssertEqual(button.title, "Set it up")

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
            AgentConnectTargetStatus(target: $0, isInstalled: true, isConnected: $0 == .claudeCode || $0 == .codex)
        }
        let (second, _) = openAgentsSettings()
        _ = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.connect.antigravity", in: second) }
        await pause(0.6)
        XCTAssertEqual(connector.applied.count, 2, "nothing connects by itself while the switch is off")
        XCTAssertEqual(agentValue("aere.settings.agents.autoConnect", in: second), "off")
    }
    /// (Empty panel after Connect) Settings starts with its chosen tab focused, never a text field: the first text field
    /// in the key-view loop (Sites' "example.com" field) used to get the focus, and macOS AutoFill answered with an
    /// empty, blurred suggestions panel (SafariPlatformSupport's SPRoundedWindow) that showed once Connect changed the
    /// page. Pressing Connect leaves no new window, visible or not, and no AutoFill panel.
    func testConnectPressLeavesNoEmptyAutoFillPanel() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        _ = setupLauncher()
        AgentConnectFlow.autoConnect = false
        AereSettings.shared.defaults.set(true, forKey: "aere.agents.showMonitor")
        // macOS keeps a hidden AutoFill panel for the life of the app once any text field or web form had the focus,
        // which earlier tests in the same run do. So only panels made from here on count, plus any panel showing.
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        func autoFillPanels() -> [NSWindow] {
            NSApp.windows.filter { Bundle(for: type(of: $0)).bundlePath.hasSuffix("SafariPlatformSupport.framework") }
        }
        func newAutoFillPanels() -> [NSWindow] { autoFillPanels().filter { !before.contains(ObjectIdentifier($0)) } }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, tabs) = openAgentsSettings()
        XCTAssertFalse(window.firstResponder is NSText, "no text field focused on opening: \(String(describing: window.firstResponder))")
        XCTAssertTrue(window.firstResponder === tabs.selectedTabButton, "the chosen tab holds the focus")
        let id = "aere.settings.agents.connectStatus.claudeCode"
        _ = await waitUntil(timeout: 5) { self.agentValue(id, in: window) == "notConnected" }
        await pause(0.5)

        press("aere.settings.agents.connect.claudeCode", in: window)
        var sawPanel = false
        let connected = await waitUntil(timeout: 8) {
            if autoFillPanels().contains(where: \.isVisible) { sawPanel = true }
            return self.agentValue(id, in: window) == "connected"
        }
        XCTAssertTrue(connected, agentValue("aere.settings.agents.connectMessage", in: window) ?? "")
        for _ in 0..<20 {
            if autoFillPanels().contains(where: \.isVisible) { sawPanel = true }
            await pause(0.05)
        }
        XCTAssertFalse(sawPanel, "no AutoFill panel shows")
        XCTAssertTrue(newAutoFillPanels().isEmpty, "AutoFill never made its panel: \(newAutoFillPanels().map { "\($0.frame)" })")
        XCTAssertFalse(window.firstResponder is NSText, "still no text field focused after Connect")
        let stray = NSApp.windows.filter { $0.isVisible && !before.contains(ObjectIdentifier($0)) && $0 !== window }
        XCTAssertTrue(stray.isEmpty, "no window appears after Connect: \(stray.map { "\(type(of: $0)) \($0.frame) level \($0.level.rawValue)" })")

        // The real Settings window starts the same way.
        let controller = AereSettingsWindowController(nonIntrusive: true)
        controller.show(nonIntrusive: true)
        defer { controller.window?.orderOut(nil) }
        XCTAssertFalse(controller.window?.firstResponder is NSText,
                       "Settings window focus: \(String(describing: controller.window?.firstResponder))")
        XCTAssertTrue(controller.window?.firstResponder === controller.tabsView.selectedTabButton)
    }
}
