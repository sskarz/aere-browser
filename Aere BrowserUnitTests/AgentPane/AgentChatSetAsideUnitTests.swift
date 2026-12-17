@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Managing things, part 5) A deleted chat while its Undo shows: nothing is sent from it, whatever it was doing, and Undo
/// says what wasn't sent. What counts as work, the background included. What a project remembers and holds back.
@MainActor
final class AgentChatSetAsideUnitTests: AereUnitTestCase {
    /// An agent whose turns the test ends, and that remembers what it was sent.
    private final class FakeAgent: AgentChatClient, @unchecked Sendable {
        let events: AsyncStream<AgentChatEvent>
        private let feed: AsyncStream<AgentChatEvent>.Continuation
        private let lock = NSLock()
        private var turn: CheckedContinuation<AgentChatStopReason, any Error>?
        private var sent: [String] = []
        let sendsTurnEnded = false

        init() { (events, feed) = AsyncStream.makeStream() }
        func start() async throws -> AgentChatAgentInfo { .init(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false) }
        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
            let text = content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
            return try await withCheckedThrowingContinuation { next in lock.withLock { sent.append(text); turn = next } }
        }
        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
        func cancel() async { end(.success(.cancelled)) }
        func close() async { end(.failure(AgentChatError.closed)) }
        var prompts: [String] { lock.withLock { sent } }
        func say(_ event: AgentChatEvent) { feed.yield(event) }
        func end(_ result: Result<AgentChatStopReason, any Error>) {
            let done = lock.withLock { defer { turn = nil }; return turn }
            done?.resume(with: result)
        }
    }

    private func makeChat() -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    private func until(_ what: @escaping () -> Bool) async -> Bool {
        await waitUntil(timeout: 5, pollIntervalMilliseconds: 10, condition: what)
    }

    /// Everything already on its way to the main actor has run.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    private func texts(_ chat: AgentPaneChat) -> [String] {
        chat.entries.compactMap { entry in
            switch entry.kind {
            case .user(let text, _), .notice(let text, _): text
            default: nil
            }
        }
    }

    // MARK: Nothing is sent

    /// Deleted in the middle of a turn with a message queued behind it: the turn's end doesn't send it, nor does Undo.
    func testAQueuedMessageIsntSentWhenTheStoppedTurnEnds() async {
        let chat = makeChat(), agent = FakeAgent()
        chat.becomeReadyForTests(agent)
        XCTAssertTrue(chat.deliver("First", from: nil))
        let running = await until { agent.prompts.count == 1 }
        XCTAssertTrue(running)
        XCTAssertTrue(chat.deliver("Second", from: "the coordinator"))

        chat.setAside()
        let stopped = await until { chat.phase == .ready }
        XCTAssertTrue(stopped)
        await settle()
        XCTAssertEqual(agent.prompts, ["First"], "nothing goes from a chat that was deleted")
        XCTAssertFalse(chat.deliver("Late", from: nil), "nor can anything be added")
        XCTAssertFalse(chat.send("Late", context: [], contextNames: nil))

        chat.takeBack()
        await settle()
        XCTAssertEqual(agent.prompts, ["First"], "Undo doesn't send it either")
        XCTAssertEqual(texts(chat).suffix(2), ["Second", "This message wasn't sent: the chat was deleted and brought back. Send it again to go on."])
        XCTAssertFalse(chat.hasMessageWaiting)
        XCTAssertTrue(chat.deliver("Third", from: nil), "the chat goes on")
        let goesOn = await until { agent.prompts.count == 2 }
        XCTAssertTrue(goesOn)
    }

    /// Deleted while its agent starts for a message: the start finishes, the message doesn't go.
    func testAMessageThatWokeTheChatIsntSentWhenTheStartFinishes() async {
        let chat = makeChat(), agent = FakeAgent()
        chat.restUntilWritten()
        XCTAssertTrue(chat.send("Wake up", context: [], contextNames: nil))
        XCTAssertEqual(chat.phase, .starting)
        XCTAssertTrue(chat.isAtWork, "a message is on its way: it asks first")
        chat.setAside()
        chat.becomeReadyForTests(agent)  // (before its own start runs)
        await settle()
        XCTAssertEqual(agent.prompts, [])

        chat.takeBack()
        await settle()
        XCTAssertEqual(agent.prompts, [])
        XCTAssertEqual(texts(chat), ["Wake up", "This message wasn't sent: the chat was deleted and brought back. Send it again to go on."])
    }

    /// Undo before the start finished: what waited is said to be unsent once the chat is ready.
    func testUndoWhileItStillStartsSendsNothingEither() async {
        let chat = makeChat(), agent = FakeAgent()
        chat.restUntilWritten()
        XCTAssertTrue(chat.send("Wake up", context: [], contextNames: nil))
        XCTAssertTrue(chat.deliver("And this", from: "the coordinator"))
        chat.setAside()
        chat.takeBack()
        XCTAssertEqual(texts(chat), ["Wake up"])
        chat.becomeReadyForTests(agent)
        let told = await until { self.texts(chat).count == 3 }
        XCTAssertTrue(told)
        await settle()
        XCTAssertEqual(agent.prompts, [])
        XCTAssertEqual(texts(chat).last, "These 2 messages weren't sent: the chat was deleted and brought back. Send them again to go on.")
    }

    /// A chat with nothing on its way comes back without a word.
    func testAnIdleChatComesBackAsItWas() async {
        let chat = makeChat(), agent = FakeAgent()
        chat.becomeReadyForTests(agent)
        chat.setAside()
        chat.takeBack()
        XCTAssertEqual(texts(chat), [])
        XCTAssertTrue(chat.deliver("Go on", from: nil))
        let sent = await until { agent.prompts == ["Go on"] }
        XCTAssertTrue(sent)
    }

    // MARK: Work in the background

    /// A plain chat, a coordinator and a thread past the 15 minutes have no hold, but what runs still ends with the chat.
    func testWhatRunsInTheBackgroundCountsAsWork() async {
        for isCoordinator in [false, true] {
            let chat = makeChat(), agent = FakeAgent()
            chat.isCoordinator = isCoordinator
            chat.becomeReadyForTests(agent)
            XCTAssertFalse(chat.isAtWork)
            agent.say(.background(tasks: 1, inTurn: false))
            let runs = await until { chat.backgroundTasks == 1 }
            XCTAssertTrue(runs)
            XCTAssertFalse(chat.isWorkingInBackground, "there is no hold for it")
            XCTAssertTrue(chat.isAtWork)
            XCTAssertFalse(chat.hasTurnAtStake)
            XCTAssertEqual(AgentChatRemoval.work(kind: .codex, sessionID: nil, open: chat), .background)

            agent.say(.background(tasks: 0, inTurn: true))
            let follows = await until { chat.backgroundTasks == 0 }
            XCTAssertTrue(follows)
            XCTAssertTrue(chat.isAtWork, "its agent writes about it")
            agent.say(.background(tasks: 0, inTurn: false))
            let done = await until { !chat.isAtWork }
            XCTAssertTrue(done)
        }
    }

    // MARK: Projects

    private func makeProject() -> AereProject {
        let project = AereProjects.create(name: "Site", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                          coordinator: nil, profileID: UUID())
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectDeletion.resetForTests()
                ProjectInbox.resetForTests()
                if AereProjects.project(project.id) != nil { AereProjects.delete(project.id) }
            }
        }
        return project
    }

    private func useChatFolder() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("m5-chats-\(UUID().uuidString)", isDirectory: true)
        ProjectChatStore.folderOverride = folder
        ProjectInbox.folderOverride = folder.appendingPathComponent("inbox", isDirectory: true)
        addTeardownBlock {
            MainActor.assumeIsolated {
                ProjectChatStore.flushNow()
                ProjectInbox.flushNow()
                ProjectChatStore.folderOverride = nil
                ProjectInbox.folderOverride = nil
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    /// Another agent took over the coordinator: the sessions before it go with the project too.
    func testAProjectsDeleteTakesTheCoordinatorsEarlierSessions() async throws {
        useChatFolder()
        let project = makeProject(), chat = makeChat()
        chat.projectSpaceID = project.id
        chat.isCoordinator = true
        chat.earlierSessions = [.init(kind: .claude, id: "first")]
        XCTAssertTrue(chat.deliver("Plan it", from: nil))
        ProjectChatStore.save(ProjectChatRecord(key: chat.projectKey, projectID: project.id, role: .coordinator, kind: .antigravity,
                                                sessionID: "second", updatedAt: Date()))
        ProjectCoordinator.saveNow(chat)
        let record = try XCTUnwrap(ProjectChatStore.record(chat.projectKey))
        XCTAssertEqual(record.earlierSessions, [.init(kind: .antigravity, id: "second"), .init(kind: .claude, id: "first")])
        let found = await ProjectDeletion.summary(of: project.id)
        XCTAssertTrue(ProjectDeletion.begin(try XCTUnwrap(found), keepCopies: true, in: nil))
        for (kind, id) in [(AgentPaneAgentKind.claude, "first"), (.antigravity, "second")] {
            XCTAssertTrue(ProjectDeletion.isHidden(session: id, kind: kind), id)
        }
    }

    /// Notes about a thread being deleted wait for its Undo; the others go.
    func testNotesAboutAThreadBeingDeletedAreHeld() throws {
        useChatFolder()
        let project = makeProject(), key = UUID()
        ProjectChatStore.save(ProjectChatRecord(key: key, projectID: project.id, role: .thread, kind: .codex, sessionID: "t", number: 3,
                                                updatedAt: Date()))
        let lines = ["- t3 · Fix (Codex) reported. Outcome: a", "- t31 · Other (Codex) reported. Outcome: b"]
        for line in lines { ProjectInbox.tellCoordinator(artifact: line, in: project.id) }
        XCTAssertEqual(ProjectInbox.sortedNotes(project.id).go, lines)
        XCTAssertTrue(ProjectDeletion.beginThread(key, in: nil))
        XCTAssertEqual(ProjectInbox.sortedNotes(project.id).go, [lines[1]])
        XCTAssertEqual(ProjectInbox.sortedNotes(project.id).held, [lines[0]])
        XCTAssertTrue(ProjectDeletion.undoThread(key))
        XCTAssertEqual(ProjectInbox.sortedNotes(project.id).go, lines, "Undo lets them go")
        XCTAssertTrue(ProjectDeletion.beginThread(key, in: nil))
        ProjectDeletion.finishThread(key)
        XCTAssertEqual(ProjectInbox.waitingNotes(in: project.id), [lines[1]], "gone with the thread")
    }

    /// Who works is looked at again after the person answered.
    func testMoreLostThanTheSheetSaidAsksAgain() async throws {
        useChatFolder()
        let project = makeProject()
        let found = await ProjectDeletion.summary(of: project.id)
        let shown = try XCTUnwrap(found)
        XCTAssertFalse(shown.asks)
        XCTAssertEqual(ProjectDeletion.lookedAtAgain(shown), shown)
        ProjectChatStore.save(ProjectChatRecord(key: UUID(), projectID: project.id, role: .thread, kind: .codex, number: 1, updatedAt: Date(),
                                                entries: [.init(type: "user", text: "Hi")]))
        let now = try XCTUnwrap(ProjectDeletion.lookedAtAgain(shown))
        XCTAssertEqual(now.unsaved, 1)
        XCTAssertTrue(now.losesMore(than: shown))
        XCTAssertFalse(shown.losesMore(than: now))
    }
}
