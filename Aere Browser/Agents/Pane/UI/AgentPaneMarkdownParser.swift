//
//  AgentPaneMarkdownParser.swift
//  Aere Browser
//
//  An agent's answer as blocks: headings, paragraphs, lists, quotes, code, tables. How they are drawn is in
//  AgentPaneMarkdown.swift. In a file of its own because the iPhone app reads answers the same way
//  (docs/features/iphone-app.md): nothing of the Mac app here.
//

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
import Foundation

#if !canImport(AppKit) && !canImport(UIKit)
/// (Linux, for the iPhone app's tests)
nonisolated enum NSTextAlignment { case left, center, right }
#endif

// MARK: - Blocks

nonisolated struct AgentPaneMarkdownListItem: Equatable {
    /// "1." for an ordered item, nil for a bullet.
    var number: String?
    /// Nesting depth (0 = top).
    var depth: Int
    /// nil = no checkbox; true / false = a task item.
    var checked: Bool?
    var text: String
}

nonisolated enum AgentPaneMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([AgentPaneMarkdownListItem])
    case quote(String)
    case code(language: String, text: String)
    case table(header: [String], rows: [[String]], alignments: [NSTextAlignment])
    case rule

    var isText: Bool {
        switch self {
        case .heading, .paragraph, .list, .quote: return true
        case .code, .table, .rule: return false
        }
    }
}

/// An open code block's fences, read line by line (the parser and `AgentPaneStreamingMarkdown` read them the same way).
///
/// (2026-12-22) Agents often put a Markdown text with its own code blocks in a ```markdown block, with three backticks for
/// both. Read by the book, the inner block's closing fence ends the outer one: the rest of the text is drawn outside the
/// box, and the outer block's own closing fence opens a new, empty one. So in a block of Markdown, plain text or no named
/// language, a fence with a language opens a block inside it, and the next bare fence closes that one. When the fences
/// don't pair up that way by the end of a finished answer, the answer is read by the book from that block on.
nonisolated struct AgentPaneCodeFence {
    let language: String
    /// All that stands behind the opening fence.
    let info: String
    private var levels: [(run: String, nests: Bool)]
    /// A block was opened inside this one.
    private(set) var hasInner = false

    /// The character the fences are made of.
    var mark: Character { levels[0].run.first ?? "`" }

    /// The block `trimmed` (a line without the spaces around it) opens; nil when it isn't a fence.
    /// `byTheBook`: no block opens inside it (CommonMark).
    init?(opening trimmed: String, byTheBook: Bool = false) {
        guard trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~"), let mark = trimmed.first else { return nil }
        let run = String(trimmed.prefix { $0 == mark })
        let info = trimmed.dropFirst(run.count)
        // "```rm -rf x```" on one line is code inside a sentence.
        guard mark != "`" || !info.contains(mark) else { return nil }
        self.info = info.trimmingCharacters(in: .whitespaces)
        language = Self.language(info)
        levels = [(run, !byTheBook && Self.nests(language))]
    }

    /// Reads the block's next line; true when it closes the block.
    mutating func closes(_ trimmed: String) -> Bool {
        guard let level = levels.last, trimmed.hasPrefix(level.run) else { return false }
        let mark = mark
        let info = trimmed.drop { $0 == mark }
        if info.isEmpty {
            levels.removeLast()
            return levels.isEmpty
        }
        // "```json" opens a block in this one; "```npm i``` first" and "``` ends it" are words.
        if level.nests, info.first?.isLetter == true, !info.contains(mark) {
            hasInner = true
            levels.append((String(trimmed.prefix { $0 == mark }), Self.nests(Self.language(info))))
        }
        return false
    }

    private static func language(_ info: Substring) -> String {
        info.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
    }

    private static func nests(_ language: String) -> Bool {
        ["", "markdown", "md", "mdx", "text", "txt", "plaintext"].contains(language.lowercased())
    }
}

