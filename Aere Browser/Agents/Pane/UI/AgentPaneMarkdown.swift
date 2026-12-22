//
//  AgentPaneMarkdown.swift
//  Aere Browser
//
//  (Chat redesign, 2026-12-12) The agent's answer drawn as Markdown: headings, paragraphs, bullet / numbered / task
//  lists, quotes, fenced code (with light syntax colouring and a Copy button), tables and rules, with bold, italic,
//  inline code, strikethrough and links inside. Every agent's text goes through the same renderer (Claude Code, Codex,
//  Antigravity, Copilot): the agents all answer in Markdown.
//
//  Streaming: the answer is parsed again on each flush (one frame at most); (perf, n6) the blocks before the last line
//  where nothing was open and the text is unchanged are kept (`AgentPaneMarkdownParser.Incremental`). Blocks map to views by position; a view whose block didn't change isn't touched, so a chunk
//  usually re-measures only the last block. Within a run of text blocks (one text view) only the blocks from the first
//  changed one are styled again and replaced in the text storage (`AgentPaneTextBlockView.show(blocks:)`), so layout
//  restarts at that block, not at the top of the answer. An unclosed code fence is drawn as code while it streams.
//
//  Safety: the text is the agent's (untrusted). It is drawn as text only: no HTML, no images, no remote loads. Links
//  open only for http(s) and mailto, in a new tab of this window, after the person clicks them.
//

