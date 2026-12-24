import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Agents redesign, PR 1) Settings ▸ AI Agents reads as four blocks: Your agents · Your own keys · What agents can do ·
/// More (folded). The fold is remembered across launches, its sections stay out of the view tree while folded, OpenCode's
/// row counts the services of "Your own keys", and the page holds no Developer tools, no programs list and no Cursor.
extension AgentSettingsE2ETests {
    func testFourBlocksInOrderWithMoreFoldedAndRemembered() async throws {
        let storage = UUID()
        relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentServices.shared.connectors = FakeAgentConnector()
        AgentConnectFlow.autoConnect = false
        AgentCredentials.shared.resetForTests()
        let checks = AgentServiceCheckFixture(server: fixtureServer)
        checks.install(ollamaRunning: false)
        AereSettings.shared.defaults.removeObject(forKey: AgentsSettingsPageView.showAdvancedKey)
        AereSettings.shared.setAgentsEnabled(true)
        let (window, tabs) = openAgentsSettingsAsIs()
        let page = try page(in: window)

        ProjectAnswers.resetForTests()
        addTeardownBlock { MainActor.assumeIsolated { ProjectAnswers.resetForTests() } }
        try scenario("the person lets their projects answer each other") {
            let answers = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.projectAnswers", in: window) as? ScribbleToggle)
            XCTAssertFalse(answers.isOn)
            answers.performClick(nil)
            XCTAssertTrue(ProjectAnswers.isAllowed)
            XCTAssertTrue(answers.isOn)
            answers.performClick(nil)
            XCTAssertFalse(ProjectAnswers.isAllowed)
        }

        try scenario("the four blocks, top to bottom, with their titles and words") {
            let blocks = ["connect", "keys", "permissions", "moreToggle"].map { "aere.settings.agents.\($0)" }
            var lastY: CGFloat = -1
            for id in blocks {
                let view = try XCTUnwrap(driver.findView(identifier: id, in: window), id)
                let y = page.convert(view.bounds, from: view).minY
                XCTAssertGreaterThan(y, lastY, "\(id) comes after the block above it")
                lastY = y
            }
            XCTAssertEqual(agentText("aere.settings.agents.connectSubtitle", in: window), "New chats start with the one you used last")
            XCTAssertEqual((driver.findView(identifier: "aere.settings.agents.keys", in: window) as? AgentKeysSectionView)?.headerLabel.stringValue,
                           "Your own keys")
            XCTAssertEqual(agentText("aere.settings.agents.permissions", in: window), "What agents can do")
            XCTAssertEqual((driver.findView(identifier: "aere.settings.agents.moreToggle", in: window) as? NSButton)?.title, "Show")
            // Inside "What agents can do": Browse with Aere first, then the switches.
            let order = ["permissions", "browse", "monitor", "profile", "pane"].map { "aere.settings.agents.\($0)" }
            lastY = -1
            for id in order {
                let view = try XCTUnwrap(driver.findView(identifier: id, in: window), id)
                let y = page.convert(view.bounds, from: view).minY
                XCTAssertGreaterThan(y, lastY, id)
                lastY = y
            }
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.console", in: window), "No Developer tools")
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.installed", in: window), "No programs list")
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.connectStatus.cursor", in: window), "No Cursor")
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.advancedToggle", in: window))
        }

        await scenario("More is folded by default and its sections are out of the view tree") {
            XCTAssertEqual(agentValue("aere.settings.agents.moreToggle", in: window), "hidden")
            for section in [page.autoConnect, page.activeSessions, page.audit, page.allowedClients, page.runLimit] as [NSView] {
                XCTAssertNil(section.window, "\(section.identifier?.rawValue ?? "?") is out of the tree while folded")
            }
            // "Browse with Aere": its button unfolds the sites list (no sites yet: "0 sites ›").
            let sitesButton = self.driver.findView(identifier: "aere.settings.agents.sitesToggle", in: window) as? NSButton
            XCTAssertEqual(self.agentValue("aere.settings.agents.sitesToggle", in: window), "hidden")
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.settings.agents.sitesToggle", in: window))
            XCTAssertEqual(self.agentValue("aere.settings.agents.sitesToggle", in: window), "shown")
            XCTAssertEqual(sitesButton?.title, "Hide sites")
            XCTAssertTrue(self.isShown("aere.settings.agents.sites", in: window))
            XCTAssertTrue(self.driver.pressElement(identifier: "aere.settings.agents.sitesToggle", in: window))
            XCTAssertFalse(self.isShown("aere.settings.agents.sites", in: window))
            XCTAssertTrue(sitesButton?.title.hasSuffix("›") ?? false, sitesButton?.title ?? "nil")
        }

        await scenario("OpenCode's row counts the services added in Your own keys") {
            let none = await waitUntil(timeout: 5) {
                page.connect.readyLine(.opencode) == "✓ Ready · uses the keys below — none added yet"
            }
            XCTAssertTrue(none, page.connect.readyLine(.opencode))
            let target = try? XCTUnwrap(AgentCredentials.shared.target())
            if let target {
                _ = await AgentCredentials.shared.addKey(AgentServiceCheckFixture.anthropicKey, service: .anthropic, profileID: target.id)
                _ = await AgentCredentials.shared.addKey(AgentServiceCheckFixture.openAIKey, service: .openai, profileID: target.id)
            }
            page.keys.reload()
            let two = await waitUntil(timeout: 5) { page.connect.readyLine(.opencode) == "✓ Ready · uses the keys below — 2 services" }
            XCTAssertTrue(two, page.connect.readyLine(.opencode))
            tabs.layoutSubtreeIfNeeded()
            await pause(0.3)
            saveSnapshot(window: window, "agents-redesign-pr1-page-light")
        }

        await scenario("unfolding More shows its five parts, and the choice is remembered across a relaunch") {
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.moreToggle", in: window))
            XCTAssertEqual(agentValue("aere.settings.agents.moreToggle", in: window), "shown")
            XCTAssertEqual((driver.findView(identifier: "aere.settings.agents.moreToggle", in: window) as? NSButton)?.title, "Hide")
            for id in ["autoConnect", "activeSessions", "audit", "allowedClients", "runLimit"] {
                XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.\(id)", in: window), id)
            }
            XCTAssertTrue(AereSettings.shared.defaults.bool(forKey: AgentsSettingsPageView.showAdvancedKey))
            closeUIWindows()
            relaunchSession(storageID: storage, arguments: ["-AppleInterfaceStyle", "Light"])
            AereSettings.shared.setAgentsEnabled(true)
            let (again, _) = openAgentsSettingsAsIs(dark: true)
            XCTAssertEqual(agentValue("aere.settings.agents.moreToggle", in: again), "shown", "remembered")
            XCTAssertNotNil(driver.findView(identifier: "aere.settings.agents.audit", in: again))
            await pause(0.3)
            saveSnapshot(window: again, "agents-redesign-pr1-page-dark")
            XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.moreToggle", in: again))
            XCTAssertNil(driver.findView(identifier: "aere.settings.agents.audit", in: again), "folded again")
            XCTAssertFalse(AereSettings.shared.defaults.bool(forKey: AgentsSettingsPageView.showAdvancedKey))
        }
        AgentCredentials.shared.resetForTests()
    }

