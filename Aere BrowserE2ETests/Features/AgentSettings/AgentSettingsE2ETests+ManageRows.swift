@testable import Aere_Browser
import AppKit
import XCTest

/// (Managing things, part 5) Settings ▸ AI Agents: Disconnect on a connected agent, and the list of saved copies. The connector
/// is a fake; the copies, and the "Trash", are folders of the test's own.
extension AgentSettingsE2ETests {
    private func pressKey(_ keyCode: UInt16, _ characters: String, on view: NSView) throws {
        let window = try XCTUnwrap(view.window)
        XCTAssertTrue(window.makeFirstResponder(view))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        view.keyDown(with: event)
    }

    func testDisconnectAsksAndLeavesTheAgentAlone() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        AgentConnectFlow.autoConnect = false
        AgentConnectFlow.disconnected = []
        defer { AgentConnectFlow.disconnected = [] }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let loaded = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "connected" }
        XCTAssertTrue(loaded)
        XCTAssertTrue(isShown("aere.settings.agents.more.codex", in: window))
        XCTAssertFalse(isShown("aere.settings.agents.more.claudeCode", in: window), "nothing to disconnect")

        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.agentRow.codex", in: window) as? KeyedItemView)
        let menu = try XCTUnwrap(row.itemMenu?().build())
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [])
        XCTAssertEqual(menu.items.last?.title, "Disconnect…")
        let other = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.agentRow.claudeCode", in: window) as? KeyedItemView)
        XCTAssertFalse(try XCTUnwrap(other.itemMenu?().build()).items.contains { $0.title == "Disconnect…" })

        // ⌫ asks; Cancel changes nothing.
        try pressKey(51, "\u{7F}", on: row)
        XCTAssertTrue(ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Disconnect Codex?") == true)
        ItemDeleteConfirm.last?.cancel()
        XCTAssertEqual(connector.disconnects, [])

        // It fails: the row stays connected and the page says why.
        connector.disconnectError = FakeAgentConnector.Failure(errorDescription: "Its file can't be read.")
        try pressKey(51, "\u{7F}", on: row)
        ItemDeleteConfirm.last?.confirm()
        let failed = await waitUntil(timeout: 5) {
            self.agentText("aere.settings.agents.connectMessage", in: window)?.contains("Its file can't be read.") == true
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(AgentConnectFlow.disconnected, [])

        connector.disconnectError = nil
        let again = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "connected" }
        XCTAssertTrue(again)
        try pressKey(51, "\u{7F}", on: row)
        ItemDeleteConfirm.last?.confirm()
        let gone = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "notConnected" }
        XCTAssertTrue(gone)
        XCTAssertEqual(connector.disconnects, [.codex, .codex])
        XCTAssertEqual(AgentConnectFlow.disconnected, [.codex])

        // Connect brings it back.
        press("aere.settings.agents.connect.codex", in: window)
        let back = await waitUntil(timeout: 5) { connector.applied.contains { $0.target == .codex } && AgentConnectFlow.disconnected.isEmpty }
        XCTAssertTrue(back)
    }

    /// "Connect agents automatically" is on: the page that reads the agents again after a Disconnect connects Claude Code, which it
    /// found, and not Codex. (Without the check in `AgentConnectFlow.nextToConnect` Codex is back at once.)
    func testConnectingAutomaticallyLeavesADisconnectedAgentAlone() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        AgentServices.shared.connectors = connector
        AgentConnectFlow.resetForTests()
        AgentConnectFlow.disconnected = []
        // Claude Code is tried only once Codex is gone: it shows that the automatic round ran after the Disconnect.
        AgentConnectFlow.autoTried = [.claudeCode]
        AgentConnectFlow.autoConnect = true
        defer {
            AgentConnectFlow.disconnected = []
            AgentConnectFlow.resetForTests()
        }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let loaded = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.codex", in: window) == "connected" }
        XCTAssertTrue(loaded)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.agentRow.codex", in: window) as? KeyedItemView)
        row.onDelete?()
        AgentConnectFlow.autoTried = []
        ItemDeleteConfirm.last?.confirm()
        let round = await waitUntil(timeout: 8) { connector.disconnects == [.codex] && connector.applied.contains { $0.target == .claudeCode } }
        XCTAssertTrue(round, "the automatic round ran")
        let settled = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.claudeCode", in: window) == "connected" }
        XCTAssertTrue(settled)
        XCTAssertEqual(AgentConnectFlow.autoTried, [.claudeCode], "the next one was looked for in the same moment: not Codex")
        XCTAssertFalse(connector.applied.contains { $0.target == .codex })
        XCTAssertEqual(agentValue("aere.settings.agents.connectStatus.codex", in: window), "notConnected")
        XCTAssertEqual(AgentConnectFlow.disconnected, [.codex])
    }

    /// The entry was deleted by hand: the row still offers to take the rest out.
    func testLeftoversCanBeRemovedWithoutConnecting() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .codex, isConnected: false, hasLeftovers: $0 == .codex)
        }
        AgentServices.shared.connectors = connector
        AgentConnectFlow.autoConnect = false
        defer { AgentConnectFlow.disconnected = [] }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let loaded = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.more.codex", in: window) }
        XCTAssertTrue(loaded)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.agentRow.codex", in: window) as? KeyedItemView)
        XCTAssertEqual(try XCTUnwrap(row.itemMenu?().build()).items.last?.title, "Remove What Aere Added…")
        row.onDelete?()
        XCTAssertTrue(ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Remove what Aere added to Codex?") == true)
        ItemDeleteConfirm.last?.confirm()
        let gone = await waitUntil(timeout: 5) { connector.disconnects == [.codex] && !self.isShown("aere.settings.agents.more.codex", in: window) }
        XCTAssertTrue(gone)
    }

    func testSavedCopiesAreListedAndGoToTheTrash() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        AgentServices.shared.connectors = FakeAgentConnector()
        AgentConnectFlow.autoConnect = false
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("aere-saved-\(UUID().uuidString)", isDirectory: true)
        let copy = base.appendingPathComponent("kept/Aere Site-2026-12-14/codex-1a2b", isDirectory: true)
        let trash = base.appendingPathComponent("trash", isDirectory: true)
        for folder in [copy, trash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let realTrash = AgentSavedCopies.trash, realFinder = AgentsCopiesSection.showInFinder
        var shown: [URL] = []
        AgentWorktrees.rootOverride = base.appendingPathComponent("copies", isDirectory: true)
        ProjectDeletion.keptRootOverride = base.appendingPathComponent("kept", isDirectory: true)
        AgentSavedCopies.trash = { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }
        AgentsCopiesSection.showInFinder = { shown.append($0) }
        defer {
            AgentWorktrees.rootOverride = nil
            ProjectDeletion.keptRootOverride = nil
            AgentSavedCopies.trash = realTrash
            AgentsCopiesSection.showInFinder = realFinder
            try? FileManager.default.removeItem(at: base)
        }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let listed = await waitUntil(timeout: 5) { self.agentText("aere.settings.agents.copy.0", in: window) == "Aere Site · codex-1a2b" }
        XCTAssertTrue(listed)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.copyRow.0", in: window) as? KeyedItemView)
        let menu = try XCTUnwrap(row.itemMenu?().build())
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [])
        press("aere.settings.agents.copyShow.0", in: window)
        XCTAssertEqual(shown.map(\.lastPathComponent), ["codex-1a2b"])

        ItemDeleteConfirm.last?.cancel()
        press("aere.settings.agents.copyRemove.0", in: window)
        let asked = await waitUntil(timeout: 15) { ItemDeleteConfirm.last?.questionLabel.stringValue.hasPrefix("Remove Aere Site · codex-1a2b?") == true }
        XCTAssertTrue(asked)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path), "nothing goes before the answer")
        // It isn't a git project: Aere never says that all of it is committed.
        XCTAssertTrue(ItemDeleteConfirm.last?.questionLabel.stringValue.contains("Aere can’t tell") == true)
        ItemDeleteConfirm.last?.confirm()
        let moved = await waitUntil(timeout: 15) { FileManager.default.fileExists(atPath: trash.appendingPathComponent("codex-1a2b").path) }
        XCTAssertTrue(moved, "git was asked again first")
        let empty = await waitUntil(timeout: 5) { self.isShown("aere.settings.agents.copiesEmpty", in: window) }
        XCTAssertTrue(empty)
    }
}