import AppKit
import Foundation
import QuartzCore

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
        language = Self.language(trimmed.dropFirst(run.count))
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
    static func parse(_ text: String, wholeTables: Bool = false, finished: Bool = true) -> [AgentPaneMarkdownBlock] {
        parse(lines: text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"), wholeTables: wholeTables,
              finished: finished)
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
    static func parse(lines: [String], wholeTables: Bool, finished: Bool,
                      restart: ((Restart) -> Void)? = nil) -> [AgentPaneMarkdownBlock] {
        var blocks: [AgentPaneMarkdownBlock] = []
        var lineStart = 0
        var lineStartIndex = 0
        var paragraph: [String] = []
        var list: [AgentPaneMarkdownListItem] = []
        var quote: [String] = []
        var index = 0
        var byTheBook = false

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(joinSoftBreaks(paragraph)))
            paragraph = []
        }
        func flushList() {
            guard !list.isEmpty else { return }
            blocks.append(.list(list))
            list = []
        }
        func flushQuote() {
            guard !quote.isEmpty else { return }
            blocks.append(.quote(joinSoftBreaks(quote)))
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
                // A block with nothing in it (a fence left over at the end of an answer) would be an empty box.
                if body.contains(where: { !$0.allSatisfy(\.isWhitespace) }) {
                    blocks.append(.code(language: String(fence.language.prefix(24)), text: body.joined(separator: "\n")))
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
                index += 1
                continue
            }
            if isRule(trimmed) {
                flushAll()
                blocks.append(.rule)
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushList()
                var rest = trimmed.dropFirst()
                if rest.first == " " { rest = rest.dropFirst() }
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
                let header = cells(trimmed)
                let alignments = cells(lines[index + 1]).map { cell -> NSTextAlignment in
                    let c = cell.trimmingCharacters(in: .whitespaces)
                    if c.hasPrefix(":") && c.hasSuffix(":") { return .center }
                    if c.hasSuffix(":") { return .right }
                    return .left
                }
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard row.contains("|"), !row.isEmpty else { break }
                    rows.append(cells(row))
                    index += 1
                    if rows.count >= 200, !wholeTables { break }
                }
                let width = wholeTables ? header.count : max(1, min(12, header.count))
                func fit(_ row: [String]) -> [String] {
                    if wholeTables { return Array(row.prefix(width)) }
                    return Array((row + Array(repeating: "", count: max(0, width - row.count))).prefix(width))
                }
                let aligned = Array((alignments + Array(repeating: NSTextAlignment.left, count: max(0, width - alignments.count))).prefix(width))
                blocks.append(.table(header: fit(header), rows: rows.map(fit), alignments: aligned))
                continue
            }
            if let item = listItem(line) {
                flushParagraph()
                flushQuote()
                list.append(item)
                index += 1
                continue
            }
            // A line indented under a list item continues it.
            if !list.isEmpty, line.hasPrefix("  ") || line.hasPrefix("\t") {
                list[list.count - 1].text += " " + trimmed
                index += 1
                continue
            }
            if !quote.isEmpty {
                quote.append(trimmed)  // lazy continuation
                index += 1
                continue
            }
            flushList()
            paragraph.append(line)
            index += 1
        }
        flushAll()
        return blocks
    }

    /// Soft line breaks become spaces; a hard break (two trailing spaces or a backslash) stays a new line.
    private static func joinSoftBreaks(_ lines: [String]) -> String {
        var out = ""
        for (i, raw) in lines.enumerated() {
            var line = raw
            var hard = false
            if line.hasSuffix("  ") { hard = true }
            if line.hasSuffix("\\") { hard = true; line.removeLast() }
            out += line.trimmingCharacters(in: .whitespaces)
            if i < lines.count - 1 { out += hard ? "\n" : " " }
        }
        return out
    }

    private static func heading(_ trimmed: String) -> AgentPaneMarkdownBlock? {
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.isEmpty || rest.first == " " else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes.count, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    static func listItem(_ line: String) -> AgentPaneMarkdownListItem? {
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
        return AgentPaneMarkdownListItem(number: number, depth: min(4, width / 2), checked: checked,
                                         text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else { return false }
        return trimmed.allSatisfy { "|:- ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }
        // Split on pipes that aren't escaped.
        var out: [String] = []
        var current = ""
        var previous: Character?
        for character in trimmed {
            if character == "|" && previous != "\\" {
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

// MARK: - Inline text → attributed string

@MainActor
enum AgentPaneMarkdownStyle {
    static var bodyFont: NSFont { AgentPaneStyle.compact.bodyFont }

    static func paragraphStyle(_ look: AgentPaneStyle, spacing: CGFloat? = nil, head: CGFloat = 0, first: CGFloat? = nil,
                               tab: CGFloat? = nil) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = look.lineSpacing
        style.paragraphSpacing = spacing ?? look.paragraphSpacing
        style.headIndent = head
        style.firstLineHeadIndent = first ?? head
        if let tab { style.tabStops = [NSTextTab(textAlignment: .left, location: tab)] }
        style.lineBreakMode = .byWordWrapping
        return style
    }

    /// Bold, italic, `code`, ~~strike~~ and [links](https://…) of one block's text.
    static func inline(_ text: String, font: NSFont, color: AereTheme.Swatch = .ink,
                       style: AgentPaneStyle = .compact) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false,
                                                              interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: escapingHTML(text), options: options) else {
            return NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color.nsColor])
        }
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color.nsColor]
            var runFont = font
            let intent = run.inlinePresentationIntent ?? []
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if intent.contains(.code) {
                runFont = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1.5, weight: traits.contains(.bold) ? .semibold : .regular)
                attributes[.backgroundColor] = AereTheme.Swatch.inkFaint.nsColor.withAlphaComponent(0.35)
                attributes[AgentPaneInlineLinks.codeKey] = true
            } else if !traits.isEmpty {
                let descriptor = runFont.fontDescriptor.withSymbolicTraits(runFont.fontDescriptor.symbolicTraits.union(traits))
                runFont = NSFont(descriptor: descriptor, size: runFont.pointSize) ?? runFont
            }
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = AereTheme.Swatch.inkSecondary.nsColor
            }
            if let url = run.link, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                attributes[.link] = url
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = style.linkUnderline
                attributes[.toolTip] = url.absoluteString
            } else if let url = run.link, let thread = AereInlineRefs.threadID(inLink: url) {
                // (2026-12-16) "[Fix export](thread:t3)": drawn as the thread's link when its project has a t3
                // (`AgentPaneInlineLinks.decorate`), else as plain words.
                attributes[AgentPaneInlineLinks.threadRefKey] = thread
            }
            attributes[.font] = runFont
            out.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return out
    }

    /// `<` outside code spans becomes `\<`, so HTML-looking text (`<script>`, `<b>`) shows as typed, never as markup.
    static func escapingHTML(_ text: String) -> String {
        guard text.contains("<") else { return text }
        var out = ""
        out.reserveCapacity(text.count + 8)
        var openTicks = 0  // length of the backtick run that opened the current code span (0 = not in one)
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            if c == "`" {
                var run = 0
                var end = index
                while end < text.endIndex, text[end] == "`" { run += 1; end = text.index(after: end) }
                if openTicks == 0 { openTicks = run } else if openTicks == run { openTicks = 0 }
                out += String(repeating: "`", count: run)
                index = end
                continue
            }
            if c == "\\", openTicks == 0 {
                // Keep an existing escape (and what it escapes) as is.
                out.append(c)
                index = text.index(after: index)
                if index < text.endIndex { out.append(text[index]); index = text.index(after: index) }
                continue
            }
            if c == "<", openTicks == 0 { out += "\\<" } else { out.append(c) }
            index = text.index(after: index)
        }
        return out
    }

    /// What `text(_:)` puts down for `block` alone, without the line break it adds before it when text came first; nil
    /// when it puts down nothing at all, not even that break (a code block, table, rule or an empty list). Joining the
    /// pieces with "\n" the way `text(_:)` does gives exactly `text(blocks)` (`AgentPaneTextBlockView.show(blocks:)`).
    static func piece(_ block: AgentPaneMarkdownBlock, style: AgentPaneStyle = .compact) -> NSAttributedString? {
        switch block {
        case .code, .table, .rule: return nil
        case .list(let items) where items.isEmpty: return nil
        default: return text([block], style: style)
        }
    }

    /// Consecutive text blocks as one attributed string (one text view: selection runs across them).
    static func text(_ blocks: [AgentPaneMarkdownBlock], style: AgentPaneStyle = .compact) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let bodySize = style.bodySize
        let bodyFont = style.bodyFont
        func newline() {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
        }
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                newline()
                let font: NSFont
                switch level {
                case 1: font = AereTheme.nsTitleFont(size: bodySize + 4.5, weight: .bold)
                case 2: font = AereTheme.nsBodyFont(size: bodySize + 1.5, weight: .bold)
                default: font = AereTheme.nsBodyFont(size: bodySize, weight: .bold)
                }
                let line = inline(text, font: font, style: style)
                line.addAttribute(.paragraphStyle, value: paragraphStyle(style, spacing: 6), range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .paragraph(let text):
                newline()
                let line = inline(text, font: bodyFont, style: style)
                line.addAttribute(.paragraphStyle, value: paragraphStyle(style), range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .quote(let text):
                newline()
                let line = NSMutableAttributedString(string: "“ ", attributes: [
                    .font: AereTheme.nsTitleFont(size: 17, weight: .bold), .foregroundColor: AereTheme.Swatch.accent.nsColor,
                ])
                line.append(inline(text, font: NSFont(descriptor: bodyFont.fontDescriptor.withSymbolicTraits(.italic), size: bodySize) ?? bodyFont,
                                   color: .inkSecondary, style: style))
                line.addAttribute(.paragraphStyle, value: paragraphStyle(style, head: 14, first: 0, tab: 14),
                                  range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .list(let items):
                for (i, item) in items.enumerated() {
                    newline()
                    let indent = CGFloat(item.depth) * 16
                    let marker: String
                    if let checked = item.checked { marker = checked ? "☑" : "☐" }
                    else if let number = item.number { marker = number }
                    else { marker = item.depth == 0 ? "•" : "◦" }
                    let markerWidth: CGFloat = (item.number != nil ? 22 : 16) + (style.isRoomy ? 4 : 0)
                    let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                        .font: item.number != nil ? AereTheme.nsBodyFont(size: bodySize, weight: .semibold) : bodyFont,
                        .foregroundColor: AereTheme.Swatch.ink.nsColor,
                    ])
                    let body = inline(item.text, font: bodyFont, color: item.checked == true ? .inkSecondary : .ink, style: style)
                    if item.checked == true {
                        body.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                          range: NSRange(location: 0, length: body.length))
                    }
                    line.append(body)
                    let last = i == items.count - 1
                    line.addAttribute(.paragraphStyle,
                                      value: paragraphStyle(style, spacing: last ? nil : style.listItemSpacing, head: indent + markerWidth,
                                                            first: indent, tab: indent + markerWidth),
                                      range: NSRange(location: 0, length: line.length))
                    out.append(line)
                }
            case .code, .table, .rule:
                break
            }
        }
        return out
    }
}

// MARK: - Syntax colouring (deliberately small: keywords, strings, comments, numbers)

@MainActor
enum AgentPaneSyntax {
    static let keywords: Set<String> = [
        "func", "let", "var", "if", "else", "for", "while", "return", "class", "struct", "enum", "import", "def", "const",
        "function", "async", "await", "try", "catch", "throw", "throws", "new", "public", "private", "static", "self",
        "true", "false", "nil", "null", "None", "True", "False", "in", "of", "from", "export", "default", "case", "switch",
        "break", "continue", "guard", "do", "then", "fn", "pub", "use", "mut", "impl", "type", "interface", "extends",
        "implements", "package", "go", "defer", "elif", "fi", "lambda", "with", "as", "yield", "where", "extension",
        "protocol", "override", "final", "init", "deinit", "and", "or", "not", "is", "match", "val", "object", "this",
        "super", "void", "int", "string", "bool", "select", "insert", "update", "delete", "create", "table", "echo",
    ]

