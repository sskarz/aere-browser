@testable import Aere_Browser
import AppKit
import XCTest

/// (Perf, n7) A long message the person sent (a pasted log) shows folded: `AgentPastedText.folded` split the whole text
/// into lines and counted all its characters, and the message's row folded it again on every update and memory change.
/// Folds big pastes, checks that every fold is the one main makes (odd line breaks, the limits' edges), and prints
/// `PERF-PASTE` lines. Uses only APIs main has too, so the same file times main and a branch.
@MainActor
final class PastedTextPerfUnitTests: AereUnitTestCase {
    private func perfMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let took = start.duration(to: .now).components
        return Double(took.seconds) * 1_000 + Double(took.attoseconds) / 1e15
    }

    private func perfMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// A build log of `lines` lines (about 64 bytes each).
    private static func log(lines: Int, separator: String = "\n") -> String {
        (0..<lines).map { n in
            "2026-12-18 06:55:\(String(format: "%02d", n % 60)) [build] Compiling File\(n).swift (\(n % 7) warnings)"
        }.joined(separator: separator)
    }

    private func same(_ text: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let got = AgentPastedText.folded(text)
        let expected = ReferencePastedText.folded(text)
        XCTAssertEqual(got?.shown, expected?.shown, what, file: file, line: line)
        XCTAssertEqual(got?.hiddenLines, expected?.hiddenLines, what, file: file, line: line)
        XCTAssertEqual(got == nil, expected == nil, what, file: file, line: line)
        if let got, let expected {
            XCTAssertEqual(Array(got.shown.unicodeScalars), Array(expected.shown.unicodeScalars), what + " (scalars)", file: file, line: line)
        }
    }

    func testPerfFoldingLongMessages() {
        let log = Self.log(lines: 4_000)
        XCTAssertGreaterThan(log.utf8.count, 250_000)
        let oneLine = String(repeating: "{\"key\":\"value\",\"n\":12345} ", count: 8_000)
        XCTAssertGreaterThan(oneLine.utf8.count, 200_000)
        let crlf = Self.log(lines: 4_000, separator: "\r\n")
        let short = "Can you look at the failing test in the sidebar?"

        // Every fold is main's.
        for (text, what) in [(log, "log"), (oneLine, "one line"), (crlf, "CRLF log"), (short, "short")] { same(text, what) }
        let line = "a line of the paste"
        var odd: [(String, String)] = []
        for count in [1, 11, 12, 13, 14, 15, 16, 40] {
            odd.append((Array(repeating: line, count: count).joined(separator: "\n"), "\(count) lines"))
            odd.append((Array(repeating: line, count: count).joined(separator: "\r\n"), "\(count) CRLF lines"))
            odd.append((Array(repeating: line, count: count).joined(separator: "\u{2028}"), "\(count) U+2028 lines"))
            odd.append((Array(repeating: line, count: count).joined(separator: "\n\u{0301}"), "\(count) lines, combining marks"))
            odd.append((Array(repeating: line, count: count).joined(separator: "\r"), "\(count) CR lines"))
            odd.append(("\n\n  " + Array(repeating: line, count: count).joined(separator: "\n") + " \n\n\t", "\(count) lines, blanks around"))
            odd.append((Array(repeating: line, count: count).joined(separator: "\n\n"), "\(count) lines, blank between"))
        }
        for count in [1_199, 1_200, 1_201, 1_399, 1_400, 1_401, 1_402, 1_600] {
            odd.append((String(repeating: "x", count: count), "\(count) chars"))
            odd.append((String(repeating: "word ", count: count / 5) + String(repeating: "y", count: count % 5), "\(count) chars of words"))
            odd.append((String(repeating: "é", count: count), "\(count) é"))
            odd.append((String(repeating: "e\u{0301}", count: count), "\(count) decomposed é"))
            odd.append((String(repeating: "👩‍👩‍👧", count: count), "\(count) emoji"))
            odd.append(("short first\n" + String(repeating: "z", count: count) + "\nlast", "\(count) chars in line 2"))
            odd.append((String(repeating: "ab\r\n", count: count / 4), "\(count / 4) CRLF pairs"))
        }
        odd += [("", "empty"), ("\n\n\n", "blank lines"), ("\u{0301}\n" + Self.log(lines: 20), "a mark first"),
                ("\r\n" + Self.log(lines: 20, separator: "\r\n") + "\r\n", "CRLF around"),
                (Self.log(lines: 12) + "\n" + String(repeating: "q", count: 2_000), "12 lines then a long one"),
                (String(repeating: "\n", count: 30) + "x" + String(repeating: "\n", count: 30), "one word in blanks"),
                (Self.log(lines: 30).replacingOccurrences(of: "[build]", with: "\n\n"), "blank runs")]
        for (text, what) in odd { same(text, what) }

        // The row shows what main's row shows.
        let memory = AgentPaneExpansionMemory()
        for (index, text) in [log, oneLine, crlf, short].enumerated() {
            let row = AgentPaneUserRow(entry: AgentPaneEntry(id: 100 + index, kind: .user(text: text, context: nil)))
            row.memory = memory
            let fold = ReferencePastedText.folded(text)
            XCTAssertEqual(row.isFolded, fold != nil)
            XCTAssertEqual(row.moreButton.isHidden, fold == nil)
            if let fold {
                XCTAssertEqual(row.moreButton.title, fold.hiddenLines > 1 ? "Show \(fold.hiddenLines) more lines" : "Show all")
                row.moreButton.performClick(nil)
                XCTAssertFalse(row.isFolded)
                XCTAssertEqual(row.moreButton.title, "Show less")
                row.update(AgentPaneEntry(id: 100 + index, kind: .user(text: text + "\nmore", context: nil)))
                XCTAssertFalse(row.isFolded, "opened stays open")
                let after = ReferencePastedText.folded(text + "\nmore")
                XCTAssertEqual(row.moreButton.isHidden, after == nil)
            }
        }

        let inputs = [("256 KB log, 4000 lines", log), ("200 KB one line", oneLine), ("256 KB CRLF log", crlf), ("short", short)]
        for (name, text) in inputs {
            var foldMs: [Double] = []
            for _ in 0..<7 {
                foldMs.append(perfMs { for _ in 0..<50 { _ = AgentPastedText.folded(text) } })
            }
            var referenceMs: [Double] = []
            for _ in 0..<7 {
                referenceMs.append(perfMs { for _ in 0..<50 { _ = ReferencePastedText.folded(text) } })
            }
            print("PERF-PASTE folded x50 (\(name)): median \(String(format: "%.3f", perfMedian(foldMs))) ms")
            print("PERF-PASTE reference folded x50 (control) (\(name)): median \(String(format: "%.3f", perfMedian(referenceMs))) ms")
        }
        // A row made, given its memory and updated twice (as the transcript does), 20 times.
        for (name, text) in inputs {
            var rowMs: [Double] = []
            for _ in 0..<7 {
                rowMs.append(perfMs {
                    for n in 0..<20 {
                        let entry = AgentPaneEntry(id: 1_000 + n, kind: .user(text: text, context: nil))
                        let row = AgentPaneUserRow(entry: entry)
                        row.memory = memory
                        row.update(entry)
                        row.update(entry)
                    }
                })
            }
            print("PERF-PASTE row made x20 (\(name)): median \(String(format: "%.3f", perfMedian(rowMs))) ms")
        }
    }
}

// MARK: - Reference

/// `AgentPastedText.folded` as main (b8da52b) has it.
private enum ReferencePastedText {
    static func folded(_ text: String) -> (shown: String, hiddenLines: Int)? {
        let foldedLines = AgentPastedText.foldedLines
        let foldedCharacters = AgentPastedText.foldedCharacters
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.components(separatedBy: "\n")
        guard lines.count > foldedLines + 2 || text.count > foldedCharacters + 200 else { return nil }
        var shown = lines.prefix(foldedLines).joined(separator: "\n")
        var cutInLine = false
        if shown.count > foldedCharacters {
            let cut = shown.prefix(foldedCharacters)
            let atSpace = cut.lastIndex(where: { $0 == " " || $0 == "\n" }).map { cut[..<$0] } ?? cut
            shown = String(atSpace.count > foldedCharacters / 2 ? atSpace : cut)
            cutInLine = cut.last != "\n"
        }
        shown = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        let shownLines = shown.components(separatedBy: "\n").count
        let hidden = max(0, lines.count - shownLines)
        return (shown + (cutInLine ? "…" : "\n…"), hidden)
    }
}
