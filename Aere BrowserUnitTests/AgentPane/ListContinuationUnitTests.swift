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
        let result = edit.changes.reduce(plain) { $0.replacingCharacters(in: $1.range, with: $1.replacement) as NSString }
        return result.replacingCharacters(in: NSRange(location: edit.caret, length: 0), with: "|")
    }

    func testANewLineAddsTheNextNumber() {
        XCTAssertEqual(newLine("1. aere bot is already in server|"), "1. aere bot is already in server\n2. |")
        XCTAssertEqual(newLine("Do these:\n1. a\n2. b|"), "Do these:\n1. a\n2. b\n3. |")
        XCTAssertEqual(newLine("9) a|"), "9) a\n10) |")
        XCTAssertEqual(newLine("  1.  a|"), "  1.  a\n  2.  |", "the indent and the gap stay")
        XCTAssertEqual(newLine("1.\u{A0}a|"), "1.\u{A0}a\n2.\u{A0}|", "⌥Space after the dot")
        XCTAssertNil(newLine("999. a|"))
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
        XCTAssertEqual(newLine("a. x\n1. y\n2. z\nb. w|"), "a. x\n1. y\n2. z\nb. w\nc. |", "numbers under a letter, no indent")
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
        XCTAssertEqual(newLine("```ls``` lists\n1. x|"), "```ls``` lists\n1. x\n2. |", "code within a line isn't a block")
    }

    func testAnEmptyItemEndsTheList() {
        XCTAssertEqual(newLine("1. a\n2. |"), "1. a\n|")
        XCTAssertEqual(newLine("- a\n- |"), "- a\n|")
        XCTAssertEqual(newLine("1. a\n2. |\n\nmore"), "1. a\n|\n\nmore")
        XCTAssertEqual(newLine("1. a\n\ta. b\n\tb. |"), "1. a\n\ta. b\n2. |", "back up to the list around it")
        XCTAssertEqual(newLine("1. a\n   - b\n   - |\n2. c"), "1. a\n   - b\n2. |\n3. c")
        XCTAssertEqual(newLine("1. a\n2. |\n3. b\n4. c"), "1. a\n|\n2. b\n3. c", "a change of mind gives the numbers back")
        XCTAssertEqual(newLine("1. a\n\nOther text.\n\n  - x\n  - |"), "1. a\n\nOther text.\n\n  - x\n|",
                       "a list further up isn't around it")
        XCTAssertEqual(newLine("\t1. a\n\t2. |"), "\t1. a\n|", "no list around it")
    }

    func testTheItemsAfterItAreRenumbered() {
        XCTAssertEqual(newLine("1. a|\n2. b\n3. c"), "1. a\n2. |\n3. b\n4. c")
        XCTAssertEqual(newLine("1. a|\n\tx. deeper\n\n2. b\nend\n3. c"), "1. a\n2. |\n\tx. deeper\n\n3. b\nend\n3. c")
        XCTAssertEqual(newLine("1. a|\n   more on a\n2. b"), "1. a\n2. |\n   more on a\n3. b", "an item's second line")
        XCTAssertEqual(newLine("1. a|\n1. b"), "1. a\n2. |\n1. b", "another list")
        XCTAssertEqual(newLine("9. a|\n10. b\n11. c\n"), "9. a\n10. |\n11. b\n12. c\n")
        XCTAssertEqual(newLine("a. a|\nb. b"), "a. a\nb. |\nc. b")
    }

    func testInTheMiddleAndOverASelection() {
        XCTAssertEqual(newLine("1. one|two"), "1. one\n2. |two")
        XCTAssertEqual(newLine("1. one<gone>two\n2. b"), "1. one\n2. |two\n3. b")
        XCTAssertEqual(newLine("1. a<b\n2. c>d\n3. e"), "1. a\n2. |d\n3. e")
        XCTAssertEqual(newLine("1. a<b\n2. c\n3. d>e\n4. f"), "1. a\n2. |e\n3. f")
        XCTAssertEqual(newLine("1. a<b\n>2. c\n3. d"), "1. a\n2. |c\n3. d", "the number isn't doubled")
        XCTAssertEqual(newLine("1. a<b\n2>. c\n3. d"), "1. a\n2. |c\n3. d")
    }

    func testSelectionsOutsideTheTextAreRefused() {
        XCTAssertNil(ListContinuation(newLineIn: "1. a", selection: NSRange(location: 9, length: 0)))
        XCTAssertNil(ListContinuation(newLineIn: "1. a", selection: NSRange(location: NSNotFound, length: 0)))
    }
}
