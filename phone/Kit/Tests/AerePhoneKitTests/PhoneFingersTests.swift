@testable import AereAgentKit
@testable import AerePhoneKit
import Foundation
import XCTest

final class PhoneFingersTests: XCTestCase {
    @MainActor private final class Heard { var hands: [RemoteHand] = [] }

    @MainActor private func fingers() -> (PhoneFingers, () -> [RemoteHand]) {
        let heard = Heard(), fingers = PhoneFingers { heard.hands.append($0) }
        return (fingers, {
            defer { heard.hands = [] }
            return heard.hands
        })
    }

    private func click(_ place: RemotePoint, _ button: RemoteButton = .left, _ count: Int = 1) -> [RemoteHand] {
        [.move(place), .button(button, isDown: true, count: count, at: place), .button(button, isDown: false, count: count, at: place)]
    }

    @MainActor func testTapsAreClicks() async throws {
        let (fingers, heard) = fingers(), now = Date(), here = RemotePoint(0.5, 0.25), beside = RemotePoint(0.51, 0.25), far = RemotePoint(0.9, 0.9)
        fingers.tap(here, finger: .init(x: 100, y: 100), at: now)
        XCTAssertEqual(heard(), click(here))
        fingers.tap(beside, finger: .init(x: 108, y: 96), at: now + 0.2)
        XCTAssertEqual(heard(), click(here, .left, 2), "a double click is where the first one was")
        fingers.tap(far, finger: .init(x: 300, y: 300), at: now + 0.3)
        XCTAssertEqual(heard(), click(far), "somewhere else it is a new one")
        fingers.tap(far, finger: .init(x: 300, y: 300), at: now + 2)
        XCTAssertEqual(heard(), click(far), "and later too")
        fingers.tapWithTwo(here)
        XCTAssertEqual(heard(), click(here, .right))
    }

    @MainActor func testAHeldFingerDragsOrIsTheOtherButton() async throws {
        let (fingers, heard) = fingers(), here = RemotePoint(0.1, 0.1), there = RemotePoint(0.2, 0.3)
        fingers.letGo(here)
        XCTAssertEqual(heard(), click(here, .right))
        fingers.hold(.option)
        fingers.drag(from: here, to: here)
        fingers.drag(from: here, to: there)
        fingers.letGo(there)
        XCTAssertEqual(heard(), [.modifiers(.option), .move(here), .button(.left, isDown: true, count: 1, at: here), .move(here), .move(there), .button(.left, isDown: false, count: 1, at: there), .modifiers([])])
        XCTAssertEqual(fingers.held, [])
        // The page goes away in the middle of it.
        fingers.drag(from: here, to: there)
        _ = heard()
        fingers.letGoOfAll()
        XCTAssertEqual(heard(), [.button(.left, isDown: false, count: 1, at: there)])
    }

    @MainActor func testThePadPushesThePointer() async throws {
        let (fingers, heard) = fingers(), display = RemoteScreenSize(1_000, 500)
        fingers.push(x: 10, y: 0, speed: 0, on: display)
        XCTAssertEqual(fingers.pointer.x, 0.511, accuracy: 1e-9)
        fingers.push(x: 10, y: 0, speed: 2_000, on: display)
        XCTAssertEqual(fingers.pointer.x, 0.548, accuracy: 1e-9, "further, as it was fast")
        fingers.push(x: -9_000, y: 9_000, speed: 0, on: display)
        XCTAssertEqual(fingers.pointer, .init(0, 1))
        XCTAssertEqual(heard().count, 3)
        // A click, and right after it one where the pointer went.
        fingers.tap(fingers.pointer, finger: .zero)
        fingers.push(x: 100, y: 0, speed: 0, on: display)
        _ = heard()
        fingers.tap(fingers.pointer, finger: .zero)
        XCTAssertEqual(heard(), click(fingers.pointer))
        fingers.push(x: -9_000, y: 0, speed: 0, on: display)
        _ = heard()
        fingers.push(x: 0, y: -100, speed: 0, on: display, holds: true)
        XCTAssertEqual(Array(heard().prefix(2)), [.move(.init(0, 1)), .button(.left, isDown: true, count: 1, at: .init(0, 1))])
        // A slow finger's way isn't lost.
        fingers.letGoOfAll()
        _ = heard()
        for _ in 0..<10 { fingers.scroll(x: 0, y: 0.25) }
        XCTAssertEqual(heard(), [.scroll(x: 0, y: 1), .scroll(x: 0, y: 1)])
    }

