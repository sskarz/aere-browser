@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (2026-12-22) "While you were away" in one line: what it says, what the model may read and answer, how it is drawn.
@MainActor
final class AwaySummaryUnitTests: AereUnitTestCase {
    private func part(_ state: AwaySummary.State, _ phrase: String?, title: String = "Fix the export button", label: String = "t1") -> AwaySummary.Part {
        AwaySummary.Part(thread: UUID(), label: label, title: title, phrase: phrase, state: state)
    }

    private func said(_ parts: [AwaySummary.Part], showing count: Int) -> String {
        AwaySummary(parts: parts, away: "1 min").pieces(showing: count).map(\.string).joined()
    }

    // MARK: The words

    func testEachStateHasItsWords() {
        let phrase = "comparing the two plans"
        let expected: [(AwaySummary.State, String, String)] = [
            (.waiting, "Waiting for you while comparing the two plans.", "Waiting for you: Compare plans."),
            (.failed, "Ran into a problem while comparing the two plans.", "Ran into a problem: Compare plans."),
            (.finished, "Finished comparing the two plans.", "Finished: Compare plans."),
            (.reported, "Reported back after comparing the two plans.", "Reported back: Compare plans."),
            (.paused, "Paused after comparing the two plans.", "Paused: Compare plans."),
            (.working, "Still comparing the two plans.", "Still working: Compare plans."),
        ]
        XCTAssertEqual(expected.map(\.0), AwaySummary.State.allCases, "what needs the person comes first")
        for (state, withPhrase, withTitle) in expected {
            XCTAssertEqual(AwaySummary(parts: [part(state, phrase)], away: "").text, withPhrase)
            XCTAssertEqual(AwaySummary(parts: [part(state, nil, title: "Compare plans")], away: "").text, withTitle)
        }
    }

    func testThreadsAlikeAreSaidTogetherAndTheRestAreCounted() {
        let parts = [part(.working, "fixing the export button"), part(.finished, "redrawing the toolbar icons"),
                     part(.finished, nil, title: "Why is it slow?"), part(.finished, "tidying the footer"),
                     part(.finished, "renaming the build files"), part(.waiting, "choosing a date")]
        XCTAssertEqual(AwaySummary(parts: parts, away: "").text,
                       "Waiting for you while choosing a date. Finished redrawing the toolbar icons, tidying the footer and "
                           + "renaming the build files. Finished: Why is it slow? Still fixing the export button.")
        XCTAssertEqual(said(parts, showing: 2), "Waiting for you while choosing a date. Finished redrawing the toolbar icons. +4 more")
        XCTAssertEqual(said(parts, showing: 0), "Waiting for you while choosing a date. +5 more", "never nothing")
    }

    func testTheTimeAway() {
        let expected: [(TimeInterval, String)] = [(20, "1 min"), (600, "10 min"), (3599, "59 min"), (7300, "2 h"), (86_400, "1 day"), (200_000, "2 days")]
        for (seconds, words) in expected { XCTAssertEqual(AwaySummary.duration(seconds), words) }
    }

    func testItIsKeptWithTheChat() throws {
        let card = AgentPaneCard(kind: .away(AwaySummary(parts: [part(.finished, "tidying the footer"), part(.paused, nil)], away: "2 h")))
        XCTAssertEqual(ProjectChatStore.stored([AgentPaneEntry(id: 0, kind: .card(card))]).first?.card, card)
        XCTAssertEqual(try JSONDecoder().decode(AgentPaneCard.self, from: JSONEncoder().encode(card)), card)
        // One from before is still read, and drawn.
        let old = AgentPaneCard(kind: .catchUp(lines: ["t1 reported: Done"], away: "2h"))
        XCTAssertEqual(try JSONDecoder().decode(AgentPaneCard.self, from: JSONEncoder().encode(old)), old)
    }

    /// Aere's word for a thread never disagrees with the threads panel.
    func testHowAThreadStandsFollowsThePanel() {
        let expected: [(AgentPaneChatStatus.Kind?, Bool, AwaySummaries.News.Event?, AwaySummary.State)] = [
            (.needsYou, false, .reported, .waiting), (.starting, false, .started, .working), (.waiting, false, nil, .working),
            (.working, true, .reported, .working), (.failed, false, .ended, .failed), (.ready, true, .ended, .finished),
            (nil, true, .reported, .finished), (.ready, false, .reported, .reported), (.resting, false, .ended, .paused),
            (.ready, false, .failed, .failed), (nil, false, nil, .paused),
        ]
        for (kind, isResolved, last, state) in expected {
            XCTAssertEqual(AwaySummaries.state(kind, isResolved: isResolved, last: last), state, "\(String(describing: kind)) \(String(describing: last))")
        }
    }

    func testADeletedThreadLeavesTheLine() {
        let one = part(.finished, "tidying the footer"), two = part(.paused, nil)
        let card = AgentPaneCard(kind: .away(AwaySummary(parts: [one, two], away: "2 h")))
        let left = card.without(thread: one.thread)
        guard case .away(let summary)? = left?.kind else { return XCTFail() }
        XCTAssertEqual(summary.parts, [two])
        XCTAssertNil(left?.without(thread: two.thread), "nobody left: no card")
        XCTAssertEqual(card.without(thread: UUID()), card)
    }

    // MARK: What the model reads

