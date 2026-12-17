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

    func testOnlyTheClickThatClosedTheQuestionAnswersIt() {
        XCTAssertTrue(ItemDeleteConfirm.isAnswer(clickAt: 5, closedAt: nil, isOpen: true))
        XCTAssertTrue(ItemDeleteConfirm.isAnswer(clickAt: 5, closedAt: 5, isOpen: false), "The popover closed itself first")
        XCTAssertFalse(ItemDeleteConfirm.isAnswer(clickAt: 6, closedAt: 5, isOpen: false), "A later click does its own job")
        XCTAssertFalse(ItemDeleteConfirm.isAnswer(clickAt: 6, closedAt: nil, isOpen: false))
    }
}
