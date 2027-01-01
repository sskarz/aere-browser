@testable import AereAgentKit
import Foundation
import XCTest

/// (a19 Option A) Unit tests for the shared `CoordinatorRelay` grouping & state machine.
final class CoordinatorRelayUnitTests: XCTestCase {
    private enum Entry {
        case handoff([CoordinatorRelay.Handoff])
        case human(String)
        case assistant(String)
        case transparent
    }

    private let t1 = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let t2 = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private let t3 = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    private let t4 = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    private let t5 = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!
    private let otherT1 = UUID(uuidString: "00000000-0000-0000-0000-000000000099")!

    private func handoff(
        _ id: Int,
        _ dir: CoordinatorRelay.Direction,
        thread: UUID? = nil,
        projectScope: String? = "projA",
        label: String,
        title: String,
        verb: String = "",
        detail: String = "",
        meta: String = "",
        foldedReplies: [String] = [],
        foldedSteps: [String] = [],
        outcome: CoordinatorRelay.ThreadStatus = .done
    ) -> CoordinatorRelay.Handoff {
        CoordinatorRelay.Handoff(
            id: id,
            direction: dir,
            threadID: thread,
            projectScope: projectScope,
            label: label,
            title: title,
            verb: verb,
            detail: detail,
            meta: meta,
            foldedReplies: foldedReplies,
            foldedSteps: foldedSteps,
            outcomeStatus: outcome
        )
    }

    private func segment(
        _ entries: [Entry],
        minimumRun: Int = CoordinatorRelay.defaultMinimumRun,
        status: [UUID: CoordinatorRelay.ThreadStatus] = [:],
        isCoordinatorActive: Bool = false
    ) -> [CoordinatorRelay.Segment] {
        CoordinatorRelay.segment(
            entries,
            minimumRun: minimumRun,
            handoffs: { entry in
                if case .handoff(let items) = entry { return items }
                return []
            },
            isTransparent: { entry in
                if case .transparent = entry { return true }
                return false
            },
            resolveStatus: { h in h.threadID.flatMap { status[$0] } ?? .done },
            isCoordinatorActive: isCoordinatorActive
        )
    }

    func testSingleIsolatedHandoffStaysUncollapsedByDefault() {
        let entries: [Entry] = [
            .human("Check PR 552"),
            .handoff([handoff(1, .outgoing, thread: t1, label: "t1", title: "PR 552", verb: "Asked")]),
            .assistant("Working on it."),
        ]
        let result = segment(entries)
        XCTAssertEqual(result, [.single(index: 0), .single(index: 1), .single(index: 2)])
    }

    func testSinglePreFoldedRowWithMultipleLogicalHandoffsCollapsesAndKeepsOrder() {
        let mergedStart: Entry = .handoff([
            handoff(1, .outgoing, thread: t1, label: "t1", title: "PR 552", verb: "Started"),
            handoff(2, .outgoing, thread: t2, label: "t2", title: "a14 Phase 2", verb: "Started"),
        ])
        let result = segment([.human("Go"), mergedStart, .assistant("On it.")])
        XCTAssertEqual(result.count, 3)
        guard case .run(let indices, let run) = result[1] else {
            return XCTFail("Expected single pre-folded row with 2 logical handoffs to collapse")
        }
        XCTAssertEqual(indices, [1])
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(run.threadCount, 2)
        XCTAssertEqual(run.handoffs.map(\.id), [1, 2])
    }

    func testRepeatedReportsForOneThreadKeepEveryEventInOrder() {
        let entries: [Entry] = [
            .handoff([handoff(1, .incoming, thread: t1, label: "t1", title: "Build", detail: "First pass")]),
            .handoff([handoff(2, .incoming, thread: t1, label: "t1", title: "Build", detail: "Final pass")]),
        ]
        let result = segment(entries)
        guard case .run(_, let run) = result[0] else { return XCTFail("Expected run") }
        XCTAssertEqual(run.threadCount, 1)
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(run.groups[0].handoffs.map(\.detail), ["First pass", "Final pass"])
        XCTAssertEqual(run.timeline.map(\.id), [2, 1])
    }

