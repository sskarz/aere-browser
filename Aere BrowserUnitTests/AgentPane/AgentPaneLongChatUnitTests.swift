@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (2026-12-27, docs/features/long-chats.md) A long chat makes only the rows near what is in view. Bug class: switching between
/// Tabs and Agents took a second with a chat of 130 questions, because every message was made again each time.
@MainActor
final class AgentPaneLongChatUnitTests: AereUnitTestCase {
    private var id = 0

    private func entry(_ kind: AgentPaneEntry.Kind, from: String? = nil) -> AgentPaneEntry {
        id += 1
        return AgentPaneEntry(id: id, kind: kind, from: from)
    }

    /// Questions with their steps and answers of many heights.
    private func chat(_ questions: Int) -> [AgentPaneEntry] {
        (0..<questions).flatMap { index -> [AgentPaneEntry] in
            let tools = (0...index % 4).map { AgentChatToolCall(id: "call\(index).\($0)", title: "Read file \($0)", kind: "read", status: .completed) }
            var answer = String(repeating: "Some words of answer \(index). ", count: 3 + index * 7 % 40)
            if index % 3 == 0 { answer += "\n\n- one\n- two\n- three" }
            if index % 5 == 0 { answer += "\n\n```swift\nlet a = 1\nlet b = 2\nprint(a + b)\n```" }
            return [entry(.user(text: String(repeating: "Question \(index)? ", count: 1 + index % 9), context: nil)),
                    entry(.activity(AgentPaneActivity(tools: tools, isRunning: false))),
                    entry(.agent(text: answer))]
        }
    }

