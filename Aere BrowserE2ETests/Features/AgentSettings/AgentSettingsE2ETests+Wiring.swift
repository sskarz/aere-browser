@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4, wiring) The Core pieces Settings ▸ Agents is now wired to: the real `OnboardingExtraRow` in the
/// Customize step, `AgentProfileHooks.profileWasDeleted` through `Workspace.deleteProfile`, the grant editor's refusals
/// and the audit "Clear all". Nothing touches the real Keychain, providers or agents' config folders.
extension AgentSettingsE2ETests {
    /// The real Customize panel carries the Agents row under the preview, at the preview column's width and inside the
    /// panel; finishing with the toggle on turns Agents on (Settings doesn't open since 2026-12-12); off or skipped changes
    /// nothing.
    ///
    /// Guards: #1511.
    func testOnboardingRowInRealCustomizePanel() async throws {
        XCTAssertTrue(AgentSettingsFeature.isInstalled)
        XCTAssertEqual(OnboardingCustomizePanel.extraRowFactories.count, 1, "Registered once at launch")

        // Finished with the toggle on.
        var controller = try launchOnboarding(scene: "customize")
        settle(controller)
        var panel = controller.customizePanel
        panel.layoutSubtreeIfNeeded()
        let row = try XCTUnwrap(panel.extraRows.compactMap { $0 as? AgentsOnboardingRow }.first)
        XCTAssertTrue(row.view.superview === panel)
        XCTAssertEqual(row.view.frame.minX, panel.preview.frame.minX, "In the preview's column")
        XCTAssertGreaterThanOrEqual(row.view.frame.minY, panel.preview.frame.maxY + 12, "Under the preview")
        XCTAssertLessThanOrEqual(row.view.frame.maxY, panel.bounds.height, "Inside the panel")
        XCTAssertLessThanOrEqual(panel.defaultBrowserNote.frame.maxY, panel.bounds.height, "The form still fits")
        XCTAssertGreaterThanOrEqual(row.view.frame.height, row.height(forWidth: row.view.frame.width) - 0.5)
        let rowView = try XCTUnwrap(row.view as? AgentsOnboardingRowView)
        XCTAssertLessThanOrEqual(rowView.note.frame.maxY, row.view.bounds.height + 0.5, "The note fits in the row")
        XCTAssertLessThanOrEqual(rowView.note.frame.maxX, row.view.bounds.width + 0.5)
        print("AGENT-METRIC onboarding-agents-row width=\(row.view.frame.width) height=\(row.view.frame.height) bottom=\(row.view.frame.maxY) panel=\(panel.bounds.height)")
        let window = try onboardingWindow(controller)
        XCTAssertEqual(agentValue("aere.onboarding.agentsToggle", in: window), "off", "Off by default")
        press("aere.onboarding.agentsToggle", in: window)
        XCTAssertEqual(agentValue("aere.onboarding.agentsToggle", in: window), "on")
        XCTAssertFalse(AereSettings.shared.agentsEnabled, "Nothing happens before the tour ends")
        controller.finish(.finished)
        _ = try await completeExit(controller)
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        XCTAssertNotEqual(AereSettings.shared.selectedSettingsTab, "agents", "(2026-12-12) Settings doesn't open at the end")
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "No Settings window")