    /// Longer blocks (UTF-16 units) are drawn in plain ink.
    static let maxColouredLength = 40_000

    /// (Perf) Where colouring must start again when `new` only adds to `old` (an answer streaming into an open code
    /// block): the start of `old`'s last line. `highlight` never carries a token across a line break except a string
    /// whose line ends with a backslash, so every earlier line keeps exactly its colours (lines ending with a backslash
    /// are coloured again too). Nil when the whole block must be coloured again: another text, or longer than
    /// `maxColouredLength` (the block turns plain).
    static func restartOffset(old: String, new: String) -> Int? {
        guard new.utf16.count <= maxColouredLength, new.utf8.starts(with: old.utf8) else { return nil }
        let text = new as NSString
        let previous = old as NSString
        let lastBreak = previous.range(of: "\n", options: .backwards)
        var start = lastBreak.location == NSNotFound ? 0 : lastBreak.location + 1
        while start >= 2, text.character(at: start - 2) == 92 {
            let earlier = text.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: start - 1))
            start = earlier.location == NSNotFound ? 0 : earlier.location + 1
        }
        return start
    }

    static func highlight(_ code: String, language: String, font: NSFont = AgentPaneStyle.compact.codeFont) -> NSAttributedString {
        let out = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: AereTheme.Swatch.ink.nsColor])
        // Very long blocks keep plain ink (colouring is a nicety, never a stall).
        guard code.utf16.count <= maxColouredLength else { return out }
        let hashComments = ["py", "python", "sh", "bash", "zsh", "shell", "rb", "ruby", "yaml", "yml", "toml", "r", "perl", "make",
                            "dockerfile", "conf", "ini"].contains(language.lowercased())
        let ns = code as NSString
        let length = ns.length
        var i = 0
        func isIdent(_ c: unichar) -> Bool {
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95
        }
        while i < length {
            let c = ns.character(at: i)
            // Comments to the end of the line.
            if (c == 47 && i + 1 < length && ns.character(at: i + 1) == 47) || (hashComments && c == 35) ||
                (c == 45 && i + 1 < length && ns.character(at: i + 1) == 45 && ["sql", "lua", "haskell"].contains(language.lowercased())) {
                var end = i
                while end < length && ns.character(at: end) != 10 { end += 1 }
                out.addAttribute(.foregroundColor, value: AereTheme.Swatch.inkSecondary.nsColor, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }
            // Strings.
            if c == 34 || c == 39 || c == 96 {
                var end = i + 1
                while end < length {
                    let d = ns.character(at: end)
                    if d == 92 { end += 2; continue }
                    if d == c || d == 10 { break }
                    end += 1
                }
                end = min(length, end + 1)
                out.addAttribute(.foregroundColor, value: AereTheme.Swatch.warningText.nsColor, range: NSRange(location: i, length: end - i))
                i = end
                continue
            }
            if isIdent(c) {
                var end = i
                while end < length && isIdent(ns.character(at: end)) { end += 1 }
                let word = ns.substring(with: NSRange(location: i, length: end - i))
                if keywords.contains(word) {
                    out.addAttribute(.foregroundColor, value: AereTheme.Swatch.accent.nsColor, range: NSRange(location: i, length: end - i))
                } else if let first = word.unicodeScalars.first, CharacterSet.decimalDigits.contains(first) {
                    out.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .semibold),
                                     range: NSRange(location: i, length: end - i))
                }
                i = end
                continue
            }
            i += 1
        }
        return out
    }
}

// MARK: - Views

