//
//  AgentPaneStreamingMarkdown.swift
//  Aere Browser
//
//  (2026-12-16, smooth streaming) An answer that is still streaming, made safe to draw as Markdown, so the person never
//  sees Markdown syntax being parsed: no `**` that turns bold a moment later, no `| a | b |` row that jumps into a
//  table, no `#` or `1` that becomes a heading or a list. Only the unfinished end of the answer changes:
//
//  - An unfinished last line that could still become another kind of block waits until it can't (a lone `#`, `-`, `1.`,
//    `>`, a run of backticks that may open a code block, a table row, a `---` that may be a rule).
//  - A table's header row waits until its separator row has come, then the table appears whole; later rows appear one
//    whole row at a time.
//  - Inside the unfinished last line, bold, italic, strikethrough and `code` that were opened are closed for now (so
//    the words are drawn styled as they come), a marker with nothing after it yet is left out, and a link whose address
//    is still coming shows its words.
//  - In an open code block, a last line that may be the closing fence waits.
//
//  Nothing is added that the agent didn't send except those closing markers, and nothing is held back past the end of
//  the line it's on. The finished answer is drawn from the agent's text as it is (`AgentPaneEntry.isStreaming` false).
//

import Foundation

nonisolated enum AgentPaneStreamingMarkdown {
    /// `text` as it should be drawn while more of it is still coming.
    ///
    /// (Perf, n6) It runs on every reveal frame (60 a second) over the whole answer so far. Only the end of the text is
    /// split into lines (the last few lines are all the rules look at); the lines above are only scanned, byte by byte,
    /// for code fences (`openFence(in:)`). The result is the same as splitting the whole text into lines and joining them
    /// again: a slice of the text up to a line break is that join.
    static func settled(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        // (A "\r" is rare: only a text with one is copied.)
        let source = text.utf8.contains(13) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        let bytes = source.utf8
        // Where the unfinished line starts ("" when the text ends with a line break). A line break is always a
        // character boundary once "\r\n" is gone.
        let partialStart = bytes.lastIndex(of: 10).map { bytes.index(after: $0) } ?? bytes.startIndex
        let partial = String(source[partialStart...])
        // The complete lines: all of them for the fences, the last `tailLines` of them as lines.
        let complete = source[..<partialStart]
        var starts: [String.Index] = []
        if partialStart > bytes.startIndex {
            var end = bytes.index(before: partialStart)
            while starts.count < tailLines {
                let start = bytes[..<end].lastIndex(of: 10).map { bytes.index(after: $0) } ?? bytes.startIndex
                starts.append(start)
                if start == bytes.startIndex { break }
                end = bytes.index(before: start)
            }
            starts.reverse()
        }
        // The last complete lines, oldest first (`lines[i]` starts at `starts[i]`).
        var lines: [String] = []
        lines.reserveCapacity(starts.count)
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? bytes.index(before: starts[i + 1]) : bytes.index(before: partialStart)
            lines.append(String(source[start..<end]))
        }
        /// The text before the line `index` of `lines` (all of the complete lines for `lines.count`).
        func upTo(_ index: Int) -> String { String(source[..<(index < starts.count ? starts[index] : partialStart)]) }

        if let fence = openFence(in: complete) {
            // Code streams as it comes; only a line that may be the closing fence waits.
            let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let mark = fence.first, trimmed.allSatisfy({ $0 == mark }) {
                return String(complete)
            }
            return text
        }

        let previous = lines.last
        let before = lines.dropLast().last
        if holdsBack(partial, after: previous, before: before) {
            // A table's header row waits for its separator.
            if let previous, isTableHeaderCandidate(previous, before: before) {
                return upTo(lines.count - 1)
            }
            return String(complete)
        }
        if partial.isEmpty {
            if let previous, isTableHeaderCandidate(previous, before: before) {
                return upTo(lines.count - 1)
            }
            return text
        }
        // Bold or italic opened on an earlier line of the same paragraph (agents that wrap their lines) is closed
        // too: the parser joins a paragraph's lines before styling them. (At most 40 lines back: `tailLines` is more,
        // so stopping at the first of `lines` is stopping at the top of the text.)
        var start = lines.count
        if isParagraphLine(partial) {
            while start > 0, lines.count - start < 40, isParagraphLine(lines[start - 1]) { start -= 1 }
        }
        let from = start < starts.count ? starts[start] : partialStart
        return String(source[..<from]) + closingInline(String(source[from...]))
    }

    /// How many complete lines `settled` looks at (the paragraph rule goes 40 back; the others 2).
    private static let tailLines = 42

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

    /// The fence still open after `text` (complete lines, each ending with a line break), as `AgentPaneMarkdownParser`
    /// reads fences.
    ///
    /// (Perf, n6) A line whose first character after spaces and tabs is plain ASCII and can't start (or close) a fence
    /// is skipped without making a string of it; any other line goes through the same test as before.
    private static func openFence(in text: Substring) -> String? {
        var open: String?
        let bytes = text.utf8
        var lineStart = bytes.startIndex
        while lineStart < bytes.endIndex {
            let lineEnd = bytes[lineStart...].firstIndex(of: 10) ?? bytes.endIndex
            var i = lineStart
            while i < lineEnd, bytes[i] == 32 || bytes[i] == 9 { i = bytes.index(after: i) }
            if i < lineEnd {
                let first = bytes[i]
                // 96 "`", 126 "~"; a byte from 128 on may start a space `.whitespaces` trims, or a mark that joins.
                let mayMatter = first >= 128 || (open.map { $0.utf8.first == first } ?? (first == 96 || first == 126))
                if mayMatter { open = fenceAfter(String(text[lineStart..<lineEnd]), open: open) }
            }
            lineStart = lineEnd < bytes.endIndex ? bytes.index(after: lineEnd) : lineEnd
        }
        return open
    }

    /// One line's part in `openFence`: the fence open after `line`, given the one open before it.
    private static func fenceAfter(_ line: String, open: String?) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let fence = open {
            if trimmed.hasPrefix(fence), trimmed.allSatisfy({ $0 == fence.first }) { return nil }
            return fence
        } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            let mark = trimmed.first!
            return String(trimmed.prefix { $0 == mark })
        }
        return nil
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
