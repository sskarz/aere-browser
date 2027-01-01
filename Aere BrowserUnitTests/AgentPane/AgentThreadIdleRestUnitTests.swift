@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// Deterministic unit tests for idle resting (45 s for finished/reported project threads, 600 s for standalone chats
/// and idle coordinators, 2 h with background tasks, coordinator deferral while project threads actively work).
/// Uses `idleRestWait`, `scheduledRestWait`, and `fireRestTimerForTests()` so there are zero real-time sleeps.
@MainActor
final class AgentThreadIdleRestUnitTests: AereUnitTestCase {
    private final class FakeClient: AgentChatClient, @unchecked Sendable {
        let events: AsyncStream<AgentChatEvent>
        private let feed: AsyncStream<AgentChatEvent>.Continuation
        private let lock = NSLock()
        let sendsTurnEnded = false
        private let canLoadSessions: Bool
        private var turn: CheckedContinuation<AgentChatStopReason, any Error>?
        private var recordedPrompts: [String] = []
        private var recordedLoads: [(id: String, cwd: String?, additionalDirs: [String])] = []
        private var closedFlag = false
        var holdTurns = false
        var replayEvents: [AgentChatEvent] = []

        init(canLoadSessions: Bool = true) {
            self.canLoadSessions = canLoadSessions
            (events, feed) = AsyncStream.makeStream()
        }

        func start() async throws -> AgentChatAgentInfo {
            AgentChatAgentInfo(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false,
                               canListSessions: canLoadSessions, canLoadSessions: canLoadSessions)
        }

        func newSession(_ options: AgentChatSessionOptions) async throws -> String { "sess-new" }

        func loadSession(_ id: String, cwd: String?, options: AgentChatSessionOptions) async throws -> String {
            let dirs = options.additionalDirectories.map(\.path)
            lock.withLock { recordedLoads.append((id: id, cwd: cwd, additionalDirs: dirs)) }
            for event in replayEvents { feed.yield(event) }
            feed.yield(.historyLoaded)
            return id
        }

        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
            let text = content.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
            if holdTurns {
                return try await withCheckedThrowingContinuation { next in
                    lock.withLock {
                        recordedPrompts.append(text)
                        turn = next
                    }
                }
            }
            lock.withLock { recordedPrompts.append(text) }
            return .endTurn
        }

        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
        func cancel() async { endTurn(.success(.cancelled)) }
        func close() async {
            lock.withLock { closedFlag = true }
            endTurn(.failure(AgentChatError.closed))
            feed.finish()
        }

        func say(_ event: AgentChatEvent) { feed.yield(event) }
        func endTurn(_ result: Result<AgentChatStopReason, any Error> = .success(.endTurn)) {
            let done = lock.withLock { defer { turn = nil }; return turn }
            done?.resume(with: result)
        }

