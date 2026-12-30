//
//  ItemDeleteConfirmUnitTests.swift
//  Aere BrowserUnitTests
//
//  (Managing things) The delete question: which part is bold, and which click answers it.
//

import AppKit
import XCTest
@testable import Aere_Browser

@MainActor
final class ItemDeleteConfirmUnitTests: XCTestCase {
    /// What is drawn in the question's own (first) font.
    private func boldPart(of question: String) -> String {
        let text = ItemDeleteConfirm.styled(question, like: ScribbleLabels.body("", size: 13, swatch: .ink, weight: .semibold))
        XCTAssertEqual(text.string, question, "Every word is kept")
        var range = NSRange()
        _ = text.attribute(.font, at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length))
        return (question as NSString).substring(with: range)
    }

    func testTheQuestionIsBoldAndWhatFollowsIsNot() {
        XCTAssertEqual(boldPart(of: "Delete t3? Its chat goes; its artifacts stay."), "Delete t3? ")
        XCTAssertEqual(boldPart(of: "Delete “Why us? A pitch”? It goes from Aere."), "Delete “Why us? A pitch”? ", "A name may ask too")
        XCTAssertEqual(boldPart(of: "Delete a4 · Why us? A pitch?"), "Delete a4 · Why us? A pitch?", "Nothing follows: all of it is the question")
    }

    func testALongQuestionScrollsAndIsWholeInThere() throws {
        let short = ItemDeleteConfirm(question: "Delete t3? Its chat goes.")
        XCTAssertNil(short.questionLabel.enclosingScrollView)
        let long = ItemDeleteConfirm(question: "Bring them over? \n" + (1...40).map { "Plugin \($0): runs a script by itself when a chat starts." }.joined(separator: "\n"))
        let scroll = try XCTUnwrap(long.questionLabel.enclosingScrollView), label = long.questionLabel
        XCTAssertEqual(scroll.frame.height, ItemDeleteConfirm.mostTextHeight)
        XCTAssertGreaterThanOrEqual(label.frame.height, 41 * 14, "every line has its place")
        XCTAssertLessThanOrEqual(label.frame.width, scroll.contentSize.width)
        XCTAssertFalse(scroll.autohidesScrollers, "it shows that there is more")
        XCTAssertGreaterThan(long.deleteButton.frame.minY, scroll.frame.maxY)
        XCTAssertGreaterThan(long.view.frame.height, long.deleteButton.frame.maxY)
    }

    /// The question hangs on the window, above the section it was asked in: it still goes when that section shows something else
    /// (the keys of another profile), also when the row itself was made again meanwhile.
    func testAQuestionGoesWithTheSectionItWasAskedIn() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let section = NSView(), other = NSView(), row = NSView(), button = NSButton()
        [section, other].forEach { window.contentView?.addSubview($0) }
        section.addSubview(row)
        row.addSubview(button)
        var removed = 0
        ItemDeleteConfirm.ask("Remove the key?", at: button) { removed += 1 }
        ItemDeleteConfirm.withdraw(askedIn: other)
        XCTAssertNotNil(ItemDeleteConfirm.last?.onDelete, "asked somewhere else")
        row.removeFromSuperview()
        ItemDeleteConfirm.withdraw(askedIn: section)
        XCTAssertNil(ItemDeleteConfirm.last?.onDelete)
        ItemDeleteConfirm.last?.confirm()
        XCTAssertEqual(removed, 0)
    }

    func testOnlyTheClickThatClosedTheQuestionAnswersIt() {
        XCTAssertTrue(ItemDeleteConfirm.isAnswer(clickAt: 5, closedAt: nil, isOpen: true))
        XCTAssertTrue(ItemDeleteConfirm.isAnswer(clickAt: 5, closedAt: 5, isOpen: false), "The popover closed itself first")
        XCTAssertFalse(ItemDeleteConfirm.isAnswer(clickAt: 6, closedAt: 5, isOpen: false), "A later click does its own job")
        XCTAssertFalse(ItemDeleteConfirm.isAnswer(clickAt: 6, closedAt: nil, isOpen: false))
    }
}
