@testable import Aere_Browser
import AppKit
import XCTest

/// (Perf, n6) The streaming reveal: every reveal frame (up to 60 a second) settles the whole answer so far
/// (`AgentPaneStreamingMarkdown.settled`) and the answer's view parses it into blocks (`AgentPaneMarkdownView.show`).
/// Streams a long answer a few words a frame, checks that what is drawn is what main draws, and prints `PERF-STREAMING`
/// lines. Uses only APIs main has too, so the same file times main and a branch (/tmp/n6/perf.md).
@MainActor
final class AgentPaneStreamingPerfUnitTests: AereUnitTestCase {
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

    /// A long answer as agents write them: headings, wrapped paragraphs with inline styles and links, lists, a table, code
    /// and a quote, `sections` times.
    private static func answer(sections: Int) -> String {
        var out = "Here is what I found after reading the whole project.\n\n"
        for n in 0..<sections {
            out += """
            ## Part \(n): the **\(n % 2 == 0 ? "sidebar" : "library")** code

            The change in `Workspace.swift` keeps the rows in order. It reads the store once per window and
            then *only* when a list changes, see [the design note](https://example.com/docs/\(n)) for why.
            A second line of the same paragraph, wrapped by the agent, with ~~old~~ new words and snake_case_names.

            - First point about **item \(n)**, with `code`
            - Second point, a longer one that goes on for a while so the line wraps in the pane
              and continues here
            - [ ] A task still to do
            - [x] A task done

            1. Step one
            2. Step two with *emphasis*

            | File | Lines | What |
            |------|------:|:-----|
            | a\(n).swift | \(n * 10) | the model |
            | b\(n).swift | \(n * 7) | the view |

            ```swift
            func part\(n)() -> Int {
                let rows = items.filter { $0.isVisible }
                return rows.count + \(n)
            }
            ```

            > A quote from the review: keep it simple
            > and measure it.

            ---

            """
        }
        return out + "That's all: **\(sections) parts**."
    }

    /// What the reveal shows frame by frame: about `step` characters more each time, then the whole answer.
    private static func frames(of answer: String, step: Int) -> [String] {
        var out: [String] = []
        var end = answer.startIndex
        while end < answer.endIndex {
            end = answer.index(end, offsetBy: step, limitedBy: answer.endIndex) ?? answer.endIndex
            out.append(String(answer[..<end]))
        }
        return out
    }

    private func texts(_ view: AgentPaneMarkdownView) -> [String] {
        view.blockViews.map { block in
            if let text = block as? AgentPaneTextBlockView { return "text: " + text.string }
            return String(describing: type(of: block))
        }
    }

    /// Streams `frames` into a new view as the transcript does: settled text while streaming, then the answer as it is.
    private func stream(_ settledFrames: [String], final: String) -> AgentPaneMarkdownView {
        let view = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        view.isStreaming = true
        for frame in settledFrames { view.show(frame) }
        view.isStreaming = false
        view.show(final)
        return view
    }

    func testPerfStreamingALongAnswer() {
        let answer = Self.answer(sections: 24)
        let frames = Self.frames(of: answer, step: 40)
        XCTAssertGreaterThan(answer.count, 20_000)

        // What is drawn is what main draws: the settled text of every frame, and the blocks at the end.
        let settledFrames = frames.map(AgentPaneStreamingMarkdown.settled)
        for (frame, settled) in zip(frames, settledFrames) {
            XCTAssertEqual(settled, ReferenceStreamingMarkdown.settled(frame), "settled at \(frame.count)")
        }
        for odd in ["a\r\nb **c", "a\r\n```\r\nx\r\n``", "| a | b |\r\n", "  \u{00A0}```\nx\n", "x\n \u{0301}```\ny", "\u{3000}~~~\n~~~\nz *w",
                    "\n\n\n", "```", "```\n", "a\rb\n**c", String(repeating: "line\n", count: 60) + "| h |\n", String(repeating: "w ", count: 50) + "\n" + String(repeating: "x\n", count: 45) + "**y"] {
            XCTAssertEqual(AgentPaneStreamingMarkdown.settled(odd), ReferenceStreamingMarkdown.settled(odd), odd.debugDescription)
        }
        let streamed = stream(settledFrames, final: answer)
        let fresh = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        fresh.show(answer)
        XCTAssertEqual(texts(streamed), texts(fresh), "a streamed answer ends as one shown at once")
        XCTAssertEqual(streamed.blockViews.count, fresh.blockViews.count)

        // 1. Settling every frame (`AgentPaneTranscript` row's `apply`).
        var settledMs: [Double] = []
        for _ in 0..<7 {
            settledMs.append(perfMs { for frame in frames { _ = AgentPaneStreamingMarkdown.settled(frame) } })
        }
        // 2. The view showing every settled frame (parse, blocks to views, styling of what changed; no layout).
        var viewMs: [Double] = []
        for _ in 0..<7 {
            viewMs.append(perfMs { _ = stream(settledFrames, final: answer) })
        }
        // 3. A whole parse of every frame (the same on both sides: what the view did per frame before).
        var parseMs: [Double] = []
        for _ in 0..<7 {
            parseMs.append(perfMs { for frame in settledFrames { _ = AgentPaneMarkdownParser.parse(frame) } })
        }
        let shape = "(\(frames.count) frames, \(answer.count) chars)"
        print("PERF-STREAMING settled every frame \(shape): median \(String(format: "%.3f", perfMedian(settledMs))) ms")
        print("PERF-STREAMING markdown view every frame \(shape): median \(String(format: "%.3f", perfMedian(viewMs))) ms")
        print("PERF-STREAMING whole parse every frame (control) \(shape): median \(String(format: "%.3f", perfMedian(parseMs))) ms")
    }

