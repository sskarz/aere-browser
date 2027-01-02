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
//  Safety: the text is the agent's (untrusted). It is drawn as text only: no HTML. Links open only for http(s) and mailto,
//  in a new tab of this window, after the person clicks them. A file's link is never opened: it shows an artifact in Aere, or
//  the file in Finder (`AgentPaneController.showFile`). The pictures, videos and sounds it names (`![words](address)`)
//  are drawn by `AgentPaneMediaView`; which of them load, `AgentPaneMediaDesk` decides (docs/features/chat-media.md).
//

import AppKit
import Foundation
import QuartzCore

// MARK: - Inline text → attributed string

@MainActor
enum AgentPaneMarkdownStyle {
    static var bodyFont: NSFont { AgentPaneStyle.side.bodyFont }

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
                       style: AgentPaneStyle = .side) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false,
                                                              interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: escapingHTML(AgentPaneMarkdownAddress.spelledOut(text)), options: options) else {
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
                runFont = NSFont.monospacedSystemFont(ofSize: font.pointSize - style.sized(1.5), weight: traits.contains(.bold) ? .semibold : .regular)
                attributes[.backgroundColor] = AereTheme.Swatch.inkFaint.nsColor.withAlphaComponent(0.35)
                attributes[AgentPaneInlineLinks.codeKey] = true
            }
            if !traits.isEmpty {
                let descriptor = runFont.fontDescriptor.withSymbolicTraits(runFont.fontDescriptor.symbolicTraits.union(traits))
                runFont = NSFont(descriptor: descriptor, size: runFont.pointSize) ?? runFont
            }
            if traits.contains(.italic), !runFont.fontDescriptor.symbolicTraits.contains(.italic) {
                attributes[.obliqueness] = 0.2
            }
            if intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = AereTheme.Swatch.inkSecondary.nsColor
            }
            if let url = run.link, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                attributes[.link] = url
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attributes[.underlineColor] = AereTheme.Swatch.inkFaint.nsColor
                attributes[.toolTip] = url.absoluteString
            } else if !intent.contains(.code), let url = run.link, let thread = AereInlineRefs.threadID(inLink: url) {
                // (2026-12-16) "[Fix export](thread:t3)": drawn as the thread's link when its project has a t3
                // (`AgentPaneInlineLinks.decorate`), else as plain words (never inside inline code).
                attributes[AgentPaneInlineLinks.threadRefKey] = thread
            } else if !intent.contains(.code), let url = run.link, let artifact = AereInlineRefs.artifactID(inLink: url) {
                // "[Title](artifact:a23)": drawn as the artifact's link when this chat's scope has an a23
                // (`AgentPaneInlineLinks.decorate`), else as plain words (never inside inline code).
                attributes[AgentPaneInlineLinks.artifactRefKey] = artifact
            } else if let url = run.link, let path = AereInlineRefs.filePath(inLink: url) {
                // A file: a link where the chat works on this Mac (`AgentPaneInlineLinks.decorate`), else plain words.
                attributes[AgentPaneInlineLinks.fileRefKey] = path
            }
            attributes[.font] = runFont
            out.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return out
    }

    /// `<` outside code spans becomes `\<`, so HTML-looking text (`<script>`, `<b>`) shows as typed, never as markup. A web address
    /// in such brackets (`<https://example.com>`) is a link without them.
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
            if c == "<", openTicks == 0 {
                if let end = webAddress(text, at: index) {
                    out += text[index..<end]
                    index = end
                    continue
                }
                out += "\\<"
            } else { out.append(c) }
            index = text.index(after: index)
        }
        return out
    }

    /// The place after the ">" of the web address whose "<" stands at `start`.
    private static func webAddress(_ text: String, at start: String.Index) -> String.Index? {
        let rest = text[text.index(after: start)...], scheme = rest.prefix(8).lowercased()
        guard scheme.hasPrefix("https://") || scheme.hasPrefix("http://"),
              let end = rest.firstIndex(where: { $0 == ">" || $0 == "<" || $0.isWhitespace }), rest[end] == ">" else { return nil }
        return rest.index(after: end)
    }

    /// What `text(_:)` puts down for `block` alone, without the line break it adds before it when text came first; nil
    /// when it puts down nothing at all, not even that break (a code block, table, rule or an empty list). Joining the
    /// pieces with "\n" the way `text(_:)` does gives exactly `text(blocks)` (`AgentPaneTextBlockView.show(blocks:)`).
    static func piece(_ block: AgentPaneMarkdownBlock, style: AgentPaneStyle = .side) -> NSAttributedString? {
        switch block {
        case .code, .table, .rule: return nil
        case .list(let items) where items.isEmpty: return nil
        default: return text([block], style: style)
        }
    }

    /// Consecutive text blocks as one attributed string (one text view: selection runs across them).
    static func text(_ blocks: [AgentPaneMarkdownBlock], style: AgentPaneStyle = .side) -> NSAttributedString {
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
                case 1: font = AereTheme.nsTitleFont(size: bodySize + style.sized(4.5), weight: .bold)
                case 2: font = AereTheme.nsBodyFont(size: bodySize + style.sized(1.5), weight: .bold)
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
                    .font: AereTheme.nsTitleFont(size: style.sized(17), weight: .bold), .foregroundColor: AereTheme.Swatch.accent.nsColor,
                ])
                line.append(inline(text, font: NSFont(descriptor: bodyFont.fontDescriptor.withSymbolicTraits(.italic), size: bodySize) ?? bodyFont,
                                   color: .inkSecondary, style: style))
                line.addAttribute(.paragraphStyle, value: paragraphStyle(style, head: style.room(14), first: 0, tab: style.room(14)),
                                  range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .list(let items):
                // Room for the widest number: past its tab stop, "100." would stand alone on a line.
                let numberFont = AereTheme.nsBodyFont(size: bodySize, weight: .semibold)
                let digits = items.map { $0.number?.count ?? 0 }.max() ?? 0
                let usual = style.room(26)
                let numberWidth = digits < 3 ? usual : max(usual, ceil((String(repeating: "0", count: digits - 1) + "." as NSString)
                    .size(withAttributes: [.font: numberFont]).width) + 6)
                for (i, item) in items.enumerated() {
                    newline()
                    let indent = CGFloat(item.depth) * style.room(16)
                    let marker: String
                    if let checked = item.checked { marker = checked ? "☑" : "☐" }
                    else if let number = item.number { marker = number }
                    else { marker = item.depth == 0 ? "•" : "◦" }
                    let markerWidth: CGFloat = item.number != nil ? numberWidth : style.room(20)
                    let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                        .font: item.number != nil ? numberFont : bodyFont,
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

    /// Renders full Markdown (headings, paragraphs, lists, quotes, fenced code, tables, rules) as one `NSAttributedString`
    /// for compact surfaces (`NSTextField` / preview sheets / handoff details) that don't host a full `AgentPaneMarkdownView`.
    static func attributed(_ markdown: String, fontSize: CGFloat, color: AereTheme.Swatch = .ink,
                           style: AgentPaneStyle = .side, showsAll: Bool = false) -> NSAttributedString {
        let blocks = AgentPaneMarkdownParser.parse(markdown, showsAll: showsAll)
        let out = NSMutableAttributedString()
        let bodyFont = AereTheme.nsBodyFont(size: fontSize)
        let monoFont = NSFont.monospacedSystemFont(ofSize: max(10.5, fontSize - 1), weight: .regular)
        let lineSpacing = max(2, fontSize * 0.22)
        let paraSpacing = max(4, fontSize * 0.45)

        func paraStyle(spacing: CGFloat = paraSpacing, head: CGFloat = 0, first: CGFloat? = nil, tab: CGFloat? = nil) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = lineSpacing
            p.paragraphSpacing = spacing
            p.headIndent = head
            p.firstLineHeadIndent = first ?? head
            if let tab { p.tabStops = [NSTextTab(textAlignment: .left, location: tab)] }
            p.lineBreakMode = .byWordWrapping
            return p
        }

        func newline() {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
        }

        for block in blocks {
            switch block {
            case .heading(let level, let text):
                newline()
                let size = level == 1 ? fontSize + 2 : level == 2 ? fontSize + 1 : fontSize
                let line = inline(text, font: AereTheme.nsBodyFont(size: size, weight: .bold), color: color, style: style)
                line.addAttribute(.paragraphStyle, value: paraStyle(spacing: paraSpacing * 0.7), range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .paragraph(let text):
                newline()
                let line = inline(text, font: bodyFont, color: color, style: style)
                line.addAttribute(.paragraphStyle, value: paraStyle(), range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .quote(let text):
                newline()
                let line = NSMutableAttributedString(string: "\u{201C} ", attributes: [
                    .font: AereTheme.nsBodyFont(size: fontSize, weight: .bold),
                    .foregroundColor: AereTheme.Swatch.accent.nsColor,
                ])
                let italicFont = NSFont(descriptor: bodyFont.fontDescriptor.withSymbolicTraits(.italic), size: fontSize) ?? bodyFont
                line.append(inline(text, font: italicFont, color: .inkSecondary, style: style))
                line.addAttribute(.paragraphStyle, value: paraStyle(head: 12, first: 0, tab: 12), range: NSRange(location: 0, length: line.length))
                out.append(line)
            case .list(let items):
                let numberFont = AereTheme.nsBodyFont(size: fontSize, weight: .semibold)
                for (index, item) in items.enumerated() {
                    newline()
                    let indent = CGFloat(item.depth) * 14
                    let marker: String
                    if let checked = item.checked { marker = checked ? "\u{2611}" : "\u{2610}" }
                    else if let number = item.number { marker = number }
                    else { marker = item.depth == 0 ? "\u{2022}" : "\u{25E6}" }
                    let markerWidth: CGFloat = item.number != nil ? 22 : 16
                    let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                        .font: item.number != nil ? numberFont : bodyFont,
                        .foregroundColor: color.nsColor,
                    ])
                    let itemBody = inline(item.text, font: bodyFont, color: item.checked == true ? .inkSecondary : color, style: style)
                    if item.checked == true {
                        itemBody.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                              range: NSRange(location: 0, length: itemBody.length))
                    }
                    line.append(itemBody)
                    let isLast = index == items.count - 1
                    line.addAttribute(.paragraphStyle,
                                      value: paraStyle(spacing: isLast ? paraSpacing : max(2, paraSpacing * 0.4),
                                                       head: indent + markerWidth, first: indent, tab: indent + markerWidth),
                                      range: NSRange(location: 0, length: line.length))
                    out.append(line)
                }
            case .code(_, let text):
                newline()
                let code = NSMutableAttributedString(string: text, attributes: [
                    .font: monoFont,
                    .foregroundColor: color.nsColor,
                    .backgroundColor: AereTheme.Swatch.inkFaint.nsColor.withAlphaComponent(0.28),
                    .paragraphStyle: paraStyle(head: 8, first: 8),
                ])
                out.append(code)
            case .table(let header, let rows, _):
                let headerFont = AereTheme.nsBodyFont(size: fontSize, weight: .semibold)
                let sep = NSAttributedString(string: "  \u{00B7}  ", attributes: [.font: bodyFont, .foregroundColor: AereTheme.Swatch.inkFaint.nsColor])
                if !header.isEmpty {
                    newline()
                    let rowLine = NSMutableAttributedString()
                    for (i, cell) in header.enumerated() {
                        if i > 0 { rowLine.append(sep) }
                        rowLine.append(inline(cell, font: headerFont, color: color, style: style))
                    }
                    rowLine.addAttribute(.paragraphStyle, value: paraStyle(spacing: max(2, paraSpacing * 0.4)), range: NSRange(location: 0, length: rowLine.length))
                    out.append(rowLine)
                }
                for (rIndex, row) in rows.enumerated() {
                    newline()
                    let rowLine = NSMutableAttributedString()
                    for (i, cell) in row.enumerated() {
                        if i > 0 { rowLine.append(sep) }
                        rowLine.append(inline(cell, font: bodyFont, color: color, style: style))
                    }
                    let isLast = rIndex == rows.count - 1
                    rowLine.addAttribute(.paragraphStyle, value: paraStyle(spacing: isLast ? paraSpacing : max(2, paraSpacing * 0.4)), range: NSRange(location: 0, length: rowLine.length))
                    out.append(rowLine)
                }
            case .rule:
                newline()
                out.append(NSAttributedString(string: "\u{2500}\u{2500}\u{2500}", attributes: [
                    .font: bodyFont,
                    .foregroundColor: AereTheme.Swatch.inkFaint.nsColor,
                    .paragraphStyle: paraStyle(),
                ]))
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

    /// Blocks of words, not code: "for" and "in" are no keywords there. (No language named: as GitHub, plain.)
    static let plainLanguages: Set<String> = ["", "text", "txt", "plaintext", "plain", "markdown", "md", "mdx", "output", "log"]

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

    static func highlight(_ code: String, language: String, font: NSFont = AgentPaneStyle.side.codeFont) -> NSAttributedString {
        let out = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: AereTheme.Swatch.ink.nsColor])
        // Very long blocks keep plain ink (colouring is a nicety, never a stall).
        guard code.utf16.count <= maxColouredLength, !plainLanguages.contains(language.lowercased()) else { return out }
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

/// Shades inline code and soft-tinted thread mentions behind their words only, with the same height on every line. By itself the
/// shade of code or a mention that wraps runs on to the end of the line, and wherever its paragraph goes on below it takes in the
/// space between the two lines.
@MainActor
final class AgentPaneLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        guard let storage = textStorage, let container = textContainers.first, NSMaxRange(charRange) <= storage.length, charRange.length > 0,
              storage.attribute(AgentPaneInlineLinks.codeKey, at: charRange.location, effectiveRange: nil) != nil
                || storage.attribute(AgentPaneInlineLinks.threadMentionKey, at: charRange.location, effectiveRange: nil) != nil,
              // The person's selection keeps its own shape.
              !(firstTextView?.selectedRanges.contains { NSIntersectionRange($0.rangeValue, charRange) == charRange } ?? false) else {
            return super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
        }
        let boxes = (0..<rectCount).flatMap { codeBoxes(in: rectArray[$0], storage: storage, container: container) }
        boxes.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress, !buffer.isEmpty else { return }
            super.fillBackgroundRectArray(start, count: buffer.count, forCharacterRange: charRange, color: color)
        }
    }

    /// `rect` as one box for each line it lies on (whole lines in the middle of long code can come as a single rect).
    private func codeBoxes(in rect: NSRect, storage: NSTextStorage, container: NSTextContainer) -> [NSRect] {
        guard rect.height > 0 else { return [] }
        let origin = firstTextView?.textContainerOrigin ?? .zero
        var boxes: [NSRect] = []
        var glyph = glyphIndex(for: NSPoint(x: rect.minX - origin.x, y: rect.minY - origin.y + 1), in: container)
        while glyph < numberOfGlyphs {
            var line = NSRange(location: 0, length: 0)
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &line).offsetBy(dx: origin.x, dy: origin.y)
            guard line.length > 0, used.minY < rect.maxY - 1 else { break }
            let characters = characterRange(forGlyphRange: line, actualGlyphRange: nil)
            // The used part of a line ends with the space to the next one, also where a paragraph ends. Only the text's last line has none.
            var spacing: CGFloat = 0
            if NSMaxRange(characters) < storage.length {
                spacing = (storage.attribute(.paragraphStyle, at: characters.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            }
            // (In a list the next line starts at the item's words, not at the list's edge.)
            let left = max(rect.minX, used.minX), right = min(rect.maxX, used.maxX)
            let top = max(rect.minY, used.minY), bottom = min(rect.maxY, used.maxY - spacing)
            if right > left, bottom > top { boxes.append(NSRect(x: left, y: top, width: right - left, height: bottom - top)) }
            glyph = NSMaxRange(line)
        }
        return boxes
    }
}

