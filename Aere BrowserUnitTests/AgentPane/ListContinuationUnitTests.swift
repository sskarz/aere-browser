@testable import Aere_Browser
import Foundation
import XCTest

/// (2026-12-22, Sanskar's ask) ⇧Return in the chat box continues a numbered list like Google Docs: the text rules.
/// "|" is the caret in every text here. The keys themselves are in `ListContinuationFieldUnitTests`.
@MainActor
final class ListContinuationUnitTests: AereUnitTestCase {
    /// `text` after a new line at its "|" ("<…>" a selection); nil when the new line is a plain one.
    private func newLine(_ text: String) -> String? {
        var plain = text as NSString
        let selection: NSRange
        if plain.contains("<") {
            let start = plain.range(of: "<").location
            plain = plain.replacingOccurrences(of: "<", with: "") as NSString
            selection = NSRange(location: start, length: plain.range(of: ">").location - start)
            plain = plain.replacingOccurrences(of: ">", with: "") as NSString
        } else {
            selection = NSRange(location: plain.range(of: "|").location, length: 0)
            plain = plain.replacingOccurrences(of: "|", with: "") as NSString
        }
        guard let edit = ListContinuation(newLineIn: plain as String, selection: selection) else { return nil }
        let result = plain.replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return result.replacingCharacters(in: NSRange(location: edit.caret, length: 0), with: "|")
    }

    func testANewLineAddsTheNextNumber() {
        XCTAssertEqual(newLine("1. aere bot is already in server|"), "1. aere bot is already in server\n2. |")
        XCTAssertEqual(newLine("Do these:\n1. a\n2. b|"), "Do these:\n1. a\n2. b\n3. |")
        XCTAssertEqual(newLine("9) a|"), "9) a\n10) |")
        XCTAssertEqual(newLine("  1.  a|"), "  1.  a\n  2.  |", "the indent and the gap stay")
        XCTAssertEqual(newLine("1. 👩‍👩‍👧 é|"), "1. 👩‍👩‍👧 é\n2. |")
    }

    func testLettersRomanNumbersAndBullets() {
        XCTAssertEqual(newLine("a. x|"), "a. x\nb. |")
        XCTAssertEqual(newLine("A) x\nB) y|"), "A) x\nB) y\nC) |")
        XCTAssertEqual(newLine("i. x|"), "i. x\nii. |")
        XCTAssertEqual(newLine("i. x\nii. y\niii. z|"), "i. x\nii. y\niii. z\niv. |")
        XCTAssertEqual(newLine("I. x\nII. y|"), "I. x\nII. y\nIII. |")
        XCTAssertEqual(newLine("viii. x\nix. y|"), "viii. x\nix. y\nx. |")
        XCTAssertEqual(newLine("h. x\ni. y|"), "h. x\ni. y\nj. |", "i after h is a letter")
        XCTAssertEqual(newLine("- x|"), "- x\n- |")
        XCTAssertEqual(newLine("\t• x|"), "\t• x\n\t• |")
    }

    func testPlainTextStaysPlain() {
        for text in ["hello|", "|", "1.5 is a number|", "1.|", "in 2026. ok|", "2026. A year|", "etc. and so on|", "J. Smith wrote|",
                     "ok. sure|", "mix. it|", "1. a\n|", "|1. a", "1|. a", "-5 degrees|", "y. x\nz. y|",
                     "```\n- x|", "1. a\n\n```yaml\n- x|"] {
            XCTAssertNil(newLine(text), text)
        }
        XCTAssertEqual(newLine("```\ncode\n```\n- x|"), "```\ncode\n```\n- x\n- |", "after the code block it is a list again")
    }

    func testAnEmptyItemEndsTheList() {
        XCTAssertEqual(newLine("1. a\n2. |"), "1. a\n|")
        XCTAssertEqual(newLine("- a\n- |"), "- a\n|")
        XCTAssertEqual(newLine("1. a\n2. |\n\nmore"), "1. a\n|\n\nmore")
        XCTAssertEqual(newLine("1. a\n\ta. b\n\tb. |"), "1. a\n\ta. b\n2. |", "back up to the list around it")
        XCTAssertEqual(newLine("1. a\n   - b\n   - |\n2. c"), "1. a\n   - b\n2. |\n3. c")
        XCTAssertEqual(newLine("\t1. a\n\t2. |"), "\t1. a\n|", "no list around it")
    }

    func testTheItemsAfterItAreRenumbered() {
        XCTAssertEqual(newLine("1. a|\n2. b\n3. c"), "1. a\n2. |\n3. b\n4. c")
        XCTAssertEqual(newLine("1. a|\n\tx. deeper\n\n2. b\nend\n3. c"), "1. a\n2. |\n\tx. deeper\n\n3. b\nend\n3. c")
        XCTAssertEqual(newLine("1. a|\n1. b"), "1. a\n2. |\n1. b", "another list")
        XCTAssertEqual(newLine("9. a|\n10. b\n11. c\n"), "9. a\n10. |\n11. b\n12. c\n")
        XCTAssertEqual(newLine("a. a|\nb. b"), "a. a\nb. |\nc. b")
    }

    func testInTheMiddleAndOverASelection() {
        XCTAssertEqual(newLine("1. one|two"), "1. one\n2. |two")
        XCTAssertEqual(newLine("1. one<gone>two\n2. b"), "1. one\n2. |two\n3. b")
        XCTAssertEqual(newLine("1. a<b\n2. c>d\n3. e"), "1. a\n2. |d\n3. e")
    }

    func testSelectionsOutsideTheTextAreRefused() {
        XCTAssertNil(ListContinuation(newLineIn: "1. a", selection: NSRange(location: 9, length: 0)))
        XCTAssertNil(ListContinuation(newLineIn: "1. a", selection: NSRange(location: NSNotFound, length: 0)))
    }
}
