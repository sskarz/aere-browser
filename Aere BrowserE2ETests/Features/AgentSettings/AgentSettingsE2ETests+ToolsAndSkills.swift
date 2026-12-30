import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// An agent's MCP servers kept in memory: what `claude mcp …` would do, recorded.
final class FakeToolsHarness: AgentToolsHarness, @unchecked Sendable {
    let kind: AgentPaneAgentKind
    var programName: String { "fake-\(kind.rawValue)" }
    private let lock = NSLock()
    private var _servers: [AgentToolsServer]
    private var _log: [String] = []
    var servers: [AgentToolsServer] { lock.withLock { _servers } }
    var log: [String] { lock.withLock { _log } }

    init(kind: AgentPaneAgentKind, servers: [AgentToolsServer]) {
        self.kind = kind
        _servers = servers
    }

    func addScopes(project: URL?) -> [AgentToolsScope] { project == nil ? [.everywhere] : [.project, .everywhere] }

    func servers(project: URL?) async throws -> [AgentToolsServer] {
        lock.withLock { _log.append("list \(project?.lastPathComponent ?? "-")") }
        return servers
    }

    func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand {
        AgentToolsCommand(arguments: ["mcp", "add", draft.scope == .everywhere ? "--everywhere" : "--here", draft.trimmedName, "--"] + draft.words,
                          folder: draft.scope == .everywhere ? nil : project)
    }

    func add(_ draft: AgentToolsDraft, project: URL?) async throws {
        lock.withLock {
            _log.append("add " + draft.trimmedName)
            _servers.append(AgentToolsServer(name: draft.trimmedName, target: draft.trimmedTarget, isRemote: draft.isURL, scope: draft.scope))
        }
    }

    func remove(_ server: AgentToolsServer, project: URL?) async throws {
        lock.withLock {
            _log.append("remove " + server.name)
            _servers.removeAll { $0.name == server.name }
        }
    }

    func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? {
        server.isRemote ? AgentToolsCommand(arguments: ["mcp", "login", server.name], folder: nil) : nil
    }

    func signIn(_ server: AgentToolsServer, project: URL?) async throws {
        lock.withLock {
            _log.append("signIn " + server.name)
            if let index = _servers.firstIndex(where: { $0.name == server.name }) { _servers[index].status = .connected }
        }
    }

    func signInHelp(_ server: AgentToolsServer) -> String { "Sign in from the fake's own terminal." }
}

/// (PR MCP servers & skills, 2026-12-17) The sheet that /mcp opens, "Tools & skills": the agent's MCP servers
/// (each with its scope and status in plain words, "Sign in" when it needs it, nothing to remove for one managed
/// elsewhere), adding one shows exactly what it runs and the agent's own command first, removing asks; its skills (Add a
/// skill… copies a folder with SKILL.md in, Move to Trash has Undo, Aere's own skill stays).
extension AgentSettingsE2ETests {
    private func toolsHome() throws -> URL {
        let home = URL(fileURLWithPath: "/tmp/aere-tools-home-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        return home
    }

    private func writeSkill(_ folder: URL, name: String, description: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: \(description)\n---\nDo the thing.\n".write(to: folder.appendingPathComponent("SKILL.md"),
                                                                                         atomically: true, encoding: .utf8)
    }

    private func toolsSheet(_ state: String = "ready") async throws -> (AgentToolsSheetController, NSWindow) {
        let reached = await waitUntil(timeout: 5) { AgentToolsSheetController.current?.state == state }
        let controller = try XCTUnwrap(AgentToolsSheetController.current, "the Tools & skills sheet is open")
        XCTAssertTrue(reached, "state \(controller.state), wanted \(state)")
        let panel = try XCTUnwrap(controller.view.window)
        panel.layoutIfNeeded()
        return (controller, panel)
    }

