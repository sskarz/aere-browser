@testable import Aere_Browser
import AppKit
import XCTest

/// (2026-12-16, smooth streaming) An answer still streaming is drawn without half-parsed Markdown: markers it opened are
/// closed for now, lines that may still become another block wait, a table appears once its separator came, and new
/// words fade in instead of popping.
@MainActor
final class AgentPaneStreamingMarkdownUnitTests: AereUnitTestCase {
    private func settled(_ text: String) -> String { AgentPaneStreamingMarkdown.settled(text) }

    func testOpenedInlineMarkersAreClosedForNow() {
        XCTAssertEqual(settled("Hello **wor"), "Hello **wor**")
        XCTAssertEqual(settled("Hello **bold "), "Hello **bold**", "a closer can't follow a space")
        XCTAssertEqual(settled("**bold** and *it"), "**bold** and *it*")
        XCTAssertEqual(settled("***both"), "***both***")
        XCTAssertEqual(settled("_ital"), "_ital_")
        XCTAssertEqual(settled("~~gone"), "~~gone~~")
        XCTAssertEqual(settled("use `npm i"), "use `npm i`")
        XCTAssertEqual(settled("**see `a*b"), "**see `a*b`**", "no markers inside code")
        XCTAssertEqual(settled("- **Ke"), "- **Ke**", "a list item's words")
        XCTAssertEqual(settled("## Big **ne"), "## Big **ne**", "a heading's words")
    }

    func testMarkersWithNothingAfterThemWait() {
        XCTAssertEqual(settled("Hello **"), "Hello ")
        XCTAssertEqual(settled("Hello *"), "Hello ")
        XCTAssertEqual(settled("use `"), "use ")
        XCTAssertEqual(settled("ends with \\"), "ends with ")
        XCTAssertEqual(settled("**done**"), "**done**", "a closing marker shows")
    }

