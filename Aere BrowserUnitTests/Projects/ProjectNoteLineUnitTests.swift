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

    /// Bug class: a thread whose plan the person declined was "finished without a report".
    func testADeclinedPlanIsNoFinish() {
        XCTAssertEqual(texts([ended("t2", how: ProjectNoteLine.planDeclined)]), [0: "t2 · Title t2 waits for you: you declined its plan"])
        XCTAssertEqual(texts([ended("t2", how: ProjectNoteLine.planDeclined), ended("t3")]).values.sorted(),
                       ["t2 · Title t2 waits for you: you declined its plan", "t3 · Title t3 finished without a report"])
    }

    func testNotesOfATurnShareALine() {
        XCTAssertEqual(texts([steps(), started("t1"), steps(), started("t2"), started("t3"), started("t4")]), [1: "Started 4 threads t1 t2 t3 t4"])
        XCTAssertEqual(texts([asked("t3", "a"), asked("t1", "b")]), [0: "Asked t3 and t1"])
        // Another project's coordinator: a question or an answer.
        XCTAssertEqual(texts([card(.asked(thread: UUID(), name: "Website", text: "The page is teal"))]), [0: "Wrote to Website: The page is teal"])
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

    /// (2026-12-29) Written while other threads still work: part of the note's line, for the person to open.
    private func toldWhileOthersWork(_ label: String) -> AgentPaneEntry {
        let now = ProjectInbox.tellNow(atWork: ["t5"], owes: false, isUrgent: false, hasProblem: false, isDue: false)
        let line = ProjectInbox.noteLine(thread: "\(label) · Title \(label)", agent: "Codex", what: "reported", waits: false, outcome: "Done.")
        var note = entry(.user(text: ProjectInbox.noteMessage([line], now: now.words), context: nil), from: AgentPaneChat.aereNoteSource)
        note.foldsAnswer = now.folds
        return note
    }

    func testWhatIsWrittenWhileOthersWorkIsFoldedIntoTheLine() throws {
        let entries = [person("Go"), reported("t1"), toldWhileOthersWork("t1"), steps(), said("t1 is done."), reported("t2"), toldWhileOthersWork("t2"), said("t2 too."),
                       reported("t3"), told("t3"), said("All done.")]
        XCTAssertEqual(ProjectNoteLine.foldedAnswers(entries), [entries[4].id, entries[7].id])
        XCTAssertEqual(texts(entries), [1: "t1 · Title t1 reported back", 5: "t2 · Title t2 reported back", 8: "t3 · Title t3 reported back"])
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        transcript.hidesRelays = false
        transcript.collapsesRelays = false
        transcript.reload(entries)
        transcript.layoutSubtreeIfNeeded()
        let rows = transcript.noteRows
        XCTAssertEqual(rows.map { $0.stepsButton.isHidden ? "" : $0.stepsButton.title }, ["· Worked, reply", "· reply", ""].map { $0.replacingOccurrences(of: "Worked", with: AgentPaneActivity().summary) })
        XCTAssertEqual([4, 7].map { transcript.rows[$0].frame.height }, [0, 0])
        XCTAssertGreaterThan(transcript.rows[10].frame.height, 0)
        rows[1].stepsButton.performClick(nil)
        XCTAssertEqual(transcript.rows[4].frame.height, 0, "only its own")
        XCTAssertGreaterThan(transcript.rows[7].frame.height, 0)
        XCTAssertGreaterThanOrEqual(transcript.rows[7].frame.minY, rows[1].frame.maxY)
        XCTAssertGreaterThanOrEqual(rows[2].frame.minY, transcript.rows[7].frame.maxY)
        // Shown again it stays open.
        transcript.reload(entries, chat: transcript.shownChat)
        XCTAssertGreaterThan(transcript.rows[7].frame.height, 0)

        // The person wrote meanwhile: what answers them stands there. After a card it goes with the line before the card.
        let asked = [reported("t1"), toldWhileOthersWork("t1"), person("How is it going?"), said("Well.")]
        XCTAssertEqual(ProjectNoteLine.foldedAnswers(asked), [])
        let split = [reported("t1"), toldWhileOthersWork("t1"), entry(.notice(text: "Something", isProblem: false)), said("t1 is done.")]
        transcript.reload(split)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(transcript.rows[3].frame.height, 0)
        XCTAssertEqual(transcript.noteRows.first?.answers.count, 1)
        // It asked the person in that turn: what it says to the answer is theirs to read.
        let question = [reported("t1"), toldWhileOthersWork("t1"), said("One question."),
                        card(.answered(agent: "Codex", answers: [.init(topic: "Colour", words: ["Red"], isSkipped: false)])), said("Red it is.")]
        XCTAssertEqual(ProjectNoteLine.foldedAnswers(question), [question[2].id])
        // The next thread's card came before the coordinator wrote about the first: the answer is still the first one's.
        let early = [reported("t1"), toldWhileOthersWork("t1"), reported("t2"), said("t1 is done."), toldWhileOthersWork("t2"), said("t2 too.")]
        transcript.reload(early)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(transcript.noteRows.filter { $0.line != nil }.map { $0.answers.map(\.entry.id) }, [[early[3].id], [early[5].id]])
        // Unfolded again (the last thread ended without a note): the answer stands by itself, the steps stay with the line.
        var late = [reported("t1"), toldWhileOthersWork("t1"), steps(), said("t1 is done.")]
        transcript.reload(late)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(transcript.rows[3].frame.height, 0)
        late[1].foldsAnswer = false
        transcript.apply(late, changed: IndexSet(1..<4))
        transcript.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(transcript.rows[3].frame.height, 0)
        XCTAssertFalse(transcript.rows[3].isHidden)
        XCTAssertEqual(transcript.noteRows.first?.answers.count, 0)
        XCTAssertEqual(transcript.noteRows.first?.steps.count, 1)
        // Who reads further down stays where they are.
        late[1].foldsAnswer = true
        late += [person("Go on")] + (0..<80).map { said("Line \($0)") }
        transcript.reload(late)
        transcript.layoutSubtreeIfNeeded()
        transcript.contentView.scroll(to: NSPoint(x: 0, y: transcript.rows[40].frame.minY))
        transcript.reflectScrolledClipView(transcript.contentView)
        transcript.layoutSubtreeIfNeeded()
        let place = transcript.rows[40].convert(NSPoint.zero, to: transcript).y
        late[1].foldsAnswer = false
        transcript.apply(late, changed: IndexSet(1..<late.count))
        transcript.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(transcript.rows[3].frame.height, 0)
        XCTAssertEqual(transcript.rows[40].convert(NSPoint.zero, to: transcript).y, place, accuracy: 1)
        // It is Aere's mark that folds, never words in a note.
        let words = reported("t1"), note = told("t1")
        XCTAssertEqual(ProjectNoteLine.foldedAnswers([words, note, said("What you write now is folded away")]), [])
    }

    func testWhatTheNoteSaysAboutHowThingsStand() {
        func now(_ atWork: [String] = [], owes: Bool = false, urgent: Bool = false, problem: Bool = false, due: Bool = false) -> String {
            ProjectInbox.tellNow(atWork: atWork, owes: owes, isUrgent: urgent, hasProblem: problem, isDue: due).words
        }
        let information = ProjectInbox.noteIsInformation
        XCTAssertEqual(now(), information)
        XCTAssertEqual(now(owes: true), "No other thread is working. The person sees what you write now; your earlier answers to these updates are folded away.")
        XCTAssertTrue(now(["t1", "t4"]).hasPrefix("t1 and t4 still work. What you write now is folded away; "))
        XCTAssertTrue(now(["t1"]).hasSuffix(information))
        XCTAssertEqual(now(["t4"], owes: true, due: true), "t4 still works. The person sees what you write now; your earlier answers to these updates are folded away.")
        XCTAssertTrue(now((1...9).map { "t\($0)" }).hasPrefix("t1, t2, t3, t4, t5, t6 and 3 more still work. "))
        XCTAssertEqual(now(["t2"], urgent: true, problem: true), "t2 still works. The person sees what you write now.")
        XCTAssertEqual(now(owes: true, urgent: true, problem: true), now(owes: true), "the last one failed: the same")
        XCTAssertEqual(now(["t2"], urgent: true), "t2 still works. " + information, "a question: its card is there already")
        XCTAssertEqual(now(owes: true, urgent: true), now(owes: true) + " " + information)
        // One that waits for the person has more to come.
        let waits = ProjectInbox.tellNow(atWork: ["t1"], waiting: ["t2"], owes: true, isUrgent: false, hasProblem: false, isDue: false)
        XCTAssertTrue(waits.words.hasPrefix("t1 still works. t2 waits for the person's answer. What you write now is folded away"), waits.words)
        XCTAssertFalse(waits.isAll)
        XCTAssertTrue(waits.folds)
        // Facts only: how the coordinator works is its own.
        for order in ["tell the person", "start what", "Ask the person", "Help with"] { XCTAssertFalse(waits.words.localizedCaseInsensitiveContains(order), order) }
        XCTAssertFalse(ProjectInbox.tellNow(atWork: [], waiting: ["t2"], owes: true, isUrgent: false, hasProblem: false, isDue: false).isAll)
    }

    func testAStuckThreadsLineSaysWhy() {
        XCTAssertEqual(texts([ended("t2", how: ProjectNoteLine.stuck, "No\nkey")]), [0: "t2 · Title t2 is stuck: No key"])
        XCTAssertEqual(texts([ended("t2", how: ProjectNoteLine.stuck), ended("t3", how: ProjectNoteLine.stuck)]), [0: "t2 and t3 are stuck"])
    }

    /// Bug class: a thread's question stood in the coordinator's chat as a bubble with the raw text.
    func testWhatAThreadWroteIsALineOfItsOwn() throws {
        func wrote(_ text: String) -> AgentPaneEntry { entry(.user(text: text, context: nil), from: "thread t2") }
        let entries = [started("t2"), wrote("Which\ncolour?"), wrote("And the font?"), reported("t2")]
        XCTAssertEqual(texts(entries), [0: "Started t2 · Title t2", 1: "t2 · Title t2: Which colour?", 2: "t2 · Title t2: And the font?",
                                        3: "t2 · Title t2 reported back"], "neither question goes missing")
        let line = try XCTUnwrap(ProjectNoteLine.lines(entries)[1])
        XCTAssertFalse(line.isOutgoing)
        XCTAssertEqual(line.threads.first?.card?.noteThread, keys["t2"], "its name opens the thread")
        XCTAssertEqual(line.threads.first?.entry, entries[1].id)
        // No card names it: the project does.
        let key = UUID()
        let known = ProjectNoteLine.lines([wrote("Which colour?")]) {
            ["t2": AgentPaneThreadRefs.Thread(key: key, id: "t2", title: "Fix export", state: .working)]
        }
        XCTAssertEqual(known[0]?.text, "t2 · Fix export: Which colour?")
        XCTAssertEqual(known[0]?.threads.first?.card?.noteThread, key)
        XCTAssertEqual(texts([wrote("Which colour?")]), [0: "t2: Which colour?"])
    }

    func testOnlyTheCoordinatorsChatDrawsAThreadsMessageAsALine() {
        let question = entry(.user(text: "Which colour?", context: nil), from: "thread t2")
        XCTAssertTrue(ProjectNoteLine.isNote(question, inCoordinator: true))
        XCTAssertFalse(ProjectNoteLine.isNote(question, inCoordinator: false))
        for from in [nil, "thread pool fix", "thread t2 (hand-off)", "the coordinator"] {
            XCTAssertFalse(ProjectNoteLine.isNote(entry(.user(text: "Hi", context: nil), from: from), inCoordinator: true), from ?? "the person")
        }
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        transcript.hidesRelays = false
        transcript.reload([person("Go"), question])
        XCTAssertEqual(transcript.noteRows.map { $0.line?.text }, ["t2: Which colour?"])
    }

    /// (Review) A thread's message can be 8,000 characters long: the line must not be all there is of it.
    func testACutMessageUnfolds() throws {
        let short = entry(.user(text: "Which colour?", context: nil), from: "thread t2")
        let long = entry(.user(text: "Which of these?\n" + String(repeating: "A long choice. ", count: 40) + "Or teal?", context: nil), from: "thread t2")
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        transcript.hidesRelays = false
        transcript.collapsesRelays = false
        transcript.reload([short, long, said("Teal.")])
        transcript.layoutSubtreeIfNeeded()
        let rows = transcript.noteRows
        rows.forEach { $0.layoutSubtreeIfNeeded() }
        XCTAssertTrue(rows[0].wordsButton.isHidden, "it is all there")
        XCTAssertFalse(rows[1].wordsButton.isHidden)
        XCTAssertEqual(rows[1].frame.height, 24)
        rows[1].wordsButton.performClick(nil)
        XCTAssertTrue(rows[1].isUnfolded)
        XCTAssertGreaterThan(rows[1].frame.height, 60)
        XCTAssertTrue(rows[1].subviews.contains { ($0 as? NSTextField)?.stringValue.hasSuffix("Or teal?") == true && !$0.isHidden })
        XCTAssertGreaterThanOrEqual(transcript.rows[2].frame.minY, rows[1].frame.maxY, "what follows makes room")
        rows[1].wordsButton.performClick(nil)
        XCTAssertEqual(rows[1].frame.height, 24)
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
        XCTAssertEqual(transcript.rows[3].frame.minY, rows[1].frame.maxY + 4)
        XCTAssertEqual(transcript.rows[5].frame.minY, transcript.rows[3].frame.maxY + 10)
        XCTAssertEqual(arrived, [["t2"], ["t1"]])
        XCTAssertTrue(transcript.cardRows.isEmpty)
        // Each name opens its own thread.
        var opened: [UUID?] = []
        transcript.onCardAction = { card, action in if action == "open" { opened.append(card.noteThread) } }
        transcript.noteRows[0].links.forEach { $0.press() }
        XCTAssertEqual(opened, [keys["t1"], keys["t2"]])
        XCTAssertTrue(transcript.noteRows[1].links[0].toolTip?.contains("A long report") ?? false)
    }

    // MARK: How a chat is spaced (a project's page 2026-12-22, every chat 2026-12-23)

    private func page(_ entries: [AgentPaneEntry], width: CGFloat = 1_200, kind: AgentPaneStyle.Kind = .page) -> AgentPaneTranscriptView {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: width, height: 900))
        transcript.style = AgentPaneStyle(kind: kind, tint: .blue)
        transcript.reload(entries)
        transcript.layoutSubtreeIfNeeded()
        return transcript
    }
    private func worked(_ steps: Int) -> AgentPaneEntry {
        let tools = (0..<steps).map { AgentChatToolCall(id: "call\($0)", title: "Read file \($0)", kind: "read", status: .completed) }
        return entry(.activity(AgentPaneActivity(tools: tools, isRunning: false)))
    }

    private func underWay() -> AgentPaneEntry {
        entry(.activity(AgentPaneActivity(tools: [AgentChatToolCall(id: "now", title: "Read file", kind: "read", status: .inProgress)])))
    }

    func testAPageSetsExchangesApartAndKeepsAnAnswersLineCloseToIt() {
        let rows = page([person("Go"), worked(2), said("Good."), person("Next"), entry(.notice(text: "Stopped.", isProblem: false))]).rows
        func gap(_ index: Int) -> CGFloat { rows[index].frame.minY - rows[index - 1].frame.maxY }
        XCTAssertEqual(rows[0].frame.minY, 36)
        XCTAssertEqual(gap(1), 36, "from the person's message to the answer")
        XCTAssertEqual(gap(2), 10, "the answer's grey line is part of it")
        XCTAssertEqual(gap(3), 36, "and to the next exchange")
        XCTAssertEqual(gap(4), 12, "\"Stopped.\" stands under the message it stopped")
        XCTAssertEqual((rows[4] as? AgentPaneNoticeRow)?.isUnderMessage, true)
        let saved = page([person("Go"), entry(.notice(text: "Earlier: Read a file", isProblem: false)), said("Good.")]).rows
        XCTAssertEqual((saved[1] as? AgentPaneNoticeRow)?.isUnderMessage, false, "a saved chat's steps belong to the answer")
        XCTAssertEqual(saved[1].frame.minY - saved[0].frame.maxY, 36)
        XCTAssertEqual(saved[2].frame.minY - saved[1].frame.maxY, 10)
        let inPanel = page([person("Go"), said("Good.")], width: 440, kind: .panel).rows
        XCTAssertEqual(inPanel[1].frame.minY - inPanel[0].frame.maxY, 30)
        let beside = page([person("Go"), worked(2), said("Good."), person("Next")], width: 380, kind: .side).rows
        XCTAssertEqual(beside[0].frame.minY, 20)
        XCTAssertEqual(beside[1].frame.minY - beside[0].frame.maxY, 28, "beside a web page the same, a little closer")
        XCTAssertEqual(beside[2].frame.minY - beside[1].frame.maxY, 10)
        XCTAssertEqual(beside[3].frame.minY - beside[2].frame.maxY, 28)
    }

    func testStepsNextToANoteOpenFromItsLine() throws {
        let transcript = page([person("Go"), worked(2), reported("t1"), worked(1), said("Good.")])
        let note = try XCTUnwrap(transcript.noteRows.first), rows = transcript.rows
        XCTAssertEqual(note.steps.map(\.entry.id), [rows[1].entry.id, rows[3].entry.id])
        XCTAssertFalse(note.stepsButton.isHidden)
        XCTAssertEqual(note.stepsButton.accessibilityLabel(), "3 steps")
        XCTAssertEqual(note.stepsButton.accessibilityIdentifier(), "aere.agentPane.activity.\(rows[1].entry.id)")
        XCTAssertEqual(rows[1].frame.height, 0, "folded steps take no room")
        XCTAssertEqual(rows[4].frame.minY - note.frame.maxY, 10, "one grey line over the answer")

        note.stepsButton.performClick(nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(note.stepsButton.accessibilityValue() as? String, "expanded")
        XCTAssertGreaterThan(rows[1].frame.height, 20)
        XCTAssertGreaterThanOrEqual(rows[1].frame.minY, note.frame.maxY, "they open under the line, also those from before it")
        XCTAssertGreaterThanOrEqual(rows[3].frame.minY, rows[1].frame.maxY)
        XCTAssertGreaterThan(rows[4].frame.minY, rows[3].frame.maxY)
        note.stepsButton.performClick(nil)
        XCTAssertEqual(rows[1].frame.height, 0)

        // Steps under way belong to the line at the end of the chat, and only join the note once they are over.
        let running = page([person("Go"), worked(2), reported("t1"), underWay()])
        running.setWorking(.init(), phrase: "reading files")
        running.layoutSubtreeIfNeeded()
        let now = try XCTUnwrap(running.noteRows.first), live = try XCTUnwrap(running.rows.last as? AgentPaneActivityRow)
        XCTAssertIdentical(running.liveRow, live)
        XCTAssertEqual(now.steps.count, 1)
        XCTAssertEqual(live.frame.height, 0)
        XCTAssertEqual(running.working.stepsAreOpen, false)
        running.working.button.performClick(nil)
        running.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(live.frame.height, 20)
        XCTAssertEqual(now.stepsButton.accessibilityValue() as? String, "collapsed", "only those the line is about")
        running.working.button.performClick(nil)
        running.setWorking(nil)
        running.layoutSubtreeIfNeeded()
        XCTAssertNil(running.liveRow)
        XCTAssertEqual(now.steps.count, 2)

        // Without a note the steps keep a line of their own.
        let alone = try XCTUnwrap(page([person("Go"), worked(2), said("Good.")]).rows[1] as? AgentPaneActivityRow)
        XCTAssertFalse(alone.isPartOfNote)
        XCTAssertEqual(alone.frame.height, AgentPaneActivityRow.headerHeight)
    }

    /// Bug class: a long turn of Antigravity's (its thoughts first, then a dozen steps, thinking in between) stood as a list over the line.
    func testALongTurnWithItsThoughtsIsOnlyTheLine() throws {
        var steps = (0..<12).map { AgentChatToolCall(id: "call\($0)", title: "Read /work/notes\($0).md", kind: "read", status: .completed) }
        steps[4] = AgentChatToolCall(id: "call4", title: "MCP Tool read_memory", kind: "execute", status: .completed)
        var turn = AgentPaneActivity(tools: steps)
        turn.thought = String(repeating: "First the notes, then what they leave out. ", count: 30)
        turn.thoughtStarted = Date(timeIntervalSinceNow: -58)
        turn.thoughtEnded = Date()
        for steps in [turn.tools, turn.tools + [AgentChatToolCall(id: "now", title: "Read /work/plan.md", kind: "read", status: .inProgress)]] {
            turn.tools = steps
            let chat = page([person("Go"), entry(.activity(turn))])
            chat.setWorking(.init(), phrase: "annotating")
            chat.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(chat.rows.last as? AgentPaneActivityRow)
            XCTAssertIdentical(chat.liveRow, row)
            XCTAssertEqual(row.frame.height, 0, "neither the steps nor the thought take room")
            XCTAssertEqual(chat.working.stepsAreOpen, false, "a press opens them")
        }
        // Over: still one line.
        turn.stop()
        let over = page([person("Go"), entry(.activity(turn)), said("Good.")])
        XCTAssertEqual(over.rows[1].frame.height, AgentPaneActivityRow.headerHeight)
    }

    func testAnswersAreNoWiderThanReadsWell() {
        let long = String(repeating: "word ", count: 400)
        let rows = page([person("Go"), said(long)], width: 1_400).rows
        XCTAssertGreaterThan(rows[1].frame.width, 1_000, "the row is the column")
        XCTAssertLessThanOrEqual(rows[1].subviews.map(\.frame.width).max() ?? 0, 760)
        XCTAssertEqual(AgentPaneStyle(kind: .page).bodySize, 15)
        XCTAssertEqual(AgentPaneStyle.side.bodySize, 14, "a little smaller beside a web page")
    }

    func testAPageNamesThreadsWithoutTheirIds() {
        func quiet(_ entries: [AgentPaneEntry]) -> [String] {
            (ProjectNoteLine.lines(entries)[0]?.quietPieces ?? []).map { piece in
                switch piece {
                case .text(let words): words
                case .thread(let thread, _): thread.plainName
                }
            }
        }
        XCTAssertEqual(quiet([started("t1"), started("t2")]), ["Started ", "Title t1", " and ", "Title t2"])
        XCTAssertEqual(quiet([reported("t3")]), ["Title t3"], "the arrow says it came from there")
        XCTAssertEqual(quiet([asked("t3", "Check the footer")]), ["Asked ", "Title t3", ": Check the footer"])
        let row = page([reported("t3")]).noteRows.first
        XCTAssertEqual(row?.accessibilityValue() as? String, "t3 · Title t3 reported back", "VoiceOver still has the whole line")
    }

    func testAChatThatMovesToThePageIsDrawnAnewInPlace() {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
        transcript.reload([person("Go"), worked(1), reported("t1"), said("Good.")])
        let rows = transcript.rows
        let beside = rows.map(\.frame)
        XCTAssertEqual(rows[1].frame.height, 0, "the note's line opens the steps")
        transcript.style = AgentPaneStyle(kind: .page, tint: nil)
        transcript.layoutSubtreeIfNeeded()
        XCTAssertTrue(zip(rows, transcript.rows).allSatisfy { $0 === $1 }, "the same rows")
        XCTAssertEqual(rows[1].frame.height, 0)
        XCTAssertEqual(rows[0].frame.minY, 36)
        XCTAssertGreaterThan(rows[3].frame.height, beside[3].height, "larger text")
        transcript.style = .side
        transcript.layoutSubtreeIfNeeded()
        XCTAssertEqual(rows.map(\.frame), beside, "and back")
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

    func testWaitingAskPersonQuestionsPersistAcrossSaveAndReload() throws {
        let question = AgentChatQuestion(header: "Deploy", text: "Ship to staging?",
                                         options: [.init(label: "Yes"), .init(label: "Wait")], allowsOther: true)
        let record = ProjectChatRecord(key: UUID(), projectID: UUID(), role: .thread, kind: .claude,
                                       sessionID: "s1", waitingQuestions: [question], updatedAt: Date())
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(ProjectChatRecord.self, from: data)
        XCTAssertEqual(decoded.waitingQuestions, [question])

        let choice = AgentPaneAgentChoice(kind: .claude, displayName: "Claude Code", isAvailable: true,
                                          unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, resume: AgentPaneResume(id: "s1", cwd: nil, title: "Thread"), isProjectChat: true)
        chat.restoreWaitingQuestions(decoded.waitingQuestions ?? [])
        XCTAssertEqual(chat.waitingAskPersonQuestions, [question])
        XCTAssertTrue(chat.needsAnswer)
        chat.close()
    }

    func testRunningActivitySavesAsStoppedNotWorked() {
        var running = AgentPaneActivity()
        XCTAssertEqual(running.summary, "Working…")
        let storedRunning = ProjectChatStore.stored([AgentPaneEntry(id: 0, kind: .activity(running))])
        XCTAssertEqual(storedRunning.first?.type, "activity")
        XCTAssertEqual(storedRunning.first?.text, "Stopped")

        running.stop(interrupted: true)
        XCTAssertEqual(running.summary, "Stopped")

        var finished = AgentPaneActivity()
        finished.stop()
        XCTAssertEqual(finished.summary, "Worked")
        let storedFinished = ProjectChatStore.stored([AgentPaneEntry(id: 0, kind: .activity(finished))])
        XCTAssertEqual(storedFinished.first?.text, "Worked")

        let legacy = ProjectChatStore.kinds([ProjectChatRecord.Entry(type: "activity", text: "Working…")])
        guard case .notice(let restoredText, false)? = legacy.first?.kind else {
            return XCTFail("expected restored notice")
        }
        XCTAssertEqual(restoredText, "\(ProjectChatStore.savedStepsPrefix)Stopped")
    }

    func testOpenFormsPersistPartiallyAnsweredScrubSecretsAndRestoreFormPath() throws {
        let q0 = AgentChatQuestion(header: "Env", text: "Which environment?", options: [.init(label: "Alpha"), .init(label: "Beta")], allowsOther: true)
        let q1 = AgentChatQuestion(header: "Token", text: "API token?", options: [], allowsOther: true, isSecret: true)
        let q2 = AgentChatQuestion(header: "Deploy", text: "Start now?", options: [.init(label: "Yes"), .init(label: "No")], allowsOther: false)
        let savedForm = ProjectChatRecord.SavedOpenForm(
            id: "call-1",
            text: "Three quick questions",
            questions: [q0, q1, q2],
            answers: [["Alpha"], ["should-never-persist"], nil],
            askedIndices: [0, 1],
            index: 1,
            entryIndex: 0
        )
        let record = ProjectChatRecord(
            key: UUID(),
            projectID: UUID(),
            role: .thread,
            kind: .codex,
            sessionID: "s-open-form",
            waitingForms: [savedForm],
            updatedAt: Date(),
            entries: [ProjectChatRecord.Entry(type: "agent", text: "Three quick questions")]
        )
        let decoded = try JSONDecoder().decode(ProjectChatRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded.waitingForms?.count, 1)

        // Legacy records without waitingForms still decode cleanly.
        let legacyRecord = ProjectChatRecord(key: UUID(), projectID: UUID(), role: .thread, kind: .codex, updatedAt: Date())
        let legacyDecoded = try JSONDecoder().decode(ProjectChatRecord.self, from: JSONEncoder().encode(legacyRecord))
        XCTAssertNil(legacyDecoded.waitingForms)

        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let chat = AgentPaneChat(choice: choice, resume: AgentPaneResume(id: "s-open-form", cwd: nil, title: "Thread"), isProjectChat: true)
        chat.restoredEntries = ProjectChatStore.kinds(decoded.entries)
        chat.showSavedEntries()
        chat.restoreWaitingOpenForms(decoded.waitingForms ?? [])

        XCTAssertEqual(chat.pendingPermission?.form, "asked-call-1")
        XCTAssertEqual(chat.pendingPermission?.question?.text, "API token?")
        XCTAssertTrue(chat.entries[0].isOnCard)

        // Snapshot scrubs the secret question's answer while keeping Q0's progress.
        let snapshot = chat.waitingOpenForms(in: chat.entriesToSave)
        XCTAssertEqual(snapshot.count, 1)
        XCTAssertEqual(snapshot[0].answers, [["Alpha"], nil, nil])
        XCTAssertEqual(snapshot[0].askedIndices, [0])
        XCTAssertEqual(snapshot[0].index, 1)
        XCTAssertEqual(snapshot[0].entryIndex, 0)

        // Answer Q1 (secret) then Q2 through the form-specific path.
        chat.answerQuestion(requestID: chat.pendingPermission?.id, words: ["my-secret-value"])
        XCTAssertEqual(chat.pendingPermission?.form, "asked-call-1")
        XCTAssertEqual(chat.pendingPermission?.question?.text, "Start now?")
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "choice.0")
        XCTAssertNil(chat.pendingPermission)
        XCTAssertTrue(chat.waitingOpenForms(in: chat.entriesToSave).isEmpty)

        // The "You answered" card includes Q0's pre-relaunch answer and never reveals Q1's secret value.
        let answeredCard = chat.entries.compactMap { entry -> AgentPaneCard? in
            if case .card(let card) = entry.kind, case .answered = card.kind { return card }
            return nil
        }.last
        guard case .answered(_, let answers)? = answeredCard?.kind else {
            return XCTFail("expected You answered card")
        }
        XCTAssertEqual(answers.first?.words, ["Alpha"])
        XCTAssertFalse(answers.flatMap(\.words).contains("my-secret-value"))

        // Resolved threads clear waiting questions/forms.
        let resolvedKey = UUID()
        let savedWaiting = ProjectChatRecord(
            key: resolvedKey, projectID: UUID(), role: .thread, kind: .codex,
            waitingQuestions: [q0], waitingForms: [savedForm], updatedAt: Date()
        )
        ProjectChatStore.save(savedWaiting)
        ProjectCoordinator.resolve(record: resolvedKey, note: "Done")
        XCTAssertNil(ProjectChatStore.record(resolvedKey)?.waitingQuestions)
        XCTAssertNil(ProjectChatStore.record(resolvedKey)?.waitingForms)
        ProjectChatStore.remove(resolvedKey)

        // Closed chats ignore restoreWaitingOpenForms.
        chat.close()
        chat.restoreWaitingOpenForms([savedForm])
        XCTAssertNil(chat.pendingPermission)
    }

    func testRestoredFormRewindsToScrubbedSecretAndPreservesMixedQueueOrder() {
        let secretQ = AgentChatQuestion(header: "Token", text: "Enter secret?", options: [], allowsOther: true, isSecret: true)
        let middleQ = AgentChatQuestion(header: "Env", text: "Which env?", options: [.init(label: "Alpha"), .init(label: "Beta")], allowsOther: true)
        let finalQ = AgentChatQuestion(header: "Deploy", text: "Ship?", options: [.init(label: "Yes"), .init(label: "No")], allowsOther: false)

        // User answered the secret at index 0 and middle at index 1, advancing to index 2 before quitting.
        let pastSecretForm = ProjectChatRecord.SavedOpenForm(
            id: "call-rewind",
            text: "Deploy steps",
            questions: [secretQ, middleQ, finalQ],
            answers: [["should-be-scrubbed"], ["Alpha"], nil],
            askedIndices: [0, 1],
            index: 2,
            entryIndex: nil
        )
        let choice = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let rewindChat = AgentPaneChat(choice: choice, resume: AgentPaneResume(id: "s-rewind", cwd: nil, title: "Rewind"), isProjectChat: true)
        rewindChat.restoreWaitingOpenForms([pastSecretForm])
        XCTAssertEqual(rewindChat.pendingPermission?.form, "asked-call-rewind")
        XCTAssertEqual(rewindChat.pendingPermission?.question?.text, "Enter secret?",
                       "must rewind to scrubbed earlier secret step instead of silently skipping it")

        // Mixed queue order: openForm first, standalone ask_person second.
        let standalone = AgentChatQuestion(header: "Note", text: "Any note?", options: [.init(label: "None")], allowsOther: true)
        let orderChat = AgentPaneChat(choice: choice, resume: AgentPaneResume(id: "s-order", cwd: nil, title: "Order"), isProjectChat: true)
        orderChat.restoreWaitingOpenForms([pastSecretForm])
        XCTAssertTrue(orderChat.askPerson(standalone, persists: false))
        let state = orderChat.waitingState(in: orderChat.entriesToSave)
        XCTAssertEqual(state.order, ["f:0", "q:0"])

        let restoredOrder = AgentPaneChat(choice: choice, resume: AgentPaneResume(id: "s-order-2", cwd: nil, title: "Order2"), isProjectChat: true)
        restoredOrder.restoreWaitingState(questions: state.questions, forms: state.forms, order: state.order)
        XCTAssertEqual(restoredOrder.permissionQueue.count, 2)
        XCTAssertEqual(restoredOrder.permissionQueue[0].form, "asked-call-rewind")
        XCTAssertNil(restoredOrder.permissionQueue[1].form)
        XCTAssertEqual(restoredOrder.permissionQueue[1].question?.text, "Any note?")

        rewindChat.close()
        orderChat.close()
        restoredOrder.close()
    }

    func testReadReportsConsumesMatchingInboxNotes() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("aere-inbox-\(UUID().uuidString)", isDirectory: true)
        let prevFolder = ProjectInbox.folderOverride
        ProjectInbox.folderOverride = temp
        ProjectSpaces.resetForTests()
        let project = AereProjects.create(name: "Reports", icon: .stamp(.star, .ink), folders: [],
                                          coordinator: nil, profileID: UUID())
        let restartedProject = AereProjects.create(name: "Restarted", icon: .stamp(.star, .ink), folders: [],
                                                   coordinator: nil, profileID: UUID())
        defer {
            ProjectSpaces.resetForTests()
            ProjectInbox.flushNow()
            ProjectInbox.folderOverride = prevFolder
            if AereProjects.project(project.id) != nil { AereProjects.delete(project.id) }
            if AereProjects.project(restartedProject.id) != nil { AereProjects.delete(restartedProject.id) }
            try? FileManager.default.removeItem(at: temp)
        }

        let codex = AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])
        let t1 = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        t1.projectSpaceID = project.id
        t1.projectThreadNumber = 1
        t1.rename("First")
        let t2 = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        t2.projectSpaceID = project.id
        t2.projectThreadNumber = 2
        t2.rename("Second")

        ProjectSpaces.addReport(from: t1, text: "First report done.")
        ProjectSpaces.addReport(from: t2, text: "Stuck waiting on API.", isStuck: true)
        ProjectInbox.tellCoordinator(about: t2, what: "failed", text: "Process exited")
        XCTAssertEqual(ProjectInbox.waitingNotes(in: project.id).count, 3)

        // Reading only the newest report removes only that report's pending notice.
        let one = ProjectMCPTools.readReports(in: project.id, ["last": 1])
        let oneText = ((one["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(oneText.contains("Stuck waiting on API."), oneText)
        let afterOne = ProjectInbox.waitingNotes(in: project.id)
        XCTAssertEqual(afterOne.count, 2, "\(afterOne)")
        XCTAssertTrue(afterOne.contains { $0.contains("First report done.") })
        XCTAssertTrue(afterOne.contains { $0.contains("failed. Outcome: Process exited") })

        // Reading all reports clears the remaining report notice while keeping non-report notices.
        _ = ProjectMCPTools.readReports(in: project.id, ["last": 10])
        let afterAll = ProjectInbox.waitingNotes(in: project.id)
        XCTAssertEqual(afterAll.count, 1, "\(afterAll)")
        XCTAssertTrue(afterAll[0].contains("failed. Outcome: Process exited"), afterAll[0])

        // Legacy string-only entries have no reportID provenance (report history trims independently of notes),
        // so read_reports leaves them pending instead of guessing by rendered text.
        let t3 = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        t3.projectSpaceID = restartedProject.id
        t3.projectThreadNumber = 3
        t3.rename("Restored")
        let restored = ProjectSpaces.Report(chatKey: t3.projectKey, from: "Restored · Codex", text: "Restored summary.", at: Date())
        let legacySaved = ProjectInbox.Saved(
            projectID: restartedProject.id,
            notes: [ProjectInbox.noteLine(thread: "t3 · Restored", agent: "Codex", what: "reported", waits: false, outcome: "Restored summary.")],
            noteEntries: nil,
            reports: [restored]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try encoder.encode(legacySaved).write(to: temp.appendingPathComponent("\(restartedProject.id.uuidString).json"))
        ProjectSpaces.resetForTests()
        ProjectInbox.loadNow()
        XCTAssertEqual(ProjectInbox.waitingNotes(in: restartedProject.id).count, 1)
        _ = ProjectMCPTools.readReports(in: restartedProject.id, ["last": 1])
        XCTAssertEqual(ProjectInbox.waitingNotes(in: restartedProject.id).count, 1, "legacy string-only line without reportID stays pending")

        // Surviving legacy failure line preserves problem state across consuming another report AND across save/reload,
        // including when the thread title itself contains `" Outcome: "`.
        let legacyFailID = UUID()
        let legacyFailSaved = ProjectInbox.Saved(
            projectID: legacyFailID,
            notes: [ProjectInbox.noteLine(thread: "t9 · Build Outcome: macOS", agent: "Codex", what: "failed", waits: false, outcome: "Exit 1")],
            noteEntries: nil,
            reports: [],
            hasProblem: true
        )
        try encoder.encode(legacyFailSaved).write(to: temp.appendingPathComponent("\(legacyFailID.uuidString).json"))
        ProjectSpaces.resetForTests()
        ProjectInbox.loadNow()
        XCTAssertTrue(ProjectInbox.pendingHasProblem(in: legacyFailID))
        let newer = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        newer.projectSpaceID = legacyFailID
        newer.projectThreadNumber = 10
        newer.rename("Newer")
        ProjectSpaces.addReport(from: newer, text: "Unrelated ok report.")
        _ = ProjectMCPTools.readReports(in: legacyFailID, ["last": 1])
        XCTAssertEqual(ProjectInbox.waitingNotes(in: legacyFailID).count, 1, "legacy failed line stays pending")
        XCTAssertTrue(ProjectInbox.pendingHasProblem(in: legacyFailID), "legacy problem state survives partial consumption")
        ProjectInbox.saveNow(legacyFailID)
        ProjectInbox.flushNow()
        ProjectSpaces.resetForTests()
        ProjectInbox.loadNow()
        XCTAssertTrue(ProjectInbox.pendingHasProblem(in: legacyFailID), "legacy problem state survives structured save and reload")

        // Mixed legacy batch: a successful report whose outcome contains `") failed. Outcome: "` must not inherit
        // `isProblem` once the actual failed thread is deleted.
        let legacyMixedID = UUID()
        let legacyMixedSaved = ProjectInbox.Saved(
            projectID: legacyMixedID,
            notes: [
                ProjectInbox.noteLine(thread: "t9 · Build Outcome: macOS", agent: "Codex", what: "failed", waits: false, outcome: "Exit 1"),
                ProjectInbox.noteLine(thread: "t2 · Build", agent: "Codex", what: "reported", waits: false,
                                      outcome: "Old attempt (worker) failed. Outcome: retry passed"),
            ],
            noteEntries: nil,
            reports: [],
            hasProblem: true
        )
        try encoder.encode(legacyMixedSaved).write(to: temp.appendingPathComponent("\(legacyMixedID.uuidString).json"))
        ProjectSpaces.resetForTests()
        ProjectInbox.loadNow()
        XCTAssertTrue(ProjectInbox.pendingHasProblem(in: legacyMixedID))
        ProjectInbox.forget(thread: UUID(), label: "t9", in: legacyMixedID)
        XCTAssertEqual(ProjectInbox.waitingNotes(in: legacyMixedID).count, 1)
        XCTAssertFalse(ProjectInbox.pendingHasProblem(in: legacyMixedID),
                       "successful report with ') failed. Outcome: ' in outcome text must not keep problem flag")

        // Duplicate & clipped outcomes survive restart with persisted report IDs; rereading never drops the older one.
        let dupProject = AereProjects.create(name: "Dup", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: UUID())
        defer { if AereProjects.project(dupProject.id) != nil { AereProjects.delete(dupProject.id) } }
        ProjectSpaces.resetForTests()
        let t4 = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        t4.projectSpaceID = dupProject.id
        t4.projectThreadNumber = 4
        t4.rename("Clipped")
        let sharedPrefix = String(repeating: "A", count: ProjectInbox.noteCharacters + 20)
        ProjectSpaces.addReport(from: t4, text: sharedPrefix + " FIRST")
        ProjectSpaces.addReport(from: t4, text: sharedPrefix + " SECOND")
        ProjectInbox.saveNow(dupProject.id)
        ProjectInbox.flushNow()
        ProjectSpaces.resetForTests()
        ProjectInbox.loadNow()
        XCTAssertEqual(ProjectInbox.waitingNoteEntries(in: dupProject.id).count, 2)
        _ = ProjectMCPTools.readReports(in: dupProject.id, ["last": 1])
        XCTAssertEqual(ProjectInbox.waitingNoteEntries(in: dupProject.id).count, 1, "only newest report removed")
        _ = ProjectMCPTools.readReports(in: dupProject.id, ["last": 1])
        XCTAssertEqual(ProjectInbox.waitingNoteEntries(in: dupProject.id).count, 1, "rereading never drops the older colliding report")

        // Partial consumption recomputes sender and problem/urgency state from surviving entries, not outcome text.
        let stateProject = AereProjects.create(name: "State", icon: .stamp(.star, .ink), folders: [], coordinator: nil, profileID: UUID())
        defer { if AereProjects.project(stateProject.id) != nil { AereProjects.delete(stateProject.id) } }
        ProjectSpaces.resetForTests()
        let s1 = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        s1.projectSpaceID = stateProject.id
        s1.projectThreadNumber = 1
        s1.rename("StuckOne")
        let s2 = AgentPaneChat(choice: codex, workplace: .sameFolder(temp), isProjectChat: true)
        s2.projectSpaceID = stateProject.id
        s2.projectThreadNumber = 2
        s2.rename("QuietTwo")
        ProjectSpaces.addReport(from: s2, text: "Mentioned is stuck. and failed. in outcome text.")
        ProjectSpaces.addReport(from: s1, text: "Actually stuck.", isStuck: true)
        XCTAssertTrue(ProjectInbox.pendingHasProblem(in: stateProject.id))
        XCTAssertNotNil(ProjectInbox.pendingUrgent(in: stateProject.id))
        XCTAssertEqual(Set(ProjectInbox.pendingHeldFrom(in: stateProject.id).keys), [s1.projectKey, s2.projectKey])
        _ = ProjectMCPTools.readReports(in: stateProject.id, ["last": 1]) // consumes s1's stuck report
        XCTAssertFalse(ProjectInbox.pendingHasProblem(in: stateProject.id), "problem flag cleared despite surviving outcome text")
        XCTAssertNil(ProjectInbox.pendingUrgent(in: stateProject.id), "urgent flag cleared despite surviving outcome text")
        XCTAssertEqual(Set(ProjectInbox.pendingHeldFrom(in: stateProject.id).keys), [s2.projectKey])
        XCTAssertEqual(ProjectInbox.pendingHeardThemselves(in: stateProject.id), [s2.projectKey])
    }
}