    private func transcript(_ entries: [AgentPaneEntry], height: CGFloat = 700, hidesRelays: Bool = true) -> AgentPaneTranscriptView {
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 800, height: height))
        transcript.scrollerStyle = .overlay  // (a scroller that takes room would make the rows narrower)
        transcript.style = AgentPaneStyle(kind: .page, tint: .blue)
        transcript.hidesRelays = hidesRelays
        transcript.reload(entries, chat: ObjectIdentifier(self))
        transcript.layoutSubtreeIfNeeded()
        return transcript
    }

    private func made(_ transcript: AgentPaneTranscriptView) -> [AgentPaneRowView] { transcript.rows.filter { !($0 is AgentPaneWaitingRow) } }
    private func visible(_ transcript: AgentPaneTranscriptView) -> NSRect { transcript.contentView.documentVisibleRect }
    /// A row in view that hasn't been made: an empty hole.
    private func holes(_ transcript: AgentPaneTranscriptView) -> Int {
        let visible = visible(transcript)
        return transcript.rows.filter { $0 is AgentPaneWaitingRow && $0.frame.height > 0 && $0.frame.intersects(visible) }.count
    }
    private func scroll(_ transcript: AgentPaneTranscriptView, to y: CGFloat) {
        transcript.contentView.scroll(to: NSPoint(x: 0, y: y))
        transcript.reflectScrolledClipView(transcript.contentView)
    }

    func testALongChatMakesOnlyItsEndWhenItComesIn() {
        let short = transcript(chat(12)), entries = chat(130), long = transcript(entries)
        XCTAssertEqual(long.rows.map(\.entry.id), entries.map(\.id), "every entry has its place")
        XCTAssertLessThan(made(long).count, 45)
        XCTAssertLessThanOrEqual(made(long).count, made(short).count + 15, "as much as a short chat, however long it is")
        XCTAssertTrue(long.rows.last is AgentPaneAgentRow)
        XCTAssertEqual(visible(long).maxY, long.documentView!.frame.height, accuracy: 1, "its end is in view")
        XCTAssertEqual(holes(long), 0)
        XCTAssertTrue(long.rows.filter { $0 is AgentPaneWaitingRow }.allSatisfy { $0.superview == nil })
        // Drawn another way, it still makes no more than it needs.
        long.style = .side
        long.layoutSubtreeIfNeeded()
        XCTAssertLessThan(made(long).count, 60)
        XCTAssertEqual(visible(long).maxY, long.documentView!.frame.height, accuracy: 1)
    }

    func testRowsAreMadeBeforeTheyScrollInAndNothingJumps() throws {
        let transcript = transcript(chat(60))
        var steps = 0
        while visible(transcript).minY > 0, steps < 2_000 {
            steps += 1
            let before = visible(transcript)
            let held = try XCTUnwrap(transcript.rows.first { !$0.isHidden && $0.frame.height > 0 && $0.frame.intersects(before) })
            let place = held.frame.minY - before.minY
            let way = min(90, before.minY)
            scroll(transcript, to: before.minY - way)
            XCTAssertEqual(held.frame.minY - visible(transcript).minY, place + way, accuracy: 1, "step \(steps): what is read moves as far as the wheel says")
            XCTAssertEqual(holes(transcript), 0, "step \(steps)")
        }
        XCTAssertEqual(visible(transcript).minY, 0)
        XCTAssertEqual(made(transcript).count, transcript.rows.count, "all of it was gone through")
        XCTAssertEqual(transcript.rows[0].frame.minY, 36)
        // Read out and tabbed through from top to bottom.
        let order = transcript.documentView!.subviews.compactMap { $0 as? AgentPaneRowView }
        XCTAssertEqual(order.map(\.entry.id), transcript.rows.map(\.entry.id))
    }

    func testAJumpMakesWhatIsThereAndNotWhatIsBetween() {
        let transcript = transcript(chat(130))
        scroll(transcript, to: transcript.documentView!.frame.height * 0.4)
        XCTAssertEqual(holes(transcript), 0)
        XCTAssertLessThan(made(transcript).count, 90)
        scroll(transcript, to: 0)
        XCTAssertEqual(holes(transcript), 0)
        XCTAssertFalse(transcript.rows[0] is AgentPaneWaitingRow)
        XCTAssertEqual(visible(transcript).minY, 0)
    }

    /// The same places as when every row is there from the start (a window as high as the chat).
    func testRowsMadeBitByBitStandAsIfMadeTogether() { standAsIfMadeTogether(hidesRelays: true) }
    /// (There a thread's message is a line, and shares it with the notes next to it.)
    func testRowsMadeBitByBitStandAsIfMadeTogetherInACoordinatorsChat() { standAsIfMadeTogether(hidesRelays: false) }

    private func standAsIfMadeTogether(hidesRelays: Bool) {
        var entries = [entry(.user(text: "The brief\nof many\nlines", context: nil), from: "the coordinator")] + chat(5)
        let thread = UUID()
        func card(_ kind: AgentPaneCard.Kind) -> AgentPaneEntry { entry(.card(AgentPaneCard(kind: kind))) }
        func steps() -> AgentPaneEntry { entry(.activity(AgentPaneActivity(tools: [.init(id: "s", title: "Read", kind: "read", status: .completed)], isRunning: false))) }
        for round in 0..<12 {
            entries += [entry(.user(text: "Go \(round)", context: nil)), entry(.notice(text: "Stopped.", isProblem: false)), steps(),
                        card(.threadStarted(thread: thread, label: "t1", agent: .claude, title: "Title")), steps(),
                        entry(.user(text: "Psst", context: nil), from: "thread t1"),
                        card(.report(thread: thread, from: "t1 · Title", text: "Done.")), entry(.agent(text: "Good \(round)."))]
            entries += chat(3)
        }
        let whole = transcript(entries, height: 60_000, hidesRelays: hidesRelays)
        XCTAssertEqual(made(whole).count, entries.count)
        let bits = transcript(entries, hidesRelays: hidesRelays)
        XCTAssertLessThan(made(bits).count, 60)
        while visible(bits).minY > 0 { scroll(bits, to: max(0, visible(bits).minY - 200)) }
        for (index, (one, other)) in zip(bits.rows, whole.rows).enumerated() where !(one is AgentPaneWaitingRow) {
            XCTAssertEqual(one.frame, other.frame, "row \(index), \(type(of: one))")
        }
        XCTAssertTrue(bits.rows.allSatisfy { !($0 is AgentPaneWaitingRow) || $0.frame.height == 0 })
        XCTAssertEqual((bits.rows[0] as? AgentPaneRelayRow)?.line, hidesRelays ? "Started by the coordinator" : nil)
        XCTAssertEqual(bits.noteRows.map { $0.line?.text }, whole.noteRows.map { $0.line?.text })
        XCTAssertEqual(bits.noteRows.map { $0.steps.map(\.entry.id) }, whole.noteRows.map { $0.steps.map(\.entry.id) })
    }

    func testAChatThatComesInAgainIsAsHighAsItWas() {
        let entries = chat(60), transcript = transcript(entries)
        for _ in 0..<30 { scroll(transcript, to: max(0, visible(transcript).minY - 150)) }
        let height = transcript.documentView!.frame.height
        transcript.reload(entries, chat: ObjectIdentifier(self))
        XCTAssertEqual(transcript.documentView!.frame.height, height, accuracy: 1, "whoever reads further up finds their place")
        XCTAssertLessThan(made(transcript).count, 45)
    }

    func testWhatChangesOutOfSightIsntMade() {
        var entries = chat(60)
        let transcript = transcript(entries), count = made(transcript).count
        entries[4].kind = .activity(AgentPaneActivity(tools: [], isRunning: false))
        entries[5].kind = .agent(text: "Another answer")
        transcript.apply(entries, changed: [4, 5])
        XCTAssertEqual(made(transcript).count, count)
        // What arrives at the end is there at once.
        entries += chat(1)
        transcript.apply(entries, changed: IndexSet(180..<183))
        XCTAssertFalse(transcript.rows[180...].contains { $0 is AgentPaneWaitingRow })
        XCTAssertEqual(visible(transcript).maxY, transcript.documentView!.frame.height, accuracy: 1)
        scroll(transcript, to: 0)
        XCTAssertEqual((transcript.rows[5] as? AgentPaneAgentRow)?.entry, entries[5], "and it comes in as it is now")
    }

    /// Where another agent picked the chat up, far above what is in view.
    func testALineOfAnotherAgentFarUpKnowsItsAgentsWhenItIsMade() {
        let note = "\(AgentPickUp.start)Export\" (Claude Code).\n\n\(AgentPickUp.asked)Fix it\n\n\(EarlierChatTool.pointer)\n\n\(AgentPickUp.personFollows)"
        let entries = chat(20) + [entry(.user(text: note, context: nil), from: "your chat with Claude Code")] + chat(40)
        let transcript = AgentPaneTranscriptView(frame: NSRect(x: 0, y: 0, width: 800, height: 700))
        transcript.agentName = "Codex"
        transcript.reload(entries, chat: ObjectIdentifier(self))
        transcript.layoutSubtreeIfNeeded()
        XCTAssertTrue(transcript.pickUpRows.isEmpty)
        XCTAssertEqual(transcript.rows[60].frame.height, AgentPickUpRow.lineHeight, "its place is as high as the line")
        scroll(transcript, to: transcript.rows[60].frame.minY - 100)
        XCTAssertEqual(transcript.pickUpRows.map(\.agents), [.init(before: "Claude Code", now: "Codex")])
        XCTAssertEqual(transcript.pickUpRows.first?.frame.height, AgentPickUpRow.lineHeight)
    }

    /// Bug class: the row was remembered as taking no room, so its line never came.
    func testStepsThatLostTheirNoteHaveTheirOwnLineAgain() {
        let steps = entry(.activity(AgentPaneActivity(tools: [.init(id: "s", title: "Read", kind: "read", status: .completed)], isRunning: false)))
        let note = entry(.card(AgentPaneCard(kind: .threadStarted(thread: UUID(), label: "t1", agent: .claude, title: "Title"))))
        let rest = chat(20), transcript = transcript([note, steps] + rest)
        scroll(transcript, to: 0)
        XCTAssertEqual(transcript.rows[1].frame.height, 0, "opened from the note's line")
        transcript.reload([steps] + rest, chat: ObjectIdentifier(self))
        scroll(transcript, to: 0)
        XCTAssertEqual((transcript.rows[0] as? AgentPaneActivityRow)?.frame.height, AgentPaneActivityRow.headerHeight)
    }

    /// Another Mac's chat says "from here on" for every change: what is the same keeps its height, and the reader their place.
    func testWhoeverReadsFurtherUpStaysThereWhenRowsAboveChange() throws {
        var entries = chat(60)
        let transcript = transcript(entries)
        while visible(transcript).minY > 0 { scroll(transcript, to: max(0, visible(transcript).minY - 300)) }
        let middle = transcript.rows[90].frame.minY + 10
        transcript.reload(entries, chat: ObjectIdentifier(self))
        scroll(transcript, to: middle)
        let height = transcript.documentView!.frame.height
        let held = try XCTUnwrap(transcript.rows.first { !$0.isHidden && $0.frame.height > 0 && $0.frame.intersects(visible(transcript)) })
        let place = held.frame.minY - visible(transcript).minY
        transcript.apply(entries, changed: IndexSet(3..<180))
        XCTAssertEqual(transcript.documentView!.frame.height, height, accuracy: 1)
        entries[5].kind = .agent(text: String(repeating: "Much longer now. ", count: 200))
        transcript.apply(entries, changed: IndexSet(3..<180))
        XCTAssertEqual(held.frame.minY - visible(transcript).minY, place, accuracy: 1)
        XCTAssertEqual(holes(transcript), 0)
    }

    /// Bug class: the state of a pull request came in for an answer just above what is read, its paragraph got a line more, and
    /// everything moved down.
    func testARowAboveThatGrowsByItselfMovesNothing() throws {
        let transcript = transcript(chat(60))
        for atEnd in [false, true] {
            if atEnd { transcript.scrollToBottom() } else { scroll(transcript, to: transcript.documentView!.frame.height * 0.5) }
            let above = try XCTUnwrap(transcript.rows.last { $0 is AgentPaneAgentRow && $0.frame.maxY <= visible(transcript).minY })
            let held = try XCTUnwrap(transcript.rows.first { !$0.isHidden && $0.frame.height > 0 && $0.frame.intersects(visible(transcript)) })
            let place = held.frame.minY - visible(transcript).minY, height = above.frame.height
            above.update({ var more = $0; more.kind = .agent(text: String(repeating: "Much longer now. ", count: 300)); return more }(above.entry))
            above.onHeightChange?()
            XCTAssertGreaterThan(above.frame.height, height + 100)
            XCTAssertEqual(held.frame.minY - visible(transcript).minY, place, accuracy: 1, atEnd ? "at the end" : "further up")
        }
    }

    /// Bug class: a chat beside a page goes to the Agents side and back in the same view, drawn and as wide as it is there. Each trip
    /// left the reader some questions further up.
    func testTripsBetweenAPageAndTheAgentsSideKeepWhatIsRead() throws {
        let transcript = transcript(chat(130)), page = transcript.style
        for share in [0.3, 0.7] {
            scroll(transcript, to: transcript.documentView!.frame.height * share)
            let held = try XCTUnwrap(transcript.rows.first { !$0.isHidden && $0.frame.height > 0 && $0.frame.maxY > visible(transcript).minY + 1 })
            let place = held.frame.minY - visible(transcript).minY
            for trip in 1...4 {
                beside(transcript)
                XCTAssertTrue(held.frame.intersects(visible(transcript)), "beside the page, trip \(trip)")
                XCTAssertEqual(holes(transcript), 0)
                back(transcript, page)
                XCTAssertEqual(held.frame.minY - visible(transcript).minY, place, accuracy: 30, "trip \(trip)")
                XCTAssertEqual(holes(transcript), 0)
            }
        }
        // At the end it stays at the end.
        transcript.scrollToBottom()
        beside(transcript)
        XCTAssertEqual(visible(transcript).maxY, transcript.documentView!.frame.height, accuracy: 1)
    }

    private func beside(_ transcript: AgentPaneTranscriptView) {
        transcript.style = .side
        transcript.setFrameSize(NSSize(width: 400, height: 600))
        transcript.layoutSubtreeIfNeeded()
    }
    private func back(_ transcript: AgentPaneTranscriptView, _ style: AgentPaneStyle) {
        transcript.style = style
        transcript.setFrameSize(NSSize(width: 800, height: 700))
        transcript.layoutSubtreeIfNeeded()
    }

    /// (Review) Words get more lines beside a page, code doesn't: a share of the whole answer would be other words.
    func testATripKeepsTheWordsInALongAnswerWithCode() throws {
        let words = String(repeating: "Some words of a long answer. ", count: 40)
        let code = "```swift\n" + (0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n") + "\n```"
        let answer = [words, code, words, words, code, words].joined(separator: "\n\n")
        let transcript = transcript(chat(20) + [entry(.user(text: "All of it", context: nil)), entry(.agent(text: answer))] + chat(20)), page = transcript.style
        scroll(transcript, to: transcript.rows[61].frame.minY)
        let row = try XCTUnwrap(transcript.rows[61] as? AgentPaneAgentRow)
        row.layoutSubtreeIfNeeded()
        func top(_ index: Int) -> CGFloat {
            let view = row.markdown.blockViews[index]
            return view.convert(view.bounds, to: transcript.documentView).minY - visible(transcript).minY
        }
        for block in row.markdown.blockViews.indices {
            scroll(transcript, to: visible(transcript).minY + top(block) + 1)
            XCTAssertEqual(top(block), -1, accuracy: 1)
            for trip in 1...2 {
                beside(transcript)
                XCTAssertEqual(top(block), -1, accuracy: 24, "part \(block) beside the page, trip \(trip)")
                back(transcript, page)
                XCTAssertEqual(top(block), -1, accuracy: 24, "part \(block), trip \(trip)")
            }
        }
    }

    /// (Review) Drawn smaller, what was read just above the end is at it: that isn't following the end.
    func testATripFromJustAboveTheEndComesBackThere() {
        let transcript = transcript(chat(40)), page = transcript.style
        scroll(transcript, to: visible(transcript).minY - 60)
        let place = transcript.documentView!.frame.height - visible(transcript).maxY
        XCTAssertGreaterThan(place, 40)
        for trip in 1...3 {
            beside(transcript)
            back(transcript, page)
            XCTAssertEqual(transcript.documentView!.frame.height - visible(transcript).maxY, place, accuracy: 24, "trip \(trip)")
        }
        // Up and down to the end by hand: it follows the end again.
        beside(transcript)
        scroll(transcript, to: visible(transcript).minY - 200)
        scroll(transcript, to: transcript.documentView!.frame.height - visible(transcript).height)
        back(transcript, page)
        XCTAssertEqual(visible(transcript).maxY, transcript.documentView!.frame.height, accuracy: 1)
        beside(transcript)
        back(transcript, page)
        XCTAssertEqual(visible(transcript).maxY, transcript.documentView!.frame.height, accuracy: 1)
    }
}
