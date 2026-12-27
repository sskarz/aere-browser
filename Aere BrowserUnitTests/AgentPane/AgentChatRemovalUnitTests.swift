@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (Managing things, part 5) Deleted chats stay out of every list, also after a relaunch; names the person gave stay; what
/// the question and the toast say; who deletes the agent's own copy, and when.
@MainActor
final class AgentChatRemovalUnitTests: AereUnitTestCase {
    private var asked: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        clear()
        setAgents(true)
        AgentChatRemoval.testAgentDelete = { [weak self] kind, id in
            self?.asked.append("\(kind.rawValue) \(id)")
            return .deleted
        }
    }

    override func tearDown() async throws {
        clear()
        AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsEnabledKey)
        try await super.tearDown()
    }

    /// The switch itself, without what it starts and stops.
    private func setAgents(_ on: Bool) { AereSettings.shared.defaults.set(on, forKey: AereSettings.agentsEnabledKey) }

    private func clear() {
        AgentChatRemoval.resetForTests()
        AgentChatNames.clear()
        AgentPaneRecentChats.forget { _ in true }
        asked = []
    }

    private func saved(_ id: String, _ kind: AgentPaneAgentKind = .claude, ago: TimeInterval = 0) -> AgentPaneLastChat {
        var chat = AgentPaneLastChat(kind: kind, sessionID: id, cwd: nil, title: "Chat \(id)")
        chat.savedAt = Date(timeIntervalSinceNow: -ago)
        return chat
    }

    private func delete(_ id: String, _ kind: AgentPaneAgentKind) throws -> UUID {
        try XCTUnwrap(AgentChatRemoval.begin(kind: kind, sessionID: id, title: "Chat \(id)", profileID: nil, open: nil, in: nil))
    }

    func testDeletedIDsAreKeptPerAgentAndBounded() {
        AgentDeletedChats.add("a", kind: .antigravity)
        XCTAssertTrue(AgentDeletedChats.contains("a", kind: .antigravity))
        XCTAssertFalse(AgentDeletedChats.contains("a", kind: .codex), "another agent's chat with the same id")
        AgentDeletedChats.add("", kind: .codex)
        XCTAssertNil(AgentDeletedChats.load()["codex"])
        for n in 0..<(AgentDeletedChats.maxKept + 5) { AgentDeletedChats.add("id\(n)", kind: .antigravity) }
        XCTAssertEqual(AgentDeletedChats.load()["antigravity"]?.count, AgentDeletedChats.maxKept)
        XCTAssertFalse(AgentDeletedChats.contains("a", kind: .antigravity), "the oldest goes")
        XCTAssertTrue(AgentDeletedChats.contains("id\(AgentDeletedChats.maxKept + 4)", kind: .antigravity))
    }

    func testNamesAreKeptPerAgentAndGoWithTheChat() throws {
        AgentChatNames.set("Taxes", of: "a", kind: .codex)
        AgentChatNames.set("Other", of: "a", kind: .claude)
        XCTAssertEqual(AgentChatNames.name(of: "a", kind: .codex), "Taxes")
        AgentChatNames.set("Taxes 2026", of: "a", kind: .codex)
        XCTAssertEqual(AgentChatNames.name(of: "a", kind: .codex), "Taxes 2026")
        for n in 0..<AgentChatNames.maxKept { AgentChatNames.set("N", of: "id\(n)", kind: .codex) }
        XCTAssertNil(AgentChatNames.name(of: "a", kind: .codex), "bounded: the oldest goes")

        AgentChatNames.set("Taxes", of: "b", kind: .codex)
        let undone = try delete("b", .codex)
        XCTAssertTrue(AgentChatRemoval.undo(undone))
        XCTAssertEqual(AgentChatNames.name(of: "b", kind: .codex), "Taxes", "Undo keeps the name")
        AgentChatRemoval.finish(try delete("b", .codex), askAgent: false)
        XCTAssertNil(AgentChatNames.name(of: "b", kind: .codex))
    }

    /// What the person sees: gone from every list at once, back with Undo, gone for good after it, although the agent lists it.
    func testADeletedChatIsGoneAtOnceAndForGoodAndUndoLeavesNoTrace() async throws {
        AgentPaneRecentChats.record(saved("old", .antigravity, ago: 60))
        AgentPaneRecentChats.record(saved("new", .antigravity))
        let key = try delete("old", .antigravity)
        XCTAssertTrue(ProjectDeletion.isHidden(session: "old", kind: .antigravity))
        XCTAssertFalse(ProjectDeletion.isHidden(session: "old", kind: .codex))
        XCTAssertNil(AgentChatRemoval.begin(kind: .antigravity, sessionID: "old", title: "", profileID: nil, open: nil, in: nil), "only once")

        XCTAssertTrue(AgentChatRemoval.undo(key))
        XCTAssertFalse(AgentChatRemoval.undo(key))
        XCTAssertFalse(ProjectDeletion.isHidden(session: "old", kind: .antigravity))
        XCTAssertTrue(AgentDeletedChats.load().isEmpty, "Undo leaves no id behind")
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty)
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["new", "old"])
        XCTAssertEqual(asked, [], "Undo leaves the agent's copy alone")

        AgentChatRemoval.finish(try delete("old", .antigravity), askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, ["antigravity old"])
        XCTAssertTrue(AgentDeletedChats.contains("old", kind: .antigravity))
        XCTAssertTrue(ProjectDeletion.isHidden(session: "old", kind: .antigravity), "its agent may list it for ever")
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["new"])
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty, "done")
    }

    /// A thread's or a project's chats: every agent once, and an agent that can't start is asked again at the next launch.
    func testManySessionsGoTogetherAndWhatFailsToStartStaysOwed() async {
        AgentChatRemoval.testAgentDelete = { [weak self] kind, id in
            self?.asked.append("\(kind.rawValue) \(id)")
            return kind == .codex ? .failedToStart : .deleted
        }
        AgentChatRemoval.forget([.init(kind: .claude, id: "1"), .init(kind: .codex, id: "2"), .init(kind: .claude, id: "3"),
                                 .init(kind: .claude, id: "")], profileID: nil, askAgents: true, told: [], window: nil)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked.sorted(), ["claude 1", "claude 3", "codex 2"])
        XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), ["2"])
        XCTAssertTrue(["1", "3"].allSatisfy { AgentDeletedChats.contains($0, kind: .claude) })
    }

    /// Aere quits: nothing starts an agent; it is asked at the next launch.
    func testAtQuitTheAgentsDeletesWait() throws {
        _ = try delete("a", .claude)
        AgentChatRemoval.finishAllForQuit()
        XCTAssertEqual(asked, [])
        XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), ["a"])
        XCTAssertTrue(AgentDeletedChats.contains("a", kind: .claude))
    }

    /// Agents off during the Undo: none is started; the delete waits until they are on again.
    func testWithAgentsOffTheDeleteWaitsUntilTheyAreOn() async throws {
        let key = try delete("a", .claude)
        setAgents(false)
        AgentChatRemoval.finish(key, askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, [], "no agent starts while they are off")
        XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), ["a"])
        setAgents(true)
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, ["claude a"])
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty)
    }

    /// Switched off while it asks: the agents not asked yet aren't started.
    func testAgentsSwitchedOffMidwayLeaveTheRestWaiting() async {
        AgentChatRemoval.testAgentDelete = { [weak self] kind, id in
            self?.asked.append("\(kind.rawValue) \(id)")
            self?.setAgents(false)
            return .deleted
        }
        AgentChatRemoval.forget([.init(kind: .claude, id: "1"), .init(kind: .codex, id: "2")], profileID: nil, askAgents: true,
                                told: [], window: nil)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(AgentDeleteQueue.load().count, 1)
    }

    /// Its program, without one: the test says what happens while it starts and deletes.
    private final class FakeLauncher: AgentPaneLaunching {
        final class Client: AgentChatClient, @unchecked Sendable {
            let events = AsyncStream<AgentChatEvent> { $0.finish() }
            let sendsTurnEnded = false
            var onStart: @MainActor () throws -> Void = {}
            var onDelete: @MainActor (String) throws -> Void = { _ in }
            /// As Codex signed out: a chat can't start, a start only to delete can.
            var chatsNeedSignIn = false
            func start() async throws -> AgentChatAgentInfo {
                if chatsNeedSignIn { throw AgentChatError.notSignedIn("Codex isn't signed in.") }
                return try await startForSessions()
            }
            func startForSessions() async throws -> AgentChatAgentInfo {
                try await onStart()
                var info = AgentChatAgentInfo(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false)
                info.canDeleteSessions = true
                return info
            }
            func newSession(_ options: AgentChatSessionOptions) async throws -> String { "s" }
            func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason { .endTurn }
            func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
            func cancel() async {}
            func close() async {}
            func deleteSession(_ id: String) async throws { try await onDelete(id) }
        }

        let client = Client()
        var onChoices: () -> Void = {}
        var onMake: () throws -> Void = {}
        private(set) var made = 0
        func choices() async -> [AgentPaneAgentChoice] { onChoices(); return [] }
        func setUp(_ kind: AgentPaneAgentKind) async throws {}
        func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
            made += 1
            try onMake()
            return client
        }
        func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer { throw AgentChatError.closed }
    }

    /// (Review) Switched off at any step, for a profile that is gone too: nothing more is asked, what is left stays owed, and
    /// that is no failed try of the agent's.
    func testSwitchedOffAtAnyStepTheRestStaysOwed() async {
        let real = AgentPaneServices.launcher
        defer { AgentPaneServices.launcher = real }
        AgentChatRemoval.testAgentDelete = nil
        AgentChatRemoval.profileExists = { _ in false }
        let off = { self.setAgents(false) }
        let steps: [(String, (FakeLauncher) -> Void, made: Int, left: [String])] = [
            ("before it is made", { $0.onChoices = off }, 0, ["1", "2", "3"]),
            ("as it can't be made", { $0.onMake = { off(); throw AgentChatError.closed } }, 1, ["1", "2", "3"]),
            ("as it starts", { $0.client.onStart = { off() } }, 1, ["1", "2", "3"]),
            ("as its start fails", { $0.client.onStart = { off(); throw AgentChatError.closed } }, 1, ["1", "2", "3"]),
            ("between two", { $0.client.onDelete = { _ in off() } }, 1, ["2", "3"]),
            ("as one fails", { $0.client.onDelete = { if $0 == "2" { off(); throw AgentChatError.closed } } }, 1, ["2", "3"]),
            ("never", { _ in }, 1, []),
        ]
        for (what, arrange, made, left) in steps {
            AgentDeleteQueue.clear()
            setAgents(true)
            let launcher = FakeLauncher()
            arrange(launcher)
            AgentPaneServices.launcher = launcher
            let profile = UUID()
            AgentDeleteQueue.add(["1", "2", "3"].map { .init(kind: .claude, sessionID: $0, profileID: profile) })
            AgentChatRemoval.resumeAgentDeletes()
            await AgentChatRemoval.waitForAgentDeletes()
            XCTAssertEqual(AgentDeleteQueue.load().map(\.sessionID), left, what)
            XCTAssertEqual(launcher.made, made, what)
        }
    }

    /// Agents are on again (or another launch step asks) while the last round still runs: what it doesn't have goes right after it.
    func testWhatIsOwedWhileARoundRunsGoesRightAfterIt() async {
        AgentDeleteQueue.add([.init(kind: .claude, sessionID: "first", profileID: nil)])
        AgentChatRemoval.testAgentDelete = { [weak self] _, id in
            self?.asked.append(id)
            if id == "first" {
                AgentDeleteQueue.add([.init(kind: .codex, sessionID: "late", profileID: nil)])
                AgentChatRemoval.resumeAgentDeletes()
            }
            return .deleted
        }
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, ["first", "late"])
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty)
    }

    /// (2026-12-16) An agent that needs a sign-in to chat (Codex) still deletes its sessions signed out: it is started only
    /// for that.
    func testASignedOutAgentIsStartedOnlyToDelete() async {
        let real = AgentPaneServices.launcher
        defer { AgentPaneServices.launcher = real }
        AgentChatRemoval.testAgentDelete = nil
        let launcher = FakeLauncher()
        launcher.client.chatsNeedSignIn = true
        var deleted: [String] = []
        launcher.client.onDelete = { deleted.append($0) }
        AgentPaneServices.launcher = launcher
        let outcomes = await AgentChatRemoval.deleteFromAgent(.codex, sessionIDs: ["t1"], profileID: nil)
        XCTAssertEqual(outcomes, [.deleted])
        XCTAssertEqual(deleted, ["t1"])
    }

    /// (2026-12-16) An agent that never starts is asked at three launches, then given up, and that is said once. Before
    /// that the toast says only what is true.
    func testAnAgentThatNeverStartsIsGivenUpAfterThreeTries() async {
        AgentChatRemoval.testAgentDelete = { [weak self] _, id in
            self?.asked.append(id)
            return .failedToStart
        }
        AgentChatRemoval.forget([.init(kind: .codex, id: "t1")], profileID: nil, askAgents: true, told: [], window: nil)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(AgentDeleteQueue.load().map(\.failedStarts), [1])
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(AgentDeleteQueue.load().map(\.failedStarts), [2])
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(AgentDeleteQueue.load(), [], "given up")
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, ["t1", "t1", "t1"], "never a fourth time")
        XCTAssertTrue(AgentDeletedChats.contains("t1", kind: .codex), "Aere's own delete stands")

        XCTAssertEqual(AgentChatRemoval.line(for: .init(kind: .codex, outcomes: [.failedToStart]), told: []),
                       "Codex couldn't start to delete its own copy. Aere asks it again the next time you open Aere.")
        XCTAssertEqual(AgentChatRemoval.line(for: .init(kind: .codex, outcomes: [.failedToStart], gaveUp: true), told: []),
                       "Codex couldn't start to delete its own copy, so it keeps it.")
    }

    /// A profile that is gone: one last try, never one at every launch. One that is there is tried again.
    func testADeleteOwedForAProfileThatIsGoneIsTriedOnceMore() async {
        let (gone, there) = (UUID(), UUID())
        AgentChatRemoval.profileExists = { $0 == there }
        AgentChatRemoval.testAgentDelete = { [weak self] _, id in
            self?.asked.append(id)
            return .failedToStart
        }
        AgentDeleteQueue.add([.init(kind: .claude, sessionID: "gone", profileID: gone), .init(kind: .claude, sessionID: "there", profileID: there),
                              .init(kind: .claude, sessionID: "none", profileID: nil)])
        AgentChatRemoval.resumeAgentDeletes()
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked.sorted(), ["gone", "none", "there"])
        XCTAssertEqual(Set(AgentDeleteQueue.load().map(\.sessionID)), ["there", "none"])
    }

    func testAnAgentKnownToKeepItsCopyIsSaidSoAndNotStarted() async throws {
        XCTAssertNil(AgentChatRemoval.deletesSessions(.antigravity))
        XCTAssertEqual(AgentChatRemoval.deletedMessage(title: "Fix", kind: .antigravity), "Deleted “Fix”", "not known yet")
        AgentChatRemoval.noteAgent(.antigravity, deletesSessions: false)
        AgentChatRemoval.noteAgent(.codex, deletesSessions: true)
        XCTAssertEqual(AgentChatRemoval.deletedMessage(title: "Fix", kind: .antigravity), "Deleted “Fix”. Antigravity keeps its own copy.")
        XCTAssertEqual(AgentChatRemoval.deletedMessage(title: "Fix", kind: .codex), "Deleted “Fix”")
        XCTAssertEqual(AgentChatRemoval.deletedMessage(title: "", kind: .codex), "Deleted the chat")
        XCTAssertEqual(ProjectDeletion.deletedMessage(name: "t3", keptCopies: 1, keepers: [.antigravity]),
                       "Deleted t3 · 1 copy kept. Antigravity keeps its own copy.")
        XCTAssertEqual(AgentChatRemoval.question(title: "Fix", kind: .codex),
                       "Delete “Fix”? Codex is working on it. Undo brings the chat back, but not this work.")
        XCTAssertEqual(AgentChatRemoval.question(title: "Fix", kind: .codex, work: .background),
                       "Delete “Fix”? Codex still runs something in the background for it. That stops when the chat is deleted.")

        AgentChatRemoval.finish(try delete("a", .antigravity), askAgent: true)
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, [], "it said since launch that it can't")
        XCTAssertTrue(AgentDeleteQueue.load().isEmpty)
        XCTAssertTrue(AgentDeletedChats.contains("a", kind: .antigravity))
    }

    /// A chat outside projects can be on the same session as a thread (it was opened from the agent's history): the thread's
    /// delete leaves it its row and its session, also while that chat's own Undo shows.
    func testAThreadsDeleteLeavesAPlainChatItsSession() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("m5-plain-\(UUID().uuidString)", isDirectory: true)
        ProjectChatStore.folderOverride = folder
        let project = AereProjects.create(name: "Site", icon: .stamp(ProjectStamp.allCases[0], ProjectStampColor.allCases[0]), folders: [],
                                          coordinator: nil, profileID: UUID())
        defer {
            ProjectDeletion.resetForTests()
            AereProjects.delete(project.id)
            ProjectChatStore.flushNow()
            ProjectChatStore.folderOverride = nil
            try? FileManager.default.removeItem(at: folder)
        }
        AgentPaneRecentChats.record(saved("listed", .codex))
        var threads = saved("threads", .codex)
        threads.spaceID = project.id
        AgentPaneRecentChats.record(threads)
        let aside = try delete("aside", .codex)
        for id in ["listed", "threads", "aside"] {
            let key = UUID()
            ProjectChatStore.save(ProjectChatRecord(key: key, projectID: project.id, role: .thread, kind: .codex, sessionID: id, updatedAt: Date()))
            XCTAssertTrue(ProjectDeletion.beginThread(key, in: nil))
            XCTAssertEqual(ProjectDeletion.isHidden(session: id, kind: .codex), id != "listed", id)
            ProjectDeletion.finishThread(key)
        }
        await AgentChatRemoval.waitForAgentDeletes()
        XCTAssertEqual(asked, ["codex threads"], "only what no other chat has")
        XCTAssertEqual(AgentPaneRecentChats.load().map(\.sessionID), ["listed"])
        XCTAssertFalse(AgentDeletedChats.contains("listed", kind: .codex))
        XCTAssertTrue(AgentChatRemoval.undo(aside))
        XCTAssertFalse(ProjectDeletion.isHidden(session: "aside", kind: .codex), "Undo brings it back with its session")
    }

    /// The question comes again only for a loss it didn't say.
    func testOnlyMoreThanTheQuestionSaidAsksAgain() {
        XCTAssertTrue(AgentChatRemoval.Work.turn.isMore(than: .background))
        XCTAssertFalse(AgentChatRemoval.Work.background.isMore(than: .turn))
        XCTAssertFalse(AgentChatRemoval.Work.turn.isMore(than: .turn))
        XCTAssertTrue(ProjectDeletion.Loss.work.isMore(than: .session))
        XCTAssertTrue(ProjectDeletion.Loss.session.isMore(than: .work))
        XCTAssertFalse(ProjectDeletion.Loss.work.isMore(than: .work))
    }

    /// A saved chat that its agent isn't working on is never asked about.
    func testASavedChatIsNotAskedAbout() {
        XCTAssertNil(AgentChatRemoval.work(kind: .antigravity, sessionID: "a", open: nil))
    }

    // MARK: A deleted thread's cards

    func testADeletedThreadsCardsLeaveTheCoordinatorsChatAndComeBackInPlace() throws {
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(FileManager.default.temporaryDirectory))
        let (gone, stays) = (UUID(), UUID())
        func card(_ thread: UUID) -> AgentPaneCard { AgentPaneCard(kind: .asked(thread: thread, name: "t1", text: "Ready?")) }
        func thread(_ entry: AgentPaneEntry) -> UUID? { if case .card(let card) = entry.kind { card.thread } else { nil } }
        chat.appendCard(card(gone))
        chat.appendCard(card(stays))
        chat.appendCard(card(gone))
        let before = chat.entries.map(\.id)
        chat.setCardsAside(of: gone)
        XCTAssertEqual(chat.entries.compactMap(thread), [stays])
        XCTAssertEqual(chat.entriesToSave.map(\.id), before, "a crash now loses nothing")
        chat.appendCard(card(stays))
        chat.endCardsAside(of: gone, back: true)
        XCTAssertEqual(Array(chat.entries.map(\.id).prefix(3)), before, "each where it was")
        XCTAssertEqual(chat.entries.count, 4)
        chat.setCardsAside(of: gone)
        chat.endCardsAside(of: gone, back: false)
        XCTAssertEqual(chat.entriesToSave.compactMap(thread), [stays, stays])
    }
}
