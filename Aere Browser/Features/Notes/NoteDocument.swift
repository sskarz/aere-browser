//
//  NoteDocument.swift
//  Aere Browser
//
//  (M14) A Note's content as data: blocks of runs, stored as JSON in `notes.body` (never HTML or RTF, so loading a
//  note can't fetch anything or run anything). The editor converts it to and from an attributed string
//  (`NoteText.swift`); pasted and dropped content is reduced to this same model by the importers below, which is
//  why nothing a page or another app put on the pasteboard can bring colours, fonts, backgrounds, attachments,
//  remote pictures or scripts into a note: those attributes simply have no place in the model.
//
//  Blocks: body text, two heading levels, bullet and numbered list items and checklist items (one level, no
//  nesting). Runs carry bold / italic / underline / strikethrough and an optional link. Links keep only the schemes
//  `NoteLink` accepts (http, https, mailto). Everything here is `nonisolated` (it runs off the main actor when it
//  can: encoding, decoding and the HTML reader).
//

import Foundation

nonisolated struct NoteDocument: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case body, h1, h2, bullet, number, check

        var isList: Bool { self == .bullet || self == .number || self == .check }
        var isHeading: Bool { self == .h1 || self == .h2 }
    }

    struct Run: Codable, Equatable, Sendable {
        var text: String
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var link: String?

        init(text: String, bold: Bool = false, italic: Bool = false, underline: Bool = false, strike: Bool = false,
             link: String? = nil) {
            self.text = text
            self.bold = bold
            self.italic = italic
            self.underline = underline
            self.strike = strike
            self.link = link
        }

        private enum CodingKeys: String, CodingKey { case t, b, i, u, s, l }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .t)
            bold = try c.decodeIfPresent(Bool.self, forKey: .b) ?? false
            italic = try c.decodeIfPresent(Bool.self, forKey: .i) ?? false
            underline = try c.decodeIfPresent(Bool.self, forKey: .u) ?? false
            strike = try c.decodeIfPresent(Bool.self, forKey: .s) ?? false
            // A stored link is data like any other: it is checked again on the way in.
            link = try c.decodeIfPresent(String.self, forKey: .l).flatMap { NoteLink.sanitized($0)?.absoluteString }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(text, forKey: .t)
            if bold { try c.encode(true, forKey: .b) }
            if italic { try c.encode(true, forKey: .i) }
            if underline { try c.encode(true, forKey: .u) }
            if strike { try c.encode(true, forKey: .s) }
            if let link { try c.encode(link, forKey: .l) }
        }

        /// The same style (text aside): two such runs merge.
        func sameStyle(as other: Run) -> Bool {
            bold == other.bold && italic == other.italic && underline == other.underline && strike == other.strike
                && link == other.link
        }
    }

    struct Block: Codable, Equatable, Sendable {
        var kind: Kind = .body
        /// Checklist items only.
        var checked = false
        var runs: [Run] = []

        init(kind: Kind = .body, checked: Bool = false, runs: [Run] = []) {
            self.kind = kind
            self.checked = kind == .check && checked
            self.runs = runs
        }

        private enum CodingKeys: String, CodingKey { case k, c, r }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // An unknown kind (a newer version's) reads as body text.
            kind = (try? c.decodeIfPresent(Kind.self, forKey: .k)) ?? .body
            let storedChecked = try c.decodeIfPresent(Bool.self, forKey: .c) ?? false
            checked = kind == .check && storedChecked
            runs = try c.decodeIfPresent([Run].self, forKey: .r) ?? []
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            if kind != .body { try c.encode(kind, forKey: .k) }
            if checked { try c.encode(true, forKey: .c) }
            if !runs.isEmpty { try c.encode(runs, forKey: .r) }
        }

        var text: String { runs.map(\.text).joined() }
        var isEmpty: Bool { runs.allSatisfy { $0.text.isEmpty } }

        /// Adjacent runs of one style merged, empty runs dropped.
        func normalized() -> Block {
            var merged: [Run] = []
            for run in runs where !run.text.isEmpty {
                if let last = merged.last, last.sameStyle(as: run) {
                    merged[merged.count - 1].text += run.text
                } else {
                    merged.append(run)
                }
            }
            return Block(kind: kind, checked: checked, runs: merged)
        }
    }

    /// Always at least one block.
    var blocks: [Block] = [Block()]

    init(blocks: [Block] = [Block()]) {
        self.blocks = blocks.isEmpty ? [Block()] : blocks
    }

    private enum CodingKeys: String, CodingKey { case v, b }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try c.decode([Block].self, forKey: .b)
        blocks = decoded.isEmpty ? [Block()] : decoded
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .v)
        try c.encode(blocks, forKey: .b)
    }

    // MARK: Reading it

    /// The text, one line per block (the search index holds this).
    var plainText: String { blocks.map(\.text).joined(separator: "\n") }

    var isEmpty: Bool { blocks.allSatisfy(\.isEmpty) }

    static let untitled = "Untitled Note"
    static let maxTitleLength = 120

    /// The sidebar title: the first line that has text, shortened; "Untitled Note" for an empty note.
    var title: String {
        for block in blocks {
            for line in block.text.split(whereSeparator: \.isNewline) {
                if let title = Self.titleLine(String(line)) { return title }
            }
        }
        return Self.untitled
    }

    /// One line as a sidebar title: control, bidi and zero-width characters dropped, trimmed, cut; nil when nothing
    /// visible is left (the same rule for the live title and the saved one, #566).
    static func titleLine(_ raw: String) -> String? {
        let visible = String.UnicodeScalarView(cleaned(raw).unicodeScalars.filter { scalar in
            !(0x200B...0x200F).contains(scalar.value) && scalar.value != 0x2060 && scalar.value != 0xFEFF
                && !(0x80...0x9F).contains(scalar.value) && scalar.value != 0x2028 && scalar.value != 0x2029
        })
        let trimmed = String(visible).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maxTitleLength))
    }

    // MARK: Storage

    /// A stored body larger than this isn't read (a damaged or hostile database row).
    static let maxStoredBytes = 16 * 1024 * 1024

    func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    static func decode(_ data: Data) -> NoteDocument? {
        guard !data.isEmpty, data.count <= maxStoredBytes else { return nil }
        return try? JSONDecoder().decode(NoteDocument.self, from: data)
    }

    /// Adjacent runs merged in every block (and no run is empty).
    func normalized() -> NoteDocument {
        NoteDocument(blocks: blocks.map { $0.normalized() })
    }

    // MARK: Importers

    /// Plain text: one body block per line.
    static func fromPlainText(_ text: String, limit: Int = 500_000) -> NoteDocument {
        let clipped = text.count > limit ? String(text.prefix(limit)) : text
        let lines = clipped.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        return NoteDocument(blocks: lines.map { line in
            Block(kind: .body, runs: line.isEmpty ? [] : [Run(text: Self.cleaned(line))])
        })
    }

    /// Control characters other than tab are dropped (a pasted bell or escape must not reach a note).
    static func cleaned(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            if scalar == "\t" { return true }
            if scalar.value < 32 || scalar.value == 127 { return false }
            // Bidirectional overrides and isolates can make text read differently from how it is stored.
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { return false }
            return scalar.value != 0xFFFC  // the object-replacement character (an attachment's place)
        }))
    }
}

