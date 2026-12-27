@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project instructions and the agents' own tools, 2026-12-22) The words the person wrote for a project reach its chats
/// unchanged and no other chat; they are written, changed and deleted in the project's settings. A server the agents have everywhere is
/// turned off for one project, moved into it and moved back.
extension AgentPaneE2ETests {
    private func kitProject(_ name: String, agents: [AgentPaneAgentKind: OwnServersAgent] = [:]) throws -> (BrowserWindowController, NSWindow, Space, InMemoryProjectToolKeyStore) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("instructions-\(UUID().uuidString)", isDirectory: true)
        let keys = InMemoryProjectToolKeyStore()
        ProjectKit.folderOverride = base
        ProjectKit.keys = keys
        AgentToolsServices.testHarness = { agents[$0] }
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectSpaces.resetForTests()
                AgentToolsServices.testHarness = nil
            }
            ProjectSkillCopies.erase(base)
        }
        paneUseProjectChatFolder()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: nil, name: name)
        ProjectSides.set(.agents, for: space.id)
        return (controller, window, space, keys)
    }

    private func openContext(_ controller: BrowserWindowController, _ window: NSWindow) -> ProjectContextView {
        ItemUndo.seconds = 60
        var frame = window.frame
        frame.size.width = 1_440
        window.setFrame(frame, display: true)
        controller.showProjectContext()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        return controller.projectDesk.threadsPanel.context
    }

    func testAProjectsInstructionsReachItsOwnChatsUnchanged() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, _, space, _) = try kitProject("Community")
        let words = "Answer in  English.\n\nNo emoji.\n"
        XCTAssertTrue(ProjectInstructions.save(words, in: space.id))
        let coordinator = try await paneCoordinator(controller, space.id, message: "Hello")
        XCTAssertEqual(rig.launcher.clients.last?.sessionOptions?.projectInstructions, words)
        XCTAssertFalse(coordinator.entries.contains { if case .notice = $0.kind { true } else { false } }, "nothing is said when it works")

        // A chat that wakes has them as they are then; an agent that takes none says so once.
        XCTAssertTrue(ProjectInstructions.save("Be brief.", in: space.id))
        rig.launcher.takesInstructions = false
        let tooOld = "This version of \(coordinator.choice.displayName) can't take the project's instructions. Update it to use them here."
        for turn in 1...2 {
            let before = rig.launcher.clients.count
            XCTAssertTrue(coordinator.rest())
            coordinator.wake()
            let awake = await waitUntil(timeout: 5) { rig.launcher.clients.count == before + 1 && coordinator.phase == .ready }
            XCTAssertTrue(awake, "\(turn): \(coordinator.phase)")
            XCTAssertEqual(rig.launcher.clients.last?.sessionOptions?.projectInstructions, "Be brief.")
            XCTAssertEqual(coordinator.entries.filter { if case .notice(tooOld, _) = $0.kind { true } else { false } }.count, 1)
        }
    }

    func testAChatOutsideTheProjectNeverHearsOfItsInstructions() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("instructions-\(UUID().uuidString)", isDirectory: true)
        ProjectKit.folderOverride = base
        addTeardownBlock {
            MainActor.assumeIsolated { ProjectKit.resetForTests() }
            try? FileManager.default.removeItem(at: base)
        }
        let elsewhere = AereProjects.create(name: "Community", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: controller.currentSpace.profileID)
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(elsewhere.id) } }
        XCTAssertTrue(ProjectInstructions.save("Be brief.", in: elsewhere.id))
        let tool = ProjectSharedTool(name: "GitHub", owners: [.init(kind: .claude, server: OwnServersAgent.server("GitHub"))])
        XCTAssertTrue(ProjectSharedTools.turn(false, tool, in: elsewhere.id))
        let client = try await paneOpenChat(rig, in: controller, window: window)
        XCTAssertNil(client.sessionOptions?.projectInstructions)
        XCTAssertEqual(client.sessionOptions?.hiddenServers, [])
        XCTAssertTrue(rig.launcher.kits.allSatisfy { $0 == ProjectChatKit() })
    }

    func testThePersonWritesChangesAndDeletesTheInstructions() async throws {
        _ = paneRig()
        let (controller, window, space, _) = try kitProject("Community words")
        _ = try await paneCoordinator(controller, space.id)
        let context = openContext(controller, window)
        XCTAssertEqual(context.instructions.text, "")

        press("aere.context.instructions", in: window)
        var settings = try XCTUnwrap(controller.projectSettingsCard)
        var box = settings.instructions
        XCTAssertFalse(box.isEdited)
        // The person can write at once. A page that is clicked takes the keyboard, and the arrows go on from it.
        let writes = await waitUntil { box.bodyBox.field.currentEditor() != nil }
        XCTAssertTrue(writes, "\(String(describing: window.firstResponder))")
        press("aere.projectSettings.tab.folders", in: window)
        XCTAssertTrue(window.firstResponder === settings.tabButtons[3])
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertEqual(settings.section, .kit)
        XCTAssertTrue(window.firstResponder === settings.tabButtons[2])
        press("aere.projectSettings.tab.general", in: window)
        driver.typeText("Keep posts short.", into: box.bodyBox.field)
        XCTAssertTrue(box.isEdited)
        XCTAssertEqual(box.countLabel.stringValue, "17 of \(ProjectInstructions.maxLength.formatted())")
        await paneSnapshot(window, "project-instructions-light")
        await paneSnapshot(window, "project-instructions-dark")
        press("aere.context.instructions.save", in: window)
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "Keep posts short.")
        XCTAssertFalse(box.isEdited)
        XCTAssertEqual(context.instructions.text, "Keep posts short.")

        // Too long: it says so and stays.
        driver.typeText(String(repeating: "a", count: ProjectInstructions.maxLength + 1), into: box.bodyBox.field)
        press("aere.context.instructions.save", in: window)
        XCTAssertEqual(box.errorLabel.stringValue.hasPrefix("That’s 1 character too many."), true, box.errorLabel.stringValue)
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "Keep posts short.")

        // Not saved: a card that is opened from here doesn't lose it, and closing asks once.
        driver.typeText("Keep posts short. No emoji.", into: box.bodyBox.field)
        settings.select(.kit)
        press("aere.context.tools.add", in: window)
        XCTAssertTrue(controller.rootView.overlay?.card is ProjectMarketCard)
        controller.dismissOverlay()
        settings = try XCTUnwrap(controller.projectSettingsCard)
        XCTAssertEqual(settings.section, .kit)
        box = settings.instructions
        XCTAssertEqual(box.bodyBox.text, "Keep posts short. No emoji.")
        press("aere.projectSettings.close", in: window)
        XCTAssertTrue(controller.projectSettingsCard === settings, "it stays the first time")
        XCTAssertEqual(settings.section, .general)
        XCTAssertFalse(box.errorLabel.stringValue.isEmpty)
        press("aere.projectSettings.close", in: window)
        XCTAssertNil(controller.rootView.overlay)
        press("aere.context.instructions", in: window)
        XCTAssertEqual(controller.projectSettingsCard?.instructions.bodyBox.text, "Keep posts short.", "thrown away")
        let after = await waitUntil { controller.projectSettingsCard?.instructions.bodyBox.field.currentEditor()?.selectedRange == NSRange(location: 17, length: 0) }
        XCTAssertTrue(after, "a key that is pressed goes after the words, not over them")
        // Anything else that takes the settings away keeps it.
        driver.typeText("Keep posts very short.", into: try XCTUnwrap(controller.projectSettingsCard).instructions.bodyBox.field)
        controller.rootView.dismissOverlay()
        press("aere.context.instructions", in: window)
        XCTAssertEqual(controller.projectSettingsCard?.instructions.bodyBox.text, "Keep posts very short.")
        // Written over somewhere else meanwhile: Save says so first.
        XCTAssertTrue(ProjectInstructions.save("From the phone.", in: space.id))
        press("aere.context.instructions.save", in: window)
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "From the phone.")
        press("aere.context.instructions.save", in: window)
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "Keep posts very short.")
        XCTAssertTrue(ProjectInstructions.save("Keep posts short.", in: space.id))
        controller.dismissOverlay()
        controller.refreshProjectDesk()
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "Keep posts short.")
        window.layoutIfNeeded()

        // Its menu, ⌫ and Undo.
        let menu = try rightClickMenu(on: context.instructions)
        XCTAssertEqual(ItemMenuRule.problems(in: menu, needs: [.delete]), [], "\(menu.items.map(\.title))")
        XCTAssertTrue(window.makeFirstResponder(context.instructions))
        driver.pressKey("\u{7F}", keyCode: 51, in: window)
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "")
        XCTAssertEqual(context.instructions.text, "")
        XCTAssertEqual(controller.undoToasts.last?.message, "Deleted the project’s instructions")
        controller.undoToasts.last?.onUndo?()
        XCTAssertEqual(ProjectInstructions.text(in: space.id), "Keep posts short.")
        XCTAssertEqual(context.instructions.text, "Keep posts short.")
    }

    func testAnAgentsOwnToolIsTurnedOffMovedHereAndMovedBack() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let secret = ["TOKEN": "secret-token"]
        let claude = OwnServersAgent(kind: .claude, servers: [OwnServersAgent.server("discord", keys: secret), OwnServersAgent.server("github")])
        let antigravity = OwnServersAgent(kind: .antigravity, servers: [OwnServersAgent.server("maps", ["maps"])])
        let (controller, window, space, keys) = try kitProject("Community moves", agents: [.claude: claude, .antigravity: antigravity])
        ProjectToolStarter.testCheck = { _, _ in .init(tools: ["send_message"]) }
        let coordinator = try await paneCoordinator(controller, space.id, message: "Hello")
        XCTAssertEqual(rig.launcher.clients.last?.sessionOptions?.hiddenServers, [])
        _ = openContext(controller, window)
        let context = showProjectSettings(controller, window, at: .general)

        // Not read until their page is open; then a switch for each.
        XCTAssertEqual(claude.reads, 0, "the agents' settings aren't read before")
        showProjectSettings(controller, window, at: .kit)
        let listed = await waitUntil { context.sharedRows.count == 3 }
        XCTAssertTrue(listed, context.card?.sharedTools.noteLine ?? "closed")
        XCTAssertEqual(context.sharedRows.map(\.tool.name), ["discord", "github", "maps"])
        XCTAssertEqual(context.sharedRows.map { $0.toggle != nil }, [true, true, false], "Antigravity can't leave one out")
        window.layoutIfNeeded()
        await paneSnapshot(window, "project-shared-tools-light")
        await paneSnapshot(window, "project-shared-tools-dark")
        press("aere.context.shared.1.switch", in: window)
        XCTAssertEqual(ProjectSharedTools.off(for: .claude, in: space.id), ["github"])
        XCTAssertEqual(context.sharedRows[1].lineLabel.stringValue, "Claude Code · Off in this project")
        XCTAssertEqual(claude.servers.count, 2, "the agent's settings stay")
        let before = rig.launcher.clients.count
        XCTAssertTrue(coordinator.rest())
        coordinator.wake()
        let awake = await waitUntil(timeout: 5) { rig.launcher.clients.count == before + 1 && coordinator.phase == .ready }
        XCTAssertTrue(awake, "\(coordinator.phase)")
        XCTAssertEqual(rig.launcher.clients.last?.sessionOptions?.hiddenServers, ["github"])

        // Move Here: one that fails says why in its row; then it is the project's.
        press("aere.context.tools.add", in: window)
        press("aere.market.ownTool", in: window)
        let card = try XCTUnwrap(controller.rootView.overlay?.card as? ProjectAddToolCard)
        let shown = await waitUntil { card.rows.count == 3 }
        XCTAssertTrue(shown, card.note.stringValue)
        window.layoutIfNeeded()
        await paneSnapshot(window, "project-add-tool-card-light")
        await paneSnapshot(window, "project-add-tool-card-dark")
        claude.removeFails = true
        press("aere.addToolCard.0.move", in: window)
        let refused = await waitUntil { !card.rows[0].problemLabel.stringValue.isEmpty && !card.isMoving }
        XCTAssertTrue(refused)
        XCTAssertEqual(card.rows[0].problemLabel.stringValue, "Claude Code won't let it go.")
        XCTAssertTrue(ProjectKit.tools(in: space.id).isEmpty)
        claude.removeFails = false
        press("aere.addToolCard.0.move", in: window)
        let moved = await waitUntil { context.isShown }
        XCTAssertTrue(moved, card.rows[0].problemLabel.stringValue)
        XCTAssertEqual(claude.servers.map(\.name), ["github"])
        let tool = try XCTUnwrap(ProjectKit.tools(in: space.id).first)
        XCTAssertEqual(tool.name, "discord")
        let stored = await keys.keys(of: tool.id, project: space.id)
        XCTAssertEqual(stored, secret)
        XCTAssertEqual(context.toolRows.map(\.item.name), ["discord"])

        // And back, from its row.
        let menu = try rightClickMenu(on: context.toolRows[0])
        XCTAssertNotNil(menu.items.first { $0.title == "Move Back to Claude Code" }, "\(menu.items.map(\.title))")
        try press("aere.context.tools.0.moveBack", in: menu)
        let back = await waitUntil { claude.servers.count == 2 && ProjectKit.tools(in: space.id).isEmpty }
        XCTAssertTrue(back, controller.rootView.pageNotice.message ?? "no notice")
        XCTAssertEqual(claude.servers.last?.keys, secret)
        let noKey = await waitUntil { keys.count == 0 }
        XCTAssertTrue(noKey, "its key left the Keychain")
    }
}

