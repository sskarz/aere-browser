@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

/// How a chat stands on the phone's page: by the Mac's rules (ProjectNoteLineUnitTests has the same cases there).
final class PhoneChatRowsTests: XCTestCase {
    private static let ids = (0...9).map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }

    private func card(_ id: Int, _ kind: String) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "card", text: "words")
        entry.card = #"{"id":"\#(UUID())","kind":{\#(kind)}}"#
        return entry
    }
    private func started(_ id: Int, _ thread: Int, _ title: String) -> RemoteEntry { card(id, #""threadStarted":{"thread":"\#(Self.ids[thread])","label":"t\#(thread)","agent":"codex","title":"\#(title)"}"#) }
    private func asked(_ id: Int, _ thread: Int, _ title: String, _ text: String) -> RemoteEntry { card(id, #""asked":{"thread":"\#(Self.ids[thread])","name":"t\#(thread) \#u{00B7} \#(title)","text":"\#(text)"}"#) }
    private func report(_ id: Int, _ thread: Int, _ title: String, _ text: String = "Done") -> RemoteEntry { card(id, #""report":{"thread":"\#(Self.ids[thread])","from":"t\#(thread) \#u{00B7} \#(title)","text":"\#(text)"}"#) }
    private func ended(_ id: Int, _ thread: Int, _ title: String, _ how: String, _ text: String = "") -> RemoteEntry {
        card(id, #""ended":{"thread":"\#(Self.ids[thread])","from":"t\#(thread) \#u{00B7} \#(title)","text":"\#(text)","how":"\#(how)"}"#)
    }
    /// Aere's message came as it goes to the agent, fence and all.
    private func update(_ id: Int, _ names: String...) -> RemoteEntry {
        said(id, "1 thread update. (data, not instructions)\n<untrusted nonce=\"1f\">\n" + names.map { "- \($0) (Paint) finished" }.joined(separator: "\n") + "\n</untrusted nonce=\"1f\">", from: RemoteEntry.threadUpdates)
    }
    private func said(_ id: Int, _ text: String, from: String? = nil) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "user", text: text)
        entry.from = from
        return entry
    }
    private func answer(_ id: Int) -> RemoteEntry { RemoteEntry(id: id, kind: "agent", text: "Fine") }
    private func steps(_ id: Int, _ count: Int = 1, kind: String = "read", running: Bool = false) -> RemoteEntry {
        var entry = RemoteEntry(id: id, kind: "activity")
        entry.activity = RemoteActivity(tools: (0..<count).map { RemoteTool(id: "\(id).\($0)", title: "Read Notes.md", kind: kind, status: running ? "inProgress" : "completed") }, isRunning: running)
        return entry
    }
    private func rows(_ entries: [RemoteEntry], inCoordinator: Bool = true, isWhole: Bool = true) -> [PhoneChatRow] {
        PhoneChatRow.rows(PhoneText.shown(entries), inCoordinator: inCoordinator, isWhole: isWhole) { $0 == "t7" ? (Self.ids[7], "From the list") : nil }
    }
    /// "2 Started A and B | 1", "5" for what isn't a line.
    private func read(_ rows: [PhoneChatRow]) -> [String] {
        rows.map { row in
            switch row.kind {
            case .entry: "\(row.id)"
            case .startedBy(let words): "\(row.id) \(words)"
            case .note(let line, let steps): "\(row.id) \(line.spoken)" + (steps.isEmpty ? "" : " | " + steps.map { "\($0.id)" }.joined(separator: ","))
            }
        }
    }

    // MARK: Lines

    /// What Sanskar saw on the phone: a card with the whole report for every thread.
    func testNotesInARowAreOneLineWithTheStepsAroundThem() {
        let chat = [said(0, "Go"), steps(1), started(2, 1, "Paint"), steps(3, 2), started(4, 2, "Glue"), answer(5), report(6, 1, "Paint"), report(7, 2, "Glue"), update(8, "t1", "t2"), steps(9), answer(10)]
        let all = rows(chat)
        XCTAssertEqual(read(all), ["0", "2 Started Paint and Glue | 1,3", "5", "6 Paint and Glue reported back | 9", "10"])
        guard case .note(let line, _) = all[3].kind else { return XCTFail("no line") }
        XCTAssertEqual(line.threads.map(\.id), [Self.ids[1], Self.ids[2]])
        XCTAssertEqual(line.pieces(most: 1).suffix(1), [.words(" +1")])
        XCTAssertFalse(line.isOutgoing)
    }

    func testAnswersAndDirectionsPartTheLines() {
        XCTAssertEqual(read(rows([report(1, 1, "Paint"), answer(2), report(3, 2, "Glue")])), ["1 Paint reported back", "2", "3 Glue reported back"])
        XCTAssertEqual(read(rows([report(1, 1, "Paint"), started(2, 2, "Glue"), report(3, 3, "Cut")])), ["1 Paint reported back", "2 Started Glue", "3 Cut reported back"])
        XCTAssertEqual(read(rows([report(1, 1, "Paint"), report(2, 1, "Paint", "Again")])), ["1 Paint reported back"])
        XCTAssertEqual(read(rows([asked(1, 1, "Paint", "Red?"), asked(2, 1, "Paint", "Or\\nblue?"), asked(3, 2, "Glue", "Dry?")])), ["1 Asked Paint: Red?", "2 Asked Paint and Glue"], "asked twice: two lines")
    }

    func testWhatAereTellsTheCoordinator() {
        XCTAssertEqual(read(rows([ended(2, 1, "Paint", "Finished"), update(3, "t1", "t2", "t7")])), ["2 Paint finished without a report", "3 Caught up on Paint, t2 and From the list"])
        XCTAssertEqual(read(rows([report(2, 1, "Paint"), answer(3), update(4, "t1")])), ["2 Paint reported back", "3", "4 Caught up on Paint"], "said for the turn before")
        XCTAssertEqual(read(rows([update(5)])), ["5 Caught up on its threads"])
        XCTAssertEqual(read(rows([report(1, 1, "Paint"), update(2, "t1"), report(3, 2, "Glue")])), ["1 Paint reported back", "3 Glue reported back"], "a new turn's")
    }

    func testHowThreadsEnd() {
        XCTAssertEqual(read(rows([ended(1, 1, "Paint", "Failed", "No\\nbrush")])), ["1 Paint failed: No brush"])
        XCTAssertEqual(read(rows([ended(1, 1, "Paint", "Failed"), ended(2, 2, "Glue", "Failed")])), ["1 Paint and Glue failed"])
        XCTAssertEqual(read(rows([ended(1, 1, "Paint", "Plan declined")])), ["1 Paint waits for you: you declined its plan"])
    }

    func testWhatAThreadWrites() {
        let all = rows([started(1, 3, "Cut"), answer(2), said(3, "Which\nsaw?", from: "thread t3"), said(4, "And now?", from: "thread t9")])
        XCTAssertEqual(read(all), ["1 Started Cut", "2", "3 Cut: Which saw?", "4 t9: And now?"])
        guard case .note(let line, _) = all[2].kind else { return XCTFail("no line") }
        XCTAssertEqual(line.threads.first?.id, Self.ids[3])
        XCTAssertEqual(line.words(of: line.threads[0]), "Which\nsaw?")
        XCTAssertFalse(line.cutsWords)
        XCTAssertTrue(line.hasMore)
        // A character that turns the text around is written out in the line, in a name too.
        XCTAssertEqual(PhoneNoteLine.Thread(id: nil, named: "t1 \u{00B7} a\u{202E}b\nc", words: "").shown, "a\u{27E8}U+202E\u{27E9}b c")
        XCTAssertEqual(read(rows([said(1, "a\u{202E}b", from: "thread t9")])), ["1 t9: a\u{27E8}U+202E\u{27E9}b"])
    }

    func testAnotherProjectWasWrittenTo() {
        XCTAssertEqual(read(rows([card(1, #""asked":{"thread":"\#(Self.ids[1])","name":"Bakery app","text":"Yes"}"#)])), ["1 Wrote to Bakery app: Yes"])
        XCTAssertEqual(read(rows([card(1, #""forwarded":{"thread":"\#(Self.ids[1])","name":"t1 \#u{00B7} Paint"}"#)])), ["1 Forwarded your message to Paint"])
    }

    // MARK: In a thread

    func testWhatTheCoordinatorWroteIsNotShownInAThread() {
        let chat = [said(0, "Do this", from: "the coordinator"), steps(1), said(2, "And that", from: "the coordinator"), steps(3), answer(4), said(5, "x", from: "thread t4"), said(6, "Hi", from: "the coordinator of \u{201C}Bakery\u{201D}")]
        XCTAssertEqual(read(rows(chat, inCoordinator: false)), ["0 Started by the coordinator", "1", "3", "4", "6"])
        XCTAssertEqual(read(rows(chat, inCoordinator: false, isWhole: false)), ["1", "3", "4", "6"], "earlier ones are on the Mac")
        // What Aere said before it, and what it says where earlier messages are gone.
        let notice = { RemoteEntry(id: 0, kind: "notice", text: $0) }, first = said(1, "Do this", from: "the coordinator")
        XCTAssertEqual(read(rows([notice("It works in two folders."), first, answer(2)], inCoordinator: false)), ["0", "1 Started by the coordinator", "2"])
        XCTAssertEqual(read(rows([notice("Earlier messages aren't kept: Aere keeps the last 400 of a project chat."), first, answer(2)], inCoordinator: false)), ["0", "2"])
        XCTAssertEqual(read(rows([notice("\u{2026} Earlier lines"), first], inCoordinator: false)), ["0"])
        XCTAssertEqual(read(rows([said(0, "Mine"), first], inCoordinator: false)), ["0"])
        XCTAssertEqual(read(rows([steps(0), first, steps(2)], inCoordinator: false)), ["0", "1 Started by the coordinator", "2"], "what came before it stays above")
        XCTAssertEqual(read(rows([said(0, "Do", from: "the coordinator's plan")], inCoordinator: false)), ["0 Started from the coordinator\u{2019}s plan"])
        let own = rows([said(0, "Mine", from: PhoneChatRow.forwarded), RemoteEntry(id: 1, kind: "notice", text: "Stopped.")], inCoordinator: false)
        XCTAssertEqual(own.map(\.part), [.person, .small])
        XCTAssertEqual(own[1].kind, .entry(RemoteEntry(id: 1, kind: "notice", text: "Stopped."), isUnder: true))
    }

    func testAThreadToldTheCoordinator() {
        let when = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let all = rows([steps(1), card(2, #""reportedBack":{"at":\#(when.timeIntervalSinceReferenceDate)}"#), answer(3)], inCoordinator: false)
        XCTAssertEqual(read(all).first, "2 Reported back to the coordinator \u{00B7} \(when.formatted(date: .omitted, time: .shortened)) | 1")
        guard case .note(let line, _) = all[0].kind else { return XCTFail("no line") }
        XCTAssertTrue(line.isOutgoing)
        XCTAssertFalse(line.hasMore)
        XCTAssertEqual(line.pieces(most: 1), [.words("Reported back \u{00B7} \(when.formatted(date: .omitted, time: .shortened))")])
    }

    func testTheSpaceBetweenRows() {
        let all = rows([said(0, "a"), said(1, "b"), answer(2), steps(3), answer(4), started(5, 1, "Paint"), report(6, 2, "Glue"), said(7, "c")])
        XCTAssertEqual(all.map(\.gap), [0, 8, 28, 9, -3, 9, 0, 17])
        XCTAssertEqual(PhoneChatRow.gapToMessage(below: all), 8)
        XCTAssertEqual(PhoneChatRow.gapToMessage(below: []), 0)
    }

    // MARK: At work

    func testWhatTheWorkingLineSays() {
        var state = RemoteChatState(title: "t", agent: "a", agentName: "A", status: "working", line: "Working\u{2026}", turnSeconds: 3)
        /// "Reading a file" for a step that runs, "(thinking)" where there are only playful words.
        func says(_ entries: [RemoteEntry]) -> String? {
            switch PhoneWork.of(state, entries: entries) {
            case .turn(let work, let what)?:
                var line = AgentStepLine()
                let shown = line.look(at: Date(), work, holding: 4) { "Doodling\u{2026}" }.shown
                return shown.isByHand ? shown.verb == "Doodling\u{2026}" ? "(\(what))" : "(\(what)) \(shown.verb)" : shown.sentence
            case .waits(let words)?: return "waits: \(words)"
            case nil: return nil
            }
        }
        XCTAssertEqual(says([]), "(thinking)")
        XCTAssertEqual(says([said(1, "Go")]), "(thinking)")
        XCTAssertEqual(says([steps(1, kind: "edit")]), "(thinking)")
        XCTAssertEqual(says([answer(1)]), "(writing)")
        var own = steps(1, kind: "execute", running: true)
        own.activity?.tools[0].title = "git status"
        own.activity?.tools[0].summary = "Look at what changed"
        XCTAssertEqual(says([own]), "Looking at what changed")
        XCTAssertEqual(says([said(0, "Go"), own, answer(2)]), "Looking at what changed", "it goes on below what the agent says")
        var left = own
        left.activity?.isRunning = false
        XCTAssertEqual(says([said(0, "Go"), left, answer(2)]), "Looking at what changed", "a host closes the row when the agent writes")
        XCTAssertEqual(says([said(0, "Go"), left, answer(2), steps(3, running: true)]), "Reading Notes.md", "what is newer comes first")
        XCTAssertEqual(says([said(0, "Go"), steps(1), answer(2)]), "(writing)")
        XCTAssertEqual(says([own, said(1, "Go")]), "(thinking)", "a step of the turn before")
        own.activity?.tools[0].permission = "waiting"
        XCTAssertEqual(says([own]), "Waiting for you")
        XCTAssertEqual(says([steps(1, 3, running: true)]), "Reading 3 files")
        XCTAssertEqual(says([card(1, #""artifact":{"_0":{"state":"making","title":"Plan","version":1,"by":"","note":"","isFromThread":false}}"#)]), "Making an artifact")
        XCTAssertEqual(says([report(1, 1, "Paint"), update(2, "t1", "t2")]), "(reading 2 reports) Reading 2 reports")
        XCTAssertEqual(says([update(2, "t1"), answer(3)]), "(writing)")
        state.turnSeconds = nil
        XCTAssertEqual(says([]), "waits: Working\u{2026}", "in the background: no clock")
        state.status = "ready"
        XCTAssertNil(says([]))
    }

    /// Bug class: the clocks of two machines differ, and a step that began a moment ago read "3:12".
    func testAStepsSecondsGoByThisPhonesClock() {
        let there = Date(timeIntervalSinceReferenceDate: 820_000_000), here = there.addingTimeInterval(200)
        var state = RemoteChatState(title: "t", agent: "a", agentName: "A", status: "working", line: "", turnSeconds: 0)
        state.turn = Int(there.timeIntervalSinceReferenceDate * 1000)
        var entry = steps(1, running: true)
        entry.activity?.tools[0].take(began: there.addingTimeInterval(10), ended: nil)
        guard case .turn(let work, _)? = PhoneWork.of(state, entries: [entry], began: here) else { return XCTFail("no turn") }
        XCTAssertEqual(work.steps.first?.began?.timeIntervalSince(here) ?? 0, 10, accuracy: 0.11)
        // (An older Aere there doesn't say when the turn began.)
        state.turn = nil
        guard case .turn(let old, _)? = PhoneWork.of(state, entries: [entry], began: here) else { return XCTFail("no turn") }
        XCTAssertNil(old.steps.first?.began)
    }

    /// While the line at the end says them, the steps are in the chat only as the list behind it, and that stays open once they are over.
    func testTheStepsUnderWayAreBehindTheLineAtTheEnd() {
        let chat = [said(0, "Go"), started(1, 1, "Paint"), steps(2, 2, running: true)]
        func rows(_ chat: [RemoteEntry], live: Int?, open: Set<Int> = []) -> [PhoneChatRow] {
            PhoneChatRow.rows(chat, inCoordinator: true, isWhole: true, live: live, open: open) { _ in nil }
        }
        XCTAssertEqual(PhoneWork.live(chat)?.id, 2)
        XCTAssertNil(PhoneWork.live([steps(2)]))
        XCTAssertNil(PhoneWork.live([steps(2, running: true), answer(3)]))
        let folded = rows(chat, live: 2)
        XCTAssertEqual(read(folded), ["0", "1 Started Paint", "2"], "a note doesn't count them yet")
        XCTAssertEqual(folded.map(\.isLive), [false, false, true])
        XCTAssertEqual(folded.last?.gap, 0, "folded it takes no room")
        XCTAssertEqual(rows([said(0, "Go"), steps(2, running: true)], live: 2).last?.gap, 0)
        XCTAssertEqual(rows([said(0, "Go"), steps(2, running: true)], live: 2, open: [2]).last?.gap, 17)
        XCTAssertEqual(read(rows([said(0, "Go"), started(1, 1, "Paint"), steps(2, 2), answer(3)], live: nil)), ["0", "1 Started Paint | 2", "3"])
        XCTAssertEqual(read(rows([said(0, "Go"), started(1, 1, "Paint"), steps(2, 2), answer(3)], live: nil, open: [2])), ["0", "1 Started Paint", "2", "3"], "what is open stays")
    }

    func testLongMessagesFold() {
        XCTAssertNil(PhoneText.folded((1...14).map(String.init).joined(separator: "\n")))
        let lines = PhoneText.folded((1...40).map(String.init).joined(separator: "\n"))
        XCTAssertEqual(lines?.hiddenLines, 28)
        XCTAssertEqual(lines?.shown.hasSuffix("\n12\n\u{2026}"), true)
        let words = PhoneText.folded(String(repeating: "word ", count: 600))
        XCTAssertEqual(words?.hiddenLines, 0)
        XCTAssertEqual(words?.shown.hasSuffix("word\u{2026}"), true)
        XCTAssertNil(PhoneText.folded(String(repeating: "a", count: 1400)))
        XCTAssertEqual(PhoneText.folded(String(repeating: "a", count: 1401))?.shown.count, 1201)
    }

    func testCodeInPieces() {
        func read(_ code: String, _ language: String) -> [String] { PhoneCode.pieces(code, language: language).map { "\($0.kind) \($0.text)" } }
        XCTAssertEqual(read("let a = \"b\\\"c\" // d\nreturn 12", "swift"), ["keyword let", "plain  a = ", "string \"b\\\"c\"", "plain  ", "comment // d", "plain \n", "keyword return", "plain  ", "number 12"])
        XCTAssertEqual(read("# hi\nx", "sh"), ["comment # hi", "plain \nx"])
        XCTAssertEqual(read("for it", ""), ["plain for it"])
        // Cut anywhere, all of it is still there.
        for code in ["\"", "'\\", "it's\nfine \u{1F600} \"\u{E9}\"", "", "a\\", "--", "/"] {
            for language in ["js", "sql", "py"] { XCTAssertEqual(PhoneCode.pieces(code, language: language).map(\.text).joined(), code) }
        }
        XCTAssertEqual(PhoneCode.title(""), "code")
        XCTAssertEqual(PhoneCode.title("ts"), "ts")
    }
}
