@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (2026-12-13, agent lists) Sanskar's report: Settings ▸ AI Agents ▸ "Your agents" listed Cursor but not GitHub Copilot,
/// the Agent pane's chooser listed GitHub Copilot but not Cursor. Both now read one roster (`AereAgent`,
/// `AereAgentRoster.merge`): the same agents, order, names, logos and states, and plain words where an agent can't do
/// something in one place. Snapshots: `agent-lists-{settings,pane}-{light,dark}.png`.
///
/// Guards: #1940, #1941.
extension AgentPaneE2ETests {
    /// The chat detection: Claude Code and Codex ready, Antigravity, GitHub Copilot and OpenCode not on this Mac (one press
    /// installs).
    private func listChoices() -> [AgentPaneAgentChoice] {
        [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
            AgentPaneLauncher.installChoice(.copilot, "GitHub Copilot"),
            AgentPaneLauncher.installChoice(.opencode, "OpenCode"),
        ]
    }

    /// The connector: Claude Code connected, Codex here but not connected, Antigravity not here, Cursor connected.
    private func listConnector() -> FakeAgentConnector {
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map { target in
            switch target {
            case .claudeCode, .cursor: AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: true)
            case .codex: AgentConnectTargetStatus(target: target, isInstalled: true, isConnected: false)
            default: AgentConnectTargetStatus(target: target, isInstalled: false, isConnected: false)
            }
        }
        connector.skillsPresent = Set(AgentConnectTarget.allCases)
        let saved = AgentServices.shared.connectors
        AgentServices.shared.connectors = connector
        AgentConnectFlow.autoConnect = false
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentServices.shared.connectors = saved
                AgentSettingsHooks.resetForTests()
            }
        }
        return connector
    }

    /// Settings ▸ AI Agents in its own window (the real tabs view), behind other windows.
    private func listSettingsWindow() -> (NSWindow, AgentsConnectSection)? {
        AereSettings.shared.setSelectedSettingsTab("agents")
        let view = AereSettingsTabsView(frame: NSRect(origin: .zero, size: AereSettingsTabsView.size(for: "agents")))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = view
        window.orderBack(nil)
        view.layoutSubtreeIfNeeded()
        addTeardownBlock { MainActor.assumeIsolated { window.orderOut(nil); window.contentView = nil } }
        guard let section = driver.findView(identifier: "aere.settings.agents.connect", in: window) as? AgentsConnectSection else {
            return nil
        }
        return (window, section)
    }

    func testSettingsAndPaneListTheSameAgentsInTheSameOrderWithTheSameStates() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = listChoices()
        AgentPaneLastChat.clear()
        _ = listConnector()
        let (controller, window) = try paneWindow()
        _ = try await openTabAndWait(fixtureURL("/pane/page"))
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        let paneLoaded = await waitUntil(timeout: 5) {
            pane.chooserCards.count == AereAgent.allCases.count && pane.chooserCards.allSatisfy { $0.agentState?.presence != .unknown }
        }
        XCTAssertTrue(paneLoaded, "pane cards: \(pane.chooserCards.map { "\($0.agent) \($0.agentState?.value ?? "-")" })")
        XCTAssertTrue(pane.chooserHero.isHidden, "no agent used last: every agent is a row")

        let (settingsWindow, section) = try XCTUnwrap(listSettingsWindow())
        let settingsLoaded = await waitUntil(timeout: 5) {
            section.shownRows.count == AereAgent.allCases.count
                && section.shownRows.allSatisfy { $0.state != "checking" }
                && self.driver.findView(identifier: "aere.settings.agents.connectStatus.copilot", in: settingsWindow)?
                    .accessibilityValue() as? String == "notFound"
        }
        XCTAssertTrue(settingsLoaded, "settings rows: \(section.shownRows.map { "\($0.agent) \($0.state)" })")

        // Same agents, same order (the roster's), same names, same logos, same states and status words.
        let settings = section.shownRows
        let cards = pane.chooserCards
        XCTAssertEqual(settings.map(\.agent), AereAgent.allCases)
        XCTAssertEqual(cards.map(\.agent), AereAgent.allCases)
        XCTAssertEqual(settings.map(\.name), ["Claude Code", "Codex", "Antigravity", "GitHub Copilot", "OpenCode", "Cursor"])
        XCTAssertEqual(cards.map(\.displayName), settings.map(\.name))
        XCTAssertEqual(cards.map { $0.agentState?.value ?? "-" }, settings.map(\.state))
        XCTAssertEqual(settings.map(\.state), ["connected", "notConnected", "notOnMac", "notOnMac", "notOnMac", "connected"])
        for (row, card) in zip(settings, cards) {
            XCTAssertTrue(card.statusLabel.stringValue.hasPrefix(row.line), "\(row.agent): pane \"\(card.statusLabel.stringValue)\" vs settings \"\(row.line)\"")
            let logo = driver.findView(identifier: "aere.settings.agents.logo.\(row.agent.rawValue)", in: settingsWindow) as? AgentBrandLogoView
            XCTAssertEqual(logo?.logo, card.agent.logo, "\(row.agent)'s logo")
            XCTAssertNotNil(card.agent.logo)
        }
        XCTAssertEqual(settings.first { $0.agent == .copilot }?.line, "Not on this Mac yet")

        // Cursor in the pane: listed, says plainly what Aere can't do, and a click starts nothing.
        let cursor = try XCTUnwrap(try paneFind("aere.agentPane.agent.cursor", in: window) as? AgentPaneChooserNoChatRow)
        XCTAssertEqual(cursor.accessibilityValue() as? String, "noChat")
        XCTAssertFalse(cursor.isEnabled)
        let cursorLine = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.agentReason.cursor", in: window) as? NSTextField)
        XCTAssertEqual(cursorLine.stringValue, "✓ Connected · Cursor can browse with Aere, but Aere can't run its chats yet.")
        paneClick(cursor, in: window)
        await pause(0.3)
        XCTAssertTrue(rig.launcher.clients.isEmpty, "no chat for an agent Aere can't run")
        XCTAssertNil(controller.agentPaneController.chat)
        XCTAssertTrue(pane.chooserButtons.allSatisfy { $0.choice.kind != .copilot || $0.button.isEnabled }, "Copilot can be set up")
        await paneSnapshot(window, "agent-lists-pane-light")
        await paneSnapshot(window, "agent-lists-pane-dark")

        // GitHub Copilot in Settings: "Not on this Mac yet", what Aere can't do with it, and the pane's one-press Set up.
        let limit = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.limit.copilot", in: settingsWindow) as? NSTextField)
        XCTAssertFalse(limit.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(limit.stringValue, "GitHub Copilot chats in the Agent pane, but Aere can't connect it for browsing outside Aere yet.")
        let setUp = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.connect.copilot", in: settingsWindow) as? NSButton)
        XCTAssertFalse(setUp.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(setUp.title, "Set up")
        XCTAssertTrue(isSettingsRowShown("cursor", in: settingsWindow), "Cursor has its row in Settings")
        await settingsSnapshot(settingsWindow, "agent-lists-settings-light", dark: false)
        await settingsSnapshot(settingsWindow, "agent-lists-settings-dark", dark: true)

        XCTAssertTrue(driver.pressElement(identifier: "aere.settings.agents.connect.copilot", in: settingsWindow))
        let installed = await waitUntil(timeout: 5) {
            self.driver.findView(identifier: "aere.settings.agents.connectStatus.copilot", in: settingsWindow)?
                .accessibilityValue() as? String == "ready"
        }
        XCTAssertTrue(installed, "copilot: \(section.shownRows.first { $0.agent == .copilot }.map { "\($0.state) \($0.line)" } ?? "-")")
        XCTAssertEqual(rig.launcher.setUps, [.copilot], "the same setup the pane runs")
        XCTAssertEqual(section.shownRows.first { $0.agent == .copilot }?.line, "✓ On this Mac")
        XCTAssertTrue(setUp.isHiddenOrHasHiddenAncestor, "nothing to press once it's here")

        // The pane's next look agrees.
        controller.agentPaneController.putAway(animated: false)
        XCTAssertTrue(controller.agentPaneController.open(animated: false))
        let reopened = try paneView(controller)
        let paneAgrees = await waitUntil(timeout: 5) {
            reopened.chooserCards.first { $0.agent == .copilot }?.agentState?.value == "ready"
        }
        XCTAssertTrue(paneAgrees, reopened.chooserCards.map { "\($0.agent) \($0.agentState?.value ?? "-")" }.joined(separator: ", "))
        XCTAssertEqual(reopened.chooserCards.map { $0.agentState?.value ?? "-" }, section.shownRows.map(\.state))
    }

    /// "@cursor" in the Command Bar says plainly that Aere can't run its chats (instead of becoming a web search), and
    /// "Hand to" / "Add a Lead" carry the same line for a Cursor that's on this Mac.
    func testCursorIsListedWhereAgentsArePickedAndSaysWhyItCantChat() throws {
        let rows = AgentThreadCommand.rows(for: "@cursor fix it", inProject: false) ?? []
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.title, "Cursor: Aere can't run its chats yet")
        XCTAssertEqual(rows.first?.subtitle, "Use it in Cursor")
        XCTAssertEqual(rows.first?.action, .agentCantChat("Cursor can browse with Aere, but Aere can't run its chats yet."))
        let all = AgentThreadCommand.rows(for: "@", inProject: true) ?? []
        XCTAssertEqual(all.count, AereAgent.allCases.count, "every agent of the roster")
        // (Play-test #74) At the bar's usual width (a 600-pt bar's row) no "@" row is cut: not the title, not the note.
        for (text, list) in [("@", all), ("@cursor fix it", rows)] {
            for suggestion in list {
                let row = CommandBarRowView(index: 1)
                row.frame = NSRect(x: 0, y: 0, width: 584, height: 44)
                row.configure(suggestion, selected: false)
                row.layoutSubtreeIfNeeded()
                row.layout()
                XCTAssertGreaterThanOrEqual(row.titleLabel.frame.width + 0.5, row.titleLabel.fittingSize.width,
                                            "\(text): title \"\(suggestion.title)\" is cut")
                XCTAssertGreaterThanOrEqual(row.subtitleLabel.frame.width + 0.5, row.subtitleLabel.fittingSize.width,
                                            "\(text): note \"\(suggestion.subtitle)\" is cut")
            }
        }
        XCTAssertEqual(AgentThreadCommand.aliases.map(\.name), ["Claude Code", "Codex", "Antigravity", "GitHub Copilot", "OpenCode"])

        AereAgentRoster.lastSeen = AereAgentRoster.merge(choices: listChoices(), statuses: [
            AgentConnectTargetStatus(target: .cursor, isInstalled: true, isConnected: true),
        ])
        defer { AereAgentRoster.lastSeen = nil }
        let menu = NSMenu()
        BrowserWindowController.addNoChatAgents(to: menu, prefix: "aere.menu.handTo")
        let line = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.handTo.cursor"))
        XCTAssertFalse(line.isEnabled)
        XCTAssertEqual(line.title, "Cursor can browse with Aere, but Aere can't run its chats yet.")
        AereAgentRoster.lastSeen = AereAgentRoster.merge(choices: listChoices(), statuses: [])
        let none = NSMenu()
        BrowserWindowController.addNoChatAgents(to: none, prefix: "aere.menu.handTo")
        XCTAssertTrue(none.items.isEmpty, "a Cursor that isn't here isn't mentioned")
    }

    /// The merge itself: one rule for every place (presence from the chat detection, connected from the connector).
    func testRosterMergeRules() {
        let merged = AereAgentRoster.merge(choices: [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: false, unavailableReason: "Press to finish",
                                 models: [], needsSetup: true),
            AgentPaneLauncher.installChoice(.codex, "Codex"),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
        ], statuses: [
            AgentConnectTargetStatus(target: .claudeCode, isInstalled: true, isConnected: true),
            AgentConnectTargetStatus(target: .codex, isInstalled: true, isConnected: true),
            AgentConnectTargetStatus(target: .antigravity, isInstalled: true, isConnected: true),
            AgentConnectTargetStatus(target: .cursor, isInstalled: false, isConnected: false),
        ])
        let states = Dictionary(uniqueKeysWithValues: merged.map { ($0.agent, $0.state) })
        XCTAssertEqual(states[.claudeCode]?.value, "connectedNeedsSetup")
        XCTAssertEqual(states[.codex]?.value, "notOnMac", "Codex's settings without its program: not here")
        XCTAssertEqual(states[.antigravity]?.value, "connectedNeedsSetup", "Antigravity's app is here: its chat needs setup")
        XCTAssertEqual(states[.copilot]?.value, "checking", "no detection for it yet")
        XCTAssertEqual(states[.cursor]?.line, "Not on this Mac yet")
        XCTAssertNil(AereAgent.claudeCode.chatLimitation)
        XCTAssertNil(AereAgent.cursor.browseLimitation)
        XCTAssertEqual(AereAgent.allCases.map { AgentBrandLogo.forAgent($0.rawValue) }, AereAgent.allCases.map(\.logo))
        XCTAssertTrue(AereAgent.allCases.allSatisfy { $0.logo != nil })
    }

    // MARK: Helpers

    private func isSettingsRowShown(_ raw: String, in window: NSWindow) -> Bool {
        guard let view = driver.findView(identifier: "aere.settings.agents.connectStatus.\(raw)", in: window) else { return false }
        return !view.isHiddenOrHasHiddenAncestor
    }

    private func settingsSnapshot(_ window: NSWindow, _ name: String, dark: Bool) async {
        let saved = window.appearance
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        window.displayIfNeeded()
        await saveComposedSnapshot(window: window, name)
        window.appearance = saved
    }

    private func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
