@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (PR agent commands, from the slash-command / MCP audit 2026-12-17) In a real window with real keys and clicks, a fake
/// agent behind the chat: the "/" menu lists every command and the keys move through it, a command that shows nothing
/// says it ran, a start that fails keeps the person's message (Try again sends it), one chat more than run at once
/// just opens, and an agent installed while Aere runs shows in the picker.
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

    // MARK: The usage menu

    /// (2026-12-27) What the tokens went to stood behind a row that looked like a label. Now a press on "Tokens" unfolds it, a press on the
    /// switch goes over to the whole chat, both stay for the next time, and another press folds it.
    func testAPressOnTokensUnfoldsWhatTheyWentTo() async throws {
        let rig = paneRig(), (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window), pane = try paneView(controller)
        var usage = AgentChatUsage()
        (usage.contextUsed, usage.contextSize, usage.isSubscription) = (84_000, 200_000, true)
        (usage.cost, usage.costCurrency) = (4.82, "USD")
        usage.pools = [.init(id: "plan", label: "Plan usage", meters: [.init(id: "week", label: "Weekly limit", usedPercent: 31)])]
        usage.lastTurn = .init(total: 90_000, input: 2_000, output: 6_000, thought: 1_500, cacheRead: 80_000, cacheWrite: 2_000)
        usage.chatTotal = .init(total: 1_210_000, input: 1_180_000, output: 30_000, cacheRead: 1_100_000, cacheWrite: 60_000)
        usage.chatTotalModels = [.init(model: "fake-large", tokens: .init(total: 1_200_000)), .init(model: "fake-small", tokens: .init(total: 10_000))]
        client.emitForTests(.usage(usage))
        _ = await waitUntil(timeout: 5) { !pane.usageButton.isHidden }
        window.layoutIfNeeded()

        paneClick(pane.usageButton, in: window)
        let folded = try XCTUnwrap(pane.popUpMenu).frame.height
        XCTAssertEqual(pane.popUpMenu?.row(AgentInkwell.detailsID)?.item.value, "90k")
        func press(_ id: String) throws { paneClick(try paneFind(id, in: window), in: window); window.layoutIfNeeded() }
        func words() throws -> String { try XCTUnwrap(paneFind("aere.agentPane.usage.tokens", in: window) as? AgentUsageDetailsView).words }

        try press(AgentInkwell.detailsID)
        XCTAssertGreaterThan(try XCTUnwrap(pane.popUpMenu).frame.height, folded + 60)
        let reply = try words()
        XCTAssertTrue(reply.contains("Read from cache 80k") && reply.contains("$4.82"), reply)
        await paneSnapshot(window, "agent-pane-usage-tokens-reply")

        try press("aere.agentPane.usage.span.whole")
        let whole = try words()
        XCTAssertTrue(whole.contains("Read from cache 1.1M") && whole.contains("fake-small 10k"), whole)
        XCTAssertEqual(pane.popUpMenu?.row(AgentInkwell.detailsID)?.item.value, "1.21M")
        await paneSnapshot(window, "agent-pane-usage-tokens-whole")

        // The agent says more while it is open: it stays open, with the new numbers.
        usage.chatTotal?.total = 1_310_000
        client.emitForTests(.usage(usage))
        _ = await waitUntil(timeout: 5) { pane.popUpMenu?.row(AgentInkwell.detailsID)?.item.value == "1.31M" }
        XCTAssertEqual(pane.popUpMenu?.row(AgentInkwell.detailsID)?.item.isOn, true)

        paneClick(pane.usageButton, in: window)
        _ = await waitUntil(timeout: 3) { pane.popUpMenu == nil }
        XCTAssertNil(pane.popUpMenu)
        paneClick(pane.usageButton, in: window)
        window.layoutIfNeeded()
        XCTAssertEqual(pane.popUpMenu?.row(AgentInkwell.detailsID)?.item.isOn, true, "as it was left")
        try press(AgentInkwell.detailsID)
        XCTAssertEqual(try XCTUnwrap(pane.popUpMenu).frame.height, folded, accuracy: 1)
        XCTAssertEqual(pane.popUpMenu?.row(AgentInkwell.detailsID)?.item.isOn, false)
    }

    /// Codex says what every chat used in the last days: a bar for each of them, and the one under the pointer says how much it was.
    func testTheDaysOfTheAccountStandUnderTheTokens() async throws {
        let rig = paneRig(), (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window), pane = try paneView(controller)
        var usage = AgentChatUsage()
        (usage.contextUsed, usage.contextSize) = (98_000, 258_000)
        usage.pools = [.init(id: "plan", label: "Plan usage", meters: [.init(id: "five", label: "5-hour limit", usedPercent: 12),
                                                                       .init(id: "week", label: "Weekly limit", usedPercent: 64)])]
        usage.lastTurn = .init(total: 96_000, input: 88_000, output: 8_000, thought: 5_000, cacheRead: 74_000)
        usage.chatTotal = .init(total: 2_113_000, input: 2_048_000, output: 65_000, thought: 44_000, cacheRead: 1_900_000)
        let used = [1.1, 1.8, 0, 0.3, 2.5, 3.2, 2.0, 2.6, 3.8, 0.5, 0.9, 3.4, 4.3, 2.2], now = Date()
        let calendar = Calendar(identifier: .gregorian), style = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        usage.days = try used.enumerated().map { index, millions in
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: index - used.count + 1, to: now))
            return .init(date: day.formatted(style), tokens: Int(millions * 1_000_000))
        }
        client.emitForTests(.usage(usage))
        _ = await waitUntil(timeout: 5) { !pane.usageButton.isHidden }
        window.layoutIfNeeded()
        paneClick(pane.usageButton, in: window)
        paneClick(try paneFind(AgentInkwell.detailsID, in: window), in: window)
        window.layoutIfNeeded()
        let details = try XCTUnwrap(paneFind("aere.agentPane.usage.tokens", in: window) as? AgentUsageDetailsView)
        XCTAssertTrue(details.words.contains("Thinking 5k") && details.words.contains("day, 2.2M"), details.words)
        await paneSnapshot(window, "agent-pane-usage-tokens-days-light")
        await paneSnapshot(window, "agent-pane-usage-tokens-days-dark")
        paneClick(try paneFind("aere.agentPane.usage.span.whole", in: window), in: window)
        await paneSnapshot(window, "agent-pane-usage-tokens-days-whole-dark")

        // Read by VoiceOver right after their row, not before the whole menu.
        let content = try XCTUnwrap(details.superview), row = try paneFind(AgentInkwell.detailsID, in: window)
        let index = try XCTUnwrap(content.subviews.firstIndex(of: row))
        XCTAssertTrue(content.subviews.dropFirst(index + 1).first === details)
    }

    // MARK: A start that fails

    /// The audit's OpenCode coordinator: the agent didn't answer in time and the message was gone. Now the words go back
    /// in the box, the chat says so, and Try again starts the agent again with them. (Review) It is the same
    /// conversation: its session reopens, with its model, and the words go as its next message. Try again shows only while
    /// the chat has failed. (Two lines in one chat: `testACoordinatorTriedAgainTwiceKeepsOneRecordAndOneTryAgain`.)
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
        let notices = first.entries.filter { if case .notice(AgentPaneChat.unsentNotice, _) = $0.kind { true } else { false } }
        XCTAssertEqual(notices.count, 1)
        let notice = try XCTUnwrap(notices.last)
        XCTAssertEqual(first.retryNoticeID, notice.id)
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
        XCTAssertNil(again.retryNoticeID, "not failed: no Try again")
        window.layoutIfNeeded()
        let old = driver.findView(identifier: "aere.agentPane.notice.\(notice.id).tryAgain", in: window)
        XCTAssertTrue(old == nil || old!.isHiddenOrHasHiddenAncestor, "an old line has no link")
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
        XCTAssertNil(panes.chat, "switching to another profile's Space swaps the earlier profile's chat out")
        panes.select(first)  // retry the failed chat while the window shows Work
        XCTAssertTrue(panes.chat === first, "reselected the failed chat before retry")
        XCTAssertNotEqual(first.profileID, work.profileID)
        XCTAssertTrue(first.rest())
        rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
        XCTAssertTrue(first.send("Ship the fix", context: [], contextNames: nil))
        let failed = await waitUntil(timeout: 5) { first.hasFailed }
        XCTAssertTrue(failed, "first chat entered failed state before retry")
        XCTAssertTrue(panes.chat === first, "failed chat is still selected at retry")

        rig.launcher.startErrorsByKind = [:]
        let clientsBeforeRetry = rig.launcher.clients.count
        panes.retryFailedChat()
        let retried = await waitUntil(timeout: 8) {
            guard let next = panes.chat, next !== first,
                  rig.launcher.clients.count > clientsBeforeRetry,
                  let launched = rig.launcher.clients.last else { return false }
            return self.sentTexts(launched).contains("Ship the fix")
        }
        XCTAssertTrue(retried, "retry launched a replacement chat and resent the message")
        let client = try XCTUnwrap(rig.launcher.clients.last)
        let again = try XCTUnwrap(panes.chat)
        XCTAssertFalse(again === first, "retry replaced the failed chat")
        XCTAssertGreaterThan(rig.launcher.clients.count, clientsBeforeRetry, "retry launched a new client")
        let inPlan = await waitUntil(timeout: 5) { again.configOptions.first { $0.id == "mode" }?.currentValue == "plan" }
        XCTAssertTrue(inPlan, "retried chat restored Plan mode")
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

    // MARK: More chats than run at once

    func testOneMoreChatJustOpensAndTheOldestIdleOneSleeps() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []  // it reopens its chats
        AgentPaneController.maxAwake = 2
        defer { AgentPaneController.maxAwake = 8 }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        func talk(_ text: String) async throws -> AgentPaneChat {
            let last = panes.chat
            if last != nil { paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window) }
            _ = await waitUntil(timeout: 5) { panes.chat !== last && panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
            try await paneSend(text, controller: controller, window: window)
            return try XCTUnwrap(panes.chat)
        }
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("First chat", controller: controller, window: window)
        let first = try XCTUnwrap(panes.chat)
        _ = await paneWaitTurn(controller)
        // At work, and waiting for the person: these never sleep, however old.
        let busy = try await talk("[slow] keep going")
        _ = await waitUntil(timeout: 5) { busy.isRunning }
        let asking = try await talk("[ask] may I?")
        _ = await waitUntil(timeout: 10) { asking.pendingPermission != nil && first.phase == .resting }
        XCTAssertEqual(first.phase, .resting, "the idle one sleeps")
        XCTAssertFalse(first.entries.isEmpty, "and keeps what it shows")
        let last = try await talk("Last chat")
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(panes.chats.count, 4, "none was refused or closed")
        XCTAssertTrue(busy.isRunning)
        XCTAssertNotNil(asking.pendingPermission)
        XCTAssertEqual(last.phase, .ready)
        XCTAssertTrue(panes.chat === last)

        // Opened again it is read as it was; a message wakes it, and the one that is idle now sleeps instead.
        paneShowChat(controller, first)
        XCTAssertTrue(paneTranscriptText(controller).contains("First chat"))
        try await paneSend("Back again", controller: controller, window: window)
        _ = await waitUntil(timeout: 12) { first.phase == .ready && last.phase == .resting }
        XCTAssertTrue(paneTranscriptText(controller).contains("You said: Back again"))
        XCTAssertEqual(last.phase, .resting)
        XCTAssertTrue(busy.isRunning)
        XCTAssertNotNil(asking.pendingPermission)
        busy.cancel()
        asking.cancel()
        _ = await waitUntil(timeout: 5) { !busy.isBusy && !asking.isBusy }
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
