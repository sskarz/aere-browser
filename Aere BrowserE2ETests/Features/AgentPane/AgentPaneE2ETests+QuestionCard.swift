import AereAgentKit
import AppKit
import XCTest
@testable import Aere_Browser

/// (Question card, 2026-12-22) An agent's own question in the pane: the sheet that takes the message box's place, its
/// rows and keys, several picks, going back, and the "You answered" card.
extension AgentPaneE2ETests {
    private func questionCard(_ pane: AgentPaneView, _ text: String) async throws -> AgentPaneQuestionCard {
        _ = await waitUntil(timeout: 5) { pane.questionCard?.question.text == text }
        pane.layoutSubtreeIfNeeded()
        return try XCTUnwrap(pane.questionCard, text)
    }

    private func summary(_ chat: AgentPaneChat) -> (agent: String, answers: [AgentPaneCard.Answered])? {
        for entry in chat.entries.reversed() {
            if case .card(let card) = entry.kind, case .answered(let agent, let answers) = card.kind { return (agent, answers) }
        }
        return nil
    }

    func testQuestionsOfAFormAreSheetsInTheMessageBoxsPlace() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("[questions] go", controller: controller, window: window)

        let first = try await questionCard(pane, "Which channel?")
        XCTAssertTrue(pane.composerCard.isHidden, "the question stands where the message box was")
        XCTAssertEqual(first.sheetsBehind, 2)
        XCTAssertEqual(first.positionLabel.stringValue, "1 of 3")
        XCTAssertGreaterThanOrEqual(first.positionLabel.frame.width, first.positionLabel.intrinsicContentSize.width, "not cut off")
        XCTAssertEqual(first.choices.map(\.title), ["#releases", "#general"], "Recommended is a tag, not part of the label")
        XCTAssertTrue(first.choices[0].isRecommended)
        XCTAssertEqual(first.choices[0].detail, "Only release news")
        XCTAssertGreaterThanOrEqual(first.frame.minY, 0)
        XCTAssertLessThanOrEqual(pane.transcript.restingEnd, first.frame.minY, "below the chat, never over it")
        XCTAssertNotNil(driver.findView(identifier: "aere.agentPane.question.skip", in: window))
        await paneSnapshot(window, "agent-pane-question-one")
        paneClick(first.choices[0], in: window)

        // Several: ticks, then Next.
        let second = try await questionCard(pane, "What goes in it?")
        XCTAssertTrue(pane.composerCard.isHidden, "no message box in between")
        XCTAssertEqual(second.sheetsBehind, 1)
        XCTAssertEqual(client.answers, [.selected(optionID: "choice.0")])
        paneClick(second.choices[0], in: window)
        paneClick(second.choices[2], in: window)
        XCTAssertEqual(second.picked, [0, 2])
        let next = try XCTUnwrap(paneFind("aere.agentPane.question.send", in: window) as? NSButton)
        XCTAssertEqual(next.title, "Next · 2 picked")
        await paneSnapshot(window, "agent-pane-question-several")

        // Back: the first answer stands picked, and › keeps it. What was ticked and not sent is there again.
        paneClick(try paneFind("aere.agentPane.question.back", in: window), in: window)
        let again = try await questionCard(pane, "Which channel?")
        XCTAssertEqual(again.picked, [0])
        paneClick(try paneFind("aere.agentPane.question.forward", in: window), in: window)
        let secondAgain = try await questionCard(pane, "What goes in it?")
        XCTAssertEqual(secondAgain.picked, [0, 2])
        paneClick(secondAgain.choices[0], in: window)
        paneClick(secondAgain.choices[2], in: window)
        paneClick(secondAgain.choices[1], in: window)
        secondAgain.pressSend()

