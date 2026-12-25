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
        // (PR 2) Then Claude Code's terminal commands that are Aere's controls here.
        let aere = AgentPaneAereCommand.menuCommands(for: .claude, besides: []).map(\.name)
        XCTAssertEqual(menu.rows.filter { $0.item.kind == .action }.count, 45 + aere.count, "every command, the menu scrolls")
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
        for _ in 0..<60 { paneArrow(false, in: window) }
        XCTAssertEqual(panes.keyedCommand, aere.last, "down to Aere's last")
        for _ in 0..<aere.count { paneArrow(true, in: window) }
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
        _ = await waitUntil(timeout: 5) { panes.chat?.phase == .ready && panes.chat?.lastEndedTurnWasQuietCommand == true }
        _ = await waitUntil(timeout: 3) { self.paneTranscriptText(controller).contains("ran /compact") }
        XCTAssertTrue(paneTranscriptText(controller).contains("Claude Code ran /compact. Context: 12k of 200k tokens."),
                      paneTranscriptText(controller))
        XCTAssertNil(panes.chat?.title, "a command doesn't name the chat")
        await paneSnapshot(window, "agent-pane-command-ran-light")

        // A message is answered and says nothing more.
        try await paneSend("Hello", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { self.sentTexts(client).count == 2 && panes.chat?.phase == .ready }
        XCTAssertEqual(paneTranscriptText(controller).components(separatedBy: "ran /").count, 2, "one line, for the command only")
        XCTAssertEqual(panes.chat?.lastEndedTurnWasQuietCommand, false, "only that turn was the command's")
    }

    // MARK: A start that fails

    /// The audit's OpenCode coordinator: the agent didn't answer in time and the message was gone. Now the words go back
    /// in the box, the chat says so, and Try again starts the agent again with them. (Review) It is the same
    /// conversation: its session reopens, with its model, and the words go as its next message.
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
        let session = try XCTUnwrap(first.agentSessionID)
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

        // The agent answers again: Try again reopens the conversation (its replay first) and sends the words after it.
        rig.launcher.startErrorsByKind = [:]
        rig.launcher.replay[session] = [("Look at the README", "It says hello.")]
        paneClick(retry, in: window)
        XCTAssertEqual(panes.retries, 1)
        _ = await waitUntil(timeout: 8) { rig.launcher.clients.last.map { self.sentTexts($0).contains("Ship the fix") } == true }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(sentTexts(client), ["Ship the fix"])
        let again = try XCTUnwrap(panes.chat)
        XCTAssertFalse(again === first, "the failed chat made way")
        XCTAssertEqual(client.loaded, [session], "the same conversation reopened")
        XCTAssertEqual(again.agentSessionID, session)
        XCTAssertEqual(again.model, first.model)
        _ = await waitUntil(timeout: 5) { again.phase == .ready && !again.isBusy }
        let asked = again.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }
        XCTAssertEqual(asked.last, "Ship the fix", "the words are their own message, after the replay: \(asked)")
        XCTAssertEqual(pane.composer.string, "", "the box is empty again")
        XCTAssertEqual(panes.chats.count, 1, "no second chat")
    }

    /// (Second review) A wake that fails inside the send (here: no launcher, "can't start agents in this build") puts the
    /// words back once, after the box was cleared for the send.
    func testAWakeThatFailsInsideTheSendKeepsTheWords() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        try await paneSend("Look at the README", controller: controller, window: window)
        let first = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { first.phase == .ready && first.entries.count >= 2 }
        XCTAssertTrue(first.rest())
        let launcher = AgentPaneServices.launcher
        AgentPaneServices.launcher = nil
        defer { AgentPaneServices.launcher = launcher }
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("Ship the fix", in: window)
        driver.pressReturn(in: window)
        XCTAssertTrue(first.hasFailed, "it failed inside the send")
        XCTAssertEqual(pane.composer.string, "Ship the fix", "back in the box, once")
        XCTAssertNil(first.unsentText)
        XCTAssertEqual(first.entries.filter { if case .notice(AgentPaneChat.unsentNotice, _) = $0.kind { true } else { false } }.count, 1)
    }

    /// (Second review) A message of only files says "Take a look at this file." for the person: if it can't go, the
    /// file comes back and the box stays empty (those words weren't theirs).
    func testAFilesOnlyMessageThatCantGoPutsNoWordsInTheBox() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        try await paneSend("Look at the README", controller: controller, window: window)
        let first = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { first.phase == .ready && first.entries.count >= 2 }
        XCTAssertTrue(first.rest())
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        _ = try first.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        panes.sendFromComposer()
        _ = await waitUntil(timeout: 5) { first.hasFailed && !first.attachments.pending.isEmpty }
        XCTAssertEqual(first.attachments.pending.map(\.name), ["notes.txt"])
        XCTAssertEqual(pane.composer.string, "", "no words that weren't the person's")
        XCTAssertNotNil(first.retryNoticeID, "it still says it wasn't sent, with Try again")
    }

    /// (Second review) Try again keeps the chat's own settings: a Plan-mode chat on another model comes back in Plan mode
    /// on that model, not Settings' defaults.
    func testTryAgainKeepsTheChatsOwnSettings() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.optionsByKind[.claude] = Self.modeAndModelOptions
        rig.launcher.listsOptionsOnLoad = true
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let first = try XCTUnwrap(panes.chat)
        try await paneSend("Look at the README", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { first.phase == .ready && first.entries.count >= 2 && !first.configOptions.isEmpty }
        first.setOption("mode", value: "plan")
        _ = await waitUntil(timeout: 5) { first.configOptions.first { $0.id == "mode" }?.currentValue == "plan" }
        first.setOption("model", value: "opus")
        _ = await waitUntil(timeout: 5) { first.configOptions.first { $0.id == "model" }?.currentValue == "opus" }
        XCTAssertEqual(first.shownPicks["mode"], "plan")
        let work = try workspace.createProfileWithSpace(name: "Work").space
        controller.switchToSpace(work.id)  // the window goes to another profile's Space meanwhile
        XCTAssertNotEqual(first.profileID, work.profileID)
        XCTAssertTrue(first.rest())
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        XCTAssertTrue(first.send("Ship the fix", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { first.hasFailed }

        rig.launcher.startErrorsByKind = [:]
        panes.retryFailedChat()
        _ = await waitUntil(timeout: 8) { rig.launcher.clients.last.map { self.sentTexts($0).contains("Ship the fix") } == true }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        let again = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { again.configOptions.first { $0.id == "mode" }?.currentValue == "plan" }
        XCTAssertEqual(again.configOptions.first { $0.id == "mode" }?.currentValue, "plan", "still in Plan mode")
        XCTAssertEqual(again.configOptions.first { $0.id == "model" }?.currentValue, "opus", "on its model")
        XCTAssertEqual(again.profileID, first.profileID, "(#2415) not the window's logins")
        XCTAssertTrue(client.optionChanges.contains { $0.0 == "mode" && $0.1 == "plan" }, "\(client.optionChanges)")
    }

    /// (Second review) A start that failed right after the agent made its session (nothing written yet) starts fresh on
    /// Try again: that session was never on disk.
    func testTryAgainNeverReopensASessionTheAgentNeverWrote() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        rig.launcher.exitsAfterNewSessionByKind = [.claude]
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        _ = await waitUntil(timeout: 5) { panes.chat?.hasFailed == true }
        let first = try XCTUnwrap(panes.chat)
        XCTAssertNotNil(first.agentSessionID, "it had a session")
        XCTAssertNil(first.writtenSessionID, "never written")

        rig.launcher.exitsAfterNewSessionByKind = []
        pane.composer.string = "Hello again"
        panes.retryFailedChat()
        _ = await waitUntil(timeout: 8) { rig.launcher.clients.last.map { self.sentTexts($0).contains("Hello again") } == true }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(client.loaded, [], "a fresh session, no failed reopen")
        XCTAssertFalse(paneTranscriptText(controller).contains("Couldn't reopen"), paneTranscriptText(controller))
    }

    /// Model and permission mode, as Claude Code's adapter lists them.
    static let modeAndModelOptions: [AgentChatConfigOption] = [
        AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "sonnet", choices: [
            .init(value: "opus", name: "Opus", description: nil, group: nil),
            .init(value: "sonnet", name: "Sonnet", description: nil, group: nil),
        ]),
        AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "default", choices: [
            .init(value: "default", name: "Default", description: nil, group: nil),
            .init(value: "plan", name: "Plan", description: nil, group: nil),
        ]),
    ]

    /// (Review) Words typed while the agent was waking stay, after the ones that didn't go; files sent with the
    /// message come back to the box; and Try again sends both.
    func testAFailedWakeGivesBackTheWordsAndFilesWithoutLosingWhatWasTyped() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let panes = controller.agentPaneController
        try await paneSend("Look at the README", controller: controller, window: window)
        let first = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { first.phase == .ready && first.entries.count >= 2 }
        XCTAssertTrue(first.rest())

        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        rig.launcher.holdsStart = true
        _ = try first.attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")
        window.makeFirstResponder(pane.composer)
        driver.typeKeys("Ship the fix", in: window)
        driver.pressReturn(in: window)
        _ = await waitUntil(timeout: 5) { pane.composer.string.isEmpty && rig.launcher.clients.count >= 2 }
        XCTAssertTrue(first.attachments.pending.isEmpty, "the file went with the message")
        // The person writes on while the agent wakes; then it doesn't answer.
        driver.typeKeys("and the tests", in: window)
        rig.launcher.clients.last?.releaseStart()
        rig.launcher.holdsStart = false
        _ = await waitUntil(timeout: 5) { first.hasFailed && pane.composer.string.contains("Ship the fix") }
        XCTAssertEqual(pane.composer.string, "Ship the fix\n\nand the tests", "nothing typed is lost")
        XCTAssertEqual(first.attachments.pending.map(\.name), ["notes.txt"], "the file is back in the box")
        XCTAssertNil(first.unsentText)

        rig.launcher.startErrorsByKind = [:]
        panes.retryFailedChat()
        _ = await waitUntil(timeout: 8) { rig.launcher.clients.last.map { !self.sentTexts($0).isEmpty } == true }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(sentTexts(client), ["Ship the fix\n\nand the tests"])
        XCTAssertTrue(client.prompts.last?.contains { if case .attachment(let file) = $0 { file.name == "notes.txt" } else { false } } == true,
                      "the file went too")
    }

    /// (Review) Only the newest "Your message wasn't sent" shows Try again, and only while the chat has failed. (Two
    /// lines in one chat: `testACoordinatorTriedAgainTwiceKeepsOneRecordAndOneTryAgain`.)
    func testTryAgainShowsOnlyUnderTheNewestUnsentLine() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        try await paneSend("Look at the README", controller: controller, window: window)
        let first = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { first.phase == .ready && first.entries.count >= 2 }
        XCTAssertTrue(first.rest())
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        XCTAssertTrue(first.send("Ship the fix", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { first.hasFailed }
        let notices = first.entries.filter { if case .notice(AgentPaneChat.unsentNotice, _) = $0.kind { true } else { false } }
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(first.retryNoticeID, notices.last?.id)
        window.layoutIfNeeded()
        let link = try paneFind("aere.agentPane.notice.\(notices[0].id).tryAgain", in: window)
        XCTAssertFalse(link.isHiddenOrHasHiddenAncestor)

        // Try again works: the old line stays in the conversation, without its link.
        rig.launcher.startErrorsByKind = [:]
        panes.retryFailedChat()
        _ = await waitUntil(timeout: 8) { panes.chat !== first && panes.chat?.phase == .ready }
        let again = try XCTUnwrap(panes.chat)
        XCTAssertNil(again.retryNoticeID, "not failed: no Try again")
        window.layoutIfNeeded()
        let old = driver.findView(identifier: "aere.agentPane.notice.\(notices[0].id).tryAgain", in: window)
        XCTAssertTrue(old == nil || old!.isHiddenOrHasHiddenAncestor, "an old line has no link")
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

        // (Review) A chat with files waiting in its box isn't the one that closes.
        let file = try oldest.attachments.add(data: Data("a".utf8), name: "a.txt", mimeType: "text/plain")
        XCTAssertTrue(panes.oldestIdleChat === second, "the oldest has a file waiting")
        oldest.attachments.remove(file.id)
        XCTAssertTrue(panes.oldestIdleChat === oldest)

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
        // (Review) Aere coming to the front while the test sets up can't use up the wait between looks.
        let interval = AgentPaneController.agentRecheckInterval
        AgentPaneController.agentRecheckInterval = 0
        AgentPaneController.resetAgentRecheck()
        defer { AgentPaneController.agentRecheckInterval = interval }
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