    @MainActor func testKeysOfTheRowAreHeldForOneThing() async throws {
        let (fingers, heard) = fingers()
        fingers.hold(.command)
        fingers.hold(.shift)
        XCTAssertEqual(heard(), [], "that Mac hears of them with what they are for")
        fingers.type("z")
        XCTAssertEqual(heard(), [.modifiers([.command, .shift]), .letter("z"), .modifiers([])])
        fingers.type("z")
        XCTAssertEqual(heard(), [.text("z")])
        fingers.hold(.control)
        fingers.press(.left)
        XCTAssertEqual(heard(), [.modifiers(.control), .key(123, isDown: true), .key(123, isDown: false), .modifiers([])])
        fingers.hold(.control)
        fingers.hold(.control)
        fingers.type("\n")
        XCTAssertEqual(heard(), [.key(36, isDown: true), .key(36, isDown: false)])
    }

    /// ⌘ under a finger: two files clicked are both picked, ⌘⇥⇥ goes on to the next app, and nothing stays when it lifts.
    @MainActor func testAModifierUnderAFinger() async throws {
        let (fingers, heard) = fingers(), here = RemotePoint(0.1, 0.1), there = RemotePoint(0.2, 0.3)
        fingers.down(.command, by: 1)
        XCTAssertEqual(heard(), [], "nothing was done with it yet")
        fingers.tap(here, finger: .init(x: 10, y: 10))
        fingers.tap(there, finger: .init(x: 200, y: 90))
        XCTAssertEqual(heard(), [.modifiers(.command)] + click(here) + click(there))
        fingers.press(.tab)
        fingers.type("c")
        XCTAssertEqual(heard(), [.key(48, isDown: true), .key(48, isDown: false), .letter("c")])
        fingers.up(1)
        XCTAssertEqual(heard(), [.modifiers([])])
        // It lifts while the button is down: a drag begins and ends with it.
        fingers.down(.option, by: 1)
        fingers.drag(from: here, to: there)
        fingers.up(1)
        XCTAssertEqual(heard(), [.modifiers(.option), .move(here), .button(.left, isDown: true, count: 1, at: here), .move(there)])
        fingers.letGo(there)
        XCTAssertEqual(heard(), [.button(.left, isDown: false, count: 1, at: there), .modifiers([])])
        XCTAssertEqual(fingers.held, [])
        // A key that goes on has what was held as it began.
        fingers.hold(.option)
        let with = fingers.held
        fingers.press(.left, with: with)
        fingers.press(.left, with: with)
        XCTAssertEqual(heard().filter { $0 == .modifiers(.option) }.count, 2)
        // Its key goes away under the finger.
        fingers.down(.shift, by: 1)
        fingers.type("A")
        _ = heard()
        fingers.forgetHeld()
        fingers.up(1)
        XCTAssertEqual(heard(), [.modifiers([])])
    }

    @MainActor func testALongTextGoesInParts() async throws {
        let (fingers, heard) = fingers(), text = String(repeating: "a", count: 4_500) + String(repeating: "👩‍👩‍👧‍👦", count: 300)
        fingers.type(text)
        let parts = heard().map { hand -> String in if case .text(let part) = hand { part } else { "?" } }
        XCTAssertEqual(parts.joined(), text)
        XCTAssertTrue(RemoteHand.texts(String(repeating: "\"", count: 2_000)).count > 1, "as it travels it is longer")
        XCTAssertTrue(parts.allSatisfy { $0.count <= RemoteHand.maxText && $0.utf8.count <= 4_000 })
    }