    /// The case the change can't help: one long code block streaming (its text is parsed again each frame anyway). It
    /// must not be slower.
    func testPerfStreamingOneLongCodeBlock() {
        var answer = "Here is the file:\n\n```swift\n"
        for n in 0..<500 { answer += "    let value\(n) = compute(\(n)) // step \(n)\n" }
        answer += "```\nDone."
        let frames = Self.frames(of: answer, step: 40)
        let settledFrames = frames.map(AgentPaneStreamingMarkdown.settled)
        for (frame, settled) in zip(frames, settledFrames) {
            XCTAssertEqual(settled, ReferenceStreamingMarkdown.settled(frame), "settled at \(frame.count)")
        }
        let streamed = stream(settledFrames, final: answer)
        let fresh = AgentPaneMarkdownView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
        fresh.show(answer)
        XCTAssertEqual(texts(streamed), texts(fresh))

        var settledMs: [Double] = []
        var viewMs: [Double] = []
        for _ in 0..<7 {
            settledMs.append(perfMs { for frame in frames { _ = AgentPaneStreamingMarkdown.settled(frame) } })
            viewMs.append(perfMs { _ = stream(settledFrames, final: answer) })
        }
        let shape = "(\(frames.count) frames, \(answer.count) chars)"
        print("PERF-STREAMING code block settled every frame \(shape): median \(String(format: "%.3f", perfMedian(settledMs))) ms")
        print("PERF-STREAMING code block markdown view every frame \(shape): median \(String(format: "%.3f", perfMedian(viewMs))) ms")
    }
}

// MARK: - Reference

