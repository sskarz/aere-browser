@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (Unit tier, M18 Phase 1 QA) The shapes the page's native relay accepts (developer data and frame hellos). From
/// `AgentDriverE2ETests+QA`, whose tests on real pages stay in the E2E tier.
@MainActor
final class AgentDriverUnitTests: AereUnitTestCase {
    /// The native side drops malformed relay messages (what a forged `aereAgent` message from the agent world's
    /// own listeners, or a bug, could send).
    func testQANativeRelayShapesAreValidated() throws {
        let data = AgentDevData()
        XCTAssertFalse(data.receive("string"))
        XCTAssertFalse(data.receive([String: Any]()))
        XCTAssertFalse(data.receive(["type": 5]))
        XCTAssertFalse(data.receive(["type": "console"]))
        XCTAssertFalse(data.receive(["type": "console", "kind": "log", "text": 7]))
        XCTAssertFalse(data.receive(["type": "console", "kind": "evil", "text": "x"]))
        XCTAssertFalse(data.receive(["type": "console", "kind": "log", "text": "x", "extra": 1]))
        XCTAssertFalse(data.receive(["type": "console", "kind": "log", "text": String(repeating: "x", count: 8_001)]))
        XCTAssertFalse(data.receive(["type": "network", "items": "no"]))
        XCTAssertFalse(data.receive(["type": "network", "items": Array(repeating: ["a", "b"], count: 51)]))
        XCTAssertFalse(data.receive(["type": "other"]))
        XCTAssertTrue(data.receive(["type": "network", "items": [["script", "x 200 5ms"], ["bad kind!", "x"], [1, 2], ["a"], "z",
                                                                    ["fetch", String(repeating: "u", count: 1_300)]]]))
        XCTAssertEqual(data.network.entries.count, 1, "only the well-formed item got in")
        XCTAssertTrue(data.receive(["type": "console", "kind": "log", "text": "line1\nline2\u{202E}\u{7}end"]))
        XCTAssertEqual(data.console.entries.last?.text, "line1⏎line2end")
        for _ in 0..<1_000 { data.console.append(kind: "log", text: String(repeating: "é", count: 5_000)) }
        XCTAssertLessThanOrEqual(data.console.entries.count, 200)
        XCTAssertLessThanOrEqual(data.console.bytes, AgentLogRing.maxBytes)
        let page = data.console.page(since: nil)
        XCTAssertGreaterThan(page.dropped + page.entries.count, 0)
        // Hello shapes
        XCTAssertEqual(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [Any]()]), [])
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": Array(repeating: 1, count: 17)]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [true]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [10_000]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [Double.nan]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": ["1"]]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "hello", "path": [1], "x": 1]))
        XCTAssertNil(AgentFrameHelloRouter.helloPath(["type": "HELLO", "path": [1]]))
    }

    /// (Lesson 2333) With ⌘ or ⌃ a capital letter is how the shortcut is written; only a written Shift is one.
    func testShortcutLettersNeedAWrittenShift() throws {
        let undo = try XCTUnwrap(AgentInput.parse("Meta+Z"))
        XCTAssertEqual(undo.modifiers, [.command])
        XCTAssertEqual(undo.characters, "z")
        XCTAssertEqual(AgentInput.EditCommand(undo), .undo)
        XCTAssertEqual(AgentInput.EditCommand(try XCTUnwrap(AgentInput.parse("Meta+z"))), .undo)
        for redo in ["Meta+Shift+Z", "Shift+Meta+z"] {
            XCTAssertEqual(AgentInput.EditCommand(try XCTUnwrap(AgentInput.parse(redo))), .redo, redo)
        }
        XCTAssertEqual(AgentInput.EditCommand(try XCTUnwrap(AgentInput.parse("Meta+A"))), .selectAll)
        XCTAssertNil(AgentInput.EditCommand(try XCTUnwrap(AgentInput.parse("Z"))))
        XCTAssertNil(AgentInput.EditCommand(try XCTUnwrap(AgentInput.parse("Control+Z"))))
        // A capital typed on its own is still ⇧ + the letter.
        let capital = try XCTUnwrap(AgentInput.parse("Z"))
        XCTAssertEqual(capital.modifiers, [.shift])
        XCTAssertEqual(capital.characters, "Z")
    }

    /// (Lesson 2333) Undo and redo run only where `UndoManager` can't raise: an exception through a Swift task crashes Aere later.
    func testRunUndoNeverAsksAManagerThatWouldRaise() {
        final class Box { var value = 0 }
        let box = Box(), manager = UndoManager()
        manager.groupsByEvent = false
        func set(_ value: Int) {
            let old = box.value
            manager.registerUndo(withTarget: box) { _ in MainActor.assumeIsolated { set(old) } }
            box.value = value
        }
        XCTAssertFalse(AgentInput.runUndo(.undo, on: nil))
        XCTAssertFalse(AgentInput.runUndo(.undo, on: manager), "nothing to undo")
        XCTAssertFalse(AgentInput.runUndo(.redo, on: manager), "nothing to redo")
        manager.beginUndoGrouping()
        set(1)
        manager.beginUndoGrouping()
        XCTAssertFalse(AgentInput.runUndo(.undo, on: manager), "inside a nested group")
        manager.endUndoGrouping()
        manager.endUndoGrouping()
        XCTAssertTrue(AgentInput.runUndo(.undo, on: manager))
        XCTAssertEqual(box.value, 0)
        XCTAssertTrue(AgentInput.runUndo(.redo, on: manager))
        XCTAssertEqual(box.value, 1)
        XCTAssertFalse(AgentInput.runUndo(.selectAll, on: manager), "not an undo")
    }
}
