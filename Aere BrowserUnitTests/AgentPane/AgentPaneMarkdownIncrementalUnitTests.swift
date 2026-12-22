@testable import Aere_Browser
import XCTest

/// (Perf, n6) `AgentPaneMarkdownParser.Incremental`, which parses only the end of a streaming answer again, gives the
/// blocks a whole parse gives: for every prefix of an answer, with the closers `settled` adds, with text taken away
/// again (a held-back table header), with "\r\n", and for random Markdown.
final class AgentPaneMarkdownIncrementalUnitTests: AereUnitTestCase {
    private let answer = """
    ## Plan

    Here is **the plan** with `code` and a [link](https://example.com).
    It wraps onto a second line.

    1. First *step*
    2. Second step

    - a bullet
      continued here

    - after a blank line, the same list
    > a quote
    lazy continuation

    | Name | Size |
    |------|------|
    | a.txt | 2 KB |
    after the table

    ```swift
    let x = 1

    ```
    ~~~
    tilde code
    ~~~
    ---
    ```markdown
    # Setup

    ```json
    {}
    ```
    More words.
    ```
    Done.

    """

    private func check(_ texts: [String], file: StaticString = #filePath, line: UInt = #line) {
        var parser = AgentPaneMarkdownParser.Incremental()
        for text in texts {
            XCTAssertEqual(parser.parse(text), AgentPaneMarkdownParser.parse(text, finished: false), text.debugDescription, file: file, line: line)
        }
    }

    func testEveryPrefixParsesAsAWholeParse() {
        let prefixes = answer.indices.map { String(answer[..<$0]) } + [answer]
        check(prefixes)
        check(prefixes.map { $0 + "**" })
        check(prefixes.map(AgentPaneStreamingMarkdown.settled))
        check(prefixes.map { $0.replacingOccurrences(of: "\n", with: "\r\n") })
    }

    func testTextTakenAwayOrChangedAboveIsParsedAgain() {
        check(["a\n\n| h | i |\n", "a\n\n", "a\n\n| h | i |\n|---|---|\n| 1 | 2 |\n", "b\n\nnew"])
        check(["- one\n\n", "- one\n\n- two\n", "- one\n\nnot an item\n", "x"])
        check([answer, "", answer, String(answer.prefix(40)), answer])
    }

    func testRandomMarkdown() {
        let pieces = ["word ", "é ", "\n", "\n\n", "- item", "  cont", "1. num", "> q", "```", "~~~", "| a | b |", "|---|---|", "x|y",
                      "```md\n", "```json\n", "\n```\n", "# head", "---", "**b", "`c", "\r\n", "\t", "- [ ] t"]
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for _ in 0..<300 {
            let full = (0..<(1 + next(60))).map { _ in pieces[next(pieces.count)] }.joined()
            var texts: [String] = []
            var end = full.startIndex
            while end < full.endIndex {
                end = full.index(end, offsetBy: 1 + next(10), limitedBy: full.endIndex) ?? full.endIndex
                texts.append(String(full[..<end]) + (next(3) == 0 ? "**" : ""))
            }
            check(texts)
        }
    }

    func testAStreamingAnswerIsNotParsedWholeEachTime() {
        var long = ""
        for n in 0..<100 { long += "Paragraph \(n) with **words**.\n\n" }
        var parser = AgentPaneMarkdownParser.Incremental()
        var whole = 0
        var end = long.startIndex
        while end < long.endIndex {
            end = long.index(end, offsetBy: 20, limitedBy: long.endIndex) ?? long.endIndex
            let text = String(long[..<end])
            XCTAssertEqual(parser.parse(text), AgentPaneMarkdownParser.parse(text, finished: false))
            whole += AgentPaneMarkdownParser.parse(text).count
        }
        XCTAssertLessThan(parser.parsedBlocks * 10, whole, "only the end is parsed again")
    }
}
