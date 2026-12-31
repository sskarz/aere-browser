@testable import Aere_Browser
import AereAgentKit
import XCTest

/// Deterministic stuck-loop and burst-flood fuse tests for `ProjectLoopFuse`, `ProjectInbox`, and `ProjectMessageGuard`.
@MainActor
final class ProjectLoopFuseUnitTests: AereUnitTestCase {
    private var temp: URL!
    private var prevFolder: URL?
    private var prevSystem: (any AgentAttentionSystem)!
    private var recording: RecordingAgentAttentionSystem!
    private var project: AereProject!
    private let codex = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])

    override func setUp() async throws {
        try await super.setUp()
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("aere-fuse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        prevFolder = ProjectInbox.folderOverride
        prevSystem = AgentAttentionSignals.system
        recording = RecordingAgentAttentionSystem()
        AgentAttentionSignals.system = recording
        ProjectInbox.folderOverride = temp.appendingPathComponent("inbox", isDirectory: true)
        ProjectSpaces.resetForTests()
        ProjectMessageGuard.resetForTests()
        ProjectInbox.resetForTests()
        project = AereProjects.create(name: "Fuse Test", icon: .stamp(.star, .ink), folders: [],
                                      coordinator: nil, profileID: UUID())
    }

    override func tearDown() async throws {
        ProjectSpaces.resetForTests()
        ProjectMessageGuard.resetForTests()
        ProjectInbox.flushNow()
        ProjectInbox.folderOverride = prevFolder
        AgentAttentionSignals.system = prevSystem
        if let project, AereProjects.project(project.id) != nil { AereProjects.delete(project.id) }
        if let temp { try? FileManager.default.removeItem(at: temp) }
        try await super.tearDown()
    }

    private func makeChat(number: Int, title: String, isCoordinator: Bool = false) -> AgentPaneChat {
        let chat = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        chat.projectSpaceID = project.id
        chat.isCoordinator = isCoordinator
        if !isCoordinator {
            chat.projectThreadNumber = number
            chat.rename(title)
        }
        return chat
    }

    private func entry(thread: UUID, label: String, outcome: String, at: Date, isFromThread: Bool = true) -> ProjectInbox.NoteEntry {
        let line = ProjectInbox.noteLine(thread: label, agent: "Codex", what: isFromThread ? "reported" : ProjectInbox.branchChecked("aere/x"),
                                         waits: false, outcome: outcome)
        return ProjectInbox.NoteEntry(text: line, threadKey: thread, isFromThread: isFromThread, at: at, outcome: isFromThread ? outcome : nil)
    }

    /// 30+ healthy multi-thread / multi-round updates spaced like real overnight work never trip the fuse.
    func testHealthyMultiThreadOvernightRunNeverTrips() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let threads = (1...8).map { makeChat(number: $0, title: "Piece \($0)") }

        for round in 0..<30 {
            let thread = threads[round % threads.count]
            let at = start.addingTimeInterval(Double(round) * 180) // 1 update every 3 minutes
            let outcome = "Completed PR \(551 + round) checks cleanly."
            let item = entry(thread: thread.projectKey, label: "t\(round % threads.count + 1) · Piece \(round % threads.count + 1)",
                             outcome: outcome, at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at), "round \(round) should pass")
        }
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
        XCTAssertTrue(recording.notes.isEmpty)
    }

    /// 20+ distinct threads batched together into a single delivery count as 1 delivery, not 20.
    func testParallelThreadsInOneBatchCountAsSingleDelivery() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let batch = (1...25).map { idx in
            entry(thread: UUID(), label: "t\(idx) · Task \(idx)", outcome: "Finished task \(idx).", at: now)
        }
        XCTAssertNil(ProjectInbox.checkAndRecordDelivery(batch, in: project.id, now: now))
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
    }

    /// Same thread bouncing >= 10 times within 5 minutes trips the rapid-bounce fuse and posts a notification.
    func testRapidSameThreadBounceTripsFuseAndNotifies() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let thread = makeChat(number: 1, title: "Worker")

        for i in 1...9 {
            let at = start.addingTimeInterval(Double(i) * 20)
            let item = entry(thread: thread.projectKey, label: "t1 · Worker", outcome: "Attempt \(i) done", at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at))
        }
        let tenthTime = start.addingTimeInterval(200)
        let tenth = entry(thread: thread.projectKey, label: "t1 · Worker", outcome: "Attempt 10 done", at: tenthTime)
        let tripped = ProjectInbox.checkAndRecordDelivery([tenth], in: project.id, now: tenthTime)
        guard let tripped, case .rapidThreadBounce(let label, let count, let windowSeconds) = tripped else {
            return XCTFail("Expected rapidThreadBounce, got \(String(describing: tripped))")
        }
        XCTAssertEqual(label, "t1 · Worker")
        XCTAssertEqual(count, 10)
        XCTAssertEqual(windowSeconds, 300)
        XCTAssertEqual(ProjectInbox.trippedFuse(in: project.id), tripped)

        ProjectInbox.noteMessageFuseTripped(tripped, in: project.id)
        XCTAssertEqual(recording.notes.count, 1)
        XCTAssertTrue(recording.notes[0].title.contains("Loop paused"))
        XCTAssertTrue(recording.notes[0].body.contains("bounced 10 times"))
        XCTAssertTrue(recording.currentNotes.contains(recording.notes[0].identifier))

        // Person writing clears fuse state and removes the posted loop notification.
        ProjectMessageGuard.personWrote(in: project.id)
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
        XCTAssertTrue(recording.currentNotes.isEmpty)
    }

    /// Updates from the same thread that roll outside the 5-minute window do not trip rapid bounce.
    func testSameThreadUpdatesOutsideFiveMinutesDoNotTrip() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let thread = makeChat(number: 2, title: "Slow")

        for i in 1...15 {
            let at = start.addingTimeInterval(Double(i) * 60) // 1/min -> at most 5 inside 5 min window
            let item = entry(thread: thread.projectKey, label: "t2 · Slow", outcome: "Milestone \(i) finished", at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at))
        }
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
    }

    /// Symmetric pair ping-pong (>= 10 in 5 min) trips `ProjectMessageGuard` without blocking other pairs.
    func testRapidSamePairMessageBounceTripsAndIsolatesPair() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = makeChat(number: 1, title: "One")
        let t2 = makeChat(number: 2, title: "Two")
        let t3 = makeChat(number: 3, title: "Three")
        ProjectMessageGuard.perMinute = 100

        for i in 1...9 {
            let at = start.addingTimeInterval(Double(i) * 15)
            let from = i.isMultiple(of: 2) ? t2 : t1
            let to = i.isMultiple(of: 2) ? t1 : t2
            let text = "Bounce step \(i)"
            XCTAssertEqual(ProjectMessageGuard.check(from: from, to: to.projectKey, text: text, project: project.id, now: at), .ok)
            ProjectMessageGuard.record(from: from, to: to.projectKey, text: text, project: project.id, now: at)
        }
        let tenthTime = start.addingTimeInterval(150)
        let verdict = ProjectMessageGuard.check(from: t2, to: t1.projectKey, text: "Bounce step 10", project: project.id, now: tenthTime)
        guard case .tripped(.rapidPairBounce(let count, let windowSeconds)) = verdict else {
            return XCTFail("Expected rapidPairBounce, got \(verdict)")
        }
        XCTAssertEqual(count, 10)
        XCTAssertEqual(windowSeconds, 300)

        // Unrelated pair stays open.
        XCTAssertEqual(ProjectMessageGuard.check(from: t1, to: t3.projectKey, text: "Separate task", project: project.id, now: tenthTime), .ok)

        // Person writing resets pair bounce count.
        ProjectMessageGuard.personWrote(in: project.id)
        XCTAssertEqual(ProjectMessageGuard.pairBounceCount(between: t1.projectKey, and: t2.projectKey, in: project.id, now: tenthTime), 0)
        XCTAssertEqual(ProjectMessageGuard.check(from: t2, to: t1.projectKey, text: "After human reply", project: project.id, now: tenthTime), .ok)
    }

    /// 6 consecutive nearly identical outcomes/errors (even spaced far apart) trip the fuse;
    /// distinct PR numbers stay distinct and an intervening different outcome resets the streak.
    func testConsecutiveNearlyIdenticalOutcomesTripFuse() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let thread = makeChat(number: 4, title: "Builder")

        // Distinct PR outcomes never collapse together.
        for pr in 551...558 {
            let at = start.addingTimeInterval(Double(pr) * 600)
            let item = entry(thread: thread.projectKey, label: "t4 · Builder", outcome: "PR \(pr) merged cleanly.", at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at))
        }

        // 5 identical errors differing only by timestamp/UUID/hex/duration, then 1 different outcome resets the streak.
        let base = start.addingTimeInterval(600_000)
        for i in 0..<5 {
            let at = base.addingTimeInterval(Double(i) * 900)
            let outcome = "Build failed at 14:0\(i):12 (1.\(i)s) for 0xabc\(i) id 550e8400-e29b-41d4-a716-44665544000\(i): missing symbol Foo"
            let item = entry(thread: thread.projectKey, label: "t4 · Builder", outcome: outcome, at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at))
        }
        let resetAt = base.addingTimeInterval(5_000)
        let resetItem = entry(thread: thread.projectKey, label: "t4 · Builder", outcome: "Installed missing dependency FooKit.", at: resetAt)
        XCTAssertNil(ProjectInbox.checkAndRecordDelivery([resetItem], in: project.id, now: resetAt))

        // Now 6 consecutive nearly identical errors DO trip the fuse.
        var lastResult: ProjectLoopFuse.Reason?
        for i in 0..<6 {
            let at = resetAt.addingTimeInterval(Double(i + 1) * 900)
            let outcome = "Build failed at 2026-12-31T15:0\(i):00Z (\(i + 1).5s): Exit 1"
            let item = entry(thread: thread.projectKey, label: "t4 · Builder", outcome: outcome, at: at)
            lastResult = ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at)
            if i < 5 { XCTAssertNil(lastResult, "attempt \(i + 1) should not trip yet") }
        }
        guard case .repeatedOutcome(let label, let count)? = lastResult else {
            return XCTFail("Expected repeatedOutcome, got \(String(describing: lastResult))")
        }
        XCTAssertEqual(label, "t4 · Builder")
        XCTAssertEqual(count, 6)
    }

    /// Nearly identical agent messages (bypassing exact duplicate drop via timestamps) trip after 6 consecutive sends.
    func testRepeatedNormalizedMessagesTripMessageGuard() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = makeChat(number: 1, title: "A")
        let t2 = makeChat(number: 2, title: "B")
        ProjectMessageGuard.perMinute = 100

        for i in 0..<5 {
            let at = start.addingTimeInterval(Double(i) * 60)
            let text = "Retrying API call at 14:1\(i):00 (2.\(i)s)"
            XCTAssertEqual(ProjectMessageGuard.check(from: t1, to: t2.projectKey, text: text, project: project.id, now: at), .ok)
            ProjectMessageGuard.record(from: t1, to: t2.projectKey, text: text, project: project.id, now: at)
        }
        let sixth = "Retrying API call at 14:15:00 (9.9s)"
        let verdict = ProjectMessageGuard.check(from: t1, to: t2.projectKey, text: sixth, project: project.id,
                                                now: start.addingTimeInterval(360))
        XCTAssertEqual(verdict, .tripped(.repeatedMessages(count: 6)))
    }

    /// Project-wide burst flood (>= 20 coordinator update deliveries inside 3 minutes) trips the fuse.
    func testBurstFloodTripsFuse() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 1...19 {
            let at = start.addingTimeInterval(Double(i) * 8) // 19 deliveries inside 152s (< 180s)
            let item = entry(thread: UUID(), label: "t\(i) · Worker \(i)", outcome: "Result \(i)", at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at))
        }
        let twentiethTime = start.addingTimeInterval(160)
        let twentieth = entry(thread: UUID(), label: "t20 · Worker 20", outcome: "Result 20", at: twentiethTime)
        let tripped = ProjectInbox.checkAndRecordDelivery([twentieth], in: project.id, now: twentiethTime)
        guard case .burstFlood(let count, let windowSeconds)? = tripped else {
            return XCTFail("Expected burstFlood, got \(String(describing: tripped))")
        }
        XCTAssertEqual(count, 20)
        XCTAssertEqual(windowSeconds, 180)
    }

    /// Branch-check lines do not count toward per-thread bounces or identical-outcome streaks,
    /// and another project writing never clears a tripped loop fuse.
    func testBranchChecksIgnoredAndOtherProjectCannotResetFuse() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let thread = makeChat(number: 5, title: "Checker")

        for i in 1...12 {
            let at = start.addingTimeInterval(Double(i) * 20)
            let item = entry(thread: thread.projectKey, label: "t5 · Checker", outcome: "Clean merge.", at: at, isFromThread: false)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at))
        }
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))

        // Trip the fuse and confirm another project cannot clear it.
        for i in 1...6 {
            let at = start.addingTimeInterval(600 + Double(i) * 20)
            let item = entry(thread: thread.projectKey, label: "t5 · Checker", outcome: "Same crash", at: at)
            _ = ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at)
        }
        XCTAssertNotNil(ProjectInbox.trippedFuse(in: project.id))
        ProjectInbox.otherProjectWrote(in: project.id)
        XCTAssertNotNil(ProjectInbox.trippedFuse(in: project.id), "another project must not clear a tripped loop fuse")
        ProjectInbox.personWrote(in: project.id)
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
    }

    /// Muted projects still trip and pause, but do not post Mac notifications.
    func testMutedProjectSkipsLoopNotification() {
        ProjectSpaces.setMuted(project.id, true)
        defer { ProjectSpaces.setMuted(project.id, false) }

        ProjectInbox.noteMessageFuseTripped(.repeatedMessages(count: 6), in: project.id)
        XCTAssertTrue(recording.notes.isEmpty)
    }

    // MARK: Review-finding regression tests (PR 552)

    /// Finding 1: A held batch that can trip in isolation (6 repeated outcomes or 10 updates from one thread)
    /// must NOT immediately re-trip after the person writes; new updates after the reply are still guarded.
    func testAcknowledgedBacklogAfterPersonReplyDoesNotReTrip() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let thread = makeChat(number: 1, title: "Looping")

        // Queue 6 identical outcomes directly (a batch that trips in isolation).
        for i in 0..<6 {
            ProjectInbox.tellCoordinator(about: thread, what: "failed", text: "Crash: Exit 1", isProblem: true,
                                         now: start.addingTimeInterval(Double(i) * 5))
        }
        let queued = ProjectInbox.waitingNoteEntries(in: project.id)
        XCTAssertEqual(queued.count, 6)
        guard case .repeatedOutcome? = ProjectInbox.checkAndRecordDelivery(queued, in: project.id, now: start.addingTimeInterval(30)) else {
            return XCTFail("Expected queued batch to trip repeatedOutcome before person reply")
        }

        // Person replies: marks the held backlog as acknowledged and clears the fuse.
        ProjectInbox.personWrote(in: project.id)
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
        let acknowledged = ProjectInbox.waitingNoteEntries(in: project.id)
        XCTAssertEqual(acknowledged.count, 6)
        XCTAssertTrue(acknowledged.allSatisfy { $0.acknowledgedByPerson == true })

        // Even hours later, delivering that exact acknowledged backlog succeeds without re-tripping.
        let later = start.addingTimeInterval(7_200)
        XCTAssertNil(ProjectInbox.checkAndRecordDelivery(acknowledged, in: project.id, now: later))
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))

        // Fresh updates appended after the reply are guarded normally.
        for i in 0..<6 {
            let fresh = entry(thread: thread.projectKey, label: "t1 · Looping", outcome: "New crash: Exit 2",
                              at: later.addingTimeInterval(Double(i) * 10))
            let result = ProjectInbox.checkAndRecordDelivery([fresh], in: project.id, now: later.addingTimeInterval(Double(i) * 10))
            if i < 5 { XCTAssertNil(result) } else {
                guard case .repeatedOutcome? = result else { return XCTFail("Expected fresh loop to trip, got \(String(describing: result))") }
            }
        }
    }

    /// Finding 2: A true serial chain of autonomous threads trips at `maxCausalThreadDepth` even when spaced slowly
    /// (e.g., 101s apart, below burst rate), while parallel siblings pass both staggered and in a single identical-success batch,
    /// and a known user-started root contributes depth 0 even after an unrelated deep chain.
    func testFreshAutonomousThreadLoopTripsBelowBurstRateAndBatchesPass() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Slow serial causal chain (101s per step -> would never hit 10 in a 900s window).
        var lastResult: ProjectLoopFuse.Reason?
        var prevKey: UUID?
        for i in 1...10 {
            let key = UUID()
            ProjectInbox.noteAutonomousThreadStarted(key, causedBy: prevKey, in: project.id)
            let at = start.addingTimeInterval(Double(i) * 101)
            let item = entry(thread: key, label: "t\(i) · Try \(i)", outcome: "Attempt \(i) distinct", at: at)
            lastResult = ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at)
            prevKey = key
            if i < 10 { XCTAssertNil(lastResult, "serial depth \(i) should pass") }
        }
        guard case .freshThreadLoop(let depth)? = lastResult else {
            return XCTFail("Expected freshThreadLoop, got \(String(describing: lastResult))")
        }
        XCTAssertEqual(depth, 10)

        // 2. A known user-started root (no recorded depth) contributes depth 0 even after depth 9 ran in the same project.
        ProjectInbox.personWrote(in: project.id)
        var chainKey = UUID()
        for i in 1...9 {
            let next = UUID()
            ProjectInbox.noteAutonomousThreadStarted(next, causedBy: chainKey, in: project.id)
            let at = start.addingTimeInterval(1_000 + Double(i) * 10)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([entry(thread: next, label: "c\(i)", outcome: "Step \(i)", at: at)],
                                                             in: project.id, now: at))
            chainKey = next
        }
        let userRoot = UUID()
        let childOfUserRoot = UUID()
        ProjectInbox.noteAutonomousThreadStarted(childOfUserRoot, causedBy: userRoot, in: project.id)
        XCTAssertNil(ProjectInbox.checkAndRecordDelivery(
            [entry(thread: childOfUserRoot, label: "root-child", outcome: "Fresh start", at: start.addingTimeInterval(1_200))],
            in: project.id, now: start.addingTimeInterval(1_200)
        ))

        // 3. Same-batch identical success summaries from 6+ depth-1 siblings NEVER falsely trip.
        ProjectInbox.personWrote(in: project.id)
        let sameBatchTime = start.addingTimeInterval(1_500)
        let sameBatch = (1...8).map { i -> ProjectInbox.NoteEntry in
            let key = UUID()
            ProjectInbox.noteAutonomousThreadStarted(key, in: project.id)
            return entry(thread: key, label: "s\(i) · Check \(i)", outcome: "Checks passed", at: sameBatchTime)
        }
        XCTAssertNil(ProjectInbox.checkAndRecordDelivery(sameBatch, in: project.id, now: sameBatchTime))

        // 4. Staggered parallel fan-out: 25 independent siblings finishing 45s apart with identical success summaries NEVER trip.
        ProjectInbox.personWrote(in: project.id)
        let siblingKeys = (1...25).map { _ in UUID() }
        for key in siblingKeys {
            ProjectInbox.noteAutonomousThreadStarted(key, in: project.id)
        }
        for (idx, key) in siblingKeys.enumerated() {
            let at = start.addingTimeInterval(2_000 + Double(idx) * 45)
            let item = entry(thread: key, label: "t\(idx + 1) · Check \(idx + 1)", outcome: "Checks passed", at: at)
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at), "sibling \(idx + 1) should pass")
        }

        // 5. Cross-thread identical errors (isProblem: true) DO trip at 6 consecutive matches.
        ProjectInbox.personWrote(in: project.id)
        var repeatResult: ProjectLoopFuse.Reason?
        for i in 1...6 {
            let key = UUID()
            let at = start.addingTimeInterval(5_000 + Double(i) * 30)
            let line = ProjectInbox.noteLine(thread: "t\(i) · Same", agent: "Codex", what: "failed", waits: false, outcome: "Identical failure")
            let item = ProjectInbox.NoteEntry(text: line, threadKey: key, isFromThread: true, isProblem: true, at: at, outcome: "Identical failure")
            repeatResult = ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: at)
            if i < 6 { XCTAssertNil(repeatResult) }
        }
        guard case .repeatedOutcome(let label, let repeatCount)? = repeatResult else {
            return XCTFail("Expected cross-thread repeatedOutcome, got \(String(describing: repeatResult))")
        }
        XCTAssertEqual(label, "Threads in this project")
        XCTAssertEqual(repeatCount, 6)
    }

    /// Finding 3: Rapid pair trips latch until the person writes (never expiring past 5 min),
    /// and a second pair tripping the same rule is not silenced by project-wide deduplication.
    func testPairTripLatchesPastWindowExpiryAndNotifiesPerPair() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = makeChat(number: 1, title: "A")
        let t2 = makeChat(number: 2, title: "B")
        let t3 = makeChat(number: 3, title: "C")
        let t4 = makeChat(number: 4, title: "D")
        ProjectMessageGuard.perMinute = 100

        func trip(_ a: AgentPaneChat, _ b: AgentPaneChat) -> ProjectLoopFuse.Reason? {
            for i in 1...9 {
                let at = start.addingTimeInterval(Double(i) * 15)
                let from = i.isMultiple(of: 2) ? b : a
                let to = i.isMultiple(of: 2) ? a : b
                XCTAssertEqual(ProjectMessageGuard.check(from: from, to: to.projectKey, text: "msg \(i)", project: project.id, now: at), .ok)
                ProjectMessageGuard.record(from: from, to: to.projectKey, text: "msg \(i)", project: project.id, now: at)
            }
            let verdict = ProjectMessageGuard.check(from: b, to: a.projectKey, text: "msg 10", project: project.id,
                                                    now: start.addingTimeInterval(150))
            if case .tripped(let reason) = verdict { return reason }
            return nil
        }

        let reason1 = trip(t1, t2)
        XCTAssertNotNil(reason1)
        // Hours later, with the 5-minute window fully expired, the pair remains latched until person writes.
        let hoursLater = start.addingTimeInterval(7_200)
        XCTAssertEqual(ProjectMessageGuard.check(from: t1, to: t2.projectKey, text: "retry after 2h", project: project.id, now: hoursLater),
                       .tripped(reason1!))
        XCTAssertNotNil(ProjectMessageGuard.trippedPairReason(between: t1.projectKey, and: t2.projectKey, in: project.id))

        // Notifications are deduplicated per pair, not across the entire project.
        let reason2 = trip(t3, t4)
        XCTAssertNotNil(reason2)
        ProjectInbox.noteMessageFuseTripped(reason1!, pair: [t1.projectKey, t2.projectKey], in: project.id)
        ProjectInbox.noteMessageFuseTripped(reason1!, pair: [t1.projectKey, t2.projectKey], in: project.id) // duplicate same pair
        ProjectInbox.noteMessageFuseTripped(reason2!, pair: [t3.projectKey, t4.projectKey], in: project.id) // distinct pair
        XCTAssertEqual(recording.notes.count, 2, "each tripped pair must notify once")

        // Person writing unlatches both pairs and clears both notifications.
        ProjectMessageGuard.personWrote(in: project.id)
        XCTAssertNil(ProjectMessageGuard.trippedPairReason(between: t1.projectKey, and: t2.projectKey, in: project.id))
        XCTAssertNil(ProjectMessageGuard.trippedPairReason(between: t3.projectKey, and: t4.projectKey, in: project.id))
        XCTAssertEqual(ProjectMessageGuard.check(from: t1, to: t2.projectKey, text: "after reply", project: project.id, now: hoursLater), .ok)
        XCTAssertTrue(recording.currentNotes.isEmpty)
    }

    /// Finding 4: Deterministically verifies queued-send revalidation via `onQueueEnteredForTests`,
    /// carrier failure/retry through `ProjectInbox.noteMessageFuseTripped`, and cancellation when a latched pair is deleted.
    func testQueuedPhoneAlertRevalidatesTripAndTracksFailure() async {
        let prevCarrier = RemoteHostAlerts.shared.carrier
        let prevSharing = RemoteHost.shared.isSharing
        let prevDevices = RemoteHost.shared.devices
        let prevAgents = AereSettings.shared.agentsEnabled
        let prevVisible = ProjectInbox.phoneTargetIsVisibleForTests
        let prevTarget = ProjectInbox.phoneAlertTargetForTests
        @MainActor final class StubCarrier: RemoteAlertCarrier {
            var sendResults: [Bool] = []
            var sentCount = 0
            func account() async -> Result<String, RemoteAlertProblem> { .success("acct") }
            func send(_ post: RemoteAlertPost, id: String) async -> Bool {
                sentCount += 1
                return sendResults.isEmpty ? false : sendResults.removeFirst()
            }
            func withdraw(_ ids: [String]) async -> Bool { true }
            func withdrawAll(startingWith prefix: String) async {}
        }
        let stub = StubCarrier()
        RemoteHostAlerts.shared.carrier = stub
        RemoteHost.shared.setSharing(true)
        AereSettings.shared.setAgentsEnabled(true)
        RemoteHostAlerts.shared.setIdentityForTests(RemoteIdentity())
        RemoteHost.shared.setDevices([RemoteAllowedDevice(id: "phone-1", name: "iPhone", allowedAt: Date(),
                                                          kind: RemoteDeviceKind.phone.rawValue, alerts: true)])
        let coordinator = makeChat(number: 0, title: "Coord", isCoordinator: true)
        coordinator.say("Started")
        let t1 = makeChat(number: 1, title: "PairA")
        let t2 = makeChat(number: 2, title: "PairB")
        ProjectInbox.phoneRetryDelay = .milliseconds(10)
        ProjectInbox.phoneTargetIsVisibleForTests = { _ in true }
        ProjectInbox.phoneAlertTargetForTests = coordinator
        ProjectMessageGuard.perMinute = 100
        defer {
            RemoteHostAlerts.shared.carrier = prevCarrier
            RemoteHostAlerts.shared.setIdentityForTests(nil)
            RemoteHostAlerts.shared.onQueueEnteredForTests = nil
            RemoteHost.shared.setSharing(prevSharing)
            RemoteHost.shared.setDevices(prevDevices)
            AereSettings.shared.setAgentsEnabled(prevAgents)
            RemoteHostAlerts.shared.resetForTests()
            ProjectInbox.phoneTargetIsVisibleForTests = prevVisible
            ProjectInbox.phoneAlertTargetForTests = prevTarget
        }

        func latchPair(_ a: AgentPaneChat, _ b: AgentPaneChat) -> ProjectLoopFuse.Reason {
            let base = Date(timeIntervalSince1970: 1_700_000_000)
            for i in 1...9 {
                let from = i.isMultiple(of: 2) ? b : a
                let to = i.isMultiple(of: 2) ? a : b
                ProjectMessageGuard.record(from: from, to: to.projectKey, text: "m\(i)", project: project.id, now: base.addingTimeInterval(Double(i)))
            }
            guard case .tripped(let reason) = ProjectMessageGuard.check(from: b, to: a.projectKey, text: "m10",
                                                                         project: project.id, now: base.addingTimeInterval(10)) else {
                fatalError("Expected pair to latch")
            }
            return reason
        }

        // 1. Real latched pair fails first send, retries once, succeeds, and releases its completed task handle.
        stub.sendResults = [false, true]
        let retryReason = latchPair(t1, t2)
        ProjectInbox.noteMessageFuseTripped(retryReason, pair: [t1.projectKey, t2.projectKey], in: project.id)
        let retriedOK = await waitUntil(timeout: 2) { ProjectInbox.lastLoopPhoneDelivered[self.project.id] == true }
        guard retriedOK else { return XCTFail("Expected phone alert retry to succeed") }
        XCTAssertEqual(stub.sentCount, 2, "must retry once after initial failure")
        let afterRetry = await waitUntil(timeout: 1) { ProjectInbox.trackedAlertCountsForTests(in: self.project.id).tasks == 0 }
        guard afterRetry else { return XCTFail("Expected completed task handle to remove itself") }

        // 2. Bounded queue-entry wait + latch that remembers an early release: delete latched pair while its phone alert waits.
        @MainActor final class QueueGate {
            private var isOpen = false
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func wait() async {
                guard !isOpen else { return }
                await withCheckedContinuation { waiters.append($0) }
            }
            func open() {
                guard !isOpen else { return }
                isOpen = true
                let pending = waiters
                waiters.removeAll()
                pending.forEach { $0.resume() }
            }
        }
        ProjectMessageGuard.personWrote(in: project.id)
        stub.sentCount = 0
        stub.sendResults = [true]
        let gateState = QueueGate()
        defer { gateState.open() }
        var enteredQueue = false
        RemoteHostAlerts.shared.onQueueEnteredForTests = { enteredQueue = true }
        let gate = Task<Void, Never> { await gateState.wait() }
        RemoteHostAlerts.shared.enqueueWorkForTests(gate)
        let deleteReason = latchPair(t1, t2)
        ProjectInbox.noteMessageFuseTripped(deleteReason, pair: [t1.projectKey, t2.projectKey], in: project.id)
        let didEnterQueue = await waitUntil(timeout: 2) { enteredQueue }
        guard didEnterQueue else {
            gateState.open()
            await RemoteHostAlerts.shared.settled()
            return XCTFail("Expected phone alert task to enter the RemoteHostAlerts queue")
        }
        ProjectInbox.forget(thread: t1.projectKey, label: "t1", in: project.id)
        gateState.open()
        await RemoteHostAlerts.shared.settled()
        let afterDelete = ProjectInbox.trackedAlertCountsForTests(in: project.id)
        XCTAssertEqual(afterDelete.tripKeys, 0)
        XCTAssertEqual(afterDelete.noteIDs, 0)
        XCTAssertEqual(afterDelete.tasks, 0)
        XCTAssertEqual(stub.sentCount, 0, "queued phone alert must be skipped after latched pair is deleted")
    }

    /// Finding 5: Inactive history entries are bounded and permanent thread/project deletion clears all fuse & guard state.
    func testBoundedHistoryAndDeletionCleanup() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        ProjectInbox.maxTrackedThreads = 10
        ProjectMessageGuard.maxTrackedPairs = 10
        ProjectMessageGuard.perMinute = 100

        // Overflow inactive threads past maxTrackedThreads.
        for i in 0..<25 {
            let key = UUID()
            ProjectInbox.noteAutonomousThreadStarted(key, in: project.id)
            let item = entry(thread: key, label: "t\(i)", outcome: "Result \(i)", at: start.addingTimeInterval(Double(i) * 100))
            _ = ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: start.addingTimeInterval(Double(i) * 100))
            let a = makeChat(number: i * 2 + 1, title: "A\(i)")
            let b = makeChat(number: i * 2 + 2, title: "B\(i)")
            ProjectMessageGuard.record(from: a, to: b.projectKey, text: "hi \(i)", project: project.id, now: start.addingTimeInterval(Double(i) * 100))
        }
        let counts = ProjectInbox.trackedFuseCountsForTests(in: project.id)
        XCTAssertLessThanOrEqual(counts.threadLastSeen, 10)
        XCTAssertLessThanOrEqual(counts.threadStreaks, 10)
        let guardCounts = ProjectMessageGuard.trackedCountsForTests(in: project.id)
        XCTAssertLessThanOrEqual(guardCounts.directed, 10)

        // Permanent thread deletion clears thread entries in both inbox and message guard.
        let victim = makeChat(number: 99, title: "Victim")
        let peer = makeChat(number: 100, title: "Peer")
        ProjectInbox.noteAutonomousThreadStarted(victim.projectKey, in: project.id)
        ProjectMessageGuard.record(from: victim, to: peer.projectKey, text: "ping", project: project.id, now: start.addingTimeInterval(5_000))
        ProjectInbox.forget(thread: victim.projectKey, label: "t99", in: project.id)
        XCTAssertEqual(ProjectMessageGuard.pairBounceCount(between: victim.projectKey, and: peer.projectKey, in: project.id, now: start.addingTimeInterval(5_000)), 0)

        // Project deletion clears all guard maps for that project.
        ProjectInbox.forget(project.id)
        let afterProjectDelete = ProjectMessageGuard.trackedCountsForTests(in: project.id)
        XCTAssertEqual(afterProjectDelete.pairBounces, 0)
        XCTAssertEqual(afterProjectDelete.messageStreaks, 0)
        XCTAssertEqual(afterProjectDelete.trippedPairs, 0)
        XCTAssertEqual(afterProjectDelete.directed, 0)
    }

    /// Finding 6: Staged `evaluateDelivery` does not commit history when the caller does not finish sending.
    func testStagedEvaluationDoesNotAdvanceOnFailedDelivery() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let thread = makeChat(number: 7, title: "Retry")
        let item = entry(thread: thread.projectKey, label: "t7 · Retry", outcome: "Same update", at: start)

        // Evaluate 10 times without committing: must never advance the streak or trip.
        for _ in 0..<10 {
            guard case .allow = ProjectInbox.evaluateDelivery([item], in: project.id, now: start) else {
                return XCTFail("Uncommitted evaluation must not advance fuse state")
            }
        }
        XCTAssertNil(ProjectInbox.trippedFuse(in: project.id))
        let afterUncommitted = ProjectInbox.trackedFuseCountsForTests(in: project.id)
        XCTAssertEqual(afterUncommitted.threadUpdates, 0)
        XCTAssertEqual(afterUncommitted.threadStreaks, 0)

        // Actual threshold trips still commit immediately.
        for i in 0..<5 {
            XCTAssertNil(ProjectInbox.checkAndRecordDelivery([item], in: project.id, now: start.addingTimeInterval(Double(i))))
        }
        guard case .tripped(.repeatedOutcome) = ProjectInbox.evaluateDelivery([item], in: project.id, now: start.addingTimeInterval(5)) else {
            return XCTFail("Expected threshold trip to commit immediately")
        }
        XCTAssertNotNil(ProjectInbox.trippedFuse(in: project.id))
    }
}