/// Selectable, non-editable rich text; links open in a new tab (`onOpenLink`).
final class AgentPaneTextBlockView: NSTextView, NSTextViewDelegate {
    var onOpenLink: ((URL) -> Void)?
    /// (2026-12-16) Threads and pull requests in the text are drawn as live links (`AgentPaneInlineLinks`); nil: as
    /// written.
    var linkContext: AgentPaneLinkContext?
    /// (2026-12-16) While the answer streams, GitHub isn't asked about the PRs in it (a number may still be growing).
    var isStreaming = false
    /// How the blocks are drawn (set before `show(blocks:)`).
    var style = AgentPaneStyle.compact { didSet { linkTextAttributes?[.underlineColor] = style.linkUnderline } }

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isRichText = true
        textContainerInset = .zero
        linkTextAttributes = [.cursor: NSCursor.pointingHand, .underlineStyle: NSUnderlineStyle.single.rawValue,
                              .underlineColor: AereTheme.Swatch.accent.nsColor]
        delegate = self
        isVerticallyResizable = false
        isHorizontallyResizable = false
        setAccessibilityRole(.staticText)
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ text: NSAttributedString) {
        shownBlocks = nil
        blockTexts = []
        plainPieces = []
        guard textStorage?.isEqual(to: text) != true else { return }
        textStorage?.setAttributedString(text)
        setAccessibilityValue(text.string)
    }

    /// (Perf) Replaces the text from `location` on with `tail`; the caller knows the text before it stays as it is
    /// (`AgentPaneCodeBlockView` while code streams in), so layout restarts there.
    func replaceTail(from location: Int, with tail: NSAttributedString) {
        guard let storage = textStorage, location <= storage.length else { return }
        shownBlocks = nil
        blockTexts = []
        plainPieces = []
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: location, length: storage.length - location), with: tail)
        storage.endEditing()
        setAccessibilityValue(storage.string)
    }

    /// (Perf) The Markdown blocks on show (nil: the text came from `show(_:)`) and what each put down
    /// (`AgentPaneMarkdownStyle.piece`).
    private var shownBlocks: [AgentPaneMarkdownBlock]?
    private var blockTexts: [NSAttributedString?] = []
    /// (2026-12-16) Each block's piece before its links were drawn (`redrawLinks` draws them again from these).
    private var plainPieces: [NSAttributedString?] = []

    private func linked(_ piece: NSAttributedString?) -> NSAttributedString? {
        guard let piece, let linkContext else { return piece }
        return AgentPaneInlineLinks.decorate(piece, in: linkContext, asks: !isStreaming)
    }

    /// (2026-12-16) Draws the links again (a thread's or a PR's state changed); true when the text changed. The text is
    /// replaced at once, with no fade.
    @discardableResult
    func redrawLinks() -> Bool {
        guard let storage = textStorage, shownBlocks != nil, linkContext != nil,
              plainPieces.count == blockTexts.count else { return false }
        var changed = false
        var texts: [NSAttributedString?] = []
        for (index, plain) in plainPieces.enumerated() {
            // A piece with nothing to link stays as it is (no work); one with links is drawn again and compared by what
            // it shows (its attachments are new objects each time).
            guard let plain, AgentPaneInlineLinks.mayHaveRefs(plain) else { texts.append(blockTexts[index]); continue }
            let next = linked(plain)
            if AgentPaneInlineLinks.signature(next) == AgentPaneInlineLinks.signature(blockTexts[index]) {
                texts.append(blockTexts[index])
                continue
            }
            changed = true
            texts.append(next)
        }
        guard changed else { return false }
        let out = NSMutableAttributedString()
        for piece in texts {
            guard let piece else { continue }
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(piece)
        }
        blockTexts = texts
        storage.setAttributedString(out)
        setAccessibilityValue(storage.string)
        return true
    }

    /// Shows `AgentPaneMarkdownStyle.text(blocks)`. (Perf) Only the blocks from the first one that changed are styled
    /// again and only that tail of the text storage is replaced, so a streamed chunk restyles (one Markdown parse per
    /// block) and lays out again the answer's last paragraph, not the whole answer on every frame. The stored text is
    /// the same as `show(AgentPaneMarkdownStyle.text(blocks))` would make.
    func show(blocks: [AgentPaneMarkdownBlock]) {
        guard let storage = textStorage else { return }
        let previous = shownBlocks ?? []
        var common = 0
        if shownBlocks != nil {
            let limit = min(previous.count, blocks.count)
            while common < limit, previous[common] == blocks[common] { common += 1 }
            if common == previous.count, common == blocks.count { return }
        }
        // The kept blocks' length, joined as `AgentPaneMarkdownStyle.text` joins them (a "\n" before each piece that
        // follows text).
        var texts = Array(blockTexts.prefix(common))
        var plains = Array(plainPieces.prefix(common))
        var kept = 0
        for piece in texts {
            guard let piece else { continue }
            if kept > 0 { kept += 1 }
            kept += piece.length
        }
        let tail = NSMutableAttributedString()
        var running = kept
        for block in blocks[common...] {
            let plain = AgentPaneMarkdownStyle.piece(block, style: style)
            plains.append(plain)
            let piece = linked(plain)
            texts.append(piece)
            guard let piece else { continue }
            if running > 0 {
                tail.append(NSAttributedString(string: "\n"))
                running += 1
            }
            tail.append(piece)
            running += piece.length
        }
        shownBlocks = blocks
        blockTexts = texts
        plainPieces = plains
        // (Smooth streaming) What was on show from `kept` on, to find the characters that are new.
        let oldTail = fadesNewText && kept <= storage.length
            ? (storage.string as NSString).substring(from: kept) : nil
        if kept <= storage.length {
            storage.beginEditing()
            storage.replaceCharacters(in: NSRange(location: kept, length: storage.length - kept), with: tail)
            storage.endEditing()
        } else {
            let whole = NSMutableAttributedString()
            for piece in texts {
                guard let piece else { continue }
                if whole.length > 0 { whole.append(NSAttributedString(string: "\n")) }
                whole.append(piece)
            }
            storage.setAttributedString(whole)
        }
        if let oldTail {
            let new = tail.string as NSString
            let old = oldTail as NSString
            var same = 0
            let limit = min(old.length, new.length)
            while same < limit, old.character(at: same) == new.character(at: same) { same += 1 }
            if kept + same < storage.length { fadeIn(from: kept + same) }
        }
        setAccessibilityValue(storage.string)
    }

    // MARK: Fade-in (2026-12-16, smooth streaming)

    /// New words of a streaming answer fade in over this long instead of popping in.
    static let fadeDuration: CFTimeInterval = 0.24
    /// Set by the answer while it streams; off, text shows at once (and fades already running finish).
    var fadesNewText = false
    /// Characters still fading in, from when they appeared. Kept as temporary attributes on the layout manager, so a
    /// fade step redraws colour only: no relayout, nothing in the text storage changes.
    private var fades: [(range: NSRange, start: CFTimeInterval)] = []
    private var fadeTimer: Timer?

    private func fadeIn(from location: Int) {
        guard let storage = textStorage, location < storage.length, !AereTheme.reduceMotion else { return }
        fades.append((NSRange(location: location, length: storage.length - location), CACurrentMediaTime()))
        // A fade only ever covers what is still fading: older ones that ended are dropped in `stepFade`.
        if fades.count > 64 { fades.removeFirst(fades.count - 64) }  // (the oldest have all but ended)
        stepFade()
        guard fadeTimer == nil, !fades.isEmpty else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            // Gone while fading: stop, or the timer would tick for nothing forever.
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated { self.stepFade() }
        }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    private func stepFade() {
        guard let storage = textStorage, let layout = layoutManager else { endFade(); return }
        let now = CACurrentMediaTime()
        let whole = NSRange(location: 0, length: storage.length)
        var still: [(range: NSRange, start: CFTimeInterval)] = []
        // Oldest first: where a newer fade covers the same characters (the tail was restyled), it wins.
        for fade in fades {
            let range = NSIntersectionRange(fade.range, whole)
            guard range.length > 0 else { continue }
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
            layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: range)
            let progress = (now - fade.start) / Self.fadeDuration
            guard progress < 1 else { continue }
            // Ease out: quick at first, settling at full ink.
            let alpha = CGFloat(1 - pow(1 - max(0, progress), 2)) * 0.85 + 0.15
            storage.enumerateAttribute(.foregroundColor, in: range) { value, sub, _ in
                let color = (value as? NSColor) ?? NSColor.textColor
                layout.addTemporaryAttribute(.foregroundColor, value: color.withAlphaComponent(color.alphaComponent * alpha),
                                             forCharacterRange: sub)
            }
            // Inline code's shading and a link's underline fade with their words.
            for key in [NSAttributedString.Key.backgroundColor, .underlineColor] {
                storage.enumerateAttribute(key, in: range) { value, sub, _ in
                    guard let color = value as? NSColor else { return }
                    layout.addTemporaryAttribute(key, value: color.withAlphaComponent(color.alphaComponent * alpha),
                                                 forCharacterRange: sub)
                }
            }
            still.append((range, fade.start))
        }
        fades = still
        if fades.isEmpty { endFade() }
    }

    private func endFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        // Everything back to full ink (also characters a dropped or moved fade left dimmed).
        if let storage = textStorage, let layout = layoutManager, storage.length > 0 {
            let whole = NSRange(location: 0, length: storage.length)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
            layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: whole)
        }
        fades = []
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endFade() }
    }

    /// Characters still fading in (tests).
    var fadingCharacters: Int { fades.reduce(0) { $0 + $1.range.length } }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return 0 }
        if abs(container.size.width - width) > 0.5 { container.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        guard let url, let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", AereInlineRefs.threadScheme].contains(scheme) else { return true }
        // (2026-12-16) A thread's link only goes to the chat that drew it (it opens the thread in the project's panel).
        if scheme == AereInlineRefs.threadScheme { onOpenLink?(url); return true }
        if let onOpenLink { onOpenLink(url) } else { NSWorkspace.shared.open(url) }
        return true
    }
}

