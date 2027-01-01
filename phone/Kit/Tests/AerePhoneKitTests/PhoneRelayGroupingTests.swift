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

    private func questionCard(_ id: Int, _ thread: Int) -> RemoteEntry {
        let q = AgentChatQuestion(header: "Color", text: "Pick one", options: [.init(label: "Light"), .init(label: "Dark")], allowsOther: false)
        let qJSON = String(decoding: (try? JSONEncoder().encode(q)) ?? Data(), as: UTF8.self)
        return card(id, #""question":{"thread":"\#(Self.ids[thread])","threadTitle":"t\#(thread) \#u{00B7} UI","question":\#(qJSON)}"#)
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
            tools: (0..<count).map { RemoteTool(id: "\(id).\($0)", title: "Read file \($0)", kind: "read", status: "completed") },
            isRunning: false
        )
        return entry
    }

    private func buildRows(_ entries: [RemoteEntry], inCoordinator: Bool = true) -> [PhoneChatRow] {
        PhoneChatRow.rows(PhoneText.shown(entries), inCoordinator: inCoordinator, isWhole: true) { _ in nil }
    }

    func testLongThreadMessageAndFoldedReplyWithStepsArePreservedUnclipped() {
        let longMessage = String(repeating: "Detailed finding about layout. ", count: 14) + "UNCLIPPED_TAIL"
        var foldNotice = said(3, "1 thread update. t2 still works.\n- t1 (PR 552) finished", from: RemoteEntry.threadUpdates)
        foldNotice.foldsAnswer = true
        let entries = [
            said(0, "Investigate"),
            steps(1, 2),
            report(2, 1, "PR 552", longMessage),
            foldNotice,
            answer(4, "Full folded coordinator reply text."),
            asked(5, 2, "Tests", "Re-run suite"),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        guard case .relay(_, let run, _, _, let attachedSteps, let stepsByEntry) = display[1] else {
            return XCTFail("Expected relay capsule")
        }
        XCTAssertTrue(run.handoffs[0].detail.hasSuffix("UNCLIPPED_TAIL"))
        XCTAssertEqual(run.handoffs[0].foldedReplies, ["Full folded coordinator reply text."])
        XCTAssertFalse(run.handoffs[0].foldedSteps.isEmpty)
        XCTAssertEqual(attachedSteps.count, 2, "activity + folded reply both preserved")
        XCTAssertEqual(stepsByEntry[run.handoffs[0].entryID]?.count, 2)
    }

    func testRepeatedReportsForSameThreadPreserveBothRawEventsAndIDs() {
        let entries = [
            said(0, "Go"),
            report(2, 1, "Build", "First report"),
            report(3, 1, "Build", "Second report"),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        XCTAssertEqual(display.count, 2)
        guard case .relay(_, let run, _, _, _, _) = display[1] else {
            return XCTFail("Expected repeated reports for t1 to collapse into capsule")
        }
        XCTAssertEqual(run.handoffCount, 2, "both repeated reports preserved when rawEntries supplied")
        XCTAssertEqual(run.handoffs.map(\.entryID), [2, 3])
        XCTAssertEqual(run.handoffs.map(\.detail), ["First report", "Second report"])
        XCTAssertEqual(run.timeline.map(\.entryID), [3, 2])
    }

    func testPreFoldedMergedStartRowCollapsesIntoCapsule() {
        let entries = [
            said(0, "Start both"),
            started(1, 1, "One"),
            started(2, 2, "Two"),
        ]
        let rows = buildRows(entries)
        XCTAssertEqual(rows.count, 2, "PhoneChatRow merges consecutive starts into one note row")
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        XCTAssertEqual(display.count, 2)
        guard case .relay(_, let run, _, _, _, _) = display[1] else {
            return XCTFail("Expected pre-folded row with 2 logical handoffs to collapse")
        }
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(run.threadCount, 2)
    }

    func testQuestionCardBetweenTwoRunsRemainsStandaloneAndReachable() {
        let entries = [
            started(1, 1, "One"),
            asked(2, 2, "Two", "Check CSS"),
            questionCard(3, 1),
            report(4, 1, "One", "Done"),
            report(5, 2, "Two", "Done"),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        XCTAssertEqual(display.count, 3)
        guard case .relay = display[0],
              case .row(let qRow) = display[1],
              case .relay = display[2] else {
            return XCTFail("Question card must break relay runs and remain directly reachable")
        }
        XCTAssertEqual(qRow.id, 3)
        guard case .entry(let qEntry, _) = qRow.kind,
              case .question(_, _, let question, _)? = RemoteCard(qEntry)?.kind else {
            return XCTFail("Expected decodable question card between relay runs")
        }
        XCTAssertEqual(question.options.map(\.label), ["Light", "Dark"])
    }

    func testActiveToSettledTransitionAndSingleNonCoordinatorBehavior() {
        let entries = [
            started(1, 1, "PR 552"),
            asked(2, 2, "a14 Phase 2", "Wire pinned bar"),
        ]
        let rows = buildRows(entries)
        let live = PhoneChatRow.displayItems(
            from: rows,
            inCoordinator: true,
            projectScope: "projA",
            threadStatus: { $0 == Self.ids[2] ? .running : .done }
        )
        let settled = PhoneChatRow.displayItems(from: rows, inCoordinator: true, projectScope: "projA")
        guard case .relay(_, let liveRun, _, _, _, _) = live[0],
              case .relay(_, let settledRun, _, _, _, _) = settled[0] else {
            return XCTFail("Expected relay capsules")
        }
        XCTAssertTrue(liveRun.isLive)
        XCTAssertFalse(settledRun.isLive)

        let threadRows = buildRows(entries, inCoordinator: false)
        let threadDisplay = PhoneChatRow.displayItems(from: threadRows, inCoordinator: false)
        XCTAssertTrue(threadDisplay.allSatisfy { if case .row = $0 { true } else { false } })
    }

    func testQuietHandoffRowTitlesForActiveAndSettledRuns() {
        let entries = [
            started(1, 1, "PR 552"),
            asked(2, 2, "a14 Phase 2", "Wire pinned bar"),
        ]
        let rows = buildRows(entries)
        let live = PhoneChatRow.displayItems(
            from: rows,
            inCoordinator: true,
            rawEntries: entries,
            projectScope: "projA",
            threadStatus: { $0 == Self.ids[1] ? .running : .done }
        )
        let settled = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        guard case .relay(_, let liveRun, _, _, _, _) = live.first,
              case .relay(_, let settledRun, _, _, _, _) = settled.first else {
            return XCTFail("Expected relay runs")
        }
        XCTAssertEqual(liveRun.rowTitle, "Working \u{00B7} 1 thread")
        XCTAssertEqual(settledRun.rowTitle, "2 handoffs \u{00B7} 2 threads")
    }

    func testOpenActivityMovedAfterNotesDoesNotTrapOrDropHandoffs() {
        let openAct = steps(2, 1)
        let entries = [
            started(1, 1, "Build"),
            openAct,
            report(3, 2, "Tests", "All green"),
        ]
        // Pass `open: [2]` so `PhoneChatRow.rows` moves the open activity row after the notes.
        let rows = PhoneChatRow.rows(
            PhoneText.shown(entries),
            inCoordinator: true,
            isWhole: true,
            open: [2]
        ) { _ in nil }
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        guard case .relay(_, let run, _, _, _, _) = display.first else {
            return XCTFail("Expected capsule containing start and report without trapping")
        }
        XCTAssertEqual(run.handoffCount, 2)
        XCTAssertEqual(run.handoffs.map(\.entryID), [1, 3])
        XCTAssertTrue(display.contains { if case .row(let row) = $0 { row.id == 2 } else { false } },
                      "open activity row stays reachable")
    }

    func testDirectMessagesFromProjectSnapshotKeepNavigationAndLiveStatus() {
        let entries = [
            said(1, "Question from t1", from: "thread t1"),
            said(2, "Question from t2", from: "thread t2"),
        ]
        let resolveThread: (String) -> (id: UUID, title: String)? = { label in
            switch label {
            case "t1": (Self.ids[1], "Header polish")
            case "t2": (Self.ids[2], "Keyboard fix")
            default: nil
            }
        }
        let rows = PhoneChatRow.rows(
            PhoneText.shown(entries),
            inCoordinator: true,
            isWhole: false,
            thread: resolveThread
        )
        let display = PhoneChatRow.displayItems(
            from: rows,
            inCoordinator: true,
            rawEntries: entries,
            projectScope: "projA",
            thread: resolveThread,
            threadStatus: { $0 == Self.ids[1] ? .running : .done }
        )
        guard case .relay(_, let run, _, _, _, _) = display.first else {
            return XCTFail("Expected capsule for two direct thread messages")
        }
        XCTAssertTrue(run.isLive)
        XCTAssertEqual(run.activeThreadCount, 1)
        XCTAssertEqual(run.handoffs.map(\.threadID), [Self.ids[1], Self.ids[2]])
        XCTAssertEqual(run.handoffs.map(\.title), ["Header polish", "Keyboard fix"])
        XCTAssertEqual(run.groups.first?.threadID, Self.ids[1])
        XCTAssertEqual(run.groups.first?.status, .running)
        XCTAssertEqual(run.groups.last?.threadID, Self.ids[2])
        XCTAssertEqual(run.groups.last?.status, .done)
    }

    func testAmbiguousLabelAcrossDistinctUUIDsDoesNotMisrouteUnresolvedReference() {
        let entries = [
            card(1, #""asked":{"thread":"\#(Self.ids[1])","name":"t1 \#u{00B7} First","text":"One"}"#),
            card(2, #""asked":{"thread":"\#(Self.ids[2])","name":"t1 \#u{00B7} Second","text":"Two"}"#),
            said(3, "1 thread update.\n- t1 (Unknown) finished", from: RemoteEntry.threadUpdates),
        ]
        let rows = buildRows(entries)
        let display = PhoneChatRow.displayItems(from: rows, inCoordinator: true, rawEntries: entries, projectScope: "projA")
        guard case .relay(_, let run, _, _, _, _) = display.first else {
            return XCTFail("Expected relay capsule")
        }
        let unresolved = run.handoffs.first(where: { $0.entryID == 3 })
        XCTAssertNotNil(unresolved)
        XCTAssertNil(unresolved?.threadID, "ambiguous t1 must stay nil rather than misrouting to ids[2]")
    }
}