// MARK: - Links

/// The links a note keeps: web addresses and mail addresses, nothing else (no `javascript:`, `file:`, `data:`,
/// `aere:` or app schemes).
nonisolated enum NoteLink {
    static let maxLength = 2048

    /// A usable, safe URL for what was typed or pasted, or nil. Text without a scheme becomes https (or mailto when
    /// it looks like an address).
    static func sanitized(_ text: String) -> URL? {
        var string = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty, string.count <= maxLength,
              !string.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        if !string.contains(":") {
            if string.contains("@"), !string.contains("/"), !string.contains(" ") {
                string = "mailto:" + string
            } else if !string.contains(" "), string.contains(".") {
                string = "https://" + string
            } else {
                return nil
            }
        }
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let host = components.host, !host.isEmpty,
                  components.user == nil, components.password == nil else { return nil }
            return url
        case "mailto":
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  !components.path.isEmpty else { return nil }
            return url
        default:
            return nil
        }
    }
}

// MARK: - HTML

/// Reads pasted or dropped HTML into the note model with a small tokenizer of our own: no web view, no
/// `NSAttributedString` HTML import (which loads what the markup refers to), so a pasted `<img src="http://…">` can't
/// make a request, and `<script>` / `<style>` contents are skipped, never run. Only these survive: text, bold,
/// italic, underline, strikethrough (tags or inline `font-weight` / `font-style` / `text-decoration`), links
/// (`a href`, checked by `NoteLink`), headings, paragraphs, line breaks, bullet / numbered lists and checkbox
/// items. Colours, backgrounds, fonts, sizes, images, tables' layout and every other attribute are ignored.
nonisolated enum NoteHTMLImporter {
    private struct Style {
        var bold = false, italic = false, underline = false, strike = false
        var link: String?
    }

    private static let rawTextElements: Set<String> = ["script", "style", "template", "noscript", "title", "head", "iframe",
                                                       "object", "embed", "svg", "math", "textarea", "select", "button"]
    private static let blockElements: Set<String> = ["p", "div", "section", "article", "header", "footer", "main", "nav",
                                                     "aside", "blockquote", "pre", "table", "tr", "ul", "ol", "li", "dl",
                                                     "dt", "dd", "figure", "figcaption", "form", "fieldset", "hr", "address",
                                                     "h1", "h2", "h3", "h4", "h5", "h6", "tbody", "thead", "tfoot", "body",
                                                     "html", "caption", "details", "summary"]
    private static let inlineStyled: Set<String> = ["b", "strong", "i", "em", "u", "ins", "s", "strike", "del", "a", "span",
                                                    "font", "code", "tt", "mark", "small", "big", "cite", "abbr", "label",
                                                    "sub", "sup", "td", "th", "kbd", "samp", "var", "dfn", "q", "time"]

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "copy": "©", "reg": "®", "trade": "™",
        "bull": "•", "middot": "·", "euro": "€", "pound": "£", "yen": "¥", "deg": "°", "times": "×", "laquo": "«",
        "raquo": "»",
    ]

    static func document(from html: String, limit: Int = 500_000) -> NoteDocument {
        let scalars = Array(html.unicodeScalars.prefix(limit * 4))
        let n = scalars.count
        var blocks: [NoteDocument.Block] = []
        var current: NoteDocument.Block?
        var emitted = 0
        var lists: [Bool] = []  // true = ordered
        var stack: [(name: String, style: Style)] = []
        var preDepth = 0
        var lastWasSpace = true

        func style() -> Style { stack.last?.style ?? Style() }

        func flush() {
            if var block = current {
                // Trailing space of the line goes.
                if var last = block.runs.last, last.text.hasSuffix(" ") {
                    last.text.removeLast()
                    block.runs[block.runs.count - 1] = last
                }
                block = block.normalized()
                if !block.isEmpty { blocks.append(block) }
            }
            current = nil
            lastWasSpace = true
        }

        func start(_ kind: NoteDocument.Kind, checked: Bool = false) {
            flush()
            current = NoteDocument.Block(kind: kind, checked: checked, runs: [])
        }

        func append(_ text: String) {
            guard emitted < limit else { return }
            var piece = ""
            for scalar in text.unicodeScalars {
                if preDepth == 0, scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" {
                    if !lastWasSpace { piece.append(" ") }
                    lastWasSpace = true
                } else if preDepth > 0, scalar == "\n" {
                    // A line of preformatted text is a block of its own.
                    if !piece.isEmpty { push(piece); piece = "" }
                    flush()
                } else {
                    piece.unicodeScalars.append(scalar)
                    lastWasSpace = false
                }
            }
            if !piece.isEmpty { push(piece) }
        }

        func push(_ piece: String) {
            let cleaned = NoteDocument.cleaned(piece)
            guard !cleaned.isEmpty else { return }
            if current == nil { current = NoteDocument.Block(kind: .body, runs: []) }
            let s = style()
            current?.runs.append(.init(text: cleaned, bold: s.bold, italic: s.italic, underline: s.underline,
                                       strike: s.strike, link: s.link))
            emitted += cleaned.count
        }

        var i = 0
        while i < n {
            let c = scalars[i]
            if c == "<" {
                // Comment, doctype, processing instruction.
                if i + 3 < n, scalars[i + 1] == "!", scalars[i + 2] == "-", scalars[i + 3] == "-" {
                    i = indexAfter(["-", "-", ">"], in: scalars, from: i + 4) ?? n
                    continue
                }
                if i + 1 < n, scalars[i + 1] == "!" || scalars[i + 1] == "?" {
                    i = (scalars[i...].firstIndex(of: ">")).map { $0 + 1 } ?? n
                    continue
                }
                guard let tag = parseTag(scalars, at: i) else {
                    append("<")
                    i += 1
                    continue
                }
                i = tag.end
                let name = tag.name
                if tag.closing {
                    if blockElements.contains(name) {
                        if name == "pre" { preDepth = max(0, preDepth - 1) }
                        if name == "ul" || name == "ol" { _ = lists.popLast() }
                        flush()
                    }
                    if inlineStyled.contains(name), let index = stack.lastIndex(where: { $0.name == name }) {
                        stack.removeSubrange(index...)
                    }
                    continue
                }
                if rawTextElements.contains(name) {
                    if !tag.selfClosing { i = indexAfterClosing(name, in: scalars, from: i) }
                    continue
                }
                switch name {
                case "br":
                    flush()
                case "ul", "ol":
                    flush()
                    lists.append(name == "ol")
                case "li":
                    start(lists.last == true ? .number : .bullet)
                case "input":
                    // A checkbox inside a list item makes it a checklist item.
                    if tag.attributes["type"]?.lowercased() == "checkbox", var block = current, block.isEmpty {
                        block.kind = .check
                        block.checked = tag.attributes["checked"] != nil
                        current = block
                    }
                case "h1":
                    start(.h1)
                case "h2", "h3", "h4", "h5", "h6":
                    start(.h2)
                case "pre":
                    flush()
                    preDepth += 1
                default:
                    if blockElements.contains(name) { flush() }
                }
                if inlineStyled.contains(name), !tag.selfClosing {
                    var s = style()
                    switch name {
                    case "b", "strong": s.bold = true
                    case "i", "em", "cite", "dfn": s.italic = true
                    case "u", "ins": s.underline = true
                    case "s", "strike", "del": s.strike = true
                    case "a": s.link = tag.attributes["href"].flatMap { NoteLink.sanitized($0)?.absoluteString } ?? s.link
                    default: break
                    }
                    if let css = tag.attributes["style"] { Self.apply(css: css, to: &s) }
                    stack.append((name, s))
                }
                continue
            }
            if c == "&" {
                let (text, next) = decodeEntity(scalars, at: i)
                append(text)
                i = next
                continue
            }
            // A run of ordinary text.
            var j = i
            var text = String.UnicodeScalarView()
            while j < n, scalars[j] != "<", scalars[j] != "&" {
                text.append(scalars[j])
                j += 1
            }
            append(String(text))
            i = j
        }
        flush()
        return NoteDocument(blocks: blocks)
    }

    // MARK: Tokenizing

    private struct Tag {
        var name: String
        var closing: Bool
        var selfClosing: Bool
        var attributes: [String: String]
        var end: Int
    }

    private static func parseTag(_ s: [Unicode.Scalar], at start: Int) -> Tag? {
        let n = s.count
        var i = start + 1
        var closing = false
        if i < n, s[i] == "/" {
            closing = true
            i += 1
        }
        var name = ""
        while i < n, isNameScalar(s[i]) {
            name.unicodeScalars.append(s[i])
            i += 1
        }
        guard !name.isEmpty, name.count <= 24 else { return nil }
        var attributes: [String: String] = [:]
        var selfClosing = false
        while i < n, s[i] != ">" {
            if s[i] == "/" { selfClosing = true; i += 1; continue }
            if isSpace(s[i]) { i += 1; continue }
            selfClosing = false
            var key = ""
            while i < n, !isSpace(s[i]), s[i] != "=", s[i] != ">", s[i] != "/" {
                key.unicodeScalars.append(s[i])
                i += 1
            }
            var value = ""
            while i < n, isSpace(s[i]) { i += 1 }
            if i < n, s[i] == "=" {
                i += 1
                while i < n, isSpace(s[i]) { i += 1 }
                if i < n, s[i] == "\"" || s[i] == "'" {
                    let quote = s[i]
                    i += 1
                    while i < n, s[i] != quote {
                        value.unicodeScalars.append(s[i])
                        i += 1
                    }
                    if i < n { i += 1 }
                } else {
                    while i < n, !isSpace(s[i]), s[i] != ">" {
                        value.unicodeScalars.append(s[i])
                        i += 1
                    }
                }
            }
            if !key.isEmpty, attributes.count < 24 { attributes[key.lowercased()] = decodeEntities(value) }
        }
        if i < n { i += 1 }  // the ">"
        return Tag(name: name.lowercased(), closing: closing, selfClosing: selfClosing, attributes: attributes, end: i)
    }

    private static func isNameScalar(_ s: Unicode.Scalar) -> Bool {
        (s.value >= 48 && s.value <= 57) || (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122)
    }

    private static func isSpace(_ s: Unicode.Scalar) -> Bool { s == " " || s == "\n" || s == "\t" || s == "\r" }

    private static func indexAfter(_ pattern: [Unicode.Scalar], in s: [Unicode.Scalar], from: Int) -> Int? {
        guard !pattern.isEmpty, s.count >= pattern.count, from <= s.count - pattern.count else { return nil }
        var i = from
        while i <= s.count - pattern.count {
            if s[i] == pattern[0], Array(s[i..<(i + pattern.count)]) == pattern { return i + pattern.count }
            i += 1
        }
        return nil
    }

    /// The index after the closing tag of a raw-text element (or the end of the input).
    private static func indexAfterClosing(_ name: String, in s: [Unicode.Scalar], from: Int) -> Int {
        let pattern = Array("</\(name)".unicodeScalars)
        var i = from
        while i <= s.count - pattern.count {
            if s[i] == "<", s[i + 1] == "/" {
                var matches = true
                for (offset, expected) in pattern.enumerated() {
                    let actual = s[i + offset]
                    let lowered = actual.value >= 65 && actual.value <= 90 ? Unicode.Scalar(actual.value + 32) ?? actual : actual
                    if lowered != expected { matches = false; break }
                }
                if matches { return (s[i...].firstIndex(of: ">")).map { $0 + 1 } ?? s.count }
            }
            i += 1
        }
        return s.count
    }

    private static func decodeEntity(_ s: [Unicode.Scalar], at start: Int) -> (String, Int) {
        var j = start + 1
        var body = ""
        while j < s.count, j - start <= 10, s[j] != ";", s[j] != " ", s[j] != "<", s[j] != "&" {
            body.unicodeScalars.append(s[j])
            j += 1
        }
        guard j < s.count, s[j] == ";", !body.isEmpty else { return ("&", start + 1) }
        if body.hasPrefix("#") {
            let digits = body.dropFirst()
            let value: UInt32? = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            if let value, let scalar = Unicode.Scalar(value), value != 0 { return (String(Character(scalar)), j + 1) }
            return ("", j + 1)
        }
        if let text = entities[body.lowercased()] { return (text, j + 1) }
        return ("&", start + 1)
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let s = Array(text.unicodeScalars)
        var out = ""
        var i = 0
        while i < s.count {
            if s[i] == "&" {
                let (piece, next) = decodeEntity(s, at: i)
                out += piece
                i = next
            } else {
                out.unicodeScalars.append(s[i])
                i += 1
            }
        }
        return out
    }

    /// Reads only `font-weight`, `font-style` and `text-decoration` out of an inline style (what word processors
    /// put on spans for bold / italic / underline / strike); no value is ever treated as a URL.
    private static func apply(css: String, to style: inout Style) {
        for declaration in css.prefix(2000).split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            }
            guard parts.count == 2 else { continue }
            let value = parts[1]
            switch parts[0] {
            case "font-weight":
                style.bold = value == "bold" || value == "bolder" || (Int(value).map { $0 >= 600 } ?? false)
            case "font-style":
                style.italic = value.hasPrefix("italic") || value.hasPrefix("oblique")
            case "text-decoration", "text-decoration-line":
                if value.contains("underline") { style.underline = true }
                if value.contains("line-through") { style.strike = true }
            default:
                break
            }
        }
    }
}