        var prompts: [String] { lock.withLock { recordedPrompts } }
        var loads: [(id: String, cwd: String?, additionalDirs: [String])] { lock.withLock { recordedLoads } }
        var closed: Bool { lock.withLock { closedFlag } }
    }

    private final class FakeLauncher: AgentPaneLaunching {
        private(set) var clients: [FakeClient] = []
        var replayEvents: [AgentChatEvent] = []

        func choices() async -> [AgentPaneAgentChoice] { [] }
        func setUp(_ kind: AgentPaneAgentKind) async throws {}

        func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
            let client = FakeClient(canLoadSessions: true)
            client.replayEvents = replayEvents
            clients.append(client)
            return client
        }

        func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer {
            AgentChatMCPServer(command: "/nonexistent/aere", environment: [:])
        }
    }

    private var savedRestAfter: TimeInterval = 600
    private var savedThreadRestAfter: TimeInterval = 45
    private var savedBackgroundRestAfter: TimeInterval = 2 * 60 * 60
    private var savedProvider: (UUID) -> [AgentPaneChat] = { ProjectSpaces.activeThreads(in: $0) }
    private var savedLauncher: (any AgentPaneLaunching)?
    private var savedAgentsEnabled: Any?
    private var tempFolder: URL!

    override func setUp() async throws {
        try await super.setUp()
        savedRestAfter = AgentPaneChat.restAfter
        savedThreadRestAfter = AgentPaneChat.threadRestAfter
        savedBackgroundRestAfter = AgentPaneChat.restWithBackgroundAfter
        savedProvider = AgentPaneChat.projectThreadsProvider
        savedLauncher = AgentPaneServices.launcher
        savedAgentsEnabled = AereSettings.shared.defaults.object(forKey: AereSettings.agentsEnabledKey)

        AgentPaneChat.restAfter = 600
        AgentPaneChat.threadRestAfter = 45
        AgentPaneChat.restWithBackgroundAfter = 2 * 60 * 60
        AereSettings.shared.defaults.set(true, forKey: AereSettings.agentsEnabledKey)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aere-idle-rest-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempFolder = dir

        let oldRest = savedRestAfter
        let oldThreadRest = savedThreadRestAfter
        let oldBgRest = savedBackgroundRestAfter
        let oldProvider = savedProvider
        let oldLauncher = savedLauncher
        let oldEnabled = savedAgentsEnabled
        addTeardownBlock {
            MainActor.assumeIsolated {
                AgentPaneChat.restAfter = oldRest
                AgentPaneChat.threadRestAfter = oldThreadRest
                AgentPaneChat.restWithBackgroundAfter = oldBgRest
                AgentPaneChat.projectThreadsProvider = oldProvider
                AgentPaneServices.launcher = oldLauncher
                if let oldEnabled {
                    AereSettings.shared.defaults.set(oldEnabled, forKey: AereSettings.agentsEnabledKey)
                } else {
                    AereSettings.shared.defaults.removeObject(forKey: AereSettings.agentsEnabledKey)
                }
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private func makeChat(projectID: UUID? = nil, coordinator: Bool = false) -> AgentPaneChat {
        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, workplace: .sameFolder(tempFolder), isProjectChat: projectID != nil)
        chat.projectSpaceID = projectID
        chat.isCoordinator = coordinator
        addTeardownBlock { MainActor.assumeIsolated { chat.close() } }
        return chat
    }

    private func makeRestableInfo(canLoad: Bool = true) -> AgentChatAgentInfo {
        AgentChatAgentInfo(name: "fake", version: nil, acceptsImages: false, acceptsEmbeddedContext: false,
                           canListSessions: canLoad, canLoadSessions: canLoad)
    }

    private func permissionRequest(id: String = "perm-1") -> AgentChatPermissionRequest {
        AgentChatPermissionRequest(
            id: id,
            toolCall: AgentChatToolCall(id: "call-\(id)", title: "run_command", kind: "execute", status: .pending, detail: "{}"),
            options: [
                .init(id: "allow", name: "Allow", kind: "allow_once"),
                .init(id: "deny", name: "Deny", kind: "reject_once"),
            ]
        )
    }

    // MARK: Default policy

    func testFinishedAndReportedProjectThreadUses45SecondTimeout() {
        XCTAssertEqual(AgentPaneChat.restAfter, 600)
        XCTAssertEqual(AgentPaneChat.threadRestAfter, 45)
        XCTAssertEqual(AgentPaneChat.restWithBackgroundAfter, 2 * 60 * 60)

        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-thread", sessionOnDisk: true, openSessionID: .make())

        // Ready with no finished turn yet: stays at the conservative 600 s default.
        XCTAssertEqual(thread.idleRestWait, 600)

        // Finished cleanly: shortens to 45 s.
        thread.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.idleRestWait, 45)
        XCTAssertEqual(thread.scheduledRestWait, 45)

        // Explicitly reported: also 45 s.
        thread.markTurnFinishedForTests(wentWell: false, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.idleRestWait, 45)
        XCTAssertEqual(thread.scheduledRestWait, 45)

        // Failed without a report: stays at 600 s so the user can inspect the failure.
        thread.markTurnFinishedForTests(wentWell: false, reported: false, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.idleRestWait, 600)
        XCTAssertEqual(thread.scheduledRestWait, 600)

        // Shortened restAfter (used by existing E2E tests) takes precedence via min(restAfter, threadRestAfter).
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        AgentPaneChat.restAfter = 0.3
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.idleRestWait, 0.3)
        XCTAssertEqual(thread.scheduledRestWait, 0.3)
    }

    func testStandaloneChatAndIdleCoordinatorStayAt600Seconds() {
        let standalone = makeChat(projectID: nil)
        standalone.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-plain", sessionOnDisk: true, openSessionID: .make())
        standalone.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        standalone.rescheduleRestForTests()
        XCTAssertEqual(standalone.idleRestWait, 600)
        XCTAssertEqual(standalone.scheduledRestWait, 600)

        let projectID = UUID()
        AgentPaneChat.projectThreadsProvider = { _ in [] }
        let coordinator = makeChat(projectID: projectID, coordinator: true)
        coordinator.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-coord", sessionOnDisk: true, openSessionID: .make())
        coordinator.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)
        coordinator.rescheduleRestForTests()
        XCTAssertFalse(coordinator.hasActiveProjectThreads)
        XCTAssertEqual(coordinator.idleRestWait, 600)
        XCTAssertEqual(coordinator.scheduledRestWait, 600)
    }

    // MARK: Safety guards (must never rest)

    func testFinishedThreadNeverRestsWhenCannotReopenOrMissingSession() {
        let projectID = UUID()

        let noLoad = makeChat(projectID: projectID)
        noLoad.becomeReadyForTests(FakeClient(canLoadSessions: false), info: makeRestableInfo(canLoad: false), session: "s-1", sessionOnDisk: true)
        noLoad.markTurnFinishedForTests(wentWell: true, reported: true)
        noLoad.rescheduleRestForTests()
        XCTAssertFalse(noLoad.canRest)
        XCTAssertNil(noLoad.idleRestWait)
        XCTAssertNil(noLoad.scheduledRestWait)

        let notOnDisk = makeChat(projectID: projectID)
        notOnDisk.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-2", sessionOnDisk: false)
        notOnDisk.markTurnFinishedForTests(wentWell: true, reported: true)
        notOnDisk.rescheduleRestForTests()
        XCTAssertFalse(notOnDisk.canRest)
        XCTAssertNil(notOnDisk.idleRestWait)
        XCTAssertNil(notOnDisk.scheduledRestWait)

        let noSessionID = makeChat(projectID: projectID)
        noSessionID.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: nil, sessionOnDisk: true)
        noSessionID.markTurnFinishedForTests(wentWell: true, reported: true)
        noSessionID.rescheduleRestForTests()
        XCTAssertFalse(noSessionID.canRest)
        XCTAssertNil(noSessionID.idleRestWait)
        XCTAssertNil(noSessionID.scheduledRestWait)
    }

    func testFinishedThreadNeverRestsDuringActiveTurnOrWithQueuedMessage() async {
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        client.holdTurns = true
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-active", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)

        // Start a turn: rest timer is cancelled and idleRestWait is nil.
        XCTAssertTrue(thread.deliver("First turn", from: nil))
        let running = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.phase == .running && client.prompts.count == 1 }
        XCTAssertTrue(running)
        XCTAssertNil(thread.idleRestWait)
        XCTAssertNil(thread.scheduledRestWait)

        // Queue a second message while running: hasMessageWaiting is true, never rests.
        XCTAssertTrue(thread.deliver("Queued follow-up", from: "the coordinator"))
        XCTAssertTrue(thread.hasMessageWaiting)
        XCTAssertNil(thread.idleRestWait)
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .running)
        XCTAssertEqual(thread.restCount, 0)

        // End the first turn: the queued message starts immediately instead of resting.
        client.endTurn()
        let secondRunning = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { client.prompts.count == 2 }
        XCTAssertTrue(secondRunning)
        XCTAssertEqual(thread.restCount, 0)
        client.endTurn()
        let ready = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.phase == .ready }
        XCTAssertTrue(ready)
        XCTAssertEqual(thread.scheduledRestWait, 45)
    }

    func testFinishedThreadNeverRestsWhileBackgroundTasksOrAgentTurnRun() async {
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-bg", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.idleRestWait, 45)

        // Active background task keeps the 2-hour timeout (NOT 45 s).
        client.say(.background(tasks: 1, inTurn: false))
        let bg = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.backgroundTasks == 1 }
        XCTAssertTrue(bg)
        XCTAssertEqual(thread.idleRestWait, 2 * 60 * 60)
        XCTAssertEqual(thread.scheduledRestWait, 2 * 60 * 60)

        // Agent autonomous turn blocks auto-resting completely.
        client.say(.background(tasks: 0, inTurn: true))
        let inTurn = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.agentInTurn }
        XCTAssertTrue(inTurn)
        XCTAssertNil(thread.idleRestWait)
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .ready)
        XCTAssertEqual(thread.restCount, 0)

        // Once both clear, it returns to the 45 s finished-thread timer.
        client.say(.background(tasks: 0, inTurn: false))
        let clear = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { !thread.agentInTurn && thread.backgroundTasks == 0 }
        XCTAssertTrue(clear)
        XCTAssertEqual(thread.idleRestWait, 45)
        XCTAssertEqual(thread.scheduledRestWait, 45)
    }

    func testFinishedThreadNeverRestsWhileNonLocalPermissionWaits() {
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-perm", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)

        thread.handle(.permissionRequest(permissionRequest(id: "p1")))
        XCTAssertEqual(thread.pendingPermission?.id, "p1")
        XCTAssertNil(thread.idleRestWait)
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .ready)
        XCTAssertEqual(thread.restCount, 0)
    }

    // MARK: Rest & transparent wake (message_thread and direct user message)

    func testFinishedThreadRestsAfterTimerAndWakesCleanlyViaMessageThreadAndUserMessage() async {
        let launcher = FakeLauncher()
        AgentPaneServices.launcher = launcher

        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let firstClient = FakeClient()
        let sessionID = AgentSessionID.make()
        let savedAgentSession = "sess-resume-42"

        thread.becomeReadyForTests(firstClient, info: makeRestableInfo(), session: savedAgentSession,
                                   sessionOnDisk: true, openSessionID: sessionID)
        thread.restoredEntries = [
            (kind: .user(text: "Original task", context: nil), from: "the coordinator", note: nil, typed: nil, folds: false, replyTo: nil),
            (kind: .agent(text: "Completed original task."), from: nil, note: nil, typed: nil, folds: false, replyTo: nil),
        ]
        thread.showSavedEntries(drawn: false)
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)

        // Fire the 45 s timer deterministically.
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .resting)
        XCTAssertEqual(thread.restCount, 1)
        XCTAssertEqual(thread.agentSessionID, savedAgentSession)
        XCTAssertEqual(thread.workplace.workingFolder, tempFolder)
        let closedFirst = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { firstClient.closed }
        XCTAssertTrue(closedFirst)

        // Wake via message_thread (deliver from coordinator).
        launcher.replayEvents = [
            .userMessageChunk("Original task"),
            .messageChunk("Completed original task."),
        ]
        XCTAssertTrue(thread.deliver("Next step from coordinator", from: "the coordinator"))
        let wokeOnce = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .ready && launcher.clients.count == 1 && launcher.clients[0].prompts.count == 1
        }
        XCTAssertTrue(wokeOnce)
        XCTAssertEqual(thread.wakeCount, 1)
        XCTAssertEqual(launcher.clients[0].loads.first?.id, savedAgentSession)
        XCTAssertEqual(launcher.clients[0].loads.first?.cwd, tempFolder.path)
        let transcriptAfterWake1 = thread.entries.compactMap { entry -> String? in
            switch entry.kind {
            case .user(let text, _), .agent(let text): text
            default: nil
            }
        }
        XCTAssertEqual(transcriptAfterWake1.filter { $0 == "Original task" }.count, 1, "replayed history must not duplicate")
        XCTAssertTrue(transcriptAfterWake1.contains("Completed original task."))
        XCTAssertTrue(transcriptAfterWake1.contains("Next step from coordinator"))

        // Finish, rest again, and wake via direct user message.
        thread.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .resting)
        XCTAssertEqual(thread.restCount, 2)

        XCTAssertTrue(thread.send("Direct follow-up from person", context: [], contextNames: nil))
        let wokeTwice = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .ready && launcher.clients.count == 2 && launcher.clients[1].prompts.count == 1
        }
        XCTAssertTrue(wokeTwice)
        XCTAssertEqual(thread.wakeCount, 2)
        XCTAssertEqual(launcher.clients[1].loads.first?.id, savedAgentSession)
        XCTAssertEqual(launcher.clients[1].loads.first?.cwd, tempFolder.path)
        XCTAssertEqual(thread.workplace.workingFolder, tempFolder)
        let transcriptAfterWake2 = thread.entries.compactMap { entry -> String? in
            switch entry.kind {
            case .user(let text, _), .agent(let text): text
            default: nil
            }
        }
        XCTAssertTrue(transcriptAfterWake2.contains("Original task"))
        XCTAssertTrue(transcriptAfterWake2.contains("Direct follow-up from person"))
    }

    // MARK: Coordinator deferral while threads work

    func testCoordinatorDoesNotRestWhileProjectThreadsAreActive() async {
        let projectID = UUID()
        let activeThread = makeChat(projectID: projectID)
        let threadClient = FakeClient()
        threadClient.holdTurns = true
        activeThread.becomeReadyForTests(threadClient, info: makeRestableInfo(), session: "s-t1", sessionOnDisk: true, openSessionID: .make())

        AgentPaneChat.projectThreadsProvider = { id in id == projectID ? [activeThread] : [] }
        let coordinator = makeChat(projectID: projectID, coordinator: true)
        coordinator.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-coord", sessionOnDisk: true, openSessionID: .make())
        coordinator.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)

        // Start activeThread: coordinator must defer resting.
        XCTAssertTrue(activeThread.deliver("Work on task", from: "the coordinator"))
        let threadRunning = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { activeThread.phase == .running }
        XCTAssertTrue(threadRunning)
        coordinator.rescheduleRestForTests()
        XCTAssertTrue(coordinator.hasActiveProjectThreads)
        XCTAssertNil(coordinator.idleRestWait)
        XCTAssertEqual(coordinator.scheduledRestWait, 600, "schedules a deferred check rather than resting early")

        // Even if the deferred timer fires while the thread works, the coordinator stays awake and reschedules.
        coordinator.fireRestTimerForTests()
        XCTAssertEqual(coordinator.phase, .ready)
        XCTAssertEqual(coordinator.restCount, 0)
        XCTAssertEqual(coordinator.scheduledRestWait, 600)

        // Once the thread finishes cleanly, the thread uses 45 s and the coordinator can rest after 600 s.
        threadClient.endTurn()
        let threadDone = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { activeThread.phase == .ready }
        XCTAssertTrue(threadDone)
        XCTAssertEqual(activeThread.idleRestWait, 45)
        XCTAssertFalse(coordinator.hasActiveProjectThreads)
        coordinator.rescheduleRestForTests()
        XCTAssertEqual(coordinator.idleRestWait, 600)
        coordinator.fireRestTimerForTests()
        XCTAssertEqual(coordinator.phase, .resting)
        XCTAssertEqual(coordinator.restCount, 1)
    }

    func testCoordinatorDoesNotRestWhileProjectThreadRunsBackgroundTask() async {
        let projectID = UUID()
        let bgThread = makeChat(projectID: projectID)
        let threadClient = FakeClient()
        bgThread.becomeReadyForTests(threadClient, info: makeRestableInfo(), session: "s-tbg", sessionOnDisk: true, openSessionID: .make())
        bgThread.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)
        threadClient.say(.background(tasks: 1, inTurn: false))
        let bgStarted = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { bgThread.backgroundTasks == 1 }
        XCTAssertTrue(bgStarted)

        AgentPaneChat.projectThreadsProvider = { id in id == projectID ? [bgThread] : [] }
        let coordinator = makeChat(projectID: projectID, coordinator: true)
        coordinator.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-coord-bg", sessionOnDisk: true, openSessionID: .make())
        coordinator.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)
        coordinator.rescheduleRestForTests()

        XCTAssertTrue(coordinator.hasActiveProjectThreads)
        XCTAssertNil(coordinator.idleRestWait)
        coordinator.fireRestTimerForTests()
        XCTAssertEqual(coordinator.phase, .ready)
        XCTAssertEqual(coordinator.restCount, 0)
    }
}
