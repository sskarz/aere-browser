@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (PR agent commands, from the slash-command / MCP audit 2026-12-17) In a real window with real keys and clicks, a fake
/// agent behind the chat: the "/" menu lists every command and the keys move through it, a command that shows nothing
/// says it ran, a start that fails keeps the person's message (Try again sends it), a full window says so and makes
/// room, and an agent installed while Aere runs shows in the picker.
extension AgentPaneE2ETests {
    private func paneArrow(_ up: Bool, in window: NSWindow) {
        let key = up ? NSUpArrowFunctionKey : NSDownArrowFunctionKey
        driver.pressKey(String(Character(UnicodeScalar(key)!)), keyCode: up ? 126 : 125, in: window)
    }

    private func paneClearComposer(_ pane: AgentPaneView) {
        pane.composer.string = ""
        pane.composerDidChange()
        pane.closeMenu()
    }

    private func sentTexts(_ client: FakePaneChatClient) -> [String] {
        client.prompts.compactMap { if case .text(let text)? = $0.first { text } else { nil } }
    }

    // MARK: The "/" menu

    func testSlashMenuListsEveryCommandAndTheKeysMoveThroughIt() async throws {
        let rig = paneRig()
        // More than the 30 the menu used to show: an agent with many skills (the audit's OpenCode listed 28, Claude 40+).
        let names = (0..<45).map { String(format: "c%02d", $0) }
        rig.launcher.commandsByKind[.claude] = names.map { AgentChatCommand(name: $0, description: "Command \($0)") }
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.chat?.commands.count == 45 }
        window.makeFirstResponder(pane.composer)

        driver.typeKeys("/", in: window)
        let menu = try XCTUnwrap(pane.popUpMenu, "typing / lists the commands")
        XCTAssertEqual(menu.rows.filter { $0.item.kind == .action }.count, 45, "every command, the menu scrolls")
        XCTAssertNil(panes.keyedCommand, "nothing highlighted until a key moves")

        paneArrow(false, in: window)
        paneArrow(false, in: window)
        XCTAssertEqual(panes.keyedCommand, "c01")
        paneArrow(true, in: window)
        XCTAssertEqual(panes.keyedCommand, "c00")
        let keyed = try XCTUnwrap(pane.popUpMenu?.row("aere.agentPane.command.c00"))
        XCTAssertTrue(keyed.isKeyed)
        XCTAssertTrue(keyed.isAccessibilitySelected(), "VoiceOver hears the highlighted row")
        XCTAssertEqual(pane.composer.string, "/", "the arrows don't move the cursor while the menu is open")
        // Up from the top stays there; the last row is reachable and scrolled into view.
        paneArrow(true, in: window)
        XCTAssertEqual(panes.keyedCommand, "c00")
        for _ in 0..<50 { paneArrow(false, in: window) }
        XCTAssertEqual(panes.keyedCommand, "c44")
        let last = try XCTUnwrap(pane.popUpMenu?.row("aere.agentPane.command.c44"))
        XCTAssertFalse(last.visibleRect.isEmpty, "the highlighted row is scrolled into view")
        await paneSnapshot(window, "agent-pane-commands-keyed-light")
        await paneSnapshot(window, "agent-pane-commands-keyed-dark")

        // Return on a highlighted row fills it in (nothing is sent).
        driver.pressReturn(in: window)
        XCTAssertEqual(pane.composer.string, "/c44 ")
        XCTAssertNil(pane.popUpMenu)
        XCTAssertEqual(sentTexts(client), [], "Return filled the command in, it sent nothing")

        // Tab fills in the first match when nothing is highlighted.
        paneClearComposer(pane)
        driver.typeKeys("/c1", in: window)
        XCTAssertEqual(pane.popUpMenu?.rows.filter { $0.item.kind == .action }.count, 10)
        driver.pressKey("\t", keyCode: 48, in: window)
        XCTAssertEqual(pane.composer.string, "/c10 ")

        // Esc closes the menu and keeps what was typed.
        paneClearComposer(pane)
        driver.typeKeys("/c2", in: window)
        XCTAssertNotNil(pane.popUpMenu)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        XCTAssertNil(pane.popUpMenu, "Esc closes the menu")
        XCTAssertEqual(pane.composer.string, "/c2")

