@testable import Aere_Browser
import Foundation
import XCTest

/// (Unit tier) The AI features' pure rules: token budgets (chunking and packing), the title tidier's answer checks,
/// download-name tidying and the answer row title. From `AIFoundationE2ETests`, `TidyTabsE2ETests+Titles`,
/// `AIExtrasE2ETests+Downloads` and `+QA`, whose tests with real tabs and the fake model stay in the E2E tier.
@MainActor
final class AIUnitTests: AereUnitTestCase {
    /// Chunking invariants at both context sizes, one enormous sentence and CJK, packing tab lines into batches.
    ///
    /// Merged from: AdversarialAIFoundationE2ETests.testChunkingInvariantsAtBothContextSizes, AdversarialAIFoundationE2ETests.testChunkingOneEnormousSentenceAndCJK, AdversarialAIFoundationE2ETests.testPackingTabLinesIntoBatches.
    /// Also guards: #743.
    func testChunkingAndPacking() async throws {
        scenario("AdversarialAIFoundationE2ETests.testChunkingInvariantsAtBothContextSizes") {
            let sentence = "The quick brown fox jumps over the lazy dog near the old stone bridge. "
            let paragraph = String(repeating: sentence, count: 12)
            let text = (0..<40).map { "Part \($0). " + paragraph }.joined(separator: "\n\n")
            let total = AITokenBudget.estimateTokens(text)
            for context in [4096, 8192] {
                let budget = AITokenBudget(contextSize: context, instructionTokens: 120, answerTokens: 400).inputTokens
                let chunks = AITokenBudget.chunks(of: text, budget: budget)
                XCTAssertGreaterThan(chunks.count, 1, "\(total) tokens do not fit \(budget)")
                for chunk in chunks { XCTAssertLessThanOrEqual(AITokenBudget.estimateTokens(chunk), budget, "chunk within the budget at \(context)") }
                // Nothing is lost: every part number appears, in order.
                let joined = chunks.joined(separator: "\n")
                var position = joined.startIndex
                for part in 0..<40 {
                    let range = joined.range(of: "Part \(part). ", range: position..<joined.endIndex)
                    XCTAssertNotNil(range, "Part \(part) at \(context)")
                    if let range { position = range.upperBound }
                }
                // Each later chunk starts with the previous chunk's last sentence.
                for index in 1..<chunks.count {
                    let previousLast = chunks[index - 1].split(separator: "\n").last.map(String.init) ?? ""
                    let tail = previousLast.trimmingCharacters(in: .whitespaces).split(separator: ".").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                    XCTAssertTrue(chunks[index].contains(tail), "Overlap sentence at chunk \(index) (\(context))")
                }
            }
            let fits = AITokenBudget.chunks(of: "One short page.", budget: 1000)
            XCTAssertEqual(fits, ["One short page."])
            XCTAssertEqual(AITokenBudget.chunks(of: "", budget: 100), [])
            XCTAssertEqual(AITokenBudget.chunks(of: "  \n\n  ", budget: 100), [])
        }
        scenario("AdversarialAIFoundationE2ETests.testChunkingOneEnormousSentenceAndCJK") {
            let huge = String(repeating: "word", count: 20_000)
            let chunks = AITokenBudget.chunks(of: huge, budget: 500)
            XCTAssertGreaterThan(chunks.count, 10)
            for chunk in chunks { XCTAssertLessThanOrEqual(AITokenBudget.estimateTokens(chunk), 500) }
            XCTAssertEqual(chunks.joined().count, huge.count, "No characters lost when cut inside a sentence")
            let japanese = String(repeating: "これはテストの文章です。", count: 400)
            XCTAssertGreaterThan(AITokenBudget.estimateTokens(japanese), japanese.count * 9 / 10, "CJK counts about one token per character")
            let cjkChunks = AITokenBudget.chunks(of: japanese, budget: 300)
            XCTAssertGreaterThan(cjkChunks.count, 10)
            for chunk in cjkChunks { XCTAssertLessThanOrEqual(AITokenBudget.estimateTokens(chunk), 300) }
            XCTAssertLessThan(AITokenBudget.estimateTokens(String(repeating: "a", count: 350)), 101)
            XCTAssertGreaterThanOrEqual(AITokenBudget.estimateTokens(String(repeating: "a", count: 350)), 100, "3.5 characters per token, rounded up")
            XCTAssertEqual(AITokenBudget.estimateTokens(""), 0)
        }
        scenario("AdversarialAIFoundationE2ETests.testPackingTabLinesIntoBatches") {
            let lines = (1...300).map { "\($0). Tab title number \($0) – a few more words here" }
            for context in [4096, 8192] {
                let budget = AITokenBudget(contextSize: context, instructionTokens: 150, schemaTokens: 200, answerTokens: 600).inputTokens
                let batches = AITokenBudget.pack(lines, budget: budget)
                XCTAssertEqual(batches.flatMap(\.indices), Array(0..<300), "Every tab in exactly one batch, in order")
                for batch in batches {
                    XCTAssertEqual(batch.indices.count, batch.lines.count)
                    let cost = batch.lines.reduce(0) { $0 + AITokenBudget.estimateTokens($1) + 1 }
                    XCTAssertLessThanOrEqual(cost, budget)
                }
                if context == 4096 { XCTAssertGreaterThan(batches.count, 1, "300 tabs do not fit 4K") }
            }
            let one = AITokenBudget.pack(lines, budget: 100_000)
            XCTAssertEqual(one.count, 1)
            XCTAssertEqual(AITokenBudget.pack(lines, budget: 100_000, maxItems: 100).count, 3)
            let oversized = AITokenBudget.pack(["short", String(repeating: "x", count: 5000), "tail"], budget: 50)
            XCTAssertEqual(oversized.flatMap(\.indices), [0, 1, 2])
            XCTAssertTrue(oversized.allSatisfy { $0.lines.allSatisfy { AITokenBudget.estimateTokens($0) + 1 <= 50 } }, "A huge line is truncated")
            XCTAssertEqual(AITokenBudget.pack([], budget: 100), [])
            XCTAssertEqual(AITokenBudget.truncated("abcdef", toTokens: 0), "")
            XCTAssertEqual(AITokenBudget.truncated("abc", toTokens: 50), "abc")
        }
    }

