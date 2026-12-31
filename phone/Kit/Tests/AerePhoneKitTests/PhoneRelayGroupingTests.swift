@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// (a19 Option A) Verifies `PhoneChatRow.displayItems(...)` grouping across iPhone and Duo transcripts.
final class PhoneRelayGroupingTests: XCTestCase {
    private static let ids = (0...6).map { UUID(uuidString: "00000000-0000-0000-0000-00000000010\($0)")! }

    private func card(_ id: Int, _ kind: String) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "card", text: "words")
        entry.card = #"{"id":"\#(UUID())","kind":{\#(kind)}}"#
        return entry
    }

    private func started(_ id: Int, _ thread: Int, _ title: String) -> RemoteEntry {
        card(id, #""threadStarted":{"thread":"\#(Self.ids[thread])","label":"t\#(thread)","agent":"codex","title":"\#(title)"}"#)
    }

    private func asked(_ id: Int, _ thread: Int, _ title: String, _ text: String) -> RemoteEntry {
        card(id, #""asked":{"thread":"\#(Self.ids[thread])","name":"t\#(thread) \#u{00B7} \#(title)","text":"\#(text)"}"#)
    }

    private func report(_ id: Int, _ thread: Int, _ title: String, _ text: String = "Done") -> RemoteEntry {
        card(id, #""report":{"thread":"\#(Self.ids[thread])","from":"t\#(thread) \#u{00B7} \#(title)","text":"\#(text)"}"#)
    }

    private func ended(_ id: Int, _ thread: Int, _ title: String, _ how: String, _ text: String = "") -> RemoteEntry {
        card(id, #""ended":{"thread":"\#(Self.ids[thread])","from":"t\#(thread) \#u{00B7} \#(title)","text":"\#(text)","how":"\#(how)"}"#)
    }

    private func said(_ id: Int, _ text: String, from: String? = nil) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "user", text: text)
        entry.from = from
        return entry
    }

    private func answer(_ id: Int, _ text: String = "Done.") -> RemoteEntry {
        RemoteEntry(id: id, kind: "agent", text: text)
    }

    private func steps(_ id: Int, _ count: Int = 2) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "activity")
        entry.activity = RemoteActivity(
            tools: (0..<count).map { RemoteTool(id: "\(id).\($0)", title: "Read file", kind: "read", status: "completed") },
            isRunning: false
        )
        return entry
    }

    private func buildRows(_ entries: [RemoteEntry], inCoordinator: Bool = true) -> [PhoneChatRow] {
        PhoneChatRow.rows(PhoneText.shown(entries), inCoordinator: inCoordinator, isWhole: true) { _ in nil }
    }

    func testConsecutiveCoordinatorNotesCollapseIntoRelayCapsule() {
        let entries = [
            said(0, "Move these forward."),
            steps(1, 2),
            started(2, 1, "PR 552"),
            asked(3, 2, "a14 Phase 2", "Wire pinned bar"),
            report(4, 1, "PR 552", "All checks passed"),
            answer(5, "Wrapped cleanly."),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(
            from: rows,
            inCoordinator: true,
            threadStatus: { $0 == Self.ids[2] ? .running : .done }
        )

        XCTAssertEqual(display.count, 3)
        guard case .relay(let id, let run, let groupedRows, let gap, let attachedSteps) = display[1] else {
            return XCTFail("Expected relay capsule for consecutive handoffs")
        }
        XCTAssertEqual(id, groupedRows.first?.id)
        XCTAssertEqual(gap, rows[1].gap, "preserves top spacing from the lead row")
        XCTAssertEqual(groupedRows.count, 3)
        XCTAssertEqual(attachedSteps.count, 1, "folded steps remain inspectable inside the drawer")
        XCTAssertTrue(run.isLive)
        XCTAssertEqual(run.threadCount, 2)
        XCTAssertEqual(run.handoffCount, 3)
        XCTAssertEqual(run.groups.first?.threadID, Self.ids[2], "active thread sorts first")
        XCTAssertEqual(run.timeline.map(\.entryID), [4, 3, 2])
    }

    func testSingleIsolatedNoteStaysPlainAndNonCoordinatorChatsNeverCollapse() {
        let entries = [
            said(0, "Go"),
            started(1, 1, "Paint"),
            answer(2, "Started."),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true)
        XCTAssertEqual(display.count, 3)
        XCTAssertTrue(display.allSatisfy { if case .row = $0 { true } else { false } })

        // Non-coordinator chat passes through unchanged even with multiple notes.
        let multi = [started(1, 1, "A"), report(2, 2, "B"), report(3, 3, "C")]
        let threadRows = buildRows(multi, inCoordinator: false)
        let threadDisplay = PhoneChatRow.displayItems(from: threadRows, inCoordinator: false)
        XCTAssertEqual(threadDisplay.count, threadRows.count)
        XCTAssertTrue(threadDisplay.allSatisfy { if case .row = $0 { true } else { false } })
    }

    func testInterleavedMessageSplitsCapsulesAndFailureOutcomeSurfaces() {
        let entries = [
            started(1, 1, "Build"),
            ended(2, 1, "Build", "Failed", "Missing dependency"),
            said(3, "Fix that please"),
            asked(4, 2, "Tests", "Re-run suite"),
            report(5, 2, "Tests", "Green"),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true)
        XCTAssertEqual(display.count, 3)

        guard case .relay(_, let first, _, _, _) = display[0],
              case .row(let human) = display[1],
              case .relay(_, let second, _, _, _) = display[2] else {
            return XCTFail("Expected two capsules split by the human message")
        }
        XCTAssertEqual(human.id, 3)
        XCTAssertTrue(first.hasProblem)
        XCTAssertEqual(first.groups.first?.status, .failed)
        XCTAssertFalse(second.isLive)
        XCTAssertEqual(second.headline, "2 thread handoffs")
        XCTAssertEqual(second.countLabel, "1 thread")
    }

    func testCaughtUpWithoutThreadsStillStaysInRun() {
        let entries = [
            report(1, 1, "Docs"),
            said(2, "1 thread update.\nNo details", from: RemoteEntry.threadUpdates),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true)
        XCTAssertEqual(display.count, 1)
        guard case .relay(_, let run, _, _, _) = display[0] else {
            return XCTFail("Expected relay capsule")
        }
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(run.latestSubtitle, "\u{21B1} Caught up on its threads")
    }
}
