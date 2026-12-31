@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Coordinator inbox, 2026-12-14) What a project's coordinator hears about its threads: cards kept until the
/// coordinator chat is there (and on disk), the "ended without a report" safety net, the short batched notes the
/// coordinator agent gets (only while idle, at most a few without the person), and away mode's catch-up card and
/// notifications. Fake agents behind the chats (they echo what they're sent).
extension AgentPaneE2ETests {
    private func inboxProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space) {
        addTeardownBlock { MainActor.assumeIsolated { ProjectSpaces.resetForTests() } }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("aere-skill-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ProjectSkill.homeOverride = home
        addTeardownBlock {
            ProjectSkill.homeOverride = nil
            try? FileManager.default.removeItem(at: home)
        }
        paneUseProjectChatFolder()
        let folder = try makePlainFolder(name)
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        addTeardownBlock { MainActor.assumeIsolated { paneRemoveProject(controller, space.id) } }
        return (controller, window, space)
    }

    private func inboxCards(_ chat: AgentPaneChat) -> [AgentPaneCard] {
        chat.entries.compactMap { if case .card(let card) = $0.kind { card } else { nil } }
    }

    /// The person starts a thread from the project (no coordinator chat yet), as the panel's New thread does.
    private func startPersonThread(_ controller: BrowserWindowController, _ space: UUID, task: String) async throws -> AgentPaneChat {
        let result = await ProjectMCPTools.startThread(.claude, task: task, in: space, byCoordinator: nil,
                                                       owner: controller.agentPaneController)
        guard case .success(let started) = result else { throw XCTSkip("the thread didn't start: \(result)") }
        return started.chat
    }

    /// (PR agent commands) A slash command the person types in a thread ("/compact") is theirs: the coordinator gets no
    /// note (and isn't woken), and the thread keeps its name. The note about the thread's first turn says the person
    /// started it, so the coordinator never takes it for one of its own.
    /// (Review) A command with work in it ("/review the login page") is the thread's work: the coordinator hears how it
    /// went. Only that one turn is the command's: the next is reported again.
    func testAThreadCommandWithWorkInItStillReachesTheCoordinator() async throws {
        let rig = paneRig()
        rig.launcher.commandsByKind[.claude] = [AgentChatCommand(name: "compact", description: "Shorten the conversation"),
                                                AgentChatCommand(name: "review", description: "Review a change", hint: "what to review")]
        rig.launcher.silentCommands = ["compact"]
        let (controller, _, space) = try inboxProject("command-work-site")
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        let thread = try await startPersonThread(controller, space.id, task: "Tidy the README")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        _ = await waitUntil(timeout: 3) { !ProjectInbox.waitingNotes(in: space.id).isEmpty }
        let first = ProjectInbox.waitingNotes(in: space.id)
        XCTAssertEqual(first.count, 1, "\(first)")
        XCTAssertTrue(first.last?.hasSuffix("(The person started this thread, not you.)") == true, "\(first)")
        let title = thread.title

        XCTAssertTrue(thread.send("/compact", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) {
            thread.phase == .ready && thread.entries.contains { if case .notice(let text, _) = $0.kind { text.contains("ran /compact") } else { false } }
        }
        XCTAssertTrue(thread.lastEndedTurnWasQuietCommand)
        // The note (if any) is added in the same call that adds the line, so there is nothing to wait for.
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id), first, "nothing new for the coordinator")
        XCTAssertEqual(thread.title, title, "a command doesn't rename the thread")

        XCTAssertTrue(thread.send("/review the login page", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { thread.phase == .ready && ProjectInbox.waitingNotes(in: space.id) != first }
        XCTAssertFalse(thread.lastEndedTurnWasQuietCommand)
        XCTAssertNotEqual(ProjectInbox.waitingNotes(in: space.id), first, "the coordinator hears about the review")
    }

    /// (Second review) A coordinator whose wake fails twice, with Try again between: it reopens from its own record each
    /// time (one coordinator record, its key kept), and only the newest "Your message wasn't sent" has Try again: the
    /// older one, among its saved rows, doesn't.
    func testACoordinatorTriedAgainTwiceKeepsOneRecordAndOneTryAgain() async throws {
        let rig = paneRig()
        rig.launcher.claudeKeepsSessions()
        let (controller, window, space) = try inboxProject("retry-site")
        let first = try await paneCoordinator(controller, space.id, message: "Plan it")
        let panes = controller.agentPaneController
        XCTAssertTrue(panes.chat === first, "the project page shows its coordinator")
        _ = await waitUntil(timeout: 5) { first.phase == .ready && !first.isBusy }
        let key = first.projectKey

        func failWake(_ chat: AgentPaneChat, _ text: String) async {
            _ = await waitUntil(timeout: 5) { chat.phase == .ready && !chat.isBusy }
            XCTAssertTrue(chat.rest())
            rig.launcher.startErrorsByKind[.claude] = .timedOut("session/load")
            XCTAssertTrue(chat.send(text, context: [], contextNames: nil))
            _ = await waitUntil(timeout: 5) { chat.hasFailed }
            rig.launcher.startErrorsByKind = [:]
        }
        func unsentLines(_ chat: AgentPaneChat) -> [Int] {
            chat.entries.filter { if case .notice(AgentPaneChat.unsentNotice, _) = $0.kind { true } else { false } }.map(\.id)
        }

        await failWake(first, "Start the tests")
        panes.retryFailedChat()
        _ = await waitUntil(timeout: 8) { panes.chat !== first && panes.chat?.phase == .ready && panes.chat?.isBusy == false }
        let second = try XCTUnwrap(panes.chat)
        XCTAssertTrue(second.isCoordinator)
        XCTAssertEqual(second.projectKey, key, "the same coordinator")
        XCTAssertEqual(ProjectChatStore.records(in: space.id).filter { $0.role == .coordinator }.count, 1, "no second record")
        XCTAssertEqual(unsentLines(second).count, 1, "the saved line is there")
        XCTAssertNil(second.retryNoticeID, "a saved line never has Try again")

        await failWake(second, "Start the tests again")
        let lines = unsentLines(second)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(second.retryNoticeID, lines.last)
        window.layoutIfNeeded()
        let newest = try paneFind("aere.agentPane.notice.\(lines[1]).tryAgain", in: window)
        XCTAssertFalse(newest.isHiddenOrHasHiddenAncestor)
        let older = driver.findView(identifier: "aere.agentPane.notice.\(lines[0]).tryAgain", in: window)
        XCTAssertTrue(older == nil || older!.isHiddenOrHasHiddenAncestor, "the older line has no link")
    }

    /// The project's page has words of its own for the box: while the coordinator's question is up they say that it is the answer.
    func testTheCoordinatorsBoxSaysThatItAnswersItsQuestion() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("answer-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        let pane = try paneView(controller)
        XCTAssertTrue(coordinator.askPerson(AgentChatQuestion(text: "Which colour?", options: [.init(label: "Red")], allowsOther: true)))
        controller.agentPaneController.refreshProjectPage()
        XCTAssertEqual(pane.composer.placeholder, "Answer \(coordinator.choice.displayName)…")
        coordinator.answerPermission(requestID: coordinator.pendingPermission?.id, optionID: "choice.0")
        XCTAssertFalse(pane.composer.placeholder.hasPrefix("Answer "), pane.composer.placeholder)
    }

    /// A thread that asked the person something (its question waits without a turn) isn't finished without a report.
    func testAThreadWhoseQuestionStillWaitsIsNotCalledFinished() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("asking-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let thread = try await startPersonThread(controller, space.id, task: "[slow] Pick a colour")
        _ = await waitUntil(timeout: 8) { thread.phase == .running && thread.entries.count >= 2 }
        XCTAssertTrue(thread.askPerson(AgentChatQuestion(text: "Which colour?", options: [.init(label: "Red"), .init(label: "Blue")])))
        try XCTUnwrap(rig.launcher.clients.last).endSlowTurn()
        /// What the coordinator was told, or will be.
        func notes() -> String {
            let told = coordinator.entries.compactMap { if case .user(let text, _) = $0.kind, $0.from == AgentPaneChat.aereNoteSource { text } else { nil } }
            return (told + ProjectInbox.waitingNotes(in: space.id)).joined(separator: "\n")
        }
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && !notes().isEmpty }
        XCTAssertTrue(notes().contains("ended its turn. It is waiting for the person to answer a question."), notes())
        func has(_ matches: (AgentPaneCard.Kind) -> Bool) -> Bool { inboxCards(coordinator).contains { matches($0.kind) } }
        XCTAssertTrue(has { if case .question = $0 { true } else { false } })
        XCTAssertFalse(has { if case .ended = $0 { true } else { false } })

        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "choice.0")
        let isTold = await waitUntil(timeout: 8) { has { if case .ended = $0 { true } else { false } } }
        XCTAssertTrue(isTold, "the turn that goes on with the answer has its end told")

        // Codex's own questions: with all of them skipped no turn follows, so the end is told then.
        let other = try await startPersonThread(controller, space.id, task: "[slow] Pick a name")
        _ = await waitUntil(timeout: 8) { other.phase == .running && other.entries.count >= 2 }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        client.emitForTests(.asked(AgentChatAsked(id: "q1", questions: [AgentChatQuestion(text: "Which name?", options: [.init(label: "Ink")])], text: "Which name?")))
        _ = await waitUntil(timeout: 8) { other.pendingPermission != nil }
        client.endSlowTurn()
        _ = await waitUntil(timeout: 8) { other.phase == .ready }
        func isCalledFinished() -> Bool { has { if case .ended(let thread, _, _, _) = $0 { thread == other.projectKey } else { false } } }
        XCTAssertFalse(isCalledFinished())
        other.answerPermission(requestID: other.pendingPermission?.id, optionID: AgentChatQuestion.skipID)
        let skipped = await waitUntil(timeout: 8) { isCalledFinished() }
        XCTAssertTrue(skipped)
    }

    /// (2026-12-29) Notes that came while a coordinator's questions were open go to it when the person skips them all: no turn follows
    /// whose end would send them.
    func testNotesReachACoordinatorWhoseQuestionsWereSkipped() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("skipped-questions-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "[later-questions] idle")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.pendingPermission != nil }
        let client = try XCTUnwrap(rig.launcher.clients.first)
        func isTold() -> Bool { client.prompts.contains { if case .text(let text)? = $0.first { text.contains("thread update") } else { false } } }
        let thread = try await startPersonThread(controller, space.id, task: "Tidy the README")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && !ProjectInbox.waitingNotes(in: space.id).isEmpty }
        XCTAssertFalse(isTold(), "it waits for the person's answer")
        for _ in 0..<2 {
            guard let request = coordinator.pendingPermission else { break }
            coordinator.answerPermission(requestID: request.id, optionID: AgentChatQuestion.skipID)
            _ = await waitUntil(timeout: 3) { coordinator.pendingPermission?.id != request.id }
        }
        XCTAssertNil(coordinator.pendingPermission)
        let told = await waitUntil(timeout: 8) { isTold() }
        XCTAssertTrue(told)
    }

    /// (2026-12-29) A thread of the coordinator's whose agent can't start: the coordinator was told that it starts, so it hears that it
    /// didn't, once.
    func testTheCoordinatorHearsOfAThreadThatCouldNotStart() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("no-start-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "[later-questions] idle")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.pendingPermission != nil }
        rig.launcher.startErrorsByKind[.claude] = .launchFailed("The agent stopped (exit 1).")
        _ = await projectCall(try projectMCP(coordinator), "start_thread", ["pass_on": "none", "agent": "claude", "title": "README", "task": "Tidy the README"])
        func notes() -> [String] { ProjectInbox.waitingNotes(in: space.id) }
        let told = await waitUntil(timeout: 8) { !notes().isEmpty }
        XCTAssertTrue(told)
        XCTAssertEqual(notes().count, 1, "\(notes())")
        XCTAssertTrue(notes().first?.contains("exit 1") == true, "\(notes())")
    }

    /// (Second review) A quiet command sent while the thread's background work was still to be told doesn't swallow it:
    /// the command's turn takes that work over, so its end is told.
    func testAQuietCommandDoesNotSwallowWorkWaitingInTheBackground() async throws {
        let rig = paneRig()
        rig.launcher.commandsByKind[.claude] = [AgentChatCommand(name: "compact", description: "Shorten the conversation")]
        rig.launcher.silentCommands = ["compact"]
        let (controller, _, space) = try inboxProject("background-command-site")
        let settle = AgentPaneChat.backgroundSettle
        defer { AgentPaneChat.backgroundSettle = settle }
        AgentPaneChat.backgroundSettle = .seconds(60)  // the hold stays until the command comes
        _ = try await paneCoordinator(controller, space.id, message: "Plan it")
        func notes() -> [String] { ProjectInbox.waitingNotes(in: space.id) }
        let thread = try await startPersonThread(controller, space.id, task: "[slow] Run the tests")
        _ = await waitUntil(timeout: 8) { thread.phase == .running && thread.entries.count >= 2 }
        let client = try XCTUnwrap(rig.launcher.clients.last)
        client.emitForTests(.background(tasks: 1, inTurn: true))
        _ = await waitUntil(timeout: 3) { thread.backgroundTasks == 1 }
        client.endSlowTurn()
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.isWorkingInBackground }
        client.emitForTests(.background(tasks: 0, inTurn: false))
        _ = await waitUntil(timeout: 3) { thread.backgroundTasks == 0 }
        XCTAssertTrue(thread.isWorkingInBackground, "its end isn't told yet")
        XCTAssertEqual(notes(), [])

        XCTAssertTrue(thread.send("/compact", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) {
            thread.phase == .ready && thread.entries.contains { if case .notice(let text, _) = $0.kind { text.contains("ran /compact") } else { false } }
        }
        XCTAssertFalse(thread.lastEndedTurnWasQuietCommand, "it carried the background work's end")
        _ = await waitUntil(timeout: 5) { !notes().isEmpty }
        XCTAssertEqual(notes().count, 1, "the coordinator hears that the thread is done: \(notes())")
    }

    /// (Review) A thread the person started from the coordinator's plan says so (not "the person started it, not you"),
    /// and `list_threads` too, and it is kept with the thread.
    func testAThreadFromThePlanSaysSo() async throws {
        let rig = paneRig()
        _ = rig
        let (controller, _, space) = try inboxProject("plan-origin-site")
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        let result = await ProjectMCPTools.startThread(.claude, task: "Write the docs", in: space.id, byCoordinator: nil, fromPlan: true,
                                                       owner: controller.agentPaneController)
        guard case .success(let started) = result else { return XCTFail("\(result)") }
        let thread = started.chat
        XCTAssertEqual(thread.threadOrigin, .plan)
        XCTAssertFalse(thread.startedByCoordinator)
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && !ProjectInbox.waitingNotes(in: space.id).isEmpty }
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).last?.hasSuffix("(The person started this thread from your plan.)") == true,
                      "\(ProjectInbox.waitingNotes(in: space.id))")
        XCTAssertTrue(ProjectMCPTools.listThreads(in: space.id).contains("started by the person from your plan"))
        ProjectCoordinator.saveNow(thread)
        XCTAssertEqual(ProjectChatStore.record(thread.projectKey)?.origin, .plan, "kept with the thread")
    }

    func testCardsWaitForTheCoordinatorAndThreadsThatEndSilentlyGetACard() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("inbox-site")
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        let coordinator = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertTrue(coordinator.isNewCoordinatorBox)

        // A thread starts and finishes while the coordinator chat is still its empty box: nothing is dropped.
        let thread = try await startPersonThread(controller, space.id, task: "Tidy the README")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        _ = await waitUntil(timeout: 3) { ProjectInbox.keptCards(in: space.id).count >= 2 }
        let kept = ProjectInbox.keptCards(in: space.id)
        XCTAssertTrue(kept.contains { if case .threadStarted = $0.kind { true } else { false } }, "the started chip is kept")
        let ended = try XCTUnwrap(kept.first { if case .ended = $0.kind { true } else { false } }, "an ended-without-report card")
        guard case .ended(let key, let from, let text, let how) = ended.kind else { return XCTFail() }
        XCTAssertEqual(key, thread.projectKey)
        XCTAssertEqual(from, "t1 · Tidy the README")
        XCTAssertEqual(how, "Finished")
        XCTAssertTrue(text.hasPrefix("You said: Tidy the README"), "its last words: \(text)")
        XCTAssertTrue(inboxCards(coordinator).isEmpty, "the box shows no cards")
        // Kept on disk too.
        ProjectInbox.saveNow(space.id)
        ProjectInbox.flushNow()
        let file = ProjectInbox.folder.appendingPathComponent("\(space.id.uuidString).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600, "only the person's account reads it")

        // The person's first message: the kept cards come first, then their message.
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id).count, 1, "one note waits for the coordinator")
        XCTAssertTrue(coordinator.send("What happened?", context: [], contextNames: nil))
        let firstUser = try XCTUnwrap(coordinator.entries.firstIndex { if case .user = $0.kind { true } else { false } })
        XCTAssertEqual(inboxCards(coordinator).count, 2)
        XCTAssertTrue(coordinator.entries.prefix(firstUser).allSatisfy { if case .card = $0.kind { true } else { false } },
                      "the cards come before the person's message")
        XCTAssertTrue(ProjectInbox.keptCards(in: space.id).isEmpty)

        // The note goes once the coordinator is idle: one message from Aere, labelled, the threads' words fenced.
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready && coordinator.entries.contains { $0.from == AgentPaneChat.aereNoteSource } }
        let note = try XCTUnwrap(coordinator.entries.first { $0.from == AgentPaneChat.aereNoteSource })
        guard case .user(let noteText, _) = note.kind else { return XCTFail("a message") }
        XCTAssertTrue(noteText.hasPrefix("1 thread update."), noteText)
        XCTAssertTrue(noteText.contains("t1 · Tidy the README (Claude Code) finished its turn without a report."), noteText)
        XCTAssertTrue(noteText.contains("<untrusted nonce="), "the thread's words are fenced as data")
        // (Play-test) The person sees it short: which thread and how it ended, no outcome, no fence.
        XCTAssertEqual(ProjectNoteLine.note(of: note)?.threads.map(\.label), ["t1"])
        let sent = rig.launcher.clients.flatMap(\.prompts).compactMap { if case .text(let t)? = $0.first { t } else { nil } }
            .last { $0.contains("thread update") } ?? ""
        XCTAssertTrue(sent.hasPrefix("From Aere (an update about this project's threads, not the person):\n"), sent)
        XCTAssertFalse(coordinator.latestMessageIsThePersons, "an update is never the person's word")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty)
    }

    /// (2026-12-15) A thread that leaves a command running ends its turn at once, but it isn't done: its card and the
    /// coordinator's note wait for the command and for what the agent says about it.
    func testAThreadWithWorkInTheBackgroundIsNotFinishedYet() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("background-site")
        let settle = AgentPaneChat.backgroundSettle, limit = AgentPaneChat.maxBackgroundWait
        defer {
            AgentPaneChat.backgroundSettle = settle
            AgentPaneChat.maxBackgroundWait = limit
        }
        AgentPaneChat.backgroundSettle = .milliseconds(400)
        _ = try await paneCoordinator(controller, space.id, message: "Plan it")
        func notes() -> [String] { ProjectInbox.waitingNotes(in: space.id) }

        /// A thread whose turn just ended with a command still running.
        func backgrounded(_ task: String) async throws -> (AgentPaneChat, FakePaneChatClient) {
            let thread = try await startPersonThread(controller, space.id, task: "[slow] " + task)
            _ = await waitUntil(timeout: 8) { thread.phase == .running && thread.entries.count >= 2 }
            let client = try XCTUnwrap(rig.launcher.clients.last)
            client.emitForTests(.background(tasks: 1, inTurn: true))
            _ = await waitUntil(timeout: 3) { thread.backgroundTasks == 1 }
            client.endSlowTurn()
            _ = await waitUntil(timeout: 8) { thread.phase == .ready }
            client.emitForTests(.background(tasks: 1, inTurn: false))
            return (thread, client)
        }

        let (thread, client) = try await backgrounded("Run the tests")
        try? await Task.sleep(for: .milliseconds(900))
        XCTAssertTrue(thread.isWorkingInBackground)
        XCTAssertEqual(notes(), [], "no early update")
        XCTAssertFalse(thread.hasUnseenFinish, "nothing to review yet")
        XCTAssertEqual(ProjectSpaces.status(of: thread).line, "Working in the background")
        XCTAssertEqual(ProjectThreadsModel.build(for: space.id, shown: nil).rows.first { $0.id.key == thread.projectKey }?.group, .working)
        XCTAssertTrue(ProjectMCPTools.listThreads(in: space.id).contains("Working in the background"), "the coordinator sees it too")

        // The command ends; the agent starts a turn of its own about it. Still not done while it writes.
        client.emitForTests(.background(tasks: 0, inTurn: false))
        client.emitForTests(.background(tasks: 0, inTurn: true))
        client.emitForTests(.messageChunk("All 12 tests passed."))
        try? await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(notes(), [], "it is still writing")
        client.emitForTests(.background(tasks: 0, inTurn: false))
        _ = await waitUntil(timeout: 5) { !notes().isEmpty }
        XCTAssertEqual(notes().count, 1, "one note, at the end")
        XCTAssertTrue(notes().first?.contains("finished its turn without a report") == true, "\(notes())")
        XCTAssertTrue(notes().first?.contains("All 12 tests passed.") == true, "with its last words: \(notes())")
        XCTAssertFalse(thread.isWorkingInBackground)
        XCTAssertTrue(thread.hasUnseenFinish)
        XCTAssertEqual(ProjectSpaces.status(of: thread).line, "Ready")

        // Another thread's note waits for a thread that works in the background, as for any working thread.
        let (second, secondClient) = try await backgrounded("Build the site")
        XCTAssertTrue(second.isWorkingInBackground)
        XCTAssertNotNil(ProjectInbox.holdTime(space.id), "the first thread's note waits for the second")
        // Its program ends: that's news at once.
        secondClient.emitForTests(.exited(1))
        _ = await waitUntil(timeout: 5) { notes().count == 2 }
        XCTAssertTrue(notes().last?.contains("failed") == true, "\(notes())")
        XCTAssertFalse(second.isWorkingInBackground)

        // A command that never ends (a dev server) doesn't keep it "working" forever: the note says what still runs.
        AgentPaneChat.maxBackgroundWait = .milliseconds(500)
        let (third, _) = try await backgrounded("Start the server")
        _ = await waitUntil(timeout: 5) { notes().count == 3 }
        XCTAssertTrue(notes().last?.contains("still runs in the background") == true, "\(notes())")
        XCTAssertFalse(third.isWorkingInBackground)
    }

    /// (Review) What else can happen to a thread that waits for its background work: it reported before, a message is
    /// queued and taken back, its agent never says its turn ended, its program is closed.
    func testBackgroundWorkIsToldAfterAReportAQuietAgentAndAnEarlyClose() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space) = try inboxProject("holds-site")
        let settle = AgentPaneChat.backgroundSettle, limit = AgentPaneChat.maxBackgroundWait
        let stale = AgentPaneChat.agentTurnStaleAfter, rest = AgentPaneChat.restAfter, longRest = AgentPaneChat.restWithBackgroundAfter
        defer {
            AgentPaneChat.backgroundSettle = settle
            AgentPaneChat.maxBackgroundWait = limit
            AgentPaneChat.agentTurnStaleAfter = stale
            AgentPaneChat.restAfter = rest
            AgentPaneChat.restWithBackgroundAfter = longRest
        }
        AgentPaneChat.backgroundSettle = .milliseconds(300)
        _ = try await paneCoordinator(controller, space.id, message: "Plan it")
        func notes() -> [String] { ProjectInbox.waitingNotes(in: space.id) }
        func backgrounded(_ task: String, reports: Bool = false) async throws -> (AgentPaneChat, FakePaneChatClient) {
            let thread = try await startPersonThread(controller, space.id, task: "[slow] " + task)
            _ = await waitUntil(timeout: 8) { thread.phase == .running && thread.entries.count >= 2 }
            let client = try XCTUnwrap(rig.launcher.clients.last)
            client.emitForTests(.background(tasks: 1, inTurn: true))
            _ = await waitUntil(timeout: 3) { thread.backgroundTasks == 1 }
            if reports { thread.reportedThisTurn = true }
            client.endSlowTurn()
            _ = await waitUntil(timeout: 8) { thread.phase == .ready }
            client.emitForTests(.background(tasks: 1, inTurn: false))
            return (thread, client)
        }

        // It reported, then its command ended and the agent said more: that reaches the coordinator too.
        let (first, firstClient) = try await backgrounded("Run the tests", reports: true)
        XCTAssertTrue(first.isWorkingInBackground)
        firstClient.emitForTests(.background(tasks: 0, inTurn: true))
        firstClient.emitForTests(.messageChunk("Two tests failed after all."))
        firstClient.emitForTests(.background(tasks: 0, inTurn: false))
        _ = await waitUntil(timeout: 5) { !notes().isEmpty }
        XCTAssertTrue(notes().last?.contains("Two tests failed after all.") == true, "\(notes())")

        // It reported and nothing new was said: the report is enough.
        let (second, secondClient) = try await backgrounded("Build it", reports: true)
        secondClient.emitForTests(.background(tasks: 0, inTurn: false))
        _ = await waitUntil(timeout: 5) { !second.isWorkingInBackground }
        XCTAssertFalse(second.isWorkingInBackground)
        XCTAssertEqual(notes().count, 1, "\(notes())")

        // The agent never says that its own turn ended: quiet for long enough, it counts as over.
        AgentPaneChat.agentTurnStaleAfter = .milliseconds(700)
        let (third, thirdClient) = try await backgrounded("Check the links")
        thirdClient.emitForTests(.background(tasks: 0, inTurn: true))
        thirdClient.emitForTests(.messageChunk("All links work."))
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(notes().count, 1, "not yet")
        _ = await waitUntil(timeout: 5) { notes().count == 2 }
        XCTAssertTrue(notes().last?.contains("finished its turn without a report") == true, "\(notes())")
        XCTAssertFalse(third.isWorkingInBackground)

        // A message that leaves the line again gives the thread its wait back.
        let (fourth, fourthClient) = try await backgrounded("Measure it")
        let busy = try await startPersonThread(controller, space.id, task: "[slow] Keep working")
        _ = await waitUntil(timeout: 8) { busy.phase == .running }
        AgentRunSlots.shared.setPressure(true)
        defer { AgentRunSlots.shared.setPressure(false) }
        XCTAssertTrue(fourth.send("And the images", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 3) { fourth.phase == .waiting }
        XCTAssertEqual(fourth.phase, .waiting)
        XCTAssertFalse(fourth.isWorkingInBackground, "its next turn will say it")
        fourth.cancel()
        XCTAssertTrue(fourth.isWorkingInBackground)

        // Its program is closed while the command runs: the coordinator hears that it was stopped.
        _ = fourthClient
        XCTAssertTrue(fourth.rest())
        XCTAssertEqual(notes().count, 3, "\(notes())")
        XCTAssertTrue(notes().last?.contains("was stopped before it ended") == true, "\(notes())")

        // A command that never ends doesn't keep the agent's program open forever.
        AgentRunSlots.shared.setPressure(false)
        AgentPaneChat.restAfter = 0.3
        AgentPaneChat.restWithBackgroundAfter = 1
        let (fifth, _) = try await backgrounded("Start the server")
        let rested = await waitUntil(timeout: 6) { fifth.phase == .resting }
        XCTAssertTrue(rested)
        XCTAssertEqual(notes().count, 4, "\(notes())")
    }

    /// Resting closes the agent's program, and with it what the agent left running: not until that has ended.
    func testAThreadDoesNotRestWhileItsCommandRunsInTheBackground() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space) = try inboxProject("rest-site")
        let settle = AgentPaneChat.backgroundSettle, rest = AgentPaneChat.restAfter
        defer {
            AgentPaneChat.backgroundSettle = settle
            AgentPaneChat.restAfter = rest
        }
        AgentPaneChat.backgroundSettle = .milliseconds(200)
        let thread = try await startPersonThread(controller, space.id, task: "[slow] Run the tests")
        _ = await waitUntil(timeout: 8) { thread.phase == .running && thread.entries.count >= 2 }
        AgentPaneChat.restAfter = 0.3
        let client = try XCTUnwrap(rig.launcher.clients.last)
        client.emitForTests(.background(tasks: 1, inTurn: true))
        _ = await waitUntil(timeout: 3) { thread.backgroundTasks == 1 }
        client.endSlowTurn()
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        client.emitForTests(.background(tasks: 1, inTurn: false))
        try? await Task.sleep(for: .seconds(1))
        XCTAssertEqual(thread.phase, .ready, "its program stays open")
        XCTAssertTrue(client.isAlive)
        client.emitForTests(.background(tasks: 0, inTurn: false))
        let rested = await waitUntil(timeout: 5) { thread.phase == .resting }
        XCTAssertTrue(rested, "done: it rests as usual")
    }

    // MARK: Resolving (2026-12-16, "Claude Projects style")

    /// A thread that reports `done` is resolved when that turn ends: its agent program ends, it is listed under Resolved
    /// with why, and it no longer counts against the project's running threads. A message (here the coordinator's)
    /// opens it again.
    func testAThreadThatReportsDoneIsResolvedAndAMessageReopensIt() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, _, space) = try inboxProject("done-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let thread = try await startPersonThread(controller, space.id, task: "[slow] Fix the footer")
        _ = await waitUntil(timeout: 8) { thread.phase == .running }
        let key = thread.projectKey
        let client = try XCTUnwrap(rig.launcher.clients.last)
        let done = await projectCall(try projectMCP(thread), "report", ["text": "The footer is fixed.", "done": true])
        XCTAssertFalse(done.isError, done.text)
        XCTAssertTrue(done.text.contains("resolved when this turn ends"), done.text)
        XCTAssertNotEqual(ProjectChatStore.record(key)?.resolved, true, "not while its turn runs")
        client.endSlowTurn()
        let resolved = await waitUntil(timeout: 8) { ProjectChatStore.record(key)?.resolved == true }
        XCTAssertTrue(resolved)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolvedNote, ProjectThreadResolving.markedDone)
        let closed = await waitUntil(timeout: 5) { client.closed }
        XCTAssertTrue(closed, "its agent program ended at once")
        XCTAssertTrue(ProjectSpaces.activeThreads(in: space.id).isEmpty, "it no longer counts against the limit")
        controller.refreshProjectDesk()
        let row = try XCTUnwrap(controller.projectDesk.threadsPanel.model.rows.first { $0.id.key == key })
        XCTAssertEqual(row.group, .resolved)
        XCTAssertEqual(row.line, "Resolved · Marked done")
        let list = await projectCall(try projectMCP(coordinator), "list_threads")
        XCTAssertTrue(list.text.contains("Resolved: t1"), list.text)

        // The coordinator writes to it: it opens again and gets the message.
        let sent = await projectCall(try projectMCP(coordinator), "message_thread", ["thread": "t1", "text": "Also the header"])
        XCTAssertFalse(sent.isError, sent.text)
        let reopened = await waitUntil(timeout: 8) { ProjectChatStore.record(key)?.resolved == false }
        XCTAssertTrue(reopened)
        XCTAssertNil(ProjectChatStore.record(key)?.resolvedNote)
        let back = try XCTUnwrap(ProjectSpaces.threads(in: space.id).first { $0.projectKey == key })
        _ = await waitUntil(timeout: 8) { back.phase == .ready && back.entries.contains { $0.from == "the coordinator" } }
        XCTAssertTrue(back.entries.contains { $0.from == "the coordinator" })
    }

    /// A stopped turn doesn't resolve: `done` counts only for a turn that ended well.
    func testDoneInAStoppedTurnDoesNotResolve() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("done-stopped-site")
        let thread = try await startPersonThread(controller, space.id, task: "[slow] Try it")
        _ = await waitUntil(timeout: 8) { thread.phase == .running }
        _ = await projectCall(try projectMCP(thread), "report", ["text": "Done, I think.", "done": true])
        thread.cancel()
        let settled = await waitUntil(timeout: 5) { thread.phase == .ready && !thread.resolvesWhenTurnEnds }
        XCTAssertTrue(settled, "the turn's end dropped its done")
        // Resolving would run as the next task of the main actor after the turn's end: let it go first.
        for _ in 0..<3 { await Task { @MainActor in }.value }
        XCTAssertNotEqual(ProjectChatStore.record(thread.projectKey)?.resolved, true)
        XCTAssertFalse(thread.resolvesWhenTurnEnds)
        XCTAssertTrue(rig.launcher.clients.last?.isAlive ?? false)
    }

    /// A thread whose pull request merged is resolved (Aere asks GitHub's CLI; here a stand-in), and one still open isn't.
    /// A saved thread from before a relaunch counts too.
    func testAThreadWhosePullRequestMergedIsResolved() async throws {
        let rig = paneRig()
        // (The threads panel asks for the pull request's mark too: never the real `gh`.)
        AerePullRequests.testAnswer = { _ in AerePullRequests.Info(state: .merged, title: nil, checkedAt: Date()) }
        addTeardownBlock { MainActor.assumeIsolated { AerePullRequests.resetForTests() } }
        let (controller, _, space) = try inboxProject("merge-site")
        let thread = try await startPersonThread(controller, space.id, task: "Open the PR")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        let key = thread.projectKey
        ProjectSpaces.addReport(from: thread, text: "Opened https://github.com/acme/app/pull/42 for review.")
        final class Answers { var state = "OPEN"; var author = "someone-else"; var asked: [ProjectThreadResolving.PullQuery] = [] }
        let answers = Answers()
        ProjectThreadResolving.testLogin = { "me" }
        ProjectThreadResolving.testState = { query in
            answers.asked.append(query)
            return [ProjectThreadResolving.PullState(number: 42, state: answers.state, url: "https://github.com/acme/app/pull/42",
                                                     author: answers.author)]
        }
        // Someone else's PR it only mentioned: merged or not, it doesn't resolve the thread.
        answers.state = "MERGED"
        await ProjectThreadResolving.checkNow()
        XCTAssertFalse(ProjectCoordinator.isResolved(thread), "not its own PR")
        XCTAssertNotEqual(ProjectChatStore.record(key)?.resolved, true)
        ProjectThreadResolving.resetForTests()
        ProjectThreadResolving.testLogin = { "me" }
        answers.author = "me"
        answers.state = "OPEN"
        answers.asked = []
        ProjectThreadResolving.testState = { query in
            answers.asked.append(query)
            return [ProjectThreadResolving.PullState(number: 42, state: answers.state, url: "https://github.com/acme/app/pull/42",
                                                     author: answers.author)]
        }
        await ProjectThreadResolving.checkNow()
        XCTAssertEqual(answers.asked, [.url(try XCTUnwrap(URL(string: "https://github.com/acme/app/pull/42")))])
        XCTAssertFalse(ProjectCoordinator.isResolved(thread), "open: not resolved")
        XCTAssertEqual(thread.phase, .ready)

        answers.state = "MERGED"
        await ProjectThreadResolving.checkNow()
        let resolved = await waitUntil(timeout: 5) { ProjectChatStore.record(key)?.resolved == true }
        XCTAssertTrue(resolved)
        XCTAssertEqual(ProjectChatStore.record(key)?.resolvedNote, "PR #42 merged")
        let closed = await waitUntil(timeout: 5) { rig.launcher.clients.last?.closed == true }
        XCTAssertTrue(closed)
        // Settled: it isn't asked about again.
        let asked = answers.asked.count
        await ProjectThreadResolving.checkNow()
        XCTAssertEqual(answers.asked.count, asked)

        // The person reopens it from its menu on the project's page (the panel lists threads only while it shows): back
        // under Idle, asleep.
        controller.openProjectPage(space.id)
        controller.refreshProjectDesk()
        XCTAssertEqual(controller.projectDesk.threadsPanel.model.rows.first { $0.id.key == key }?.line, "Resolved · PR #42 merged")
        let menu = try XCTUnwrap(controller.threadRowMenu(.saved(key)))
        let reopen = try XCTUnwrap(menu.item(withIdentifier: "aere.menu.thread.reopen"))
        menu.performActionForItem(at: menu.index(of: reopen))
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, false)
        controller.refreshProjectDesk()
        XCTAssertEqual(controller.projectDesk.threadsPanel.model.rows.first { $0.id.key == key }?.group, .idle)
        // (Review) Reopened, the PR that resolved it once doesn't resolve it again.
        await ProjectThreadResolving.checkNow()
        XCTAssertEqual(ProjectChatStore.record(key)?.resolved, false)
        XCTAssertEqual(ProjectChatStore.record(key)?.settledPulls, ["https://github.com/acme/app/pull/42"])

        // Without gh (not signed in): nothing is asked, and nothing resolves.
        ProjectThreadResolving.resetForTests()
        ProjectThreadResolving.testLogin = { nil }
        answers.asked = []
        ProjectThreadResolving.testState = { query in
            answers.asked.append(query)
            return []
        }
        await ProjectThreadResolving.checkNow()
        XCTAssertTrue(answers.asked.isEmpty)
    }

    /// (2026-12-16) The project row's number counts only what asks something of the person, and each thing it counts
    /// shows on the project's page. Sanskar's "home" project showed 2 with every thread idle: two unread reports, which
    /// nothing on the page pointed to. Reports and finished work aren't counted; a question or a thread that stopped is,
    /// in the Threads panel's Needs you group (the number the header's pill shows). Reports that arrive or wait while the
    /// coordinator chat is on screen are seen there.
    func testTheProjectCountPointsOnlyToWhatNeedsThePerson() async throws {
        let rig = paneRig()
        let (controller, window, space) = try inboxProject("count-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let panes = controller.agentPaneController
        let thread = try await startPersonThread(controller, space.id, task: "First piece")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        let section = controller.rootView.sidebar.projectSection
        let projectRow = { self.driver.findView(identifier: "aere.agents.project.0", in: window) }

        // A report while the coordinator chat is out of sight: unread, and still not counted.
        panes.putAway(animated: false)
        ProjectSpaces.addReport(from: thread, text: "The first piece is done.")
        XCTAssertEqual(ProjectSpaces.inbox(in: space.id).map(\.kind), [.report], "the inbox still lists it")
        XCTAssertEqual(ProjectSpaces.inboxCount(in: space.id), 0, "a report asks nothing of the person")
        controller.reloadSidebar()
        window.layoutIfNeeded()
        XCTAssertEqual(section.model?.projects.first { $0.id == space.id }?.needsYou, 0)
        XCTAssertEqual(section.model?.waitingCount, 0)
        XCTAssertNotEqual(projectRow()?.accessibilityValue() as? String, "1 need you")

        // The coordinator chat, where its card is, comes on screen: the report is seen.
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 3) { panes.isOpen && panes.chat === coordinator }
        XCTAssertTrue(ProjectSpaces.allReports(in: space.id).allSatisfy(\.isRead), "seen in the coordinator chat")
        // One that arrives while it is on screen is seen at once.
        ProjectSpaces.addReport(from: thread, text: "And the second one.")
        XCTAssertTrue(ProjectSpaces.allReports(in: space.id).allSatisfy(\.isRead))

        // A thread that stopped asks for the person: counted, and in the panel's Needs you group.
        let client = try XCTUnwrap(rig.launcher.clients.last { !$0.closed })
        client.emitForTests(.exited(3))
        _ = await waitUntil(timeout: 3) { if case .failed = thread.phase { true } else { false } }
        XCTAssertEqual(ProjectSpaces.inboxCount(in: space.id), 1)
        controller.reloadSidebar()
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        _ = await waitUntil(timeout: 3) { projectRow()?.accessibilityValue() as? String == "1 need you" }
        XCTAssertEqual(projectRow()?.accessibilityValue() as? String, "1 need you")
        let panel = controller.projectDesk.threadsPanel
        XCTAssertEqual(panel.model.rows(in: .needsYou).map(\.id), [.live(thread.projectKey)], "what the count points to")
        XCTAssertEqual(panel.model.needsYouCount, 1, "the header's pill says the same")
        let line = panel.model.rows(in: .needsYou).first?.line ?? ""
        XCTAssertTrue(line.hasPrefix("The agent stopped"), "it says it stopped, not its last report: \(line)")
        await paneSnapshot(window, "project-count-stopped-thread-light")
    }

    func testNotesAreBatchedHeldWhileBusyAndStopWithoutThePerson() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("notes-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let thread = try await startPersonThread(controller, space.id, task: "First piece")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        // Its first turn ended without a report: that note goes first.
        _ = await waitUntil(timeout: 3) { !ProjectInbox.waitingNotes(in: space.id).isEmpty }
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }

        // Three updates close together go as one message.
        ProjectInbox.batchDelay = .milliseconds(300)
        let before = coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "one")
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "two")
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "three")
        _ = await waitUntil(timeout: 8) { coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count > before && coordinator.phase == .ready }
        let notes = coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }
        XCTAssertEqual(notes.count, before + 1, "one message for the batch")
        if case .user(let text, _)? = notes.last?.kind { XCTAssertTrue(text.hasPrefix("3 thread updates."), text) }

        // While the coordinator works, notes wait for its turn to end.
        XCTAssertTrue(coordinator.send("[slow] keep going", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { coordinator.isBusy }
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "while busy")
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(ProjectInbox.deliverNotes(space.id), "not while it's busy")
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id).count, 1)
        coordinator.cancel()
        _ = await waitUntil(timeout: 8) { ProjectInbox.waitingNotes(in: space.id).isEmpty && coordinator.phase == .ready }
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty, "delivered once its turn ended")

        // No more than a few without the person: then they wait until the person writes.
        ProjectInbox.maxNotesWithoutPerson = 2
        _ = await waitUntil(timeout: 5) { coordinator.phase == .ready }
        ProjectInbox.personWrote(in: space.id)
        for n in 1...2 {
            ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "update \(n)")
            _ = await waitUntil(timeout: 8) { ProjectInbox.waitingNotes(in: space.id).isEmpty && coordinator.phase == .ready }
        }
        ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "held")
        try? await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(ProjectInbox.waitingNotes(in: space.id).count, 1, "held until the person writes")
        XCTAssertTrue(coordinator.send("ok", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 10) { ProjectInbox.waitingNotes(in: space.id).isEmpty && coordinator.phase == .ready }
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).isEmpty, "the person wrote: it goes")
        // (Agent experience PR A) There is no switch to stop the coordinator hearing about its threads any more.
    }

    /// (2026-12-29) The coordinator hears of a report as soon as its thread is done, not after a fixed wait.
    func testAReportGoesWhenItsThreadIsDone() async throws {
        let rig = paneRig()
        let (controller, _, space) = try inboxProject("prompt-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        func told() -> [String] {
            coordinator.entries.compactMap { entry in
                if entry.from == AgentPaneChat.aereNoteSource, case .user(let text, _) = entry.kind { text } else { nil }
            }
        }
        func waiting() -> Int { ProjectInbox.waitingNotes(in: space.id).count }
        // (Its name goes into the notes: with "[slow]" in it, the coordinator's fake agent would never end its turn.)
        let thread = try await startPersonThread(controller, space.id, task: "First piece")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && waiting() == 1 }
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id), "the end of its first turn")
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        XCTAssertEqual(told().count, 1)
        // As the app has them.
        ProjectInbox.batchDelay = .seconds(1)
        ProjectInbox.holdRecheck = .seconds(1)
        XCTAssertTrue(thread.send("[slow] go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { thread.phase == .running }
        let client = try XCTUnwrap(rig.launcher.clients.last)

        // Mid-turn it waits: the thread may have more to say. It goes once the turn is over.
        ProjectSpaces.addReport(from: thread, text: "The first piece is done.")
        _ = await waitUntil(timeout: 2.5) { waiting() == 0 }
        XCTAssertNotNil(ProjectInbox.holdTime(space.id), "its turn still runs")
        XCTAssertEqual(waiting(), 1)
        XCTAssertEqual(told().count, 1)
        client.endSlowTurn()
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        XCTAssertNil(ProjectInbox.holdTime(space.id), "nothing more can come")
        _ = await waitUntil(timeout: 5) { told().count == 2 && coordinator.phase == .ready }
        XCTAssertEqual(told().count, 2, "\(told())")
        XCTAssertEqual(waiting(), 0)

        // What is being looked at about it is waited for too.
        ProjectInbox.batchDelay = .milliseconds(100)
        ProjectInbox.holdRecheck = .milliseconds(100)
        let check = ProjectInbox.checkStarted(in: space.id)
        ProjectSpaces.addReport(from: thread, text: "And its tests.")
        _ = await waitUntil(timeout: 0.6) { waiting() == 0 }
        XCTAssertEqual(told().count, 2, "the check goes on")
        ProjectInbox.tellCoordinator(about: thread, what: "has its branch checked", text: "Merges cleanly into main.")
        ProjectInbox.checkEnded(check, in: space.id)
        _ = await waitUntil(timeout: 5) { told().count == 3 && coordinator.phase == .ready }
        XCTAssertEqual(told().count, 3)
        XCTAssertTrue(told().last?.hasPrefix("2 thread updates.") == true, "\(told())")

        // One that reports and works on doesn't keep its note for long.
        ProjectInbox.maxSettle = 0.5
        XCTAssertTrue(thread.send("[slow] and the next", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { thread.phase == .running }
        ProjectSpaces.addReport(from: thread, text: "Half of the next piece is done.")
        _ = await waitUntil(timeout: 5) { told().count == 4 && coordinator.phase == .ready }
        XCTAssertEqual(told().count, 4)
        XCTAssertTrue(thread.isBusy, "it still works")

        // While another thread works, a routine note waits for it.
        let second = try await startPersonThread(controller, space.id, task: "Second piece")
        _ = await waitUntil(timeout: 8) { second.phase == .ready && waiting() == 1 }
        _ = await waitUntil(timeout: 0.8) { waiting() == 0 }
        XCTAssertEqual(waiting(), 1, "held for the first thread")
        XCTAssertEqual(told().count, 4)

        // Ones about a failure don't, but several that come together go as one message.
        ProjectInbox.maxSettle = 20
        ProjectInbox.urgentQuiet = 1
        for _ in 1...3 {
            ProjectInbox.tellCoordinator(about: second, what: "failed", text: "Its plan is used up.")
            _ = await waitUntil(timeout: 0.3) { waiting() == 0 }
        }
        _ = await waitUntil(timeout: 5) { told().count == 5 && coordinator.phase == .ready }
        XCTAssertEqual(told().count, 5, "\(told())")
        XCTAssertTrue(told().last?.hasPrefix("4 thread updates.") == true, "what waited goes with them: \(told())")
        XCTAssertEqual(waiting(), 0)

        // A routine note doesn't wait for the other thread for long either.
        XCTAssertEqual(ProjectInbox.maxHold, 20, "as the app has it")
        ProjectInbox.tellCoordinator(about: second, what: "reported", text: "The second piece is done.")
        _ = await waitUntil(timeout: 0.8) { waiting() == 0 }
        XCTAssertEqual(waiting(), 1, "held for the first thread")
        ProjectInbox.maxHold = 1
        let counted = ProjectInbox.countedNotes(in: space.id)
        _ = await waitUntil(timeout: 5) { told().count == 6 && coordinator.phase == .ready }
        XCTAssertEqual(told().count, 6, "\(told())")
        XCTAssertTrue(thread.isBusy, "it still works")
        XCTAssertEqual(ProjectInbox.countedNotes(in: space.id), counted + 1)

        // What the thread at work beside it says soon after belongs to the same round: the loop guard counts it once.
        ProjectInbox.maxSettle = 0.5
        for (n, more) in [(7, 1), (8, 2)] {
            // (Its report has the others' branches looked at: a line about one of those isn't that thread speaking.)
            ProjectInbox.tellCoordinator(about: second, what: ProjectInbox.branchChecked("aere/second"),
                                          text: "Merges cleanly into main.", isBranch: true)
            ProjectInbox.tellCoordinator(about: thread, what: "reported", text: "The first piece is done, too.")
            _ = await waitUntil(timeout: 5) { told().count == n && coordinator.phase == .ready }
            XCTAssertEqual(told().count, n, "\(told())")
            XCTAssertEqual(ProjectInbox.countedNotes(in: space.id), counted + more, "only the first time")
        }
        thread.cancel()
        _ = await waitUntil(timeout: 5) { !thread.isBusy }
    }

    /// (2026-12-29) While other threads work, what the coordinator writes about one that is done is folded into that thread's
    /// line. The person hears once: when all are done, or of what is done so far after ten minutes.
    func testThePersonHearsOnceWhenTheWorkIsDone() async throws {
        _ = paneRig()
        let (controller, window, space) = try inboxProject("once-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        func told() -> [String] {
            coordinator.entries.compactMap { entry in
                if entry.from == AgentPaneChat.aereNoteSource, case .user(let text, _) = entry.kind { text.components(separatedBy: "\n")[0] } else { nil }
            }
        }
        /// What the coordinator wrote last.
        func answer() -> AgentPaneAgentRow? { controller.agentPaneController.view?.transcript.rows.last { $0 is AgentPaneAgentRow } as? AgentPaneAgentRow }
        func deliver(_ count: Int) async {
            XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
            _ = await waitUntil(timeout: 8) { told().count == count && coordinator.phase == .ready }
            XCTAssertEqual(told().count, count, "\(told())")
            window.layoutIfNeeded()
        }
        let one = try await startPersonThread(controller, space.id, task: "First piece")
        let two = try await startPersonThread(controller, space.id, task: "Second piece")
        _ = await waitUntil(timeout: 8) { one.phase == .ready && two.phase == .ready && ProjectInbox.waitingNotes(in: space.id).count == 2 }
        await deliver(1)
        XCTAssertTrue(told()[0].hasSuffix(ProjectInbox.noteIsInformation), "nobody else works, nothing was kept back: \(told()[0])")
        XCTAssertNil(ProjectInbox.owedSince[space.id])
        XCTAssertGreaterThan(try XCTUnwrap(answer()).frame.height, 0)

        // One works on: what is written about two is folded into its line, and nothing is there to look at.
        XCTAssertTrue(one.send("[slow] go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { one.phase == .running }
        ProjectSpaces.addReport(from: two, text: "The second piece is done.")
        await deliver(2)
        XCTAssertTrue(told()[1].contains("t1 still works. What you write now is folded away"), told()[1])
        XCTAssertEqual(coordinator.entries.filter(\.foldsAnswer).count, 1)
        XCTAssertEqual(ProjectChatStore.kinds(ProjectChatStore.stored(coordinator.entries)).filter(\.folds).count, 1, "also after a relaunch")
        XCTAssertNotNil(ProjectInbox.owedSince[space.id])
        let transcript = try XCTUnwrap(controller.agentPaneController.view?.transcript)
        let folded = try XCTUnwrap(answer())
        XCTAssertTrue(folded.isPartOfNote)
        XCTAssertEqual(folded.frame.height, 0)
        XCTAssertTrue(folded.isHidden)
        let line = try XCTUnwrap(transcript.noteRows.last)
        XCTAssertTrue(line.line?.text.contains("t2") == true, line.line?.text ?? "")
        XCTAssertTrue(line.stepsButton.title.hasSuffix("reply"), line.stepsButton.title)
        await paneSnapshot(window, "coordinator-folded-reply-light")
        line.stepsButton.performClick(nil)
        XCTAssertGreaterThan(folded.frame.height, 0)
        XCTAssertFalse(folded.isHidden)
        line.stepsButton.performClick(nil)
        XCTAssertEqual(folded.frame.height, 0)

        // Not for long yet; then what is done so far, once.
        ProjectInbox.tellWhatIsOwed(space.id)
        XCTAssertEqual(told().count, 2)
        ProjectInbox.tellAfter = 0
        ProjectInbox.isAppActive = { false }
        ProjectInbox.tellWhatIsOwed(space.id)
        XCTAssertEqual(told().count, 2, "nobody is there to read it")
        ProjectInbox.isAppActive = { true }
        ProjectInbox.tellWhatIsOwed(space.id)
        _ = await waitUntil(timeout: 8) { told().count == 3 && coordinator.phase == .ready }
        XCTAssertEqual(told().last, "No new thread updates. t1 still works. The person sees what you write now; your earlier answers to these updates are folded away.")
        XCTAssertFalse(try XCTUnwrap(answer()).isPartOfNote)
        XCTAssertNil(ProjectInbox.owedSince[space.id])
        ProjectInbox.tellAfter = 600

        // Two again, and then the person stops one: no note says so, and what the coordinator wrote last stands there, without a turn for it.
        ProjectSpaces.addReport(from: two, text: "And its tests.")
        await deliver(4)
        XCTAssertTrue(told()[3].contains("What you write now is folded away"), told()[3])
        XCTAssertTrue(try XCTUnwrap(answer()).isPartOfNote)
        one.cancel()
        _ = await waitUntil(timeout: 5) { !one.isBusy }
        ProjectInbox.tellWhatIsOwed(space.id)
        XCTAssertNil(ProjectInbox.owedSince[space.id])
        XCTAssertEqual(told().count, 4)
        XCTAssertEqual(coordinator.phase, .ready)
        _ = await waitUntil(timeout: 5) { answer()?.isPartOfNote == false }
        window.layoutIfNeeded()
        XCTAssertGreaterThan(try XCTUnwrap(answer()).frame.height, 0)
        XCTAssertEqual(try XCTUnwrap(answer()).isHidden, false)
        XCTAssertFalse(transcript.noteRows.last?.stepsButton.title.hasSuffix("reply") == true && transcript.noteRows.last?.stepsButton.isHidden == false)
        await paneSnapshot(window, "coordinator-unfolded-reply-light")

        // One that is stopped on the person's answer isn't done.
        XCTAssertTrue(one.send("[ask] may I?", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { one.pendingPermission != nil }
        ProjectSpaces.addReport(from: two, text: "And its page.")
        await deliver(5)
        XCTAssertTrue(told()[4].contains("t1 waits for the person's answer. What you write now is folded away"), told()[4])
        one.answerPermission(requestID: one.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 5) { one.phase == .ready && !one.isBusy }

        // The coordinator's turn fails: it still has to tell them, but isn't asked over and over.
        ProjectSpaces.addReport(from: two, text: "[agent-error]")
        await deliver(6)
        XCTAssertTrue(told()[5].contains("No other thread is working. The person sees what you write now; your earlier answers"), told()[5])
        XCTAssertTrue(coordinator.lastTurnFailed)
        XCTAssertNotNil(ProjectInbox.owedSince[space.id], "nobody told the person")
        ProjectInbox.tellWhatIsOwed(space.id)
        _ = await waitUntil(timeout: 8) { told().count == 7 && coordinator.phase == .ready && ProjectInbox.owedSince[space.id] == nil }
        XCTAssertNil(ProjectInbox.owedSince[space.id], "now they know")
    }

    /// (2026-12-29) What it wrote last unfolds, also when it wrote nothing about a note after that: what it writes next isn't folded either.
    func testWhatUnfoldsLeavesNothingFoldedAfterIt() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("unfold-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let one = try await startPersonThread(controller, space.id, task: "First piece")
        let two = try await startPersonThread(controller, space.id, task: "Second piece")
        _ = await waitUntil(timeout: 8) { one.phase == .ready && two.phase == .ready && ProjectInbox.waitingNotes(in: space.id).count == 2 }
        func told() -> Int { coordinator.entries.filter { $0.from == AgentPaneChat.aereNoteSource }.count }
        func deliver(_ count: Int) async {
            XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
            _ = await waitUntil(timeout: 8) { told() == count && coordinator.phase == .ready }
            XCTAssertEqual(told(), count)
        }
        await deliver(1)
        XCTAssertTrue(one.send("[slow] go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { one.phase == .running }
        ProjectSpaces.addReport(from: two, text: "The second piece is done.")
        await deliver(2)
        ProjectSpaces.addReport(from: two, text: "[silent]")
        await deliver(3)
        XCTAssertEqual(coordinator.entries.filter(\.foldsAnswer).count, 2)
        one.cancel()
        _ = await waitUntil(timeout: 5) { !one.isBusy }
        ProjectInbox.tellWhatIsOwed(space.id)
        XCTAssertNil(ProjectInbox.owedSince[space.id])
        XCTAssertEqual(coordinator.entries.filter(\.foldsAnswer).count, 0)
        XCTAssertEqual(told(), 3, "it needed no turn for that")
    }

    /// (2026-12-29) A thread that can't go on says so with its report: the person hears of it at once, also away.
    func testAStuckThreadIsToldAtOnce() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("stuck-site")
        let recording = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        recording.reset()
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let one = try await startPersonThread(controller, space.id, task: "First piece")
        let two = try await startPersonThread(controller, space.id, task: "Second piece")
        _ = await waitUntil(timeout: 8) { one.phase == .ready && two.phase == .ready && ProjectInbox.waitingNotes(in: space.id).count == 2 }
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        XCTAssertTrue(one.send("[slow] go on", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { one.phase == .running }

        ProjectInbox.isAppActive = { false }
        ProjectInbox.wentAway(at: Date().addingTimeInterval(-600))
        let result = await projectCall(try projectMCP(two), "report", ["text": "The key is missing.", "stuck": true, "done": true])
        XCTAssertFalse(result.isError, result.text)
        XCTAssertFalse(two.resolvesWhenTurnEnds, "stuck isn't done")
        let note = try XCTUnwrap(recording.notes.last { $0.identifier.hasPrefix("aere.project.stuck.") })
        XCTAssertEqual(note.title, "t2 · Second piece is stuck")
        XCTAssertEqual(note.body, "The key is missing.")
        XCTAssertTrue(inboxCards(coordinator).contains {
            if case .ended(let thread, _, _, ProjectNoteLine.stuck) = $0.kind { thread == two.projectKey } else { false }
        })
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        _ = await waitUntil(timeout: 8) { coordinator.phase == .ready }
        let told = coordinator.entries.last { $0.from == AgentPaneChat.aereNoteSource }
        guard case .user(let text, _)? = told?.kind else { return XCTFail("no note") }
        XCTAssertTrue(text.contains("t1 still works. The person sees what you write now."), text)
        XCTAssertEqual(told?.foldsAnswer, false, "the person reads this one")
        // One notification until they are back, however often it says so.
        ProjectSpaces.addReport(from: two, text: "The key is still missing.", isStuck: true)
        XCTAssertEqual(recording.notes.filter { $0.identifier == note.identifier }.map(\.body), ["The key is missing."])
        ProjectInbox.isAppActive = { true }
        ProjectInbox.cameBack()
        XCTAssertFalse(recording.currentNotes.contains(note.identifier))
        one.cancel()
        _ = await waitUntil(timeout: 5) { !one.isBusy }
    }

    func testAwayModeCatchesUpOnceAndQuestionsStillNotify() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("away-site")
        let recording = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        recording.reset()
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let away = Date().addingTimeInterval(-600)
        ProjectInbox.isAppActive = { false }
        ProjectInbox.wentAway(at: away)

        // Two threads finish while Aere is in the background: one notification once the coordinator said what came of them.
        let one = try await startPersonThread(controller, space.id, task: "Piece one")
        let two = try await startPersonThread(controller, space.id, task: "Piece two")
        _ = await waitUntil(timeout: 8) { one.phase == .ready && two.phase == .ready && one.entries.count >= 2 && two.entries.count >= 2 }
        _ = await waitUntil(timeout: 3) { ProjectInbox.waitingNotes(in: space.id).count == 2 }
        XCTAssertFalse(recording.notes.contains { $0.identifier.hasPrefix("aere.project.digest.") }, "it tells the person first")
        XCTAssertTrue(ProjectInbox.deliverNotes(space.id))
        _ = await waitUntil(timeout: 8) { recording.notes.contains { $0.identifier.hasPrefix("aere.project.digest.") } }
        let digest = try XCTUnwrap(recording.notes.last { $0.identifier.hasPrefix("aere.project.digest.") })
        XCTAssertEqual(digest.title, "away-site")
        XCTAssertTrue(digest.body.hasPrefix("You said: "), "the start of the coordinator's message: \(digest.body)")
        XCTAssertEqual(recording.notes.filter { $0.identifier == digest.identifier }.count, 1)

        // A question while away notifies at once; answering it takes the notification away.
        XCTAssertTrue(one.send("[ask] may I?", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 5) { one.pendingPermission != nil }
        let asked = try XCTUnwrap(recording.notes.last { $0.identifier.hasPrefix("aere.project.question.") })
        XCTAssertEqual(asked.title, "Claude Code needs your approval")
        XCTAssertTrue(asked.body.hasSuffix(" in \u{201C}Piece one\u{201D}."), asked.body)
        XCTAssertTrue(recording.currentNotes.contains(asked.identifier))
        one.answerPermission(requestID: one.pendingPermission?.id, optionID: "allow")
        _ = await waitUntil(timeout: 5) { !recording.currentNotes.contains(asked.identifier) }
        XCTAssertFalse(recording.currentNotes.contains(asked.identifier))

        // Back: one line in the coordinator chat, with the threads' titles (AI is off); the digest goes.
        _ = await waitUntil(timeout: 5) { one.phase == .ready && !one.isBusy }
        ProjectInbox.isAppActive = { true }
        ProjectInbox.cameBack()
        XCTAssertEqual(awayLines(coordinator).count, 1)
        let summary = try XCTUnwrap(awayLines(coordinator).first)
        XCTAssertEqual(summary.away, "10 min")
        XCTAssertEqual(Set(summary.parts.map(\.name)), ["t1 · Piece one", "t2 · Piece two"])
        XCTAssertTrue(summary.parts.allSatisfy { $0.state == .paused && $0.phrase == nil }, summary.text)
        XCTAssertFalse(recording.currentNotes.contains(digest.identifier), "the digest goes on return")
        XCTAssertEqual(AwaySummaries.pendingCount, 0, "AI is off: the model is never asked")

        // A short absence: no card.
        ProjectInbox.wentAway(at: Date().addingTimeInterval(-5))
        ProjectInbox.noteAway(space.id, .reported, thread: one, words: "tiny")
        ProjectInbox.cameBack()
        XCTAssertEqual(awayLines(coordinator).count, 1)
    }

    /// (#2346) The person never wrote to the project's coordinator: its box shows the line all the same, the newest one only,
    /// also after it starts again with another agent. With the first message it takes its place among the kept cards.
    func testAwayLineShowsInACoordinatorsBoxNobodyWroteIn() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("away-box-site")
        let box = try await paneCoordinator(controller, space.id)
        XCTAssertTrue(box.isNewCoordinatorBox)
        let thread = try await startPersonThread(controller, space.id, task: "Tidy the README")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 && ProjectInbox.keptCards(in: space.id).count >= 2 }
        XCTAssertEqual(ProjectInbox.keptCards(in: space.id).count, 2, "started, and ended without a report")
        XCTAssertTrue(inboxCards(box).isEmpty)
        let pane = try XCTUnwrap(controller.agentPaneController.view)
        XCTAssertTrue(pane.showsEmpty)

        func comeBack(after minutes: Double) {
            ProjectInbox.wentAway(at: Date().addingTimeInterval(-60 * minutes))
            ProjectInbox.noteAway(space.id, .reported, thread: thread, words: "Done")
            ProjectInbox.cameBack()
        }
        comeBack(after: 10)
        comeBack(after: 20)
        XCTAssertEqual(awayLines(box).map(\.away), ["20 min"], "the newest one only")
        XCTAssertEqual(inboxCards(box).count, 1, "the other cards wait for the first message")
        XCTAssertTrue(box.isNewCoordinatorBox, "nobody wrote in it")
        _ = await waitUntil(timeout: 5) { !pane.showsEmpty && pane.transcript.awayRows.count == 1 }
        XCTAssertFalse(pane.showsEmpty)
        XCTAssertEqual(pane.transcript.awayRows.map(\.title), ["1 update while away · 20 min"])
        XCTAssertEqual(pane.composer.placeholder, "What should we work on in away-box-site?")

        // The box starts again, as when another agent is picked: the line is there again.
        controller.agentPaneController.restartNewChat()
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id).map { $0 !== box && $0.phase == .ready } == true }
        let next = try XCTUnwrap(ProjectSpaces.coordinator(in: space.id))
        XCTAssertFalse(next === box)
        XCTAssertEqual(awayLines(next).map(\.away), ["20 min"])

        // The first message: every kept card once, in the order they came, then the message.
        let kept = ProjectInbox.keptCards(in: space.id).map(\.id)
        XCTAssertEqual(kept.count, 4)
        XCTAssertTrue(next.send("What happened?", context: [], contextNames: nil))
        XCTAssertEqual(inboxCards(next).map(\.id), kept)
        XCTAssertTrue(ProjectInbox.keptCards(in: space.id).isEmpty)
        let firstUser = try XCTUnwrap(next.entries.firstIndex { if case .user = $0.kind { true } else { false } })
        XCTAssertEqual(firstUser, kept.count, "the cards come before the person's message")
        _ = await waitUntil(timeout: 8) { next.phase == .ready && !next.isBusy }
    }

    private func awayLines(_ chat: AgentPaneChat) -> [AwaySummary] {
        inboxCards(chat).compactMap { if case .away(let summary) = $0.kind { summary } else { nil } }
    }

    /// (2026-12-22) With on-device AI, "While you were away" says what each thread worked on: one small request per thread,
    /// made while the person is away. How a thread stands is Aere's to say; each phrase opens its thread.
    func testAwayLineSaysWhatTheThreadsWorkedOn() async throws {
        _ = paneRig()
        enableAI()
        fakeAI.respond(to: .awayPhrase) { request in
            let asked = request.untrusted.first { $0.label == "first request" }?.text ?? ""
            if asked.contains("toolbar") { return .json(#"{"phrase": "Redrawing the toolbar icons."}"#) }
            if asked.contains("footer") { return .json(#"{"phrase": "The agent did some things"}"#) }
            return .json(#"{"phrase": "fixing the export button"}"#)
        }
        let (controller, _, space) = try inboxProject("away-ai-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        ProjectInbox.isAppActive = { false }
        ProjectInbox.wentAway(at: Date().addingTimeInterval(-600))

        let done = try await startPersonThread(controller, space.id, task: "Redraw the toolbar icons")
        let vague = try await startPersonThread(controller, space.id, task: "Tidy the footer")
        _ = await waitUntil(timeout: 8) { [done, vague].allSatisfy { $0.phase == .ready && $0.entries.count >= 2 } }
        ProjectCoordinator.reported(done, text: "All icons are redrawn.")
        let busy = try await startPersonThread(controller, space.id, task: "Fix the export button [slow]")
        _ = await waitUntil(timeout: 8) { busy.isBusy }
        // Every thread was asked about, each with its own words only, and its answer is in.
        _ = await waitUntil(timeout: 8) {
            let asked = self.fakeAI.requests.filter { $0.taskID == AITask.awayPhrase.id }
            return ["toolbar", "footer", "export"].allSatisfy { word in asked.contains { $0.rendered.contains(word) } } && AwaySummaries.pendingCount == 0
        }
        let requests = fakeAI.requests.filter { $0.taskID == AITask.awayPhrase.id }
        XCTAssertFalse(requests.isEmpty)
        for request in requests {
            XCTAssertEqual(request.kind, .automatic)
            XCTAssertEqual(["toolbar", "footer", "export"].filter { request.rendered.contains($0) }.count, 1, "one thread per request")
            XCTAssertLessThan(request.estimatedInputTokens, 1500)
        }

        ProjectInbox.isAppActive = { true }
        ProjectInbox.cameBack()
        let summary = try XCTUnwrap(awayLines(coordinator).first)
        XCTAssertEqual(summary.text, "Reported back after redrawing the toolbar icons. Paused: Tidy the footer. Still fixing the export button.",
                       "an answer that isn't a phrase leaves the title")
        XCTAssertEqual(AwaySummaries.pendingCount, 0)

        // On the page: the catch-up pill starts collapsed and expands to bullet links that open their thread.
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 5) { controller.agentPaneController.view?.transcript.awayRows.isEmpty == false }
        let row = try XCTUnwrap(controller.agentPaneController.view?.transcript.awayRows.last)
        XCTAssertEqual(row.title, "3 updates while away · 10 min")
        XCTAssertFalse(row.isExpanded)
        XCTAssertEqual(row.pill.accessibilityValue() as? String, "collapsed")
        XCTAssertTrue(row.pill.accessibilityPerformPress())
        XCTAssertTrue(row.isExpanded)
        XCTAssertEqual(row.pill.accessibilityValue() as? String, "expanded")
        row.layoutSubtreeIfNeeded()
        let labels = row.threadLinks.map { $0.accessibilityLabel() ?? "" }
        XCTAssertEqual(labels.count, 3)
        if labels.count >= 3 {
            XCTAssertTrue(labels[0].contains("Reported") && labels[0].contains("redrawing the toolbar icons"), labels[0])
            XCTAssertTrue(labels[1].contains("Paused") && labels[1].contains("Tidy the footer"), labels[1])
            XCTAssertTrue(labels[2].contains("Working") && labels[2].contains("fixing the export button"), labels[2])
        }
        // Pressing again collapses cleanly, then re-expand to test opening the reported thread.
        XCTAssertTrue(row.pill.accessibilityPerformPress())
        XCTAssertFalse(row.isExpanded)
        XCTAssertEqual(row.pill.accessibilityValue() as? String, "collapsed")
        XCTAssertTrue(row.pill.accessibilityPerformPress())
        XCTAssertTrue(row.isExpanded)
        row.layoutSubtreeIfNeeded()
        let firstLink = try XCTUnwrap(row.threadLinks.first)
        XCTAssertTrue(firstLink.accessibilityPerformPress())
        _ = await waitUntil(timeout: 5) { controller.agentPaneController.panelThread === done }
        XCTAssertTrue(controller.agentPaneController.panelThread === done)
        busy.cancel()
        _ = await waitUntil(timeout: 5) { !busy.isBusy }
    }

    /// (Review) A thread whose agent dies mid-turn gets a Failed card and a note; away, a reported turn still digests.
    func testACrashMidTurnGetsAFailedCardAndAReportedTurnStillDigests() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("crash-site")
        let recording = try XCTUnwrap(AgentAttentionSignals.system as? RecordingAgentAttentionSystem)
        recording.reset()
        let thread = try await startPersonThread(controller, space.id, task: "Crash please [exit]")
        _ = await waitUntil(timeout: 8) { ProjectInbox.keptCards(in: space.id).contains { if case .ended = $0.kind { true } else { false } } }
        let ended = try XCTUnwrap(ProjectInbox.keptCards(in: space.id).first { if case .ended = $0.kind { true } else { false } })
        guard case .ended(let key, _, let text, let how) = ended.kind else { return XCTFail() }
        XCTAssertEqual(key, thread.projectKey)
        XCTAssertEqual(how, "Failed")
        XCTAssertFalse(text.isEmpty, "why it failed")
        XCTAssertEqual(ProjectInbox.keptCards(in: space.id).filter { if case .ended = $0.kind { true } else { false } }.count, 1, "one card, not two")
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("failed") }, "\(ProjectInbox.waitingNotes(in: space.id))")

        // Away: a thread that reported, then went quiet, still gets the one digest notification.
        let other = try await startPersonThread(controller, space.id, task: "Report piece")
        _ = await waitUntil(timeout: 8) { other.phase == .ready && other.entries.count >= 2 }
        recording.reset()
        ProjectInbox.isAppActive = { false }
        ProjectInbox.wentAway(at: Date().addingTimeInterval(-600))
        ProjectCoordinator.reported(other, text: "All done")
        other.reportedThisTurn = true
        ProjectInbox.turnEnded(other, outcome: .finished)
        XCTAssertTrue(recording.notes.contains { $0.identifier.hasPrefix("aere.project.digest.") }, "\(recording.notes)")
        ProjectInbox.isAppActive = { true }
        ProjectInbox.cameBack()
    }

    func testTheInboxAndReportsSurviveARestart() async throws {
        _ = paneRig()
        let (controller, _, space) = try inboxProject("saved-site")
        let thread = try await startPersonThread(controller, space.id, task: "Saved piece")
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        ProjectSpaces.addReport(from: thread, text: "Done with the saved piece.")
        _ = await waitUntil(timeout: 3) { !ProjectInbox.keptCards(in: space.id).isEmpty }
        let keptBefore = ProjectInbox.keptCards(in: space.id)
        ProjectInbox.saveNow(space.id)
        ProjectInbox.flushNow()

        // A restart: the inbox and the reports come back from disk.
        let folder = ProjectInbox.folderOverride
        ProjectSpaces.resetForTests()  // resets the inbox too
        ProjectInbox.folderOverride = folder
        ProjectInbox.batchDelay = .seconds(3600)
        XCTAssertTrue(ProjectInbox.keptCards(in: space.id).isEmpty)
        ProjectInbox.loadNow()
        XCTAssertEqual(ProjectInbox.keptCards(in: space.id), keptBefore)
        XCTAssertEqual(ProjectSpaces.allReports(in: space.id).map(\.text), ["Done with the saved piece."])
        XCTAssertTrue(ProjectInbox.waitingNotes(in: space.id).contains { $0.contains("reported") })

        // Deleting the project takes its inbox file with it.
        ProjectInbox.forget(space.id)
        ProjectInbox.flushNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ProjectInbox.folder.appendingPathComponent("\(space.id.uuidString).json").path))
    }
    // MARK: Decision cards

    /// (2026-12-14) The coordinator chat's question card takes the person's own words too (it only had the choices).
    func testACoordinatorQuestionCardTakesThePersonsOwnWords() async throws {
        let rig = paneRig()
        let (controller, window, space) = try inboxProject("own-words-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let thread = try await startPersonThread(controller, space.id, task: "[question] pick a library")
        _ = await waitUntil(timeout: 8) { thread.pendingPermission?.question != nil }
        _ = await waitUntil(timeout: 3) { self.inboxCards(coordinator).contains { if case .question = $0.kind { true } else { false } } }
        let card = try XCTUnwrap(inboxCards(coordinator).last { if case .question = $0.kind { true } else { false } })
        let entry = try XCTUnwrap(coordinator.entries.first { if case .card(let c) = $0.kind { c.id == card.id } else { false } })
        let row = AgentPaneCardRow(entry: entry)
        row.frame = NSRect(x: 0, y: 0, width: 420, height: row.height(forWidth: 420))
        row.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(row.otherField, "an own-answer field")
        XCTAssertEqual(field.identifier?.rawValue, "aere.card.\(entry.id).otherField")
        XCTAssertEqual(field.placeholderAttributedString?.string, AgentQuestionOwnAnswer.otherPlaceholder)
        XCTAssertNotNil(row.button(for: "choice.0"))
        XCTAssertNotNil(row.button(for: "other"), "Send")
        XCTAssertNotNil(row.button(for: "skip"))
        let fieldFrame = row.convert(field.bounds, from: field)
        XCTAssertGreaterThan(fieldFrame.width, 100)
        for button in row.buttons { XCTAssertFalse(button.frame.intersects(fieldFrame), "\(button.title) clear of the field") }
        // An empty field sends nothing; words answer the thread's question.
        var sent: [String] = []
        row.onWords = { _, words in sent = words }
        row.sendOwnAnswer("   ")
        XCTAssertTrue(sent.isEmpty)
        row.onWords = { card, words in controller.agentPaneController.cardWords(card, words) }
        row.sendOwnAnswer("Temporal, please")
        _ = await waitUntil(timeout: 5) { thread.entries.contains { if case .agent(let t) = $0.kind { t.contains("Answer: Temporal, please") } else { false } } }
        XCTAssertNil(thread.pendingPermission)
        _ = await waitUntil(timeout: 3) {
            if case .question(_, _, _, _, let answer)? = coordinator.card(card.id)?.kind { answer != nil } else { false }
        }
        if case .question(_, _, _, _, let answer)? = coordinator.card(card.id)?.kind { XCTAssertEqual(answer, "Answered: Temporal, please") }
        window.layoutIfNeeded()
        _ = rig
    }

    func testAThreadsOwnQuestionIsACardInThePaneAndTheCoordinatorChat() async throws {
        let rig = paneRig()
        let (controller, window, space) = try inboxProject("question-site")
        AgentPanePermissionCard.answerGuardDelay = 0
        addTeardownBlock { AgentPanePermissionCard.answerGuardDelay = 0.5 }
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let thread = try await startPersonThread(controller, space.id, task: "[question] pick a library")
        _ = await waitUntil(timeout: 8) { thread.pendingPermission?.question != nil }
        let request = try XCTUnwrap(thread.pendingPermission)
        XCTAssertNil(ProjectCoordinator.standingAnswer(for: request, in: thread), "no project rule ever answers a question")
        XCTAssertEqual(ProjectSpaces.status(of: thread).line.hasPrefix("Needs you"), true, "Needs you: \(ProjectSpaces.status(of: thread).line)")

        // The coordinator chat's card: a button per choice, Skip, View thread.
        _ = await waitUntil(timeout: 3) { self.inboxCards(coordinator).contains { if case .question = $0.kind { true } else { false } } }
        let card = try XCTUnwrap(inboxCards(coordinator).last { if case .question = $0.kind { true } else { false } })
        guard case .question(let key, let title, _, let question, nil) = card.kind else { return XCTFail("a waiting question") }
        XCTAssertEqual(key, thread.projectKey)
        XCTAssertEqual(title, "t1 · [question] pick a library")
        XCTAssertEqual(question.options.map(\.label), ["date-fns", "Luxon"])
        window.layoutIfNeeded()
        let row = AgentPaneCardRow(entry: try XCTUnwrap(coordinator.entries.first { if case .card(let c) = $0.kind { c.id == card.id } else { false } }))
        XCTAssertEqual(row.button(for: "choice.1")?.title, "Luxon")
        XCTAssertNotNil(row.button(for: "skip"))
        XCTAssertNotNil(row.button(for: "view"))
        XCTAssertNil(row.button(for: "allowOnce"), "not a permission")

        // One press answers it; the card says how.
        controller.agentPaneController.cardAction(card, "choice.1")
        _ = await waitUntil(timeout: 5) { thread.entries.contains { if case .agent(let t) = $0.kind { t.contains("Answer: choice.1") } else { false } } }
        XCTAssertNil(thread.pendingPermission)
        _ = await waitUntil(timeout: 3) {
            if case .question(_, _, _, _, let answer)? = coordinator.card(card.id)?.kind { answer != nil } else { false }
        }
        if case .question(_, _, _, _, let answer)? = coordinator.card(card.id)?.kind { XCTAssertEqual(answer, "Answered: Luxon") }

        // In the thread itself (open in the panel): its card takes the person's own words.
        controller.openProjectThread(ObjectIdentifier(thread))
        XCTAssertTrue(thread.send("[question] again", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { controller.agentPaneController.threadPane?.view?.permissionCard?.request.question != nil }
        window.layoutIfNeeded()
        let paneCard = try XCTUnwrap(controller.agentPaneController.threadPane?.view?.questionCard)
        XCTAssertNotNil(driver.findView(identifier: "aere.threadPane.question.choice.0", in: window))
        XCTAssertNotNil(driver.findView(identifier: "aere.threadPane.question.skip", in: window))
        let field = try XCTUnwrap(paneCard.otherField)
        field.stringValue = "Temporal"
        paneCard.pressSend()
        _ = await waitUntil(timeout: 5) { thread.entries.contains { if case .agent(let t) = $0.kind { t.contains("Answer: Temporal") } else { false } } }
        XCTAssertEqual(rig.launcher.clients.flatMap(\.answers).last, .answered(["Temporal"]))
    }

    /// (SEC-B1) A coordinator chat's waiting card holds back presses for the pane card's delay after it appeared or
    /// moved (new rows scroll it under the pointer); View thread is never held back.
    func testACoordinatorNeedsYouCardIgnoresPressesRightAfterItAppearsOrMoves() async throws {
        AgentPanePermissionCard.answerGuardDelay = 0.5
        let card = AgentPaneCard(kind: .permission(thread: UUID(), threadTitle: "t1 · Build", requestID: "r1", tool: "ls",
                                                   toolKind: "execute", offersAlways: true, answer: nil))
        let row = AgentPaneCardRow(entry: AgentPaneEntry(id: 7, kind: .card(card)))
        var pressed: [String] = []
        row.onAction = { _, action in pressed.append(action) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { MainActor.assumeIsolated { window.close() } }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 480, height: 1200))
        scroll.documentView = document
        // In a plain content view: the session teardown empties every window's, which a scroll view refuses.
        window.contentView?.addSubview(scroll)
        row.frame = NSRect(x: 0, y: 100, width: 440, height: row.height(forWidth: 440))
        document.addSubview(row)
        row.layoutSubtreeIfNeeded()

        let always = try XCTUnwrap(row.button(for: "allowAlways"))
        always.performClick(nil)
        XCTAssertEqual(pressed, [], "too soon after it appeared")
        XCTAssertEqual(row.ignoredEarlyPresses, 1)
        try XCTUnwrap(row.button(for: "view")).performClick(nil)
        XCTAssertEqual(pressed, ["view"], "View thread is never held back")

        try await Task.sleep(for: .seconds(0.6))
        // The transcript scrolled (new rows came in): the card moved under the pointer, so the guard starts again.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
        scroll.reflectScrolledClipView(scroll.contentView)
        always.performClick(nil)
        XCTAssertEqual(pressed, ["view"], "too soon after it moved")
        try await Task.sleep(for: .seconds(0.6))
        always.performClick(nil)
        XCTAssertEqual(pressed, ["view", "allowAlways"], "it stayed put: the press counts")
        // (PR MCP servers & skills) A view around it moves (the pane sliding, the window resized): heard when it happens,
        // so a press right then is held back too.
        scroll.setFrameOrigin(NSPoint(x: 20, y: 0))
        always.performClick(nil)
        XCTAssertEqual(pressed, ["view", "allowAlways"], "too soon after the view around it moved")
    }

    func testAskPersonIsOfferedOnlyToAgentsWithoutTheirOwnQuestionTool() async throws {
        let rig = paneRig()
        rig.launcher.choiceList = [
            AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: []),
            AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: []),
        ]
        let (controller, _, space) = try inboxProject("askperson-site")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Plan it")
        let names = await projectToolNames(try projectMCP(coordinator))
        XCTAssertFalse(names.contains(ProjectMCPTools.askTool), "Claude Code asks with its own AskUserQuestion")

        let result = await ProjectMCPTools.startThread(.codex, task: "Set up the database", in: space.id, byCoordinator: nil,
                                                       owner: controller.agentPaneController)
        guard case .success(let started) = result else { return XCTFail("\(result)") }
        let thread = started.chat
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        let mcp = try projectMCP(thread)
        let threadNames = await projectToolNames(mcp)
        XCTAssertTrue(threadNames.contains(ProjectMCPTools.askTool))
        let refused = await projectCall(mcp, ProjectMCPTools.askTool, ["question": "Which?", "options": ["only one"]])
        XCTAssertTrue(refused.isError, refused.text)
        let asked = await projectCall(mcp, ProjectMCPTools.askTool, ["question": "Which database?", "options": ["Postgres", "SQLite"],
                                                                     "header": "Database"])
        XCTAssertFalse(asked.isError, asked.text)
        XCTAssertTrue(asked.text.contains("comes as your next message"), asked.text)
        XCTAssertEqual(thread.localQuestions.count, 1)
        XCTAssertEqual(thread.pendingPermission?.question?.text, "Which database?")

        // It doesn't belong to a turn: a turn that ends keeps it.
        XCTAssertTrue(thread.send("keep going", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 4 }
        XCTAssertNotNil(thread.pendingPermission, "still waits for the person")

        // Answered from the coordinator chat: the person's choice reaches the agent as their next message.
        _ = await waitUntil(timeout: 3) { self.inboxCards(coordinator).contains { if case .question = $0.kind { true } else { false } } }
        let card = try XCTUnwrap(inboxCards(coordinator).last { if case .question = $0.kind { true } else { false } })
        controller.agentPaneController.cardAction(card, "choice.0")
        _ = await waitUntil(timeout: 8) { thread.entries.contains { if case .user(let t, _) = $0.kind { t.hasPrefix("They picked") } else { false } } }
        let answer = try XCTUnwrap(thread.entries.last { if case .user(let t, _) = $0.kind { t.hasPrefix("They picked") } else { false } })
        if case .user(let text, _) = answer.kind { XCTAssertEqual(text, "They picked: Postgres") }
        XCTAssertEqual(answer.from, AgentPaneChat.aereAnswerSource, "Aere relays the pick; it isn't written as the person")
        XCTAssertTrue(thread.localQuestions.isEmpty)
    }
}