    func testConsecutiveRunCollapsesAndMatchesA19ElevenRowScenario() {
        let eleven: [Entry] = [
            .human("Keep PR 552, a14 Phase 2, and canvas pinch-zoom moving."),
            .assistant("On it — coordinating 5 threads."),
            .handoff([handoff(1, .incoming, thread: t4, label: "t4", title: "Artifact canvas", verb: "Caught up on", meta: "1 step, 2 replies")]),
            .handoff([handoff(2, .outgoing, thread: t3, label: "t3", title: "Replace 2x-threads", verb: "Asked")]),
            .handoff([handoff(3, .incoming, thread: t5, label: "t5", title: "Handoff leftovers", meta: "3 steps, reply")]),
            .handoff([handoff(4, .outgoing, thread: t2, label: "t2", title: "a14 Phase 2", verb: "Asked")]),
            .handoff([handoff(5, .incoming, thread: t3, label: "t3", title: "Replace 2x-threads", meta: "1 step, reply")]),
            .handoff([handoff(6, .outgoing, thread: t1, label: "t1", title: "PR 552", verb: "Asked")]),
            .handoff([handoff(7, .incoming, thread: t1, label: "t1", title: "PR 552", meta: "1 step, reply")]),
            .handoff([handoff(8, .outgoing, thread: t3, label: "t3", title: "Replace 2x-threads", verb: "Asked")]),
            .handoff([handoff(9, .incoming, thread: t3, label: "t3", title: "Replace 2x-threads", meta: "1 step, reply")]),
            .handoff([handoff(10, .outgoing, thread: t1, label: "t1", title: "PR 552", verb: "Asked")]),
            .handoff([handoff(11, .incoming, thread: t4, label: "t4", title: "Artifact canvas")]),
        ]

        let liveSegments = segment(eleven, status: [t1: .running, t2: .running])
        guard case .run(let liveIndices, let liveRun) = liveSegments[2] else {
            return XCTFail("Expected trailing relay run")
        }
        XCTAssertEqual(liveIndices, Array(2...12))
        XCTAssertTrue(liveRun.isLive)
        XCTAssertEqual(liveRun.threadCount, 5)
        XCTAssertEqual(liveRun.handoffCount, 11)
        XCTAssertEqual(liveRun.activeThreadCount, 2)
        XCTAssertEqual(liveRun.groups.prefix(2).map(\.threadID), [t1, t2])
        XCTAssertEqual(liveRun.timeline.map(\.id), Array((1...11).reversed()))
        XCTAssertEqual(liveRun.countLabel, "2 threads")
        XCTAssertEqual(liveRun.rowTitle, "Working \u{00B7} 2 threads")

        // Active-to-settled transition with identical entries.
        let settledSegments = segment(eleven, status: [:])
        guard case .run(_, let settledRun) = settledSegments[2] else {
            return XCTFail("Expected trailing settled relay run")
        }
        XCTAssertFalse(settledRun.isLive)
        XCTAssertEqual(settledRun.activeThreadCount, 0)
        XCTAssertEqual(settledRun.headline, "11 handoffs")
        XCTAssertEqual(settledRun.countLabel, "5 threads")
        XCTAssertEqual(settledRun.rowTitle, "11 handoffs \u{00B7} 5 threads")
        XCTAssertTrue(settledRun.groups.allSatisfy { $0.status == .done })
    }

