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
    /// Already plain text: initializers, decoding, and `sanitized()` only enforce control/bidi/whitespace/size limits
    /// so repeated sanitization is strictly idempotent. Call `clean(_:)` once when building an excerpt from Markdown.
    public var excerpt: String

    /// Sentinel ID meaning the referenced message was discarded (e.g. trimmed out of history): the tether remains visible,
    /// but is non-navigable so it never jumps to an unrelated row.
    public static let discardedMessageID = -1

    public static let maxSpeakerLength = 60
    public static let maxSpeakerBytes = 120
    public static let maxExcerptLength = 160
    public static let maxExcerptBytes = 320
    /// Hard scalar ceiling applied before Markdown parsing so oversized inputs stay bounded.
    public static let maxMarkdownInputScalars = 16_384

    /// Shared geometric specification (`a9` Option A · Ink Tether) in unscaled points (`viewBox="0 0 24 25"`).
    /// Keeps the curved connector's painted lower stem cleanly above the sent-message bubble (zero cut-in / overlap)
    /// across Mac, iPhone, and iPhone Duo, including short pill bubbles and continuous rounded corners.
    public enum InkTetherLayout {
        public static let arrowWidth: Double = 24
        public static let arrowHeight: Double = 25
        /// Horizontal X coordinate of the lower stem end in the 24×25 viewBox.
        public static let stemEndX: Double = 18.2
        /// Vertical Y coordinate of the lower stem end centerline in the 24×25 viewBox.
        public static let stemEndY: Double = 23.6
        /// Stroke width used for the curved connector (round caps extend `curveLineWidth / 2` beyond endpoints).
        public static let curveLineWidth: Double = 1.65
        /// Horizontal X coordinate of the arrow tip vertex in the 24×25 viewBox.
        public static let tipVertexX: Double = 1.8
        /// Stroke width used for the arrow tip chevron.
        public static let tipLineWidth: Double = 1.5
        /// Trailing inset of the 24×25 arrow box from the right edge of a sent-message bubble.
        /// Places the stem centerline at `trailingInset + (arrowWidth - stemEndX) = 25.8 pt` from the edge,
        /// clearing rounded/continuous bubble corners on both short pills and multi-line bubbles.
        public static let trailingInset: Double = 20
        /// Positive vertical gap between the bottom of the 24×25 arrow box and the top edge of the bubble.
        /// Combined with the `0.575 pt` internal bottom clearance below the round-capped stem (`25 - 24.425`),
        /// this yields a crisp `2.575 pt` breathing gap at 1× scale.
        public static let bubbleGap: Double = 2
        /// Positive vertical gap between the tether and a non-bubble body (e.g. attachment-only or flat agent text).
        public static let plainBodyGap: Double = 4

        /// Lowest painted Y coordinate of the curved stem (including round cap) inside a box of `height`.
        public static func stemBottomY(inBoxHeight height: Double, lineWidth: Double = curveLineWidth) -> Double {
            let sy = height / arrowHeight
            return stemEndY * sy + max(0, lineWidth) / 2
        }

        /// Actual painted breathing gap between the lowest pixel of the curved stem and the bubble's top edge.
        public static func paintedGapToBubble(arrowBoxHeight: Double = arrowHeight,
                                              frameGap: Double = bubbleGap,
                                              lineWidth: Double = curveLineWidth) -> Double {
            (arrowBoxHeight - stemBottomY(inBoxHeight: arrowBoxHeight, lineWidth: lineWidth)) + frameGap
        }

        /// Distance from the bubble's trailing edge to the horizontal centerline of the curved stem.
        public static func stemCenterFromTrailingEdge(trailingInset: Double = trailingInset,
                                                      arrowBoxWidth: Double = arrowWidth) -> Double {
            let sx = arrowBoxWidth / arrowWidth
            return trailingInset + (arrowBoxWidth - stemEndX * sx)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case messageID, speaker, excerpt
    }

    public init(messageID: Int, speaker: String, excerpt: String) {
        self.messageID = messageID >= 0 ? messageID : Self.discardedMessageID
        self.speaker = Self.cleanPlain(speaker, limit: Self.maxSpeakerLength, maxBytes: Self.maxSpeakerBytes)
        self.excerpt = Self.cleanPlain(excerpt, limit: Self.maxExcerptLength, maxBytes: Self.maxExcerptBytes)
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

    /// Strips Markdown syntax once (bounded linear scan), drops bidi/format and control characters, collapses all
    /// whitespace/newlines to a single line, and trims to both character and UTF-8 byte limits.
    public static func clean(_ text: String, limit: Int = maxExcerptLength, maxBytes: Int = maxExcerptBytes) -> String {
        guard limit > 0, maxBytes > 0 else { return "" }
        let inputCap = max(maxBytes * 8, maxMarkdownInputScalars)
        let filtered = filterControls(text, preserveLineBreaks: true, maxScalars: inputCap)
        let plain = stripMarkdown(filtered)
        return cleanPlain(plain, limit: limit, maxBytes: maxBytes)
    }

    /// Plain excerpt/speaker normalization: strips bidi/format and control characters, collapses whitespace/newlines
    /// to a single line, and clamps to both character and UTF-8 byte limits. Never modifies Markdown punctuation,
    /// so repeated calls and `sanitized()` are strictly idempotent.
    public static func cleanPlain(_ text: String, limit: Int = maxExcerptLength, maxBytes: Int = maxExcerptBytes) -> String {
        guard limit > 0, maxBytes > 0 else { return "" }
        let filtered = filterControls(text, preserveLineBreaks: false, maxScalars: max(maxBytes * 8, maxMarkdownInputScalars))
        var normalized = ""
        normalized.reserveCapacity(min(filtered.utf8.count, maxBytes + 16))
        for scalar in filtered.unicodeScalars {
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

    private static func filterControls(_ text: String, preserveLineBreaks: Bool, maxScalars: Int) -> String {
        var out = ""
        out.reserveCapacity(min(text.utf8.count, maxScalars))
        var count = 0
        for scalar in text.unicodeScalars {
            if Self.isDroppedControlOrBidi(scalar) { continue }
            if scalar == "\u{2028}" || scalar == "\u{2029}" {
                out.append(preserveLineBreaks ? "\n" : " ")
            } else {
                out.unicodeScalars.append(scalar)
            }
            count += 1
            if count >= maxScalars { break }
        }
        return out
    }

    // MARK: - Bounded Linear Markdown Stripping (Pure Swift, cross-platform)

    private struct FenceState {
        let marker: Character
        let count: Int
    }

    /// Strips common Markdown block and inline syntax into clean, readable plain text in O(n) time without recursion.
    /// Fenced code bodies, code-span contents, and backslash-escaped literals stay literal instead of being parsed as Markdown.
    public static func stripMarkdown(_ text: String) -> String {
        plainLines(of: text, stopAfterFirst: false).joined(separator: " ")
    }

    /// Returns the first meaningful plain line of `text`, skipping blank lines, horizontal rules, table separator rows,
    /// and code-fence delimiters while keeping the first line inside a fenced code block literal.
    public static func firstPlainLine(_ text: String) -> String {
        plainLines(of: text, stopAfterFirst: true).first ?? ""
    }

    private static func plainLines(of text: String, stopAfterFirst: Bool) -> [String] {
        guard !text.isEmpty else { return [] }
        let bounded = text.unicodeScalars.count > maxMarkdownInputScalars
            ? String(text.unicodeScalars.prefix(maxMarkdownInputScalars))
            : text
        let unified = bounded.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = unified.split(separator: "\n", omittingEmptySubsequences: false)
        var cleaned: [String] = []
        if !stopAfterFirst { cleaned.reserveCapacity(lines.count) }
        var openFence: FenceState?

        for rawLine in lines {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if let fence = openFence {
                if isFenceCloser(trimmed, matching: fence) {
                    openFence = nil
                } else {
                    cleaned.append(trimmed)
                    if stopAfterFirst { return cleaned }
                }
                continue
            }

            if let opener = fenceOpener(trimmed) {
                openFence = opener
                continue
            }
            if isHorizontalRule(trimmed) || isTableSeparatorRow(trimmed) { continue }

            // Strip leading blockquote, heading, and list markers before inline masking.
            var stripped = stripLeadingBlockquote(line)
            stripped = stripATXHeading(stripped)
            stripped = stripListMarker(stripped)
            stripped = stripLeadingBlockquote(stripped)
            stripped = stripInlineMarkdown(stripped, flattenTablePipes: isTableRow(stripped))
            let finalLine = stripped.trimmingCharacters(in: .whitespaces)
            if !finalLine.isEmpty {
                cleaned.append(finalLine)
                if stopAfterFirst { return cleaned }
            }
        }
        return cleaned
    }

    /// Matches a real opening fence line (not single-line inline spans like ```` ```x``` is literal ````).
    private static func fenceOpener(_ trimmed: String) -> FenceState? {
        if trimmed.hasPrefix("```") {
            let count = trimmed.prefix(while: { $0 == "`" }).count
            return count >= 3 && !trimmed.dropFirst(count).contains("`") ? FenceState(marker: "`", count: count) : nil
        }
        if trimmed.hasPrefix("~~~") {
            let count = trimmed.prefix(while: { $0 == "~" }).count
            return count >= 3 && !trimmed.dropFirst(count).contains("~~~") ? FenceState(marker: "~", count: count) : nil
        }
        return nil
    }

    /// Matches a closing fence for `open`: same marker, at least as many characters, and no trailing info string.
    private static func isFenceCloser(_ trimmed: String, matching open: FenceState) -> Bool {
        trimmed.count >= open.count && trimmed.allSatisfy { $0 == open.marker }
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

    /// Single-line inline Markdown stripper using linear O(n) passes with `hidden` and `protected` bitmasks.
    /// - Code spans and backslash-escaped characters are marked `protected` so emphasis/link passes never mutate them.
    /// - Links and images use precomputed parenthesis matching and a single bracket stack (no recursion, no quadratic rescans).
    /// - Emphasis and strikethrough match delimiter runs using a stack (no suffix rescans).
    private static func stripInlineMarkdown(_ input: String, flattenTablePipes: Bool = false) -> String {
        let chars = Array(input)
        let n = chars.count
        guard n > 0 else { return "" }

        var hidden = [Bool](repeating: false, count: n)
        var protected = [Bool](repeating: false, count: n)
        var pipeSpace = [Bool](repeating: false, count: n)

        // 1) Code spans (O(n) via grouped backtick-run index lists).
        var runsByLength: [Int: [Int]] = [:]
        var tickRuns: [(start: Int, len: Int)] = []
        var i = 0
        while i < n {
            if chars[i] == "`", !isEscapedRaw(chars, at: i) {
                var len = 0
                while i + len < n, chars[i + len] == "`" { len += 1 }
                let runIndex = tickRuns.count
                tickRuns.append((i, len))
                runsByLength[len, default: []].append(runIndex)
                i += len
            } else {
                i += 1
            }
        }
        var runCursor: [Int: Int] = [:]
        i = 0
        while i < tickRuns.count {
            let opener = tickRuns[i]
            let list = runsByLength[opener.len] ?? []
            var cursor = runCursor[opener.len, default: 0]
            while cursor < list.count, list[cursor] <= i { cursor += 1 }
            runCursor[opener.len] = cursor
            if cursor < list.count {
                let closerIdx = list[cursor]
                let closer = tickRuns[closerIdx]
                runCursor[opener.len] = cursor + 1
                let contentStart = opener.start + opener.len
                let contentEnd = closer.start
                for k in opener.start..<contentStart { hidden[k] = true }
                for k in closer.start..<(closer.start + closer.len) { hidden[k] = true }
                if contentEnd - contentStart >= 2,
                   chars[contentStart] == " ",
                   chars[contentEnd - 1] == " ",
                   chars[contentStart..<contentEnd].contains(where: { $0 != " " }) {
                    hidden[contentStart] = true
                    hidden[contentEnd - 1] = true
                }
                for k in contentStart..<contentEnd { protected[k] = true }
                // Skip any backtick runs contained inside this code span.
                i = closerIdx + 1
            } else {
                i += 1
            }
        }

        // 2) Backslash escapes outside code spans (O(n)).
        i = 0
        while i < n {
            if !protected[i], !hidden[i], chars[i] == "\\", i + 1 < n, !protected[i + 1],
               isEscapableMarkdownPunctuation(chars[i + 1]) {
                hidden[i] = true
                protected[i + 1] = true
                i += 2
            } else {
                i += 1
            }
        }

        // 2b) Flatten un-protected table cell pipes after code spans and backslash escapes are protected.
        if flattenTablePipes {
            for idx in 0..<n where !protected[idx] && !hidden[idx] && chars[idx] == "|" {
                pipeSpace[idx] = true
            }
        }

        // 3) Links and images (O(n) with precomputed paren pairs and a bracket stack; zero recursion).
        var matchingParen = [Int](repeating: -1, count: n)
        var parenStack: [Int] = []
        for idx in 0..<n where !protected[idx] && !hidden[idx] {
            if chars[idx] == "(" {
                parenStack.append(idx)
            } else if chars[idx] == ")", let open = parenStack.popLast() {
                matchingParen[open] = idx
            }
        }

        var bracketStack: [(idx: Int, isImage: Bool)] = []
        i = 0
        while i < n {
            if protected[i] || hidden[i] {
                i += 1
                continue
            }
            if chars[i] == "[" {
                let isImage = i > 0 && !protected[i - 1] && !hidden[i - 1] && chars[i - 1] == "!"
                bracketStack.append((i, isImage))
                i += 1
            } else if chars[i] == "]", let opener = bracketStack.popLast() {
                if i + 1 < n, !protected[i + 1], !hidden[i + 1], chars[i + 1] == "(" {
                    let closeParen = matchingParen[i + 1]
                    if closeParen != -1 {
                        if opener.isImage { hidden[opener.idx - 1] = true }
                        hidden[opener.idx] = true
                        hidden[i] = true
                        for k in (i + 1)...closeParen { hidden[k] = true }
                        i = closeParen + 1
                        continue
                    }
                }
                i += 1
            } else {
                i += 1
            }
        }

        // 4) Emphasis (`*`, `_`) and strikethrough (`~~`) via linear stack matching (no suffix rescans).
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "*", width: 3, requireWordBoundary: false)
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "*", width: 2, requireWordBoundary: false)
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "*", width: 1, requireWordBoundary: false)
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "_", width: 3, requireWordBoundary: true)
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "_", width: 2, requireWordBoundary: true)
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "_", width: 1, requireWordBoundary: true)
        markPairedRuns(chars: chars, hidden: &hidden, protected: protected, marker: "~", width: 2, requireWordBoundary: false)

        // 5) Materialize final string (O(n)).
        var out = ""
        out.reserveCapacity(n)
        for idx in 0..<n where !hidden[idx] {
            out.append(pipeSpace[idx] ? " " : chars[idx])
        }
        return out
    }

    private static func markPairedRuns(
        chars: [Character],
        hidden: inout [Bool],
        protected: [Bool],
        marker: Character,
        width: Int,
        requireWordBoundary: Bool
    ) {
        let n = chars.count
        var openStack: [Int] = []
        var i = 0
        while i < n {
            guard !hidden[i], !protected[i], chars[i] == marker else {
                i += 1
                continue
            }
            var end = i
            while end < n, !hidden[end], !protected[end], chars[end] == marker {
                end += 1
            }
            let len = end - i
            if len == width {
                let prevChar: Character? = i > 0 ? chars[i - 1] : nil
                let nextChar: Character? = end < n ? chars[end] : nil
                let canOpen = nextChar.map { !$0.isWhitespace } == true
                    && (!requireWordBoundary || prevChar.map { !isWordChar($0) } ?? true)
                let canClose = prevChar.map { !$0.isWhitespace } == true
                    && (!requireWordBoundary || nextChar.map { !isWordChar($0) } ?? true)
                if canClose, let openStart = openStack.last, i > openStart + width {
                    openStack.removeLast()
                    for k in openStart..<(openStart + width) { hidden[k] = true }
                    for k in i..<end { hidden[k] = true }
                } else if canOpen {
                    openStack.append(i)
                }
            }
            i = end
        }
    }

    private static func isEscapableMarkdownPunctuation(_ ch: Character) -> Bool {
        "*_`#[]()~>|\\".contains(ch)
    }

    private static func isEscapedRaw(_ chars: [Character], at index: Int) -> Bool {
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

    /// Returns a sanitized copy (control/bidi/whitespace/size-only; strictly idempotent).
    public func sanitized() -> AgentMessageReply {
        AgentMessageReply(messageID: messageID, speaker: speaker, excerpt: excerpt)
    }

    /// Returns a clipped copy guaranteed to fit within wire limits.
    public func fitted() -> AgentMessageReply { sanitized() }

    /// True when `other` names a different reply target than `self`, so merging both bodies under one
    /// structured `replyTo` slot would silently misattribute one message's words to the other's target.
    public func conflicts(with other: AgentMessageReply?) -> Bool {
        let a = sanitized()
        guard !a.excerpt.isEmpty, let other else { return false }
        let b = other.sanitized()
        guard !b.excerpt.isEmpty else { return false }
        return a != b
    }

    /// Combines two messages that target different replies without dropping either target or attributing one's words
    /// to the other's reply (used only if an async restore finishes after the composer already started another reply).
    public static func mergedConflictingDraft(
        takenBody: String,
        takenReply: AgentMessageReply,
        existingBody: String,
        existingReply: AgentMessageReply
    ) -> String {
        let first = takenReply.formattedMessage(takenBody)
        let second = existingReply.formattedMessage(existingBody)
        return [first, second].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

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

    /// Formats the user message delivered to the agent as normal quoted message text (strictly idempotent on exact prefix).
    public func formattedMessage(_ body: String) -> String {
        let safe = sanitized()
        let stripped = safe.stripExactQuotePrefix(from: body)
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safe.excerpt.isEmpty else { return trimmed }
        if trimmed.isEmpty { return safe.quotePrefix }
        return "\(safe.quotePrefix)\n\n\(trimmed)"
    }

    /// Strips ONLY the exact `quotePrefix` header for the agent-facing send path (never runs display heuristics).
    private func stripExactQuotePrefix(from text: String) -> String {
        guard !excerpt.isEmpty else { return text }
        let prefixWithGap = quotePrefix + "\n\n"
        if text.hasPrefix(prefixWithGap) {
            return String(text.dropFirst(prefixWithGap.count))
        }
        if text == quotePrefix {
            return ""
        }
        return text
    }

    /// Strips a trusted matching quoted header from `text` for bubble display.
    /// Exact matches run first; fallback envelope matching only fires when the speaker matches and the raw or
    /// normalized excerpt matches this reply's excerpt cleanly (including legacy Markdown/CRLF drift).
    public func displayText(from text: String) -> String {
        Self.resolveForDisplay(text: text, replyTo: self).body
    }

    /// Strips a trusted Aere `Replying to ...:\n> ...` header from `text` ONLY when `replyTo` provenance is present.
    /// Metadata-free user text is always returned untouched.
    public static func displayText(from text: String, replyTo: AgentMessageReply?) -> String {
        resolveForDisplay(text: text, replyTo: replyTo).body
    }

    /// Resolves the reply tether metadata and clean bubble body for display.
    /// - When `replyTo` provenance is **nil**, ordinary user text is never stripped and no tether is fabricated.
    /// - When `replyTo` provenance is **present**, strips the exact wire prefix or a matching trusted envelope
    ///   (including legacy raw-Markdown or empty-after-cleaning envelopes such as `> ---`), returning a plain
    ///   display excerpt when available.
    public static func resolveForDisplay(text: String, replyTo: AgentMessageReply?) -> (reply: AgentMessageReply?, body: String) {
        guard var safe = replyTo?.sanitized() else {
            return (nil, text)
        }
        // 1) Exact match against `safe.quotePrefix`.
        if !safe.excerpt.isEmpty {
            let prefixWithGap = safe.quotePrefix + "\n\n"
            if text.hasPrefix(prefixWithGap) {
                return (safe, String(text.dropFirst(prefixWithGap.count)))
            }
            if text == safe.quotePrefix {
                return (safe, "")
            }
        }
        // 2) Trusted envelope match (handles legacy Markdown/CRLF/multi-line drift,
        //    and legacy replies whose cleaned excerpt became empty such as `> ---`).
        if let envelope = parseLeadingReplyEnvelope(from: text), safe.matchesTrustedEnvelope(envelope) {
            if safe.excerpt.isEmpty {
                let fallback = cleanPlain(envelope.rawExcerpt, limit: maxExcerptLength, maxBytes: maxExcerptBytes)
                safe.excerpt = fallback
            }
            return (safe.excerpt.isEmpty ? nil : safe, envelope.body)
        }
        return (safe.excerpt.isEmpty ? nil : safe, text)
    }

    /// Recognizes a leading Aere reply wire envelope (`Replying to [<speaker>]:\n> <rawExcerpt>[\n\n<body>]`)
    /// **without** running Markdown stripping on `rawExcerpt`, so legacy envelopes like `> ---` are still recognized.
    /// Do NOT call this without trusted `replyTo` provenance to decide whether to strip user text.
    public static func parseLeadingReplyEnvelope(from text: String) -> (speaker: String, rawExcerpt: String, body: String)? {
        guard text.hasPrefix("Replying to") else { return nil }
        let isLineBreak: (Character) -> Bool = { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
        guard let firstLineEnd = text.firstIndex(where: isLineBreak) else { return nil }
        let headerLine = String(text[..<firstLineEnd]).trimmingCharacters(in: .whitespaces)
        guard headerLine.hasSuffix(":") else { return nil }

        let speaker: String
        if headerLine == "Replying to:" {
            speaker = ""
        } else if headerLine.hasPrefix("Replying to ") {
            let rawSpeaker = String(headerLine.dropFirst("Replying to ".count).dropLast()).trimmingCharacters(in: .whitespaces)
            guard !rawSpeaker.isEmpty, rawSpeaker.count <= maxSpeakerLength, !rawSpeaker.contains(where: isLineBreak) else {
                return nil
            }
            speaker = rawSpeaker
        } else {
            return nil
        }

        // Advance past line break (`\r\n`, `\n`, or `\r` — each is a single Swift Character).
        var cursor = text.index(after: firstLineEnd)

        // Line 2 MUST start with `> ` (matching Aere's exact quotePrefix format).
        guard text[cursor...].hasPrefix("> ") else { return nil }

        var quoteLines: [String] = []
        while cursor < text.endIndex {
            let lineEnd = text[cursor...].firstIndex(where: isLineBreak) ?? text.endIndex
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
            cursor = text.index(after: lineEnd)
        }

        let rawExcerpt = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawExcerpt.isEmpty else { return nil }

        let body: String
        if cursor == text.endIndex {
            body = ""
        } else {
            let nextLineEnd = text[cursor...].firstIndex(where: isLineBreak) ?? text.endIndex
            let sepLine = String(text[cursor..<nextLineEnd])
            guard sepLine.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            body = nextLineEnd == text.endIndex ? "" : String(text[text.index(after: nextLineEnd)...])
        }

        return (speaker, rawExcerpt, body)
    }

    private func matchesTrustedEnvelope(_ envelope: (speaker: String, rawExcerpt: String, body: String)) -> Bool {
        let envSpeaker = Self.cleanPlain(envelope.speaker, limit: Self.maxSpeakerLength, maxBytes: Self.maxSpeakerBytes)
        let speakersCompatible = speaker.isEmpty || envSpeaker.isEmpty
            || speaker.caseInsensitiveCompare(envSpeaker) == .orderedSame
        guard speakersCompatible else { return false }

        // Legacy reply whose cleaned metadata excerpt is empty (e.g. `> ---` decoded by an older build):
        // trust the speaker-matched envelope so the raw prefix never leaks.
        if excerpt.isEmpty { return true }

        let rawPlain = Self.cleanPlain(envelope.rawExcerpt, limit: Self.maxExcerptLength, maxBytes: Self.maxExcerptBytes)
        if rawPlain == excerpt { return true }

        let rawCleaned = Self.clean(envelope.rawExcerpt, limit: Self.maxExcerptLength, maxBytes: Self.maxExcerptBytes)
        if rawCleaned == excerpt { return true }

        // Do NOT prefix-match on a literal trailing `…`: both sides already went through the same length clamp,
        // so real truncated wire prefixes match exactly above, while user-typed `…` text stays untouched.
        return false
    }
}