/// (2026-12-18) The scroll view of a table or code block inside an answer. A plain one inside the transcript kept every
/// wheel and swipe over it, even up and down ones it couldn't use: with a long table on screen the chat didn't scroll.
/// It keeps a gesture only when it can move that way itself (sideways in a table or code wider than its block, up and
/// down in code taller than its block until its end); everything else goes on to the transcript.
final class AgentPaneInnerScrollView: NSScrollView {
    /// Who has the trackpad gesture under way: this view (true), the transcript (false), or nobody yet (nil: the
    /// gesture hasn't moved; until it does, its events go on to the transcript).
    private var keepsGesture: Bool?
    /// A gesture began here and its momentum hasn't ended.
    private var gestureIsOurs = false
    /// When the fingers lifted (momentum right after it is the same gesture's).
    private var liftedAt: TimeInterval = -1
    /// How much more sideways than up and down a move must be to count as sideways.
    static let sidewaysBias: CGFloat = 2
    /// A table never scrolls up and down itself (a shown classic scroll bar can leave it a few points short).
    var scrollsUpAndDown = true

    override func scrollWheel(with event: NSEvent) {
        let phase = event.phase, momentum = event.momentumPhase
        // A mouse wheel's click has no phase: each one decides alone.
        if phase.isEmpty && momentum.isEmpty {
            route(event, keep: keeps(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY))
            return
        }
        if phase.contains(.mayBegin) || phase.contains(.began) {
            keepsGesture = nil
            gestureIsOurs = true
        }
        if phase.contains(.ended) { liftedAt = event.timestamp }
        // Momentum of a gesture that began elsewhere (a flick of the chat carried this block under the pointer) is the chat's.
        if momentum.contains(.began), !gestureIsOurs || event.timestamp - liftedAt > 0.3 {
            keepsGesture = false
            gestureIsOurs = false
        } else if !momentum.isEmpty, !gestureIsOurs {
            keepsGesture = false
        }
        // Decided by the gesture's first move, then held through its momentum, so a swipe never jumps between the two.
        if keepsGesture == nil, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            keepsGesture = keeps(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
        }
        route(event, keep: keepsGesture ?? false)
        if momentum.contains(.ended) || momentum.contains(.cancelled) || phase.contains(.cancelled) {
            keepsGesture = nil
            gestureIsOurs = false
        }
    }

    private func route(_ event: NSEvent, keep: Bool) {
        if keep { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }

    /// Whether a move by (`dx`, `dy`), as the wheel reports it, is this view's own.
    func keeps(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let document = documentView, dx != 0 || dy != 0 else { return false }
        let visible = contentView.bounds
        // (2026-12-22) Only a plainly sideways move (within about 27° of level) is sideways: a slanted scroll down the
        // chat is up and down, as everywhere else on the Mac.
        if abs(dx) <= Self.sidewaysBias * abs(dy) {
            guard scrollsUpAndDown else { return false }
            let room = document.frame.height - visible.height
            guard room > 1 else { return false }
            // A positive dy moves towards the top of the document.
            let fromTop = contentView.isFlipped ? visible.minY : room - visible.minY
            return dy > 0 ? fromTop > 0.5 : fromTop < room - 0.5
        }
        // Sideways it keeps the whole gesture whenever it is wider than its block, edges too (as before: a swipe past
        // the edge bounces here and never turns into a back swipe).
        return document.frame.width - visible.width > 1
    }
}

/// A fenced code block: a hairline card, the language and a Copy button on top, the code below (no wrapping; it
/// scrolls sideways), coloured lightly.
final class AgentPaneCodeBlockView: FlippedDrawnView {
    let languageLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 10.5, weight: .semibold), swatch: .inkSecondary,
                                               selectable: false)
    let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let scroll = AgentPaneInnerScrollView()
    private let codeView = AgentPaneTextBlockView()
    private(set) var code = ""
    private var language = ""
    private var codeSize: NSSize = .zero
    /// The code's size (set before `show`).
    var style = AgentPaneStyle.compact
    static let headerHeight: CGFloat = 24
    static let maxHeight: CGFloat = 360

    init(index: Int) {
        super.init(frame: .zero)
        copyButton.isBordered = false
        copyButton.font = AereTheme.nsBodyFont(size: 10.5, weight: .bold)
        copyButton.contentTintColor = AereTheme.Swatch.ink.nsColor
        copyButton.target = self
        copyButton.action = #selector(copyPressed)
        copyButton.refusesFirstResponder = true
        ScribbleLabels.identify(copyButton, "aere.agentPane.copyCode.\(index)", label: "Copy code")
        codeView.textContainer?.widthTracksTextView = false
        codeView.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        codeView.isHorizontallyResizable = true
        scroll.documentView = codeView
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none
        [languageLabel, copyButton, scroll].forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Code")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(code: String, language: String) {
        guard code != self.code || language != self.language else { return }
        let previous = self.code
        let sameLanguage = language == self.language
        self.code = code
        self.language = language
        languageLabel.stringValue = language.isEmpty ? "code" : language
        // (Perf) Code streaming into the block: only its last line and what came after it are coloured and laid out
        // again (the result equals colouring the whole block).
        if sameLanguage, let restart = AgentPaneSyntax.restartOffset(old: previous, new: code),
           let storage = codeView.textStorage, storage.length == previous.utf16.count, restart <= storage.length {
            let tail = AgentPaneSyntax.highlight((code as NSString).substring(from: restart), language: language, font: style.codeFont)
            codeView.replaceTail(from: restart, with: tail)
        } else {
            let text = AgentPaneSyntax.highlight(code, language: language, font: style.codeFont)
            codeView.show(text)
        }
        if let container = codeView.textContainer, let layout = codeView.layoutManager {
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            codeSize = NSSize(width: ceil(used.width) + 4, height: ceil(used.height))
        }
        setAccessibilityValue(code)
        needsLayout = true
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        min(Self.maxHeight, Self.headerHeight + codeSize.height + 18)
    }

    override func layout() {
        super.layout()
        languageLabel.frame = NSRect(x: 10, y: 5, width: bounds.width - 70, height: 14)
        copyButton.frame = NSRect(x: bounds.width - 54, y: 2, width: 46, height: 20)
        let body = NSRect(x: 10, y: Self.headerHeight + 8, width: bounds.width - 20, height: bounds.height - Self.headerHeight - 14)
        scroll.frame = body
        codeView.frame = NSRect(x: 0, y: 0, width: max(body.width, codeSize.width), height: max(body.height, codeSize.height))
        needsDisplay = true
    }

    /// Where Copy and /copy put text. (Second review) In a test host it's this test session's own board from the
    /// start, so no test can write the real clipboard; tests may swap in another.
    static var pasteboard: NSPasteboard = {
        guard AereLaunchOptions.current.isXCTestHost || AereLaunchOptions.current.isUITesting else { return .general }
        let name = "\(AereBuildIdentity.current.testNamePrefix).test-agent-copy.\(AereLaunchOptions.current.storageID)"
        return NSPasteboard(name: NSPasteboard.Name(name))
    }()

    @objc private func copyPressed() {
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(code, forType: .string)
        copyButton.title = "Copied"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.copyButton.title = "Copy" }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let seed = AereTheme.seed(for: "pane.code.\(code.prefix(16))")
        ScribbleCardPainter.drawCard(ctx, rect: bounds.insetBy(dx: 1, dy: 1).offsetBy(dx: -1, dy: -1), seed: seed, dark: dark,
                                     radius: 9, offset: 2.5, face: .paper, lineWidth: AereTheme.hairline, wobble: 0.35, anchored: true)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 6, y: Self.headerHeight))
        ctx.addLine(to: CGPoint(x: bounds.width - 8, y: Self.headerHeight))
        ctx.strokePath()
    }
}

