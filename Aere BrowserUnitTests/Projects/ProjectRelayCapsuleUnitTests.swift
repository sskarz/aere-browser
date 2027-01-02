@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (a19 Option A) Verifies Mac `ProjectRelayCapsuleRow` collapsing, full content access,
/// cross-project card routing, reusable controls, live refresh, and `ProjectDeskView` side drawer hosting.
@MainActor
final class ProjectRelayCapsuleUnitTests: AereUnitTestCase {
    private var nextID = 0
    private let keys = Dictionary(uniqueKeysWithValues: (1...5).map { ("t\($0)", UUID()) })

    private func entry(_ kind: AgentPaneEntry.Kind, from: String? = nil) -> AgentPaneEntry {
        nextID += 1
        return AgentPaneEntry(id: nextID, kind: kind, from: from)
    }

    private func card(_ kind: AgentPaneCard.Kind) -> AgentPaneEntry {
        entry(.card(AgentPaneCard(kind: kind)))
    }

    private func started(_ label: String, _ title: String? = nil) -> AgentPaneEntry {
        card(.threadStarted(thread: keys[label]!, label: label, agent: .claude, title: title ?? "Title \(label)"))
    }

    private func asked(_ label: String, _ text: String) -> AgentPaneEntry {
        card(.asked(thread: keys[label]!, name: "\(label) \u{00B7} Title \(label)", text: text))
    }

    private func reported(_ label: String, _ text: String = "Done.") -> AgentPaneEntry {
        card(.report(thread: keys[label]!, from: "\(label) \u{00B7} Title \(label)", text: text))
    }

    private func toldWhileOthersWork(_ label: String) -> AgentPaneEntry {
        let now = ProjectInbox.tellNow(atWork: ["t5"], owes: false, isUrgent: false, hasProblem: false, isDue: false)
        let line = ProjectInbox.noteLine(thread: "\(label) \u{00B7} Title \(label)", agent: "Codex", what: "reported", waits: false, outcome: "Done.")
        var note = entry(.user(text: ProjectInbox.noteMessage([line], now: now.words), context: nil), from: AgentPaneChat.aereNoteSource)
        note.foldsAnswer = now.folds
        return note
    }

    private func steps() -> AgentPaneEntry {
        entry(.activity(AgentPaneActivity(tools: [
            AgentChatToolCall(id: "s-\(nextID)", title: "Read ProjectRelayCapsuleRow.swift", kind: "read", status: .completed),
        ], isRunning: false)))
    }

    private func person(_ text: String) -> AgentPaneEntry {
        entry(.user(text: text, context: nil))
    }

    private func agent(_ text: String) -> AgentPaneEntry {
        entry(.agent(text: text))
    }

