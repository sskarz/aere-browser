@testable import Aere_Browser
@testable import AereAgentKit
import Foundation
import XCTest

/// (2026-12-17, "Add message queueing and interrupt to agent chats") Writing while the agent works: each harness's keys,
/// what goes into the turn (steering) and what waits for it, take back / edit / remove / send now, and what a stop, a
/// failure or an ended chat does with what was queued. The rules per harness are in `AgentPaneQueue.swift`.
@MainActor
final class AgentPaneQueueUnitTests: AereUnitTestCase {
    override func setUp() async throws {
        try await super.setUp()
        AgentRunSlots.shared.resetForTests()
        AgentRunSlots.shared.kernelLevelOverride = { .normal }  // (whatever this Mac's memory is like)
        addTeardownBlock { MainActor.assumeIsolated { AgentRunSlots.shared.resetForTests() } }
    }

    /// An agent whose turns the test ends, that remembers its prompts and steers, and answers steers as told.
    private final class FakeAgent: AgentChatClient, @unchecked Sendable {
        let events: AsyncStream<AgentChatEvent>
        private let feed: AsyncStream<AgentChatEvent>.Continuation
        private let lock = NSLock()
        private var turn: CheckedContinuation<AgentChatStopReason, any Error>?
        private var sent: [String] = []
        private var steered: [String] = []
        private var said: [AgentChatPermissionAnswer] = []
        private var steerAnswer: AgentChatSteerOutcome = .joinedTurn
        private var heldSteers: [CheckedContinuation<AgentChatSteerOutcome, Never>] = []
        /// Steers get no answer until `answerHeldSteers` (a slow agent).
        var holdsSteers = false
        let sendsTurnEnded = false

        init() { (events, feed) = AsyncStream.makeStream() }
        func start() async throws -> AgentChatAgentInfo { .init(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
            let text = Self.text(content)
            return try await withCheckedThrowingContinuation { next in lock.withLock { sent.append(text); told.append(text); turn = next } }
        }
        func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome {
            let answer: AgentChatSteerOutcome? = lock.withLock {
                steered.append(Self.text(content))
                told.append(Self.text(content))
                return holdsSteers ? nil : steerAnswer
            }
            if let answer { return answer }
            return await withCheckedContinuation { next in lock.withLock { heldSteers.append(next) } }
        }
        /// What was allowed, in one line with the prompts and steers after it ("yes 1", …). The answers wait for `takeYeses`.
        var heard: [String] { lock.withLock { told } }
        private var told: [String] = []
        private var yeses: [CheckedContinuation<Void, Never>] = []
        var holdsYeses = false
        var refuses: Set<String> = []
        func allowHeld(_ approval: Data) async throws {
            let id = String(decoding: approval, as: UTF8.self)
            if lock.withLock({ holdsYeses }) {
                await withCheckedContinuation { next in lock.withLock { yeses.append(next); told.append("yes " + id) } }
            } else {
                lock.withLock { told.append("yes " + id) }
            }
            if refuses.contains(id) { throw Boom() }
        }
        func takeYeses() {
            let waiting = lock.withLock { defer { (yeses, holdsYeses) = ([], false) }; return yeses }
            waiting.forEach { $0.resume() }
        }
        func answerHeldSteers(_ outcome: AgentChatSteerOutcome) {
            let waiting = lock.withLock { defer { heldSteers = [] }; return heldSteers }
            waiting.forEach { $0.resume(returning: outcome) }
        }
        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async { lock.withLock { said.append(answer) } }
        var answers: [AgentChatPermissionAnswer] { lock.withLock { said } }
        /// The test ends the turn that was cancelled.
        var holdsCancel = false
        private var cancelCalls = 0
        var cancels: Int { lock.withLock { cancelCalls } }
        func cancel() async {
            lock.withLock { cancelCalls += 1 }
            if !holdsCancel { end(.success(.cancelled)) }
        }
        func close() async { end(.failure(AgentChatError.closed)) }
        var prompts: [String] { lock.withLock { sent } }
        var steers: [String] { lock.withLock { steered } }
        func answerSteers(_ outcome: AgentChatSteerOutcome) { lock.withLock { steerAnswer = outcome } }
        func say(_ event: AgentChatEvent) { feed.yield(event) }
        func end(_ result: Result<AgentChatStopReason, any Error>) {
            let done = lock.withLock { defer { turn = nil }; return turn }
            done?.resume(with: result)
        }
        static func text(_ content: [AgentChatContent]) -> String {
            content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
        }
    }

    private struct Boom: Error {}

    // MARK: Codex's questions (they hold no turn, 2026-12-22)

    private func codexQuestions(_ id: String = "call_1") -> AgentChatAsked {
        AgentChatAsked(id: id, questions: [
            AgentChatQuestion(text: "Which channel?", options: [.init(label: "#releases (Recommended)"), .init(label: "#general")], allowsOther: true),
            AgentChatQuestion(text: "What should it say?", options: [], allowsOther: true),
        ], text: "Which channel?\n- #releases (Recommended)\n- #general\n\nWhat should it say?")
    }

    private func answered(_ chat: AgentPaneChat) -> [[String]] {
        chat.entries.compactMap { entry in
            if case .card(let card) = entry.kind, case .answered(_, let answers) = card.kind { answers.map(\.line) } else { nil }
        }
    }

    /// The person's answers go into the turn that runs; what the card says isn't said again in the chat.
    func testAnswersToCodexsQuestionsGoIntoTheRunningTurn() async throws {
        let settles = AgentPaneChat.settlesStreamingText
        AgentPaneChat.settlesStreamingText = true
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneChat.settlesStreamingText = settles } }
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        let form = codexQuestions()
        agent.say(.messageChunk("Drafting it."))
        agent.say(.asked(form))
        agent.say(.asked(form))
        agent.say(.messageChunk("Meanwhile I check the links."))
        let shown = await until { chat.entries.count == 4 && chat.pendingPermission != nil }
        XCTAssertTrue(shown, "\(chat.entries)")
        XCTAssertEqual(chat.entries.map(\.isOnCard), [false, false, true, false], "the questions in their own row, once")
        XCTAssertEqual(chat.localQuestions.count, 1, "it holds no turn")