/// An agent with MCP servers of its own, in memory.
@MainActor
final class OwnServersAgent: AgentToolsHarness {
    nonisolated let kind: AgentPaneAgentKind
    nonisolated var programName: String { kind.rawValue }
    var servers: [AgentToolsOwnServer]
    var removeFails = false
    private(set) var reads = 0

    init(kind: AgentPaneAgentKind, servers: [AgentToolsOwnServer]) {
        self.kind = kind
        self.servers = servers
    }

    static func server(_ name: String, _ command: [String] = ["npx", "-y", "a-server"], keys: [String: String] = [:]) -> AgentToolsOwnServer {
        var own = AgentToolsOwnServer(server: AgentToolsServer(name: name, target: command.joined(separator: " "), isRemote: false, scope: .everywhere))
        own.command = command
        own.keys = keys
        return own
    }

    nonisolated func addScopes(project: URL?) -> [AgentToolsScope] { [.everywhere] }
    @MainActor func servers(project: URL?) async throws -> [AgentToolsServer] { servers.map(\.server) }
    @MainActor func ownServers() async throws -> [AgentToolsOwnServer] {
        reads += 1
        return servers
    }

    nonisolated func addCommand(_ draft: AgentToolsDraft, project: URL?) -> AgentToolsCommand { AgentToolsCommand(arguments: ["mcp", "add"], folder: nil) }
    @MainActor func add(_ draft: AgentToolsDraft, project: URL?) async throws { servers.append(Self.server(draft.name, draft.words, keys: draft.keys)) }
    @MainActor func remove(_ server: AgentToolsServer, project: URL?) async throws {
        if removeFails { throw AgentToolsFailure("\(AereAgent(kind: kind).displayName) won't let it go.") }
        servers.removeAll { $0.name == server.name }
    }

    nonisolated func signInCommand(_ server: AgentToolsServer, project: URL?) -> AgentToolsCommand? { nil }
    @MainActor func signIn(_ server: AgentToolsServer, project: URL?) async throws {}
    nonisolated func signInHelp(_ server: AgentToolsServer) -> String { "" }
}