    private func makeCoordinatorTranscript(
        status: @escaping (UUID) -> CoordinatorRelay.ThreadStatus = { _ in .done },
        width: CGFloat = 680
    ) -> AgentPaneTranscriptView {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: width, height: 800))
        transcript.hidesRelays = false
        transcript.collapsesRelays = true
        transcript.threadStatus = status
        return transcript
    }

    func testLongMessageAndFoldedReplyRemainFullyReadableAndOpenRoutesViaCard() throws {
        let longWords = String(repeating: "Long report detail. ", count: 16) + "FULL_END_MARKER"
        var routedCards: [AgentPaneCard] = []
        let transcript = makeCoordinatorTranscript()
        transcript.onCardAction = { card, action in
            if action == "open" { routedCards.append(card) }
        }

        let entries = [
            person("Check"),
            reported("t1", longWords),
            toldWhileOthersWork("t1"),
            steps(),
            agent("Folded coordinator reply full text."),
            asked("t2", "Follow up"),
        ]
        transcript.reload(entries)
        transcript.layoutSubtreeIfNeeded()

        let capsule = try XCTUnwrap(transcript.relayCapsuleRows.first)
        capsule.toggleButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertTrue(capsule.isExpanded)

        // Expand the first group row to read full unclipped text + folded reply + steps.
        let firstToggle = try XCTUnwrap(capsule.rowButtons.first)
        firstToggle.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        let combined = capsule.detailLabels.map(\.stringValue).joined(separator: "\n")
        XCTAssertTrue(combined.contains("FULL_END_MARKER") || combined.contains("Follow up"))

        capsule.timelineButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        capsule.rowButtons.forEach { $0.performClick(nil) }
        transcript.layoutSubtreeIfNeeded()
        let timelineDetails = capsule.detailLabels.map(\.stringValue).joined(separator: "\n")
        XCTAssertTrue(timelineDetails.contains("FULL_END_MARKER"))
        XCTAssertTrue(timelineDetails.contains("Folded coordinator reply full text."))
        XCTAssertTrue(timelineDetails.contains("Read ProjectRelayCapsuleRow.swift"))

        // Native "Steps" button toggles the real underlying Activity + folded Agent reply rows.
        let stepsBtn = try XCTUnwrap(capsule.stepsButtons.first)
        stepsBtn.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(transcript.rows[3].frame.height, 0, "real activity row opens with full input/output/diffs")
        XCTAssertGreaterThan(transcript.rows[4].frame.height, 0, "real folded reply row opens with rendered Markdown")
        stepsBtn.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(transcript.rows[3].frame.height, 0)
        XCTAssertEqual(transcript.rows[4].frame.height, 0)

        // Open routes via original card action (preserving cross-project routing).
        let openBtn = try XCTUnwrap(capsule.openButtons.first)
        openBtn.performClick(nil)
        XCTAssertEqual(routedCards.count, 1)
    }

    func testQuietHandoffRowShowsActiveAndSettledTitles() throws {
        var isRunning = true
        let transcript = makeCoordinatorTranscript(status: { [keys] id in
            id == keys["t1"]! && isRunning ? .running : .done
        })
        transcript.reload([person("Go"), started("t1"), asked("t2", "Check")])
        transcript.layoutSubtreeIfNeeded()
        let capsule = try XCTUnwrap(transcript.relayCapsuleRows.first)
        XCTAssertEqual(capsule.quietRowTitle, "Working \u{00B7} 1 thread")
        XCTAssertEqual(capsule.height(forWidth: 500), 38, "quiet live row keeps one-line breathing height")
        isRunning = false
        transcript.refreshRelays()
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(capsule.quietRowTitle, "2 handoffs \u{00B7} 2 threads")
        XCTAssertEqual(capsule.height(forWidth: 500), 24, "quiet settled row is borderless and compact")
    }

    func testRepeatedReportsFromSameThreadPreserveBothRawEventsAndStableIDs() throws {
        let transcript = makeCoordinatorTranscript()
        let firstReport = reported("t1", "First report")
        let secondReport = reported("t1", "Second report")
        transcript.reload([person("Go"), firstReport, secondReport])
        transcript.layoutSubtreeIfNeeded()

        let capsule = try XCTUnwrap(transcript.relayCapsuleRows.first)
        XCTAssertEqual(capsule.run.handoffCount, 2, "repeated reports from t1 are preserved")
        XCTAssertEqual(capsule.run.handoffs.map(\.entryID), [firstReport.id, secondReport.id])
        XCTAssertEqual(capsule.run.handoffs.map(\.detail), ["First report", "Second report"])
        XCTAssertEqual(capsule.run.timeline.map(\.entryID), [secondReport.id, firstReport.id])
    }

    func testRefreshRelaysUpdatesLiveToSettledAndReusesRowControls() throws {
        var isRunning = true
        let transcript = makeCoordinatorTranscript(status: { [keys] id in
            id == keys["t1"]! && isRunning ? .running : .done
        })
        transcript.reload([started("t1"), asked("t2", "Check UI")])
        transcript.layoutSubtreeIfNeeded()

        let capsule = try XCTUnwrap(transcript.relayCapsuleRows.first)
        XCTAssertTrue(capsule.run.isLive)
        capsule.toggleButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        let beforeButtons = capsule.rowButtons
        XCTAssertEqual(beforeButtons.count, 2)

        isRunning = false
        transcript.refreshRelays()
        transcript.layoutSubtreeIfNeeded()

        XCTAssertFalse(capsule.run.isLive, "thread-only state change settles capsule without changing entries")
        let afterButtons = capsule.rowButtons
        XCTAssertEqual(afterButtons.count, 2)
        // Once settled, t2 (more recent handoff) sorts ahead of t1 while reusing the exact same NSButton instances.
        XCTAssertEqual(Set(beforeButtons.map(ObjectIdentifier.init)), Set(afterButtons.map(ObjectIdentifier.init)), "controls reused to preserve focus")
        XCTAssertTrue(afterButtons[0] === beforeButtons[1])
        XCTAssertTrue(afterButtons[1] === beforeButtons[0])
    }

    func testQuestionCardSplitsRunsAndDeskHostsDockedRelayDrawer() throws {
        let q = AgentChatQuestion(header: "Color", text: "Pick one", options: [.init(label: "Light"), .init(label: "Dark")], allowsOther: false)
        let questionCard = card(.question(thread: keys["t1"]!, threadTitle: "t1 \u{00B7} UI", requestID: "req-1", question: q, answer: nil))
        var cardActions: [(AgentPaneCard, String)] = []
        let transcript = makeCoordinatorTranscript()
        transcript.onCardAction = { card, action in cardActions.append((card, action)) }
        transcript.reload([
            started("t1"),
            asked("t2", "Work"),
            questionCard,
            reported("t1"),
            reported("t2"),
        ])
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(transcript.relayCapsuleRows.count, 2)
        XCTAssertEqual(transcript.cardRows.count, 1, "question card stays reachable between runs")
        let qRow = try XCTUnwrap(transcript.cardRows.first)
        guard case .card(let qCard) = qRow.entry.kind else { return XCTFail("Expected card") }
        qRow.onAction?(qCard, "choice.0")
        XCTAssertEqual(cardActions.count, 1)
        XCTAssertEqual(cardActions.first?.1, "choice.0")

        let desk = ProjectDeskView(frame: NSRect(x: 0, y: 0, width: 1_280, height: 800))
        desk.showsThreads = true
        desk.panelShown = false
        let chatID = ObjectIdentifier(self)

        // Test docked drawer native `Steps` toggle + reload clearing through the real transcript callback.
        let stepEntry = steps()
        let dockEntries = [
            person("Check"),
            reported("t1", "Long report"),
            toldWhileOthersWork("t1"),
            stepEntry,
            agent("Folded reply"),
            asked("t2", "Follow up"),
        ]
        transcript.onRelayRunsUpdated = { activeRuns in
            desk.refreshRelayDrawer(chat: chatID, activeRuns: activeRuns)
        }
        desk.relayDrawer.onToggleAttached = { [weak transcript] entryIDs, open in
            transcript?.toggleRelayAttached(entryIDs, open: open)
        }
        transcript.reload(dockEntries, chat: chatID)
        transcript.layoutSubtreeIfNeeded()

        let lead = try XCTUnwrap(transcript.relayCapsuleRows.first)
        desk.showRelayDrawer(
            lead.run,
            chat: chatID,
            leadEntryID: lead.entry.id,
            cardsByHandoffID: lead.cardsByHandoffID,
            attachedEntriesByHandoffID: lead.attachedEntriesByHandoffID
        )
        desk.layoutSubtreeIfNeeded()
        XCTAssertFalse(desk.relayDrawer.isHidden)
        XCTAssertEqual(desk.relayDrawerKey, .init(chat: chatID, leadEntryID: lead.entry.id))

        let dockedStepsBtn = try XCTUnwrap(desk.relayDrawer.stepsButtons.first)
        dockedStepsBtn.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(transcript.rows[3].frame.height, 0, "docked drawer toggles real activity row")
        XCTAssertGreaterThan(transcript.rows[4].frame.height, 0, "docked drawer toggles real folded reply row")

        // Reloading the SAME chat without its sole capsule must publish `[:]` and clear the docked drawer.
        transcript.reload([person("Just a plain message"), agent("Only an answer.")], chat: chatID)
        XCTAssertTrue(desk.relayDrawer.isHidden)
        XCTAssertNil(desk.relayDrawerKey)
    }

    func testExpandedRelayDetailsRenderMarkdownWithoutRawDelimiters() throws {
        let transcript = makeCoordinatorTranscript()
        let entries = [
            person("Status"),
            reported("t1", "**Beta 62** (`v1.0.0`) ready — see [PR 581](https://example.com/581)"),
            asked("t2", "Verify `NotesScreen`"),
        ]
        transcript.reload(entries)
        transcript.layoutSubtreeIfNeeded()

        let capsule = try XCTUnwrap(transcript.relayCapsuleRows.first)
        capsule.toggleButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        capsule.rowButtons.forEach { $0.performClick(nil) }
        transcript.layoutSubtreeIfNeeded()

        let details = capsule.detailLabels.map(\.stringValue).joined(separator: "\n")
        XCTAssertTrue(details.contains("Beta 62"))
        XCTAssertTrue(details.contains("v1.0.0"))
        XCTAssertTrue(details.contains("PR 581"))
        XCTAssertFalse(details.contains("**"))
        XCTAssertFalse(details.contains("`"))
    }
}
