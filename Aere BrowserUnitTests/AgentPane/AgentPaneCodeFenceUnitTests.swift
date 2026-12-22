@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-22) A ```markdown block with its own code blocks, three backticks for both, is one box to its end, and no
/// answer ends with an empty code box.
final class AgentPaneCodeFenceUnitTests: AereUnitTestCase {
    private func parse(_ text: String) -> [AgentPaneMarkdownBlock] { AgentPaneMarkdownParser.parse(text) }

    /// The shape of the reported answer: a prompt in a Markdown block, with a JSON block in the middle.
    private let prompt = """
    # Set up my server

    ```json
    {
      "mcpServers": {}
    }
    ```

    (Or use `pip install`.)

    ### What I need you to do
    1. **Wire it up:** check the file.
    2. **Verify:** list the channels.
    """

    func testAMarkdownBlockWithACodeBlockInsideIsOneBox() {
        for language in ["markdown", "md", "MDX", "text", "txt", "plaintext", ""] {
            XCTAssertEqual(parse("Here it is:\n\n```\(language)\n\(prompt)\n```"),
                           [.paragraph("Here it is:"), .code(language: language, text: prompt)])
        }
        XCTAssertEqual(parse("```markdown\n\(prompt)\n```\nPaste it in."),
                       [.code(language: "markdown", text: prompt), .paragraph("Paste it in.")])
        let tildes = prompt.replacingOccurrences(of: "```", with: "~~~")
        XCTAssertEqual(parse("~~~markdown\n\(tildes)\n~~~"), [.code(language: "markdown", text: tildes)])
        let two = "```sh\nls\n```\nthen\n```md\n```js\nx\n```\n```"
        XCTAssertEqual(parse("```markdown\n\(two)\n```\nDone."), [.code(language: "markdown", text: two), .paragraph("Done.")])
    }

    func testOtherFencesAreReadAsBefore() {
        XCTAssertEqual(parse("```swift\nlet x = 1\n```\nAfter"), [.code(language: "swift", text: "let x = 1"), .paragraph("After")])
        XCTAssertEqual(parse("```markdown\n# Title\n```\nAfter"), [.code(language: "markdown", text: "# Title"), .paragraph("After")])
        XCTAssertEqual(parse("```bash\nls\n```json\n{}\n```\nAfter"), [.code(language: "bash", text: "ls\n```json\n{}"), .paragraph("After")],
                       "a block of code holds no others")
        XCTAssertEqual(parse("```markdown\n```npm i``` first\n```\nAfter"),
                       [.code(language: "markdown", text: "```npm i``` first"), .paragraph("After")])
        // Longer fences outside, the way it should be written: a shorter one inside opens nothing.
        XCTAssertEqual(parse("````markdown\n```json\n{}\n```\n````\nAfter"),
                       [.code(language: "markdown", text: "```json\n{}\n```"), .paragraph("After")])
        XCTAssertEqual(parse("````markdown\n```json\n````\nAfter"), [.code(language: "markdown", text: "```json"), .paragraph("After")])
    }

    /// Fences that don't pair up as blocks in blocks: the finished answer is read by the book, so the rest of it is never
    /// swallowed by one box.
    func testFencesThatDoNotPairUpAreReadByTheBook() {
        let rest = "Then your JSON.\n\n## Next\n```swift\nlet x = 1\n```\nBye"
        let drawn: [AgentPaneMarkdownBlock] = [.paragraph("Then your JSON."), .heading(level: 2, text: "Next"),
                                               .code(language: "swift", text: "let x = 1"), .paragraph("Bye")]
        for language in ["text", "markdown", ""] {
            XCTAssertEqual(parse("```\(language)\n```json\n```\n\(rest)"), [.code(language: language, text: "```json")] + drawn)
        }
        XCTAssertEqual(parse("```text\n``` closes the block\n```\n\(rest)"),
                       [.code(language: "text", text: "``` closes the block")] + drawn)
        // Many of them: read again once, not once each.
        let many = String(repeating: "```md\n```js\nx\n```\n", count: 5_000)
        let start = Date()
        XCTAssertEqual(parse(many).count, 5_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    /// The box view's own rule: when the stream ends with the same text, it is read again as a finished answer.
    @MainActor
    func testTheEndOfTheStreamReadsTheAnswerAgain() {
        let answer = "```text\n```json\n```\nThen your JSON."
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.isStreaming = true
        view.show(answer)
        XCTAssertEqual(view.blockViews.count, 1)
        view.isStreaming = false
        view.show(answer)
        XCTAssertEqual(view.blockViews.count, 2)
        XCTAssertEqual((view.blockViews.first as? AgentPaneCodeBlockView)?.code, "```json")
    }

    func testACodeBlockWithNothingInItIsNotDrawn() {
        for empty in ["```", "```\n", "```\n```", "```\n\n  \n```", "```json\n", "~~~\n~~~"] {
            XCTAssertEqual(parse("Done.\n\(empty)"), [.paragraph("Done.")], empty.debugDescription)
        }
        XCTAssertEqual(parse("One\n```\n```\nTwo"), [.paragraph("One"), .paragraph("Two")])
    }

    /// While it streams: one box that only grows, never an empty one, never the prompt's words outside it.
    func testEveryPrefixOfTheReportedAnswerIsOneGrowingBox() {
        let answer = "```markdown\n\(prompt)\n```"
        var parser = AgentPaneMarkdownParser.Incremental()
        var last = ""
        for end in answer.indices.dropFirst() {
            let shown = AgentPaneStreamingMarkdown.settled(String(answer[..<end]))
            let blocks = parser.parse(shown)
            XCTAssertEqual(blocks, AgentPaneMarkdownParser.parse(shown, finished: false))
            guard !blocks.isEmpty else { continue }
            guard blocks.count == 1, case .code("markdown", let text) = blocks[0] else { return XCTFail("\(blocks)") }
            XCTAssertFalse(text.allSatisfy(\.isWhitespace))
            XCTAssertTrue(text.hasPrefix(last.trimmingCharacters(in: .newlines)), "\(last.debugDescription) -> \(text.debugDescription)")
            last = text
        }
        XCTAssertEqual(parser.parse(answer), parse(answer))
        XCTAssertEqual(parse(answer), [.code(language: "markdown", text: prompt)])
    }
}
