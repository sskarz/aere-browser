//
//  AgentMessageReply.swift
//  AereAgentKit
//
//  (Beta 60, a6 Option A; redesigned a9 Option A · Ink Tether) Optional metadata linking a user message to an
//  earlier message in the same chat. Delivered to agents purely as normal quoted user message text (no CLI flags,
//  no injected system prompts, no harness settings changes).
//

import Foundation

/// Reference to an earlier message in the same chat that a user message replies to.
nonisolated public struct AgentMessageReply: Codable, Equatable, Sendable {
    /// Entry ID of the referenced message in the transcript (`discardedMessageID` when trimmed away).
    public var messageID: Int
    /// Short speaker label ("You", "Claude Code", "Codex", etc.).
    public var speaker: String
    /// Single-line clamped plain-text excerpt shown in the composer quote bar and sent-message ink tether.
    public var excerpt: String

    /// Sentinel ID meaning the referenced message was discarded (e.g. trimmed out of history): the tether remains visible,
    /// but is non-navigable so it never jumps to an unrelated row.
    public static let discardedMessageID = -1

    public static let maxSpeakerLength = 60
    public static let maxSpeakerBytes = 120
    public static let maxExcerptLength = 160
    public static let maxExcerptBytes = 320

    private enum CodingKeys: String, CodingKey {
        case messageID, speaker, excerpt
    }

    public init(messageID: Int, speaker: String, excerpt: String) {
        self.messageID = messageID >= 0 ? messageID : Self.discardedMessageID
        self.speaker = Self.normalize(speaker, stripMarkdown: false, limit: Self.maxSpeakerLength, maxBytes: Self.maxSpeakerBytes)
        self.excerpt = Self.normalize(excerpt, stripMarkdown: true, limit: Self.maxExcerptLength, maxBytes: Self.maxExcerptBytes)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(Int.self, forKey: .messageID)
        let rawSpeaker = try container.decode(String.self, forKey: .speaker)
        let rawExcerpt = try container.decode(String.self, forKey: .excerpt)
        self.init(messageID: id, speaker: rawSpeaker, excerpt: rawExcerpt)
    }

    /// True when the referenced message still exists and can be scrolled to.
    public var isNavigable: Bool { messageID >= 0 }

    /// Strips Markdown syntax, bidi/format and control characters, collapses all whitespace/newlines to a single line,
    /// and trims to both character and UTF-8 byte limits (safe against oversized combining grapheme clusters).
    public static func clean(_ text: String, limit: Int = maxExcerptLength, maxBytes: Int = maxExcerptBytes) -> String {
        normalize(text, stripMarkdown: true, limit: limit, maxBytes: maxBytes)
    }

    /// Strips common Markdown block and inline syntax into clean, readable plain text.
    public static func stripMarkdown(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cleanedLines: [String] = []
        let lines = unified.split(separator: "\n", omittingEmptySubsequences: false)
        cleanedLines.reserveCapacity(lines.count)

        for rawLine in lines {
            var line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Drop fenced code delimiter lines (``` or ~~~ with optional language tag).
            if isFenceLine(trimmed) { continue }
            // Drop horizontal rule lines (---, ***, ___).
            if isHorizontalRule(trimmed) { continue }
            // Drop Markdown table separator rows (| --- | :---: |).
            if isTableSeparatorRow(trimmed) { continue }

            // Strip leading blockquote markers (`> `).
            line = stripLeadingBlockquote(line)
            // Strip ATX heading markers (`### Heading ###`).
            line = stripATXHeading(line)
            // Strip task checkboxes, unordered bullets, and ordered list numbers.
            line = stripListMarker(line)
            // Flatten table cell pipes when the row is framed or separated by pipes.
            if isTableRow(line) {
                line = line.replacingOccurrences(of: "|", with: " ")
            }
            // Strip inline Markdown (`![alt](url)`, `[label](url)`, `` `code` ``, bold/italic/strike, escapes).
            line = stripInlineMarkdown(line)

            let finalLine = line.trimmingCharacters(in: .whitespaces)
            if !finalLine.isEmpty { cleanedLines.append(finalLine) }
        }
        return cleanedLines.joined(separator: " ")
    }

    private static func normalize(_ text: String, stripMarkdown shouldStrip: Bool, limit: Int, maxBytes: Int) -> String {
        guard limit > 0, maxBytes > 0 else { return "" }
        var filtered = ""
        filtered.reserveCapacity(min(text.utf8.count, maxBytes + 64))
        for scalar in text.unicodeScalars {
            if Self.isDroppedControlOrBidi(scalar) { continue }
            if scalar == "\u{2028}" || scalar == "\u{2029}" {
                filtered.append("\n")
            } else {
                filtered.unicodeScalars.append(scalar)
            }
        }
        let prepared = shouldStrip ? stripMarkdown(filtered) : filtered
        var normalized = ""
        normalized.reserveCapacity(min(prepared.utf8.count, maxBytes + 16))
        for scalar in prepared.unicodeScalars {
            if scalar.properties.isWhitespace {
                normalized.append(" ")
            } else {
                normalized.unicodeScalars.append(scalar)
            }
        }
        let collapsed = normalized.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        guard collapsed.count > limit || collapsed.utf8.count > maxBytes else { return collapsed }

        let ellipsis = "\u{2026}"
        let ellipsisBytes = ellipsis.utf8.count
        guard limit > 1, maxBytes > ellipsisBytes else {
            return Self.prefixFitting(collapsed, maxChars: limit, maxBytes: maxBytes)
        }
        let targetChars = limit - 1
        let targetBytes = maxBytes - ellipsisBytes
        let fitted = Self.prefixFitting(collapsed, maxChars: targetChars, maxBytes: targetBytes)
        let trimmed: String
        if let ws = fitted.lastIndex(where: \.isWhitespace) {
            let atWord = String(fitted[..<ws]).trimmingCharacters(in: .whitespaces)
            trimmed = (atWord.count >= max(1, targetChars / 2) || atWord.utf8.count >= max(1, targetBytes / 2))
                ? atWord
                : fitted.trimmingCharacters(in: .whitespaces)
        } else {
            trimmed = fitted.trimmingCharacters(in: .whitespaces)
        }
        return trimmed + ellipsis
    }

    // MARK: - Markdown Helpers (Pure Swift, cross-platform)

    private static func isFenceLine(_ trimmed: String) -> Bool {
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return true }
        return false
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        var marker: Character?
        var count = 0
        for ch in trimmed {
            if ch == " " || ch == "\t" { continue }
            if ch == "-" || ch == "*" || ch == "_" {
                if let marker, marker != ch { return false }
                marker = ch
                count += 1
            } else {
                return false
            }
        }
        return count >= 3
    }

    private static func isTableSeparatorRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        for ch in trimmed {
            if ch == "|" || ch == "-" || ch == ":" || ch == " " || ch == "\t" { continue }
            return false
        }
        return true
    }

    private static func isTableRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count > 2
    }

    private static func stripLeadingBlockquote(_ line: String) -> String {
        var idx = line.startIndex
        while idx < line.endIndex {
            var probe = idx
            var spaces = 0
            while probe < line.endIndex, line[probe] == " " || line[probe] == "\t", spaces < 4 {
                probe = line.index(after: probe)
                spaces += 1
            }
            guard probe < line.endIndex, line[probe] == ">" else { break }
            probe = line.index(after: probe)
            if probe < line.endIndex, line[probe] == " " || line[probe] == "\t" {
                probe = line.index(after: probe)
            }
            idx = probe
        }
        return String(line[idx...])
    }

    private static func stripATXHeading(_ line: String) -> String {
        var idx = line.startIndex
        var spaces = 0
        while idx < line.endIndex, line[idx] == " ", spaces < 3 {
            idx = line.index(after: idx)
            spaces += 1
        }
        var hashes = 0
        var afterHashes = idx
        while afterHashes < line.endIndex, line[afterHashes] == "#", hashes < 7 {
            afterHashes = line.index(after: afterHashes)
            hashes += 1
        }
        guard (1...6).contains(hashes), afterHashes < line.endIndex,
              line[afterHashes] == " " || line[afterHashes] == "\t" else {
            return line
        }
        while afterHashes < line.endIndex, line[afterHashes] == " " || line[afterHashes] == "\t" {
            afterHashes = line.index(after: afterHashes)
        }
        var end = line.endIndex
        while end > afterHashes, line[line.index(before: end)] == " " || line[line.index(before: end)] == "\t" {
            end = line.index(before: end)
        }
        var probe = end
        while probe > afterHashes, line[line.index(before: probe)] == "#" {
            probe = line.index(before: probe)
        }
        if probe < end, (probe == afterHashes || line[line.index(before: probe)] == " " || line[line.index(before: probe)] == "\t") {
            end = probe
        }
        return String(line[afterHashes..<end])
    }

    private static func stripListMarker(_ line: String) -> String {
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return line }
        let ch = line[idx]
        // Unordered list marker (-, *, +) optionally followed by task checkbox [ ] / [x].
        if ch == "-" || ch == "*" || ch == "+" {
            let next = line.index(after: idx)
            if next < line.endIndex, line[next] == " " || line[next] == "\t" {
                var afterMarker = next
                while afterMarker < line.endIndex, line[afterMarker] == " " || line[afterMarker] == "\t" {
                    afterMarker = line.index(after: afterMarker)
                }
                if afterMarker < line.endIndex, line[afterMarker] == "[" {
                    let c1 = line.index(after: afterMarker)
                    let c2 = c1 < line.endIndex ? line.index(after: c1) : line.endIndex
                    let c3 = c2 < line.endIndex ? line.index(after: c2) : line.endIndex
                    if c1 < line.endIndex, c2 < line.endIndex, c3 < line.endIndex,
                       (line[c1] == " " || line[c1] == "x" || line[c1] == "X"),
                       line[c2] == "]",
                       line[c3] == " " || line[c3] == "\t" {
                        return String(line[line.index(after: c3)...])
                    }
                }
                return String(line[afterMarker...])
            }
            return line
        }
        // Ordered list marker (1. / 12)).
        if ch.isASCII, ch.isNumber {
            var numEnd = idx
            var digits = 0
            while numEnd < line.endIndex, line[numEnd].isASCII, line[numEnd].isNumber, digits < 10 {
                numEnd = line.index(after: numEnd)
                digits += 1
            }
            if numEnd < line.endIndex, (line[numEnd] == "." || line[numEnd] == ")") {
                let afterPunct = line.index(after: numEnd)
                if afterPunct < line.endIndex, line[afterPunct] == " " || line[afterPunct] == "\t" {
                    return String(line[line.index(after: afterPunct)...])
                }
            }
        }
        return line
    }

    private static func stripInlineMarkdown(_ input: String) -> String {
        var chars = Array(input)
        chars = stripCodeSpans(chars)
        chars = stripLinksAndImages(chars)
        chars = stripEmphasis(chars, marker: "*", requireWordBoundary: false)
        chars = stripEmphasis(chars, marker: "_", requireWordBoundary: true)
        chars = stripStrikethrough(chars)
        chars = unescapeMarkdownPunctuation(chars)
        return String(chars)
    }

    /// Removes backtick delimiters around inline code spans (single or multi-backtick).
    private static func stripCodeSpans(_ chars: [Character]) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "`", !isEscaped(chars, at: i) {
                var tickCount = 0
                while i + tickCount < chars.count, chars[i + tickCount] == "`" {
                    tickCount += 1
                }
                var search = i + tickCount
                var closeStart: Int?
                while search < chars.count {
                    if chars[search] == "`" {
                        var run = 0
                        while search + run < chars.count, chars[search + run] == "`" {
                            run += 1
                        }
                        if run == tickCount {
                            closeStart = search
                            break
                        }
                        search += run
                    } else {
                        search += 1
                    }
                }
                if let close = closeStart {
                    let content = chars[(i + tickCount)..<close]
                    if content.count >= 2, content.first == " ", content.last == " ", content.contains(where: { $0 != " " }) {
                        out.append(contentsOf: content.dropFirst().dropLast())
                    } else {
                        out.append(contentsOf: content)
                    }
                    i = close + tickCount
                    continue
                }
                out.append(contentsOf: chars[i..<(i + tickCount)])
                i += tickCount
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// Converts `![alt](url)` -> `alt` and `[label](url)` -> `label`.
    private static func stripLinksAndImages(_ chars: [Character]) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let isImage = chars[i] == "!" && i + 1 < chars.count && chars[i + 1] == "[" && !isEscaped(chars, at: i)
            let isLink = chars[i] == "[" && !isEscaped(chars, at: i)
            if isImage || isLink {
                let labelStart = isImage ? i + 2 : i + 1
                var j = labelStart
                var bracketDepth = 0
                var labelEnd: Int?
                while j < chars.count {
                    if chars[j] == "[", !isEscaped(chars, at: j) {
                        bracketDepth += 1
                    } else if chars[j] == "]", !isEscaped(chars, at: j) {
                        if bracketDepth == 0 {
                            labelEnd = j
                            break
                        }
                        bracketDepth -= 1
                    }
                    j += 1
                }
                if let closeBracket = labelEnd,
                   closeBracket + 1 < chars.count,
                   chars[closeBracket + 1] == "(" {
                    var k = closeBracket + 2
                    var parenDepth = 0
                    var urlEnd: Int?
                    while k < chars.count {
                        if chars[k] == "(", !isEscaped(chars, at: k) {
                            parenDepth += 1
                        } else if chars[k] == ")", !isEscaped(chars, at: k) {
                            if parenDepth == 0 {
                                urlEnd = k
                                break
                            }
                            parenDepth -= 1
                        }
                        k += 1
                    }
                    if let closeParen = urlEnd {
                        let label = Array(chars[labelStart..<closeBracket])
                        out.append(contentsOf: stripLinksAndImages(label))
                        i = closeParen + 1
                        continue
                    }
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    /// Strips matching `*`, `**`, `***` (or `_`, `__`, `___` with word-boundary safety so `snake_case` is untouched).
    private static func stripEmphasis(_ chars: [Character], marker: Character, requireWordBoundary: Bool) -> [Character] {
        var result = chars
        for width in [3, 2, 1] {
            var out: [Character] = []
            out.reserveCapacity(result.count)
            var i = 0
            while i < result.count {
                if hasMarkerRun(result, at: i, marker: marker, count: width),
                   !isEscaped(result, at: i),
                   (!requireWordBoundary || i == 0 || !isWordChar(result[i - 1])),
                   i + width < result.count,
                   !result[i + width].isWhitespace {
                    var search = i + width
                    var closeIndex: Int?
                    while search + width <= result.count {
                        if hasMarkerRun(result, at: search, marker: marker, count: width),
                           !isEscaped(result, at: search),
                           search > i + width,
                           !result[search - 1].isWhitespace,
                           (!requireWordBoundary || search + width == result.count || !isWordChar(result[search + width])) {
                            closeIndex = search
                            break
                        }
                        search += 1
                    }
                    if let close = closeIndex {
                        out.append(contentsOf: result[(i + width)..<close])
                        i = close + width
                        continue
                    }
                }
                out.append(result[i])
                i += 1
            }
            result = out
        }
        return result
    }

    /// Strips matching `~~strike~~` delimiters.
    private static func stripStrikethrough(_ chars: [Character]) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if hasMarkerRun(chars, at: i, marker: "~", count: 2),
               !isEscaped(chars, at: i),
               i + 2 < chars.count,
               !chars[i + 2].isWhitespace {
                var search = i + 2
                var closeIndex: Int?
                while search + 2 <= chars.count {
                    if hasMarkerRun(chars, at: search, marker: "~", count: 2),
                       !isEscaped(chars, at: search),
                       search > i + 2,
                       !chars[search - 1].isWhitespace {
                        closeIndex = search
                        break
                    }
                    search += 1
                }
                if let close = closeIndex {
                    out.append(contentsOf: chars[(i + 2)..<close])
                    i = close + 2
                    continue
                }
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }

    private static func unescapeMarkdownPunctuation(_ chars: [Character]) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, "*_`#[]()~>".contains(chars[i + 1]) {
                out.append(chars[i + 1])
                i += 2
            } else {
                out.append(chars[i])
                i += 1
            }
        }
        return out
    }

    private static func hasMarkerRun(_ chars: [Character], at index: Int, marker: Character, count: Int) -> Bool {
        guard index + count <= chars.count else { return false }
        if index > 0, chars[index - 1] == marker { return false }
        for offset in 0..<count where chars[index + offset] != marker { return false }
        if index + count < chars.count, chars[index + count] == marker { return false }
        return true
    }

    private static func isEscaped(_ chars: [Character], at index: Int) -> Bool {
        var backslashes = 0
        var i = index - 1
        while i >= 0, chars[i] == "\\" {
            backslashes += 1
            i -= 1
        }
        return backslashes % 2 == 1
    }

    private static func isWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func isDroppedControlOrBidi(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        // Bidi/directional formatting controls and BOM.
        if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
            || v == 0x200E || v == 0x200F || v == 0x061C || v == 0xFEFF {
            return true
        }
        // C0/C1 controls except whitespace (tab/newline/CR, which collapse to a single space).
        if (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D) || (0x7F...0x9F).contains(v) {
            return true
        }
        return false
    }

    /// Truncates `text` to fit within both `maxChars` grapheme clusters and `maxBytes` UTF-8 bytes.
    /// Falls back to scalar-level truncation if an individual grapheme cluster alone exceeds `maxBytes`.
    private static func prefixFitting(_ text: String, maxChars: Int, maxBytes: Int) -> String {
        var result = ""
        var chars = 0
        var bytes = 0
        for ch in text {
            guard chars < maxChars else { break }
            let chBytes = String(ch).utf8.count
            if bytes + chBytes <= maxBytes {
                result.append(ch)
                chars += 1
                bytes += chBytes
            } else if result.isEmpty {
                // Single oversized grapheme cluster (e.g. combining mark flood): cap at scalar granularity.
                for scalar in ch.unicodeScalars {
                    let sBytes = scalar.utf8.count
                    guard bytes + sBytes <= maxBytes else { break }
                    result.unicodeScalars.append(scalar)
                    bytes += sBytes
                }
                break
            } else {
                break
            }
        }
        return result
    }

    /// Returns a sanitized copy (safe for persisted/decoded/untrusted values).
    public func sanitized() -> AgentMessageReply {
        AgentMessageReply(messageID: messageID, speaker: speaker, excerpt: excerpt)
    }

    /// Returns a clipped copy guaranteed to fit within wire limits.
    public func fitted() -> AgentMessageReply { sanitized() }

    /// Roughly how many UTF-8 bytes this metadata adds on the wire.
    public var roughBytes: Int {
        24 + speaker.utf8.count + excerpt.utf8.count
    }

    /// Header prefix added to the quoted user message text sent to agents.
    public var quotePrefix: String {
        let safe = sanitized()
        let header = safe.speaker.isEmpty ? "Replying to:" : "Replying to \(safe.speaker):"
        return "\(header)\n> \(safe.excerpt)"
    }

    /// Formats the user message delivered to the agent as normal quoted message text (idempotent if already prefixed).
    public func formattedMessage(_ body: String) -> String {
        let safe = sanitized()
        let trimmed = safe.displayText(from: body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safe.excerpt.isEmpty else { return trimmed }
        if trimmed.isEmpty { return safe.quotePrefix }
        return "\(safe.quotePrefix)\n\n\(trimmed)"
    }

    /// Strips a matching quoted header from `text` for bubble display when the ink tether is already shown above it.
    /// Also tolerates raw Markdown or slight formatting/truncation differences in older saved transcripts.
    public func displayText(from text: String) -> String {
        let safe = sanitized()
        if !safe.excerpt.isEmpty {
            let prefixWithGap = safe.quotePrefix + "\n\n"
            if text.hasPrefix(prefixWithGap) {
                return String(text.dropFirst(prefixWithGap.count))
            }
            if text == safe.quotePrefix {
                return ""
            }
        }
        if let parsed = Self.parseLeadingReply(from: text), safe.matchesPrefix(parsed.reply) {
            return parsed.body
        }
        return text
    }

    /// Strips an Aere `Replying to ...:\n> ...` header from `text` using `replyTo` metadata when available, or
    /// falling back to parsing a leading Aere reply block when `replyTo` is absent.
    public static func displayText(from text: String, replyTo: AgentMessageReply?) -> String {
        resolveForDisplay(text: text, replyTo: replyTo).body
    }

    /// Resolves the reply tether metadata and clean bubble body for display.
    /// When `replyTo` is nil, extracts fallback metadata (marked non-navigable / trimmed) from a leading Aere
    /// `Replying to ...:\n> ...` block so raw wire prefixes never leak into visible bubbles.
    /// Ordinary user text that does not begin with an Aere reply block is returned untouched.
    public static func resolveForDisplay(text: String, replyTo: AgentMessageReply?) -> (reply: AgentMessageReply?, body: String) {
        if let safe = replyTo?.sanitized() {
            let body = safe.displayText(from: text)
            return (safe.excerpt.isEmpty ? nil : safe, body)
        }
        if let parsed = parseLeadingReply(from: text) {
            return (parsed.reply, parsed.body)
        }
        return (nil, text)
    }

    /// Parses a leading Aere reply block (`Replying to [<speaker>]:\n> <excerpt>[\n\n<body>]`) at the very start of `text`.
    /// Returns nil for ordinary user text that does not match Aere's exact quoted reply prefix structure.
    public static func parseLeadingReply(from text: String) -> (reply: AgentMessageReply, body: String)? {
        guard text.hasPrefix("Replying to") else { return nil }
        guard let firstLineEnd = text.firstIndex(where: { $0 == "\n" || $0 == "\r" }) else { return nil }
        let headerLine = String(text[..<firstLineEnd]).trimmingCharacters(in: .whitespaces)
        guard headerLine.hasSuffix(":") else { return nil }

        let speaker: String
        if headerLine == "Replying to:" {
            speaker = ""
        } else if headerLine.hasPrefix("Replying to ") {
            let rawSpeaker = String(headerLine.dropFirst("Replying to ".count).dropLast()).trimmingCharacters(in: .whitespaces)
            guard !rawSpeaker.isEmpty, rawSpeaker.count <= maxSpeakerLength, !rawSpeaker.contains("\n"), !rawSpeaker.contains("\r") else {
                return nil
            }
            speaker = rawSpeaker
        } else {
            return nil
        }

        // Advance past line ending of header line (`\r\n`, `\n`, or `\r`).
        var cursor = firstLineEnd
        if text[cursor] == "\r" {
            cursor = text.index(after: cursor)
            if cursor < text.endIndex, text[cursor] == "\n" {
                cursor = text.index(after: cursor)
            }
        } else {
            cursor = text.index(after: cursor)
        }

        // Line 2 MUST start with `> ` (matching Aere's exact quotePrefix format).
        guard text[cursor...].hasPrefix("> ") else { return nil }

        var quoteLines: [String] = []
        while cursor < text.endIndex {
            let lineEnd = text[cursor...].firstIndex(where: { $0 == "\n" || $0 == "\r" }) ?? text.endIndex
            let line = String(text[cursor..<lineEnd])

            let isFirstQuoteLine = quoteLines.isEmpty
            if line.hasPrefix("> ") {
                quoteLines.append(String(line.dropFirst(2)))
            } else if !isFirstQuoteLine, line == ">" {
                quoteLines.append("")
            } else {
                break
            }

            if lineEnd == text.endIndex {
                cursor = text.endIndex
                break
            }
            var afterLine = lineEnd
            if text[afterLine] == "\r" {
                afterLine = text.index(after: afterLine)
                if afterLine < text.endIndex, text[afterLine] == "\n" {
                    afterLine = text.index(after: afterLine)
                }
            } else {
                afterLine = text.index(after: afterLine)
            }
            cursor = afterLine
        }

        let rawExcerpt = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawExcerpt.isEmpty else { return nil }

        let body: String
        if cursor == text.endIndex {
            body = ""
        } else {
            // Require a blank line separating the quoted header from the message body.
            let nextLineEnd = text[cursor...].firstIndex(where: { $0 == "\n" || $0 == "\r" }) ?? text.endIndex
            let sepLine = String(text[cursor..<nextLineEnd])
            guard sepLine.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            if nextLineEnd == text.endIndex {
                body = ""
            } else {
                var bodyStart = nextLineEnd
                if text[bodyStart] == "\r" {
                    bodyStart = text.index(after: bodyStart)
                    if bodyStart < text.endIndex, text[bodyStart] == "\n" {
                        bodyStart = text.index(after: bodyStart)
                    }
                } else {
                    bodyStart = text.index(after: bodyStart)
                }
                body = String(text[bodyStart...])
            }
        }

        let parsedReply = AgentMessageReply(messageID: discardedMessageID, speaker: speaker, excerpt: rawExcerpt)
        guard !parsedReply.excerpt.isEmpty else { return nil }
        return (parsedReply, body)
    }

    private func matchesPrefix(_ parsed: AgentMessageReply) -> Bool {
        let speakersCompatible = speaker.isEmpty || parsed.speaker.isEmpty
            || speaker.caseInsensitiveCompare(parsed.speaker) == .orderedSame
        guard speakersCompatible else { return false }
        guard !excerpt.isEmpty else { return true }
        let a = excerpt.hasSuffix("\u{2026}") ? String(excerpt.dropLast()) : excerpt
        let b = parsed.excerpt.hasSuffix("\u{2026}") ? String(parsed.excerpt.dropLast()) : parsed.excerpt
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasPrefix(b) || b.hasPrefix(a)
    }
}