    /// (Security review N5, SEC-E2) A long line of openers and closers that match nothing (an agent can be steered into
    /// writing one) is settled in linear time: it runs on every streamed frame.
    func testPathologicalMarkersStayFast() {
        let line = String(repeating: "_a ", count: 10_000) + String(repeating: "a* ", count: 10_000)
        let start = Date()
        let out = settled(line)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, "settled must not scan the open markers for every closer")
        XCTAssertTrue(out.hasSuffix("_"), "the openers are still closed for now")
    }

    func testPlainTextIsLeftAlone() {
        XCTAssertEqual(settled("my_var_name is set"), "my_var_name is set")
        XCTAssertEqual(settled("2 * 3 = 6"), "2 * 3 = 6")
        XCTAssertEqual(settled("array[i"), "array[i")
        XCTAssertEqual(settled("One line.\nTwo lines.\n"), "One line.\nTwo lines.\n")
        XCTAssertEqual(settled("- **Key**: value"), "- **Key**: value")
        XCTAssertEqual(settled(""), "")
    }

    func testAStillComingLinkShowsItsWords() {
        XCTAssertEqual(settled("see [the docs](https://exa"), "see the docs")
        XCTAssertEqual(settled("see [the do"), "see the do")
        XCTAssertEqual(settled("see [the docs]"), "see the docs", "words already on show stay while \"(\" is awaited")
        XCTAssertEqual(settled("see [1] here"), "see [1] here")
        XCTAssertEqual(settled("see [the docs](https://example.com) now"), "see [the docs](https://example.com) now")
    }

    /// Codex's links: the address in angle brackets, with spaces.
    func testAStillComingAddressWithSpacesShowsTheLinksWords() {
        let whole = "see [the mockup](</Users/me/Application Support/a_b (1)/index.html>) now"
        for cut in 5...whole.count {
            let shown = settled(String(whole.prefix(cut)))
            XCTAssertFalse(shown.contains("](<") && !shown.contains(">)"), shown)
        }
        XCTAssertEqual(settled(String(whole.prefix(40))), "see the mockup")
        XCTAssertEqual(settled("see [the mockup](</Users/me/a (1)"), "see the mockup", "a \")\" in it doesn't end it")
        XCTAssertEqual(settled("see [the site](<https://exa"), "see the site")
        XCTAssertEqual(settled("see [notes](/Users/me/My Fi"), "see notes")
        XCTAssertEqual(settled(whole), whole)
    }

    func testAnAddressWithSpacesIsReadAfterManyPlainLinks() {
        let plain = (1...30).map { "[\($0)](https://example.com/\($0)) " }.joined()
        XCTAssertEqual(AgentPaneMarkdownAddress.spelledOut(plain + "[x](</a b.md>)"), plain + "[x](/a%20b.md)")
        XCTAssertEqual(settled(plain + "[x](</a b"), plain + "x")
    }

    func testManyAddressesStayFast() {
        let ticks = (1...200).map { String(repeating: "`", count: $0) + "a" }.joined()
        for line in [String(repeating: "[a](/b) ", count: 5_000), String(repeating: "[a](</b", count: 5_000), String(repeating: "[a](/b", count: 5_000), "[a](b)" + ticks] {
            let start = Date()
            _ = AgentPaneMarkdownAddress.spelledOut(line)
            _ = settled(line)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, String(line.prefix(20)))
        }
    }

    func testALineThatMayBecomeAnotherBlockWaits() {
        XCTAssertEqual(settled("Intro\n#"), "Intro\n")
        XCTAssertEqual(settled("Intro\n## Ti"), "Intro\n## Ti")
        XCTAssertEqual(settled("Intro\n1."), "Intro\n")
        XCTAssertEqual(settled("Intro\n12"), "Intro\n")
        XCTAssertEqual(settled("Intro\n1. Fir"), "Intro\n1. Fir")
        XCTAssertEqual(settled("Intro\n-"), "Intro\n")
        XCTAssertEqual(settled("Intro\n--"), "Intro\n")
        XCTAssertEqual(settled("Intro\n>"), "Intro\n")
        XCTAssertEqual(settled("Intro\n``"), "Intro\n")
        XCTAssertEqual(settled("Intro\n```swi"), "Intro\n")
        XCTAssertEqual(settled("#"), "")
    }

    func testATaskBoxWaitsForItsWords() {
        for partial in ["- [", "- [ ", "- [x", "- [ ]", "- [x]", "- [X]"] {
            XCTAssertEqual(settled("Todo\n" + partial), "Todo\n", partial)
        }
        XCTAssertEqual(settled("Todo\n- [x] Do"), "Todo\n- [x] Do")
        XCTAssertEqual(settled("Todo\n- [docs](https://exa"), "Todo\n- docs")
    }

    func testBoldOpenedOnAnEarlierLineOfTheParagraphIsClosed() {
        XCTAssertEqual(settled("This is **bold\nconti"), "This is **bold\nconti**")
        XCTAssertEqual(settled("- item **a\nNext"), "- item **a\nNext", "a list item is a block of its own")
        XCTAssertEqual(settled("Para **a\n\nNew"), "Para **a\n\nNew", "a blank line ends the paragraph")
    }

    func testATableWithoutEdgePipesAlsoAppearsWhole() {
        XCTAssertEqual(settled("Intro\nName | Size\n"), "Intro\n")
        XCTAssertEqual(settled("Intro\nName | Size\n---|"), "Intro\n")
        XCTAssertEqual(settled("Intro\nName | Size\n---|---\na.txt | 2"), "Intro\nName | Size\n---|---\n")
        XCTAssertEqual(settled("A | B is a choice.\nThen more"), "A | B is a choice.\nThen more")
    }

    func testATableAppearsOnceItsSeparatorCame() {
        XCTAssertEqual(settled("Intro\n| a | b"), "Intro\n")
        XCTAssertEqual(settled("Intro\n| a | b |\n"), "Intro\n", "the header waits for its separator")
        XCTAssertEqual(settled("Intro\n| a | b |\n|--"), "Intro\n")
        XCTAssertEqual(settled("Intro\n| a | b |\n|---|---|\n"), "Intro\n| a | b |\n|---|---|\n")
        XCTAssertEqual(settled("Intro\n| a | b |\n|---|---|\n| 1 | 2"), "Intro\n| a | b |\n|---|---|\n",
                       "a row appears whole")
        XCTAssertEqual(settled("Intro\n| a | b |\n|---|---|\n| 1 | 2 |\n"), "Intro\n| a | b |\n|---|---|\n| 1 | 2 |\n")
        // And the parser sees a table the moment it shows.
        let blocks = AgentPaneMarkdownParser.parse(settled("Intro\n| a | b |\n|---|---|\n| 1 | 2"))
        guard case .table = blocks.last else { return XCTFail("\(blocks)") }
    }

    func testCodeStreamsButItsClosingFenceWaits() {
        XCTAssertEqual(settled("```swift\nlet x = 1"), "```swift\nlet x = 1")
        XCTAssertEqual(settled("```swift\nlet x = 1\n``"), "```swift\nlet x = 1\n")
        XCTAssertEqual(settled("```swift\nlet x = 1\n```\nAfter **it"), "```swift\nlet x = 1\n```\nAfter **it**")
        XCTAssertEqual(settled("```\n**not bold"), "```\n**not bold", "nothing is closed inside code")
    }

    /// Every prefix of a real answer: no raw `**`, `#` line or pipe row ever shows, and what is drawn only grows.
    func testEveryPrefixOfAnAnswerDrawsWithoutRawMarkdown() {
        let answer = """
        ## Plan

        Here is **the plan** with `code` and a [link](https://example.com).

        1. First *step*
        2. Second step

        | Name | Size |
        |------|------|
        | a.txt | 2 KB |

        ```swift
        let x = 1
        ```
        Done.
        """
        var previousWords = ""
        for end in answer.indices {
            let shown = settled(String(answer[..<end]))
            let blocks = AgentPaneMarkdownParser.parse(shown)
            for block in blocks {
                switch block {
                case .paragraph(let text), .heading(_, let text):
                    let drawn = String(AgentPaneMarkdownStyle.inline(text, font: .systemFont(ofSize: 13)).string)
                    XCTAssertFalse(drawn.contains("**") || drawn.hasPrefix("#") || drawn.hasPrefix("|") || drawn.contains("]("),
                                   "raw Markdown drawn at \(answer.distance(from: answer.startIndex, to: end)): \(drawn)")
                case .list(let items):
                    for item in items {
                        let drawn = AgentPaneMarkdownStyle.inline(item.text, font: .systemFont(ofSize: 13)).string
                        XCTAssertFalse(drawn.contains("*"), "raw Markdown in a list item: \(drawn)")
                    }
                default: break
                }
            }
            // The plain words on show never go backwards (nothing shown is taken away again).
            let words = shown.filter { $0.isLetter }
            XCTAssertTrue(words.hasPrefix(previousWords.prefix(max(0, previousWords.count - 12))),
                          "words went backwards: \(previousWords) -> \(words)")
            previousWords = words
        }
        XCTAssertEqual(settled(answer), answer, "the whole answer, its last line done, is drawn as sent")
    }

    func testNewWordsFadeInWhileStreaming() throws {
        try XCTSkipIf(AereTheme.reduceMotion, "no fade with Reduce Motion")
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.fadesNewText = true
        view.show("Hello")
        let text = try XCTUnwrap(view.blockViews.first as? AgentPaneTextBlockView)
        XCTAssertEqual(text.fadingCharacters, 5)
        view.show("Hello world")
        XCTAssertEqual(text.fadingCharacters, 11, "the new words fade in on their own")
        view.fadesNewText = false
        view.show("Hello world again")
        XCTAssertEqual(text.fadingCharacters, 11, "a finished answer's text shows at once")
    }
}