        // Answered, back, changed, and on: the agent hears only the end of it.
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.0")
        XCTAssertEqual(chat.pendingPermission?.question?.text, "What should it say?", "the next one is there at once")
        chat.moveInQuestions(requestID: chat.pendingPermission?.id, .back)
        XCTAssertEqual(chat.pendingPermission?.question?.earlierAnswer, ["#releases (Recommended)"])
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.1")
        XCTAssertEqual(agent.steers, [])
        chat.answerQuestion(requestID: chat.pendingPermission?.id, words: ["Beta 46 is out"])
        XCTAssertNil(chat.pendingPermission)
        XCTAssertTrue(chat.localQuestions.isEmpty)
        let steered = await until { agent.steers.count == 1 }
        XCTAssertTrue(steered)
        XCTAssertEqual(agent.steers.first, form.reply([["#general"], ["Beta 46 is out"]]))
        XCTAssertEqual(answered(chat), [["#general", "Beta 46 is out"]])
        let message = try XCTUnwrap(chat.entries.first { $0.from == AgentPaneChat.codexAnswerSource })
        XCTAssertEqual(message.kind, .user(text: "Re: Which channel?\n#general\n\nRe: What should it say?\nBeta 46 is out", context: nil))
        XCTAssertTrue(AgentPaneChat.isShownByCard(message))
        XCTAssertTrue(chat.latestMessageIsThePersons, "the work is still what the person asked for")
        XCTAssertTrue(chat.personQueue.isEmpty)
        // It was in the middle of a sentence: the answer doesn't cut it in two.
        agent.say(.messageChunk(" All of them work."))
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(chat.entries.last?.kind, .agent(text: "Meanwhile I check the links. All of them work."))
        XCTAssertEqual(chat.entries.filter { if case .agent = $0.kind { true } else { false } }.count, 3)
        XCTAssertEqual(agent.prompts, ["First"], "nothing more to send")
    }

    /// (Play-test, 2026-12-29: "Appro", "demo added to Play", "ve the card") The person says yes while the agent still writes.
    func testTheLineOfAnAllowedChangeDoesntCutASentenceInTwo() async throws {
        let settles = AgentPaneChat.settlesStreamingText
        AgentPaneChat.settlesStreamingText = true
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneChat.settlesStreamingText = settles } }
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        // (No such project: the change fails, and its line stands there all the same.)
        chat.projectSpaceID = UUID()
        agent.say(.messageChunk("Appro"))
        let shown = await until { chat.entries.last?.kind == .agent(text: "Appro") }
        XCTAssertTrue(shown, "\(chat.entries)")
        chat.makeProjectChange(AgentProjectChange(project: "Shop", instructions: .init(old: "", new: "Use pnpm.")), isAllowed: true)
        agent.say(.messageChunk("ve the card."))
        let whole = await until { chat.entries.last?.kind == .agent(text: "Approve the card.") }
        XCTAssertTrue(whole, "\(chat.entries)")
        XCTAssertEqual(chat.entries.filter { if case .card = $0.kind { true } else { false } }.count, 1)
    }

    /// Cue and the phone's lists tell a turn that went well from one that ended.
    func testACrashAfterAGoodTurnDidntGoWell() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        agent.say(.messageChunk("Done."))
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertTrue(chat.lastTurnWentWell)
        XCTAssertTrue(chat.send("Second", context: [], contextNames: nil))
        let running = await until { agent.prompts.count == 2 && chat.phase == .running }
        XCTAssertTrue(running)
        agent.say(.exited(1))
        let crashed = await until { chat.hasFailed }
        XCTAssertTrue(crashed)
        XCTAssertFalse(chat.lastTurnWentWell)
    }

    /// (Play-test, #2354) Two messages in a row, no step between them: two paragraphs. The chunks of one stay together.
    func testTwoMessagesInARowAreTwoParagraphs() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        for event: AgentChatEvent in [.messageChunk("Starting"), .messageChunk(" now."), .messageEnded, .messageChunk("All "), .messageChunk("done."),
                                      .messageEnded, .toolCall(tool(.completed)), .messageChunk("Bye."), .messageEnded] { agent.say(event) }
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        let said = chat.entries.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }
        XCTAssertEqual(said, ["Starting now.\n\nAll done.", "Bye."])
    }

    /// Bug class: a step that waited for the person spun as if it ran, and read as failed after their no.
    func testAStepKnowsHowItsPermissionStands() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .none, agent: agent)
        func step(_ id: String) -> AgentChatToolCall? {
            chat.entries.lazy.compactMap { if case .activity(let activity) = $0.kind { activity.tools.last { $0.id == id } } else { nil } }.first
        }
        func command(_ id: String, _ status: AgentChatToolStatus) -> AgentChatToolCall { .init(id: id, title: "npm test", kind: "execute", status: status) }
        func ask(_ request: String, about id: String) -> AgentChatEvent {
            .permissionRequest(.init(id: request, toolCall: command(id, .pending), options: [
                .init(id: "yes", name: "Allow", kind: "allow_once"), .init(id: "no", name: "Reject", kind: "reject_once")]))
        }
        agent.say(.toolCall(command("a", .pending)))
        agent.say(ask("p1", about: "a"))
        // It asks before it tells of the step.
        agent.say(ask("p2", about: "b"))
        agent.say(.toolCall(command("b", .pending)))
        agent.say(.toolCallUpdate(command("a", .inProgress)))
        let told = await until { step("a")?.status == .inProgress }
        XCTAssertTrue(told)
        XCTAssertEqual([step("a")?.waitsForPermission, step("b")?.waitsForPermission], [true, true])
        XCTAssertEqual(chat.runningTools, 0)

        chat.answerPermission(requestID: "p1", optionID: "yes")
        XCTAssertEqual([step("a")?.runs, step("b")?.waitsForPermission], [true, true])
        chat.answerPermission(requestID: "p2", optionID: "no")
        XCTAssertEqual(step("b")?.wasRefused, true)
        agent.say(.toolCallUpdate(command("b", .failed)))
        let failed = await until { step("b")?.status == .failed }
        XCTAssertTrue(failed)
        XCTAssertEqual(step("b")?.isFailure, false)

        // One that still waits when the turn ends never ran.
        agent.say(.toolCall(command("c", .pending)))
        agent.say(ask("p3", about: "c"))
        let asked = await until { step("c")?.waitsForPermission == true }
        XCTAssertTrue(asked)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual([step("a")?.status, step("c")?.status], [.completed, .failed])
        XCTAssertEqual(step("c")?.wasRefused, true)
    }

    /// (Real agents, 2026-12-29) After Stop, Claude Code, OpenCode and Antigravity say that the step failed and then end the turn: it read
    /// "Couldn't wait 30 seconds".
    func testStopIsNoFailureOfTheStepItEnds() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .none, agent: agent)
        func steps() -> [AgentChatToolCall] {
            chat.entries.compactMap { if case .activity(let activity) = $0.kind { activity.tools } else { nil } }.flatMap { $0 }
        }
        func command(_ id: String, _ status: AgentChatToolStatus) -> AgentChatToolCall { .init(id: id, title: "sleep 30", kind: "execute", status: status) }
        agent.say(.toolCall(command("a", .inProgress)))
        agent.say(.toolCallUpdate(command("a", .failed)))
        agent.say(.toolCall(command("b", .inProgress)))
        agent.say(.toolCall(command("c", .inProgress)))
        let told = await until { steps().map(\.status) == [.failed, .inProgress, .inProgress] }
        XCTAssertTrue(told)
        agent.holdsCancel = true
        chat.cancel()
        agent.say(.toolCallUpdate(command("b", .failed)))
        let failed = await until { steps().map(\.status) == [.failed, .failed, .inProgress] }
        XCTAssertTrue(failed)
        agent.end(.success(.cancelled))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual(steps().map(\.tense), [.failed, .stopped, .stopped], "the first one failed by itself")
        guard case .activity(let activity)? = chat.entries.first(where: { if case .activity = $0.kind { true } else { false } })?.kind else { return XCTFail() }
        XCTAssertTrue(activity.summary.contains("1 failed"), activity.summary)
    }

    /// Bug class: a command left running ends in a later turn, and stood there a second time, or spun on.
    func testAStepThatEndsInALaterTurnEndsWhereItStands() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        func steps() -> [AgentChatToolStatus] {
            chat.entries.compactMap { if case .activity(let activity) = $0.kind { activity.tools.map(\.status) } else { nil } }.flatMap { $0 }
        }
        agent.say(.toolCall(tool(.inProgress)))
        agent.say(.messageChunk("It runs."))
        agent.say(.messageEnded)
        let said = await until { chat.eventsHandled >= 3 && chat.pendingRevealCharacters == 0 }
        XCTAssertTrue(said)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertTrue(chat.send("Second", context: [], contextNames: nil))
        let running = await until { agent.prompts.count == 2 && chat.phase == .running }
        XCTAssertTrue(running)
        let before = chat.eventsHandled
        agent.say(.toolCallUpdate(tool(.inProgress)))
        let told = await until { chat.eventsHandled > before }
        XCTAssertTrue(told)
        XCTAssertEqual(steps(), [.completed], "its turn is over: more output doesn't start it again")
        agent.say(.toolCallUpdate(tool(.failed)))
        let handled = await until { chat.eventsHandled > before + 1 }
        XCTAssertTrue(handled)
        XCTAssertEqual(steps(), [.failed], "one step, with its end")
    }

    /// Codex runs a command and writes on while the card is up: the step goes on in its own row, and what Codex says to the
    /// answer isn't joined to what it said before.
    func testAnAnswerMidTurnLeavesTheStepsAndMessagesBeforeItWhole() async throws {
        let settles = AgentPaneChat.settlesStreamingText
        AgentPaneChat.settlesStreamingText = true
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneChat.settlesStreamingText = settles } }
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        func answer() {
            chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.1")
            chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        }
        agent.say(.asked(codexQuestions()))
        agent.say(.toolCall(tool(.inProgress)))
        let running = await until { chat.workingLabel != "waiting for you" && chat.pendingPermission != nil && chat.entries.count == 3 }
        XCTAssertTrue(running, "it works on: \(chat.workingLabel)")
        answer()
        let row = chat.entries.compactMap { if case .activity(let activity) = $0.kind { activity.isRunning } else { nil } }
        XCTAssertEqual(row, [false], "the row above the answer isn't the open one any more")
        agent.say(.toolCallUpdate(tool(.completed)))
        agent.say(.asked(codexQuestions("call_2")))
        agent.say(.messageChunk("I'll wait for your pick."))
        agent.say(.messageEnded)
        let written = await until { chat.pendingPermission != nil && chat.eventsHandled >= 6 && chat.pendingRevealCharacters == 0 }
        XCTAssertTrue(written)
        answer()
        // Answered in the middle of a message, then another message.
        agent.say(.asked(codexQuestions("call_3")))
        agent.say(.messageChunk("Posting"))
        let third = await until { chat.pendingPermission != nil && chat.eventsHandled >= 8 }
        XCTAssertTrue(third)
        answer()
        agent.say(.messageChunk(" there."))
        agent.say(.messageEnded)
        agent.say(.messageChunk("Done."))
        let all = await until { chat.eventsHandled >= 11 }
        XCTAssertTrue(all)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        let steps = chat.entries.compactMap { if case .activity(let activity) = $0.kind { activity } else { nil } }
        XCTAssertEqual(steps.count, 1, "one row for the one step")
        XCTAssertEqual(steps.first?.isRunning, false)
        XCTAssertEqual(steps.first?.tools.map(\.status), [.completed])
        let said = chat.entries.filter { !$0.isOnCard }.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }
        XCTAssertEqual(said, ["I'll wait for your pick.", "Posting there.", "Done."])
        let waited = try XCTUnwrap(chat.entries.firstIndex { $0.kind == .agent(text: "I'll wait for your pick.") })
        guard case .card = chat.entries[waited + 1].kind else { return XCTFail("the answer comes after the finished message") }
    }

    /// The turn's end leaves the questions, with what was answered of them; the answers are then the next message.
    func testAnswersToCodexsQuestionsAfterTheTurnAreTheNextMessage() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        let form = codexQuestions()
        agent.say(.asked(form))
        let shown = await until { chat.pendingPermission != nil }
        XCTAssertTrue(shown)
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.1")
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual(chat.pendingPermission?.question?.text, "What should it say?")
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        let sent = await until { agent.prompts.count == 2 }
        XCTAssertTrue(sent)
        XCTAssertEqual(agent.prompts.last, form.reply([["#general"], nil]))
        XCTAssertNil(ProjectInbox.lastWords(of: chat), "a turn of its own: the question isn't what it said last")
        XCTAssertEqual(answered(chat).count, 1)
        XCTAssertEqual(chat.title, "First")
        XCTAssertEqual(userTexts(chat), ["First", "Re: Which channel?\n#general"])

        // Every one skipped: nothing is sent.
        agent.say(.asked(codexQuestions("call_2")))
        let again = await until { chat.pendingPermission != nil }
        XCTAssertTrue(again)
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        XCTAssertNil(chat.pendingPermission)
        await settle()
        XCTAssertEqual(agent.steers, [])
        XCTAssertEqual(userTexts(chat).count, 2)
    }

    /// A turn that ended just before the answer came: it goes as the next message, and stands in the chat once.
    func testAnAnswerThatMissedTheTurnGoesAfterIt() async throws {
        let agent = FakeAgent()
        agent.answerSteers(.noTurnRunning)
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        agent.say(.asked(codexQuestions()))
        let shown = await until { chat.pendingPermission != nil }
        XCTAssertTrue(shown)
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.1")
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        let tried = await until { agent.steers.count == 1 && chat.queuedMessages.count == 1 }
        XCTAssertTrue(tried)
        XCTAssertEqual(userTexts(chat), ["First"])
        agent.end(.success(.endTurn))
        let sent = await until { agent.prompts.count == 2 }
        XCTAssertTrue(sent)
        XCTAssertEqual(agent.prompts.last, agent.steers.last)
        XCTAssertEqual(userTexts(chat).count, 2)
    }

    /// Others' messages waiting for the chat don't turn the person's answer away.
    func testAnAnswerWaitsBesideAFullLineOfOthersMessages() async throws {
        let agent = FakeAgent()
        agent.answerSteers(.refused(nil))
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        for number in 0..<AgentPaneChat.maxQueuedMessages { XCTAssertTrue(chat.deliver("\(number)", from: "the coordinator")) }
        XCTAssertFalse(chat.deliver("one more", from: "the coordinator"))
        agent.say(.asked(codexQuestions()))
        let shown = await until { chat.pendingPermission != nil }
        XCTAssertTrue(shown)
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.1")
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        let waits = await until { chat.queuedMessages.count == AgentPaneChat.maxQueuedMessages + 1 }
        XCTAssertTrue(waits)
        XCTAssertEqual(chat.queuedMessages.last?.raw, agent.steers.first)
        XCTAssertEqual(notices(chat), [])
        agent.say(.exited(1))
        let failed = await until { chat.hasFailed }
        XCTAssertTrue(failed)
        XCTAssertTrue(notices(chat).contains("Your answer wasn't sent: this chat stopped."), "\(notices(chat))")
        XCTAssertTrue(notices(chat).contains { $0.hasPrefix("\(AgentPaneChat.maxQueuedMessages) waiting messages") }, "\(notices(chat))")
    }

    /// (2026-12-29) Forty threads may each ask a busy coordinator something: one that wrote a lot takes nobody else's place.
    func testEachSenderHasItsOwnPlacesInTheLine() async throws {
        let agent = FakeAgent()
        agent.answerSteers(.refused(nil))
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        for number in 0..<AgentPaneChat.maxQueuedMessages { XCTAssertTrue(chat.deliver("\(number)", from: "thread t1")) }
        XCTAssertFalse(chat.deliver("one more", from: "thread t1"))
        for number in 2...40 { XCTAssertTrue(chat.deliver("from t\(number)", from: "thread t\(number)")) }
        XCTAssertEqual(chat.queuedMessages.count, AgentPaneChat.maxQueuedMessages + 39)
    }

    /// A chat whose agent ended: what was asked and not answered is text again.
    func testAFailedChatShowsItsOpenQuestionsAsText() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        agent.say(.asked(codexQuestions()))
        let shown = await until { chat.pendingPermission != nil }
        XCTAssertTrue(shown)
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.1")
        agent.say(.exited(nil))
        let failed = await until { chat.hasFailed }
        XCTAssertTrue(failed)
        XCTAssertNil(chat.pendingPermission)
        XCTAssertTrue(chat.localQuestions.isEmpty)
        XCTAssertFalse(chat.entries.contains(where: \.isOnCard))
        XCTAssertEqual(answered(chat), [])
    }

    /// More questions than may wait are the agent's message, as before; so are those of an agent that ended.
    func testQuestionsThatCannotWaitAreShownAsText() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        for number in 0...AgentPaneChat.maxLocalQuestions { agent.say(.asked(codexQuestions("call_\(number)"))) }
        let shown = await until { chat.entries.count == AgentPaneChat.maxLocalQuestions + 2 }
        XCTAssertTrue(shown)
        XCTAssertEqual(chat.localQuestions.count, AgentPaneChat.maxLocalQuestions)
        XCTAssertEqual(chat.entries.last?.isOnCard, false)
        agent.say(.exited(1))
        let failed = await until { chat.pendingPermission == nil }
        XCTAssertTrue(failed)
        XCTAssertFalse(chat.entries.contains(where: \.isOnCard), "nobody can answer them any more")
        XCTAssertEqual(answered(chat), [])
    }

    // MARK: A message under a question is its answer (2026-12-27)

    private let saveKey = AgentChatQuestion(text: "Save an API key?", options: [.init(label: "Yes"), .init(label: "No")], allowsOther: true)

    /// `ask_person` (OpenCode, Antigravity) while the agent works: the message goes into the turn, the card goes, and nothing is sent after it.
    func testAMessageUnderAnAskPersonQuestionIsTheOnlyAnswer() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.opencode, steering: .steeringRequest, agent: agent)
        XCTAssertTrue(chat.askPerson(saveKey))
        XCTAssertNil(RemoteHostActions.write(AgentPaneAfar("Use the one from last week"), to: chat))
        XCTAssertNil(chat.pendingPermission)
        let steered = await until { agent.steers.count == 1 }
        XCTAssertTrue(steered)
        XCTAssertTrue(agent.steers[0].contains("Use the one from last week"))
        XCTAssertTrue(agent.steers[0].contains("the answer to your ask_person card"))
        XCTAssertFalse(agent.steers[0].contains("that waited"))
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(agent.prompts.count, 1, "the answer doesn't go a second time")
        XCTAssertTrue(chat.queuedMessages.isEmpty)
        XCTAssertEqual(userTexts(chat), ["First", "Use the one from last week"])
    }

    /// The same with nothing running: it is the next message.
    func testAMessageUnderAQuestionThatIsLeftAfterTheTurnIsTheNextPrompt() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.antigravity, steering: .promptDuringTurn, agent: agent)
        XCTAssertTrue(chat.askPerson(saveKey))
        XCTAssertTrue(chat.askPerson(AgentChatQuestion(text: "And ship it?", options: [.init(label: "Yes")], allowsOther: true)))
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertNil(RemoteHostActions.write(AgentPaneAfar("No, never"), to: chat))
        let sent = await until { agent.prompts.count == 2 }
        XCTAssertTrue(sent)
        XCTAssertTrue(agent.prompts[1].contains("No, never"))
        XCTAssertTrue(agent.prompts[1].contains("Of the 2 that waited, it is the one you asked first"))
        XCTAssertEqual(userTexts(chat), ["First", "No, never"])
        XCTAssertEqual(chat.pendingPermission?.question?.text, "And ship it?", "one message answers one question")
        XCTAssertTrue(chat.queuedMessages.isEmpty)
    }

    /// Codex's questions, which hold no turn: the message is the answer to the one on screen, and all go back together.
    func testAMessageUnderCodexsQuestionGoesBackInItsForm() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        let form = codexQuestions()
        agent.say(.asked(form))
        let shown = await until { chat.pendingPermission != nil }
        XCTAssertTrue(shown)
        XCTAssertNil(RemoteHostActions.write(AgentPaneAfar("#random"), to: chat))
        XCTAssertEqual(chat.pendingPermission?.question?.text, "What should it say?")
        XCTAssertEqual(agent.steers, [])
        XCTAssertNil(RemoteHostActions.write(AgentPaneAfar("It is out"), to: chat))
        XCTAssertNil(chat.pendingPermission)
        let steered = await until { !agent.steers.isEmpty }
        XCTAssertTrue(steered)
        await settle()
        XCTAssertEqual(agent.steers, [form.reply([["#random"], ["It is out"]])])
        XCTAssertEqual(agent.prompts.count, 1)
    }

    /// Claude Code's own question holds its turn: the words are its answer, and no message is queued beside it.
    func testAMessageUnderAQuestionThatHoldsTheTurnAnswersIt() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        agent.say(.permissionRequest(.asking(saveKey, id: "q1")))
        let shown = await until { chat.pendingPermission != nil }
        XCTAssertTrue(shown)
        XCTAssertNil(RemoteHostActions.write(AgentPaneAfar("Ask me tomorrow"), to: chat))
        let told = await until { !agent.answers.isEmpty }
        XCTAssertTrue(told)
        await settle()
        XCTAssertEqual(agent.answers, [.answered(["Ask me tomorrow"])])
        XCTAssertEqual(agent.steers, [])
        XCTAssertTrue(chat.queuedMessages.isEmpty)
        XCTAssertEqual(userTexts(chat), ["First"])
        XCTAssertNil(chat.pendingPermission)
    }

    /// What a message never answers: a command, a secret, a question without room for other words, a tool server's form, a permission.
    func testWhatAMessageDoesNotAnswer() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        var secret = saveKey, closed = saveKey, field = saveKey
        secret.isSecret = true
        closed.allowsOther = false
        field.options = []
        for (index, question) in [secret, closed, field].enumerated() {
            agent.say(.permissionRequest(.asking(question, id: "q\(index)")))
            let shown = await until { chat.pendingPermission?.id == "q\(index)" }
            XCTAssertTrue(shown)
            XCTAssertNil(chat.questionForMessage, "question \(index)")
            chat.answerPermission(requestID: "q\(index)", optionID: AgentChatQuestion.skipID)
        }
        agent.say(.permissionRequest(AgentChatPermissionRequest(
            id: "p", toolCall: tool(.pending), options: [.init(id: "allow", name: "Allow once", kind: "allow_once")])))
        let asked = await until { chat.pendingPermission?.id == "p" }
        XCTAssertTrue(asked)
        XCTAssertNil(chat.questionForMessage)
        chat.answerPermission(requestID: "p", optionID: "allow")

        XCTAssertTrue(chat.askPerson(saveKey))
        XCTAssertNotNil(chat.questionForMessage)
        XCTAssertNil(chat.question(forMessageFromAfar: "/compact"), "a command is no answer")
        XCTAssertNil(chat.question(forMessageFromAfar: "/review the login page"))
        XCTAssertNotNil(chat.question(forMessageFromAfar: "/Users/me/app is the folder"), "a path is")
        AgentPaneChat.afarReadingTime = 60
        XCTAssertNil(chat.question(forMessageFromAfar: "Yes"), "written before the question could be read there")
        let open = try XCTUnwrap(chat.questionForMessage)
        XCTAssertNotNil(chat.question(forMessageFromAfar: "Yes", asked: open.id), "it says which question it answers")
        AgentPaneChat.afarReadingTime = 0
        for other in ["", "another"] { XCTAssertNil(chat.question(forMessageFromAfar: "Yes", asked: other), "it waited there for the line") }
    }

    /// An answer that is still queued and is taken back: the question is up again, and the message written then answers it.
    func testAnAnswerTakenBackAsksAgain() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.antigravity, steering: .promptDuringTurn, agent: agent)
        for takesBack in [true, false] {
            XCTAssertTrue(chat.askPerson(saveKey))
            XCTAssertNil(RemoteHostActions.write(AgentPaneAfar("Yes, do"), to: chat))
            XCTAssertNil(chat.pendingPermission)
            let id = try XCTUnwrap(chat.personQueue.items.first?.id)
            if takesBack { XCTAssertTrue(chat.editQueued(id)) } else { chat.removeQueued(id) }
            XCTAssertEqual(chat.pendingPermission?.question, saveKey)
            chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        }
    }

    /// A message that answered the first of two questions, and then the turn is stopped: the agent never gets it, so it isn't lost here.
    func testAnAnswerToAFormThatIsStoppedComesBack() async throws {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        var first = saveKey, second = saveKey
        first.position = (0, 2)
        second.position = (1, 2)
        agent.say(.permissionRequest(.asking(first, id: "a", form: "f")))
        let shown = await until { chat.pendingPermission?.id == "a" }
        XCTAssertTrue(shown)
        chat.answerQuestion(requestID: "a", words: ["A long answer"], message: AgentPaneAfar("A long answer"))
        agent.say(.permissionRequest(.asking(second, id: "b", form: "f")))
        let next = await until { chat.pendingPermission?.id == "b" }
        XCTAssertTrue(next)
        chat.cancel()
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual(chat.draftToRestore?.text, "A long answer")
    }

    // MARK: What Codex's own reviewer held back (2026-12-27)

    private func held(_ id: String) -> AgentChatHeld {
        var held = AgentChatHeld(codexReview: [
            "threadId": "t", "reviewId": id, "review": ["status": "denied"], "action": ["type": "command", "source": "shell", "command": "push \(id)", "cwd": "/"],
        ], steps: [:])!
        held.approval = Data(id.utf8)
        return held
    }

    /// The person allows what is on the card, `ids` one after the other.
    private func allow(_ ids: [String], in chat: AgentPaneChat, _ agent: FakeAgent) async {
        for id in ids { agent.say(.held(held(id))) }
        for id in ids {
            let shown = await until { chat.pendingPermission?.toolCall.title == "push \(id)" }
            XCTAssertTrue(shown, id)
            chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "accept")
        }
    }

    /// Nothing runs: the yes goes first, then its message. A second one allowed meanwhile needs no message of its own.
    func testWhatIsAllowedAtRestIsToldBeforeItsMessage() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .none, agent: agent)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        agent.holdsYeses = true
        await allow(["1", "2"], in: chat, agent)
        let asked = await until { agent.heard.last == "yes 1" }
        XCTAssertTrue(asked, "\(agent.heard)")
        await settle()
        XCTAssertEqual(agent.prompts, ["First"], "it hasn't taken the yes yet")
        agent.takeYeses()
        let went = await until { agent.prompts.count == 2 }
        XCTAssertTrue(went)
        XCTAssertEqual(agent.heard, ["First", "yes 1", "yes 2", AgentChatHeld.goAhead])
        XCTAssertFalse(chat.hasMessageWaiting, "one message for both")
        agent.end(.success(.endTurn))
        let rests = await until { chat.phase == .ready }
        XCTAssertTrue(rests)
    }

    /// Two in one turn, the second while the agent still takes the first: one message, after both.
    func testWhatIsAllowedInATurnIsToldOnce() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        agent.holdsYeses = true
        await allow(["1", "2"], in: chat, agent)
        let asked = await until { agent.heard.last == "yes 1" }
        XCTAssertTrue(asked)
        agent.takeYeses()
        let steered = await until { !agent.steers.isEmpty }
        XCTAssertTrue(steered)
        await settle()
        XCTAssertEqual(agent.heard, ["First", "yes 1", "yes 2", AgentChatHeld.goAhead])
        XCTAssertFalse(chat.hasMessageWaiting)
    }

    /// Stopped while the agent takes a yes, and then another one is allowed that it refuses: there is nothing to go ahead with.
    func testAYesTheAgentRefusesIsNotSpokenOf() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .none, agent: agent)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        agent.holdsYeses = true
        agent.refuses = ["2"]
        await allow(["1"], in: chat, agent)
        let asked = await until { agent.heard.last == "yes 1" }
        XCTAssertTrue(asked)
        chat.cancel()
        await allow(["2"], in: chat, agent)
        agent.takeYeses()
        let refused = await until { agent.heard.last == "yes 2" && chat.phase == .ready && !chat.hasMessageWaiting }
        XCTAssertTrue(refused, "\(agent.heard)")
        await settle()
        XCTAssertEqual(agent.prompts, ["First"])
        guard case .notice(_, isProblem: true)? = chat.entries.last?.kind else {
            return XCTFail("nobody stopped it: \(chat.entries.suffix(2).map(\.kind))")
        }
    }

    /// Stopped before the agent took the message: it isn't sent again after the stop.
    func testStopTakesBackWhatWasAllowed() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        agent.holdsSteers = true
        await allow(["1"], in: chat, agent)
        let steered = await until { agent.steers == [AgentChatHeld.goAhead] }
        XCTAssertTrue(steered)
        XCTAssertEqual(agent.heard, ["First", "yes 1", AgentChatHeld.goAhead])
        chat.cancel()
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        agent.answerHeldSteers(.noTurnRunning)
        // (Its row goes once the answer is there.)
        let isBack = await until { !chat.entries.contains { $0.from == AgentPaneChat.codexAnswerSource } }
        XCTAssertTrue(isBack)
        await settle()
        XCTAssertEqual(chat.phase, .ready)
        XCTAssertEqual(agent.prompts, ["First"])
    }

    /// Another agent takes over, or the chat is deleted, at the very end of the turn: what this one hasn't heard goes nowhere.
    func testWhatWasAllowedStaysWithItsAgent() async {
        let agent = FakeAgent()
        // Its program takes nothing into a running turn: the yes waits in line.
        let next = await runningChat(.codex, steering: .none, agent: agent)
        await allow(["1"], in: next, agent)
        XCTAssertTrue(next.hasMessageWaiting)
        XCTAssertTrue(next.stopForNext().isEmpty)
        await settle()
        XCTAssertEqual(agent.heard, ["First"])
        XCTAssertTrue(notices(next).contains { $0.hasPrefix("Taken back: ") }, "\(notices(next))")
        XCTAssertFalse(notices(next).contains { $0.hasPrefix("Allowed once: ") }, "\(notices(next))")

        let slow = FakeAgent()
        let deleted = await runningChat(.codex, steering: .codexTurnSteer, agent: slow)
        slow.holdsYeses = true
        await allow(["1"], in: deleted, slow)
        let asked = await until { slow.heard.last == "yes 1" }
        XCTAssertTrue(asked)
        slow.end(.success(.endTurn))
        let ready = await until { deleted.phase == .ready }
        XCTAssertTrue(ready)
        deleted.setAside()
        deleted.takeBack()
        slow.takeYeses()
        await settle()
        XCTAssertFalse(deleted.hasMessageWaiting)
        XCTAssertEqual(slow.heard, ["First", "yes 1"])
        XCTAssertEqual(notices(deleted).filter { $0.contains("couldn't be sent") }, [])
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        AgentPaneQueueSettings.antigravityOverride = false
        addTeardownBlock { AgentPaneQueueSettings.antigravityOverride = nil }
        AgentPaneChat.afarReadingTime = 0
        addTeardownBlock { AgentPaneChat.afarReadingTime = 2 }
    }

    /// Cue's two helpers come by this. Claude Code's tools are pending until they are answered.
    func testToolsThatRunSideBySideAreCounted() async {
        let chat = await runningChat(.claude, steering: .none, agent: FakeAgent())
        XCTAssertEqual(chat.runningTools, 0)
        for (id, status) in [("a", AgentChatToolStatus.pending), ("b", .inProgress), ("c", .completed), ("d", .failed)] {
            chat.handle(.toolCall(AgentChatToolCall(id: id, title: id, kind: "other", status: status, detail: nil)))
        }
        XCTAssertEqual(chat.runningTools, 2)
    }

    /// What paid last time is shown until the agent says it, but not for ever: one that doesn't say it gets no tag.
    func testAnOldTagGoesWhenTheAgentNeverSaysWhoPays() async {
        AgentPaneOptionsMemory.clear()
        AgentPaneChat.paySaidWithin = .milliseconds(300)
        addTeardownBlock { @MainActor in
            AgentPaneChat.paySaidWithin = .seconds(35)
            AgentPaneOptionsMemory.clear()
        }
        let plan = AgentPay(.plan, "Max plan")
        let bare = AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "a", choices: [.init(value: "a", name: "A"), .init(value: "b", name: "B")])
        AgentPaneOptionsMemory.remember([bare.paid { _ in plan }], for: .claude)
        let chat = makeChat(.claude, steering: .none, agent: FakeAgent())
        chat.handle(.configOptions([bare]))
        XCTAssertEqual(chat.modelOption?.currentPay, plan, "last time's, meanwhile")
        let isGone = await until { chat.modelOption?.currentPay == nil }
        XCTAssertTrue(isGone)
        XCTAssertNil(AgentPaneOptionsMemory.paying([bare], for: .claude)[0].currentPay, "nor in the next chat")
    }

    /// (2026-12-29) What the person allows for a project holds where they said it: in that folder, and not in a thread that only reads.
    func testAProjectsRulesGoByTheThreadsFolderAndMode() async throws {
        let project = UUID(), chat = await runningChat(.claude, steering: .none, agent: FakeAgent())
        chat.projectSpaceID = project
        AgentPaneOptionsMemory.clear()
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectCoordinator.forget(project)
                AgentPaneOptionsMemory.clear()
            }
        }
        func asks(_ id: String, _ command: String, helper: String? = nil, cwd: String? = nil) -> AgentChatPermissionRequest {
            var call = AgentChatToolCall(id: id, title: command, kind: "execute", status: .pending,
                                         detail: "{\"command\":\"\(command)\"\(cwd.map { ",\"cwd\":\"\($0)\"" } ?? "")}")
            call.helper = helper
            return AgentChatPermissionRequest(id: "p" + id, toolCall: call, options: [.init(id: "once", name: "Allow", kind: "allow_once")])
        }
        func runs(_ id: String, _ command: String) {
            var call = asks(id, command).toolCall
            chat.handle(.toolCall(call))
            call.status = .completed
            chat.handle(.toolCallUpdate(call))
        }
        func answer(_ request: AgentChatPermissionRequest) -> String? { ProjectCoordinator.standingAnswer(for: request, in: chat) }
        for request in [asks("0", "npm test"), asks("0", "npm test", cwd: "/a"), asks("0", "cd /a && npm test")] {
            XCTAssertTrue(ProjectCoordinator.wouldHold(request, in: chat), request.toolCall.title)
            ProjectCoordinator.allow(try XCTUnwrap(ProjectCoordinator.rule(for: request, in: chat)), in: project)
            XCTAssertEqual(answer(request), "once", request.toolCall.title)
        }
        XCTAssertFalse(ProjectCoordinator.wouldHold(asks("0", "cd sub && npm test"), in: chat), "it would be asked about again")
        XCTAssertNil(answer(asks("0", "npm test", helper: "h")), "a helper may have a folder of its own")

        // What Codex says about a command isn't the command, nor the file it changes.
        var said = asks("0", "npm test", cwd: "/a")
        said.toolCall.detailIsReason = true
        XCTAssertNil(answer(said))

        // A thread that only reads or plans.
        func mode(_ current: String) -> AgentChatConfigOption {
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: current,
                                  choices: [.init(value: "default", name: "Default"), .init(value: "plan", name: "Plan Mode")])
        }
        for kind in ["edit", "read"] { ProjectCoordinator.allow(kind, in: project) }
        func file(_ kind: String) -> AgentChatPermissionRequest {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("a.swift").path
            return AgentChatPermissionRequest(id: "f", toolCall: AgentChatToolCall(id: "f", title: "a.swift", kind: kind, status: .pending, paths: [path]),
                                              options: [.init(id: "once", name: "Allow", kind: "allow_once")])
        }
        chat.handle(.configOptions([mode("plan")]))
        XCTAssertTrue(chat.onlyReads)
        XCTAssertNil(answer(asks("0", "npm test")))
        XCTAssertFalse(ProjectCoordinator.wouldHold(asks("0", "npm test"), in: chat))
        XCTAssertNil(answer(file("edit")))
        XCTAssertEqual(answer(file("read")), "once")
        var own = mode("config")
        own.choices.append(.init(value: "config", name: "Your Codex config", description: CodexAppServerClient.ownReadOnlyDetail))
        chat.handle(.configOptions([own]))
        XCTAssertTrue(chat.onlyReads)
        chat.handle(.configOptions([mode("profile:mine")]))
        XCTAssertTrue(chat.onlyReads, "Aere can't tell")
        XCTAssertNil(answer(asks("0", "npm test")))
        chat.handle(.configOptions([mode("default")]))
        XCTAssertFalse(chat.onlyReads)
        var folder = file("edit")
        folder.toolCall.goesFurther = true
        XCTAssertNil(answer(folder), "more than this change")
        XCTAssertEqual(answer(asks("0", "npm test")), "once")
        XCTAssertEqual(answer(file("edit")), "once")

        runs("1", "npm run build")
        XCTAssertEqual(answer(asks("2", "npm test")), "once", "still in the folder")
        runs("3", "cd sub")
        XCTAssertNil(answer(asks("4", "npm test")))
        XCTAssertFalse(ProjectCoordinator.wouldHold(asks("4", "npm test"), in: chat))
        XCTAssertEqual(answer(asks("4", "npm test", cwd: "/a")), "once", "it says where it runs")
        XCTAssertEqual(answer(asks("4", "cd /a && npm test")), "once", "so does this one")
    }

    private func makeChat(_ kind: AgentPaneAgentKind, steering: AgentChatSteering, agent: FakeAgent) -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: kind, displayName: "\(kind)", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        var info = AgentChatAgentInfo(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false)
        info.steering = steering
        chat.becomeReadyForTests(agent, info: info)
        return chat
    }

    /// A chat whose first turn runs ("First").
    private func runningChat(_ kind: AgentPaneAgentKind, steering: AgentChatSteering, agent: FakeAgent) async -> AgentPaneChat {
        let chat = makeChat(kind, steering: steering, agent: agent)
        XCTAssertTrue(chat.send("First", context: [], contextNames: nil))
        let running = await until { agent.prompts.count == 1 && chat.phase == .running }
        XCTAssertTrue(running)
        return chat
    }

    private func until(_ what: @escaping () -> Bool) async -> Bool {
        await waitUntil(timeout: 5, pollIntervalMilliseconds: 10, condition: what)
    }

    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    private func userTexts(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }
    }

    private func notices(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { if case .notice(let text, _) = $0.kind { text } else { nil } }
    }

    private func tool(_ status: AgentChatToolStatus) -> AgentChatToolCall {
        AgentChatToolCall(id: "t1", title: "Read file", kind: "read", status: status)
    }

    // MARK: Each harness's keys

    func testEachHarnessSendsTheWayItsOwnTerminalDoes() {
        let claude = AgentPaneQueueStyle.of(.claude, antigravitySendsImmediately: false)
        XCTAssertEqual(claude.delivery(for: .returnKey), .intoTurn, "Claude Code: Enter goes in after the running tool calls")
        XCTAssertTrue(claude.waitsForAStep)
        XCTAssertEqual(claude.sendNowKey, .controlReturn)
        XCTAssertEqual(claude.takeBackKey, .upOnFirstLine)
        XCTAssertTrue(claude.takeBackTakesAll)
        XCTAssertTrue(claude.sendsQueuedAfterStop, "Esc: the queued messages go right away")
        XCTAssertTrue(claude.sendsQueuedTogether)
        XCTAssertEqual(claude.keysHint, "⌃return sends now")

        let codex = AgentPaneQueueStyle.of(.codex, antigravitySendsImmediately: false)
        XCTAssertEqual(codex.delivery(for: .returnKey), .intoTurn, "Codex: Enter steers")
        XCTAssertEqual(codex.delivery(for: .tab), .afterTurn, "Tab queues")
        XCTAssertEqual(codex.takeBackKey, .optionUp)
        XCTAssertFalse(codex.takeBackTakesAll, "⌥↑ edits the last queued message")
        XCTAssertFalse(codex.sendsQueuedAfterStop, "Esc puts what was queued back into the box")
        XCTAssertFalse(codex.sendsQueuedTogether)
        XCTAssertEqual(codex.keysHint, "tab queues")

        let opencode = AgentPaneQueueStyle.of(.opencode, antigravitySendsImmediately: false)
        XCTAssertEqual(opencode.delivery(for: .returnKey), .intoTurn)
        XCTAssertEqual(opencode.delivery(for: .leaderReturn), .afterTurn, "⌃X then Enter queues")
        XCTAssertEqual(opencode.takeBackKey, .controlU)
        XCTAssertNil(opencode.delivery(for: .tab))

        let quietAntigravity = AgentPaneQueueStyle.of(.antigravity, antigravitySendsImmediately: false)
        XCTAssertEqual(quietAntigravity.delivery(for: .returnKey), .afterTurn, "Antigravity's default: queue")
        XCTAssertEqual(quietAntigravity.delivery(for: .optionM), .intoTurn, "⌥M sends the other way")
        XCTAssertEqual(quietAntigravity.keysHint, "⌥M sends now")
        let eagerAntigravity = AgentPaneQueueStyle.of(.antigravity, antigravitySendsImmediately: true)
        XCTAssertEqual(eagerAntigravity.delivery(for: .returnKey), .intoTurn, "\"send-immediately\"")
        XCTAssertEqual(eagerAntigravity.delivery(for: .optionM), .afterTurn)

        let copilot = AgentPaneQueueStyle.of(.copilot, antigravitySendsImmediately: false)
        XCTAssertEqual(copilot.delivery(for: .returnKey), .intoTurn)
        XCTAssertEqual(copilot.delivery(for: .controlReturn), .afterTurn)
        XCTAssertEqual(copilot.delivery(for: .controlQ), .afterTurn)
        XCTAssertTrue(copilot.escapeTwiceToStop)
        XCTAssertEqual(copilot.keysHint, "⌃return queues · esc esc stops")
    }

    func testAntigravitysQueuedMessagesSettingIsReadFromItsOwnFile() throws {
        AgentPaneQueueSettings.antigravityOverride = nil
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-queue-home-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }
        let folder = home.appendingPathComponent(".gemini/antigravity-cli")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("settings.json")
        XCTAssertFalse(AgentPaneQueueSettings.antigravitySendsImmediately(home: home), "no file: the default (queue)")
        try Data(#"{"queuedMessages":"send-immediately"}"#.utf8).write(to: file)
        XCTAssertTrue(AgentPaneQueueSettings.antigravitySendsImmediately(home: home))
        try Data(#"{"queuedMessages":"queue"}"#.utf8).write(to: file)
        XCTAssertFalse(AgentPaneQueueSettings.antigravitySendsImmediately(home: home))
        try Data("not json".utf8).write(to: file)
        XCTAssertFalse(AgentPaneQueueSettings.antigravitySendsImmediately(home: home))
    }

    /// (Play-test) The pane's agents come wrapped in `AgentPaneDeferredClient`: it must pass steers on (it refused them
    /// all, so nothing steered in the real app).
    func testTheDeferredClientPassesSteersOn() async throws {
        let wrapper = AgentPaneDeferredClient { .init(client: SteeringAgent(), cleanup: {}) }
        let early = await wrapper.steer([.text("early")])
        XCTAssertEqual(early, .noTurnRunning, "not started: no turn to join")
        let info = try await wrapper.start()
        XCTAssertEqual(info.steering, .codexTurnSteer)
        let steered = await wrapper.steer([.text("go")])
        XCTAssertEqual(steered, .joinedTurn)
        await wrapper.close()
    }

    /// (Play-test) The same for what the person allows: it never reached Codex in the real app.
    func testTheDeferredClientPassesOnWhatIsAllowed() async throws {
        let agent = SteeringAgent()
        let wrapper = AgentPaneDeferredClient { .init(client: agent, cleanup: {}) }
        _ = try await wrapper.start()
        try await wrapper.allowHeld(Data("yes".utf8))
        XCTAssertEqual(agent.allowed, [Data("yes".utf8)])
        await wrapper.close()
    }

    /// And for what Aere itself tells an agent.
    func testTheDeferredClientPassesOnWhatAnAgentIsTold() async throws {
        let agent = SteeringAgent()
        let wrapper = AgentPaneDeferredClient { .init(client: agent, cleanup: {}) }
        _ = try await wrapper.start()
        try await wrapper.tell("There is another Mac.")
        XCTAssertEqual(agent.told, ["There is another Mac."])
        await wrapper.close()
    }

    /// A saved key is read while the launch is worked out, inside the wrapper: whoever starts it still hears of macOS' question.
    func testAQuestionInsideTheDeferredClientReachesWhoeverStartsIt() async throws {
        actor Heard {
            var all: [Bool] = []
            func add(_ isUp: Bool) { all.append(isUp) }
        }
        let heard = Heard()
        let wrapper = AgentPaneDeferredClient {
            guard await AgentSecretQuestion.ask({ true }) else { throw AgentChatError.closed }
            return .init(client: SteeringAgent(), cleanup: {})
        }
        _ = try await AgentSecretQuestion.$isUp.withValue({ await heard.add($0) }) { try await wrapper.start() }
        let all = await heard.all
        XCTAssertEqual(all, [true, false])
        await wrapper.close()
    }

    private final class SteeringAgent: AgentChatClient, @unchecked Sendable {
        let events: AsyncStream<AgentChatEvent>
        private let feed: AsyncStream<AgentChatEvent>.Continuation
        let sendsTurnEnded = false
        init() { (events, feed) = AsyncStream.makeStream() }
        func start() async throws -> AgentChatAgentInfo {
            var info = AgentChatAgentInfo(name: "steering", version: nil, acceptsImages: false, acceptsEmbeddedContext: false)
            info.steering = .codexTurnSteer
            return info
        }
        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
        func steer(_ content: [AgentChatContent]) async -> AgentChatSteerOutcome { .joinedTurn }
        private let lock = NSLock()
        private var approvals: [Data] = []
        var allowed: [Data] { lock.withLock { approvals } }
        func allowHeld(_ approval: Data) async throws { lock.withLock { approvals.append(approval) } }
        private var words: [String] = []
        var told: [String] { lock.withLock { words } }
        func tell(_ words: String) async throws { lock.withLock { self.words.append(words) } }
        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
        func cancel() async {}
        func close() async { feed.finish() }
    }

    // MARK: The queue itself

    func testTheQueueTakesBackAllOrTheLastAndKeepsWhatTheAgentHas() {
        var queue = AgentPaneMessageQueue()
        let a = queue.add("a", files: [], delivery: .intoTurn)!
        queue.add("b", files: [], delivery: .afterTurn)
        queue.add("c", files: [], delivery: .afterTurn)
        queue.markHandedOver([a.id])
        XCTAssertEqual(queue.takeBack(all: false).map(\.text), ["c"])
        XCTAssertNil(queue.remove(a.id), "the agent already has it: it can't be removed")
        XCTAssertEqual(queue.takeBack(all: true).map(\.text), ["b"])
        XCTAssertEqual(queue.items.map(\.text), ["a"])
        XCTAssertEqual(AgentPaneMessageQueue.draft(queue.takeAll(), before: "typed"), "a\ntyped",
                       "taken back: one per line, before what is typed")
        for index in 0..<AgentPaneMessageQueue.maxItems { queue.add("\(index)", files: [], delivery: .afterTurn) }
        XCTAssertNil(queue.add("one too many", files: [], delivery: .afterTurn))
    }

    // MARK: Steering

    /// Codex: Enter goes into the running turn (turn/steer) and shows as the person's message once the agent read it.
    func testCodexSteersIntoTheRunningTurn() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        XCTAssertTrue(chat.acceptsQueuedMessage)
        XCTAssertTrue(chat.queue("Use the other file", delivery: .intoTurn))
        let steered = await until { agent.steers == ["Use the other file"] && chat.personQueue.handedOver.count == 1 }
        XCTAssertTrue(steered, "handed over, not yet read")
        XCTAssertEqual(userTexts(chat), ["First"])

        agent.say(.steerRead)
        let read = await until { chat.personQueue.isEmpty }
        XCTAssertTrue(read)
        XCTAssertEqual(userTexts(chat), ["First", "Use the other file"])
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"], "a steered message is never sent again")
    }

    /// Claude Code: a message waits while the agent only writes (it can still be taken back) and goes in once a step runs.
    func testClaudeCodeHandsOverAtTheNextStep() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        XCTAssertTrue(chat.queue("Also check the tests", delivery: .intoTurn))
        await settle()
        XCTAssertEqual(agent.steers, [], "no step runs: it stays in the queue")
        XCTAssertEqual(chat.personQueue.held.count, 1)

        agent.say(.toolCall(tool(.inProgress)))
        let steered = await until { agent.steers == ["Also check the tests"] && chat.personQueue.handedOver.count == 1 }
        XCTAssertTrue(steered)
        agent.say(.toolCallUpdate(tool(.completed)))
        agent.say(.messageChunk("Checking the tests too."))
        let read = await until { chat.personQueue.isEmpty }
        XCTAssertTrue(read, "the agent wrote after the step: it read the message")
        XCTAssertEqual(userTexts(chat), ["First", "Also check the tests"])
    }

    /// The turn ended before the agent read it: the message goes as the next one, as the harness does.
    func testAMessageWhoseTurnEndedFirstGoesNext() async {
        let agent = FakeAgent()
        agent.answerSteers(.noTurnRunning)
        let chat = await runningChat(.opencode, steering: .steeringRequest, agent: agent)
        XCTAssertTrue(chat.queue("Late steer", delivery: .intoTurn))
        let tried = await until { agent.steers.count == 1 }
        XCTAssertTrue(tried)
        agent.end(.success(.endTurn))
        let sent = await until { agent.prompts == ["First", "Late steer"] }
        XCTAssertTrue(sent)
    }

    /// A steer that came before the turn's prompt reached the agent (the chat waits for its picks first) is tried again.
    func testASteerBeforeThePromptArrivedIsTriedAgain() async {
        let agent = FakeAgent()
        agent.answerSteers(.noTurnRunning)
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        XCTAssertTrue(chat.queue("Early steer", delivery: .intoTurn))
        let tried = await until { agent.steers.count == 1 }
        XCTAssertTrue(tried)
        agent.answerSteers(.joinedTurn)
        let joined = await until { agent.steers.count == 2 && chat.personQueue.handedOver.count == 1 }
        XCTAssertTrue(joined)
        agent.say(.steerRead)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"])
        XCTAssertEqual(userTexts(chat), ["First", "Early steer"])
    }

    /// (Review) A steer still unanswered when the turn ends is neither shown as read nor lost: once the agent says no turn
    /// ran, it goes as the next message.
    func testASteerOnItsWayWhenTheTurnEndsGoesNext() async {
        let agent = FakeAgent()
        agent.holdsSteers = true
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        XCTAssertTrue(chat.queue("On its way", delivery: .intoTurn))
        let asked = await until { agent.steers.count == 1 }
        XCTAssertTrue(asked)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(userTexts(chat), ["First"], "not shown as read")
        XCTAssertEqual(chat.personQueue.steering.count, 1)
        XCTAssertEqual(agent.prompts, ["First"])
        agent.answerHeldSteers(.noTurnRunning)
        let sent = await until { agent.prompts == ["First", "On its way"] }
        XCTAssertTrue(sent)
    }

    /// (Review) Deleted with a message queued, then Undo: it comes back into the box, said once.
    func testUndoPutsTheQueueBackIntoTheBox() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        chat.queue("Keep me", delivery: .afterTurn)
        chat.setAside()
        let stopped = await until { chat.phase == .ready }
        XCTAssertTrue(stopped)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"])
        chat.takeBack()
        XCTAssertEqual(chat.takeDraftToRestore()?.text, "Keep me")
        XCTAssertTrue(chat.personQueue.isEmpty)
        XCTAssertTrue(notices(chat).contains("Your queued message wasn't sent: the chat was deleted and brought back. It's back in the box."))
        await settle()
        XCTAssertEqual(agent.prompts, ["First"])
    }

    /// The agent refused the steer: the message waits for the turn's end instead, nothing lost.
    func testARefusedSteerWaitsForTheTurn() async {
        let agent = FakeAgent()
        agent.answerSteers(.refused("busy"))
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        XCTAssertTrue(chat.queue("Try this", delivery: .intoTurn))
        let refused = await until { chat.steersRefused == 1 }
        XCTAssertTrue(refused)
        XCTAssertEqual(chat.personQueue.items.map(\.delivery), [.afterTurn])
        agent.end(.success(.endTurn))
        let sent = await until { agent.prompts == ["First", "Try this"] }
        XCTAssertTrue(sent)
    }

    /// An agent with no way to steer: what is written waits for the turn.
    func testAnAgentThatCantSteerQueues() async {
        let agent = FakeAgent()
        let chat = await runningChat(.copilot, steering: .none, agent: agent)
        XCTAssertTrue(chat.queue("Next", delivery: .intoTurn))
        await settle()
        XCTAssertEqual(agent.steers, [])
        XCTAssertEqual(chat.personQueue.items.map(\.delivery), [.afterTurn])
        agent.end(.success(.endTurn))
        let sent = await until { agent.prompts == ["First", "Next"] }
        XCTAssertTrue(sent)
    }

    // MARK: After the turn

    /// Claude Code and Antigravity send everything queued together; Codex, OpenCode and Copilot one per turn.
    func testQueuedMessagesGoTogetherOrOnePerTurn() async {
        let claudeAgent = FakeAgent()
        let claude = await runningChat(.claude, steering: .steeringRequest, agent: claudeAgent)
        claude.queue("A", delivery: .afterTurn)
        claude.queue("B", delivery: .afterTurn)
        claudeAgent.end(.success(.endTurn))
        let together = await until { claudeAgent.prompts == ["First", "A\n\nB"] }
        XCTAssertTrue(together)

        let openAgent = FakeAgent()
        let opencode = await runningChat(.opencode, steering: .steeringRequest, agent: openAgent)
        opencode.queue("A", delivery: .afterTurn)
        opencode.queue("B", delivery: .afterTurn)
        openAgent.end(.success(.endTurn))
        let first = await until { openAgent.prompts == ["First", "A"] }
        XCTAssertTrue(first)
        XCTAssertEqual(opencode.personQueue.items.map(\.text), ["B"])
        openAgent.end(.success(.endTurn))
        let second = await until { openAgent.prompts == ["First", "A", "B"] }
        XCTAssertTrue(second)
    }

    // MARK: Stopping

    /// Claude Code (also OpenCode, Antigravity, Copilot): Esc stops the turn and the queued messages go right away.
    func testStoppingSendsWhatWasQueued() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        chat.queue("Do this instead", delivery: .afterTurn)
        chat.cancel()
        let sent = await until { agent.prompts == ["First", "Do this instead"] }
        XCTAssertTrue(sent)
        XCTAssertNil(chat.takeDraftToRestore())
    }

    /// Codex: Esc stops the turn and puts what was queued (and steers it hadn't read) back into the box, unsent.
    func testCodexStopPutsTheQueueBackIntoTheBox() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        chat.queue("Steered", delivery: .intoTurn)
        let steered = await until { agent.steers.count == 1 }
        XCTAssertTrue(steered)
        chat.queue("Queued", delivery: .afterTurn)
        chat.cancel()
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"])
        XCTAssertTrue(chat.personQueue.isEmpty)
        XCTAssertEqual(chat.takeDraftToRestore()?.text, "Steered\nQueued")
    }

    /// ⌃Return (Claude Code) / a row's Send now: the turn stops and the queue goes, on every harness (Codex too).
    func testSendNowStopsTheTurnAndSends() async {
        let agent = FakeAgent()
        let chat = await runningChat(.codex, steering: .codexTurnSteer, agent: agent)
        chat.queue("Now please", delivery: .afterTurn)
        chat.sendQueuedNow()
        let sent = await until { agent.prompts == ["First", "Now please"] }
        XCTAssertTrue(sent)
        XCTAssertNil(chat.takeDraftToRestore())
    }

    // MARK: Failures and ends

    /// A failed turn: the queue waits for the person's next message (as Antigravity does after an error), then goes first.
    func testAFailedTurnHoldsTheQueueForTheNextMessage() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        chat.queue("Queued", delivery: .afterTurn)
        agent.end(.failure(Boom()))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"], "a failing turn isn't followed by the queue on its own")
        XCTAssertEqual(chat.personQueue.items.map(\.text), ["Queued"])
        XCTAssertTrue(chat.sendFromPerson("New", context: [], contextNames: nil))
        let sent = await until { agent.prompts == ["First", "Queued\n\nNew"] }
        XCTAssertTrue(sent)
    }

    /// The agent exits mid-turn: nothing queued is lost, it goes back into the box and the chat says so.
    func testAnEndedChatPutsTheQueueBackIntoTheBox() async {
        let agent = FakeAgent()
        let chat = await runningChat(.opencode, steering: .steeringRequest, agent: agent)
        chat.queue("One", delivery: .afterTurn)
        chat.queue("Two", delivery: .afterTurn)
        agent.say(.exited(1))
        let back = await until { chat.personQueue.isEmpty }
        XCTAssertTrue(back)
        XCTAssertEqual(chat.takeDraftToRestore()?.text, "One\nTwo")
        XCTAssertTrue(notices(chat).contains { $0.hasPrefix("Your 2 queued messages weren't sent") })
    }

    // MARK: Editing the queue

    func testEditRemoveAndTakeBackWorkOnHeldMessagesOnly() async {
        let agent = FakeAgent()
        let chat = await runningChat(.antigravity, steering: .promptDuringTurn, agent: agent)
        chat.queue("one", delivery: .afterTurn)
        chat.queue("two", delivery: .afterTurn)
        chat.queue("three", delivery: .afterTurn)
        let ids = chat.personQueue.items.map(\.id)
        chat.removeQueued(ids[1])
        XCTAssertEqual(chat.personQueue.items.map(\.text), ["one", "three"])
        chat.editQueued(ids[2])
        XCTAssertEqual(chat.takeDraftToRestore()?.text, "three")
        XCTAssertEqual(chat.takeBackQueued(), 1, "Antigravity's ↑ takes back everything queued")
        XCTAssertEqual(chat.takeDraftToRestore()?.text, "one")
        XCTAssertTrue(chat.personQueue.isEmpty)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"], "nothing left to send")
    }

    /// (Review) Written before the agent started (or while it waits for a slot): nothing runs to steer, so it goes after
    /// the turn, whatever the key asked for.
    func testAMessageWrittenBeforeTheAgentRunsGoesAfterTheTurn() {
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "claude", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        XCTAssertEqual(chat.phase, .idle)
        XCTAssertTrue(chat.queue("Before it starts", delivery: .intoTurn))
        XCTAssertEqual(chat.personQueue.items.map(\.delivery), [.afterTurn])
        XCTAssertTrue(chat.personQueue.heldForTheTurn.isEmpty, "never shown as steering")
    }

    /// Nothing is queued in a deleted chat (its Undo shows), nor past twenty.
    func testADeletedChatOrAFullQueueTakesNoMore() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .steeringRequest, agent: agent)
        for index in 0..<AgentPaneMessageQueue.maxItems { XCTAssertTrue(chat.queue("\(index)", delivery: .afterTurn)) }
        XCTAssertFalse(chat.queue("too many", delivery: .afterTurn))
        chat.setAside()
        XCTAssertFalse(chat.acceptsQueuedMessage)
        XCTAssertFalse(chat.queue("deleted", delivery: .afterTurn))
    }

    /// Pressing Stop while ready with background tasks or an agent-initiated goal turn forwards cancel to the client
    /// and keeps background state live until the client actually finishes it (no premature hiding of a running goal turn).
    func testStopWhileReadyWithBackgroundWorkClearsStateAndCancelsClient() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .none, agent: agent)
        agent.say(.background(tasks: 1, inTurn: true))
        let sawBackground = await until { chat.backgroundTasks == 1 }
        XCTAssertTrue(sawBackground)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertTrue(chat.worksInBackground)

        let beforeCancels = chat.cancelCount
        var phaseChanges = 0
        chat.onChange = { change in if case .phase = change { phaseChanges += 1 } }
        chat.cancel()

        XCTAssertEqual(chat.cancelCount, beforeCancels + 1)
        let forwarded = await until { agent.cancels >= 1 }
        XCTAssertTrue(forwarded, "Stop while ready with active background work must forward cancel to the client")
        XCTAssertTrue(chat.worksInBackground, "background/goal state stays live until client confirms completion")
        XCTAssertGreaterThanOrEqual(phaseChanges, 1)

        agent.say(.background(tasks: 0, inTurn: false))
        let settled = await until { chat.backgroundTasks == 0 && !chat.worksInBackground }
        XCTAssertTrue(settled, "client completion clears background/goal state")
    }

    /// (PR 548 re-review #1) While Stop is pending on an unsolicited goal turn, synthetic inactivity timeout must not
    /// settle Stop or clear `worksInBackground`; only client completion does.
    func testStopPendingIgnoresSyntheticInactivityUntilClientCompletion() async {
        let oldStale = AgentPaneChat.agentTurnStaleAfter
        AgentPaneChat.agentTurnStaleAfter = .milliseconds(80)
        defer { AgentPaneChat.agentTurnStaleAfter = oldStale }

        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .none, agent: agent)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)

        agent.say(.background(tasks: 0, inTurn: true))
        let inGoal = await until { chat.worksInBackground }
        XCTAssertTrue(inGoal)

        chat.cancel()
        let forwarded = await until { agent.cancels >= 1 }
        XCTAssertTrue(forwarded)

        // Wait well past agentTurnStaleAfter: synthetic inactivity must NOT settle pending Stop.
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(chat.worksInBackground, "inactivity timeout must not settle Stop without client completion")

        // Real client completion settles it cleanly.
        agent.say(.background(tasks: 0, inTurn: false))
        let settled = await until { !chat.worksInBackground }
        XCTAssertTrue(settled, "real client completion settles pending Stop")
    }

    /// (Finding 2) Stop must never cancel or clear another session matched only by the display-only latest-caller PID heuristic.
    func testStopDoesNotTouchUnownedSessionMatchedByLatestCallerPID() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .none, agent: agent)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)

        let otherSessionID = AgentSessionID.make()
        let myPID = getpid()
        AgentSessionCallers.note(otherSessionID, caller: AgentBridgeCaller(parentPID: myPID, name: "test", signature: AgentBridgeCaller.unverifiedSignature))
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(
            sessionID: otherSessionID,
            agentName: "Other CLI",
            colorHex: "#3D6ED9",
            tabID: nil,
            caption: "Using shared session",
            state: .working,
            isPaused: false,
            startedAt: Date()
        ))
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentSessionCallers.forget(otherSessionID)
                AgentAttentionModel.shared.stopped(otherSessionID)
            }
        }
        chat.cancel()
        XCTAssertNotNil(AgentMonitorCenter.shared.entry(for: otherSessionID), "Stop must not affect sessions matched only by latest-caller PID")
    }

    /// Pressing Stop while idle clears any active monitor entry for the chat's session.
    func testStopWhileIdleStillClearsActiveBrowserAttentionState() async {
        let agent = FakeAgent()
        let chat = await runningChat(.claude, steering: .none, agent: agent)
        agent.end(.success(.endTurn))
        let ready = await until { chat.phase == .ready }
        XCTAssertTrue(ready)

        let sessionID = AgentSessionID.make()
        chat.setSessionIDForTests(sessionID)
        AgentMonitorCenter.shared.upsert(AgentMonitorEntry(
            sessionID: sessionID,
            agentName: "Claude Code",
            colorHex: "#D94F3D",
            tabID: nil,
            caption: "Reading x.com",
            state: .working,
            isPaused: false,
            startedAt: Date()
        ))
        addTeardownBlock {
            MainActor.assumeIsolated {
                chat.setSessionIDForTests(nil)
                AgentAttentionModel.shared.stopped(sessionID)
            }
        }
        XCTAssertNotNil(AgentMonitorCenter.shared.entry(for: sessionID))
        chat.cancel()
        XCTAssertNil(AgentMonitorCenter.shared.entry(for: sessionID), "Stop must clear active browser attention state even when idle")
    }

    /// (2026-12-31) A failed chat doesn't bring back a question its queued answer already answered ("Needs you" stays off).
    func testAFailedChatDoesNotAskItsQueuedAnswersAgain() async {
        let agent = FakeAgent()
        let chat = await runningChat(.antigravity, steering: .promptDuringTurn, agent: agent)
        XCTAssertTrue(chat.askPerson(saveKey))
        XCTAssertTrue(chat.queue("Yes, do", delivery: .afterTurn, answers: saveKey))
        agent.say(.exited(1))
        let failed = await until { chat.hasFailed }
        XCTAssertTrue(failed)
        XCTAssertNil(chat.pendingPermission, "a failed chat isn't asked its answered question again")
        XCTAssertFalse(chat.needsAnswer)
        XCTAssertEqual(chat.draftToRestore?.text, "Yes, do", "the answer still goes back in the box")
        await settle()
        XCTAssertNil(chat.pendingPermission)
    }

    // MARK: Coordinator inbox notes (2026-12-31)

    private func makeInboxProject(_ name: String) -> AereProject {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("aere-inbox-\(UUID().uuidString)", isDirectory: true)
        let previousInbox = ProjectInbox.folderOverride, previousChats = ProjectChatStore.folderOverride
        ProjectSpaces.resetForTests()
        ProjectInbox.folderOverride = temp.appendingPathComponent("Inbox", isDirectory: true)
        ProjectChatStore.folderOverride = temp.appendingPathComponent("Chats", isDirectory: true)
        let project = AereProjects.create(name: name, icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: UUID())
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectInbox.flushNow()
                ProjectChatStore.flushNow()
                ProjectInbox.folderOverride = previousInbox
                ProjectChatStore.folderOverride = previousChats
                ProjectSpaces.resetForTests()
                ProjectChatStore.resetForTests()
                if AereProjects.project(project.id) != nil { AereProjects.delete(project.id) }
                try? FileManager.default.removeItem(at: temp)
            }
        }
        return project
    }

    private func readyCoordinator(_ project: AereProject, agent: FakeAgent) async -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let coordinator = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory), isProjectChat: true)
        coordinator.projectSpaceID = project.id
        coordinator.isCoordinator = true
        addTeardownBlock { MainActor.assumeIsolated { coordinator.close() } }
        coordinator.becomeReadyForTests(agent)
        XCTAssertTrue(coordinator.send("Plan it", context: [], contextNames: nil))
        let running = await until { agent.prompts.count == 1 && coordinator.phase == .running }
        XCTAssertTrue(running)
        agent.end(.success(.endTurn))
        let ready = await until { coordinator.phase == .ready }
        XCTAssertTrue(ready)
        return coordinator
    }

    /// Stop while a coordinator's note turn waits for memory sends the note back to its inbox, not into the void.
    func testStoppingANoteWhileItWaitsForMemoryKeepsItForTheCoordinator() async throws {
        let project = makeInboxProject("Note Stop")
        let agent = FakeAgent()
        let coordinator = await readyCoordinator(project, agent: agent)
        let thread = AgentPaneChat(choice: coordinator.choice, workplace: .sameFolder(FileManager.default.temporaryDirectory), isProjectChat: true)
        thread.projectSpaceID = project.id
        thread.projectThreadNumber = 1
        thread.rename("Piece")
        addTeardownBlock { MainActor.assumeIsolated { thread.close() } }
        let busyAgent = FakeAgent()
        let busy = await runningChat(.claude, steering: .none, agent: busyAgent)
        busy.projectSpaceID = project.id
        busy.projectThreadNumber = 2
        busy.rename("Busy")
        addTeardownBlock { MainActor.assumeIsolated { busy.close() } }
        ProjectInbox.threadsForTests = { $0 == project.id ? [thread, busy] : [] }
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "Done.")
        XCTAssertEqual(ProjectInbox.waitingNotes(in: project.id).count, 1)
        ProjectInbox.liveCoordinatorForTests = { $0 == project.id ? coordinator : nil }
        addTeardownBlock { MainActor.assumeIsolated { ProjectInbox.liveCoordinatorForTests = nil } }
        let slots = AgentRunSlots.shared
        let other = AgentRunSlots.Ticket {}
        let maxDeliveries = ProjectLoopFuse.maxDeliveriesInBurst
        ProjectLoopFuse.maxDeliveriesInBurst = 2
        slots.enqueue(other)
        slots.setPressure(true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                slots.finish(other)
                slots.setPressure(false)
                ProjectLoopFuse.maxDeliveriesInBurst = maxDeliveries
            }
        }
        XCTAssertTrue(ProjectInbox.deliverNotes(project.id))
        XCTAssertEqual(coordinator.phase, .waiting)
        XCTAssertTrue(ProjectInbox.waitingNotes(in: project.id).isEmpty, "it was taken for delivery")
        coordinator.cancel()
        XCTAssertEqual(coordinator.phase, .ready)
        XCTAssertEqual(ProjectInbox.waitingNotes(in: project.id).count, 1, "the note comes back")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: project.id)[0].contains("Done."))
        XCTAssertNil(ProjectInbox.owedSince[project.id], "the stopped first folded note didn't start owing")
        XCTAssertFalse(coordinator.entries.contains { $0.from == AgentPaneChat.aereNoteSource }, "the unsent row is taken back")
        XCTAssertFalse(coordinator.entries.contains {
            if case .notice(let text, _) = $0.kind { text == AgentPaneChat.stoppedBeforeItStarted } else { false }
        })
        slots.finish(other)
        slots.setPressure(false)
        XCTAssertTrue(ProjectInbox.deliverNotes(project.id))
        let sent = await until { agent.prompts.count == 2 && coordinator.phase == .running }
        XCTAssertTrue(sent)
        XCTAssertTrue(agent.prompts[1].contains("Done."))
        agent.end(.success(.endTurn))
        _ = await until { coordinator.phase == .ready }
        busyAgent.end(.success(.endTurn))
        _ = await until { busy.phase == .ready }
    }

    /// The coordinator is asked for the same news once, also when what it writes is seen while other threads still work.
    func testCoordinatorIsNotAskedTwiceForTheSameNews() async throws {
        let project = makeInboxProject("Same News")
        let agent = FakeAgent()
        let coordinator = await readyCoordinator(project, agent: agent)
        ProjectInbox.liveCoordinatorForTests = { $0 == project.id ? coordinator : nil }
        addTeardownBlock { MainActor.assumeIsolated { ProjectInbox.liveCoordinatorForTests = nil } }
        let failed = AgentPaneChat(choice: coordinator.choice, workplace: .sameFolder(FileManager.default.temporaryDirectory), isProjectChat: true)
        failed.projectSpaceID = project.id
        failed.projectThreadNumber = 1
        failed.rename("Broken")
        addTeardownBlock { MainActor.assumeIsolated { failed.close() } }
        let busyAgent = FakeAgent()
        let busy = await runningChat(.codex, steering: .none, agent: busyAgent)
        busy.projectSpaceID = project.id
        busy.projectThreadNumber = 2
        busy.rename("Busy")
        addTeardownBlock { MainActor.assumeIsolated { busy.close() } }
        ProjectInbox.threadsForTests = { $0 == project.id ? [failed, busy] : [] }
        ProjectInbox.tellAfter = 0
        ProjectInbox.tellSettle = .milliseconds(30)
        ProjectInbox.tellCoordinator(about: failed, what: "failed", text: "Boom", isProblem: true)
        let before = coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count
        XCTAssertTrue(ProjectInbox.deliverNotes(project.id))
        let delivered = await until { agent.prompts.count == 2 && coordinator.phase == .running }
        XCTAssertTrue(delivered)
        agent.end(.success(.endTurn))
        let ready = await until { coordinator.phase == .ready }
        XCTAssertTrue(ready)
        let askedAgain = await waitUntil(timeout: 0.5) {
            coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count > before + 1
        }
        XCTAssertFalse(askedAgain, "the coordinator is asked for the same news once")
        XCTAssertNil(ProjectInbox.owedSince[project.id], "it answered; nothing is owed")
        busyAgent.end(.success(.endTurn))
        _ = await until { busy.phase == .ready }
    }
}