    /// (PR 91 review) Keys Aere once gave Cursor are dropped at launch (no row is left to disconnect them); others stay.
    /// Antigravity, when Aere can install it, offers "Set it up" like every other agent that isn't here, even when its
    /// presence came from the connector.
    func testRetiredCursorKeysAreDroppedAndAntigravityCanBeSetUp() {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let tokens = AgentClientTokens.shared
        let cursor = tokens.register(token: AgentClientTokens.newToken(), name: "Cursor", target: "cursor", via: "mcp")
        let codex = tokens.register(token: AgentClientTokens.newToken(), name: "Codex", target: "codex", via: "mcp")
        XCTAssertEqual(tokens.revokeRetiredTargets(), 1)
        XCTAssertFalse(tokens.entries.contains { $0.clientID == cursor.clientID }, "Cursor's key is no longer trusted")
        XCTAssertTrue(tokens.entries.contains { $0.clientID == codex.clientID }, "other keys stay")
        XCTAssertEqual(tokens.revokeRetiredTargets(), 0, "idempotent")
        tokens.revoke(clientID: codex.clientID)

        let merged = AereAgentRoster.merge(
            choices: [AgentPaneLauncher.installChoice(.antigravity, "Antigravity")],
            statuses: [AgentConnectTargetStatus(target: .antigravity, isInstalled: false, isConnected: false)],
            trustsChoices: false)
        let antigravity = merged.first { $0.agent == .antigravity }?.state
        XCTAssertEqual(antigravity?.presence, .notOnMac)
        XCTAssertEqual(antigravity?.canInstall, true)
    }

    /// Opens Settings ▸ AI Agents without touching the remembered fold (the usual helper sets it).
    private func openAgentsSettingsAsIs(dark: Bool = false) -> (NSWindow, AereSettingsTabsView) {
        AereSettings.shared.setSelectedSettingsTab("agents")
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.defaultSize))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        uiWindows.append(window)
        return (window, view)
    }
}