nonisolated enum AgentPaneMarkdownParser {
    /// Blocks of `text` (CommonMark's common subset plus GitHub tables and task lists). `wholeTables` (an artifact's
    /// doc): every column and row is kept, and a short row stays short; else a table stops at 12 columns and 200 rows.
    /// `finished`: no more text is coming, so a block whose inner blocks never paired up is read by the book.
    /// `showsAll` (what the person is asked to approve): what Markdown keeps to itself is in the words, too, such as where
    /// a link goes (`asWritten`) and all that stands behind a code block's fence.
    /// `placed` hears of each block which lines it is from.
    static func parse(_ text: String, wholeTables: Bool = false, finished: Bool = true, showsAll: Bool = false,
                      placed: ((Range<Int>) -> Void)? = nil) -> [AgentPaneMarkdownBlock] {
        parse(lines: text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"), wholeTables: wholeTables,
              finished: finished, showsAll: showsAll, placed: placed)
    }

    /// (Perf, n6) A place to start parsing again: at the line starting at `start` (UTF-8 offset in the text, "\r\n" made
    /// "\n"), with nothing open and `blocks` blocks before it. The blocks before it depend only on the text before `end`
    /// (the line and its line break: a blank line and a table's end look at the line after them).
    struct Restart: Equatable {
        var start: Int
        var end: Int
        var blocks: Int
    }

    /// (Perf, n6) Parses an answer that grows (a streaming one, drawn again on every reveal frame): the blocks before the
    /// last place where nothing was open and the text is still the same are kept, and only the text from there is
    /// parsed again. The blocks are always `parse(text, finished: false)`'s: parsing from a line where no paragraph, list
    /// or quote is open only reads that line and the ones after it.
    struct Incremental {
        private var text = ""
        private var blocks: [AgentPaneMarkdownBlock] = []
        private var restarts: [Restart] = []

        /// Blocks parsed from the text so far (tests).
        private(set) var parsedBlocks = 0

        mutating func parse(_ newText: String) -> [AgentPaneMarkdownBlock] {
            let normalized = newText.utf8.contains(13) ? newText.replacingOccurrences(of: "\r\n", with: "\n") : newText
            // How much of the start is the same as last time.
            var same = 0
            if !restarts.isEmpty {
                let limit = restarts.last!.end
                var old = text.utf8.makeIterator(), new = normalized.utf8.makeIterator()
                while same < limit, let a = old.next(), let b = new.next(), a == b { same += 1 }
            }
            // (Restarts are in the text's order.) The kept one is heard of again from the new parse, which starts there.
            let keptIndex = restarts.lastIndex { $0.end <= same }
            let from = keptIndex.map { restarts[$0].start } ?? 0
            var next = Array(blocks.prefix(keptIndex.map { restarts[$0].blocks } ?? 0))
            var nextRestarts = keptIndex.map { Array(restarts[..<$0]) } ?? []
            let utf8 = normalized.utf8
            let lines = normalized[utf8.index(utf8.startIndex, offsetBy: from)...].components(separatedBy: "\n")
            let base = next.count
            let parsed = AgentPaneMarkdownParser.parse(lines: lines, wholeTables: false, finished: false) { restart in
                nextRestarts.append(Restart(start: from + restart.start, end: from + restart.end, blocks: base + restart.blocks))
            }
            parsedBlocks += parsed.count
            next += parsed
            text = normalized
            blocks = next
            restarts = nextRestarts
            return next
        }
    }

    /// `lines` (the text split at "\n"); `restart` hears of each place parsing could start again (offsets from the
    /// first line).
    static func parse(lines: [String], wholeTables: Bool, finished: Bool, showsAll: Bool = false,
                      restart: ((Restart) -> Void)? = nil, placed: ((Range<Int>) -> Void)? = nil) -> [AgentPaneMarkdownBlock] {
        var blocks: [AgentPaneMarkdownBlock] = []
        var lineStart = 0
        var lineStartIndex = 0
        var paragraph: [String] = []
        var list: [AgentPaneMarkdownListItem] = []
        var quote: [String] = []
        var index = 0
        var byTheBook = false
        // The lines of the paragraph, list or quote that is open (only one of them ever is).
        var open = 0..<0
        func opens(_ isNew: Bool) { open = (isNew ? index : open.lowerBound)..<(index + 1) }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(joinSoftBreaks(paragraph, keepsLines: !wholeTables)))
            placed?(open)
            paragraph = []
        }
        func flushList() {
            guard !list.isEmpty else { return }
            blocks.append(.list(list))
            placed?(open)
            list = []
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            blocks.append(.quote(quoteText(quote, keepsLines: !wholeTables)))
            placed?(open)
            quote = []
        }
        func flushAll() { flushParagraph(); flushList(); flushQuote() }

        while index < lines.count {
            let line = lines[index]
            if let restart {
                // Where line `index` starts.
                while lineStartIndex < index { lineStart += lines[lineStartIndex].utf8.count + 1; lineStartIndex += 1 }
                if paragraph.isEmpty, list.isEmpty, quote.isEmpty, index + 1 < lines.count {
                    restart(Restart(start: lineStart, end: lineStart + line.utf8.count + 1, blocks: blocks.count))
                }
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code (``` or ~~~); an unclosed fence runs to the end (still streaming).
            if var fence = AgentPaneCodeFence(opening: trimmed, byTheBook: byTheBook) {
                flushAll()
                let begins = index
                var body: [String] = []
                index += 1
                while index < lines.count {
                    if fence.closes(lines[index].trimmingCharacters(in: .whitespaces)) { break }
                    body.append(lines[index])
                    index += 1
                }
                if finished, fence.hasInner, index >= lines.count {
                    // Not a block with blocks inside after all. From here on every fence is read by the book, so a
                    // text is read again once at most.
                    byTheBook = true
                    index -= body.count + 1
                    continue
                }
                if showsAll, !fence.info.isEmpty, fence.info != fence.language || body.isEmpty { body.insert(fence.info, at: 0) }
                // A block with nothing in it (a fence left over at the end of an answer) would be an empty box.
                if body.contains(where: { !$0.allSatisfy(\.isWhitespace) }) {
                    blocks.append(.code(language: String(fence.language.prefix(24)), text: body.joined(separator: "\n")))
                    placed?(begins..<min(index + 1, lines.count))
                }
                index += 1
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                // A blank line inside a list keeps the list open only if the next line is an item.
                if !list.isEmpty, index + 1 < lines.count, listItem(lines[index + 1]) != nil {
                    index += 1
                    continue
                }
                flushList()
                index += 1
                continue
            }
            if let heading = heading(trimmed) {
                flushAll()
                blocks.append(heading)
                placed?(index..<index + 1)
                index += 1
                continue
            }
            if isRule(trimmed) {
                flushAll()
                blocks.append(.rule)
                placed?(index..<index + 1)
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushList()
                var rest = trimmed.dropFirst()
                if rest.first == " " { rest = rest.dropFirst() }
                opens(quote.isEmpty)
                quote.append(String(rest))
                index += 1
                continue
            }
            // A table: a row with pipes followed by a separator row.
            // A table: a header row and a separator with the same number of cells, and a pipe in the separator unless
            // the header has several cells (so "a | b" text followed by a `---` rule stays a paragraph and a rule).
            if trimmed.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]),
               cells(trimmed).count == cells(lines[index + 1]).count,
               lines[index + 1].contains("|") || cells(trimmed).count > 1 {
                flushAll()
                let header = cells(trimmed), begins = index
                let alignments = cells(lines[index + 1]).map { cell -> NSTextAlignment in
                    let c = cell.trimmingCharacters(in: .whitespaces)
                    if c.hasPrefix(":") && c.hasSuffix(":") { return .center }
                    if c.hasSuffix(":") { return .right }
                    return .left
                }
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let line = lines[index].trimmingCharacters(in: .whitespaces)
                    guard line.contains("|") else { break }
                    var row = cells(line)
                    // `ls | wc -l` in a cell: one more cell than the header has, unless its pipe is code.
                    if row.count > header.count {
                        let whole = cells(line, codeIsWhole: true)
                        if whole.count == header.count { row = whole }
                    }
                    rows.append(row)
                    index += 1
                    if rows.count >= 200, !wholeTables { break }
                }
                let width = wholeTables ? header.count : max(1, min(12, header.count))
                func fit(_ row: [String]) -> [String] {
                    // (Plan card) A row with more cells than the header (`curl … | sh` in one of them) keeps its words.
                    if row.count > width { return row.prefix(width - 1) + [row[(width - 1)...].joined(separator: " | ")] }
                    return wholeTables ? row : row + Array(repeating: "", count: width - row.count)
                }
                let aligned = Array((alignments + Array(repeating: NSTextAlignment.left, count: max(0, width - alignments.count))).prefix(width))
                blocks.append(.table(header: fit(header), rows: rows.map(fit), alignments: aligned))
                placed?(begins..<index)
                continue
            }
            if let item = listItem(line, deepest: wholeTables ? 20 : 4) {
                flushParagraph()
                flushQuote()
                opens(list.isEmpty)
                list.append(item)
                index += 1
                continue
            }
            // A line indented under a list item continues it.
            if !list.isEmpty, line.hasPrefix("  ") || line.hasPrefix("\t") {
                opens(false)
                list[list.count - 1].text += " " + trimmed
                index += 1
                continue
            }
            if !quote.isEmpty {
                opens(false)
                quote.append(trimmed)  // lazy continuation
                index += 1
                continue
            }
            flushList()
            opens(paragraph.isEmpty)
            paragraph.append(line)
            index += 1
        }
        flushAll()
        return showsAll ? blocks.map(asWritten) : blocks
    }

    private static func asWritten(_ block: AgentPaneMarkdownBlock) -> AgentPaneMarkdownBlock {
        switch block {
        case .heading(let level, let text): .heading(level: level, text: asWritten(text))
        case .paragraph(let text): .paragraph(asWritten(text))
        case .list(let items): .list(items.map { item in
            var item = item
            item.text = asWritten(item.text)
            return item
        })
        case .quote(let text): .quote(asWritten(text))
        case .table(let header, let rows, let alignments): .table(header: header.map(asWritten), rows: rows.map { $0.map(asWritten) }, alignments: alignments)
        case .code, .rule: block
        }
    }

    /// `text` (inside a block) with nothing in it that its drawing would leave out: "[a](b)" becomes "a (`b`)", and other
    /// brackets, HTML and character codes stand there as typed. Code stays as it is.
    static func asWritten(_ text: String) -> String {
        guard text.contains(where: { "[<&".contains($0) }) else { return text }
        let all = Array(text)
        var out = "", at = 0
        func run(from start: Int) -> Int { all[start...].prefix { $0 == "`" }.count }
        /// The words from `start` to before `end`; nil when a character of `not` is among them or `end` never comes.
        func words(from start: Int, to end: Character, not: String) -> String? {
            guard start < all.count, let stop = all[start...].firstIndex(where: { $0 == end || $0.isWhitespace && not.contains(" ") || not.contains($0) }),
                  all[stop] == end, stop > start else { return nil }
            return String(all[start..<stop])
        }
        while at < all.count {
            let character = all[at]
            switch character {
            case "`":
                // Code, when as many ticks close it; else they are ticks.
                let ticks = run(from: at)
                var end = at + ticks
                while end < all.count, all[end] != "`" || run(from: end) != ticks { end += all[end] == "`" ? run(from: end) : 1 }
                let stop = end < all.count ? end + ticks : at + ticks
                out += String(all[at..<stop])
                at = stop
            case "\\":
                out += String(all[at..<min(at + 2, all.count)])
                at += 2
            case "[":
                if at == 0 || all[at - 1] != "!", let label = words(from: at + 1, to: "]", not: "[`\\"), at + label.count + 2 < all.count, all[at + label.count + 2] == "(",
                   let target = words(from: at + label.count + 3, to: ")", not: " (<>`\\") {
                    out += label == target ? "`\(target)`" : asWritten(label) + " (`\(target)`)"
                    at += label.count + target.count + 4
                } else {
                    out += "\\["
                    at += 1
                }
            case "<", "&":
                out += "\\" + String(character)
                at += 1
            default:
                out.append(character)
                at += 1
            }
        }
        return out
    }

    /// GitHub's alerts ("> [!WARNING]" on a line of its own) start with their name in bold.
    private static func quoteText(_ lines: [String], keepsLines: Bool) -> String {
        let text = joinSoftBreaks(lines, keepsLines: keepsLines)
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("[!"), first.hasSuffix("]"),
              case let name = first.dropFirst(2).dropLast().lowercased(),
              ["note", "tip", "important", "warning", "caution"].contains(name) else { return text }
        let rest = joinSoftBreaks(Array(lines.dropFirst()), keepsLines: keepsLines).trimmingCharacters(in: .whitespacesAndNewlines)
        return "**\(name.capitalized)**" + (rest.isEmpty ? "" : "\n" + rest)
    }

    /// A text whose longest line is shorter than this wasn't wrapped to fit a width.
    private static let shortestWrap = 60

    /// Soft line breaks become spaces; a hard break (two trailing spaces or a backslash) stays a new line.
    /// `keepsLines` (an agent's answer): so does a break nobody needed. Agents put lists without bullets on lines of
    /// their own, as a terminal shows them; a text wrapped at some width breaks where the next word had little or no room.
    private static func joinSoftBreaks(_ lines: [String], keepsLines: Bool) -> String {
        var out = ""
        let widths = keepsLines ? lines.map { $0.trimmingCharacters(in: .whitespaces).count } : []
        let widest = widths.max() ?? 0
        func isMeant(after i: Int) -> Bool {
            guard keepsLines, widths[i] > 0, widths[i + 1] > 0 else { return false }
            guard widest >= shortestWrap else { return true }
            let next = lines[i + 1].trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace }.count
            let room = widest - widths[i] - 1 - next
            // (Models wrap by feel, some words short of the widest line.)
            return room >= 16 || lines[i].trimmingCharacters(in: .whitespaces).hasSuffix(":")
        }
        for (i, raw) in lines.enumerated() {
            var line = raw
            var hard = false
            if line.hasSuffix("  ") { hard = true }
            if line.hasSuffix("\\") { hard = true; line.removeLast() }
            out += line.trimmingCharacters(in: .whitespaces)
            if i < lines.count - 1 { out += hard || isMeant(after: i) ? "\n" : " " }
        }
        return out
    }

    private static func heading(_ trimmed: String) -> AgentPaneMarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // ("## Title ##". The sign in "C#" is its own.)
        let words = text.dropLast(text.reversed().prefix { $0 == "#" }.count)
        if words.isEmpty || words.last?.isWhitespace == true { text = String(words) }
        return .heading(level: hashes.count, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    static func listItem(_ line: String, deepest: Int = 4) -> AgentPaneMarkdownListItem? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }
        let width = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let body = line.dropFirst(indent.count)
        var number: String?
        var rest: Substring
        if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
            rest = body.dropFirst(2)
        } else {
            let digits = body.prefix { $0.isNumber }
            guard !digits.isEmpty, digits.count <= 9 else { return nil }
            let after = body.dropFirst(digits.count)
            guard let mark = after.first, mark == "." || mark == ")", after.dropFirst().first == " " else { return nil }
            number = "\(digits)."
            rest = after.dropFirst(2)
        }
        var checked: Bool?
        if rest.hasPrefix("[ ] ") { checked = false; rest = rest.dropFirst(4) }
        else if rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") { checked = true; rest = rest.dropFirst(4) }
        return AgentPaneMarkdownListItem(number: number, depth: min(deepest, width / 2), checked: checked,
                                         text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else { return false }
        return trimmed.allSatisfy { "|:- ".contains($0) }
    }

    /// `codeIsWhole`: a pipe between backticks belongs to its cell.
    private static func cells(_ row: String, codeIsWhole: Bool = false) -> [String] {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        // Split on pipes that aren't escaped.
        var out: [String] = []
        var current = ""
        var previous: Character?
        var isCode = false
        for character in trimmed {
            if character == "`" { isCode.toggle() }
            if character == "|" && previous != "\\" && !(codeIsWhole && isCode) {
                out.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(character)
            }
            previous = character
        }
        out.append(current.trimmingCharacters(in: .whitespaces))
        return out.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }
}