        // The last one is a secret: a hidden field, and nothing of it in the chat.
        let third = try await questionCard(pane, "Paste the webhook")
        XCTAssertEqual(third.sheetsBehind, 0)
        XCTAssertTrue(third.otherField is NSSecureTextField)
        await paneSnapshot(window, "agent-pane-question-secret")
        third.otherField?.stringValue = "hunter2"
        third.pressSend()
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.answers, [.selected(optionID: "choice.0"), .back, .keep, .answered(["Download link"]), .answered(["hunter2"])])
        XCTAssertNil(pane.permissionCard)
        XCTAssertFalse(pane.composerCard.isHidden, "the message box is back")
        let said = try XCTUnwrap(summary(chat))
        XCTAssertEqual(said.agent, chat.choice.displayName)
        XCTAssertEqual(said.answers.map(\.topic), ["Channel", "Contents", "Token"])
        XCTAssertEqual(said.answers.map(\.line), ["#releases", "Download link", "Answered (not shown)"])
        window.layoutIfNeeded()
        await paneSnapshot(window, "agent-pane-question-answered")

        // Folded with a click.
        let row = try XCTUnwrap(pane.transcript.answerRows.last)
        let open = row.height(forWidth: 400)
        paneClick(row.foldButton, in: window)
        XCTAssertTrue(row.isFolded)
        XCTAssertLessThan(row.height(forWidth: 400), open)
    }

    func testKeysOnlyMarkAChoiceAndReturnPicksIt() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0.3
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        try await paneSend("[question] go", controller: controller, window: window)
        let card = try await questionCard(pane, "Which date library?")
        XCTAssertTrue(window.firstResponder === card, "the message box had the keyboard: the card has it now")

        // Too soon, as when typing was under way: nothing is marked or answered.
        card.rearmGuard()
        driver.pressKey("1", keyCode: 18, in: window)
        XCTAssertNil(card.marked)
        let ready = await waitUntil { card.isGuardOver }
        XCTAssertTrue(ready)
        driver.pressKey("2", keyCode: 19, in: window)
        XCTAssertEqual(card.marked, 1)
        XCTAssertTrue(client.answers.isEmpty, "a number doesn't answer")
        driver.pressKey("t", keyCode: 17, in: window)
        XCTAssertNil(card.marked, "a letter takes the mark away")
        driver.pressKey("2", keyCode: 19, in: window)
        XCTAssertNil(card.marked, "a number among typed words marks nothing")
        driver.pressReturn(in: window)
        XCTAssertTrue(client.answers.isEmpty, "Return with nothing marked answers nothing")
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        XCTAssertEqual(card.marked, 0)
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        driver.pressKey("\u{F701}", keyCode: 125, in: window)
        XCTAssertNil(card.marked, "past the last choice: the person's own words")
        XCTAssertNotNil(card.otherField?.currentEditor())
        driver.pressKey("\u{F700}", keyCode: 126, in: window)
        XCTAssertEqual(card.marked, 1, "and back up")
        driver.pressReturn(in: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.answers, [.selected(optionID: "choice.1")])
        XCTAssertTrue(window.firstResponder === pane.composer, "the keyboard is back in the message box")
    }

    /// The message box is gone with its Stop button: the card has one. A question Aere asked for the agent (`ask_person`)
    /// holds no turn up, so the box stays under it.
    func testTheCardCanStopTheTurnAndAskPersonLeavesTheMessageBox() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("[questions] go", controller: controller, window: window)
        _ = try await questionCard(pane, "Which channel?")
        paneClick(try paneFind("aere.agentPane.question.stop", in: window), in: window)
        _ = await paneWaitTurn(controller)
        XCTAssertNil(pane.permissionCard)
        XCTAssertFalse(pane.composerCard.isHidden)
        XCTAssertNil(summary(chat))

        XCTAssertTrue(chat.askPerson(AgentChatQuestion(text: "Ship it?", options: [.init(label: "Yes"), .init(label: "No")])))
        let asked = try await questionCard(pane, "Ship it?")
        XCTAssertFalse(pane.composerCard.isHidden, "the person can write on")
        XCTAssertEqual(try paneFind("aere.agentPane.question.stop", in: window).isHidden, true, "nothing runs")
        paneClick(asked.choices[0], in: window)
        _ = await waitUntil { pane.permissionCard == nil }
        XCTAssertNil(pane.permissionCard)
    }

    /// (2026-12-22) Codex outside its Plan mode asks and doesn't wait: the same card, with the message box under it, and the
    /// answers go to it as a message.
    func testQuestionsCodexDoesNotWaitForAreOnTheCardToo() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("[later-questions] idle", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let first = try await questionCard(pane, "Which channel?")
        XCTAssertFalse(pane.composerCard.isHidden, "nothing waits: the person can write on")
        XCTAssertEqual(try paneFind("aere.agentPane.question.stop", in: window).isHidden, true, "nothing runs")
        XCTAssertEqual(first.sheetsBehind, 1)
        XCTAssertTrue(first.choices[0].isRecommended)
        chat.flush()
        window.layoutIfNeeded()
        let asked = try XCTUnwrap(chat.entries.firstIndex(where: \.isOnCard))
        XCTAssertEqual(pane.transcript.rows[asked].height(forWidth: 400), 0, "the card says it, not the chat too")
        await paneSnapshot(window, "agent-pane-question-not-waited-for")

        paneClick(first.choices[1], in: window)
        let second = try await questionCard(pane, "What should it say?")
        second.otherField?.stringValue = "Beta 46 is out"
        second.pressSend()
        _ = await waitUntil { client.prompts.count == 2 }
        _ = await paneWaitTurn(controller)
        guard case .text(let reply)? = client.prompts.last?.first else { return XCTFail("no reply") }
        XCTAssertEqual(AgentChatAsked.readable(reply), "Re: Which channel?\n#general\n\nRe: What should it say?\nBeta 46 is out")
        XCTAssertNil(pane.permissionCard)
        XCTAssertEqual(summary(chat)?.answers.map(\.line), ["#general", "Beta 46 is out"])
        chat.flush()
        window.layoutIfNeeded()
        let sent = try XCTUnwrap(chat.entries.firstIndex { $0.from == AgentPaneChat.codexAnswerSource })
        XCTAssertEqual(pane.transcript.rows[sent].height(forWidth: 400), 0, "\u{201C}You answered\u{201D} says it")
        await paneSnapshot(window, "agent-pane-question-not-waited-for-answered")
    }

    func testAMessageBeingWrittenStaysUnderTheQuestion() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        window.makeFirstResponder(pane.composer)
        pane.composer.string = "half a thought"
        XCTAssertTrue(chat.send("[question] go", context: [], contextNames: nil))
        let card = try await questionCard(pane, "Which date library?")
        XCTAssertFalse(pane.composerCard.isHidden)
        XCTAssertTrue(window.firstResponder === pane.composer, "typing goes on where it was")
        XCTAssertLessThanOrEqual(card.frame.maxY - AgentPaneQuestionCard.margins.bottom, pane.composerCard.frame.minY)
        XCTAssertEqual(pane.composer.string, "half a thought")

        // A short pane: the card stays in it, and its rows scroll.
        let size = window.frame.size
        window.setContentSize(NSSize(width: size.width, height: 360))
        window.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(card.frame.minY, 0)
        driver.pressKey("\u{1b}", keyCode: 53, in: window)
        _ = await paneWaitTurn(controller)
        XCTAssertNil(pane.permissionCard)
        XCTAssertNil(summary(chat), "a question that was stopped has no answers to show")
    }

    /// (2026-12-27) What is written in the message box under a question is the answer to it, as if it were typed in its "Something else…" row:
    /// the card goes, and the agent hears it once.
    func testAMessageUnderAskPersonsCardAnswersIt() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        try await paneSend("hello", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(chat.askPerson(AgentChatQuestion(text: "Save an API key?", options: [.init(label: "Yes"), .init(label: "No")], allowsOther: true)))
        _ = try await questionCard(pane, "Save an API key?")
        XCTAssertTrue(pane.composer.placeholder.hasPrefix("Answer "), pane.composer.placeholder)
        await paneSnapshot(window, "agent-pane-question-message-box")
        try await paneSend("use last week's", controller: controller, window: window)
        XCTAssertNil(chat.pendingPermission)
        _ = await waitUntil { pane.permissionCard == nil }
        XCTAssertNil(pane.permissionCard, "nothing is left to skip")
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.prompts.count, 2, "one message, nothing after it")
        XCTAssertTrue(paneTranscriptText(controller).contains("U: use last week's"))
        XCTAssertFalse(pane.composer.placeholder.hasPrefix("Answer "), pane.composer.placeholder)
    }

    /// The agent's own question, which came while something was being written: Return answers it, and queues nothing.
    func testAMessageUnderAQuestionThatHoldsTheTurnAnswersIt() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0.3
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let rig = paneRig()
        let (controller, window) = try paneWindow()
        let client = try await paneOpenChat(rig, in: controller, window: window)
        let pane = try paneView(controller)
        let chat = try XCTUnwrap(controller.agentPaneController.chat)
        window.makeFirstResponder(pane.composer)
        pane.composer.string = "Temporal"
        XCTAssertTrue(chat.send("[question] go", context: [], contextNames: nil))
        let card = try await questionCard(pane, "Which date library?")
        XCTAssertFalse(pane.composerCard.isHidden)
        let isOld = await waitUntil { card.isOldEnough }
        XCTAssertTrue(isOld)
        driver.pressReturn(in: window)
        _ = await paneWaitTurn(controller)
        XCTAssertEqual(client.answers, [.answered(["Temporal"])])
        XCTAssertEqual(client.prompts.count, 1)
        XCTAssertTrue(chat.queuedMessages.isEmpty)
        XCTAssertNil(pane.permissionCard)
        XCTAssertEqual(pane.composer.string, "")
        XCTAssertEqual(summary(chat)?.answers.map(\.line), ["Temporal"])
    }
}
