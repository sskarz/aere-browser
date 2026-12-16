@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (2026-12-16) "Passing notes": what goes between the coordinator and its threads, one quiet line each.
@MainActor
final class ProjectNoteLineUnitTests: AereUnitTestCase {
    private var id = 0
    private let keys = Dictionary(uniqueKeysWithValues: (1...5).map { ("t\($0)", UUID()) })

    private func entry(_ kind: AgentPaneEntry.Kind, from: String? = nil) -> AgentPaneEntry {
        id += 1
        return AgentPaneEntry(id: id, kind: kind, from: from)
    }
    private func card(_ kind: AgentPaneCard.Kind) -> AgentPaneEntry { entry(.card(AgentPaneCard(kind: kind))) }
    private func started(_ label: String) -> AgentPaneEntry {
        card(.threadStarted(thread: keys[label]!, label: label, agent: .claude, title: "Title \(label)"))
    }
    private func reported(_ label: String, _ text: String = "Done.") -> AgentPaneEntry {
        card(.report(thread: keys[label]!, from: "\(label) · Title \(label)", text: text))
    }
    private func ended(_ label: String, how: String = "Finished", _ text: String = "Bye.") -> AgentPaneEntry {
        card(.ended(thread: keys[label]!, from: "\(label) · Title \(label)", text: text, how: how))
    }
    private func asked(_ label: String, _ text: String) -> AgentPaneEntry {
        card(.asked(thread: keys[label]!, name: "\(label) · Title \(label)", text: text))
    }
    private func told(_ labels: String...) -> AgentPaneEntry {
        let lines = labels.map { ProjectInbox.noteLine(thread: "\($0) · Title \($0)", agent: "Claude Code", what: "reported", waits: false,
                                                       outcome: "- t9 · not a line\nof its own") }
        return entry(.user(text: ProjectInbox.noteMessage(lines), context: nil), from: AgentPaneChat.aereNoteSource)
    }
    private func said(_ text: String) -> AgentPaneEntry { entry(.agent(text: text)) }
    private func steps() -> AgentPaneEntry { entry(.activity(AgentPaneActivity())) }
    private func person(_ text: String) -> AgentPaneEntry { entry(.user(text: text, context: nil)) }

    private func texts(_ entries: [AgentPaneEntry]) -> [Int: String] { ProjectNoteLine.lines(entries).mapValues(\.text) }

    func testOneNoteIsOneLineWithTheThreadsName() {
        XCTAssertEqual(texts([started("t1")]), [0: "Started t1 · Title t1"])
        XCTAssertEqual(texts([reported("t2")]), [0: "t2 · Title t2 reported back"])
        XCTAssertEqual(texts([ended("t2")]), [0: "t2 · Title t2 finished without a report"])
        XCTAssertEqual(texts([ended("t2", how: "Failed", "No\nnetwork")]), [0: "t2 · Title t2 failed: No network"])
        XCTAssertEqual(texts([asked("t3", "Check the\nfooter")]), [0: "Asked t3: Check the footer"])
        XCTAssertEqual(texts([person("hello"), said("hi")]), [:])
    }

    func testNotesOfATurnShareALine() {
        XCTAssertEqual(texts([steps(), started("t1"), steps(), started("t2"), started("t3"), started("t4")]), [1: "Started 4 threads t1 t2 t3 t4"])
        XCTAssertEqual(texts([asked("t3", "a"), asked("t1", "b")]), [0: "Asked t3 and t1"])
        XCTAssertEqual(texts([asked("t3", "a"), asked("t3", "b")]), [0: "Asked t3: a", 1: "Asked t3: b"])
        // Three threads, two of which said something; Aere's message about them is part of those lines.
        XCTAssertEqual(texts([reported("t3"), ended("t2"), reported("t4"), reported("t1"), told("t3", "t2", "t4", "t1")]),
                       [0: "t3, t4 and t1 reported back", 1: "t2 · Title t2 finished without a report"])
        // The same thread again: named once, with its newest words.
        let twice = ProjectNoteLine.lines([reported("t3", "Half"), reported("t3", "All")])
        XCTAssertEqual(twice[0]?.text, "t3 · Title t3 reported back")
        XCTAssertEqual(twice[0]?.threads.first?.words, "All")
    }

    func testAnythingSaidStartsANewLine() {
        XCTAssertEqual(texts([started("t1"), said("One more."), started("t2")]), [0: "Started t1 · Title t1", 2: "Started t2 · Title t2"])
        XCTAssertEqual(texts([reported("t1"), person("And?"), reported("t2")]), [0: "t1 · Title t1 reported back", 2: "t2 · Title t2 reported back"])
        XCTAssertEqual(texts([started("t1"), reported("t1"), started("t2")]),
                       [0: "Started t1 · Title t1", 1: "t1 · Title t1 reported back", 2: "Started t2 · Title t2"])
        // A new turn's reports don't join the line of the last one.
        XCTAssertEqual(texts([reported("t1"), told("t1"), reported("t2")]), [0: "t1 · Title t1 reported back", 2: "t2 · Title t2 reported back"])
    }