/// `AgentPaneStreamingMarkdown` as main (686ef09) has it, to check that the faster one settles every text the same way.
private nonisolated enum ReferenceStreamingMarkdown {
    /// `text` as it should be drawn while more of it is still coming.
    static func settled(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // The unfinished line ("" when the text ends with a line break).
        let partial = lines.removeLast()
        let openFence = openFence(in: lines)

        if let fence = openFence {
            // Code streams as it comes; only a line that may be the closing fence waits.
            let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let mark = fence.first, trimmed.allSatisfy({ $0 == mark }) {
                return lines.joined(separator: "\n") + "\n"
            }
            return text
        }

        let previous = lines.last
        let before = lines.dropLast().last
        if holdsBack(partial, after: previous, before: before) {
            // A table's header row waits for its separator.
            if let previous, isTableHeaderCandidate(previous, before: before) {
                lines.removeLast()
            }
            return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        }
        if partial.isEmpty {
            if let previous, isTableHeaderCandidate(previous, before: before) {
                lines.removeLast()
                return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
            }
            return text
        }
        // Bold or italic opened on an earlier line of the same paragraph (agents that wrap their lines) is closed
        // too: the parser joins a paragraph's lines before styling them.
        var start = lines.count
        if isParagraphLine(partial) {
            while start > 0, lines.count - start < 40, isParagraphLine(lines[start - 1]) { start -= 1 }
        }
        let head = start == 0 ? "" : lines[..<start].joined(separator: "\n") + "\n"
        let paragraph = (lines[start...] + [partial]).joined(separator: "\n")
        return head + closingInline(paragraph)
    }

    /// A line that continues a plain paragraph (not blank, not a block of its own).
    private static func isParagraphLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return false }
        if "#>|`~".contains(first) { return false }
        if line.hasPrefix("  ") || line.hasPrefix("\t") { return false }
        if AgentPaneMarkdownParser.listItem(line) != nil { return false }
        if trimmed.allSatisfy({ "-*_ ".contains($0) }) { return false }
        return true
    }

    // MARK: Blocks

    /// The fence still open after `lines` (complete lines), as `AgentPaneMarkdownParser` reads fences.
    private static func openFence(in lines: [String]) -> String? {
        var open: String?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = open {
                if trimmed.hasPrefix(fence), trimmed.allSatisfy({ $0 == fence.first }) { open = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let mark = trimmed.first!
                open = String(trimmed.prefix { $0 == mark })
            }
        }
        return open
    }

    /// Whether the unfinished line could still turn into another kind of block, so it waits for more.
    private static func holdsBack(_ partial: String, after previous: String?, before: String?) -> Bool {
        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let first = trimmed.first else { return false }
        // A code fence (```, ```swift) or the start of one.
        if first == "`" || first == "~" {
            if trimmed.allSatisfy({ $0 == first }) { return true }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return true }
        }
        // A heading's hashes before its words.
        if trimmed.allSatisfy({ $0 == "#" }), trimmed.count <= 6 { return true }
        // A quote mark alone.
        if trimmed == ">" { return true }
        // A bullet, a rule (---, ***, ___) or a list marker before its words.
        if trimmed.allSatisfy({ "-*_+= ".contains($0) }) { return true }
        // A number that may become "1." (a numbered item) or its marker before the words.
        let digits = trimmed.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 9 {
            let rest = trimmed.dropFirst(digits.count)
            if rest.isEmpty || rest == "." || rest == ")" { return true }
        }
        // A task box before its words ("- [", "- [x]").
        if let item = AgentPaneMarkdownParser.listItem(partial + "x"), item.checked == nil {
            let words = item.text.dropLast()
            if words == "[" || words == "[ " || words == "[x" || words == "[X" || words == "[ ]" || words == "[x]" || words == "[X]" {
                return true
            }
        }
        // A table row draws whole, once its line is done.
        if first == "|" { return true }
        if let previous, previous.contains("|") {
            // A separator under a header without pipes at its ends ("---|---").
            if trimmed.allSatisfy({ "|:- ".contains($0) }) { return true }
            // A row of a table without pipes at its ends.
            if let before, before.contains("|") { return true }
        }
        return false
    }

    /// A finished line that would be a table's header once a separator row comes under it: it starts with a pipe and
    /// isn't already a row of a table above it.
    private static func isTableHeaderCandidate(_ line: String, before: String?) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("|"), trimmed.count > 1 else { return false }
        if let before, before.contains("|") { return false }
        return true
    }

    // MARK: Inline

    /// The unfinished line with the markers it opened closed for now.
    static func closingInline(_ line: String) -> String {
        let prefixLength = blockPrefixLength(line)
        let prefix = String(line.prefix(prefixLength))
        var body = Array(line.dropFirst(prefixLength))
        body = unfinishedLinkShown(body)

        enum Token: Hashable { case star1, star2, under1, under2, tilde2 }
        var stack: [(token: Token, at: Int)] = []
        // (Security review N5, SEC-E2) How many of each token are open: a closer with none open doesn't scan the stack,
        // so a long line of openers and unmatched closers ("_a _a … a* a*") stays linear, not quadratic, per frame.
        var openCount: [Token: Int] = [:]
        var codeOpen: (ticks: Int, at: Int)?
        var danglingFrom: Int?
        var i = 0
        func text(_ t: Token) -> String {
            switch t {
            case .star1: return "*"
            case .star2: return "**"
            case .under1: return "_"
            case .under2: return "__"
            case .tilde2: return "~~"
            }
        }
        while i < body.count {
            let c = body[i]
            if c == "\\" { i += 2; continue }
            if c == "`" {
                var run = 0
                while i + run < body.count, body[i + run] == "`" { run += 1 }
                if let open = codeOpen {
                    if open.ticks == run { codeOpen = nil }
                } else {
                    codeOpen = (run, i)
                }
                i += run
                continue
            }
            if codeOpen != nil { i += 1; continue }
            guard c == "*" || c == "_" || c == "~" else { i += 1; continue }
            var run = 0
            while i + run < body.count, body[i + run] == c { run += 1 }
            let before: Character? = i > 0 ? body[i - 1] : (prefixLength > 0 ? " " : nil)
            let after: Character? = i + run < body.count ? body[i + run] : nil
            defer { i += run }
            if after == nil {
                // A marker at the very end: it may open or close; for now it is left out unless it closes something.
                danglingFrom = i
            }
            let tokens: [Token]
            switch (c, run) {
            case ("*", 1): tokens = [.star1]
            case ("*", 2): tokens = [.star2]
            case ("*", 3): tokens = [.star2, .star1]
            case ("_", 1): tokens = [.under1]
            case ("_", 2): tokens = [.under2]
            case ("_", 3): tokens = [.under2, .under1]
            case ("~", 2): tokens = [.tilde2]
            default: tokens = []
            }
            if tokens.isEmpty { continue }
            let isWord: (Character?) -> Bool = { $0.map { $0.isLetter || $0.isNumber } ?? false }
            // snake_case: an underscore between two letters is text.
            if c == "_", isWord(before), isWord(after) { continue }
            let canClose = before.map { !$0.isWhitespace } ?? false
            let canOpen = (after.map { !$0.isWhitespace } ?? false) && !isWord(before)
            var closedAny = false
            for token in tokens.reversed() where canClose && openCount[token, default: 0] > 0 {
                if let index = stack.lastIndex(where: { $0.token == token }) {
                    for entry in stack[index...] { openCount[entry.token, default: 0] -= 1 }
                    stack.removeSubrange(index...)
                    closedAny = true
                }
            }
            if closedAny {
                if after == nil { danglingFrom = nil }
                continue
            }
            if canOpen {
                for token in tokens {
                    stack.append((token, i))
                    openCount[token, default: 0] += 1
                }
            }
        }

        var cut = body.count
        if let danglingFrom { cut = min(cut, danglingFrom) }
        if let open = codeOpen {
            // "`" with nothing after it yet: left out.
            if open.at + open.ticks >= body.count { cut = min(cut, open.at) }
        }
        // A trailing backslash escapes what comes next.
        if cut > 0, cut == body.count, body[cut - 1] == "\\" { cut -= 1 }
        var shown = String(body[..<cut])
        // Markers opened at or after the cut aren't on show.
        stack.removeAll { $0.at >= cut }
        var closers = ""
        if let open = codeOpen, open.at < cut {
            closers += String(repeating: "`", count: open.ticks)
        }
        // A closer can't follow a space: the space (invisible at the end of the line) waits.
        if !stack.isEmpty, codeOpen == nil || codeOpen!.at >= cut {
            while let last = shown.last, last.isWhitespace { shown.removeLast() }
        }
        // Openers with nothing after them yet (a "**" just before the end) are left out.
        while let last = stack.last, last.at + text(last.token).count >= shown.count {
            shown = String(shown.prefix(last.at))
            stack.removeLast()
        }
        for entry in stack.reversed() { closers += text(entry.token) }
        return prefix + shown + closers
    }

    /// How much of `line` is a block's marker (indent, list marker, task box, heading hashes, quote marks).
    private static func blockPrefixLength(_ line: String) -> Int {
        let chars = Array(line)
        var i = 0
        func skipSpaces() { while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 } }
        skipSpaces()
        var progressed = true
        while progressed, i < chars.count {
            progressed = false
            let start = i
            if chars[i] == ">" {
                i += 1
            } else if "-*+".contains(chars[i]), i + 1 < chars.count, chars[i + 1] == " " {
                i += 2
            } else if chars[i] == "#" {
                var j = i
                while j < chars.count, chars[j] == "#" { j += 1 }
                if j - i <= 6, j < chars.count, chars[j] == " " { i = j + 1 }
            } else if chars[i].isNumber {
                var j = i
                while j < chars.count, chars[j].isNumber { j += 1 }
                if j < chars.count - 1, chars[j] == "." || chars[j] == ")", chars[j + 1] == " " { i = j + 2 }
            } else if chars[i] == "[", i + 3 < chars.count, chars[i + 2] == "]", chars[i + 3] == " ",
                      " xX".contains(chars[i + 1]) {
                i += 4
            }
            if i > start { progressed = true; skipSpaces() }
        }
        return i
    }

    /// A link still coming shows its words: "[the docs](https://exa" and "[the do" draw as "the docs" and "the do".
    private static func unfinishedLinkShown(_ body: [Character]) -> [Character] {
        // The last "[" outside code that starts a link (not "array[i").
        var inCode = false
        var lastOpen: Int?
        var i = 0
        while i < body.count {
            let c = body[i]
            if c == "\\" { i += 2; continue }
            if c == "`" { inCode.toggle() }
            if !inCode, c == "[" {
                let before: Character? = i > 0 ? body[i - 1] : nil
                if before == nil || !(before!.isLetter || before!.isNumber) { lastOpen = i }
            }
            i += 1
        }
        guard let open = lastOpen else { return body }
        let rest = body[(open + 1)...]
        guard let close = rest.firstIndex(of: "]") else {
            // "[the do"
            return Array(body[..<open]) + Array(rest)
        }
        let label = Array(body[(open + 1)..<close])
        let after = body[(close + 1)...]
        if after.isEmpty { return Array(body[..<open]) + label }  // "[the docs]" before its "(" (words never blink)
        guard after.first == "(" else { return body }
        if after.contains(")") { return body }
        return Array(body[..<open]) + label  // "[the docs](https://exa"
    }
}