// MARK: - Addresses

/// The addresses of links that stand in angle brackets, as Markdown has them when there are spaces in them, "[Open the mockup](</Users/me/My
/// Files/index.html>)", and paths written without them, "[notes](/Users/me/My Files/a.md)". Every agent writes some, Codex all of its own.
nonisolated enum AgentPaneMarkdownAddress: Equatable {
    /// `end`: the place after its ")".
    case whole(String, end: Int)
    /// More of it has to come.
    case coming
    /// No address, or one that Markdown reads as it is: its first characters say so.
    case none
    /// It began like one and isn't.
    case broken

    /// A line can be long and hold many "](" (an agent may be steered into writing one): each is looked at only so far.
    static let longest = 4_096
    /// So many `broken` ones in a line, and the rest stays as typed.
    static let mostBroken = 8

    /// What stands in the brackets that open at `at`.
    static func read(_ all: [Character], at: Int) -> Self {
        guard at < all.count, all[at] == "(" else { return .none }
        let stop = min(all.count, at + longest)
        guard let first = all[(at + 1)..<stop].firstIndex(where: { $0 != " " }) else { return .none }
        if all[first] == "<" {
            guard let close = all[(first + 1)..<stop].firstIndex(where: { "<>\n".contains($0) }) else { return stop < all.count ? .broken : .coming }
            guard all[close] == ">", close > first + 1 else { return .broken }
            var next = close + 1
            func skipSpaces() { while next < stop, all[next] == " " { next += 1 } }
            skipSpaces()
            // (A title needs separating whitespace before its opener.)
            if next > close + 1, next < stop, all[next] == "\"" || all[next] == "'" {
                guard let end = all[(next + 1)..<stop].firstIndex(of: all[next]) else { return stop < all.count ? .broken : .coming }
                next = end + 1
                skipSpaces()
            }
            guard next < stop else { return stop < all.count ? .broken : .coming }
            return all[next] == ")" ? .whole(String(all[(first + 1)..<close]), end: next + 1) : .broken
        }
        guard isPath(all[first..<min(stop, first + 7)]) else { return .none }
        guard let found = AgentPaneMediaText.address(all, at: at, before: stop) else {
            return stop < all.count || all[at..<stop].contains(where: \.isNewline) ? .broken : .coming
        }
        return .whole(found.address, end: found.end)
    }

    private static func isPath(_ start: some Sequence<Character>) -> Bool {
        let start = String(start)
        return start.hasPrefix("/") && !start.hasPrefix("//") || start.hasPrefix("~/") || start.lowercased().hasPrefix("file://")
    }

    /// `text` with those addresses as `AttributedString(markdown:)` takes them: "[notes](/Users/me/My%20Files/a.md)". The rest stays.
    static func spelledOut(_ text: String) -> String {
        guard text.contains("](") else { return text }
        let all = Array(text)
        var out: [Character] = []
        out.reserveCapacity(all.count + 32)
        /// Where the last run of so many ticks starts: one with none after it opens no code.
        var lastTicks: [Int: Int] = [:]
        var tick = all.firstIndex(of: "`") ?? all.count
        while tick < all.count {
            let ticks = all[tick...].prefix { $0 == "`" }.count
            if ticks > 0 { lastTicks[ticks] = tick }
            tick += max(1, ticks)
        }
        /// The "[" that are open: whether each is a picture's and where it was written in `out`.
        var opens: [(isPicture: Bool, start: Int)] = []
        var at = 0, broken = 0
        while at < all.count {
            var end = at + 1
            switch all[at] {
            case "\\": end = min(at + 2, all.count)
            case "`":
                // Code, when as many ticks close it.
                func run(_ from: Int) -> Int { all[from...].prefix { $0 == "`" }.count }
                let ticks = run(at)
                end = at + ticks
                guard lastTicks[ticks, default: 0] >= end else { break }
                var next = end
                while all[next] != "`" || run(next) != ticks { next += all[next] == "`" ? run(next) : 1 }
                end = next + ticks
            case "[": opens.append((isPicture: at > 0 && all[at - 1] == "!", start: out.count))
            case "]":
                guard let open = opens.popLast(), at + 1 < all.count, all[at + 1] == "(", broken < mostBroken else { break }
                if !open.isPicture, open.start < out.count,
                   let after = unwrappedCodeLink(all, at: at + 1, label: out[(open.start + 1)...]) {
                    out.remove(at: open.start)
                    if open.start > 0, out[open.start - 1] == "`" { out.insert(" ", at: open.start) }
                    if after < all.count, all[after] == "`" { out.append(" ") }
                    opens = []
                    at = after
                    continue
                }
                let found = read(all, at: at + 1)
                guard case .whole(let address, let after) = found else {
                    if found != .none { broken += 1 }
                    break
                }
                out += "](" + encoded(address) + ")"
                // (No link stands in another link's words.)
                if !open.isPicture { opens = [] }
                at = after
                continue
            default: break
            }
            out += all[at..<end]
            at = end
        }
        return String(out)
    }

    /// Drops the outer `[...](...)` wrapper when the link label is an inline code span naming a thread or artifact
    /// (e.g. ``[`a23`](artifact:a23)``) because `Foundation.AttributedString(markdown:)` discards `.code` intent on any
    /// run that also carries a link.
    private static func unwrappedCodeLink(_ all: [Character], at openParen: Int, label: ArraySlice<Character>) -> Int? {
        guard isSingleCodeSpan(label),
              let (raw, end) = destination(in: all, at: openParen),
              let url = URL(string: raw),
              AereInlineRefs.artifactID(inLink: url) != nil || AereInlineRefs.threadID(inLink: url) != nil else { return nil }
        return end
    }

    /// Reads a Markdown inline link destination (angle-bracketed or bare, with optional `"..."`, `'...'`, or `(...)` title).
    /// Requires at least one space, tab, or single line ending between the destination and a title opener.
    private static func destination(in all: [Character], at openParen: Int) -> (address: String, end: Int)? {
        guard openParen < all.count, all[openParen] == "(" else { return nil }
        let stop = min(all.count, openParen + longest)
        var next = openParen + 1
        @discardableResult func skipSep() -> Bool {
            let start = next
            while next < stop, all[next] == " " || all[next] == "\t" { next += 1 }
            if next < stop, all[next] == "\r\n" || all[next] == "\n" {
                next += 1
                while next < stop, all[next] == " " || all[next] == "\t" { next += 1 }
            }
            return next > start
        }
        skipSep()
        guard next < stop else { return nil }
        let address: String
        if all[next] == "<" {
            guard let close = all[(next + 1)..<stop].firstIndex(where: { "<>\n\r\n".contains($0) }),
                  all[close] == ">", close > next + 1 else { return nil }
            address = String(all[(next + 1)..<close])
            next = close + 1
        } else {
            let start = next
            while next < stop, !all[next].isWhitespace, all[next] != ")" { next += 1 }
            guard next > start else { return nil }
            address = String(all[start..<next])
        }
        if skipSep(), let after = skipTitle(all, at: next, stop: stop) {
            next = after
            skipSep()
        }
        return next < stop && all[next] == ")" ? (address, next + 1) : nil
    }

    private static func skipTitle(_ all: [Character], at index: Int, stop: Int) -> Int? {
        guard index < stop, "\"'(".contains(all[index]) else { return nil }
        let closeChar: Character = all[index] == "(" ? ")" : all[index]
        var next = index + 1
        while next < stop, all[next] != closeChar {
            if all[next] == "\\", next + 1 < stop { next += 2 } else { next += 1 }
        }
        return next < stop ? next + 1 : nil
    }

    private static func isSingleCodeSpan(_ label: ArraySlice<Character>) -> Bool {
        let chars = Array(label)
        guard chars.first == "`" else { return false }
        let open = chars.prefix { $0 == "`" }.count
        var i = open
        while i < chars.count {
            if chars[i] == "`" {
                let run = chars[i...].prefix { $0 == "`" }.count
                if run == open { return i + run == chars.count }
                i += run
            } else {
                i += 1
            }
        }
        return false
    }

    /// What can't stand in an address is written as "%20" and the like; what is written so already stays.
    private static func encoded(_ address: String) -> String {
        let isPath = isPath(address.prefix(7)), all = Array(address.utf8)
        // "#L12" behind a path is a line. Any other "#" is the name's.
        let line = isPath ? address.range(of: #"#L\d+(C\d+)?(-L?\d+(C\d+)?)?$"#, options: .regularExpression).map { address.utf8.distance(from: address.startIndex, to: $0.lowerBound) } : nil
        let plain = Set(("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/:@!$*+,;=" + (isPath ? "" : "?#&'[]")).utf8)
        let digits = Set("0123456789abcdefABCDEF".utf8)
        var out = ""
        for (index, byte) in all.enumerated() {
            let isWritten = byte == UInt8(ascii: "%") && index + 2 < all.count && digits.contains(all[index + 1]) && digits.contains(all[index + 2])
            if plain.contains(byte) || isWritten || index == line { out.unicodeScalars.append(Unicode.Scalar(byte)) } else { out += "%" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true) }
        }
        return out
    }
}