    func testModelAnswerChecks() throws {
        let original = "How to bake the perfect sourdough bread at home - Localhost"
        let rules = TabTitleTidier.rules(title: original, host: "localhost")
        XCTAssertEqual(rules, "How to bake the perfect sourdough bread at home")
        func accepts(_ answer: String) -> String? { TabTitleTidier.accepts(answer, original: original, afterRules: rules, host: "localhost") }
        XCTAssertEqual(accepts("Bake perfect sourdough bread"), "Bake perfect sourdough bread")
        XCTAssertEqual(accepts("  Bake   perfect\nsourdough bread  "), "Bake perfect sourdough bread", "Collapsed")
        XCTAssertEqual(accepts("BAKE, perfect: sourdough!"), "BAKE, perfect: sourdough!", "Case and punctuation don't matter")
        XCTAssertNil(accepts("Baking perfect sourdough"), "An invented word")
        XCTAssertNil(accepts("Bread sourdough bake"), "Reordered")
        XCTAssertNil(accepts(""), "Empty")
        XCTAssertNil(accepts("   \n "), "Blank")
        XCTAssertNil(accepts("🎉"), "No words")
        XCTAssertNil(accepts("Localhost"), "Only the site's name")
        XCTAssertNil(accepts(rules), "Not shorter")
        XCTAssertNil(accepts("How to bake the perfect sourdough bread at home today now"), "Longer than the rules' result")
        XCTAssertNil(TabTitleTidier.accepts(String(repeating: "bake ", count: 9), original: String(repeating: "bake ", count: 20),
                                            afterRules: String(repeating: "bake ", count: 20), host: nil), "Over 40 characters")
        XCTAssertNil(TabTitleTidier.accepts("Party 🎉", original: "Party planning ideas for everyone at the office", afterRules: "Party planning ideas for everyone at the office", host: nil),
                     "An emoji that isn't in the title")
        XCTAssertEqual(TabTitleTidier.accepts("🎉 Party", original: "🎉 Party planning ideas for everyone at the office",
                                              afterRules: "🎉 Party planning ideas for everyone at the office", host: nil), "🎉 Party")
        XCTAssertEqual(TabTitleTidier.accepts("Café menu", original: "The Cafe menu for the whole family this winter",
                                              afterRules: "The Cafe menu for the whole family this winter", host: nil), "Café menu", "Diacritics fold")
        // The prompt line is one line with the title cut and no pipes.
        let line = TabTitlePrompt.line(id: "t0", title: "A | B\nC " + String(repeating: "x", count: 300), host: "WWW.Example.com")
        XCTAssertFalse(line.contains("\n"))
        XCTAssertEqual(line.components(separatedBy: " | ").count, 3, "id | title | host")
        XCTAssertTrue(line.hasSuffix(" | example.com"))
        XCTAssertLessThanOrEqual(line.count, 200)
        // Decoding: unknown ids and a repeated id are ignored, wrong shapes are nil.
        XCTAssertEqual(TabTitlePrompt.decode(json: #"{"titles":[{"id":"t0","title":"A"},{"id":"t0","title":"B"},{"id":"t9","title":"C"}]}"#, ids: ["t0", "t1"]), ["t0": "A"])
        XCTAssertNil(TabTitlePrompt.decode(json: #"{"titles":"no"}"#, ids: ["t0"]))
        XCTAssertNil(TabTitlePrompt.decode(json: "not json", ids: ["t0"]))
    }

    func testTidyNamesKeepTheTrueExtensionAndFitTheFilesystem() async throws {
        // Hostile and very long names, unit level.
        XCTAssertEqual(DownloadNaming.filename(base: "Invoice PDF", originalName: "f8a1c3e9b2d4.exe"), "Invoice PDF.exe")
        XCTAssertEqual(DownloadNaming.filename(base: "Invoice", originalName: "f8a1c3e9b2d4.pdf.exe"), "Invoice.exe")
        let wide = String(repeating: "\u{20000}", count: 80)  // 4 bytes each
        let ext = "abcdefghijklmnopqrstuvwxyz"
        let long = DownloadNaming.filename(base: wide, originalName: "a1b2c3d4e5f6.\(ext)")
        XCTAssertLessThanOrEqual(long.utf8.count, DownloadNaming.maxFilenameBytes)
        XCTAssertTrue(long.hasSuffix(".\(ext)"), "the extension is never cut")
        let sanitized = DownloadCenter.sanitizedFilename(long)
        XCTAssertTrue(sanitized.hasSuffix(".\(ext)"))
        // An extension that leaves no room: refused by the tidier's own length check, never truncated.
        let hugeExt = String(repeating: "e", count: 250)
        XCTAssertGreaterThan(DownloadNaming.filename(base: "Invoice", originalName: "a1b2c3d4e5f6.\(hugeExt)").utf8.count, DownloadNaming.maxFilenameBytes)
        // Bidi and path characters never survive the cleaning.
        XCTAssertEqual(DownloadNaming.cleaned("invoice\u{202E}fdp/..\\x\u{0}"), "invoicefdpx")
        XCTAssertNil(DownloadNaming.validate(".pdf", inputs: DownloadNaming.inputs(originalName: "f8a1c3e9.exe", sourceURL: nil, pageTitle: nil)))
    }

    /// Row titles are one safe line.
    func testQARowTitleIsOneSafeLine() {
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("a\nb\tc\u{0}d"), "a b c d")
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("abc\u{202E}def\u{2066}"), "abcdef")
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle(String(repeating: "x", count: 5_000)).count, 200)
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("\n\n"), "")
        XCTAssertEqual(TabsHistoryAnswerEngine.rowTitle("<script>alert(1)</script> 🍝"), "<script>alert(1)</script> 🍝")
    }
}