    /// iOS changes a text; that Mac gets keys.
    @MainActor func testThePhonesKeyboardWritesInAText() async throws {
        let (fingers, heard) = fingers(), delete: [RemoteHand] = [.key(51, isDown: true), .key(51, isDown: false)]
        func end() -> Range<Int> { fingers.typing.length..<fingers.typing.length }
        func back(_ letters: Int) -> Range<Int> { fingers.typing.length - letters..<fingers.typing.length }

        // Held down, ⌫ never comes to an end, one letter at a time.
        for _ in 0..<60 { fingers.write("", in: fingers.typing.last) }
        XCTAssertEqual(heard(), Array(repeating: delete, count: 60).flatMap { $0 })
        fingers.write("", in: back(9))
        XCTAssertEqual(heard(), delete, "a whole word of what it doesn't know is one too")

        for letter in ["h", "i", " "] { fingers.write(letter, in: end()) }
        XCTAssertEqual(heard(), [.text("h"), .text("i"), .text(" ")])
        fingers.write(". ", in: back(1))
        XCTAssertEqual(heard(), delete + [.text(". ")])

        // Somebody speaks, and it is understood better.
        fingers.write("wreck a nice", in: end())
        _ = heard()
        fingers.write("wrecked", in: back(12))
        XCTAssertEqual(heard(), Array(repeating: delete, count: 7).flatMap { $0 } + [.text("ed")])
        fingers.write("👩‍👩‍👧‍👦", in: end())
        _ = heard()
        fingers.write("", in: fingers.typing.last)
        XCTAssertEqual(heard(), delete, "one letter is one, however long")
        XCTAssertTrue(fingers.typing.text.hasSuffix("\nhi. wrecked"))

        // Somewhere else, and nothing of it is there to be taken back.
        fingers.press(.left)
        XCTAssertTrue(fingers.typing.isEmpty)
        fingers.write("a", in: end())
        fingers.tap(.init(0.2, 0.2), finger: .zero)
        XCTAssertTrue(fingers.typing.isEmpty)
        fingers.write("ls", in: end())
        fingers.write("\n", in: end())
        XCTAssertTrue(fingers.typing.isEmpty)
        _ = heard()

        // Only the word itself, though iOS reaches into what is made up.
        fingers.write("hello", in: end())
        _ = heard()
        fingers.write("hallo", in: back(7))
        XCTAssertEqual(heard(), Array(repeating: delete, count: 4).flatMap { $0 } + [.text("allo")])

        // Too far back, or over a return: what is there stays, what is new comes.
        fingers.press(.left)
        let long = Array(repeating: "seeds", count: 80).joined(separator: " ")
        fingers.write("tree" + long, in: end())
        _ = heard()
        fingers.write("three" + long, in: back(4 + long.count))
        XCTAssertEqual(heard(), [])
        fingers.write("three" + long + " and rain", in: back(4 + long.count))
        XCTAssertEqual(heard(), [.text(" and rain")])
        fingers.write("ls\nwor", in: end())
        _ = heard()
        fingers.write("l s\nword", in: back(6))
        XCTAssertEqual(heard(), [.text("d")])

        // It is another text once somebody was elsewhere, and after a while.
        var told = 0
        fingers.onForget = { told += 1 }
        let number = fingers.typing.number
        fingers.press(.left)
        fingers.press(.left)
        XCTAssertEqual(told, 1)
        XCTAssertNotEqual(fingers.typing.number, number)
        fingers.rests = .milliseconds(20)
        fingers.write("secret", in: end())
        for _ in 0..<200 where !fingers.typing.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(fingers.typing.isEmpty)
        XCTAssertEqual(told, 2)
        _ = heard()

        fingers.hold(.command)
        fingers.write("z", in: end())
        XCTAssertEqual(heard(), [.modifiers(.command), .letter("z"), .modifiers([])])
        XCTAssertTrue(fingers.typing.isEmpty)
    }

    @MainActor func testARealKeyboard() async throws {
        let (fingers, heard) = fingers()
        XCTAssertTrue(fingers.key(0x04, isDown: true))
        fingers.key(0x04, isDown: false)
        XCTAssertEqual(heard(), [.key(0, isDown: true), .key(0, isDown: false)])
        // ⌘C: the key is let go at once, whatever iOS says of it.
        fingers.key(0xE3, isDown: true)
        fingers.key(0x06, isDown: true)
        fingers.key(0x06, isDown: false)
        fingers.key(0xE3, isDown: false)
        XCTAssertEqual(heard(), [.modifiers(.command), .key(8, isDown: true), .key(8, isDown: false), .modifiers([])])
        // The row's ⌘ with a real key is for that key only.
        fingers.hold(.command)
        fingers.key(0x06, isDown: true)
        fingers.key(0x06, isDown: false)
        XCTAssertEqual(heard(), [.modifiers(.command), .key(8, isDown: true), .key(8, isDown: false), .modifiers([])])
        // Held it goes on, as on a Mac, until it is let go.
        (fingers.first, fingers.next) = (.milliseconds(20), .milliseconds(5))
        fingers.key(0x2A, isDown: true)
        try await Task.sleep(for: .milliseconds(120))
        fingers.key(0x2A, isDown: false)
        let held = heard()
        XCTAssertGreaterThan(held.count, 3)
        XCTAssertEqual(held.last, .key(51, isDown: false))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(heard(), [])
        (fingers.first, fingers.next) = (.seconds(5), .seconds(5))
        fingers.key(0x52, isDown: true, hasCaps: true)
        XCTAssertEqual(heard(), [.modifiers(.capsLock), .key(126, isDown: true)])
        fingers.letGoOfAll()
        XCTAssertEqual(heard(), [.key(126, isDown: false), .modifiers([])])
        XCTAssertFalse(fingers.key(0x90, isDown: true))
        XCTAssertEqual(heard(), [])
        for (usage, key) in [(0x1D, 6), (0x27, 29), (0x38, 44), (0x45, 111), (0x4E, 121), (0x63, 65), (0x64, 10)] {
            fingers.key(usage, isDown: true)
            XCTAssertEqual(heard(), [.key(key, isDown: true)], "\(usage)")
        }
    }
}
