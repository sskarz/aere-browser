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
    // MARK: Node.js and installs (beta 20)

    /// Antigravity isn't on this Mac: one press installs it with plain progress under the button; then anything still
    /// left is said in one sentence.
    func testPaneInstallsAMissingAgentWithProgressThenSaysWhatIsLeft() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
        ]
        rig.launcher.choiceAfterSetUp[.antigravity] = AgentPaneAgentChoice(kind: .antigravity, displayName: "Antigravity", isAvailable: false,
                                                                          unavailableReason: "Sign in to your Google account first", models: [])
        rig.launcher.setUpDelay = 0.9
        rig.launcher.progressLines = ["Downloading Antigravity… 40%", "Unpacking Antigravity…"]
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 2 }
        let antigravity = try XCTUnwrap(try paneFind("aere.agentPane.agent.antigravity", in: window) as? ScribbleNSButton)
        XCTAssertTrue(antigravity.isEnabled, "a missing agent can be pressed to install it")
        XCTAssertEqual(antigravity.accessibilityValue() as? String, "needsSetup")
        let reason = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.antigravity", in: window) as? NSTextField)
        XCTAssertTrue(reason.stringValue.contains("Not on this Mac yet"), reason.stringValue)
        await paneSnapshot(window, "agent-pane-install-offer")

        paneClick(antigravity, in: window)
        let downloading = await waitUntil(timeout: 3) { reason.stringValue.hasPrefix("Downloading Antigravity") }
        XCTAssertTrue(downloading, reason.stringValue)
        await paneSnapshot(window, "agent-pane-install-progress")
        let installing = await waitUntil(timeout: 3) { reason.stringValue.hasPrefix("Unpacking Antigravity") }
        XCTAssertTrue(installing, reason.stringValue)

        // After setup the chooser rows are built again from the new list: look the note up afresh.
        func note() -> String {
            (driver.findView(identifier: "aere.agentPane.agentReason.antigravity", in: window) as? NSTextField)?.stringValue ?? ""
        }
        let left = await waitUntil(timeout: 5) { note().contains("is installed") }
        XCTAssertTrue(left, note())
        XCTAssertTrue(note().contains("Google account"), note())
        XCTAssertNil(controller.agentPaneController.chat, "no chat while something is still missing")
        XCTAssertEqual(rig.launcher.setUps, [.antigravity])
    }

    /// An agent Aere installed that isn't signed in: the pane opens its sign-in in Terminal and says so.
    func testSignedOutAgentOpensItsSignIn() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
        rig.launcher.signedOut = [.copilot]
        rig.launcher.signInOpens = true
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 3) { pane.chooserButtons.count == 1 }
        let copilot = try XCTUnwrap(try paneFind("aere.agentPane.agent.copilot", in: window) as? ScribbleNSButton)
        paneClick(copilot, in: window)
        let failed = await waitUntil(timeout: 5) {
            if case .failed(let why) = controller.agentPaneController.chat?.phase { return why.contains("Terminal") }
            return false
        }
        XCTAssertTrue(failed, "\(String(describing: controller.agentPaneController.chat?.phase))")
        XCTAssertEqual(rig.launcher.signIns, [.copilot])

        // The person's own copy (nothing for Aere to open) keeps the agent's own words.
        rig.launcher.signInOpens = false
        controller.agentPaneController.endChat()
        controller.agentPaneController.startChat(rig.launcher.choiceList[0])
        let own = await waitUntil(timeout: 5) {
            if case .failed(let why) = controller.agentPaneController.chat?.phase { return why.contains("/login") }
            return false
        }
        XCTAssertTrue(own)
    }

    /// Finishing onboarding with agents on finishes the setup of agents already on the Mac, never installs new ones.
    func testOnboardingSetsUpAgentsAlreadyHereOnly() async throws {
        let rig = paneRig(agentsOn: false)
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false,
                                 unavailableReason: "Press to finish setting up", models: [], needsSetup: true),
            AgentPaneLauncher.installChoice(.copilot, "GitHub Copilot"),
        ]
        let settingsWasShown = AereAppController.shared.settingsController?.window?.isVisible ?? false
        let row = AgentsOnboardingRow.makeRow()
        row.toggle.isOn = true
        row.onboardingDidFinish(completed: true)
        XCTAssertEqual(AereAppController.shared.settingsController?.window?.isVisible ?? false, settingsWasShown,
                       "Settings doesn't open at the end: the tour's own agents step connected them")
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        await row.setUpTask?.value
        XCTAssertEqual(rig.launcher.setUps, [.claude], "Claude Code's missing part only; Copilot isn't installed unasked")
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