    func testAeresMessageHasItsOwnLineWhenTheReportsAreFurtherUp() {
        let entries = [reported("t1"), said("Reading."), told("t1")]
        XCTAssertEqual(texts(entries), [0: "t1 · Title t1 reported back", 2: "Caught up on t1 · Title t1"])
        XCTAssertNotNil(ProjectNoteLine.lines(entries)[2]?.threads.first?.card, "its name still opens the thread")
        XCTAssertEqual(texts([told("t5")]), [0: "Caught up on t5"])
        XCTAssertEqual(texts([reported("t1"), told("t1", "t2")]), [0: "t1 · Title t1 reported back", 1: "Caught up on t1 and t2"])
    }

    func testReadingIsSaidUntilTheCoordinatorWrites() {
        XCTAssertEqual(ProjectNoteLine.reading([reported("t2"), told("t2")]), "Reading what t2 found")
        XCTAssertEqual(ProjectNoteLine.reading([told("t3", "t4"), steps()]), "Reading what t3 and t4 found")
        XCTAssertEqual(ProjectNoteLine.reading([told("t1", "t3", "t4")]), "Reading what 3 threads found")
        XCTAssertNil(ProjectNoteLine.reading([told("t2"), said("It found")]))
        XCTAssertNil(ProjectNoteLine.reading([told("t2"), person("wait")]))
        XCTAssertNil(ProjectNoteLine.reading([]))
    }

    func testTheTranscriptDrawsLinesInsteadOfCards() {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        var arrived: [[String]] = []
        transcript.onNotes = { threads, _ in arrived.append(threads.map(\.label)) }
        var entries = [person("Go"), started("t1")]
        transcript.reload(entries)
        XCTAssertTrue(arrived.isEmpty, "what was there already doesn't fly")
        entries.append(started("t2"))
        transcript.apply(entries, changed: [2])
        XCTAssertEqual(arrived, [["t2"]])
        XCTAssertEqual(transcript.noteRows.map { $0.line?.text }, ["Started 2 threads t1 t2"])
        let rows = transcript.rows
        XCTAssertEqual(rows[1].frame.height, 24)
        XCTAssertEqual(rows[2].frame.height, 0)
        XCTAssertTrue(rows[2].isHidden)
        // Something after it sits one gap under the line, with no hole where the second card was.
        entries += [reported("t1", "A long report"), told("t1"), said("Good.")]
        transcript.apply(entries, changed: [3, 4, 5])
        XCTAssertEqual(transcript.rows[3].frame.minY, rows[1].frame.maxY + AgentPaneTranscriptView.rowGap)
        XCTAssertEqual(transcript.rows[5].frame.minY, transcript.rows[3].frame.maxY + AgentPaneTranscriptView.rowGap)
        XCTAssertEqual(arrived, [["t2"], ["t1"]])
        XCTAssertTrue(transcript.cardRows.isEmpty)
        // Each name opens its own thread.
        var opened: [UUID?] = []
        transcript.onCardAction = { card, action in if action == "open" { opened.append(card.noteThread) } }
        transcript.noteRows[0].links.forEach { $0.press() }
        XCTAssertEqual(opened, [keys["t1"], keys["t2"]])
        XCTAssertTrue(transcript.noteRows[1].links[0].toolTip?.contains("A long report") ?? false)
    }

    func testAThreadSaysWhenItReported() {
        let date = Date(timeIntervalSince1970: 1_797_460_000)
        let lines = ProjectNoteLine.lines([steps(), card(.reportedBack(at: date)), said("Done.")])
        XCTAssertEqual(lines[1]?.text, "Reported back to the coordinator · \(date.formatted(date: .omitted, time: .shortened))")
        XCTAssertEqual(lines.count, 1)
    }

    func testALongLineStaysInsideItsRow() {
        let row = ProjectNoteLineRow(entry: asked("t3", String(repeating: "very long words ", count: 40)))
        row.line = ProjectNoteLine.note(of: row.entry)
        row.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        row.layoutSubtreeIfNeeded()
        for part in row.subviews where !part.isHidden { XCTAssertLessThanOrEqual(part.frame.maxX, 324) }
        XCTAssertGreaterThan(row.links[0].frame.width, 10)
    }

    /// The coordinator's own messages to threads are drawn, never told to an agent.
    func testAskedIsOnlyDrawn() throws {
        let card = AgentPaneCard(kind: .asked(thread: UUID(), name: "t1 · Docs", text: "Check the footer"))
        let stored = ProjectChatStore.stored([AgentPaneEntry(id: 0, kind: .card(card))])
        XCTAssertEqual(stored.first?.card, card, "kept with the chat")
        XCTAssertFalse(ProjectCoordinator.summary(of: stored, project: "Site", role: .coordinator).contains("Check the footer"))
        XCTAssertEqual(try JSONDecoder().decode(AgentPaneCard.self, from: JSONEncoder().encode(card)), card)
    }

    func testTheNotesWay() {
        let a = CGPoint(x: 900, y: 300), b = CGPoint(x: 100, y: 400)
        XCTAssertEqual(ProjectNoteFlightView.arc(0, from: a, to: b, lift: 70), a)
        XCTAssertEqual(ProjectNoteFlightView.arc(1, from: a, to: b, lift: 70), b)
        XCTAssertLessThan(ProjectNoteFlightView.arc(0.5, from: a, to: b, lift: 70).y, 300)
        for share in [0.1, 0.3, 0.5, 0.8] as [CGFloat] {
            XCTAssertEqual(ProjectNoteFlightView.ease(ProjectNoteFlightView.moment(share)), share, accuracy: 0.001)
        }
    }
}
