@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (PR 2, agent commands, as in each terminal) In a real window with real keys: the agent's terminal commands that
/// are Aere's controls here (`AgentPaneAereCommand`) are listed under "In Aere" after the agent's own, run here and never
/// go to the agent, and lose to the agent's own command of the same name; Codex's `/fork` opens the copy as a chat;
/// a skill added on disk while the chat runs shows in "/".
extension AgentPaneE2ETests {
    /// Types `text` and presses Return; waits for Aere to have run one of its commands.
    private func paneRunCommand(_ text: String, controller: BrowserWindowController, window: NSWindow) async throws {
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        let before = panes.aereCommandsRun.count
        pane.composer.string = ""
        pane.composerDidChange()
        window.makeFirstResponder(pane.composer)
        driver.typeKeys(text, in: window)
        driver.pressReturn(in: window)
        let ran = await waitUntil(timeout: 5) { panes.aereCommandsRun.count > before }
        XCTAssertTrue(ran, "Aere ran \(text)")
    }

    private func notices(_ chat: AgentPaneChat?) -> [String] {
        (chat?.entries ?? []).compactMap { if case .notice(let text, _) = $0.kind { text } else { nil } }
    }

    func testTheTerminalsOwnCommandsRunAsAeresControls() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.optionsByKind[.claude] = FakePaneChatClient.sampleOptions
        // Claude Code sends its /status itself in this test: its own wins over Aere's.
        rig.launcher.commandsByKind[.claude] = [AgentChatCommand(name: "compact", description: "Shorten the conversation"),
                                                AgentChatCommand(name: "status", description: "Claude Code's status")]
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.chat?.commands.count == 2 }

        // The menu: the agent's own, then "In Aere".
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("/", in: window)
        let menu = try XCTUnwrap(pane.popUpMenu)
        let titles = menu.rows.map { ($0.item.kind == .heading ? "# " : "") + $0.item.title }
        XCTAssertEqual(Array(titles.prefix(4)), ["# Claude Code commands", "/compact", "/status", "# In Aere"], "\(titles)")
        XCTAssertEqual(titles.filter { $0 == "/status" }.count, 1, "one /status: the agent's")
        XCTAssertTrue(titles.contains("/resume") && titles.contains("/clear") && titles.contains("/copy"), "\(titles)")
        XCTAssertFalse(titles.contains("/theme"), "terminal cosmetics aren't listed")
        await paneSnapshot(window, "agent-pane-terminal-commands-light")
        await paneSnapshot(window, "agent-pane-terminal-commands-dark")
        pane.closeMenu()

        // /copy: the last answer on the pasteboard; nothing goes to the agent.
        try await paneSend("Hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let answer = try XCTUnwrap(panes.chat?.lastAnswerText)
        // A private pasteboard: tests running alongside watch the real clipboard, which this one never touches.
        let board = NSPasteboard(name: NSPasteboard.Name("aere.test.copy.\(UUID().uuidString)"))
        let earlier = AgentPaneCodeBlockView.pasteboard
        XCTAssertNotEqual(earlier.name, .general, "a test host never starts on the real clipboard")
        AgentPaneCodeBlockView.pasteboard = board
        addTeardownBlock { @MainActor in
            AgentPaneCodeBlockView.pasteboard = earlier
            board.releaseGlobally()
        }
        let general = NSPasteboard.general.changeCount
        try await paneRunCommand("/copy", controller: controller, window: window)
        XCTAssertEqual(board.string(forType: .string), answer)
        XCTAssertEqual(NSPasteboard.general.changeCount, general, "the real clipboard is untouched")
        XCTAssertEqual(notices(panes.chat).last, "Copied the last answer.")
        XCTAssertEqual(client.prompts.count, 1, "Aere's command never goes to the agent")
        XCTAssertEqual(pane.composer.string, "", "the box is empty after it")

        // /model with a name picks it; /permissions opens the chip's menu; /resume, Earlier chats.
        try await paneRunCommand("/model haiku", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { client.optionChanges.contains { $0.id == "model" && $0.value == "haiku" } }
        XCTAssertTrue(client.optionChanges.contains { $0.id == "model" && $0.value == "haiku" }, "\(client.optionChanges)")
        XCTAssertEqual(notices(panes.chat).last, "Switched to Haiku 4.5.")
        try await paneRunCommand("/permissions", controller: controller, window: window)
        XCTAssertEqual(panes.openMenuName, "permissions")
        pane.closeMenu()
        try await paneRunCommand("/resume", controller: controller, window: window)
        XCTAssertEqual(panes.openMenuName, "history")
        pane.closeMenu()

        // /rename names the chat.
        try await paneRunCommand("/rename Release notes", controller: controller, window: window)
        XCTAssertEqual(panes.chat?.title, "Release notes")

        // /help with words: the menu, filtered by them.
        try await paneRunCommand("/help /ren and more", controller: controller, window: window)
        XCTAssertEqual(pane.composer.string, "/ren", "its first word, without a slash of its own")
        pane.composer.string = ""
        pane.composerDidChange()
        pane.closeMenu()

        // The agent's own /status goes to it, as typed.
        try await paneSend("/status", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { client.prompts.count == 2 }
        guard case .text(let sent)? = client.prompts.last?.first else { return XCTFail("nothing sent") }
        XCTAssertEqual(sent, "/status")
        _ = await paneWaitTurn(controller)

        // /clear (Claude Code's /reset too): a new chat with the same agent here; the first goes on in the strip.
        let first = try XCTUnwrap(panes.chat)
        // What follows a command that takes nothing stays in the box for the new chat.
        try await paneRunCommand("/reset Fix the login bug", controller: controller, window: window)
        let fresh = await waitUntil(timeout: 5) { panes.chat !== first && panes.chat?.phase == .ready }
        XCTAssertTrue(fresh, "a new chat")
        XCTAssertEqual(try paneView(controller).composer.string, "Fix the login bug")
        XCTAssertEqual(panes.chat?.choice.kind, .claude)
        XCTAssertTrue(panes.chats.contains { $0 === first }, "the earlier chat stays")
        XCTAssertEqual(panes.aereCommandsRun, ["copy", "model", "permissions", "resume", "rename", "help", "reset"])
    }

    func testCodexsOwnCommandsKeepFilesForTheNextMessage() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneAgentKind.claude, .codex].map { kind in
            AgentPaneAgentChoice(kind: kind, displayName: "Agent \(kind.rawValue)", isAvailable: true, unavailableReason: nil, models: [])
        }
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await panePickAgent(.codex, window: window)
        let panes = controller.agentPaneController
        let ready = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        XCTAssertTrue(ready)
        let chat = try XCTUnwrap(panes.chat)
        let client = try XCTUnwrap(rig.launcher.clients.last)
        let sent = client.prompts.count
        _ = try chat.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        let pane = try paneView(controller)
        pane.composer.string = "/review the notes"
        pane.composerDidChange()
        panes.sendFromComposer()
        XCTAssertEqual(notices(chat).last, "Codex's /review takes only typed words. The files and selection stay here for your next message.")
        XCTAssertEqual(chat.attachments.pending.map(\.name), ["notes.txt"], "the file stays")
        XCTAssertEqual(pane.composer.string, "/review the notes", "and so do the words")
        XCTAssertEqual(client.prompts.count, sent, "nothing went to Codex")
    }

    func testCodexForkOpensTheCopyAsAChatOfItsOwn() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        try await paneSend("Hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let first = try XCTUnwrap(panes.chat)
        // A turn Codex starts on its own (an active /goal) answers in a reply of its own, not inside the last one.
        let replies = first.entries.filter { if case .agent = $0.kind { true } else { false } }.count
        client.emitForTests(.background(tasks: 0, inTurn: true))
        client.emitForTests(.messageChunk("Working on the goal."))
        client.emitForTests(.background(tasks: 0, inTurn: false))
        let separate = await waitUntil(timeout: 3) {
            first.entries.filter { if case .agent = $0.kind { true } else { false } }.count == replies + 1
        }
        XCTAssertTrue(separate, paneTranscriptText(controller))
        XCTAssertTrue(paneTranscriptText(controller).hasSuffix("A: Working on the goal."), paneTranscriptText(controller))
        // (Review) The same when the agent's turn starts right after this turn's end marker, before its answer is handled.
        try await paneSend("[goal-turn]", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let both = await waitUntil(timeout: 3) { self.paneTranscriptText(controller).hasSuffix("A: Working on the goal.") }
        XCTAssertTrue(both, paneTranscriptText(controller))
        XCTAssertTrue(paneTranscriptText(controller).contains("A: Goal set.\n"), paneTranscriptText(controller))
        // A fork while Codex works on its own: resting would end that work, so the copy waits in Earlier chats.
        client.emitForTests(.background(tasks: 0, inTurn: true))
        client.emitForTests(.forkedSession("fake-claude-new-fork0"))
        let noted = await waitUntil(timeout: 3) {
            self.notices(first).last == "The copy is in Earlier chats: open it there once this chat is done."
        }
        XCTAssertTrue(noted, paneTranscriptText(controller))
        XCTAssertTrue(panes.chat === first)
        XCTAssertEqual(first.phase, .ready)
        client.emitForTests(.background(tasks: 0, inTurn: false))
        first.rename("Plan")
        first.profileID = UUID()  // as when the window went to another profile's Space meanwhile
        // What CodexAppServerClient sends after `thread/fork`.
        client.emitForTests(.forkedSession("fake-claude-new-fork1"))
        let opened = await waitUntil(timeout: 5) { panes.chat !== first && panes.chat?.phase == .ready }
        XCTAssertTrue(opened)
        XCTAssertEqual(rig.launcher.clients.last?.loaded, ["fake-claude-new-fork1"], "the copy is reopened")
        XCTAssertEqual(panes.chat?.title, "Fork of Plan")
        XCTAssertEqual(panes.chat?.profileID, first.profileID, "(#2415) not the window's logins")
        XCTAssertTrue(panes.chats.contains { $0 === first })
        // Codex opens a thread in one process at a time: the first chat let its agent go (it wakes when used again).
        XCTAssertEqual(first.phase, .resting)
    }

    func testASkillAddedWhileTheChatRunsShowsInTheMenu() async throws {
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)
        let skills = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skills-\(UUID().uuidString)/.claude/skills", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: skills.deletingLastPathComponent().deletingLastPathComponent()) }
        chat.watchSkillsForTests([skills])
        // The watch sets itself up on its own queue: a skill made before that counts as one it started with.
        let watching = await waitUntil(timeout: 5) { chat.skillWatch?.isWatching == true }
        XCTAssertTrue(watching)
        let made = skills.appendingPathComponent("tidy-readme", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        try "---\nname: tidy-readme\ndescription: Tidies the README\n---\n".write(to: made.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let seen = await waitUntil(timeout: 5) { chat.listedCommands.contains { $0.name == "tidy-readme" } }
        XCTAssertTrue(seen, "FSEvents saw the new skill")

        window.makeFirstResponder(pane.composer)
        driver.typeKeys("/tidy", in: window)
        let row = try XCTUnwrap(pane.popUpMenu?.row("aere.agentPane.command.tidy-readme"))
        XCTAssertEqual(row.item.detail, "Tidies the README")
        pane.composer.string = ""
        pane.composerDidChange()

        // An agent that runs new skills only in a new chat (Antigravity): marked so.
        chat.skillsOnDisk([(name: "tidy-readme", description: "Tidies the README")], inNewChat: true)
        driver.typeKeys("/tidy", in: window)
        XCTAssertEqual(pane.popUpMenu?.row("aere.agentPane.command.tidy-readme")?.item.detail, "In a new chat · Tidies the README")
        await paneSnapshot(window, "agent-pane-new-skill-light")
    }
}
