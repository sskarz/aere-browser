@testable import Aere_Browser
@testable import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Agents on other machines, 2026-12-29) When a chat may work on another of the person's Macs, what an agent's `ssh` hears otherwise, and that
/// taking it back ends what runs there. That Mac is a few lines here; the real `ssh` and `sshd` are in linux/Tests/AereHostTests/RemoteWorkTests.swift.
@MainActor
final class AgentMachineWorkUnitTests: AereUnitTestCase {
    /// The Mac that is worked on.
    private final class OtherMac {
        let id = UUID()
        private(set) var here: RemoteBytesDesk!, there: RemoteBytesDesk!
        var rule = RemoteWorkRule.ask, isConnected = true, answers = true
        var ends: [RemoteBytesEnd] = []

        init() {
            here = RemoteBytesDesk { [weak self] stream, message in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.there.hearOpener(message, on: stream) } }
            }
            there = RemoteBytesDesk { [weak self] stream, message in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.here.hear(message, on: stream) } }
            }
            there.mayUse = { _ in true }
            there.onOpen = { [weak self] end, _ in
                guard let self, answers else { return nil }
                ends.append(end)
                end.send(Data("SSH-2.0-Test\r\n".utf8))
                return nil
            }
        }
        /// The person changes it there, or the line goes.
        func says(_ rule: RemoteWorkRule? = nil, isConnected: Bool? = nil) {
            self.rule = rule ?? self.rule
            self.isConnected = isConnected ?? self.isConnected
            RemoteMachines.shared.changed()
        }
    }

    private final class QuietAgent: AgentChatClient, @unchecked Sendable {
        let (events, says) = AsyncStream<AgentChatEvent>.makeStream()
        let sendsTurnEnded = false
        /// All it got, in one line: "told " before what Aere says beside a message.
        var got: [String] { lock.withLock { all } }
        private var all: [String] = []
        private let lock = NSLock()
        /// What it answers when it is told something, and what happens meanwhile.
        var refusal: AgentChatError?
        var onTold: @MainActor () -> Void = {}
        func tell(_ words: String) async throws {
            lock.withLock { all.append("told " + words) }
            await onTold()
            if let refusal { throw refusal }
        }
        func start() async throws -> AgentChatAgentInfo { .init(name: "quiet", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
            if case .text(let text)? = content.first { lock.withLock { all.append(text) } }
            return .endTurn
        }
        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
        func cancel() async {}
        func close() async {}
    }

    private let work = AgentMachineWork.shared
    private var mac: OtherMac!
    private var heard: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        AgentMachineWork.shared.resetForTests()
        AereSettings.shared.setAgentsEnabled(true)
        let mac = OtherMac()
        self.mac = mac
        RemoteMachines.shared.add(RemoteMachine(id: mac.id, name: "Mac mini", host: "host-of-the-mini"), link: nil)
        AgentMachineWork.shared.wayForTests = { [weak mac] id in
            guard let mac, mac.isConnected, id == mac.id else { return nil }
            return .init(there: RemoteWorkHere(rule: mac.rule, user: "ada"), bytes: mac.here)
        }
        AgentMachineWork.shared.follow()
        addTeardownBlock {
            MainActor.assumeIsolated {
                RemoteMachines.shared.remove(mac.id)
                AgentMachineWork.shared.resetForTests()
                AereSettings.shared.setAgentsEnabled(false)
            }
        }
    }

    private func makeChat(_ kind: AgentPaneAgentKind = .claude) -> AgentPaneChat {
        let chat = AgentPaneChat(choice: AgentPaneAgentChoice(kind: kind, displayName: kind == .claude ? "Claude Code" : "Codex", isAvailable: true, unavailableReason: nil, models: []),
                                 workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    /// As the agent's `ssh`: what it hears lands in `heard`, "open" when it is through.
    @discardableResult
    private func ssh(_ chat: AgentPaneChat, _ command: String? = "npm test") -> UUID {
        let run = UUID()
        work.open(mac.id.uuidString.lowercased(), for: chat, run: run, command: command) { [weak self] result in
            switch result {
            case .success: self?.heard.append("open")
            case .failure(let problem): self?.heard.append(problem.text)
            }
        }
        return run
    }

    private func answer(_ chat: AgentPaneChat, _ option: String) {
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: option)
    }

    func testAChatIsAskedOnce() async throws {
        let chat = makeChat()
        ssh(chat)
        ssh(chat, "git pull")
        let request = try XCTUnwrap(chat.pendingPermission)
        XCTAssertEqual(request.machine, "Mac mini")
        XCTAssertEqual(request.toolCall.detail, "npm test")
        XCTAssertEqual(request.options.map(\.kind), ["reject_once", "allow_always", "allow_once"])
        XCTAssertTrue(work.shown(for: chat.projectKey).isEmpty)
        XCTAssertTrue(heard.isEmpty)
        answer(chat, "chat")
        var isDone = await waitUntil { self.heard == ["open", "open"] }
        XCTAssertTrue(isDone, "\(heard)")
        XCTAssertNil(chat.pendingPermission, "two commands, one question")
        XCTAssertEqual(work.shown(for: chat.projectKey).map(\.name), ["Mac mini"])
        ssh(chat)
        isDone = await waitUntil { self.heard.count == 3 }
        XCTAssertTrue(isDone)
        XCTAssertNil(chat.pendingPermission)
        XCTAssertNil(RemoteMachines.shared.machine(mac.id)?.agentWork, "a yes for this chat is kept nowhere")

        let other = makeChat()
        ssh(other)
        XCTAssertNotNil(other.pendingPermission, "each chat by itself")
    }

    func testStopWorkingThereEndsWhatRuns() async throws {
        let chat = makeChat()
        ssh(chat)
        answer(chat, "chat")
        var isDone = await waitUntil { self.heard == ["open"] }
        XCTAssertTrue(isDone)
        var isOver = false
        mac.ends.first?.onEnd = { _ in isOver = true }
        work.stop(chat.projectKey, on: mac.id)
        isDone = await waitUntil { isOver }
        XCTAssertTrue(isDone)
        XCTAssertTrue(work.shown(for: chat.projectKey).isEmpty)
        ssh(chat)
        XCTAssertNotNil(chat.pendingPermission)
    }

    func testANoStandsUntilThePersonWrites() {
        let chat = makeChat()
        ssh(chat)
        answer(chat, "deny")
        ssh(chat)
        XCTAssertEqual(heard, Array(repeating: "The person said no to this chat working on Mac mini.", count: 2))
        XCTAssertNil(chat.pendingPermission)
        chat.becomeReadyForTests(QuietAgent())
        XCTAssertTrue(chat.send("Go on", context: [], contextNames: nil))
        ssh(chat)
        XCTAssertNotNil(chat.pendingPermission)
    }

    func testAnAnswerAfterTheCommandGaveUp() async throws {
        AgentMachineWork.patience = 0.05
        let chat = makeChat()
        ssh(chat)
        let isDone = await waitUntil { self.heard.count == 1 }
        XCTAssertTrue(isDone)
        XCTAssertEqual(heard, ["The person hasn\u{2019}t answered yet whether this chat may work on Mac mini. Their answer will come as a message."])
        XCTAssertNotNil(chat.pendingPermission, "the question stays")
        answer(chat, "chat")
        XCTAssertEqual(work.shown(for: chat.projectKey).count, 1)
    }

    func testAlwaysNeedsThisMacsOwnWord() async throws {
        let chat = makeChat()
        ssh(chat)
        answer(chat, "always")
        let isDone = await waitUntil { RemoteMachines.shared.machine(self.mac.id).map(self.work.rule) == .always }
        XCTAssertTrue(isDone)
        let other = makeChat()
        ssh(other)
        XCTAssertNil(other.pendingPermission)
        work.stop(other.projectKey, on: mac.id)
        ssh(other)
        XCTAssertNotNil(other.pendingPermission, "stopped is stopped, for that chat")

        let third = makeChat()
        heard = []
        ssh(third)
        let isOpen = await waitUntil { self.heard == ["open"] }
        XCTAssertTrue(isOpen)
        var isOver = false
        mac.ends.last?.onEnd = { _ in isOver = true }
        work.set(.ask, for: mac.id)
        let isEnded = await waitUntil { isOver }
        XCTAssertTrue(isEnded, "what ran by it alone ends with it")
        XCTAssertTrue(work.shown(for: chat.projectKey).count == 1 && work.shown(for: other.projectKey).isEmpty, "only what this chat itself was allowed stays")
        // The setting as it was, put back by some program.
        RemoteMachines.shared.update(mac.id) { $0.agentWork = "always" }
        XCTAssertEqual(RemoteMachines.shared.machine(mac.id).map(work.rule), .ask)
        RemoteMachines.shared.update(mac.id) { $0.agentWork = "newer" }
        XCTAssertEqual(RemoteMachines.shared.machine(mac.id).map(work.rule), .never, "a rule this Aere doesn't know lets nobody on")
    }

    func testAlwaysAnswersWhatOtherChatsAsk() async throws {
        AgentMachineWork.patience = 0.05
        let gaveUp = makeChat(), no = makeChat()
        ssh(gaveUp)
        ssh(no)
        let hasGivenUp = await waitUntil { self.heard.count == 2 }
        XCTAssertTrue(hasGivenUp)
        answer(no, "deny")
        AgentMachineWork.patience = 90
        heard = []
        let waits = makeChat(), chat = makeChat()
        ssh(waits)
        ssh(chat)
        answer(chat, "always")
        let isDone = await waitUntil { self.heard == ["open", "open"] }
        XCTAssertTrue(isDone, "\(heard)")
        XCTAssertNil(waits.pendingPermission)
        XCTAssertNil(gaveUp.pendingPermission, "nothing is left to ask")
        XCTAssertEqual(work.shown(for: waits.projectKey).count, 1)
        no.becomeReadyForTests(QuietAgent())
        XCTAssertTrue(no.send("Go on", context: [], contextNames: nil))
        ssh(no)
        XCTAssertNotNil(no.pendingPermission, "its no counts more than an Always")
    }

    /// "Always" is there only once the Keychain has it.
    func testWhatWasPickedLastCounts() async throws {
        work.set(.always, for: mac.id)
        work.set(.never, for: mac.id)
        let chat = makeChat()
        // The Keychain's steps go one after another: once a third is through, the two before it are.
        let areThrough = expectation(description: "the words before it")
        RemoteWorkWord.give("another-host") { areThrough.fulfill() }
        await fulfillment(of: [areThrough], timeout: 5)
        RemoteWorkWord.takeBack("another-host")
        XCTAssertEqual(RemoteMachines.shared.machine(mac.id).map(work.rule), .never)
        ssh(chat)
        XCTAssertEqual(heard, ["The person doesn\u{2019}t let agents work on Mac mini."])
    }

    /// Taken out and connected again, it is a Mac like any new one.
    func testAMacThatWasTakenOutStartsAtAsking() async throws {
        work.set(.always, for: mac.id)
        let isAlways = await waitUntil { RemoteMachines.shared.machine(self.mac.id).map(self.work.rule) == .always }
        XCTAssertTrue(isAlways)
        RemoteMachines.shared.remove(mac.id)
        RemoteMachines.shared.add(RemoteMachine(id: mac.id, name: "Mac mini", host: "host-of-the-mini"), link: nil)
        RemoteMachines.shared.update(mac.id) { $0.agentWork = "always" }
        XCTAssertEqual(RemoteMachines.shared.machine(mac.id).map(work.rule), .ask, "the word for it went with it")
    }

    func testNeverOnEitherSideCounts() async throws {
        let chat = makeChat()
        XCTAssertNotNil(work.line)
        ssh(chat)
        answer(chat, "chat")
        var isDone = await waitUntil { self.heard == ["open"] }
        XCTAssertTrue(isDone)
        var isOver = false
        mac.ends.first?.onEnd = { _ in isOver = true }
        mac.says(.never)
        isDone = await waitUntil { isOver }
        XCTAssertTrue(isDone, "taken back there, what runs ends")
        ssh(chat)
        XCTAssertEqual(heard.last, "The person doesn\u{2019}t let agents work on Mac mini.")
        XCTAssertNil(work.line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentMachineWork.program.path))
        XCTAssertTrue(work.shown(for: chat.projectKey).isEmpty)
        mac.says(.ask)
        XCTAssertNotNil(work.line)
        ssh(chat)
        XCTAssertNotNil(chat.pendingPermission, "no yes outlives a Never")
        work.set(.never, for: mac.id)
        XCTAssertNil(work.line)
        XCTAssertNil(chat.pendingPermission, "nor does a question")
        XCTAssertEqual(heard.last, "The person doesn\u{2019}t let agents work on Mac mini.")
    }

    /// What agents are told doesn't change with every lost line: an agent's instructions are read once and kept.
    func testALostLineChangesNothingAgentsAreTold() throws {
        let line = try XCTUnwrap(work.line)
        XCTAssertTrue(line.hasPrefix("The person's other Macs, by ssh: mac-mini. "), line)
        // (Without the place of the program, which is long in a test.)
        XCTAssertLessThan(line.replacingOccurrences(of: AgentMachineWork.program.path, with: "").count, 200)
        // Codex alone has it in its own instructions, with where its commands run.
        let codex = try XCTUnwrap(work.codexLine)
        XCTAssertTrue(codex.hasPrefix("This chat's commands run on ") && codex.hasSuffix(line + " " + AgentMachineWork.codexSandbox), codex)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: AgentMachineWork.program.path)[.posixPermissions] as? Int, 0o700)
        mac.says(isConnected: false)
        XCTAssertEqual(work.line, line)
        ssh(makeChat())
        XCTAssertEqual(heard, ["Mac mini isn\u{2019}t connected to this Mac right now."])
    }

    /// Codex keeps the instructions a chat began with: one that goes on is told once of a Mac that was connected later.
    /// Sends each of them once the one before it is answered; all the agent got by then.
    private func says(_ words: [String], in chat: AgentPaneChat, _ agent: QuietAgent) async -> [String] {
        for text in words {
            let before = agent.got.filter { !$0.hasPrefix("told ") }.count
            XCTAssertTrue(chat.send(text, context: [], contextNames: nil))
            let isOver = await waitUntil { agent.got.filter { !$0.hasPrefix("told ") }.count > before && chat.phase == .ready }
            XCTAssertTrue(isOver, text)
        }
        return agent.got
    }

    func testACodexChatThatGoesOnHearsOnceOfAnotherMac() async throws {
        defer { AgentChatMacs.clear() }
        let line = try XCTUnwrap(work.codexLine)
        let codex = makeChat(.codex), agent = QuietAgent()
        codex.becomeReadyForTests(agent, session: "s-1")
        var got = await says(["/status", "one", "two"], in: codex, agent)
        XCTAssertEqual(got, ["/status", "told " + line, "one", "two"])
        // As after a relaunch: the chat is another object, its session the same.
        let again = QuietAgent(), reopened = makeChat(.codex)
        reopened.becomeReadyForTests(again, session: "s-1")
        got = await says(["three"], in: reopened, again)
        XCTAssertEqual(got, ["three"])
        // Another Mac came since.
        AgentChatMacs.set(AgentChatMacs.mark(["studio"]), of: "s-1")
        let later = QuietAgent(), another = makeChat(.codex)
        another.becomeReadyForTests(later, session: "s-1")
        got = await says(["four"], in: another, later)
        XCTAssertEqual(got, ["told " + line, "four"])
        // The others read them where they stand.
        let claude = makeChat(), other = QuietAgent()
        claude.becomeReadyForTests(other, session: "s-2")
        got = await says(["one"], in: claude, other)
        XCTAssertEqual(got, ["one"])
        // None is left to work on.
        mac.says(.never)
        let last = QuietAgent(), alone = makeChat(.codex)
        alone.becomeReadyForTests(last, session: "s-3")
        got = await says(["five"], in: alone, last)
        XCTAssertEqual(got, ["five"])
    }

    /// Codex drops what it was told beside its instructions when it shortens a chat; a copy of a chat knows what the chat does.
    func testACodexChatThatWasShortenedHearsAgain() async throws {
        defer { AgentChatMacs.clear() }
        let line = "told " + (try XCTUnwrap(work.codexLine))
        let chat = makeChat(.codex), agent = QuietAgent()
        chat.becomeReadyForTests(agent, session: "s-1")
        var got = await says(["/Users/ada/notes.txt says what?", "two"], in: chat, agent)
        XCTAssertEqual(got, [line, "/Users/ada/notes.txt says what?", "two"], "a path is no command")
        agent.says.yield(.forkedSession("s-2"))
        let isCopied = await waitUntil { AgentChatMacs.told("s-2") != nil }
        XCTAssertTrue(isCopied)
        XCTAssertEqual(AgentChatMacs.told("s-2"), AgentChatMacs.told("s-1"))
        agent.says.yield(.forgotWhatItWasTold(hasInstructions: true))
        let isForgotten = await waitUntil { AgentChatMacs.told("s-1") == nil }
        XCTAssertTrue(isForgotten)
        got = await says(["three", "four"], in: chat, agent)
        XCTAssertEqual(Array(got.suffix(3)), [line, "three", "four"])
    }

    /// The person's message goes whatever comes of it, and Stop counts meanwhile.
    func testACodexThatCantBeToldStillGetsTheMessage() async throws {
        defer { AgentChatMacs.clear() }
        let line = "told " + (try XCTUnwrap(work.codexLine))
        let chat = makeChat(.codex), agent = QuietAgent()
        chat.becomeReadyForTests(agent, session: "s-1")
        agent.refusal = .agentError("unknown method")
        var got = await says(["one"], in: chat, agent)
        XCTAssertEqual(got, [line, "one"])
        XCTAssertNil(AgentChatMacs.told("s-1"))
        // No answer in time: it may have the words, so that was the last try.
        agent.refusal = .timedOut("thread/inject_items")
        got = await says(["two", "three"], in: chat, agent)
        XCTAssertEqual(got, [line, "one", line, "two", "three"])

        let stopped = makeChat(.codex), other = QuietAgent()
        stopped.becomeReadyForTests(other, session: "s-2")
        other.onTold = { [weak stopped] in stopped?.cancel() }
        XCTAssertTrue(stopped.send("one", context: [], contextNames: nil))
        let isOver = await waitUntil { other.got == [line] && stopped.phase == .ready }
        XCTAssertTrue(isOver, "\(other.got)")
    }

    /// Neither another order of them nor other words of Aere's are news.
    func testWhichMacsAChatKnowsGoesByTheirNames() {
        XCTAssertEqual(AgentChatMacs.mark(["mini", "studio"]), AgentChatMacs.mark(["studio", "mini"]))
        XCTAssertNotEqual(AgentChatMacs.mark(["mini"]), AgentChatMacs.mark(["mini", "studio"]))
    }

    func testAMacThatDoesntAnswer() async throws {
        mac.answers = false
        mac.says(.always)
        AgentMachineWork.answerTimeout = 0.05
        let chat = makeChat()
        ssh(chat)
        let isDone = await waitUntil { self.heard.count == 1 }
        XCTAssertTrue(isDone)
        XCTAssertEqual(heard, ["Mac mini didn\u{2019}t answer in time."])
    }

    /// Between that Mac's first words and the moment the helper has the socket, nothing is lost, nor that it was all.
    func testNothingIsLostBeforeTheHelperHasIt() async throws {
        let isAllSaid = expectation(description: "that Mac's words are here")
        mac.says(.always)
        mac.there.onOpen = { end, _ in
            end.send(Data("a".utf8))
            end.send(Data("b".utf8))
            end.finish()
            DispatchQueue.main.async { isAllSaid.fulfill() }
            return nil
        }
        let chat = makeChat()
        var opened: AgentMachineWork.Opened?
        work.open(mac.id.uuidString, for: chat, run: UUID(), command: nil) { opened = try? $0.get() }
        let isOpen = await waitUntil { opened != nil }
        XCTAssertTrue(isOpen)
        await fulfillment(of: [isAllSaid], timeout: 5)
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        let helper = ends[1]
        defer { close(helper) }
        _ = fcntl(helper, F_SETFL, O_NONBLOCK)
        let stream = try XCTUnwrap(opened)
        stream.carry(RemoteBytesPump(ends[0], stream.end))
        var got: [UInt8] = [], isAll = false
        let isDone = await waitUntil {
            var bytes = [UInt8](repeating: 0, count: 8)
            let count = Darwin.read(helper, &bytes, 8)
            if count > 0 { got += bytes.prefix(count) }
            if count == 0 { isAll = true }
            return isAll
        }
        XCTAssertTrue(isDone, "it ends, though the helper still waits")
        XCTAssertEqual(got, Array("ab".utf8))
    }

    func testAChatThatEndsTakesItsQuestionAlong() {
        let chat = makeChat()
        ssh(chat)
        chat.close()
        XCTAssertEqual(heard, ["This chat has ended."])
        XCTAssertTrue(work.shown(for: chat.projectKey).isEmpty)
    }

    /// (Screen and terminal) What Settings refuses a device that uses this screen, the question in the chat doesn't give it either.
    func testADeviceThatUsesThisScreenLetsOneChatOnNotAll() throws {
        let hands = ScreenHands(), delay = AgentPanePermissionCard.answerGuardDelay
        AgentPanePermissionCard.answerGuardDelay = 0
        ScreenHands.onAct = { _ in }
        addTeardownBlock { MainActor.assumeIsolated {
            AgentPanePermissionCard.answerGuardDelay = delay
            hands.letGo()
            ScreenHands.onAct = nil
            ScreenHands.forgetForTests()
        } }
        let chat = makeChat()
        ssh(chat)
        let card = AgentPanePermissionCard(request: try XCTUnwrap(chat.pendingPermission), agentName: "Codex"), always = try XCTUnwrap(card.buttons.first { $0.option.kind == "allow_always" })
        var answers: [String] = []
        card.onAnswer = { answers.append($0) }
        always.button.performClick(nil)
        XCTAssertEqual(answers, [always.option.id], "the person here may")
        hands.heed([.key(0, isDown: true)], on: CGMainDisplayID())
        XCTAssertFalse(ScreenHands.isPersonHere)
        always.button.performClick(nil)
        XCTAssertEqual(answers, [always.option.id, "chat"])
    }

    /// Two devices hold something down when Aere crashes: the next one lets go of both, once macOS lets it.
    func testWhatWasDownInACrashIsLetGo() {
        let one = ScreenHands(), other = ScreenHands(), point = RemotePoint(0.5, 0.5)
        var acts: [RemoteHandAct] = []
        ScreenHands.onAct = { acts.append($0) }
        MacScreen.systemForTests = (true, true)
        addTeardownBlock { MainActor.assumeIsolated {
            one.letGo()
            other.letGo()
            ScreenHands.onAct = nil
            MacScreen.systemForTests = nil
            ScreenHands.forgetForTests()
        } }
        ScreenHands.letGoOfLeftovers()
        XCTAssertEqual(acts, [], "nothing was down")
        one.heed([.modifiers(.command), .key(8, isDown: true)], on: CGMainDisplayID())
        other.heed([.button(.right, isDown: true, count: 1, at: point), .button(.right, isDown: false, count: 1, at: point), .button(.left, isDown: true, count: 1, at: point)], on: CGMainDisplayID())
        acts = []
        ScreenHands.crashForTests()
        MacScreen.systemForTests = (true, false)
        ScreenHands.letGoOfLeftovers()
        XCTAssertEqual(acts, [], "macOS would ignore it")
        MacScreen.systemForTests = (true, true)
        ScreenHands.letGoOfLeftovers()
        XCTAssertEqual(acts.count, 2, "\(acts)")
        guard case .button(.left, isDown: false, count: 1, at: _)? = acts.first else { return XCTFail("\(acts)") }
        XCTAssertEqual(acts.last, .modifiers([]))
        acts = []
        ScreenHands.letGoOfLeftovers()
        XCTAssertEqual(acts, [], "once")
    }

    /// What a device may is made more only by the person here, and less by whoever presses: VoiceOver presses as a program does.
    func testLessIsAlwaysAllowedAndMoreIsnt() {
        let hands = ScreenHands(), picker = RemoteGrantPicker(.screen, id: "test")
        ScreenHands.onAct = { _ in }
        addTeardownBlock { MainActor.assumeIsolated {
            hands.letGo()
            ScreenHands.onAct = nil
            ScreenHands.forgetForTests()
        } }
        var grants = RemoteGrants(screen: .look, terminal: true)
        picker.onPick = {
            grants = $0(grants)
            picker.show(grants)
        }
        picker.show(grants)
        hands.heed([.key(0, isDown: true)], on: CGMainDisplayID())
        XCTAssertFalse(ScreenHands.isPersonHere)
        picker.buttons.last?.performClick(nil)
        XCTAssertEqual(grants, RemoteGrants(screen: .look, terminal: true))
        picker.buttons.first?.performClick(nil)
        XCTAssertEqual(grants, RemoteGrants(terminal: true))
        picker.buttons.last?.performClick(nil)
        XCTAssertEqual(grants, RemoteGrants(terminal: true))
    }

    /// A project's rules and its coordinator's "always" are for an agent's own questions.
    func testNothingElseAnswersIt() throws {
        let chat = makeChat()
        ssh(chat)
        let request = try XCTUnwrap(chat.pendingPermission)
        let out = RemoteOut.ask(request, holdsTurn: false), back = RemoteIn.ask(out)
        XCTAssertEqual(back.machine, "Mac mini")
        XCTAssertFalse(chat.isAnsweredByMessage(request))
        let project = AereProjects.create(name: "Shop", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [], coordinator: .claude, profileID: UUID())
        addTeardownBlock { MainActor.assumeIsolated { AereProjects.delete(project.id) } }
        chat.projectSpaceID = project.id
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: request, in: chat))
        XCTAssertFalse(ProjectCoordinator.wouldHold(request, in: chat, whoeverWroteLast: true))
        XCTAssertFalse(ProjectCoordinator.answer(.alwaysInProject, thread: chat.projectKey, requestID: request.id))
        XCTAssertNotNil(chat.pendingPermission)
    }

    func testAStepSaysWhereItRuns() {
        let call = AgentChatToolCall(id: "1", title: "`\(AgentMachineWork.shownProgram) mac-mini \"npm test\"`", kind: "execute", status: .completed)
        XCTAssertEqual(AgentPaneToolText.phrase(for: call).text(in: .done), "Ran the tests on Mac mini")
        let looks = AgentChatToolCall(id: "2", title: "`\(AgentMachineWork.shownProgram) mac-mini \"sw_vers\"`", kind: "execute", status: .completed)
        XCTAssertEqual(AgentPaneToolText.phrase(for: looks).text(in: .done), "Checked the system on Mac mini")
    }

    func testTwoMacsOfOneName() {
        let second = RemoteMachine(name: "Mac mini", host: "host-of-another-mini")
        RemoteMachines.shared.add(second, link: nil)
        addTeardownBlock { MainActor.assumeIsolated { RemoteMachines.shared.remove(second.id) } }
        work.follow()
        XCTAssertEqual(work.name(ofAlias: "mac-mini"), "Mac mini (mac-mini)")
        XCTAssertEqual(work.name(ofAlias: "mac-mini-2"), "Mac mini (mac-mini-2)")
        XCTAssertEqual(work.places.map(\.name), ["Mac mini (mac-mini)"])
        RemoteMachines.shared.remove(mac.id)
        work.follow()
        XCTAssertNil(work.name(ofAlias: "mac-mini"), "nobody gets it")
        XCTAssertEqual(work.name(ofAlias: "mac-mini-2"), "Mac mini")
    }

    /// Its key comes with the first line to it.
    func testANewMacKeepsItsName() {
        let new = RemoteMachine(name: "Virtual Mac", host: nil)
        RemoteMachines.shared.add(new, link: nil)
        addTeardownBlock { MainActor.assumeIsolated { RemoteMachines.shared.remove(new.id) } }
        work.follow()
        XCTAssertEqual(work.name(ofAlias: "virtual-mac"), "Virtual Mac")
        RemoteMachines.shared.update(new.id) { $0.host = "host-of-the-virtual-one" }
        work.follow()
        XCTAssertEqual(work.name(ofAlias: "virtual-mac"), "Virtual Mac")
        XCTAssertNil(work.name(ofAlias: "virtual-mac-2"))
    }

    /// Antigravity shows its model only what skills there are.
    func testAntigravityHasItAsASkillWhileThereIsOne() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for kind in [AgentPaneAgentKind.claude, .codex] { OtherMacsSkill.install(for: kind, home: home) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), [])
        OtherMacsSkill.install(for: .antigravity, home: home)
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".gemini/skills/aere-other-macs/SKILL.md"), encoding: .utf8), OtherMacsSkill.text)
        OtherMacsSkill.remove(home: home)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(".gemini/skills").path), [])
        let description = try XCTUnwrap(OtherMacsSkill.text.components(separatedBy: "\n").first { $0.hasPrefix("description: ") })
        XCTAssertLessThanOrEqual(description.count, ProjectSkill.maxDescriptionCharacters)
        // YAML: nothing in it reads as another key.
        XCTAssertFalse(description.dropFirst("description: ".count).contains(": "))
    }

    /// Aere's threads block signals, and what an agent cancels has to hear them.
    func testAnAgentHearsSignals() async throws {
        let agent = AgentChatProcess()
        var all = sigset_t(), before = sigset_t()
        sigfillset(&all)
        pthread_sigmask(SIG_SETMASK, &all, &before)
        let started = Result { try agent.start(AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "kill -TERM $$; sleep 60"],
                                                                      environment: [:], workingDirectory: nil)) }
        pthread_sigmask(SIG_SETMASK, &before, nil)
        try started.get()
        let isOver = await waitUntil { agent.hasExited }
        XCTAssertTrue(isOver, "it went on")
        if !isOver { kill(-agent.processIdentifier, SIGKILL) }
    }

    // MARK: This Mac as the one that is worked on

    func testThisMacsAlwaysNeedsItsOwnWordToo() async throws {
        let host = RemoteHostWork.shared, defaults = AereSettings.shared.defaults
        addTeardownBlock { MainActor.assumeIsolated { RemoteHostWork.shared.set(.ask) } }
        XCTAssertEqual(host.rule, .ask)
        defaults.set("always", forKey: RemoteHostWork.ruleKey)
        XCTAssertEqual(host.rule, .ask, "a setting any program can write")
        host.set(.always)
        let isDone = await waitUntil { host.rule == .always }
        XCTAssertTrue(isDone)
        host.set(.never)
        XCTAssertEqual(host.rule, .never)
        XCTAssertFalse(host.mayWork("nobody"))
        XCTAssertNil(host.state(for: "nobody"), "only a Mac the person let in hears of it")
    }
}
