@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-22, Sanskar's ask) The keys behind `ListContinuation`: ⇧Return and ⌥Return in the chat box, ⌘Z, and the
/// project's New thread box.
@MainActor
final class ListContinuationFieldUnitTests: AereUnitTestCase, NSTextViewDelegate {
    private let undo = UndoManager()

    nonisolated func undoManager(for view: NSTextView) -> UndoManager? { MainActor.assumeIsolated { undo } }

    private func makeField(_ text: String) -> AgentPaneComposerTextView {
        let field = AgentPaneComposerTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        field.isRichText = false
        field.allowsUndo = true
        field.delegate = self
        field.string = text
        field.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        return field
    }

    private func press(_ modifiers: NSEvent.ModifierFlags, in field: NSTextView) throws {
        field.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                                           windowNumber: 0, context: nil, characters: "\r",
                                                           charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
    }

    func testShiftAndOptionReturnContinueTheListAndReturnSends() throws {
        let field = makeField("1. first")
        var sent: [String] = []
        field.onSubmit = { sent.append(field.string) }
        try press(.shift, in: field)
        XCTAssertEqual(field.string, "1. first\n2. ")
        XCTAssertEqual(field.selectedRange(), NSRange(location: 12, length: 0), "typing goes on after the number")
        field.insertText("second", replacementRange: field.selectedRange())
        try press(.option, in: field)
        XCTAssertEqual(field.string, "1. first\n2. second\n3. ")
        try press(.shift, in: field)
        XCTAssertEqual(field.string, "1. first\n2. second\n", "an empty item ends the list")
        try press([], in: field)
        XCTAssertEqual(sent, ["1. first\n2. second\n"])

        let plain = makeField("hello")
        try press(.shift, in: plain)
        XCTAssertEqual(plain.string, "hello\n")
    }

    func testUndoTakesTheWholeStepBack() throws {
        let field = makeField("1. a\n2. b")
        field.setSelectedRange(NSRange(location: 4, length: 0))
        try press(.shift, in: field)
        XCTAssertEqual(field.string, "1. a\n2. \n3. b")
        XCTAssertEqual(field.selectedRange(), NSRange(location: 8, length: 0), "the caret is in the new item, not after the renumbered one")
        undo.undo()
        XCTAssertEqual(field.string, "1. a\n2. b")
        XCTAssertEqual(field.selectedRange(), NSRange(location: 4, length: 0), "nothing is left selected for the next key to replace")
        undo.redo()
        XCTAssertEqual(field.string, "1. a\n2. \n3. b")
    }

    func testABoxThatIsOffStaysAsItIs() throws {
        let field = makeField("1. a")
        field.isEditable = false
        try press(.shift, in: field)
        XCTAssertEqual(field.string, "1. a", "an archived project's box")
        XCTAssertLessThanOrEqual(NSMaxRange(field.selectedRange()), 4)
    }

    func testTheNewThreadBoxContinuesTheListToo() {
        let card = ProjectNewThreadCard(frame: NSRect(x: 0, y: 0, width: 400, height: 136))
        let editor = makeField("1. first")
        XCTAssertTrue(card.control(card.taskField, textView: editor,
                                   doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))))
        XCTAssertEqual(editor.string, "1. first\n2. ")
    }
}