/// Selectable, non-editable rich text; links open in a new tab (`onOpenLink`).
final class AgentPaneTextBlockView: NSTextView, NSTextViewDelegate {
    var onOpenLink: ((URL) -> Void)?
    /// (2026-12-16) Threads and pull requests in the text are drawn as live links (`AgentPaneInlineLinks`); nil: as
    /// written.
    var linkContext: AgentPaneLinkContext?
    /// (2026-12-16) While the answer streams, GitHub isn't asked about the PRs in it (a number may still be growing).
    var isStreaming = false
    /// How the blocks are drawn (set before `show(blocks:)`).
    var style = AgentPaneStyle.side

    init() {
        let storage = NSTextStorage()
        let layout = AgentPaneLayoutManager()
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

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard stillSelecting else { return }
        // (While the pointer selects, nobody else hears that it moves. Code is in a scroll view of its own.)
        var view = superview
        while let now = view, !(now is AgentPaneTranscriptView) { view = now.superview }
        (view as? AgentPaneTranscriptView)?.onSelecting?()
    }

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
              ["http", "https", "mailto", AereInlineRefs.threadScheme, AereInlineRefs.fileScheme, AereInlineRefs.artifactScheme].contains(scheme) else { return true }
        // (2026-12-16) A thread's link only goes to the chat that drew it (it opens the thread in the project's panel). So do file and artifact links.
        if [AereInlineRefs.threadScheme, AereInlineRefs.fileScheme, AereInlineRefs.artifactScheme].contains(scheme) { onOpenLink?(url); return true }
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

/// A fenced code block: a soft field, the language and a Copy button on top, the code below (no wrapping; it
/// scrolls sideways), coloured lightly.
final class AgentPaneCodeBlockView: FlippedDrawnView {
    let languageLabel = AgentPaneRowView.label("", font: AereTheme.nsBodyFont(size: 12, weight: .medium), swatch: .inkSecondary,
                                               selectable: false)
    let copyButton = NSButton(title: "Copy", target: nil, action: nil)
    private let scroll = AgentPaneInnerScrollView()
    private let codeView = AgentPaneTextBlockView()
    private(set) var code = ""
    private var language = ""
    private var codeSize: NSSize = .zero
    /// The code's size (set before `show`).
    var style = AgentPaneStyle.side {
        didSet {
            guard style.scale != oldValue.scale else { return }
            languageLabel.font = AereTheme.nsBodyFont(size: style.sized(12), weight: .medium)
            copyButton.font = AereTheme.nsBodyFont(size: style.sized(12), weight: .medium)
        }
    }
    /// (Plan card) Set before `show`: long lines wrap, and all of it stands there without scrolling.
    var wraps = false
    private var wrapWidth: CGFloat = -1
    private var headerHeight: CGFloat { style.room(30) }
    private static let pad: CGFloat = 14
    static let maxHeight: CGFloat = 360