/// A Markdown table: header in bold on a faint band, hairline rules, cells wrap; wide tables scroll sideways.
final class AgentPaneTableBlockView: FlippedDrawnView {
    private let scroll = AgentPaneInnerScrollView()
    private let grid = FlippedView()
    private let moreLeft = AgentPaneTableEdge(pointsRight: false)
    private let moreRight = AgentPaneTableEdge(pointsRight: true)
    /// Which sides have more columns to scroll to (tests).
    var hiddenColumnsForTests: (left: Bool, right: Bool) { (!moreLeft.isHidden, !moreRight.isHidden) }
    private var cells: [[NSTextField]] = []
    private var header: [String] = []
    private var rows: [[String]] = []
    private var alignments: [NSTextAlignment] = []
    private var columnWidths: [CGFloat] = []
    private var rowHeights: [CGFloat] = []
    private var measuredWidth: CGFloat = -1
    static let cellPadding: CGFloat = 8
    /// The words' size (set before `show`).
    var style = AgentPaneStyle.compact

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scroll.documentView = grid
        scroll.scrollsUpAndDown = false
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none
        addSubview(scroll)
        for edge in [moreLeft, moreRight] {
            edge.isHidden = true
            addSubview(edge)
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(header: [String], rows: [[String]], alignments: [NSTextAlignment]) {
        guard header != self.header || rows != self.rows || alignments != self.alignments else { return }
        self.header = header
        self.rows = rows
        self.alignments = alignments
        cells.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        cells = ([header] + rows).enumerated().map { r, row in
            row.enumerated().map { c, text in
                let font = AereTheme.nsBodyFont(size: style.tableSize, weight: r == 0 ? .bold : .regular)
                let field = NSTextField(labelWithAttributedString: AgentPaneMarkdownStyle.inline(text, font: font, style: style))
                field.lineBreakMode = .byWordWrapping
                field.maximumNumberOfLines = 0
                field.cell?.wraps = true
                field.alignment = c < alignments.count ? alignments[c] : .left
                field.isSelectable = true
                grid.addSubview(field)
                return field
            }
        }
        setAccessibilityValue(([header] + rows).map { $0.joined(separator: " | ") }.joined(separator: "\n"))
        measuredWidth = -1
        columnNeeds = nil
        needsLayout = true
    }

    /// A label draws its text this much inside its frame, left and right together.
    private static let labelInset: CGFloat = 4
    /// A column asks for at most this much by itself (a longer word, such as a web address, may break).
    private static let widestColumn: CGFloat = 260
    /// What each column wants: all of its text on one line, and the least that keeps every word whole. Measured once
    /// per content, not per width.
    private var columnNeeds: [(natural: CGFloat, least: CGFloat)]?
    private struct CellText: Hashable { var text: String; var isHeader: Bool }
    /// What each cell of the last measured content asked for.
    private var measuredCells: [CellText: (natural: CGFloat, least: CGFloat)] = [:]
    /// Cells measured so far (tests: a streamed row doesn't measure the others again).
    private(set) var cellsMeasuredForTests = 0
    /// The columns as laid out (tests).
    var columnWidthsForTests: [CGFloat] { columnWidths }

    /// The widest piece of `text` that a line can't be broken inside (a word; one character in Chinese or Japanese).
    static func longestWordWidth(_ text: NSAttributedString) -> CGFloat {
        let string = text.string as NSString
        guard string.length > 0, let pieces = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: string.length),
                                                                      kCFStringTokenizerUnitLineBreak, nil) else { return 0 }
        var widest: CGFloat = 0
        while !CFStringTokenizerAdvanceToNextToken(pieces).isEmpty {
            let piece = CFStringTokenizerGetCurrentTokenRange(pieces)
            var range = NSRange(location: piece.location, length: piece.length)
            // The space after a word hangs past the line's end.
            while range.length > 0, let last = Unicode.Scalar(string.character(at: NSMaxRange(range) - 1)),
                  CharacterSet.whitespacesAndNewlines.contains(last) { range.length -= 1 }
            if range.length > 0 { widest = max(widest, text.attributedSubstring(from: range).size().width) }
        }
        return ceil(widest)
    }

    private func needs(columns: Int) -> [(natural: CGFloat, least: CGFloat)] {
        if let columnNeeds { return columnNeeds }
        let around = Self.cellPadding * 2 + Self.labelInset
        var needs = Array(repeating: (natural: CGFloat(40), least: CGFloat(40)), count: columns)
        // While an answer streams in, the table changes with every piece but nearly all its cells stay: only new text
        // is measured.
        var measured: [CellText: (natural: CGFloat, least: CGFloat)] = [:]
        for (r, row) in ([header] + rows).enumerated() where r < cells.count {
            for (c, source) in row.enumerated() where c < columns && c < cells[r].count {
                let key = CellText(text: source, isHeader: r == 0)
                let cell: (natural: CGFloat, least: CGFloat)
                if let known = measured[key] ?? measuredCells[key] {
                    cell = known
                } else {
                    let text = cells[r][c].attributedStringValue
                    cell = (natural: min(Self.widestColumn, ceil(text.size().width) + around),
                            least: min(Self.widestColumn, Self.longestWordWidth(text) + around))
                    cellsMeasuredForTests += 1
                }
                measured[key] = cell
                needs[c].natural = max(needs[c].natural, cell.natural)
                needs[c].least = max(needs[c].least, cell.least)
            }
        }
        measuredCells = measured
        // Text that wraps isn't squeezed below 70 pt, even when its words are short.
        needs = needs.map { (natural: max($0.natural, $0.least), least: max($0.least, min($0.natural, 70))) }
        columnNeeds = needs
        return needs
    }

    private func measure(_ width: CGFloat) {
        guard abs(width - measuredWidth) > 0.5 else { return }
        measuredWidth = width
        let columns = header.count
        guard columns > 0 else { columnWidths = []; rowHeights = []; return }
        let pad = Self.cellPadding * 2
        let needs = needs(columns: columns)
        let total = needs.reduce(0) { $0 + $1.natural }
        let least = needs.reduce(0) { $0 + $1.least }
        if total < width {
            // Spread the spare room so the table fills the answer's width.
            let extra = (width - total) / CGFloat(columns)
            columnWidths = needs.map { $0.natural + extra }
        } else {
            // Every column keeps its longest word whole, and the room left goes to the columns with more text to show.
            // When even that doesn't fit, the table scrolls sideways.
            let share = total > least ? max(0, width - least) / (total - least) : 0
            columnWidths = needs.map { $0.least + ($0.natural - $0.least) * share }
        }
        rowHeights = cells.map { row in
            row.enumerated().reduce(CGFloat(18)) { best, pair in
                let (c, field) = pair
                let w = (c < columnWidths.count ? columnWidths[c] : 80) - pad
                let h = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 10_000)).height ?? 16
                return max(best, ceil(h))
            } + 10
        }
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        measure(width)
        let scrollerRoom: CGFloat = columnWidths.reduce(0, +) > width + 1 ? 12 : 0
        return rowHeights.reduce(0, +) + 2 + scrollerRoom
    }

    override func layout() {
        super.layout()
        measure(bounds.width)
        scroll.frame = bounds
        var y: CGFloat = 1
        for (r, row) in cells.enumerated() {
            var x: CGFloat = 0
            let h = r < rowHeights.count ? rowHeights[r] : 20
            for (c, field) in row.enumerated() where c < columnWidths.count {
                field.frame = NSRect(x: x + Self.cellPadding, y: y + 5, width: columnWidths[c] - 2 * Self.cellPadding, height: h - 10)
                x += columnWidths[c]
            }
            y += h
        }
        grid.frame = NSRect(x: 0, y: 0, width: max(bounds.width, columnWidths.reduce(0, +)), height: y + 1)
        let edge = AgentPaneTableEdge.width
        for (hint, x) in [(moreLeft, 0), (moreRight, bounds.width - edge)] {
            hint.headerHeight = rowHeights.first ?? 0
            hint.frame = NSRect(x: x, y: 2, width: edge, height: max(0, y - 3))
        }
        scrolled()
        needsDisplay = true
        grid.needsDisplay = true
    }

    /// The scroll bar only shows while scrolling, so a table cut between two columns looked whole: its edge says there's more.
    @objc private func scrolled() {
        // The width is the table's own: the clip view still has its old one until the scroll view lays itself out.
        let x = scroll.contentView.bounds.minX
        moreLeft.isHidden = x <= 1
        moreRight.isHidden = x + bounds.width >= grid.frame.width - 1
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !rowHeights.isEmpty else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let width = min(bounds.width, columnWidths.reduce(0, +))
        // Header band.
        ctx.setFillColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark).copy(alpha: 0.28)!)
        ctx.fill(CGRect(x: 0, y: 1, width: width, height: rowHeights[0]))
        // Rules: ink above and below, faint between rows.
        var y: CGFloat = 1
        for (r, h) in rowHeights.enumerated() {
            if r > 0 {
                ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
                ctx.setLineWidth(1)
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: width, y: y))
                ctx.strokePath()
            }
            y += h
        }
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.4)
        ctx.move(to: CGPoint(x: 0, y: 1))
        ctx.addLine(to: CGPoint(x: width, y: 1))
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: width, y: y))
        ctx.strokePath()
    }
}

