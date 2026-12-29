//
//  RemoteCardUnitTests.swift
//  Aere BrowserUnitTests
//

@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// Bug class: a card changes in the Mac app and the iPhone app shows nothing in its place, or its buttons do nothing.
final class RemoteCardUnitTests: XCTestCase {
    private let thread = UUID()

    /// As a card travels: the app's own type in JSON.
    private func read(_ kind: AgentPaneCard.Kind) throws -> RemoteCard.Kind {
        let card = AgentPaneCard(kind: kind)
        var entry = RemoteEntry(id: 1, kind: "card", text: "words")
        entry.card = String(decoding: try JSONEncoder().encode(card), as: UTF8.self)
        let read = try XCTUnwrap(RemoteCard(entry))
        XCTAssertEqual(read.id, card.id)
        return read.kind
    }

    func testAPhoneReadsTheCardsItDraws() throws {
        XCTAssertEqual(try read(.threadStarted(thread: thread, label: "t3", agent: .claude, title: "Photos")), .started(thread: thread, label: "t3", title: "Photos"))
        XCTAssertEqual(try read(.report(thread: thread, from: "t3", text: "Done")), .report(thread: thread, from: "t3", text: "Done", how: nil))
        XCTAssertEqual(try read(.report(thread: nil, from: "t3", text: "Done")), .report(thread: nil, from: "t3", text: "Done", how: nil))
        XCTAssertEqual(try read(.ended(thread: thread, from: "t3", text: "Last words", how: "Failed")), .report(thread: thread, from: "t3", text: "Last words", how: "Failed"))
        for answer in [nil, "Allowed once"] {
            XCTAssertEqual(try read(.permission(thread: thread, threadTitle: "Photos", requestID: "perm-1-1", tool: "npm install", toolKind: "execute", offersAlways: true, answer: answer)),
                           .permission(thread: thread, title: "Photos", tool: "npm install", answer: answer))
        }
        XCTAssertEqual(try read(.permission(thread: thread, threadTitle: "Photos", requestID: "held-1", tool: "git push", toolKind: RemoteHostCard.heldKind, offersAlways: false, answer: nil)),
                       .permission(thread: thread, title: "Photos", tool: "git push", answer: nil, isHeld: true))
        let question = AgentChatQuestion(text: "Which one?", options: [.init(label: "A"), .init(label: "B")])
        XCTAssertEqual(try read(.question(thread: thread, threadTitle: "Photos", requestID: "perm-1-2", question: question, answer: nil)),
                       .question(thread: thread, title: "Photos", question: question, answer: nil))
        XCTAssertEqual(try read(.plan(items: [.init(agent: .claude, title: "Photos", task: "Make them small", started: "t3"), .init(agent: .claude, title: "Text", task: "Shorter")])),
                       .plan([.init(title: "Photos", task: "Make them small", started: "t3"), .init(title: "Text", task: "Shorter", started: nil)]))
        XCTAssertEqual(try read(.answered(agent: "Claude", answers: [.init(topic: "Size", words: ["Small"], isSkipped: false)])),
                       .answered([.init(topic: "Size", words: ["Small"], isSkipped: false)]))
        for state in [ArtifactCard.State.making, .saved, .updated, .refused] {
            let artifact = state == .saved || state == .updated ? thread : nil
            XCTAssertEqual(try read(.artifact(ArtifactCard(state: state, artifact: artifact, title: "Plan", kind: .page, version: 2, by: "t3", note: "Shorter", isFromThread: true))),
                           .artifact(.init(state: state.rawValue, artifact: artifact, title: "Plan", kind: "page", version: 2, by: "t3", note: "Shorter", isFromThread: true)))
        }
        XCTAssertEqual(try read(.asked(thread: thread, name: "t3 \u{00B7} Photos", text: "Make them small")), .wrote(thread: thread, name: "t3 \u{00B7} Photos", text: "Make them small"))
        XCTAssertEqual(try read(.forwarded(thread: thread, name: "t3 \u{00B7} Photos")), .wrote(thread: thread, name: "t3 \u{00B7} Photos", text: nil))
        for record in [nil, UUID()] {
            XCTAssertEqual(try read(.projectChange(project: thread, record: record, words: "Parcels added to Shop", state: .done)), .change(words: "Parcels added to Shop", state: .done))
        }
        let told = Date(timeIntervalSinceReferenceDate: 820_000_000.5)
        XCTAssertEqual(try read(.reportedBack(at: told)), .reportedBack(at: told))
        let away = AwaySummary(parts: [.init(thread: thread, label: "t3", title: "Photos", phrase: "making the photos small", state: .finished), .init(thread: UUID(), label: "t4", title: "Text", state: .working)], away: "2 h")
        XCTAssertEqual(try read(.away(away)), .away(away))
    }

    /// The entry's words stand in for these.
    func testACardAPhoneDoesNotKnowIsStillThere() throws {
        XCTAssertEqual(try read(.projectServers(folder: "site", servers: [], answer: nil)), .other)
    }
}