    init(index: Int) {
        super.init(frame: .zero)
        copyButton.isBordered = false
        copyButton.font = AereTheme.nsBodyFont(size: 12, weight: .medium)
        copyButton.contentTintColor = AereTheme.Swatch.inkSecondary.nsColor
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
        measure()
        setAccessibilityValue(code)
        needsLayout = true
    }

    private func measure() {
        guard let container = codeView.textContainer, let layout = codeView.layoutManager else { return }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        codeSize = NSSize(width: wraps ? 0 : ceil(used.width) + 4, height: ceil(used.height))
    }

    private func wrap(to width: CGFloat) {
        guard wraps, width != wrapWidth else { return }
        wrapWidth = width
        codeView.textContainer?.size = NSSize(width: max(20, width), height: .greatestFiniteMagnitude)
        measure()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        wrap(to: width - 2 * Self.pad)
        let whole = headerHeight + codeSize.height + 16
        return wraps ? whole : min(style.room(Self.maxHeight), whole)
    }

    override func layout() {
        super.layout()
        languageLabel.frame = NSRect(x: Self.pad - 2, y: style.room(8), width: max(0, bounds.width - Self.pad - style.room(62) - 8), height: style.room(16))
        copyButton.frame = NSRect(x: bounds.width - style.room(54) - 8, y: style.room(6), width: style.room(54), height: style.room(20))
        let body = NSRect(x: Self.pad, y: headerHeight + 2, width: bounds.width - 2 * Self.pad, height: bounds.height - headerHeight - 10)
        scroll.frame = body
        wrap(to: body.width)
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
        AgentPaneStyle.drawField(ctx, bounds, radius: 12, dark: AereTheme.Swatch.isDark(effectiveAppearance))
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
    var style = AgentPaneStyle.side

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
    private var widestColumn: CGFloat { style.room(260) }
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
                    cell = (natural: min(widestColumn, ceil(text.size().width) + around),
                            least: min(widestColumn, Self.longestWordWidth(text) + around))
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
        for hint in [moreLeft, moreRight] {
            hint.headerHeight = rowHeights.first ?? 0
            hint.frame = NSRect(x: 0, y: 2, width: AgentPaneTableEdge.width, height: max(0, y - 3))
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
        // A column that is whole on show keeps its first (or last) letters: the fade ends where its words start.
        var toFirst = AgentPaneTableEdge.width, toLast = AgentPaneTableEdge.width
        var line: CGFloat = 0
        for width in columnWidths {
            if line >= x - 0.5 { toFirst = min(toFirst, line - x + Self.cellPadding) }
            line += width
            if line <= x + bounds.width + 0.5 { toLast = min(toLast, x + bounds.width - line + Self.cellPadding) }
        }
        moreLeft.frame.size.width = max(AgentPaneTableEdge.least, toFirst)
        moreRight.frame.size.width = max(AgentPaneTableEdge.least, toLast)
        moreRight.frame.origin.x = bounds.width - moreRight.frame.width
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
    /// Room for the arrow.
    static let least: CGFloat = 10
    private let pointsRight: Bool
    var headerHeight: CGFloat = 0 { didSet { if headerHeight != oldValue { needsDisplay = true } } }

    init(pointsRight: Bool) {
        self.pointsRight = pointsRight
        super.init(frame: .zero)
        // The fade goes on past both of its ends: over the whole chat, where nothing cuts it off.
        clipsToBounds = true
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
        case media([AgentPaneMediaItem])
    }

    private var segments: [Segment] = []
    private var views: [NSView] = []
    private var heights: [CGFloat] = []
    private var measuredWidth: CGFloat = -1
    private(set) var source = ""
    /// (Perf, n6) Keeps the blocks of the text before the last change (`show(_:)`).
    private(set) var parser = AgentPaneMarkdownParser.Incremental()
    var onOpenLink: ((URL) -> Void)?
    /// (Plan card) Set before `show`: nothing of the text stays out of sight (`AgentPaneMarkdownParser.parse`, `showsAll`), and code
    /// wraps and has its whole height.
    var showsAll = false
    /// (Media in chats) Set before `show`: the chat's pictures.
    var mediaDesk: AgentPaneMediaDesk?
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
    var style = AgentPaneStyle.side {
        didSet {
            // (Only the person's bubbles wear the project's colour.)
            guard !style.isSameSize(as: oldValue), !views.isEmpty else { return }
            let fades = fadesNewText
            fadesNewText = false
            for (index, segment) in segments.enumerated() {
                heights[index] = -1
                switch segment {
                case .rule: break
                // (What plays in it goes on.)
                case .media: (views[index] as? AgentPaneMediaView)?.scale = style.scale
                default:
                    let view = make(segment, index: index)
                    replaceSubview(views[index], with: view)
                    views[index] = view
                    update(view, with: segment)
                }
            }
            fadesNewText = fades
            needsLayout = true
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
        let blocks = isStreaming ? parser.parse(markdown) : AgentPaneMarkdownParser.parse(markdown, showsAll: showsAll)
        var next: [Segment] = []
        var run: [AgentPaneMarkdownBlock] = []
        // (A plan to approve is shown as it was written.)
        for piece in showsAll ? blocks.map(AgentPaneMediaText.Piece.block) : AgentPaneMediaText.pieces(blocks) {
            guard case .block(let block) = piece else {
                if !run.isEmpty { next.append(.text(run)); run = [] }
                if case .media(let items) = piece { next.append(.media(items)) }
                continue
            }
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
        case (.text, .text), (.code, .code), (.table, .table), (.rule, .rule), (.media, .media): return true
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
            view.wraps = showsAll
            return view
        case .table:
            let view = AgentPaneTableBlockView(frame: .zero)
            view.style = style
            return view
        case .rule: return AgentPaneRuleView(frame: .zero)
        case .media:
            let view = AgentPaneMediaView(frame: .zero)
            view.givenDesk = mediaDesk
            view.scale = style.scale
            view.onOpenLink = { [weak self] url in self?.onOpenLink?(url) }
            view.onHeightChange = { [weak self, weak view] in
                guard let self, let index = self.views.firstIndex(where: { $0 === view }) else { return }
                self.heights[index] = -1
                self.needsLayout = true
            }
            return view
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
        case .media(let items): (view as? AgentPaneMediaView)?.show(items)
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
        case let media as AgentPaneMediaView: h = media.height(forWidth: width)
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