/// The edge of a table that has more columns that way: its cells fade into the paper under a small arrow. Never takes a click.
final class AgentPaneTableEdge: FlippedDrawnView {
    static let width: CGFloat = 26
    private let pointsRight: Bool
    var headerHeight: CGFloat = 0 { didSet { if headerHeight != oldValue { needsDisplay = true } } }

    init(pointsRight: Bool) {
        self.pointsRight = pointsRight
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        let paper = AereTheme.Swatch.paper.cgColor(dark: dark)
        if let clear = paper.copy(alpha: 0),
           let fade = CGGradient(colorsSpace: nil, colors: (pointsRight ? [clear, paper] : [paper, clear]) as CFArray, locations: pointsRight ? [0, 0.7] : [0.3, 1]) {
            ctx.drawLinearGradient(fade, start: .zero, end: CGPoint(x: bounds.width, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        let tip = CGPoint(x: pointsRight ? bounds.width - 4 : 4, y: headerHeight / 2 - 1)
        let back: CGFloat = pointsRight ? -5 : 5
        ctx.setStrokeColor(AereTheme.Swatch.ink.cgColor(dark: dark))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: tip.x + back, y: tip.y - 5))
        ctx.addLine(to: tip)
        ctx.addLine(to: CGPoint(x: tip.x + back, y: tip.y + 5))
        ctx.strokePath()
    }
}

/// A `---` rule: a short dashed line.
final class AgentPaneRuleView: FlippedDrawnView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = AereTheme.Swatch.isDark(effectiveAppearance)
        ctx.setStrokeColor(AereTheme.Swatch.inkFaint.cgColor(dark: dark))
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.move(to: CGPoint(x: 0, y: bounds.midY))
        ctx.addLine(to: CGPoint(x: bounds.width, y: bounds.midY))
        ctx.strokePath()
    }
}

/// An answer's blocks, top to bottom. `show(_:)` reparses and updates only the views whose blocks changed.
final class AgentPaneMarkdownView: FlippedView {
    private enum Segment: Equatable {
        case text([AgentPaneMarkdownBlock])
        case code(language: String, text: String)
        case table(header: [String], rows: [[String]], alignments: [NSTextAlignment])
        case rule
    }

    private var segments: [Segment] = []
    private var views: [NSView] = []
    private var heights: [CGFloat] = []
    private var measuredWidth: CGFloat = -1
    private(set) var source = ""
    /// (Perf, n6) Keeps the blocks of the text before the last change (`show(_:)`).
    private(set) var parser = AgentPaneMarkdownParser.Incremental()
    var onOpenLink: ((URL) -> Void)?
    /// (2026-12-16) Where the answer was written: its threads and pull requests are drawn as live links. Nil: as written.
    var linkContext: AgentPaneLinkContext? {
        didSet {
            guard linkContext != oldValue else { return }
            AgentPaneInlineLinks.watch(oldValue?.projectID, -1)
            AgentPaneInlineLinks.watch(linkContext?.projectID, 1)
            for case let text as AgentPaneTextBlockView in views { text.linkContext = linkContext }
            watchLinks()
            if !source.isEmpty { redrawLinks() }
        }
    }
    /// (2026-12-16) The answer is still streaming: GitHub is asked about its PRs once it ends.
    var isStreaming = false {
        didSet {
            guard isStreaming != oldValue else { return }
            for case let text as AgentPaneTextBlockView in views { text.isStreaming = isStreaming }
            if !isStreaming, linkContext != nil, !source.isEmpty { redrawLinks() }
        }
    }
    /// (2026-12-22) How the answer is drawn; a change draws it all again.
    var style = AgentPaneStyle.compact {
        didSet {
            // (Only the person's bubbles wear the project's colour.)
            guard style.kind != oldValue.kind, !views.isEmpty else { return }
            let shown = segments
            views.forEach { $0.removeFromSuperview() }
            views = []
            heights = []
            segments = []
            let fades = fadesNewText
            fadesNewText = false
            apply(shown)
            fadesNewText = fades
        }
    }
    /// What is drawn was read as an answer with more to come.
    private var drawnUnfinished = false
    /// (2026-12-16) The links were drawn again and the height may have changed (the row measures itself again).
    var onRedrawn: (() -> Void)?
    private var linkObserver: NSObjectProtocol?
    /// Space between blocks.
    private var gap: CGFloat { style.blockGap }
    /// Views made so far (tests: a streamed chunk doesn't rebuild earlier blocks).
    private(set) var viewsMade = 0