    func testWhatTheModelReadsHasAFixedSize() throws {
        let long = String(repeating: "a very long message with `code` in it ", count: 2000)
        let input = try XCTUnwrap(AwayPhraseInput(title: long, asks: [long, "In between", long + "again"], lastWords: long))
        XCTAssertLessThanOrEqual(input.title.count, AwayPhraseInput.titleCharacters)
        XCTAssertLessThanOrEqual(input.firstAsk.count, AwayPhraseInput.firstAskCharacters)
        XCTAssertLessThanOrEqual(input.lastWords?.count ?? 0, AwayPhraseInput.lastWordsCharacters)
        XCTAssertFalse(input.blocks.contains { $0.text.contains("`") })
        let request = AwaySummaries.request(for: input)
        let tokens = AITokenBudget.estimateTokens(request.task.instructions + AIPrompt.dataWarning + request.prompt.rendered)
        XCTAssertLessThan(tokens + request.task.maxResponseTokens, 2000, "well inside the smallest model's 4,096")
        XCTAssertEqual(request.kind, .automatic, "the battery rule holds")
    }

    func testOnlyTheNewestAskGoesWithTheFirst() throws {
        let input = try XCTUnwrap(AwayPhraseInput(title: "Docs", asks: ["", "Write the docs", "Shorter", "Add a picture"], lastWords: nil))
        XCTAssertEqual(input.blocks.map(\.label), ["title", "first request", "latest request"])
        XCTAssertEqual(input.firstAsk, "Write the docs")
        XCTAssertEqual(input.latestAsk, "Add a picture")
        XCTAssertNil(AwayPhraseInput(title: "Docs", asks: [" "], lastWords: "Hello"), "nothing was asked: its title will do")
    }

    // MARK: What it may answer

    func testOnlyAPlainPhraseAboutTheWorkIsUsed() throws {
        let input = try XCTUnwrap(AwayPhraseInput(title: "Inspect repos", asks: ["Look through my GitHub repos and the website"],
                                                  lastWords: "Inspected all 3 repos."))
        XCTAssertEqual(AwayPhrase.accept("\"Inspecting the GitHub repos.\"", for: input), "inspecting the GitHub repos")
        XCTAssertEqual(AwayPhrase.accept("looking through 3 repos and the website", for: input), "looking through 3 repos and the website")
        let refused = [
            "": "nothing", "Inspecting": "one word", "The agent inspected the repos": "no -ing word first",
            "Nothing about the repos": "not a verb", "Inspecting the GitLab repos": "a name nobody said",
            "Inspecting 4 repos": "a number nobody said", "Baking a chocolate cake": "nothing to do with it",
            "Inspecting `main` in the repos": "code", "Inspecting https://example.com repos": "an address",
            "Inspecting the repos. They look good": "two sentences",
            "Inspecting the repos, which is done": "how it went", "Inspecting repos still": "how it stands",
            "Finishing the repos": "how it stands, as if it were the work", "Bring the repos together": "not an -ing form",
            "Inspecting the repos and the website and then all of the other things that were there": "too long",
        ]
        for (answer, why) in refused { XCTAssertNil(AwayPhrase.accept(answer, for: input), why) }
    }

    // MARK: The "New" line

    func testTheLineNamesAsManyThreadsAsFit() throws {
        let parts = (1...6).map { part(.finished, "tidying up page number \($0)", label: "t\($0)") }
        let row = AwaySummaryRow(entry: AgentPaneEntry(id: 7, kind: .card(AgentPaneCard(kind: .away(AwaySummary(parts: parts, away: "5 min"))))))
        var pressed: [String] = []
        row.onAction = { _, action in pressed.append(action) }
        func lay(_ width: CGFloat) -> CGFloat {
            let height = row.height(forWidth: width)
            row.frame = NSRect(x: 0, y: 0, width: width, height: height)
            row.layoutSubtreeIfNeeded()
            return height
        }

        let oneLine = lay(620)
        XCTAssertEqual(row.title, "New · you were away 5 min")
        XCTAssertEqual(row.accessibilityValue() as? String, "Finished tidying up page number 1, " + (2...5).map { "tidying up page number \($0)" }
            .joined(separator: ", ") + " and tidying up page number 6.")
        let named = row.line.links.count - 1
        XCTAssertTrue((2...5).contains(named), row.line.shownText)
        XCTAssertTrue(row.line.shownText.hasSuffix(". +\(6 - named) more"), row.line.shownText)
        for link in row.line.links {
            XCTAssertGreaterThan(link.frame.width, 10)
            XCTAssertLessThanOrEqual(link.frame.maxX, row.line.bounds.maxX + 1)
        }
        row.line.links.forEach { XCTAssertTrue($0.accessibilityPerformPress()) }
        XCTAssertEqual(pressed, parts.prefix(named).map { AwaySummaryRow.threadAction + $0.thread.uuidString } + [AwaySummaryRow.moreAction])

        // Narrower: fewer names on the same one line; too narrow for one: it wraps, and nothing is cut off.
        XCTAssertEqual(lay(330), oneLine)
        XCTAssertEqual(row.line.shownText, "Finished tidying up page number 1. +5 more")
        XCTAssertGreaterThan(lay(130), oneLine)
        XCTAssertEqual(row.line.shownText, "Finished tidying up page number 1. +5 more")
    }
}