        // A full command with nothing highlighted: Return sends it, as in the terminal.
        paneClearComposer(pane)
        driver.typeKeys("/c03", in: window)
        XCTAssertNotNil(pane.popUpMenu, "the exact command still shows in the menu")
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 3) { client.prompts.count == 1 }
        XCTAssertEqual(sentTexts(client), ["/c03"])
    }

    // MARK: A command that shows nothing

    /// OpenCode's and Antigravity's /compact end the turn with no text: the chat says it ran, with the context the
    /// agent reported. A command that answers, or a message, gets no such line.
    func testACommandThatShowsNothingSaysItRan() async throws {
        let rig = paneRig()
        rig.launcher.commandsByKind[.claude] = [AgentChatCommand(name: "compact", description: "Shorten the conversation")]
        rig.launcher.silentCommands = ["compact"]
        var usage = AgentChatUsage()
        usage.contextUsed = 12_000
        usage.contextSize = 200_000
        rig.launcher.usageAfterCommand = usage
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.chat?.commands.count == 1 }

        try await paneSend("/compact", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready && panes.chat?.lastTurnWasCommand == true }
        _ = await waitUntil(timeout: 3) { self.paneTranscriptText(controller).contains("ran /compact") }
        XCTAssertTrue(paneTranscriptText(controller).contains("Claude Code ran /compact. Context: 12k of 200k tokens."),
                      paneTranscriptText(controller))
        XCTAssertNil(panes.chat?.title, "a command doesn't name the chat")
        await paneSnapshot(window, "agent-pane-command-ran-light")

        // A message is answered and says nothing more.
        try await paneSend("Hello", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { self.sentTexts(client).count == 2 && panes.chat?.phase == .ready }
        XCTAssertEqual(paneTranscriptText(controller).components(separatedBy: "ran /").count, 2, "one line, for the command only")
        XCTAssertEqual(panes.chat?.lastTurnWasCommand, false)
    }

    // MARK: A start that fails

    /// The audit's OpenCode coordinator: the agent didn't answer in time and the message was gone. Now the words go back
    /// in the box, the chat says so, and Try again starts the agent again with them as its first message.
    func testAStartThatFailsKeepsTheMessageAndTryAgainSendsIt() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        try await paneSend("Look at the README", controller: controller, window: window)
        let first = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { first.phase == .ready && first.entries.count >= 2 }
        XCTAssertTrue(first.rest(), "the chat rests (its agent's program closes)")

        // Its agent doesn't answer when it wakes.
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("Ship the fix", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 5) { first.hasFailed }
        XCTAssertTrue(first.hasFailed)
        _ = await waitUntil(timeout: 3) { pane.composer.string == "Ship the fix" }
        XCTAssertEqual(pane.composer.string, "Ship the fix", "the words are back in the box")
        XCTAssertTrue(paneTranscriptText(controller).contains(AgentPaneChat.unsentNotice), paneTranscriptText(controller))
        let notice = try XCTUnwrap(first.entries.last { if case .notice(AgentPaneChat.unsentNotice, _) = $0.kind { true } else { false } })
        window.layoutIfNeeded()
        let retry = try paneFind("aere.agentPane.notice.\(notice.id).tryAgain", in: window)
        XCTAssertFalse(retry.isHiddenOrHasHiddenAncestor, "Try again shows by the line")
        await paneSnapshot(window, "agent-pane-start-failed-light")
        await paneSnapshot(window, "agent-pane-start-failed-dark")

        // The agent answers again: Try again starts it with the words as its first message.
        rig.launcher.startErrorsByKind = [:]
        paneClick(retry, in: window)
        XCTAssertEqual(panes.retries, 1)
        _ = await waitUntil(timeout: 8) { rig.launcher.clients.last.map { self.sentTexts($0).contains("Ship the fix") } == true }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(sentTexts(client), ["Ship the fix"])
        XCTAssertFalse(panes.chat === first, "a new chat")
        XCTAssertEqual(pane.composer.string, "", "the box is empty again")
    }

    // MARK: A full window

    func testAFullWindowSaysSoAndClosesTheOldestChatToMakeRoom() async throws {
        let rig = paneRig()
        let limit = AgentPaneController.maxChats
        AgentPaneController.maxChats = 2
        defer { AgentPaneController.maxChats = limit }
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        try await paneSend("First chat", controller: controller, window: window)
        let oldest = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { oldest.phase == .ready && oldest.entries.count >= 2 }
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 5) { panes.chat != nil && panes.chat !== oldest && panes.chat?.phase == .ready }
        try await paneSend("Second chat", controller: controller, window: window)
        let second = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { second.phase == .ready && second.entries.count >= 2 }

        // The window is full: never a blank page.
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 3) {
            panes.chat == nil && pane.empty.title.stringValue == "2 chats are open. Close one to start another."
                && pane.status == "2 chats open"
        }
        window.layoutIfNeeded()
        XCTAssertNil(panes.chat, "nothing starts in a full window")
        XCTAssertEqual(pane.empty.title.stringValue, "2 chats are open. Close one to start another.")
        XCTAssertFalse(pane.empty.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(pane.status, "2 chats open", "the status keeps saying so")
        let link = try paneFind("aere.agentPane.closeOldest", in: window)
        XCTAssertFalse(link.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue((link as? AgentPaneLinkButton)?.title.contains("First chat") == true, "it names the chat it closes")
        await paneSnapshot(window, "agent-pane-full-window-light")
        await paneSnapshot(window, "agent-pane-full-window-dark")

        paneClick(link, in: window)
        XCTAssertEqual(panes.closedForRoom, 1)
        _ = await waitUntil(timeout: 5) { panes.chat?.isNewChat == true }
        XCTAssertFalse(panes.chats.contains { $0 === oldest }, "the oldest idle chat closed")
        XCTAssertTrue(panes.chats.contains { $0 === second }, "the other stays")
        XCTAssertFalse(pane.composerCard.isHidden, "a new chat box to write in")
    }

    // MARK: A newly installed agent

    func testAnAgentInstalledWhileAereRunsShowsInThePicker() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.opencode, "OpenCode"),
        ]
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        XCTAssertFalse(panes.readyChoices.contains { $0.kind == .opencode })

        // Installed in Terminal meanwhile; the picker opens.
        rig.launcher.installedLater = [.opencode]
        rig.launcher.choiceList[1] = AgentPaneAgentChoice(kind: .opencode, displayName: "OpenCode", isAvailable: true,
                                                          unavailableReason: nil, models: [])
        _ = try paneOpenMenu("agent", in: window)
        _ = await waitUntil(timeout: 5) { panes.readyChoices.contains { $0.kind == .opencode } }
        XCTAssertTrue(panes.readyChoices.contains { $0.kind == .opencode }, "found without a relaunch")
        XCTAssertGreaterThanOrEqual(rig.launcher.programLooks, 1)
        window.layoutIfNeeded()
        XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.agent.opencode", in: window), "the open picker lists it")
    }
}
