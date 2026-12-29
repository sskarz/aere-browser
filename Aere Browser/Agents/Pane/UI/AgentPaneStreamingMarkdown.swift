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
//    is still coming shows its words (a picture waits until its address is whole).
//  - In an open code block, a last line that may be the closing fence waits.
//
//  Nothing is added that the agent didn't send except those closing markers, and nothing is held back past the end of
//  the line it's on. The finished answer is drawn from the agent's text as it is (`AgentPaneEntry.isStreaming` false).
//

import Foundation

nonisolated enum AgentPaneStreamingMarkdown {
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
            if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == fence.mark }) {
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
    private static func openFence(in lines: [String]) -> AgentPaneCodeFence? {
        var open: AgentPaneCodeFence?
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if open != nil {
                if open!.closes(trimmed) { open = nil }
            } else {
                open = AgentPaneCodeFence(opening: trimmed)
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
        var i = 0, broken = 0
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
            // What stands in a whole address marks nothing ("…/_shared/a*b.html").
            if c == "]", i + 1 < body.count, body[i + 1] == "(", broken < AgentPaneMarkdownAddress.mostBroken {
                switch AgentPaneMarkdownAddress.read(body, at: i + 1) {
                case .whole(_, let end):
                    i = end
                    continue
                case .broken, .coming: broken += 1
                case .none: break
                }
            }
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
        /// The last link's address is one with spaces, and isn't whole: a ")" in it doesn't end it.
        var isComing = false
        var i = 0, broken = 0
        while i < body.count {
            let c = body[i]
            if c == "\\" { i += 2; continue }
            if c == "`" { inCode.toggle() }
            if !inCode, c == "]", let open = lastOpen, open == 0 || body[open - 1] != "!", i + 1 < body.count, body[i + 1] == "(",
               broken < AgentPaneMarkdownAddress.mostBroken {
                switch AgentPaneMarkdownAddress.read(body, at: i + 1) {
                case .whole(_, let end):
                    lastOpen = nil
                    i = end
                    continue
                case .coming: isComing = true
                case .broken: broken += 1
                case .none: break
                }
                if isComing { break }
            }
            if !inCode, c == "[" {
                let before: Character? = i > 0 ? body[i - 1] : nil
                if before == nil || !(before!.isLetter || before!.isNumber) { lastOpen = i }
            }
            i += 1
        }
        guard let open = lastOpen else { return body }
        let rest = body[(open + 1)...]
        // (Media in chats) A picture whose address is still coming waits: it is drawn, not read.
        if open > 0, body[open - 1] == "!" {
            // ([![words](picture)](address))
            let isLinked = open > 1 && body[open - 2] == "["
            let start = isLinked ? open - 2 : open - 1
            func isWhole(_ from: Int) -> (whole: Bool, end: Int) {
                guard let close = body[from...].firstIndex(of: "]") else { return (false, from) }
                guard close + 1 < body.count else { return (false, from) }
                guard body[close + 1] == "(" else { return (true, close) }
                guard let end = body[close...].firstIndex(of: ")") else { return (false, from) }
                return (true, end)
            }
            let picture = isWhole(open)
            guard picture.whole, !isLinked || isWhole(picture.end).whole else { return Array(body[..<start]) }
            return body
        }
        guard let close = rest.firstIndex(of: "]") else {
            // "[the do"
            return Array(body[..<open]) + Array(rest)
        }
        let label = Array(body[(open + 1)..<close])
        let after = body[(close + 1)...]
        if after.isEmpty { return Array(body[..<open]) + label }  // "[the docs]" before its "(" (words never blink)
        guard after.first == "(" else { return body }
        if !isComing, after.contains(")") { return body }
        return Array(body[..<open]) + label  // "[the docs](https://exa"
    }
}