    func testToolsAndSkillsListAddAndRemoveFromAnAgentsRow() async throws {
        relaunchSession(storageID: nil, arguments: ["-AppleInterfaceStyle", "Light"])
        let connector = FakeAgentConnector()
        connector.statuses = AgentConnectTarget.allCases.map {
            AgentConnectTargetStatus(target: $0, isInstalled: $0 == .claudeCode, isConnected: $0 == .claudeCode)
        }
        AgentServices.shared.connectors = connector
        let launcher = FakePaneLauncher()
        launcher.choiceList = [AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])]
        let savedLauncher = AgentPaneServices.launcher
        AgentPaneServices.launcher = launcher
        let home = try toolsHome()
        let harness = FakeToolsHarness(kind: .claude, servers: [
            AgentToolsServer(name: "aere", target: "/Applications/Aere Browser.app/Contents/Helpers/aere mcp", isRemote: false,
                             scope: .everywhere, status: .connected),
            AgentToolsServer(name: "claude.ai Gmail", target: "https://gmail.test/mcp", isRemote: true, scope: .account,
                             status: .needsSignIn, managedElsewhere: "It comes from your Claude account: remove it at claude.ai/customize/connectors."),
        ])
        AgentToolsServices.testHarness = { $0 == .claude ? harness : nil }
        AgentToolsServices.testHome = home
        try writeSkill(home.appendingPathComponent(".claude/skills/tidy-prs"), name: "Tidy PRs", description: "Cleans up pull requests")
        try writeSkill(home.appendingPathComponent(".claude/skills/aere"), name: "aere", description: "Browse with Aere")
        let source = home.appendingPathComponent("Downloads/lint-helper", isDirectory: true)
        try writeSkill(source, name: "Lint helper", description: "Runs the linter")
        AgentToolsSheetController.testSkillPick = source
        AgentToolsSheetController.testConfirmsRemoval = true
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentToolsSheetController.current?.close()
                AgentToolsServices.testHarness = nil
                AgentToolsServices.testHome = nil
                AgentToolsSheetController.testSkillPick = nil
                AgentToolsSheetController.testConfirmsRemoval = nil
                AgentPaneServices.launcher = savedLauncher
            }
        }
        AereSettings.shared.setAgentsEnabled(true)
        let (window, _) = openAgentsSettings()
        let connected = await waitUntil(timeout: 5) { self.agentValue("aere.settings.agents.connectStatus.claudeCode", in: window) == "connected" }
        XCTAssertTrue(connected)
        window.layoutIfNeeded()
        XCTAssertTrue(isShown("aere.settings.agents.tools.claudeCode", in: window), "a ready agent's row offers Plugins & skills")
        XCTAssertFalse(isShown("aere.settings.agents.tools.copilot", in: window), "only the four agents")
        let row = try XCTUnwrap(driver.findView(identifier: "aere.settings.agents.agentRow.claudeCode", in: window) as? KeyedItemView)
        let menu = try XCTUnwrap(row.itemMenu?().build())
        XCTAssertTrue(menu.items.contains { $0.identifier?.rawValue == "aere.menu.agent.tools" }, "and its right-click menu")
        saveSnapshot(window: window, "agent-tools-settings-row")

        try await scenario("The servers, as the agent has them") {
            // (The row's button opens Settings ▸ Plugins & Skills now; the sheet is /mcp's in a chat.)
            AgentToolsSheetController.present(.claude, in: window)
            let (controller, panel) = try await toolsSheet()
            XCTAssertTrue(window.attachedSheet === panel, "a sheet on Settings")
            XCTAssertEqual(controller.view.titleLabel.stringValue, "Claude Code · Tools & skills")
            XCTAssertEqual(harness.log, ["list -"])
            XCTAssertEqual(agentValue("aere.agentTools.status.aere", in: panel), "connected")
            XCTAssertEqual(agentText("aere.agentTools.status.aere", in: panel), "Everywhere · Connected")
            XCTAssertEqual(agentValue("aere.agentTools.status.claude.ai Gmail", in: panel), "needsSignIn")
            XCTAssertTrue(isShown("aere.agentTools.signIn.claude.ai Gmail", in: panel), "a server that needs a sign-in offers one")
            XCTAssertNil(driver.findView(identifier: "aere.agentTools.removeServer.claude.ai Gmail", in: panel), "managed elsewhere: no Remove")
            XCTAssertTrue((agentText("aere.agentTools.detail.claude.ai Gmail", in: panel) ?? "").contains("claude.ai/customize/connectors"))
            XCTAssertNil(driver.findView(identifier: "aere.agentTools.removeServer.aere", in: panel), "Aere's own server goes with Disconnect")
            XCTAssertTrue((agentText("aere.agentTools.detail.aere", in: panel) ?? "").contains("Disconnect"))
            saveSnapshot(window: panel, "agent-tools-sheet")
            press("aere.agentTools.signIn.claude.ai Gmail", in: panel)
            let signedIn = await waitUntil(timeout: 5) { self.agentValue("aere.agentTools.status.claude.ai Gmail", in: panel) == "connected" }
            XCTAssertTrue(signedIn, "the agent's own sign-in ran, then the list was read again")
            XCTAssertTrue(harness.log.contains("signIn claude.ai Gmail"))
        }

        try await scenario("Adding shows what it runs, then the agent's own command adds it") {
            let (controller, panel) = try await toolsSheet()
            press("aere.agentTools.addServer", in: panel)
            XCTAssertTrue(controller.view.formShown)
            XCTAssertTrue(isShown("aere.agentTools.serverName", in: panel))
            XCTAssertNil(driver.findView(identifier: "aere.agentTools.scope.project", in: panel), "no project: everywhere only")
            controller.view.nameBox.field.stringValue = "aere-pr3-probe"
            controller.view.targetBox.field.stringValue = "/bin/echo 'hello world'"
            controller.view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            panel.layoutIfNeeded()
            XCTAssertEqual(agentValue("aere.agentTools.preview", in: panel),
                           "Claude Code adds it with: fake-claude mcp add --everywhere aere-pr3-probe -- /bin/echo 'hello world'")
            XCTAssertTrue((agentText("aere.agentTools.preview", in: panel) ?? "").hasPrefix("It runs /bin/echo 'hello world'"))
            saveSnapshot(window: panel, "agent-tools-add-preview")
            // A name that's taken says so, nothing runs.
            controller.view.nameBox.field.stringValue = "aere"
            press("aere.agentTools.confirmAdd", in: panel)
            XCTAssertEqual(agentText("aere.agentTools.formProblem", in: panel), "There's already a server called aere.")
            XCTAssertFalse(harness.log.contains { $0.hasPrefix("add") })
            controller.view.nameBox.field.stringValue = "aere-pr3-probe"
            press("aere.agentTools.confirmAdd", in: panel)
            let added = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.agentTools.server.aere-pr3-probe", in: panel) != nil }
            XCTAssertTrue(added)
            XCTAssertFalse(controller.view.formShown, "the form closes once it's added")
            XCTAssertEqual(agentValue("aere.agentTools.message", in: panel), "aere-pr3-probe is added. Claude Code uses it in new chats.")
        }

        try await scenario("Removing goes through the agent too") {
            let (_, panel) = try await toolsSheet()
            press("aere.agentTools.removeServer.aere-pr3-probe", in: panel)
            let gone = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.agentTools.server.aere-pr3-probe", in: panel) == nil
                && AgentToolsSheetController.current?.state == "ready" }
            XCTAssertTrue(gone)
            XCTAssertTrue(harness.log.contains("remove aere-pr3-probe"))
            XCTAssertEqual(agentValue("aere.agentTools.message", in: panel), "aere-pr3-probe is removed from Claude Code.")
        }

        try await scenario("Skills: listed, added, moved to the Trash and back") {
            let (controller, panel) = try await toolsSheet()
            XCTAssertNotNil(driver.findView(identifier: "aere.agentTools.skill.tidy-prs", in: panel))
            XCTAssertNotNil(driver.findView(identifier: "aere.agentTools.skill.aere", in: panel))
            XCTAssertNil(driver.findView(identifier: "aere.agentTools.removeSkill.aere", in: panel), "Aere's own skill goes with Disconnect")
            press("aere.agentTools.addSkill", in: panel)
            let copied = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.agentTools.skill.lint-helper", in: panel) != nil }
            XCTAssertTrue(copied)
            let target = home.appendingPathComponent(".claude/skills/lint-helper/SKILL.md")
            XCTAssertTrue(FileManager.default.fileExists(atPath: target.path), "copied into Claude Code's own skills folder")
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("SKILL.md").path), "the original stays")
            // The test's own skill never stays in the Trash, even when a check below fails.
            addTeardownBlock {
                MainActor.assumeIsolated {
                    if let trashed = AgentToolsSheetController.lastTrashed, trashed.lastPathComponent.hasPrefix("lint-helper") {
                        try? FileManager.default.removeItem(at: trashed)
                    }
                }
            }
            press("aere.agentTools.removeSkill.lint-helper", in: panel)
            panel.layoutIfNeeded()
            XCTAssertNil(driver.findView(identifier: "aere.agentTools.skill.lint-helper", in: panel))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "in the Trash")
            let toast = try XCTUnwrap(ItemUndoToast.toasts(in: panel).last, "the Undo toast")
            saveSnapshot(window: panel, "agent-tools-skill-undo")
            toast.onUndo?()
            let back = await waitUntil(timeout: 5) { self.driver.findView(identifier: "aere.agentTools.skill.lint-helper", in: panel) != nil }
            XCTAssertTrue(back, "Undo puts it back")
            XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
            _ = controller
        }

        try await scenario("Done closes it") {
            let (_, panel) = try await toolsSheet()
            press("aere.agentTools.done", in: panel)
            XCTAssertNil(AgentToolsSheetController.current)
            XCTAssertNil(window.attachedSheet)
        }
    }
}
