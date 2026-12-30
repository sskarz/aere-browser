//
//  RemoteHandsUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Screen and terminal, 2026-12-29) A device's pointer and keys on this Mac's screen: nothing it says does harm, nothing stays held down,
//  and a slow line gets fewer moves instead of late ones. Linked into phone/Kit's tests too.
//

@testable import AereAgentKit
import Foundation
import XCTest

final class RemoteHandsUnitTests: XCTestCase {
    private let size = RemoteScreenSize(1_001, 501)

    private func all(_ hands: [RemoteHand], _ rule: inout RemoteHandsRule) -> [RemoteHandAct] { hands.flatMap { rule.heed($0, on: size) } }

    func testAPressADragAndAKey() {
        var rule = RemoteHandsRule()
        XCTAssertEqual(all([.move(.init(0.5, 0.5)), .button(.left, isDown: true, count: 2, at: .init(0.5, 0.5)), .move(.init(1, 1)), .button(.left, isDown: false, count: 2, at: .init(1, 1)), .move(.init(0, 0))], &rule), [
            .move(.init(500, 250), held: nil), .button(.left, isDown: true, count: 2, at: .init(500, 250)), .move(.init(1_000, 500), held: .left),
            .button(.left, isDown: false, count: 2, at: .init(1_000, 500)), .move(.init(0, 0), held: nil),
        ])
        XCTAssertFalse(rule.holdsSomething)
        // A key that is held says so again and again.
        XCTAssertEqual(all([.modifiers(.command), .key(8, isDown: true), .key(8, isDown: true), .key(8, isDown: false), .modifiers([]), .letter("c"), .scroll(x: 0, y: -12.4)], &rule),
                       [.modifiers(.command), .key(8, isDown: true), .key(8, isDown: true), .key(8, isDown: false), .modifiers([]), .letter("c"), .scroll(x: 0, y: -12)])
    }

    /// What an Aere that starts after a crash lets go of.
    func testItKnowsWhatStaysDown() throws {
        var rule = RemoteHandsRule()
        XCTAssertTrue(rule.held.isEmpty)
        _ = all([.modifiers(.command), .button(.left, isDown: true, count: 1, at: .init(0, 0)), .key(8, isDown: true)], &rule)
        XCTAssertEqual(rule.held, RemoteHandsHeld(buttons: [.left], modifiers: .command), "and never which key was written with")
        XCTAssertEqual(try JSONDecoder().decode(RemoteHandsHeld.self, from: JSONEncoder().encode(rule.held)), rule.held)
        _ = rule.letGo()
        XCTAssertTrue(rule.held.isEmpty)
    }

    func testNonsenseDoesNothing() {
        var rule = RemoteHandsRule()
        for hand: RemoteHand in [.move(.init(.nan, 0)), .move(.init(0, .infinity)), .button(.left, isDown: false, count: 1, at: .init(0, 0)), .button(.left, isDown: true, count: 1, at: .init(.nan, .nan)),
                                 .scroll(x: .nan, y: 1), .scroll(x: 0.2, y: 0), .key(-1, isDown: true), .key(128, isDown: true), .key(.max, isDown: true), .key(5, isDown: false), .modifiers([]),
                                 .modifiers(.init(rawValue: 1 << 40)), .text(""), .text("\u{1B}\u{7F}"), .letter(""), .letter("ab"), .letter("\u{3}")] {
            XCTAssertEqual(rule.heed(hand, on: size), [], "\(hand)")
        }
        XCTAssertFalse(rule.holdsSomething)
        XCTAssertEqual(rule.heed(.move(.init(-4, 9e300)), on: size), [.move(.init(0, 500), held: nil)], "never beside the display")
        XCTAssertEqual(rule.heed(.move(.init(0.5, 0.5)), on: .init(0, 0)), [])
        XCTAssertEqual(rule.heed(.scroll(x: 1e300, y: -1e300), on: size), [.scroll(x: 4_000, y: -4_000)])
        XCTAssertEqual(rule.heed(.button(.right, isDown: true, count: .min, at: .init(0, 0)), on: size), [.button(.right, isDown: true, count: 1, at: .init(0, 0))])
        XCTAssertEqual(rule.heed(.text("Grüße 👋🏽\u{1B}[31m\r\na\tb"), on: size), [.text("Grüße 👋🏽[31m\na\tb")])
        XCTAssertEqual(rule.heed(.text(String(repeating: "a", count: 9_000)), on: size), [.text(String(repeating: "a", count: RemoteHand.maxText))])
    }

