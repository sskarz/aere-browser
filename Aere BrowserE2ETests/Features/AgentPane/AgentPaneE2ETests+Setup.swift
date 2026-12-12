@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agent pane setup, beta 19) Settings said "Claude Code ✓ Connected" while the pane said "claude-agent-acp isn't
/// installed": connected means Claude Code can use Aere, the pane also needs Claude's chat adapter. Now the pane offers a
/// one-press setup that installs the adapter into Aere's own folder, the launcher finds that copy, and nothing in the pane
/// names a program people never heard of.
extension AgentPaneE2ETests {
    private func detection(_ found: [String: String]) -> AgentDetection {
        AgentDetection(programs: AgentDetector.programNames.map {
            AgentDetectedProgram(name: $0, path: found[$0], version: nil, versionTimedOut: false)
        }, loginPath: "/usr/bin:/bin", shellProblem: nil)
    }

    /// A private adapter folder for this test (never the real one), removed afterwards.
    private func adapterRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aere-adapter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        AgentAdapterInstaller.rootOverride = root
        addTeardownBlock {
            AgentAdapterInstaller.rootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    func testClaudeChoiceOffersSetupAndFindsAereInstalledAdapter() throws {
        let root = try adapterRoot()
        // Claude Code without the adapter: one press sets it up, in words people know.
        let needsSetup = AgentPaneLauncher.claudeChoice(detection(["claude": "/usr/local/bin/claude"]))
        XCTAssertFalse(needsSetup.isAvailable)
        XCTAssertTrue(needsSetup.needsSetup)
        XCTAssertFalse(needsSetup.unavailableReason?.contains("acp") ?? true, "no adapter name in the pane: \(needsSetup.unavailableReason ?? "")")
        // No Claude Code at all: nothing to set up.
        let missing = AgentPaneLauncher.claudeChoice(detection([:]))
        XCTAssertFalse(missing.isAvailable)
        XCTAssertFalse(missing.needsSetup)
        XCTAssertEqual(missing.unavailableReason, "Claude Code isn't on this Mac")
        // The adapter on PATH wins.
        let onPath = detection(["claude": "/usr/local/bin/claude", "claude-agent-acp": "/opt/homebrew/bin/claude-agent-acp"])
        XCTAssertTrue(AgentPaneLauncher.claudeChoice(onPath).isAvailable)
        XCTAssertEqual(AgentAdapterInstaller.claudeAdapterPath(onPath), "/opt/homebrew/bin/claude-agent-acp")

        // Aere's own copy (what Set up installs) makes Claude ready.
        let bin = root.appendingPathComponent("node_modules/.bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let adapter = bin.appendingPathComponent("claude-agent-acp")
        try "#!/bin/sh\nexit 0\n".write(to: adapter, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adapter.path)
        XCTAssertEqual(AgentAdapterInstaller.installedClaudeAdapter(), adapter.path)
        let ready = AgentPaneLauncher.claudeChoice(detection(["claude": "/usr/local/bin/claude"]))
        XCTAssertTrue(ready.isAvailable)
        XCTAssertFalse(ready.needsSetup)
    }

    func testAdapterInstallerReadsNodeVersionsAndNpmErrors() {
        XCTAssertEqual(AgentAdapterInstaller.nodeMajor("v22.11.0\n"), 22)
        XCTAssertEqual(AgentAdapterInstaller.nodeMajor("v18.2.1"), 18)
        XCTAssertNil(AgentAdapterInstaller.nodeMajor("node: command not found"))
        let npm = "npm warn deprecated x\nnpm error code E404\nnpm error 404 Not Found - GET https://registry.npmjs.org/x\nnpm error log\n"
        XCTAssertEqual(AgentAdapterInstaller.summarize(npm), "npm error code E404 npm error 404 Not Found - GET https://registry.npmjs.org/x")
        XCTAssertEqual(AgentAdapterInstaller.summarize(""), "npm stopped without saying why.")
        XCTAssertTrue(AgentAdapterInstaller.Failure.noNode.errorDescription?.contains("Node.js 22") ?? false)
    }

    func testAdapterInstallWithoutNodeSaysSoInOneSentence() async throws {
        _ = try adapterRoot()
        do {
            _ = try await AgentAdapterInstaller.installClaude(loginPath: "/nonexistent-folder")
            XCTFail("no node on that PATH")
        } catch let failure as AgentAdapterInstaller.Failure {
            XCTAssertEqual(failure, .noNode)
        }
    }

    func testPaneSetsClaudeUpWithOnePressThenStartsTheChat() async throws {
        let rig = paneRig()
        rig.launcher.choiceList[0] = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                                          unavailableReason: "Press to finish setting up (one time, about a minute)",
                                                          models: [], needsSetup: true)
        rig.launcher.setUpDelay = 0.3
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let claude = try XCTUnwrap(try paneFind("aere.agentPane.agent.claude", in: window) as? ScribbleNSButton)
        XCTAssertTrue(claude.isEnabled, "a setup choice can be pressed")
        XCTAssertEqual(claude.accessibilityValue() as? String, "needsSetup")
        await paneSnapshot(window, "agent-pane-setup")

        paneClick(claude, in: window)
        let working = await waitUntil(timeout: 2) { controller.agentPaneController.settingUp == .claude }
        XCTAssertTrue(working)
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.claude", in: window) as? NSTextField)
        XCTAssertTrue(reason.stringValue.hasPrefix("Setting up Claude Code"), reason.stringValue)
        XCTAssertFalse(claude.isEnabled, "no second press while it runs")

        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready, "the chat starts right after setup")
        XCTAssertEqual(rig.launcher.setUps, [.claude])
        XCTAssertEqual(rig.launcher.clients.map(\.kind), [.claude])
    }

    func testPaneSetupFailureStaysUnderTheButtonAndCanBeRetried() async throws {
        let rig = paneRig()
        rig.launcher.choiceList[0] = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                                          unavailableReason: "Press to finish setting up", models: [], needsSetup: true)
        rig.launcher.setUpError = AgentAdapterInstaller.Failure.noNode
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let claude = try XCTUnwrap(try paneFind("aere.agentPane.agent.claude", in: window) as? ScribbleNSButton)
        paneClick(claude, in: window)
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.claude", in: window) as? NSTextField)
        let failed = await waitUntil(timeout: 5) { reason.stringValue.contains("Node.js 22") }
        XCTAssertTrue(failed, reason.stringValue)
        XCTAssertNil(controller.agentPaneController.chat, "no chat after a failed setup")
        XCTAssertTrue(claude.isEnabled, "the button can be pressed again")

        rig.launcher.setUpError = nil
        paneClick(claude, in: window)
        let ready = await waitUntil(timeout: 5) { controller.agentPaneController.chat?.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual(rig.launcher.setUps, [.claude, .claude])
    }
}