        // Off: nothing changes.
        AereSettings.shared.setAgentsEnabled(false)
        AereSettings.shared.setSelectedSettingsTab("general")
        controller = try launchOnboarding(scene: "customize")
        settle(controller)
        panel = controller.customizePanel
        XCTAssertNotNil(panel.extraRows.first { $0 is AgentsOnboardingRow })
        controller.finish(.finished)
        _ = try await completeExit(controller)
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        XCTAssertNotEqual(AereSettings.shared.selectedSettingsTab, "agents")
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "No Settings window")

        // Skipped with the toggle on: nothing changes either.
        controller = try launchOnboarding(scene: "customize")
        settle(controller)
        press("aere.onboarding.agentsToggle", in: try onboardingWindow(controller))
        controller.skip()
        _ = try await completeExit(controller)
        XCTAssertFalse(AereSettings.shared.agentsEnabled)
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "No Settings window")
    }

    /// A replay (existing user, browser window already open) turns Agents on the same way, without a second window.
    ///
    /// Guards: #1511.
    func testOnboardingRowOnReplay() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let browser = try XCTUnwrap(AereAppController.shared.browserControllers.last)
        let windows = AereAppController.shared.browserControllers.count
        let controller = try XCTUnwrap(AereAppController.shared.presentOnboarding(replay: true, startAt: .customize), "Replay did not open")
        settle(controller)
        XCTAssertTrue(controller.isReplay)
        press("aere.onboarding.agentsToggle", in: try onboardingWindow(controller))
        controller.finish(.finished)
        controller.advance(by: OnboardingTimeline.exitDuration + 0.1)
        let closed = await waitUntilAsync(timeout: 5) { self.onboarding == nil }
        XCTAssertTrue(closed)
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "no Settings window either")
        XCTAssertEqual(AereAppController.shared.browserControllers.count, windows, "A replay opens no extra browser window")
        XCTAssertTrue(AereAppController.shared.browserControllers.contains { $0 === browser })
    }

    /// (2026-12-12) With "Use your coding agents in Aere" on, the tour has its own agents step after Customize (9 scenes;
    /// 8 with it off): the agents found on this Mac with their logos, "Connect every agent" picked by default, "Let me
    /// pick" to choose; Next connects the picked ones, then moves on.
    func testOnboardingAgentsStepConnectsThePickedAgents() async throws {
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode || $0 == .codex || $0 == .antigravity, isConnected: false)
        }
        AgentServices.shared.connectors = connector
        let controller = try launchOnboarding(scene: "customize")
        settle(controller)
        let window = try onboardingWindow(controller)
        XCTAssertNotNil(controller.agentsStep, "the feature registered the step")
        XCTAssertEqual(controller.tourScenes.count, 8, "off: no agents step")
        press("aere.onboarding.agentsToggle", in: window)
        XCTAssertTrue(controller.includesAgentsStep)
        XCTAssertEqual(controller.tourScenes.count, 9)
        XCTAssertEqual(driver.findView(identifier: "aere.onboarding.progress", in: window)?.accessibilityValue() as? String, "7 of 9")

        press("aere.onboarding.nextButton", in: window)
        XCTAssertEqual(controller.timeline.scene, .agents)
        settle(controller)
        let rows = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.onboarding.agents.row.codex", in: window) != nil }
        XCTAssertTrue(rows)
        settle(controller)
        XCTAssertFalse(try XCTUnwrap(driver.findView(identifier: "aere.onboarding.agents", in: window)).isHiddenOrHasHiddenAncestor)
        XCTAssertNil(driver.findView(identifier: "aere.onboarding.agents.row.cursor", in: window), "Cursor is gone")
        XCTAssertEqual(agentValue("aere.onboarding.agents.mode.all", in: window), "selected")
        XCTAssertEqual(driver.findView(identifier: "aere.onboarding.progress", in: window)?.accessibilityValue() as? String, "8 of 9")
        saveSnapshot(window: window, "onboarding-agents-step")

        // Let me pick: leave Antigravity out.
        press("aere.onboarding.agents.mode.pick", in: window)
        XCTAssertEqual(agentValue("aere.onboarding.agents.mode.pick", in: window), "selected")
        press("aere.onboarding.agents.use.antigravity", in: window)
        saveSnapshot(window: window, "onboarding-agents-step-pick")
        press("aere.onboarding.nextButton", in: window)
        let moved = await waitUntil(timeout: 8) { controller.timeline.scene == .done }
        XCTAssertTrue(moved)
        XCTAssertEqual(Set(connector.applied.map(\.target)), [.claudeCode, .codex])
        XCTAssertFalse(AgentConnectFlow.autoConnect, "Let me pick turns automatic connecting off")
        controller.finish(.finished)
        _ = try await completeExit(controller)
        XCTAssertTrue(AereSettings.shared.agentsEnabled)
        XCTAssertTrue(!(AereAppController.shared.settingsController?.window?.isVisible ?? false), "Settings doesn't open after the agents step")
        AgentConnectFlow.autoConnect = true
    }

    /// (2026-12-13, play-test) Codex's config folder is here but its program isn't: the agents step lists Codex once, in
    /// the "Not on this Mac" line, never also as a "Found on this Mac" row above it. Rows and that line both come from the
    /// roster's merged state, as in Settings and the Agent pane; an agent on this Mac with no config folder yet still gets
    /// its row.
    func testOnboardingAgentsStepListsEachAgentOnce() async throws {
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .codex, isConnected: false)
        }
        AgentServices.shared.connectors = connector
        AgentPaneServices.testChoicesOverride = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.codex, "Codex"),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
            AgentPaneLauncher.installChoice(.copilot, "GitHub Copilot"),
        ]
        defer { AgentPaneServices.testChoicesOverride = nil }
        let controller = try launchOnboarding(scene: "customize")
        settle(controller)
        let window = try onboardingWindow(controller)
        press("aere.onboarding.agentsToggle", in: window)
        press("aere.onboarding.nextButton", in: window)
        XCTAssertEqual(controller.timeline.scene, .agents)
        let loaded = await waitUntil(timeout: 5) { !(self.agentText("aere.onboarding.agents.missing", in: window) ?? "").isEmpty }
        XCTAssertTrue(loaded)
        settle(controller)
        let missing = try XCTUnwrap(agentText("aere.onboarding.agents.missing", in: window))
        XCTAssertEqual(missing, "Not on this Mac: Codex, Antigravity, GitHub Copilot. You can set them up later in Settings ▸ AI Agents.")
        XCTAssertFalse(missing.contains("Cursor"), "Cursor is gone from onboarding")
        XCTAssertNil(driver.findView(identifier: "aere.onboarding.agents.row.codex", in: window), "Codex isn't both missing and found")
        XCTAssertNotNil(driver.findView(identifier: "aere.onboarding.agents.row.claudeCode", in: window),
                        "Claude Code is on this Mac (no config folder yet): it still gets its row")
        for agent in AereAgent.allCases {
            let inRow = agent.connectTarget.map { driver.findView(identifier: "aere.onboarding.agents.row.\($0.rawValue)", in: window) != nil } ?? false
            let inLine = missing.contains(agent.displayName)
            XCTAssertFalse(inRow && inLine, "\(agent.displayName) is shown once")
        }
        XCTAssertEqual(AereAgentRoster.lastSeen?.first { $0.agent == .codex }?.state.presence, .notOnMac, "the same state the other lists read")
        controller.skip()
        _ = try await completeExit(controller)
    }

    /// Deleting a real profile removes its agent accounts and leaves another profile's alone.
    ///
    /// Guards: #1512.
    func testDeletingProfileRemovesItsAgentAccounts() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        XCTAssertNotNil(AgentProfileHooks.profileWasDeleted, "install() registered the hook")
        AgentCredentials.shared.resetForTests()
        let workspace = try XCTUnwrap(AereAppController.shared.workspace)
        let (doomed, _) = try workspace.createProfileWithSpace(name: "Doomed")
        let (kept, _) = try workspace.createProfileWithSpace(name: "Kept")
        let store = AgentCredentials.shared.store
        for profile in [doomed.id, kept.id] {
            let saved = await store.save(AgentCredential(secret: "sk-test-1234567890abcd"), provider: .openai, account: "default", profileID: profile)
            XCTAssertTrue(saved)
        }
        var finished = false
        try workspace.deleteProfile(doomed.id) { _ in finished = true }
        let done = await waitUntil(timeout: 10) { finished }
        XCTAssertTrue(done)
        var left = -1
        for _ in 0..<100 {
            left = await store.accounts(profileID: doomed.id).count
            if left == 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(left, 0, "The deleted profile's agent accounts are gone")
        let remaining = await store.accounts(profileID: kept.id)
        XCTAssertEqual(remaining.count, 1, "Another profile's accounts stay")
        AgentCredentials.shared.resetForTests()
    }

    /// A refused edit (`AgentError` from `setStoredGrant`) shows its message inline; nothing is added.
    ///
    /// Guards: #1510.
    func testRefusedGrantShowsItsMessage() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let source = FakeGrantsSource()
        source.setError = AgentError(code: .blocked, message: "Banking sites can't be added.", nextStep: "Pick another site.")
        source.install()
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let field = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.grantAddField", in: window) as? NSTextField)
        field.stringValue = "bank.example"
        press("aere.settings.agents.grantAdd", in: window)
        let shown = await waitUntil(timeout: 5) { self.bannerMessage("aere.settings.agents.grantAddProblem", in: window) != nil }
        XCTAssertTrue(shown)
        XCTAssertEqual(bannerMessage("aere.settings.agents.grantAddProblem", in: window), "Banking sites can't be added. Pick another site.")
        XCTAssertTrue(source.added.isEmpty)
        XCTAssertTrue(source.stored.isEmpty)
    }
}