    func testAClipboardGoesInParts() {
        let text = String(repeating: "Grüße 👋🏽\n", count: 3_000)
        var rule = RemoteHandsRule(), parts = RemoteClip.parts(text) ?? []
        XCTAssertGreaterThan(parts.count, 5)
        XCTAssertTrue(parts.allSatisfy { $0.utf8.count <= 4_000 })
        let last = parts.removeLast()
        XCTAssertEqual(all(parts.map { .paste($0, isLast: false, yields: false) }, &rule), [])
        XCTAssertEqual(rule.heed(.paste(last, isLast: true, yields: false), on: size), [.paste(text, yields: false)])
        XCTAssertEqual(rule.heed(.paste("", isLast: true, yields: false), on: size), [], "nothing pastes nothing")
        XCTAssertNil(RemoteClip.parts(""))
        XCTAssertNil(RemoteClip.parts(String(repeating: "a", count: RemoteClip.most + 1)))
        // More than there may be: none of it, and the next one is a new one.
        for _ in 0..<60 { XCTAssertEqual(rule.heed(.paste(String(repeating: "a", count: 4_000), isLast: false, yields: false), on: size), []) }
        XCTAssertEqual(rule.heed(.paste("b", isLast: true, yields: false), on: size), [])
        XCTAssertEqual(rule.heed(.paste("c", isLast: true, yields: false), on: size), [.paste("c", yields: false)])
        // Half of one is forgotten with everything else.
        _ = rule.heed(.paste("half", isLast: false, yields: false), on: size)
        _ = rule.letGo()
        XCTAssertEqual(rule.heed(.paste("d", isLast: true, yields: false), on: size), [.paste("d", yields: false)])
    }

    func testNobodyIsAsFastAsAProgram() {
        var budget = RemoteHandsBudget()
        let taken = (0..<5_000).count { _ in budget.takes(.letter("ß"), at: 10) }
        XCTAssertLessThan(taken, 601)
        XCTAssertFalse(budget.takes(.letter("a"), at: 10))
        XCTAssertTrue(budget.takes(.letter("a"), at: 10.5))
        // A pointer, and a whole clipboard at once, are fine.
        budget = RemoteHandsBudget()
        for step in 0..<1_200 { XCTAssertTrue(budget.takes(.move(.init(0, 0)), at: 20 + Double(step) / 120)) }
        for text in RemoteHand.texts(String(repeating: "a", count: 9_000)) { XCTAssertTrue(budget.takes(text, at: 31)) }
        for part in RemoteClip.parts(String(repeating: "a", count: RemoteClip.most)) ?? [] { XCTAssertTrue(budget.takes(.paste(part, isLast: false, yields: false), at: 33)) }
    }

    func testNothingStaysHeldDown() {
        var rule = RemoteHandsRule()
        _ = all([.modifiers([.command, .shift]), .button(.left, isDown: true, count: 1, at: .init(0, 1)), .key(12, isDown: true), .key(12, isDown: true)], &rule)
        XCTAssertTrue(rule.holdsSomething)
        XCTAssertEqual(rule.letGo(), [.button(.left, isDown: false, count: 1, at: .init(0, 500)), .key(12, isDown: false), .modifiers([])])
        XCTAssertFalse(rule.holdsSomething)
        XCTAssertEqual(rule.letGo(), [])
        XCTAssertEqual(rule.heed(.key(12, isDown: false), on: size), [], "it was let go already")
    }

    @MainActor func testASlowLineGetsFewerMoves() {
        var said: [[RemoteHand]] = []
        let hands = RemoteHands { said.append($0) }
        for step in 0..<100 { hands.does(.move(.init(Double(step) / 100, 0))) }
        XCTAssertEqual(said.count, 3)
        // Nothing between a press and its end is lost, and nothing changes places.
        hands.does(.button(.left, isDown: true, count: 1, at: .init(0.99, 0)))
        for step in 0..<50 { hands.does(.move(.init(0.5, Double(step) / 100))) }
        hands.does(.button(.left, isDown: false, count: 1, at: .init(0.5, 0.5)))
        for _ in 0..<10 { hands.does(.scroll(x: 0, y: 3)) }
        hands.does(.text("hello"))
        XCTAssertEqual(said.count, 3)
        hands.took()
        XCTAssertEqual(said.last, [.move(.init(0.99, 0)), .button(.left, isDown: true, count: 1, at: .init(0.99, 0)), .move(.init(0.5, 0.49)), .button(.left, isDown: false, count: 1, at: .init(0.5, 0.5)),
                                   .scroll(x: 0, y: 30), .text("hello")])
        // Each word is one that may travel.
        hands.startOver()
        said = []
        for _ in 0..<20 { hands.does(.text(String(repeating: "ä", count: 2_000))) }
        for _ in 0..<20 { hands.took() }
        XCTAssertEqual(said.joined().count, 20)
        XCTAssertTrue(said.allSatisfy { RemoteWire.line(RemoteScreenWord.hands($0)).count < RemoteBytes.maxWord })
    }

    func testItTravels() {
        let word = RemoteScreenWord.hands([.move(.init(0.25, 1)), .button(.middle, isDown: true, count: 3, at: .init(0, 0)), .modifiers([.command, .option]), .key(36, isDown: true), .letter("c"), .text("\n")])
        XCTAssertEqual(RemoteWire.read(RemoteScreenWord.self, from: RemoteWire.line(word)), word)
        XCTAssertEqual(RemoteWire.read(RemoteControlState.self, from: Data("\"later\"".utf8)), .off)
    }
}
