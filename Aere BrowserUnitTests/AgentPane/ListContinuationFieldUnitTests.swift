@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-22, Sanskar's ask) The keys behind `ListContinuation`: ⇧Return and ⌥Return in the chat box, ⌘Z, and the
/// project's New thread box.
@MainActor
final class ListContinuationFieldUnitTests: AereUnitTestCase {
    private func makeField(_ text: String) -> AgentPaneComposerTextView {
        let field = AgentPaneComposerTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        field.isRichText = false
        field.allowsUndo = true
        field.string = text
        field.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        return field
    }

    private func press(_ modifiers: NSEvent.ModifierFlags, keyCode: UInt16 = 36, in field: NSTextView) throws {
        field.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                                           windowNumber: 0, context: nil, characters: "\r",
                                                           charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: keyCode)))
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

    func testShiftAndOptionReturnInPlainTextEmptyBoxMidLineAndBullets() throws {
        // Plain text with Shift, Option, Shift+Option, and numeric keypad Enter (keyCode 76).
        for (mods, keyCode) in [(NSEvent.ModifierFlags.shift, UInt16(36)), (.option, 36), ([.shift, .option], 36), (.shift, 76), ([.option, .numericPad], 76)] {
            let field = makeField("plain line")
            var submitted = false
            field.onSubmit = { submitted = true }
            try press(mods, keyCode: keyCode, in: field)
            XCTAssertEqual(field.string, "plain line\n", "modifiers: \(mods) keyCode: \(keyCode)")
            XCTAssertEqual(field.selectedRange(), NSRange(location: 11, length: 0))
            XCTAssertFalse(submitted)
        }

        // Empty box.
        let empty = makeField("")
        try press(.shift, in: empty)
        XCTAssertEqual(empty.string, "\n")
        XCTAssertEqual(empty.selectedRange(), NSRange(location: 1, length: 0))

        // Mid-line in plain text.
        let mid = makeField("hello world")
        mid.setSelectedRange(NSRange(location: 5, length: 0))
        try press(.shift, in: mid)
        XCTAssertEqual(mid.string, "hello\n world")
        XCTAssertEqual(mid.selectedRange(), NSRange(location: 6, length: 0))

        // Mid-line replacing a selection in plain text.
        let selected = makeField("hello world")
        selected.setSelectedRange(NSRange(location: 5, length: 1))
        try press(.shift, in: selected)
        XCTAssertEqual(selected.string, "hello\nworld")
        XCTAssertEqual(selected.selectedRange(), NSRange(location: 6, length: 0))

        // Bulleted list continues and empty bullet ends.
        let bullets = makeField("- alpha")
        try press(.shift, in: bullets)
        XCTAssertEqual(bullets.string, "- alpha\n- ")
        try press(.shift, in: bullets)
        XCTAssertEqual(bullets.string, "- alpha\n")

        // Caps Lock active does not break Shift+Enter or Option+Enter in plain text or lists.
        let capsPlain = makeField("HELLO")
        try press([.shift, .capsLock], in: capsPlain)
        XCTAssertEqual(capsPlain.string, "HELLO\n")
        try press([.option, .capsLock], in: capsPlain)
        XCTAssertEqual(capsPlain.string, "HELLO\n\n")

        let capsList = makeField("1. ONE")
        try press([.shift, .capsLock], in: capsList)
        XCTAssertEqual(capsList.string, "1. ONE\n2. ")

        // Plain newline is one undo step.
        let undoField = makeField("abc")
        try press(.shift, in: undoField)
        XCTAssertEqual(undoField.string, "abc\n")
        let undo = try XCTUnwrap(undoField.undoManager)
        undo.undo()
        XCTAssertEqual(undoField.string, "abc")
        undo.redo()
        XCTAssertEqual(undoField.string, "abc\n")

        // Direct selectors behave identically without recursion.
        let selectorField = makeField("plain")
        selectorField.insertNewlineIgnoringFieldEditor(nil)
        XCTAssertEqual(selectorField.string, "plain\n")
        selectorField.insertLineBreak(nil)
        XCTAssertEqual(selectorField.string, "plain\n\n")

        // Cmd/Ctrl combined with Shift do not insert a newline through keyDown's newline path.
        let combo = makeField("stay")
        try press([.shift, .command], in: combo)
        XCTAssertEqual(combo.string, "stay")
        try press([.shift, .control], in: combo)
        XCTAssertEqual(combo.string, "stay")
    }

    func testUndoTakesTheWholeStepBack() throws {
        let field = makeField("1. a\n2. b")
        field.setSelectedRange(NSRange(location: 4, length: 0))
        try press(.shift, in: field)
        XCTAssertEqual(field.string, "1. a\n2. \n3. b")
        XCTAssertEqual(field.selectedRange(), NSRange(location: 8, length: 0), "the caret is in the new item, not after the renumbered one")
        let undo = try XCTUnwrap(field.undoManager, "the box's own")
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

        let plainOff = makeField("hello")
        plainOff.isEditable = false
        try press(.shift, in: plainOff)
        XCTAssertEqual(plainOff.string, "hello")
    }

    func testTheNewThreadBoxContinuesTheListToo() {
        let card = ProjectNewThreadCard(frame: NSRect(x: 0, y: 0, width: 400, height: 136))
        let editor = makeField("1. first")
        XCTAssertTrue(card.control(card.taskField, textView: editor,
                                   doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))))
        XCTAssertEqual(editor.string, "1. first\n2. ")

        let plainEditor = makeField("plain task")
        XCTAssertTrue(card.control(card.taskField, textView: plainEditor,
                                   doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))))
        XCTAssertEqual(plainEditor.string, "plain task\n")
        XCTAssertTrue(card.control(card.taskField, textView: plainEditor,
                                   doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
        XCTAssertEqual(plainEditor.string, "plain task\n\n")

        // While IME marked text is active, the delegate must return false so AppKit handles composition.
        let imeEditor = makeField("nihao")
        imeEditor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 5))
        XCTAssertTrue(imeEditor.hasMarkedText())
        XCTAssertFalse(card.control(card.taskField, textView: imeEditor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(card.control(card.taskField, textView: imeEditor, doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))))
        XCTAssertFalse(card.control(card.taskField, textView: imeEditor, doCommandBy: #selector(NSResponder.insertLineBreak(_:))))
    }
}
