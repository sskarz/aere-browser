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
        private var recordedContents: [[AgentChatContent]] = []
        private var recordedLoads: [(id: String, cwd: String?, additionalDirs: [String])] = []
        private var recordedConfigSets: [(id: String, value: String)] = []
        private var closedFlag = false
        var holdTurns = false
        var holdClose = false
        private var closeContinuation: CheckedContinuation<Void, Never>?
        var replayEvents: [AgentChatEvent] = []
        var loadOptions: [AgentChatConfigOption] = []
        var loadError: Error?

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
            if let loadError { throw loadError }
            if !loadOptions.isEmpty { feed.yield(.configOptions(loadOptions)) }
            for event in replayEvents { feed.yield(event) }
            feed.yield(.historyLoaded)
            return id
        }

        func setConfigOption(_ id: String, value: String) async throws -> [AgentChatConfigOption] {
            lock.withLock {
                recordedConfigSets.append((id: id, value: value))
                loadOptions = loadOptions.map { option in
                    guard option.id == id else { return option }
                    var updated = option
                    updated.currentValue = value
                    return updated
                }
                return loadOptions
            }
        }

        func prompt(_ content: [AgentChatContent]) async throws -> AgentChatStopReason {
            let text = content.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
            if holdTurns {
                return try await withCheckedThrowingContinuation { next in
                    lock.withLock {
                        recordedPrompts.append(text)
                        recordedContents.append(content)
                        turn = next
                    }
                }
            }
            lock.withLock {
                recordedPrompts.append(text)
                recordedContents.append(content)
            }
            return .endTurn
        }

        func respond(to requestID: String, with answer: AgentChatPermissionAnswer) async {}
        func cancel() async { endTurn(.success(.cancelled)) }
        func close() async {
            if holdClose {
                await withCheckedContinuation { next in
                    lock.withLock { closeContinuation = next }
                }
            }
            lock.withLock { closedFlag = true }
            endTurn(.failure(AgentChatError.closed))
            feed.finish()
        }

        func releaseClose() {
            let cont = lock.withLock { defer { closeContinuation = nil }; return closeContinuation }
            cont?.resume()
        }

        func say(_ event: AgentChatEvent) { feed.yield(event) }
        func endTurn(_ result: Result<AgentChatStopReason, any Error> = .success(.endTurn)) {
            let done = lock.withLock { defer { turn = nil }; return turn }
            done?.resume(with: result)
        }

        var prompts: [String] { lock.withLock { recordedPrompts } }
        var contents: [[AgentChatContent]] { lock.withLock { recordedContents } }
        var loads: [(id: String, cwd: String?, additionalDirs: [String])] { lock.withLock { recordedLoads } }
        var configSets: [(id: String, value: String)] { lock.withLock { recordedConfigSets } }
        var closed: Bool { lock.withLock { closedFlag } }
        var isWaitingInClose: Bool { lock.withLock { closeContinuation != nil } }
    }

    private final class FakeLauncher: AgentPaneLaunching {
        private(set) var clients: [FakeClient] = []
        var replayEvents: [AgentChatEvent] = []
        var loadOptions: [AgentChatConfigOption] = []
        var loadError: Error?

        func choices() async -> [AgentPaneAgentChoice] { [] }
        func setUp(_ kind: AgentPaneAgentKind) async throws {}

        func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
            let client = FakeClient(canLoadSessions: true)
            client.replayEvents = replayEvents
            client.loadOptions = loadOptions
            client.loadError = loadError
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

    func testFinishedThreadNeverRestsWhileNonLocalPermissionWaits() async {
        let projectID = UUID()
        // 1. Live armed timer hits the `onlyLocalQuestionsWait` gate directly in autoRestTimerFired(), idleRestWait,
        // scheduleRest(), and rest().
        let readyThread = makeChat(projectID: projectID)
        readyThread.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-perm-gate",
                                        sessionOnDisk: true, openSessionID: .make())
        readyThread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        readyThread.rescheduleRestForTests()
        XCTAssertEqual(readyThread.scheduledRestWait, 45)
        readyThread.addNonLocalPermissionForTests(permissionRequest(id: "p-gate"))
        XCTAssertEqual(readyThread.pendingPermission?.id, "p-gate")
        XCTAssertNil(readyThread.idleRestWait)
        readyThread.fireRestTimerForTests()
        XCTAssertEqual(readyThread.phase, .ready, "expiry must stop at onlyLocalQuestionsWait gate")
        XCTAssertEqual(readyThread.restCount, 0)
        XCTAssertNil(readyThread.scheduledRestWait)
        readyThread.rescheduleRestForTests()
        XCTAssertNil(readyThread.scheduledRestWait)
        XCTAssertFalse(readyThread.rest())

        // 2. Real mid-turn permission request via handle(.permissionRequest) is accepted and cancels resting.
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        client.holdTurns = true
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-perm", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)

        XCTAssertTrue(thread.deliver("Run command", from: "the coordinator"))
        let running = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .running && client.prompts.count == 1
        }
        XCTAssertTrue(running)
        thread.handle(.permissionRequest(permissionRequest(id: "p1")))
        XCTAssertEqual(thread.pendingPermission?.id, "p1")
        XCTAssertNil(thread.idleRestWait)
        XCTAssertNil(thread.scheduledRestWait)
        XCTAssertEqual(thread.phase, .running)
        XCTAssertEqual(thread.restCount, 0)
        client.endTurn()
        _ = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.phase == .ready }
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

        // Start activeThread: wait until the fake client actually holds the turn before calling endTurn().
        XCTAssertTrue(activeThread.deliver("Work on task", from: "the coordinator"))
        let threadRunning = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            activeThread.phase == .running && threadClient.prompts.count == 1
        }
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

    // MARK: Waiting states, stuck reports, and agent handoffs (Finding 4)

    func testWaitingStatesKeep600SecondTimeout() async {
        let projectID = UUID()
        let coordKey = UUID()
        let otherThreadKey = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-wait", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)

        // Local ask_person card immediately widens an armed 45 s timer to 600 s.
        let question = AgentChatQuestion(header: "Choice", text: "Keep going?", options: [.init(label: "Yes"), .init(label: "No")])
        XCTAssertTrue(thread.askPerson(question, persists: false))
        XCTAssertEqual(thread.idleRestWait, 600)
        XCTAssertEqual(thread.scheduledRestWait, 600)
        // Answering delivers the answer as a new turn (which may transition synchronously through .waiting into .running).
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "choice.0")
        let answered = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .ready && client.prompts.contains { $0.contains("Yes") }
        }
        XCTAssertTrue(answered, "local answer delivered and resulting turn completed")

        // Stuck report keeps 600 s.
        let stuckThread = makeChat(projectID: projectID)
        stuckThread.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "s-stuck", sessionOnDisk: true, openSessionID: .make())
        stuckThread.markTurnFinishedForTests(wentWell: true, reported: true, stuck: true, cwd: tempFolder.path)
        stuckThread.rescheduleRestForTests()
        XCTAssertEqual(stuckThread.idleRestWait, 600)
        XCTAssertEqual(stuckThread.scheduledRestWait, 600)

        // Open agent handoff (ask_coordinator / message_thread) keeps 600 s even after an unrelated message and
        // an interim non-stuck report; only a reply from the awaited sender clears it.
        let handoffThread = makeChat(projectID: projectID)
        let handoffClient = FakeClient()
        handoffThread.becomeReadyForTests(handoffClient, info: makeRestableInfo(), session: "s-handoff", sessionOnDisk: true, openSessionID: .make())
        handoffThread.markTurnFinishedForTests(wentWell: true, reported: false, awaitingFrom: [coordKey], cwd: tempFolder.path)
        handoffThread.rescheduleRestForTests()
        XCTAssertEqual(handoffThread.idleRestWait, 600)
        XCTAssertEqual(handoffThread.scheduledRestWait, 600)

        // Unrelated thread message does NOT clear the pending coordinator handoff.
        XCTAssertTrue(handoffThread.deliver("Unrelated ping", from: "thread t2", senderKey: otherThreadKey))
        let unrelatedDone = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            handoffThread.phase == .ready && handoffClient.prompts.count == 1
        }
        XCTAssertTrue(unrelatedDone)
        XCTAssertTrue(handoffThread.awaitingAgentReply)
        XCTAssertEqual(handoffThread.idleRestWait, 600)

        // Interim non-stuck report does NOT clear the pending coordinator handoff either.
        ProjectSpaces.addReport(from: handoffThread, text: "Still waiting on coordinator.", isStuck: false)
        XCTAssertTrue(handoffThread.awaitingAgentReply)
        XCTAssertEqual(handoffThread.idleRestWait, 600)
        XCTAssertEqual(handoffThread.scheduledRestWait, 600)

        // Actual reply from the awaited coordinator clears the handoff and returns to 45 s once finished.
        XCTAssertTrue(handoffThread.deliver("Use main branch.", from: "the coordinator", senderKey: coordKey))
        let replyDone = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            handoffThread.phase == .ready && handoffClient.prompts.count == 2
        }
        XCTAssertTrue(replyDone)
        XCTAssertFalse(handoffThread.awaitingAgentReply)
        XCTAssertEqual(handoffThread.idleRestWait, 45)
        XCTAssertEqual(handoffThread.scheduledRestWait, 45)
    }

    // MARK: Expiry policy revalidation (Finding 5)

    func testExpiryRevalidatesTimeoutAndRearmsWhenPolicyGrewStricter() async {
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-exp", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)

        // Simulate policy lengthening without a rearm (e.g., handoff added after timer was armed).
        thread.awaitingReplyFrom.insert(UUID())
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .ready, "must not rest early when required timeout grew to 600 s")
        XCTAssertEqual(thread.restCount, 0)
        XCTAssertEqual(thread.scheduledRestWait, 600)

        // Even with a background task active, an older 45 s timer cannot kill it; a matching 2 h timer can.
        thread.awaitingReplyFrom = []
        thread.rescheduleRestForTests()
        XCTAssertEqual(thread.scheduledRestWait, 45)
        client.say(.background(tasks: 1, inTurn: false))
        let bg = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.backgroundTasks == 1 }
        XCTAssertTrue(bg)
        XCTAssertEqual(thread.scheduledRestWait, 2 * 60 * 60)
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .resting, "intentional 2 h forced rest still fires at 2 h")
        XCTAssertEqual(thread.restCount, 1)
    }

    // MARK: Live status precedence & coalesced invalidation (Findings 2 & 3)

    func testCurrentActivityFindsToolAboveLaterReplyAndInBackground() async {
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        client.holdTurns = true
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-act", sessionOnDisk: true, openSessionID: .make())
        XCTAssertTrue(thread.deliver("Run checks", from: "the coordinator"))
        let running = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.phase == .running }
        XCTAssertTrue(running)

        let tool1 = AgentChatToolCall(id: "t1", title: "npm test", kind: "execute", status: .inProgress)
        let expected1 = AgentPaneToolText.line(for: tool1)
        client.say(.toolCall(tool1))
        let sawTool1 = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            ProjectThreadsModel.currentActivity(of: thread) == expected1
        }
        XCTAssertTrue(sawTool1)

        // A reply chunk arrives while the tool is still open above it: currentActivity still finds the open tool.
        client.say(.messageChunk("Checking output…"))
        let sawAbove = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.entries.last.map { if case .agent = $0.kind { true } else { false } } ?? false
        }
        XCTAssertTrue(sawAbove)
        XCTAssertEqual(ProjectThreadsModel.currentActivity(of: thread), expected1)

        // Tool finishes with no new tool open: currentActivity returns nil so live phase fallback ("Working…") shows.
        client.say(.toolCallUpdate(AgentChatToolCall(id: "t1", title: "npm test", kind: "execute", status: .completed)))
        let clearedBetweenTools = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            ProjectThreadsModel.currentActivity(of: thread) == nil
        }
        XCTAssertTrue(clearedBetweenTools, "completed tool must not mask Working… phase fallback between tools")

        // Second tool starts: currentActivity switches to the new tool.
        let tool2 = AgentChatToolCall(id: "t2", title: "swiftlint", kind: "execute", status: .inProgress)
        let expected2 = AgentPaneToolText.line(for: tool2)
        client.say(.toolCall(tool2))
        let sawTool2 = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            ProjectThreadsModel.currentActivity(of: thread) == expected2
        }
        XCTAssertTrue(sawTool2)

        client.endTurn()
    }

    func testReadyAgentInTurnClassifiesAsWorkingAndNotifiesProjectList() async {
        ProjectSpaces.resetForTests()
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-bg-turn", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        XCTAssertEqual(AgentPaneChatStatus.of(thread, needsYou: false).kind, .ready)

        var notifications = 0
        let token = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { notifications += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Harness-initiated turn while phase remains .ready (no backgroundHold) classifies as .working and notifies.
        client.say(.background(tasks: 0, inTurn: true))
        let inTurn = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.agentInTurn }
        XCTAssertTrue(inTurn)
        XCTAssertEqual(AgentPaneChatStatus.of(thread, needsYou: false).kind, .working)
        XCTAssertEqual(ProjectThreadsModel.workingFallback(for: thread), "Working in the background…")
        let notified = await waitUntil(timeout: 2, pollIntervalMilliseconds: 10) { notifications >= 1 }
        XCTAssertTrue(notified)

        let countBeforeEnd = notifications
        client.say(.background(tasks: 0, inTurn: false))
        let done = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { !thread.agentInTurn }
        XCTAssertTrue(done)
        XCTAssertEqual(AgentPaneChatStatus.of(thread, needsYou: false).kind, .ready)
        let notifiedEnd = await waitUntil(timeout: 2, pollIntervalMilliseconds: 10) { notifications > countBeforeEnd }
        XCTAssertTrue(notifiedEnd)

        // Foreground .running prompt with agentInTurn == true (as Claude Code reports) stays "Working…", not background.
        let fgClient = FakeClient()
        fgClient.holdTurns = true
        let fgThread = makeChat(projectID: projectID)
        fgThread.becomeReadyForTests(fgClient, info: makeRestableInfo(), session: "s-fg-turn", sessionOnDisk: true, openSessionID: .make())
        XCTAssertTrue(fgThread.deliver("Foreground task", from: "the coordinator"))
        let fgRunning = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { fgThread.phase == .running }
        XCTAssertTrue(fgRunning)
        fgClient.say(.background(tasks: 0, inTurn: true))
        let fgInTurn = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { fgThread.agentInTurn }
        XCTAssertTrue(fgInTurn)
        XCTAssertEqual(ProjectThreadsModel.workingFallback(for: fgThread), "Working…")
        fgClient.endTurn()
    }

    func testActivityChangedCoalescesAndNotifiesProjectList() async {
        ProjectSpaces.resetForTests()
        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let client = FakeClient()
        client.holdTurns = true
        thread.becomeReadyForTests(client, info: makeRestableInfo(), session: "s-inv", sessionOnDisk: true, openSessionID: .make())
        XCTAssertTrue(thread.deliver("Run tools", from: "the coordinator"))
        let running = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .running && client.prompts.count == 1
        }
        XCTAssertTrue(running)
        // FIFO main-queue barrier to drain any coalesced ProjectSpaces.changed() queued by deliver/start.
        func flushMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        await flushMainQueue()

        var notifications = 0
        let token = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { notifications += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let toolA = AgentChatToolCall(id: "a1", title: "tool-a", kind: "execute", status: .inProgress, summary: "Run tool A")
        let expectedA = AgentPaneToolText.line(for: toolA)
        client.say(.toolCall(toolA))
        let sawA = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            ProjectThreadsModel.currentActivity(of: thread) == expectedA
        }
        XCTAssertTrue(sawA)
        ProjectSpaces.activityChanged(for: thread)
        let notifiedA = await waitUntil(timeout: 2, pollIntervalMilliseconds: 10) { notifications >= 1 }
        XCTAssertTrue(notifiedA)
        let afterA = notifications

        // Calling again with the exact same activity emits no extra project notification.
        ProjectSpaces.activityChanged(for: thread)
        await flushMainQueue()
        XCTAssertEqual(notifications, afterA)

        // Switching to Tool B without any phase/permission change triggers a fresh notification.
        let toolB = AgentChatToolCall(id: "a2", title: "tool-b", kind: "execute", status: .inProgress, summary: "Run tool B")
        let expectedB = AgentPaneToolText.line(for: toolB)
        XCTAssertNotEqual(expectedA, expectedB, "Tool A and Tool B must render distinct status lines")
        client.say(.toolCallUpdate(AgentChatToolCall(id: "a1", title: "tool-a", kind: "execute", status: .completed, summary: "Run tool A")))
        client.say(.toolCall(toolB))
        let sawB = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            ProjectThreadsModel.currentActivity(of: thread) == expectedB
        }
        XCTAssertTrue(sawB)
        ProjectSpaces.activityChanged(for: thread)
        let notifiedB = await waitUntil(timeout: 2, pollIntervalMilliseconds: 10) { notifications > afterA }
        XCTAssertTrue(notifiedB)
        client.endTurn()
    }

    // MARK: Wake parity: config options, attachments, answer during close, failed reopen (Finding 6)

    func testWakeRestoresModelEffortModeAndDeliversAttachmentAndHandlesCloseRace() async throws {
        let modelOption = AgentChatConfigOption(
            id: "model", name: "Model", category: "model", currentValue: "claude-opus",
            choices: [.init(value: "claude-default", name: "Default"), .init(value: "claude-opus", name: "Opus")]
        )
        let effortOption = AgentChatConfigOption(
            id: "effort", name: "Effort", category: "thought_level", currentValue: "high",
            choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")]
        )
        let modeOption = AgentChatConfigOption(
            id: "mode", name: "Mode", category: "mode", currentValue: "plan",
            choices: [.init(value: "default", name: "Default"), .init(value: "plan", name: "Plan")]
        )

        let defaultOptions = [
            AgentChatConfigOption(id: "model", name: "Model", category: "model", currentValue: "claude-default", choices: modelOption.choices),
            AgentChatConfigOption(id: "effort", name: "Effort", category: "thought_level", currentValue: "low", choices: effortOption.choices),
            AgentChatConfigOption(id: "mode", name: "Mode", category: "mode", currentValue: "default", choices: modeOption.choices),
        ]

        let launcher = FakeLauncher()
        launcher.loadOptions = defaultOptions
        AgentPaneServices.launcher = launcher

        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        let firstClient = FakeClient()
        firstClient.holdClose = true
        thread.becomeReadyForTests(firstClient, info: makeRestableInfo(), session: "sess-parity", sessionOnDisk: true, openSessionID: .make())
        firstClient.say(.configOptions([modelOption, effortOption, modeOption]))
        let gotOptions = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { thread.configOptions.count == 3 }
        XCTAssertTrue(gotOptions)

        // Add a local question, then rest while close() is still suspended.
        let q = AgentChatQuestion(header: "Deploy", text: "Ship now?", options: [.init(label: "Yes"), .init(label: "Later")])
        XCTAssertTrue(thread.askPerson(q, persists: false))
        thread.markTurnFinishedForTests(wentWell: true, reported: false, cwd: tempFolder.path)
        XCTAssertTrue(thread.rest())
        XCTAssertEqual(thread.phase, .resting)
        let waitingClose = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) { firstClient.isWaitingInClose }
        XCTAssertTrue(waitingClose)

        // Answer the local ask_person card WHILE client.close() is still suspended.
        thread.answerPermission(requestID: thread.pendingPermission?.id, optionID: "choice.0")
        XCTAssertEqual(thread.phase, .starting)
        XCTAssertEqual(launcher.clients.count, 0, "wake must wait for previous client.close() to finish")

        // Release close(): wake loads session, restores model/effort/mode, and delivers the answer.
        firstClient.releaseClose()
        let woke = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .ready && launcher.clients.count == 1 && launcher.clients[0].prompts.count == 1
        }
        XCTAssertTrue(woke)
        let sets = launcher.clients[0].configSets
        XCTAssertTrue(sets.contains { $0.id == "model" && $0.value == "claude-opus" }, "model restored: \(sets)")
        XCTAssertTrue(sets.contains { $0.id == "effort" && $0.value == "high" }, "effort restored: \(sets)")
        XCTAssertTrue(sets.contains { $0.id == "mode" && $0.value == "plan" }, "mode restored: \(sets)")
        XCTAssertTrue(launcher.clients[0].prompts[0].contains("Yes"), "local answer delivered: \(launcher.clients[0].prompts)")

        // Forwarded attachment survives rest -> wake delivery.
        let fileURL = tempFolder.appendingPathComponent("note.txt")
        try Data("attached payload".utf8).write(to: fileURL)
        let attachment = try thread.attachments.add(fileURL: fileURL)
        let forward = AgentPaneForward(note: "Check attached file", files: [attachment], key: "coord-1")
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        XCTAssertTrue(thread.rest())
        XCTAssertTrue(thread.deliver("See attached", from: AgentPaneChat.forwardedSource, forward: forward))
        let wokeWithFile = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            thread.phase == .ready && launcher.clients.count == 2 && launcher.clients[1].contents.count == 1
        }
        XCTAssertTrue(wokeWithFile)
        XCTAssertTrue(launcher.clients[1].contents[0].contains { content in
            if case .attachment(let item) = content {
                return item.name.hasPrefix("note") && item.text == "attached payload"
            }
            return false
        }, "attachment delivered on wake: \(launcher.clients[1].contents)")
    }

    func testFailedReopenTransitionsCleanlyToFailed() async {
        let launcher = FakeLauncher()
        launcher.loadError = AgentChatError.launchFailed("session missing")
        AgentPaneServices.launcher = launcher

        let projectID = UUID()
        let thread = makeChat(projectID: projectID)
        thread.becomeReadyForTests(FakeClient(), info: makeRestableInfo(), session: "sess-gone", sessionOnDisk: true, openSessionID: .make())
        thread.markTurnFinishedForTests(wentWell: true, reported: true, cwd: tempFolder.path)
        thread.rescheduleRestForTests()
        thread.fireRestTimerForTests()
        XCTAssertEqual(thread.phase, .resting)

        XCTAssertTrue(thread.send("Hello?", context: [], contextNames: nil))
        let failed = await waitUntil(timeout: 5, pollIntervalMilliseconds: 10) {
            if case .failed = thread.phase { return true }
            return false
        }
        XCTAssertTrue(failed)
        XCTAssertEqual(launcher.clients.count, 1, "does not retry-loop on failed reopen")
    }
}