    func testHistoricalCapsuleDoesNotPulseForLaterIsolatedSingleRestart() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: t1, label: "t1", title: "Build", verb: "Asked")]),
            .handoff([handoff(2, .incoming, thread: t1, label: "t1", title: "Build")]),
            .human("Run it again."),
            .handoff([handoff(3, .outgoing, thread: t1, label: "t1", title: "Build", verb: "Asked")]),
        ]
        let result = segment(entries, status: [t1: .running])
        guard case .run(_, let older) = result[0] else {
            return XCTFail("Expected historical capsule")
        }
        XCTAssertFalse(older.isLive, "historical capsule must not light up for a later isolated single handoff")
        XCTAssertEqual(result[2], .single(index: 3))
    }

    func testResolvedFailureAndStuckScopeToLatestReferenceOnly() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: t1, label: "t1", title: "Deploy", verb: "Asked")]),
            .handoff([handoff(2, .outgoing, thread: t2, label: "t2", title: "Auth", verb: "Asked")]),
            .human("Try t1 again."),
            .handoff([handoff(3, .outgoing, thread: t1, label: "t1", title: "Deploy", verb: "Asked")]),
        ]
        let result = segment(entries, status: [t1: .failed, t2: .stuck])
        guard case .run(_, let older) = result[0] else { return XCTFail("Expected run") }
        XCTAssertFalse(older.isLive)
        XCTAssertEqual(older.groups.first(where: { $0.threadID == t1 })?.status, .done,
                       "current .failed must not leak into historical capsule when a newer event references t1")
        XCTAssertEqual(older.groups.first(where: { $0.threadID == t2 })?.status, .stuck,
                       "t2's latest reference is still inside this capsule")
    }

    func testUnresolvedLabelMergesWithinProjectScopeAndBackfillsTimelineUUID() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: nil, projectScope: "projA", label: "t1", title: "", verb: "Asked")]),
            .handoff([handoff(2, .incoming, thread: t1, projectScope: "projA", label: "t1", title: "Main work")]),
            .handoff([handoff(3, .outgoing, thread: otherT1, projectScope: "projB", label: "t1", title: "Other project", verb: "Wrote to")]),
        ]
        let result = segment(entries, status: [t1: .running])
        guard case .run(_, let run) = result[0] else { return XCTFail("Expected run") }
        XCTAssertEqual(run.threadCount, 2, "unresolved t1 merges with projA t1, while projB t1 stays distinct")
        let projAGroup = run.groups.first(where: { $0.threadID == t1 })
        XCTAssertEqual(projAGroup?.count, 2)
        XCTAssertEqual(projAGroup?.status, .running)
        // Timeline item for originally UUID-less handoff 1 now carries unambiguous resolved UUID.
        XCTAssertEqual(run.timeline.first(where: { $0.id == 1 })?.threadID, t1)
        let projBGroup = run.groups.first(where: { $0.threadID == otherT1 })
        XCTAssertEqual(projBGroup?.count, 1)
    }

    func testStableHandoffIDAndRemoteCrossProjectStatusLookup() {
        let a = CoordinatorRelay.stableHandoffID(entryID: 42, offset: 0)
        let b = CoordinatorRelay.stableHandoffID(entryID: 42, offset: 1)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a, CoordinatorRelay.stableHandoffID(entryID: 42, offset: 0))
        XCTAssertLessThan(a, CoordinatorRelay.stableHandoffID(entryID: 43, offset: 0))

        var coord = RemoteThread(id: t1, label: nil, title: "Other Coordinator", agent: "codex", agentName: "Codex", group: "working")
        var otherThread = RemoteThread(id: otherT1, label: "t1", title: "Cross-project task", agent: "claude", agentName: "Claude", group: "needsYou")
        let p2 = RemoteProject(id: UUID(), name: "Other", coordinator: coord, threads: [otherThread], isMuted: false)
        XCTAssertEqual(CoordinatorRelay.threadStatus(for: t1, in: [p2]), .running)
        XCTAssertEqual(CoordinatorRelay.threadStatus(for: otherT1, in: [p2]), .needsYou)
        XCTAssertEqual(CoordinatorRelay.threadStatus(for: t2, in: [p2]), .done)
        coord.group = "idle"
        otherThread.group = "idle"
        let settledP2 = RemoteProject(id: p2.id, name: "Other", coordinator: coord, threads: [otherThread], isMuted: false)
        XCTAssertEqual(CoordinatorRelay.threadStatus(for: t1, in: [settledP2]), .done)
    }

    func testHumanAndVisibleCoordinatorMessagesBreakRuns() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: t1, label: "t1", title: "One", verb: "Started")]),
            .handoff([handoff(2, .outgoing, thread: t2, label: "t2", title: "Two", verb: "Started")]),
            .human("Pause and check tests first."),
            .handoff([handoff(3, .incoming, thread: t1, label: "t1", title: "One")]),
            .assistant("One is done."),
            .handoff([handoff(4, .incoming, thread: t2, label: "t2", title: "Two")]),
            .handoff([handoff(5, .incoming, thread: t3, label: "t3", title: "Three")]),
        ]
        let result = segment(entries)
        XCTAssertEqual(result.count, 5)
        XCTAssertEqual(result[1], .single(index: 2))
        XCTAssertEqual(result[2], .single(index: 3))
        XCTAssertEqual(result[3], .single(index: 4))
    }

    func testTransparentItemsPassThroughWithoutSplittingRunOrDroppingIndices() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: t1, label: "t1", title: "One", verb: "Asked")]),
            .transparent,
            .handoff([handoff(2, .incoming, thread: t1, label: "t1", title: "One")]),
            .transparent,
            .assistant("Done"),
        ]
        let result = segment(entries)
        XCTAssertEqual(result.count, 4)
        guard case .run(let indices, let run) = result[0] else {
            return XCTFail("Expected merged run across transparent item")
        }
        XCTAssertEqual(indices, [0, 2])
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(result[1], .single(index: 1))
        XCTAssertEqual(result[2], .single(index: 3))
        XCTAssertEqual(result[3], .single(index: 4))
    }

    func testSpokenSummaryIncludesDirectionStatusAndFullDetails() {
        let longText = String(repeating: "Detailed report sentence. ", count: 15) + "FINAL_MARKER"
        let item = handoff(
            1,
            .incoming,
            thread: t1,
            label: "t1",
            title: "Audit",
            detail: longText,
            foldedReplies: ["Full folded reply text."],
            foldedSteps: ["Read file.swift", "Run checks"]
        )
        XCTAssertTrue(item.detail.hasSuffix("FINAL_MARKER"))
        XCTAssertTrue(item.hasExpandableContent)
        XCTAssertTrue(item.spokenSummary.contains("received from"))
        XCTAssertTrue(item.spokenSummary.contains("t1"))
        XCTAssertTrue(item.spokenSummary.contains("FINAL_MARKER"))
    }
}