    /// (2026-12-16, smooth streaming) New words in text blocks fade in (the answer is streaming).
    var fadesNewText = false

    func show(_ markdown: String) {
        // The end of the stream can change how the same text is read (`AgentPaneMarkdownParser.parse`, `finished`).
        guard markdown != source || (drawnUnfinished && !isStreaming) else { return }
        source = markdown
        drawnUnfinished = isStreaming
        // (Perf, n6) A streaming answer grows by a few words a frame: only its end is parsed again.
        let blocks = isStreaming ? parser.parse(markdown) : AgentPaneMarkdownParser.parse(markdown)
        var next: [Segment] = []
        var run: [AgentPaneMarkdownBlock] = []
        for block in blocks {
            if block.isText { run.append(block); continue }
            if !run.isEmpty { next.append(.text(run)); run = [] }
            switch block {
            case .code(let language, let text): next.append(.code(language: language, text: text))
            case .table(let header, let rows, let alignments): next.append(.table(header: header, rows: rows, alignments: alignments))
            case .rule: next.append(.rule)
            default: break
            }
        }
        if !run.isEmpty { next.append(.text(run)) }
        apply(next)
    }

    private static func sameKind(_ a: Segment, _ b: Segment) -> Bool {
        switch (a, b) {
        case (.text, .text), (.code, .code), (.table, .table), (.rule, .rule): return true
        default: return false
        }
    }

    private func apply(_ next: [Segment]) {
        for (i, segment) in next.enumerated() {
            if i < segments.count, segments[i] == segment { continue }
            if i < views.count, Self.sameKind(segments[i], segment) {
                update(views[i], with: segment)
            } else {
                let view = make(segment, index: i)
                if i < views.count {
                    views[i].removeFromSuperview()
                    views[i] = view
                } else {
                    views.append(view)
                    heights.append(0)
                }
                addSubview(view)
                update(view, with: segment)
            }
            heights[i] = -1
        }
        while views.count > next.count {
            views.removeLast().removeFromSuperview()
            heights.removeLast()
        }
        segments = next
        needsLayout = true
    }

    private func make(_ segment: Segment, index: Int) -> NSView {
        viewsMade += 1
        switch segment {
        case .text:
            let view = AgentPaneTextBlockView()
            view.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
            view.style = style
            view.linkContext = linkContext
            view.isStreaming = isStreaming
            return view
        case .code:
            let view = AgentPaneCodeBlockView(index: index)
            view.style = style
            return view
        case .table:
            let view = AgentPaneTableBlockView(frame: .zero)
            view.style = style
            return view
        case .rule: return AgentPaneRuleView(frame: .zero)
        }
    }

    private func update(_ view: NSView, with segment: Segment) {
        switch segment {
        case .text(let blocks):
            let text = view as? AgentPaneTextBlockView
            text?.fadesNewText = fadesNewText
            text?.show(blocks: blocks)
        case .code(let language, let text): (view as? AgentPaneCodeBlockView)?.show(code: text, language: language)
        case .table(let header, let rows, let alignments):
            (view as? AgentPaneTableBlockView)?.show(header: header, rows: rows, alignments: alignments)
        case .rule: break
        }
    }

    private func height(of index: Int, width: CGFloat) -> CGFloat {
        if heights[index] >= 0 { return heights[index] }
        let view = views[index]
        let h: CGFloat
        switch view {
        case let text as AgentPaneTextBlockView: h = text.height(forWidth: width)
        case let code as AgentPaneCodeBlockView: h = code.height(forWidth: width)
        case let table as AgentPaneTableBlockView: h = table.height(forWidth: width)
        default: h = 12
        }
        heights[index] = h
        return h
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if abs(width - measuredWidth) > 0.5 {
            measuredWidth = width
            heights = heights.map { _ in -1 }
        }
        var total: CGFloat = 0
        for index in views.indices {
            total += height(of: index, width: width)
            if index < views.count - 1 { total += gap }
        }
        return ceil(total)
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        _ = height(forWidth: width)
        var y: CGFloat = 0
        for (index, view) in views.enumerated() {
            let h = height(of: index, width: width)
            let frame = NSRect(x: 0, y: y, width: width, height: h)
            if view.frame != frame { view.frame = frame }
            y += h + gap
        }
    }

    // MARK: Live links (2026-12-16)

    private func watchLinks() {
        if linkContext == nil {
            if let linkObserver { NotificationCenter.default.removeObserver(linkObserver) }
            linkObserver = nil
            return
        }
        guard linkObserver == nil else { return }
        linkObserver = NotificationCenter.default.addObserver(forName: AgentPaneInlineLinks.didChangeNotification, object: nil,
                                                              queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redrawLinks() }
        }
    }

    isolated deinit {
        if let linkObserver { NotificationCenter.default.removeObserver(linkObserver) }
        AgentPaneInlineLinks.watch(linkContext?.projectID, -1)
    }

    /// Draws the text blocks' links again; measures again and tells the row only when any changed.
    private func redrawLinks() {
        var changed = false
        for (index, view) in views.enumerated() {
            guard let text = view as? AgentPaneTextBlockView, text.redrawLinks() else { continue }
            heights[index] = -1
            changed = true
        }
        guard changed else { return }
        needsLayout = true
        onRedrawn?()
    }

    /// All the text, for accessibility and tests.
    var plainText: String { source }

    /// The block views, top to bottom (tests).
    var blockViews: [NSView] { views }

    /// What is drawn, as text (tests): each text block's characters and each code block's code, a blank line apart.
    var renderedText: String {
        views.compactMap { view -> String? in
            switch view {
            case let text as AgentPaneTextBlockView: return text.string
            case let code as AgentPaneCodeBlockView: return code.code
            default: return nil
            }
        }.joined(separator: "\n\n")
    }
}
