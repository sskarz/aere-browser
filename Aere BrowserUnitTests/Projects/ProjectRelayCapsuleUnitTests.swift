@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (a19 Option A) Verifies Mac `ProjectRelayCapsuleRow` collapsing, drawer tabs, live/settled state,
/// and expansion persistence inside `AgentPaneTranscriptView`.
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

    private func person(_ text: String) -> AgentPaneEntry {
        entry(.user(text: text, context: nil))
    }

    private func agent(_ text: String) -> AgentPaneEntry {
        entry(.agent(text: text))
    }

    private func makeCoordinatorTranscript(
        status: [UUID: CoordinatorRelay.ThreadStatus] = [:],
        width: CGFloat = 680
    ) -> AgentPaneTranscriptView {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: width, height: 800))
        transcript.hidesRelays = false
        transcript.collapsesRelays = true
        transcript.threadStatus = { key in status[key] ?? .done }
        return transcript
    }

    func testSingleNoteStaysLineWhileConsecutiveNotesCollapseIntoCapsule() throws {
        let single = makeCoordinatorTranscript()
        single.reload([person("Go"), started("t1"), agent("Started.")])
        single.layoutSubtreeIfNeeded()
        XCTAssertTrue(single.relayCapsuleRows.isEmpty)
        XCTAssertFalse(try XCTUnwrap(single.noteRows.first).isHidden)

        let multi = makeCoordinatorTranscript(status: [keys["t2"]!: .running])
        multi.reload([
            person("Keep moving"),
            started("t1", "PR 552"),
            asked("t2", "Wire pinned bar"),
            reported("t1", "Review passed"),
        ])
        multi.layoutSubtreeIfNeeded()

        XCTAssertEqual(multi.relayCapsuleRows.count, 1)
        let capsule = try XCTUnwrap(multi.relayCapsuleRows.first)
        XCTAssertTrue(capsule.run.isLive)
        XCTAssertEqual(capsule.run.threadCount, 2)
        XCTAssertEqual(capsule.run.handoffCount, 3)
        XCTAssertEqual(capsule.run.headline, "Coordinating 2 threads")
        XCTAssertEqual(capsule.run.countLabel, "3 handoffs")
        XCTAssertTrue(multi.noteRows.allSatisfy(\.isFoldedIntoRelay))
        XCTAssertTrue(multi.noteRows.allSatisfy(\.isHidden))
        XCTAssertGreaterThan(capsule.frame.height, 40)
    }

    func testExpandSwitchTabsOpenThreadAndPersistAcrossReload() throws {
        let transcript = makeCoordinatorTranscript(status: [keys["t1"]!: .running])
        var opened: [UUID] = []
        transcript.onOpenThread = { opened.append($0) }
        var docked: [CoordinatorRelay.Run] = []
        transcript.onDockRelayDrawer = { docked.append($0) }

        let entries = [
            person("Run checks"),
            asked("t1", "Check stuck loop"),
            reported("t2", "Canvas smooth"),
            reported("t1", "All green"),
        ]
        let chatID = ObjectIdentifier(self)
        transcript.reload(entries, chat: chatID)
        transcript.layoutSubtreeIfNeeded()

        let capsule = try XCTUnwrap(transcript.relayCapsuleRows.first)
        let collapsedHeight = capsule.frame.height
        XCTAssertFalse(capsule.isExpanded)

        capsule.toggleButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertTrue(capsule.isExpanded)
        XCTAssertGreaterThan(capsule.frame.height, collapsedHeight)
        XCTAssertEqual(capsule.selectedTab, .byThread)
        XCTAssertEqual(capsule.rowButtons.count, 2)

        // First row is active t1; pressing it opens t1.
        capsule.rowButtons[0].performClick(nil)
        XCTAssertEqual(opened, [keys["t1"]!])

        // Switch to Timeline tab -> 3 rows, newest first.
        capsule.timelineButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(capsule.selectedTab, .timeline)
        XCTAssertEqual(capsule.rowButtons.count, 3)

        // Side drawer callback fires when pressed.
        capsule.dockButton.performClick(nil)
        XCTAssertEqual(docked.count, 1)

        // Reloading same chat keeps expansion & selected tab.
        transcript.reload(entries, chat: chatID)
        transcript.layoutSubtreeIfNeeded()
        let reloaded = try XCTUnwrap(transcript.relayCapsuleRows.first)
        XCTAssertTrue(reloaded.isExpanded)
        XCTAssertEqual(reloaded.selectedTab, .timeline)
    }

    func testVisibleAgentReplyBreaksIntoTwoCapsulesAndSettledStateUpdates() throws {
        let transcript = makeCoordinatorTranscript(status: [:])
        transcript.reload([
            started("t1"),
            asked("t2", "Check UI"),
            agent("Phase 1 underway."),
            reported("t1"),
            reported("t2"),
        ])
        transcript.layoutSubtreeIfNeeded()

        XCTAssertEqual(transcript.relayCapsuleRows.count, 2)
        let first = transcript.relayCapsuleRows[0]
        let second = transcript.relayCapsuleRows[1]
        XCTAssertFalse(first.run.isLive)
        XCTAssertFalse(second.run.isLive)
        XCTAssertEqual(first.run.headline, "2 thread handoffs")
        XCTAssertEqual(second.run.headline, "2 thread handoffs")
        XCTAssertGreaterThan(second.frame.minY, first.frame.maxY)
    }
}
