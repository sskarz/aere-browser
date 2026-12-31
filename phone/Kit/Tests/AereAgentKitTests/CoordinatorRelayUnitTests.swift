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

    private func handoff(
        _ id: Int,
        _ dir: CoordinatorRelay.Direction,
        thread: UUID? = nil,
        label: String,
        title: String,
        verb: String = "",
        detail: String = "",
        meta: String = "",
        outcome: CoordinatorRelay.ThreadStatus = .done
    ) -> CoordinatorRelay.Handoff {
        CoordinatorRelay.Handoff(
            id: id,
            direction: dir,
            threadID: thread,
            label: label,
            title: title,
            verb: verb,
            detail: detail,
            meta: meta,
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

        // Live state: t1 & t2 running.
        let liveSegments = segment(eleven, status: [t1: .running, t2: .running])
        XCTAssertEqual(liveSegments.count, 3)
        guard case .run(let liveIndices, let liveRun) = liveSegments[2] else {
            return XCTFail("Expected trailing relay run")
        }
        XCTAssertEqual(liveIndices, Array(2...12))
        XCTAssertTrue(liveRun.isLive)
        XCTAssertTrue(liveRun.isTrailing)
        XCTAssertEqual(liveRun.threadCount, 5)
        XCTAssertEqual(liveRun.handoffCount, 11)
        XCTAssertEqual(liveRun.activeThreadCount, 2)
        XCTAssertEqual(liveRun.headline, "Coordinating 5 threads")
        XCTAssertEqual(liveRun.countLabel, "11 handoffs")
        XCTAssertEqual(liveRun.latestSubtitle, "\u{21B1} Artifact canvas")
        XCTAssertEqual(liveRun.drawerTitle, "5 threads \u{00B7} 11 handoffs")
        XCTAssertEqual(liveRun.statusDots.count, 5)

        // By thread: active threads sorted first (t1 more recent than t2).
        XCTAssertEqual(liveRun.groups.prefix(2).map(\.threadID), [t1, t2])
        XCTAssertEqual(liveRun.groups.prefix(2).map(\.status), [.running, .running])
        XCTAssertEqual(liveRun.groups.first(where: { $0.threadID == t3 })?.count, 4)
        XCTAssertEqual(liveRun.groups.first(where: { $0.threadID == t3 })?.countBadge, "4\u{00D7}")
        XCTAssertEqual(liveRun.groups.first(where: { $0.threadID == t1 })?.count, 3)

        // Timeline: reverse chronological (newest first).
        XCTAssertEqual(liveRun.timeline.map(\.id), Array((1...11).reversed()))

        // Settled state: all threads done.
        let settledSegments = segment(eleven, status: [:])
        guard case .run(_, let settledRun) = settledSegments[2] else {
            return XCTFail("Expected trailing settled relay run")
        }
        XCTAssertFalse(settledRun.isLive)
        XCTAssertEqual(settledRun.activeThreadCount, 0)
        XCTAssertEqual(settledRun.headline, "11 thread handoffs")
        XCTAssertEqual(settledRun.countLabel, "5 threads")
        XCTAssertEqual(settledRun.groups.first?.threadID, t4, "most recent handoff first when settled")
        XCTAssertTrue(settledRun.groups.allSatisfy { $0.status == .done })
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
        if case .run(let first, _) = result[0] {
            XCTAssertEqual(first, [0, 1])
        } else {
            XCTFail("Expected first run")
        }
        XCTAssertEqual(result[1], .single(index: 2))
        XCTAssertEqual(result[2], .single(index: 3), "isolated single handoff stays uncollapsed")
        XCTAssertEqual(result[3], .single(index: 4))
        if case .run(let second, _) = result[4] {
            XCTAssertEqual(second, [5, 6])
        } else {
            XCTFail("Expected second run")
        }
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
        XCTAssertEqual(result[1], .single(index: 1), "inside transparent index preserved")
        XCTAssertEqual(result[2], .single(index: 3), "trailing transparent index preserved")
        XCTAssertEqual(result[3], .single(index: 4))
    }

    func testHistoricalRunDoesNotPulseWhenSameThreadRestartsInNewerRun() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: t1, label: "t1", title: "Build", verb: "Asked")]),
            .handoff([handoff(2, .incoming, thread: t1, label: "t1", title: "Build")]),
            .assistant("First pass complete."),
            .handoff([handoff(3, .outgoing, thread: t1, label: "t1", title: "Build", verb: "Asked")]),
            .handoff([handoff(4, .outgoing, thread: t2, label: "t2", title: "Review", verb: "Asked")]),
        ]
        let result = segment(entries, status: [t1: .running])
        guard case .run(_, let older) = result[0], case .run(_, let newer) = result[2] else {
            return XCTFail("Expected two runs")
        }
        XCTAssertFalse(older.isLive, "older historical run must stay settled")
        XCTAssertTrue(newer.isLive, "latest run referencing active thread stays live")
        XCTAssertEqual(newer.activeThreadCount, 1)
    }

    func testFailedStuckAndNeedsYouStatusesAndSpokenSummary() {
        let entries: [Entry] = [
            .handoff([handoff(1, .incoming, thread: t1, label: "t1", title: "Deploy", detail: "Exit code 1", outcome: .failed)]),
            .handoff([handoff(2, .incoming, thread: t2, label: "t2", title: "Auth", detail: "Waiting for key", outcome: .stuck)]),
            .handoff([handoff(3, .incoming, thread: t3, label: "t3", title: "UI", detail: "Pick color")]),
        ]
        let result = segment(entries, status: [t3: .needsYou])
        guard case .run(_, let run) = result[0] else {
            return XCTFail("Expected run")
        }
        XCTAssertTrue(run.isLive)
        XCTAssertTrue(run.needsYou)
        XCTAssertTrue(run.hasProblem)
        XCTAssertEqual(run.groups.map(\.threadID), [t3, t1, t2], "needsYou first, then failed, then stuck")
        XCTAssertTrue(run.spokenSummary.contains("needs you"))
        XCTAssertTrue(run.spokenSummary.contains("has an issue"))
    }

    func testRemoteGroupMapping() {
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: "working"), .running)
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: "starting"), .running)
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: "waiting"), .running)
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: "needsYou"), .needsYou)
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: "review"), .done)
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: "idle"), .done)
        XCTAssertEqual(CoordinatorRelay.ThreadStatus.from(remoteGroup: nil), .done)
    }

    func testSingularPluralAndGroupingByLabelWhenUUIDMissing() {
        let entries: [Entry] = [
            .handoff([handoff(1, .outgoing, thread: nil, label: "t9", title: "", verb: "Asked")]),
            .handoff([handoff(2, .incoming, thread: nil, label: "t9", title: "Late name")]),
        ]
        let result = segment(entries)
        guard case .run(_, let run) = result[0] else {
            return XCTFail("Expected run")
        }
        XCTAssertEqual(run.threadCount, 1, "same t9 label merges into one thread group")
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(run.groups[0].displayName, "Late name", "upgrades empty title when seen later")
        XCTAssertEqual(run.headline, "2 thread handoffs")
        XCTAssertEqual(run.countLabel, "1 thread")
    }
}
