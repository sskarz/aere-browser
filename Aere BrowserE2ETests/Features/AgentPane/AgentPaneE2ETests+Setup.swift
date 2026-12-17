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

    /// (Agents redesign PR 2) An agent that isn't signed in: the chat says so in plain words and links to Settings ▸ AI
    /// Agents (the pane never signs anyone in), and the agent menu leaves it out until Settings is opened again.
    func testSignedOutAgentSaysToSignInFromSettings() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
        rig.launcher.signedOut = [.copilot]
        var opened = 0
        AgentPaneController.testOpensSettings = { opened += 1 }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.copilot, window: window)
        let failed = await waitUntil(timeout: 5) {
            if case .failed(let why) = panes.chat?.phase { return why.contains("Settings ▸ AI Agents") }
            return false
        }
        XCTAssertTrue(failed, "\(String(describing: panes.chat?.phase))")
        XCTAssertEqual(rig.launcher.signIns, [], "the pane never signs anyone in")
        XCTAssertNil(AgentSignInSheetController.current)
        XCTAssertTrue(paneTranscriptText(controller).contains("GitHub Copilot isn't signed in. Sign in from Settings ▸ AI Agents"),
                      paneTranscriptText(controller))
        let entry = try XCTUnwrap(panes.chat?.entries.last)
        XCTAssertTrue(AgentPaneSignInMemory.load().contains(.copilot))

        // Meanwhile it isn't offered as another agent to pick (the failed chat's own row stays, as "this chat").
        XCTAssertFalse(panes.readyChoices.contains { $0.kind == .copilot }, "a signed-out agent isn't offered")
        XCTAssertTrue(panes.readyChoices.contains { $0.kind == .claude })

        window.layoutIfNeeded()
        let link = try paneFind("aere.agentPane.notice.\(entry.id).settings", in: window)
        XCTAssertFalse(link.isHiddenOrHasHiddenAncestor)
        paneClick(link, in: window)
        XCTAssertEqual(opened, 1, "the link opens Settings ▸ AI Agents")
        XCTAssertTrue(AgentPaneSignInMemory.load().isEmpty, "(PR 2 review) never hidden for good: Settings clears it")

        // New Chat: the failed box goes; the agent used last that did start (Claude Code) is the default.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true && panes.chat?.choice.kind == .claude }
        XCTAssertEqual(panes.chat?.choice.kind, .claude)
        XCTAssertEqual(panes.chats.count, 1, "the failed empty chat closed")
    }

    /// (2026-12-16) Claude Code starts a chat while signed out and says "Authentication required" only when it gets a
    /// message: the same plain line and Settings link, and Settings offers Sign in… until it answers a message (a new chat
    /// that merely starts proves nothing).
    func testAgentThatTurnsOutSignedOutAtTheFirstMessageSaysToSignIn() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
        ]
        var opened = 0
        AgentPaneController.testOpensSettings = { opened += 1 }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        let ready = await waitUntil(timeout: 5) { panes.chat?.phase == .ready }
        XCTAssertTrue(ready, "\(String(describing: panes.chat?.phase))")
        let chat = try XCTUnwrap(panes.chat)
        chat.send("[signed-out] hello", context: [], contextNames: nil)
        let said = await waitUntil(timeout: 5) {
            chat.phase == .ready && self.paneTranscriptText(controller).contains("Claude Code isn't signed in. Sign in from Settings ▸ AI Agents")
        }
        XCTAssertTrue(said, paneTranscriptText(controller))
        XCTAssertFalse(paneTranscriptText(controller).contains("Authentication required"))
        XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.contains(.claude), "Settings offers its sign-in")
        let entry = try XCTUnwrap(chat.entries.last)
        window.layoutIfNeeded()
        paneClick(try paneFind("aere.agentPane.notice.\(entry.id).settings", in: window), in: window)
        XCTAssertEqual(opened, 1)

        AgentPaneSignInMemory.chatStarted(.claude)
        XCTAssertTrue(AgentPaneSignInMemory.signedOutInSettings.contains(.claude), "a chat that only started isn't proof")
        chat.send("hello", context: [], contextNames: nil)
        let cleared = await waitUntil(timeout: 5) { !AgentPaneSignInMemory.signedOutInSettings.contains(.claude) }
        XCTAssertTrue(cleared, "an answered message is")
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


}
