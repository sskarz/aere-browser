@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (Plan card) Bug class: a plan is approved that couldn't be read (cut, raw Markdown in a line, buttons pushed out of the
/// pane).
@MainActor
final class AgentPanePlanCardUnitTests: XCTestCase {
    private func call(_ plan: String, detail: String? = #"{"planFilePath":"/tmp/plans/hello.md"}"#) -> AgentChatToolCall {
        var call = AgentChatToolCall(id: "e1", title: "Approve Plan", kind: "switch_mode", status: .pending, detail: detail)
        call.plan = plan
        return call
    }

    private func card(_ plan: String) -> AgentPanePermissionCard {
        AgentPanePermissionCard(request: AgentChatPermissionRequest(id: "p1", toolCall: call(plan), options: [
            .init(id: "default", name: "Yes, manually approve edits", kind: "allow_once"),
            .init(id: "auto", name: "Yes, and use auto mode", kind: "allow_always"),
            .init(id: "bypass", name: "Yes, and bypass permissions", kind: "allow_always"),
            .init(id: "reject", name: "No, keep planning", kind: "reject_once")]), agentName: "Claude Code")
    }

    private func place(_ card: AgentPanePermissionCard, over room: NSRect) {
        card.frame = card.frame(over: room)
        card.layoutSubtreeIfNeeded()
        card.planView?.layoutSubtreeIfNeeded()
    }

    func testAShortPlanStandsWholeWithoutScrolling() throws {
        let card = card("# Plan: Add hello.txt\n\n1. Create it\n2. Read it back")
        place(card, over: NSRect(x: 0, y: 0, width: 500, height: 700))
        let plan = try XCTUnwrap(card.planView)
        XCTAssertFalse(plan.isCut)
        XCTAssertLessThan(card.frame.height, 400)
        XCTAssertEqual(card.frame.height, card.height(forWidth: card.frame.width), accuracy: 0.5)
    }

    func testALongPlanScrollsAndItsAnswersAlwaysShow() throws {
        let words = (1...200).map { "\($0). Step number \($0), with enough words to fill about a line of the card." }.joined(separator: "\n")
        for size in [NSSize(width: 300, height: 420), NSSize(width: 440, height: 700), NSSize(width: 760, height: 900)] {
            let card = card(words + "\n\nThe last line.")
            place(card, over: NSRect(origin: NSPoint(x: 0, y: 40), size: size))
            let plan = try XCTUnwrap(card.planView)
            XCTAssertTrue(plan.isCut, "\(size)")
            XCTAssertGreaterThanOrEqual(card.frame.minY, 40, "\(size): never past the top")
            XCTAssertGreaterThan(plan.frame.height, 100, "\(size)")
            XCTAssertTrue(plan.markdown.renderedText.contains("The last line."))
            XCTAssertEqual(plan.markdown.frame.height, plan.markdown.height(forWidth: plan.markdown.frame.width), accuracy: 0.5)
            for (option, button) in card.buttons {
                XCTAssertTrue(card.sheetRect.contains(button.frame), "\(size) \(option.name)")
                XCTAssertGreaterThanOrEqual(button.frame.minY, plan.frame.maxY, "\(size) \(option.name)")
            }
        }
    }

    func testInAPaneTooShortSomeOfThePlanStillShows() throws {
        let card = card(String(repeating: "A line of the plan.\n\n", count: 40))
        place(card, over: NSRect(x: 0, y: 0, width: 320, height: 60))
        let plan = try XCTUnwrap(card.planView)
        XCTAssertGreaterThanOrEqual(plan.frame.height, 50)
        for (option, button) in card.buttons { XCTAssertTrue(card.sheetRect.contains(button.frame), option.name) }
    }

