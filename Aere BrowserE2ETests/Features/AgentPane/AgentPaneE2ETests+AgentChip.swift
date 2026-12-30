@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agents redesign PR 2) The agent is a chip in the composer, not a first step: the pane opens on "What should we work
/// on?" with a new chat already started with the agent used last (else the first ready one). The agent menu lists only
/// ready agents; with none ready one quiet line goes to Settings ▸ AI Agents. Mid-chat the chip switches agent by
/// starting a new chat that gets a short summary (Hand to's note) as Aere's visible first message.
/// Snapshots: `agents-redesign-pr2-*-{light,dark}.png` (copied to docs/screenshots/agents-redesign/pr2/).
extension AgentPaneE2ETests {
    private func chipChoices() -> [AgentPaneAgentChoice] {
        [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneLauncher.installChoice(.antigravity, "Antigravity"),
            AgentPaneAgentChoice(kind: .copilot, displayName: "GitHub Copilot", isAvailable: true, unavailableReason: nil, models: []),
        ]
    }

    func testNewChatBoxStartsWithTheAgentUsedLast() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        rig.launcher.optionsByKind[.codex] = FakePaneChatClient.sampleOptions
        AgentPaneLastAgent.save(.codex)
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        let started = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        XCTAssertTrue(started, "the agent used last: \(String(describing: panes.chat?.choice.kind))")
        XCTAssertEqual(rig.launcher.clients.map(\.kind), [.codex], "one chat, started once")
        XCTAssertTrue(pane.showsEmpty, "the new chat box")
        let heading = try XCTUnwrap(driver.findView(identifier: "aere.agentPane.heading", in: window) as? NSTextField)
        XCTAssertEqual(heading.stringValue, "What should we work on?")
        XCTAssertEqual(pane.composer.placeholder, "Ask a question, or describe a job…")
        window.layoutIfNeeded()
        let chip = try paneFind("aere.agentPane.agentChip", in: window)
        XCTAssertFalse(chip.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(chip.accessibilityValue() as? String, "codex")
        let model = try paneFind("aere.agentPane.modelChip", in: window)
        let live = await waitUntil(timeout: 3) { (model as? AgentPanePillButton)?.title == "Sonnet 4.5" }
        XCTAssertTrue(live, "the model chip reads the agent's own models: \((model as? AgentPanePillButton)?.title ?? "-")")
        XCTAssertTrue(driver.findView(identifier: "aere.agentPane.chooser", in: window) == nil, "no chooser screen")
        await paneSnapshot(window, "agents-redesign-pr2-new-chat-light")
        await paneSnapshot(window, "agents-redesign-pr2-new-chat-dark")

        // Return sends: the box becomes the chat.
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertFalse(pane.showsEmpty)
        XCTAssertEqual(panes.chats.count, 1)

        // Nothing used last: the first ready agent in roster order.
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneLastAgent.defaultsKey)
        XCTAssertEqual(AgentPaneAgentPicking.defaultChoice(AgentPaneAgentPicking.ready(chipChoices(), signedOut: []), last: nil)?.kind,
                       .claude)
        XCTAssertEqual(AgentPaneAgentPicking.defaultChoice(AgentPaneAgentPicking.ready(chipChoices(), signedOut: [.claude]),
                                                           last: .claude)?.kind, .codex, "a signed-out agent used last isn't the default")
    }

    func testAgentMenuListsOnlyReadyAgents() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        AgentPaneLastAgent.save(.claude)
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        AgentPaneSignInMemory.set(.copilot, needsSignIn: true)  // (as after Copilot said it isn't signed in)
        let menu = try paneOpenMenu("agent", in: window)
        XCTAssertEqual(menu.rows.first?.item.title, "Pick an agent")
        let ids = menu.rows.map(\.item.id).filter { $0.hasPrefix("aere.agentPane.agent.") }
        XCTAssertEqual(ids, ["aere.agentPane.agent.claude", "aere.agentPane.agent.codex"],
                       "not installed (Antigravity) and signed out (Copilot) aren't offered")
        XCTAssertEqual(menu.row("aere.agentPane.agent.claude")?.item.detail, "Last used · ready")
        XCTAssertEqual(menu.row("aere.agentPane.agent.claude")?.item.isOn, true)
        XCTAssertEqual(menu.row("aere.agentPane.agent.codex")?.item.detail, "Ready · your ChatGPT sign-in")
        XCTAssertNotNil(menu.row("aere.agentPane.agent.codex")?.item.logo)
        XCTAssertEqual(menu.rows.last?.item.title, AgentPaneAgentPicking.pickFootnote)
        let words = menu.rows.map { "\($0.item.title) \($0.item.detail ?? "")" }.joined(separator: " ")
        for banned in ["Set it up", "Sign in", "Not on this Mac", "can't chat"] {
            XCTAssertFalse(words.contains(banned), "no setup in the pane: \(words)")
        }
        await paneSnapshot(window, "agents-redesign-pr2-agent-menu-light")
        await paneSnapshot(window, "agents-redesign-pr2-agent-menu-dark")

        // Picking another agent before the first message: the new chat starts again with it.
        let first = try XCTUnwrap(rig.launcher.clients.last)
        paneClick(try paneFind("aere.agentPane.agent.codex", in: window), in: window)
        let swapped = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        XCTAssertTrue(swapped)
        XCTAssertTrue(first.closed, "the empty chat gave way")
        XCTAssertEqual(panes.chats.count, 1)
    }

    func testNoAgentReadyShowsOneLineThatOpensSettings() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [AgentPaneLauncher.installChoice(.claude, "Claude Code"), AgentPaneLauncher.installChoice(.codex, "Codex")]
        var opened = 0
        AgentPaneController.testOpensSettings = { opened += 1 }
        let (controller, window) = try paneWindow()
        XCTAssertTrue(panePressShortcut(in: window))
        let pane = try paneView(controller)
        let shown = await waitUntil(timeout: 5) { controller.agentPaneController.choicesLoaded }
        XCTAssertTrue(shown)
        window.layoutIfNeeded()
        let line = try paneFind("aere.agentPane.noAgent", in: window)
        XCTAssertFalse(line.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual((line as? AgentPaneLinkButton)?.title, AgentPaneAgentPicking.noAgentLine)
        XCTAssertNil(controller.agentPaneController.chat, "nothing to start")
        XCTAssertTrue(rig.launcher.clients.isEmpty)
        XCTAssertNil(driver.findView(identifier: "aere.agentPane.agent.claude", in: window), "no agent rows, no setup buttons")
        await paneSnapshot(window, "agents-redesign-pr2-no-agent-light")
        await paneSnapshot(window, "agents-redesign-pr2-no-agent-dark")
        paneClick(line, in: window)
        XCTAssertEqual(opened, 1, "opens Settings ▸ AI Agents")
        _ = pane
    }

    /// (2026-12-27) No window, no big message: the chat stays, with one line where the other agent picks it up.
    func testSwitchingAgentMidChatGoesOnInPlace() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        rig.launcher.historyByKind = [.claude: [], .codex: []]  // both reopen their chats
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let old = try XCTUnwrap(panes.chat), rows = old.entries.count
        old.profileID = UUID()  // as when the window went to another profile's Space meanwhile

        let menu = try paneOpenMenu("agent", in: window)
        XCTAssertEqual(menu.rows.first?.item.title, "Switch agent")
        XCTAssertEqual(menu.row("aere.agentPane.agent.claude")?.item.detail, "Anthropic")
        XCTAssertEqual(menu.row("aere.agentPane.agent.codex")?.item.detail, "OpenAI")
        XCTAssertEqual(menu.rows.last?.item.title, AgentPickUp.footnote)
        await paneSnapshot(window, "agents-redesign-pr2-switch-agent-light")
        await paneSnapshot(window, "agents-redesign-pr2-switch-agent-dark")
        let transcript = try paneView(controller).transcript, drawn = transcript.measuredRows
        paneClick(try paneFind("aere.agentPane.agent.codex", in: window), in: window)
        let switched = await waitUntil(timeout: 5) { panes.chat !== old && panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        XCTAssertTrue(switched, "\(panes.chats.map(\.choice.kind))")
        XCTAssertNil(window.attachedSheet, "nothing is asked")
        let next = try XCTUnwrap(panes.chat)
        XCTAssertEqual(panes.agentSwitches, 1)
        XCTAssertEqual(panes.chats.count, 1, "one chat, not a second one beside it")
        XCTAssertEqual(next.projectKey, old.projectKey)
        XCTAssertEqual(next.profileID, old.profileID, "(#2415) not the window's logins")
        XCTAssertEqual(next.entries.count, rows + 1, "all that was said, and the line")

        XCTAssertLessThan(transcript.measuredRows - drawn, 2 * (rows + 1), "drawn once: a second time the line is there at once, its pen cut off")

        // The line, and what it opens to. No bubble.
        let line = try XCTUnwrap(transcript.pickUpRows.first)
        XCTAssertEqual(transcript.pickUpRows.count, 1)
        XCTAssertEqual(line.line, "Codex picks up")
        XCTAssertEqual(line.agents, .init(before: "Claude Code", now: "Codex"))
        XCTAssertEqual(line.frame.height, AgentPickUpRow.lineHeight)
        XCTAssertFalse(line.isOpen)
        await paneSnapshot(window, "agent-picks-up-light")
        await paneSnapshot(window, "agent-picks-up-dark")
        paneClick(try paneFind("aere.agentPane.pickUp.\(line.entry.id)", in: window), in: window)
        XCTAssertTrue(line.isOpen)
        XCTAssertEqual(line.told.first?.row, .asked)
        XCTAssertEqual(line.told.first?.text, "rename the export button")
        XCTAssertTrue(line.told.contains { $0.row == .gotTo })
        XCTAssertGreaterThan(line.frame.height, AgentPickUpRow.lineHeight + 20)
        await paneSnapshot(window, "agent-picks-up-open-light")
        await paneSnapshot(window, "agent-picks-up-open-dark")
        paneClick(try paneFind("aere.agentPane.pickUp.\(line.entry.id)", in: window), in: window)
        XCTAssertFalse(line.isOpen)

        // Nothing went to it yet: picking the one before again takes it back.
        let codex = try XCTUnwrap(rig.launcher.clients.last)
        XCTAssertEqual(codex.kind, .codex)
        XCTAssertEqual(codex.prompts.count, 0, "it waits for the person")
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.kind), [.claude], "kept as it was until then")
        panes.agentPicked(.claude)
        let isBack = await waitUntil(timeout: 5) { panes.chat === old }
        XCTAssertTrue(isBack)
        XCTAssertEqual(panes.chats.count, 1)
        XCTAssertEqual(old.entries.count, rows)
        XCTAssertTrue(transcript.pickUpRows.isEmpty)
        XCTAssertFalse(EarlierChats.has(old.projectKey))
        try await paneSend("in the toolbar too", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(rig.launcher.clients.last?.kind, .claude, "it goes on as if nothing had been")
        XCTAssertEqual(rig.launcher.clients.last?.prompts.last.map { "\($0)".contains("Picking up from") }, false)

        // The next message goes with the note, in one turn, and the chat is Codex's.
        try paneView(controller).composer.string = "and make it"
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 5) { panes.chat !== old && panes.chat?.phase == .ready }
        XCTAssertEqual(try paneView(controller).composer.string, "and make it", "what was being written stays in the box")
        try paneView(controller).composer.string = ""
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let went = try XCTUnwrap(rig.launcher.clients.last), last = try XCTUnwrap(panes.chat)
        XCTAssertEqual(went.kind, .codex)
        XCTAssertEqual(went.prompts.count, 1)
        XCTAssertTrue(went.allSentText.contains("What it was asked:\nrename the export button"), went.allSentText)
        XCTAssertTrue(went.allSentText.contains("What it was asked last:\nin the toolbar too"), went.allSentText)
        XCTAssertTrue(went.allSentText.contains("and make it blue"), went.allSentText)
        XCTAssertNil(went.sessionOptions?.model, "the agent's own default model, nothing set by Aere")
        XCTAssertFalse(last.isTakingOver)
        XCTAssertEqual(old.phase, .closed)
        let list = AgentPaneRecentChats.load().filter { $0.wireKey == last.projectKey }
        XCTAssertEqual(list.map(\.kind), [.codex], "one row, Codex's now")
        XCTAssertEqual(list.first?.sessionsBefore.map(\.kind), [.claude], "deleted with it")
    }

    /// Claude Code was cut off in the middle: Codex carries on by itself, and what waited goes on.
    func testAnAgentThatWasCutOffIsCarriedOnAtOnce() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("[slow] rename the export button", controller: controller, window: window)
        let old = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { old.entries.contains { if case .agent = $0.kind { true } else { false } } }
        XCTAssertTrue(old.wasCutOff)
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 8) { panes.chat !== old && rig.launcher.clients.last?.kind == .codex && rig.launcher.clients.last?.prompts.count == 1 }
        let codex = try XCTUnwrap(rig.launcher.clients.last), next = try XCTUnwrap(panes.chat)
        XCTAssertEqual(codex.prompts.count, 1, "nobody had to write")
        XCTAssertTrue(codex.allSentText.hasSuffix(AgentPickUp.carryOn), codex.allSentText)
        XCTAssertEqual(try paneView(controller).transcript.pickUpRows.map(\.line), ["Codex picks up"])
        XCTAssertFalse(next.isTakingOver)
        XCTAssertFalse(old.isBusy, "two agents never work at once")
        next.cancel()
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(old.phase, .closed, "it goes with the first turn")

        // One that had answered everything isn't.
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertFalse(next.wasCutOff)
    }

    /// The picked agent doesn't start: the line and why, and the one before is a pick away.
    func testAnAgentThatCantPickUpLeavesTheChatAsItWas() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let first = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let old = try XCTUnwrap(panes.chat), saved = AgentPaneRecentChats.load()
        rig.launcher.startErrorsByKind[.codex] = .launchFailed("The agent stopped (exit 1).")
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 8) { panes.chat !== old && panes.chat?.hasFailed == true }
        let failed = try XCTUnwrap(panes.chat)
        XCTAssertTrue(failed.isTakingOver)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), saved.map(\.sessionID))

        // Written all the same: it starts again, with the note.
        rig.launcher.startErrorsByKind = [:]
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("and make it blue", in: window)
        driver.pressReturn(in: window)
        let went = await waitUntil(timeout: 8) { rig.launcher.clients.last?.kind == .codex && rig.launcher.clients.last?.prompts.count == 1 && panes.chat?.isBusy == false }
        XCTAssertTrue(went)
        XCTAssertTrue(rig.launcher.clients.last?.allSentText.contains("rename the export button") == true)
        XCTAssertEqual(try paneView(controller).transcript.pickUpRows.count, 1)
        XCTAssertEqual(panes.chats.count, 1)
        XCTAssertFalse(first.isAlive, "the one before is let go of once Codex has the chat")
    }

    /// (Review) Another agent is picked before the first one got anything: only the last pick counts, and it can look up what was said.
    func testTheLastPickCounts() async throws {
        let rig = paneRig()
        let kinds: [AgentPaneAgentKind] = [.claude, .codex, .antigravity]
        rig.launcher.choiceList = kinds.map { AgentPaneAgentChoice(kind: $0, displayName: AereAgent(kind: $0).displayName, isAvailable: true, unavailableReason: nil, models: []) }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let old = try XCTUnwrap(panes.chat)
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .codex && panes.chat?.phase == .ready }
        panes.agentPicked(.antigravity)
        _ = await waitUntil(timeout: 5) { panes.chat?.choice.kind == .antigravity && panes.chat?.phase == .ready }
        let last = try XCTUnwrap(panes.chat)
        XCTAssertTrue(last.before === old)
        XCTAssertEqual(try paneView(controller).transcript.pickUpRows.map(\.agents), [.init(before: "Claude Code", now: AereAgent(kind: .antigravity).displayName)])
        let kept = await EarlierChats.record(last.projectKey)
        XCTAssertEqual(kept?.parts.count, 1, "the note says to look there")

        // Picked while the turn of the one before still stops.
        panes.agentPicked(.claude)
        _ = await waitUntil(timeout: 5) { panes.chat === old }
        try await paneSend("[slow] and make it blue", controller: controller, window: window)
        _ = await waitUntil(timeout: 5) { old.isRunning }
        let codexes = rig.launcher.clients.filter { $0.kind == .codex }.count
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 5) { old.isSetAside || panes.chat !== old }
        panes.agentPicked(.antigravity)
        _ = await waitUntil(timeout: 8) { panes.chat?.choice.kind == .antigravity && panes.chat?.isTakingOver == false }
        XCTAssertEqual(panes.chat?.choice.kind, .antigravity)
        XCTAssertTrue(rig.launcher.clients.filter { $0.kind == .codex }.dropFirst(codexes).allSatisfy { $0.prompts.isEmpty }, "Codex was told nothing")
        XCTAssertEqual(panes.chats.count, 1)
        panes.chat?.cancel()
        _ = await paneWaitTurn(controller)
    }

    /// (Second review) What the coordinator sent on while an agent was starting goes to the one that has the chat in the end, with its file.
    func testWhatWaitedGoesToTheLastPick() async throws {
        let rig = paneRig()
        let kinds: [AgentPaneAgentKind] = [.claude, .codex, .antigravity]
        rig.launcher.choiceList = kinds.map { AgentPaneAgentChoice(kind: $0, displayName: AereAgent(kind: $0).displayName, isAvailable: true, unavailableReason: nil, models: []) }
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        let client = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let old = try XCTUnwrap(panes.chat), told = client.prompts.count
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aere-forward-\(UUID().uuidString).txt")
        try Data("blue".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let file = AgentPaneAttachment(id: UUID(), name: "colors.txt", mimeType: "text/plain", byteCount: 4, fileURL: url)

        rig.launcher.holdsStart = true
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 5) { panes.chat !== old && panes.chat?.phase == .starting }
        let starting = try XCTUnwrap(panes.chat)
        XCTAssertTrue(starting.deliver("and use these colors", from: AgentPaneChat.forwardedSource, forward: AgentPaneForward(files: [file], key: "forward-1")))
        rig.launcher.holdsStart = false
        panes.agentPicked(.antigravity)
        _ = await waitUntil(timeout: 8) { panes.chat?.choice.kind == .antigravity && panes.chat?.isTakingOver == false }
        _ = await paneWaitTurn(controller)
        let last = try XCTUnwrap(panes.chat)
        let sent = last.entries.filter { $0.from == AgentPaneChat.forwardedSource }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.attachments.count, 1)
        XCTAssertTrue(sent.first?.attachments.allSatisfy { FileManager.default.fileExists(atPath: $0.fileURL.path) } ?? false)
        XCTAssertEqual(client.prompts.count, told, "Claude Code wasn't told")
        rig.launcher.clients.forEach { $0.releaseStart() }
    }

    /// (Second review) Picking an agent in one chat leaves the switch of another alone.
    func testTwoChatsSwitchAtOnce() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let first = try XCTUnwrap(panes.chat)
        let second = try XCTUnwrap(panes.startChat(rig.launcher.choiceList[0], workplace: AgentChatWorkplace.none, firstMessage: ("make it blue", "Codex")))
        _ = await waitUntil(timeout: 8) { second.phase == .ready && second.lastTurnEndedAt != nil }
        let codex = try XCTUnwrap(rig.launcher.choiceList.first { $0.kind == .codex })
        panes.switchAgent(of: first, to: codex)
        panes.switchAgent(of: second, to: codex)
        _ = await waitUntil(timeout: 8) { panes.chats.allSatisfy { $0.choice.kind == .codex } }
        XCTAssertEqual(panes.chats.map(\.choice.kind), [.codex, .codex])
    }

    /// (Review) A message the picked agent didn't take isn't lost when the one before is picked again.
    func testAMessageTheNextAgentRefusedComesBack() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        _ = try await paneOpenChat(rig, in: controller, window: window)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let old = try XCTUnwrap(panes.chat), rows = old.entries.count
        panes.agentPicked(.codex)
        _ = await waitUntil(timeout: 5) { panes.chat !== old && panes.chat?.phase == .ready }
        try await paneSend("[signed-out] and make it blue", controller: controller, window: window)
        let refused = try XCTUnwrap(panes.chat)
        _ = await waitUntil(timeout: 5) { !refused.isBusy && refused.turnProblem != nil }
        XCTAssertTrue(refused.isTakingOver)
        panes.agentPicked(.claude)
        _ = await waitUntil(timeout: 5) { panes.chat === old }
        XCTAssertEqual(old.entries.count, rows)
        XCTAssertEqual(try paneView(controller).composer.string, "[signed-out] and make it blue")
    }

    /// (PR 2 review) In a project Space the new chat box is not a thread: no number, not listed, and a thread that
    /// starts (here "@claude …") takes its place instead of sitting beside it.
    func testProjectNewChatBoxIsNotAThreadAndGivesWayToOne() async throws {
        let rig = paneRig()
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let folder = try makePlainFolder("box-tool")
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        let panes = controller.agentPaneController
        if !controller.isAgentPaneOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        let boxed = await waitUntil(timeout: 8) { panes.chat?.projectSpaceID == space.id && panes.chat?.phase == .ready }
        XCTAssertTrue(boxed, "the box is the project's: \(String(describing: panes.chat?.projectSpaceID))")
        let box = try XCTUnwrap(panes.chat)
        XCTAssertNil(box.projectThreadNumber, "no number before a message")
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty, "not a thread yet")
        // (PR 4) The project's box is its coordinator chat: it stays when a thread starts.
        XCTAssertTrue(box.isCoordinator)

        controller.startAgentThread(.claude, task: "add a --version flag")
        let started = await waitUntil(timeout: 8) { rig.launcher.clients.last?.prompts.count == 1 }
        XCTAssertTrue(started)
        XCTAssertTrue(panes.chats.contains { $0 === box }, "the coordinator chat stays")
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).count, 1)
        XCTAssertEqual(ProjectSpaces.threads(in: space.id).first?.projectThreadNumber, 1, "the first thread is t1")
    }

    /// (2026-12-27) A chat in its own copy goes on in it: the one before doesn't work any more, so what it hadn't committed isn't lost.
    func testSwitchingInAnOwnCopyGoesOnInThatCopy() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = chipChoices()
        let project = try makeGitProject("switchy")
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        AgentPaneController.testFolderPanelResult = project
        let (controller, window) = try paneWindow()
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        try await panePickAgent(.claude, window: window)
        panePickFolder(controller)
        let inCopy = await waitUntil(timeout: 20) { panes.chat?.phase == .ready && panes.chat?.workplace.copy != nil }
        XCTAssertTrue(inCopy)
        let old = try XCTUnwrap(panes.chat)
        try await paneSend("rename the export button", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        panes.agentPicked(.codex)
        let switched = await waitUntil(timeout: 20) { panes.chat !== old && panes.chat?.phase == .ready && panes.chat?.workplace.copy != nil }
        XCTAssertTrue(switched, "\(String(describing: panes.chat?.workplace))")
        let new = try XCTUnwrap(panes.chat)
        let copy = try XCTUnwrap(new.workplace.copy)
        XCTAssertEqual(copy, old.workplace.copy)
        XCTAssertEqual(new.workplace.branch, old.workplace.branch)
        XCTAssertFalse(old.isBusy)
        try await paneSend("and make it blue", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(old.phase, .closed)
        var isThere: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path, isDirectory: &isThere) && isThere.boolValue, "it isn't removed with the one before")
        paneCloseChat(controller)
    }
}
