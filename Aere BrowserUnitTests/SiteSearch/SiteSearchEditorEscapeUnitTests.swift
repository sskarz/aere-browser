@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-16, found by hand) Settings ▸ Search, search keywords: Return on a row opens its Edit form, and Esc there did nothing. Esc does
/// what Cancel does: the form is empty again (or shows what was being typed for a new site), and the row has the keyboard.
@MainActor
final class SiteSearchEditorEscapeUnitTests: AereUnitTestCase {
    func testEscInTheEditFormCancels() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: .titled, backing: .buffered, defer: true)
        let editor = SiteSearchEditorView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        window.contentView = editor
        editor.layoutSubtreeIfNeeded()
        editor.nameBox.field.stringValue = "Half typed"
        let row = try XCTUnwrap(editor.rows.first)
        row.onOpen?()  // Return on the row
        XCTAssertNotNil(editor.editingID)
        XCTAssertEqual(editor.keywordBox.field.stringValue, row.engine.keyword)
        let editing = try XCTUnwrap(editor.keywordBox.field.currentEditor() as? NSTextView, "the keyword field has the keyboard")
        editing.doCommand(by: #selector(NSResponder.cancelOperation(_:)))  // Esc
        XCTAssertNil(editor.editingID)
        XCTAssertTrue(editor.cancelButton.isHidden)
        XCTAssertEqual(editor.nameBox.field.stringValue, "Half typed", "what was typed for a new site is back")
        XCTAssertEqual(editor.keywordBox.field.stringValue, "")

        // Adding a site: Esc keeps what is typed.
        window.makeFirstResponder(editor.nameBox.field)
        let adding = try XCTUnwrap(editor.nameBox.field.currentEditor() as? NSTextView)
        XCTAssertFalse(editor.control(editor.nameBox.field, textView: adding, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(editor.nameBox.field.stringValue, "Half typed")
    }
}