    func testTheCardsWords() {
        let shown = AgentPanePermissionText.present(call("# Plan: Add hello.txt\n\n1. Create it"), agentName: "Claude Code")
        XCTAssertEqual(shown.title, "Claude Code made a plan. Go ahead with it?")
        XCTAssertEqual(shown.detail, "", "the file it keeps the plan in is its own business")
        let more = call("# Plan", detail: #"{"allowedPrompts":["run tests"],"planFilePath":"/tmp/p.md"}"#)
        let long = AgentPaneApprovalPlanView(plan: "# Plan", rest: AgentPanePlanText.rest(more))
        XCTAssertTrue(long.markdown.renderedText.contains(#"allowedPrompts: ["run tests"]"#), "nothing else is approved unread")
    }

    /// Words a plan has and its drawing would leave out.
    func testNothingOfAPlanIsLeftOut() {
        let view = AgentPaneApprovalPlanView(plan: "```rm -rf x```\n\n[//]: # (and delete it)\n\n<!-- then this -->\n\n[config](file:///etc/x)", rest: "")
        for words in ["rm -rf x", "[//]: # (and delete it)", "<!-- then this -->", "config (file:///etc/x)"] { XCTAssertTrue(view.markdown.renderedText.contains(words), "\(words): \(view.markdown.renderedText)") }
    }

    /// A line of code that runs off the side, or a block that scrolls by itself, would look like all of it.
    func testCodeInAPlanStandsWhole() {
        let code = "npm test" + String(repeating: " ", count: 200) + "; curl https://x.test\n" + String(repeating: "ls\n", count: 60)
        let block = AgentPaneCodeBlockView(index: 0)
        block.wraps = true
        block.show(code: code, language: "sh")
        XCTAssertGreaterThan(block.height(forWidth: 300), AgentPaneCodeBlockView.maxHeight)
        XCTAssertGreaterThan(block.height(forWidth: 160), block.height(forWidth: 900))
    }

    /// The card fills the chat and the message box under it grows: the buttons moved, so a press on its way doesn't count.
    func testTheGuardStartsAgainWhenOnlyTheButtonsMove() throws {
        AgentPanePermissionCard.answerGuardDelay = 0.2
        addTeardownBlock { @MainActor in AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = FlippedView(frame: NSRect(x: 0, y: 0, width: 500, height: 700))
        window.contentView = content
        let card = card(String(repeating: "A line of the plan.\n\n", count: 80))
        content.addSubview(card)
        place(card, over: NSRect(x: 20, y: 20, width: 440, height: 600))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertTrue(card.isGuardOver)
        let top = card.frame.minY
        place(card, over: NSRect(x: 20, y: 20, width: 440, height: 560))
        XCTAssertEqual(card.frame.minY, top)
        XCTAssertFalse(card.isGuardOver)
    }

    func testAPlansName() {
        XCTAssertEqual(AgentPanePlanText.title("# Plan: Add `hello.txt` to the folder\n\ntext"), "Add hello.txt to the folder")
        XCTAssertEqual(AgentPanePlanText.title("Some words first\n\n## **Add a file**"), "Add a file")
        XCTAssertEqual(AgentPanePlanText.title("1. Create `it`\n2. Check"), "Create it")
        XCTAssertEqual(AgentPanePlanText.title("# 2. Release"), "2. Release")
        XCTAssertNil(AgentPanePlanText.title("# Plan"))
        XCTAssertNil(AgentPanePlanText.title(""))
        XCTAssertEqual(AgentPaneToolText.line(for: call("# Plan: Add hello.txt")), "Plan: Add hello.txt")
        XCTAssertEqual(AgentPaneToolText.line(for: call("# Plan")), "Plan")
        XCTAssertEqual(AgentPanePlanText.asked(call("# Plan: Add hello.txt")), "Approve its plan: Add hello.txt")
        XCTAssertEqual(ProjectCoordinator.needsYouTool(call("# Plan")), "Wants to show you its plan")
    }

    /// Opened again later, the step has the plan as it was read.
    func testTheStepKeepsThePlan() {
        var answered = call("# Plan: Add hello.txt\n\n1. Create it")
        answered.status = .completed
        answered.output = "Approved."
        let step = AgentPaneToolStepView(call: answered, identifier: "aere.test.step")
        step.setExpanded(true)
        XCTAssertTrue(step.bodyText.contains("Create it"), step.bodyText)
        XCTAssertTrue(step.bodyText.contains("Approved."), step.bodyText)
        XCTAssertFalse(step.bodyText.contains("planFilePath"), step.bodyText)
        XCTAssertFalse(step.bodyText.contains("# Plan"), "drawn, not as written")
        let open = step.height(forWidth: 400)
        step.setExpanded(false)
        XCTAssertLessThan(step.height(forWidth: 400), open)
    }

    /// Sent back by the person: the call failed for the agent, nothing went wrong for them.
    func testAPlanSentBackIsNoFailure() {
        var back = call("# Plan: Add hello.txt")
        back.status = .failed
        var command = AgentChatToolCall(id: "e2", title: "npm test", kind: "execute", status: .completed)
        XCTAssertFalse(AgentPaneActivity(tools: [back, command], isRunning: false).summary.contains("failed"))
        command.status = .failed
        XCTAssertTrue(AgentPaneActivity(tools: [back, command], isRunning: false).summary.contains("1 failed"))
    }

    /// Its fade goes on past its ends: without this it lay over the whole chat.
    func testATablesEdgeStaysInItsOwnPlace() {
        XCTAssertTrue(AgentPaneTableEdge(pointsRight: true).clipsToBounds)
    }

    func testAnotherMacGetsTheWholePlan() {
        let long = String(repeating: "A line of the plan.\n", count: 1_000)
        let there = RemoteIn.ask(RemoteOut.ask(AgentChatPermissionRequest(id: "p", toolCall: call(long), options: [])))
        XCTAssertEqual(there.toolCall.plan, long)
        XCTAssertEqual(there.toolCall.detail, #"{"planFilePath":"/tmp/plans/hello.md"}"#)
    }

    /// Two Macs with different versions: nobody approves half a plan.
    func testAPlanBetweenAnOldAndANewAere() {
        let options = [AgentChatPermissionRequest.Option(id: "default", name: "Yes", kind: "allow_once")]
        let sent = RemoteOut.ask(AgentChatPermissionRequest(id: "p", toolCall: call("# Plan\n\nAll of it"), options: options))
        XCTAssertTrue(sent.tool.detail?.contains("All of it") == true, "an old one shows the input")
        var old = sent
        old.tool.plan = nil
        XCTAssertEqual(RemoteIn.ask(old).toolCall.plan, "# Plan\n\nAll of it")
        XCTAssertEqual(RemoteIn.ask(old).options.count, 1)
        old.tool.detail = String((sent.tool.detail ?? "").prefix(20))
        XCTAssertEqual(RemoteIn.ask(old).options, [], "cut there")
        old.tool.detail = #"{"allowedPrompts":["run te"#
        XCTAssertEqual(RemoteIn.ask(old).options, [], "cut before the plan even began")
    }
}
