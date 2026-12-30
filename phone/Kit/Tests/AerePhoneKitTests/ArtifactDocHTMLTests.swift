//
//  ArtifactDocHTMLTests.swift
//  A doc's Markdown as the page where the person types in it (docs/features/designs.md, "Docs").
//

@testable import AerePhoneKit
import Foundation
import XCTest

final class ArtifactDocHTMLTests: XCTestCase {
    func testEachBlockSaysItsLines() {
        let text = "# Plan\n\nOne line\nand its next\n- a\n\n- b\n  more\n\n> said\nlazily\n***\n```js\nx\n\n```\n\n| a | b |\n|---|---|\n| 1 |\nend"
        let lines = text.components(separatedBy: "\n")
        var places: [Range<Int>] = []
        let blocks = AgentPaneMarkdownParser.parse(text, wholeTables: true) { places.append($0) }
        XCTAssertEqual(blocks.count, places.count)
        XCTAssertEqual(places.map { lines[$0].joined(separator: "|") }, ["# Plan", "One line|and its next", "- a||- b|  more", "> said|lazily", "***", "```js|x||```", "| a | b |||---|---||| 1 |", "end"])
        XCTAssertTrue(ArtifactDocHTML.html(text, isMarked: true).hasPrefix("<h1 data-at=\"0-1\" id=\"plan\">Plan</h1>\n<p data-at=\"2-4\">"))
        XCTAssertFalse(ArtifactDocHTML.html(text).contains("data-"))
        // A block that never closes, and one read again by the book.
        places = []
        _ = AgentPaneMarkdownParser.parse("a\n```\nb", wholeTables: true) { places.append($0) }
        XCTAssertEqual(places, [0..<1, 1..<3])
        places = []
        XCTAssertEqual(AgentPaneMarkdownParser.parse("```md\n```js\nx\n```\nend", wholeTables: true) { places.append($0) }.count, places.count)
    }

    func testWhatALinkCantHoldStandsBesideIt() {
        func inline(_ text: String) -> String { ArtifactDocHTML.inline(text, budget: .init(isMarked: true)) }
        XCTAssertEqual(inline("[a](https://x.test)"), "<a href=\"https://x.test\">a</a>")
        XCTAssertEqual(inline("[a](https://x.test \"t\")"), "<a href=\"https://x.test\" data-md=\"(https://x.test &quot;t&quot;)\">a</a>")
        XCTAssertEqual(inline("[a](notes.md)"), "<span data-md=\"(notes.md)\">a</span>")
        XCTAssertEqual(inline("![a](https://x.test/p.png)"), "<a href=\"https://x.test/p.png\" data-md=\"!(https://x.test/p.png)\">a</a>")
        XCTAssertEqual(inline("![a](<p 1.png>)"), "<img alt=\"a\" src=\"p%201.png\" data-md=\"!(&lt;p 1.png&gt;)\">")
        XCTAssertEqual(inline("[a](javascript:b())"), "<span data-md=\"(javascript:b())\">a</span>")
        // No link stands in another's words.
        XCTAssertEqual(inline("[![a](https://x.test/p.png)](https://y.test)"), "<a href=\"https://y.test\"><span data-md=\"!(https://x.test/p.png)\">a</span></a>")
        XCTAssertEqual(ArtifactDocHTML.inline("[https://x.test](https://y.test)"), "<a href=\"https://y.test\">https://x.test</a>")
    }

    /// The page `tools/canvas/test.mjs` types in is this one. (After a change here: AERE_DOCS=<repo>/tools/canvas makes it anew.)
    func testTheDocOfThePagesTests() throws {
        let folder = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../../../tools/canvas").standardizedFileURL
        let doc = try String(contentsOf: folder.appendingPathComponent("doc.md"), encoding: .utf8)
        XCTAssertEqual(ArtifactDocHTML.html(doc, isMarked: true), try String(contentsOf: folder.appendingPathComponent("doc.html"), encoding: .utf8))
    }

    /// A doc loses nothing: cells the header has no column for, and lists far in.
    func testAllOfATableAndAListIsShown() {
        let table = ArtifactDocHTML.html("| a | b |\n|---|---|\n| 1 | 2 | 3 |\n| x || y |\n| z |")
        for cell in [">2 | 3<", "| y<", "colspan=\"1\""] { XCTAssertTrue(table.contains(cell), "\(cell) in \(table)") }
        let deep = (0..<7).map { String(repeating: "  ", count: $0) + "- \($0)" }.joined(separator: "\n")
        XCTAssertEqual(ArtifactDocHTML.html(deep), (0..<7).map { "<ul><li>\($0)" }.joined() + String(repeating: "</li></ul>", count: 7) + "\n")
        XCTAssertEqual(ArtifactDocHTML.html("# Aere state"), "<h1 id=\"aere-state-1\">Aere state</h1>\n")
    }

    func testAHeadingKeepsItsOwnSigns() {
        XCTAssertEqual(ArtifactDocHTML.html("# C#\n## Two ##\n# #"), "<h1 id=\"c\">C#</h1>\n<h2 id=\"two\">Two</h2>\n<h1 id=\"\"></h1>\n")
    }

    /// For `tools/canvas/test.mjs`: every .md in AERE_DOCS as the page has it, beside it.
    func testMakesPages() throws {
        guard let folder = ProcessInfo.processInfo.environment["AERE_DOCS"] else { throw XCTSkip("AERE_DOCS names no folder") }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) where name.hasSuffix(".md") {
            let file = URL(fileURLWithPath: folder).appendingPathComponent(name)
            try Data(ArtifactDocHTML.html(String(contentsOf: file, encoding: .utf8), isMarked: true).utf8).write(to: file.deletingPathExtension().appendingPathExtension("html"))
        }
    }
}
