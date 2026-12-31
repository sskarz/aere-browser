//
//  AgentQuestionReferences.swift
//  AereAgentKit
//
//  Pure helpers for Option A question cards (a4 v4): detecting artifact short-ID references (`a2`) in any native harness
//  question without adding MCP schema parameters, and normalizing/clamping verbose multi-paragraph question text to two
//  lines with a `More…` / `Less` toggle. Shared by Mac local, Mac remote, and iOS/Duo. Only Foundation here.
//

import Foundation

/// Lightweight snapshot of an artifact a question card can link to.
nonisolated public struct AgentQuestionArtifact: Equatable, Sendable, Identifiable {
    public var id: UUID
    /// "a4" is 4.
    public var number: Int
    public var title: String
    /// "page", "design", "slides", "doc", "diagram", or "image".
    public var kind: String
    public var version: Int

    public init(id: UUID, number: Int, title: String, kind: String, version: Int = 1) {
        self.id = id
        self.number = number
        self.title = title
        self.kind = kind
        self.version = version
    }

    /// "a2".
    public var handle: String { "a\(number)" }

    /// "Page", "Design", "Slides", "Doc", "Diagram", or "Image".
    public var kindLabel: String {
        let trimmed = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "Artifact" }
        return String(first).uppercased() + trimmed.dropFirst().lowercased()
    }

    /// "a2 · Model Defaults".
    public var chipTitle: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? handle : "\(handle) · \(clean)"
    }

    /// "Design · v2".
    public var metaLine: String {
        version > 0 ? "\(kindLabel) · v\(version)" : kindLabel
    }

    /// Accessibility summary for the inline artifact row.
    public var spokenLabel: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = clean.isEmpty ? handle : "\(handle), \(clean)"
        return version > 0 ? "Artifact \(named), \(kindLabel.lowercased()), version \(version)" : "Artifact \(named), \(kindLabel.lowercased())"
    }
}

/// Word-boundary safe artifact reference detection across any native harness question.
nonisolated public enum AgentQuestionReferences {
    // Ignores references embedded in words, identifiers, paths, emails, hashtags, or key:value pairs (and domain/file names like `a2.example` or `a2.html`).
    private static let handlePattern = try! NSRegularExpression(
        pattern: #"(?<![\w#/.@\-:])[aA](\d{1,5})(?![\w\-/@])(?!\.\w)"#
    )
    private static let urlPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:https?|file|aere-[a-z]+)://[^\s)\]>]+|\bmailto:[^\s)\]>]+|\bwww\.[^\s)\]>]+"#
    )

    /// Returns deduplicated artifact numbers referenced in `text` (in order of first appearance),
    /// ignoring fenced/indented Markdown code blocks, multi-backtick inline code spans, Markdown link destinations,
    /// and bare URLs.
    public static func artifactNumbers(in text: String) -> [Int] {
        guard !text.isEmpty, text.contains(where: { $0 == "a" || $0 == "A" }) else { return [] }
        let scrubbed = stripIgnoredSpans(text)
        let ns = scrubbed as NSString
        let range = NSRange(location: 0, length: ns.length)
        var seen = Set<Int>()
        var result: [Int] = []
        for match in handlePattern.matches(in: scrubbed, range: range) {
            guard match.numberOfRanges > 1,
                  let number = Int(ns.substring(with: match.range(at: 1))),
                  number > 0,
                  seen.insert(number).inserted else { continue }
            result.append(number)
        }
        return result
    }

    /// Resolves the best matching artifact for `question` from `artifacts`.
    /// Priority: explicit mention in `question.text`, then `question.header`, then choice labels/details.
    /// `fallbackID` (e.g., an artifact created or updated earlier in the same turn) is ONLY used when the question
    /// contains NO explicit candidate artifact handle anywhere in its text, header, or options — if the question
    /// explicitly names a missing handle (like `a99`), fallback is suppressed instead of substituting an unrelated artifact.
    public static func linkedArtifact(
        for question: AgentChatQuestion,
        in artifacts: [AgentQuestionArtifact],
        fallbackID: UUID? = nil
    ) -> AgentQuestionArtifact? {
        guard !artifacts.isEmpty else { return nil }
        var byNumber: [Int: AgentQuestionArtifact] = [:]
        var byID: [UUID: AgentQuestionArtifact] = [:]
        for item in artifacts {
            byID[item.id] = item
            if let existing = byNumber[item.number] {
                if item.version > existing.version { byNumber[item.number] = item }
            } else {
                byNumber[item.number] = item
            }
        }
        let textHandles = artifactNumbers(in: question.text)
        let headerHandles = question.header.map(artifactNumbers(in:)) ?? []
        let optionHandles = question.options.flatMap { option in
            artifactNumbers(in: option.label) + (option.detail.map(artifactNumbers(in:)) ?? [])
        }
        for number in textHandles {
            if let found = byNumber[number] { return found }
        }
        for number in headerHandles {
            if let found = byNumber[number] { return found }
        }
        for number in optionHandles {
            if let found = byNumber[number] { return found }
        }
        let hasExplicitCandidate = !textHandles.isEmpty || !headerHandles.isEmpty || !optionHandles.isEmpty
        if !hasExplicitCandidate, let fallbackID, let fallback = byID[fallbackID] {
            return fallback
        }
        return nil
    }

    /// Returns the most recent artifact UUID in the current turn of `entries` by walking backward and stopping at the
    /// first entry where `startsTurn` is true; entries whose `artifactID` is nil (e.g. refused cards) are skipped.
    public static func sameTurnArtifactID<C: BidirectionalCollection>(
        in entries: C,
        startsTurn: (C.Element) -> Bool,
        artifactID: (C.Element) -> UUID?
    ) -> UUID? {
        for entry in entries.reversed() {
            if startsTurn(entry) { return nil }
            if let id = artifactID(entry) { return id }
        }
        return nil
    }

    private static func stripIgnoredSpans(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let withoutBlocks = stripCodeBlocks(normalized)
        let withoutInline = stripInlineCodeAndLinkDestinations(withoutBlocks)
        return replace(urlPattern, in: withoutInline, with: " ")
    }

    /// Strips CommonMark fenced code blocks (backtick or tilde, length >= 3, including unclosed fences to EOF
    /// and fences nested inside blockquotes) and indented code blocks (4+ spaces or a tab after a blank line / start of container).
    private static func stripCodeBlocks(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var output: [String] = []
        output.reserveCapacity(lines.count)
        var openFenceDepth: Int?
        var openFenceChar: Character?
        var openFenceCount = 0
        var previousLineWasBlank = true
        var inIndentedCode = false
        var lastQuoteDepth = 0

        for line in lines {
            let (quoteDepth, content) = stripBlockquotePrefix(line)

            if let fenceDepth = openFenceDepth, let fenceChar = openFenceChar {
                if quoteDepth < fenceDepth {
                    // Exiting the containing blockquote ends any fenced code block inside it.
                    openFenceDepth = nil
                    openFenceChar = nil
                    openFenceCount = 0
                    previousLineWasBlank = true
                    inIndentedCode = false
                } else {
                    let leadingSpaces = content.prefix(while: { $0 == " " }).count
                    let trimmed = content.dropFirst(leadingSpaces)
                    let runCount = trimmed.prefix(while: { $0 == fenceChar }).count
                    let rest = trimmed.dropFirst(runCount)
                    if leadingSpaces <= 3 && runCount >= openFenceCount && rest.allSatisfy({ $0 == " " || $0 == "\t" }) {
                        openFenceDepth = nil
                        openFenceChar = nil
                        openFenceCount = 0
                    }
                    output.append(" ")
                    previousLineWasBlank = true
                    inIndentedCode = false
                    lastQuoteDepth = quoteDepth
                    continue
                }
            }

            if quoteDepth != lastQuoteDepth {
                inIndentedCode = false
                if quoteDepth > lastQuoteDepth {
                    previousLineWasBlank = true
                }
                lastQuoteDepth = quoteDepth
            }

            let leadingSpaces = content.prefix(while: { $0 == " " }).count
            let afterSpaces = content.dropFirst(leadingSpaces)
            if leadingSpaces <= 3, let first = afterSpaces.first, first == "`" || first == "~" {
                let runCount = afterSpaces.prefix(while: { $0 == first }).count
                let info = afterSpaces.dropFirst(runCount)
                let validFence = runCount >= 3 && (first != "`" || !info.contains("`"))
                if validFence {
                    openFenceDepth = quoteDepth
                    openFenceChar = first
                    openFenceCount = runCount
                    output.append(" ")
                    previousLineWasBlank = true
                    inIndentedCode = false
                    continue
                }
            }

            let isBlank = content.allSatisfy({ $0 == " " || $0 == "\t" })
            if isBlank {
                output.append("")
                previousLineWasBlank = true
                continue
            }

            let isIndented = content.hasPrefix("\t") || leadingSpaces >= 4
            if isIndented && (previousLineWasBlank || inIndentedCode) {
                output.append(" ")
                inIndentedCode = true
                previousLineWasBlank = false
                continue
            }

            inIndentedCode = false
            previousLineWasBlank = false
            output.append(content)
        }
        return output.joined(separator: "\n")
    }

    /// Strips leading CommonMark blockquote markers (`>` with optional 0-3 leading spaces and 1 optional space after `>`).
    private static func stripBlockquotePrefix(_ line: String) -> (depth: Int, content: String) {
        var rest = Substring(line)
        var depth = 0
        while true {
            let leadingSpaces = rest.prefix(while: { $0 == " " }).count
            guard leadingSpaces <= 3 else { break }
            let afterSpaces = rest.dropFirst(leadingSpaces)
            guard afterSpaces.first == ">" else { break }
            depth += 1
            var afterMarker = afterSpaces.dropFirst()
            if afterMarker.first == " " || afterMarker.first == "\t" {
                afterMarker = afterMarker.dropFirst()
            }
            rest = afterMarker
        }
        return (depth, String(rest))
    }

    /// Delimiter-aware pass removing CommonMark multi-backtick code spans (e.g. `` ``foo ` a2`` ``)
    /// and Markdown link/image destinations (`[label](destination)` keeps `label`, drops `(destination)`).
    private static func stripInlineCodeAndLinkDestinations(_ text: String) -> String {
        let chars = Array(text)
        let count = chars.count
        var output = String()
        output.reserveCapacity(count)
        var i = 0

        while i < count {
            // Backtick code span: matches closing run of the EXACT same backtick length.
            if chars[i] == "`" {
                var openEnd = i
                while openEnd < count && chars[openEnd] == "`" { openEnd += 1 }
                let fenceLength = openEnd - i
                var j = openEnd
                var foundCloseEnd: Int?
                while j < count {
                    if chars[j] == "`" {
                        var runEnd = j
                        while runEnd < count && chars[runEnd] == "`" { runEnd += 1 }
                        if runEnd - j == fenceLength {
                            foundCloseEnd = runEnd
                            break
                        }
                        j = runEnd
                    } else {
                        j += 1
                    }
                }
                if let closeEnd = foundCloseEnd {
                    output.append(" ")
                    i = closeEnd
                    continue
                }
                // Unmatched backtick run: keep verbatim.
                output.append(contentsOf: chars[i..<openEnd])
                i = openEnd
                continue
            }

            // Markdown link/image destination `](...)`: handle balanced parentheses inside destination.
            if chars[i] == "]", i + 1 < count, chars[i + 1] == "(" {
                output.append("]")
                var j = i + 2
                var depth = 1
                var escaped = false
                while j < count && depth > 0 {
                    let c = chars[j]
                    if escaped {
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == "(" {
                        depth += 1
                    } else if c == ")" {
                        depth -= 1
                    } else if c == "\n" {
                        break
                    }
                    j += 1
                }
                if depth == 0 {
                    output.append(" ")
                    i = j
                    continue
                }
                i += 1
                continue
            }

            output.append(chars[i])
            i += 1
        }
        return output
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}

/// Normalizing and clamping verbose upstream harness question text to two lines with `More…` / `Less`.
nonisolated public enum AgentQuestionText {
    public static let clampedLines = 2
    public static let clampCharacterHint = 100

    /// Collapses redundant blank lines and horizontal whitespace while keeping intentional paragraph breaks.
    public static func compact(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var paragraphs: [String] = []
        var currentLines: [String] = []
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            if trimmed.isEmpty {
                if !currentLines.isEmpty {
                    paragraphs.append(currentLines.joined(separator: " "))
                    currentLines.removeAll(keepingCapacity: true)
                }
            } else {
                currentLines.append(trimmed)
            }
        }
        if !currentLines.isEmpty {
            paragraphs.append(currentLines.joined(separator: " "))
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// Single-line summary for compact preview surfaces (e.g. `Needs you` cards).
    public static func singleLine(_ raw: String) -> String {
        compact(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Fallback heuristic for views that clamp by character count before layout measurement (e.g. SwiftUI cards).
    public static func likelyWrapsPastTwoLines(_ raw: String, limit: Int = clampCharacterHint) -> Bool {
        let cleaned = compact(raw)
        guard !cleaned.isEmpty else { return false }
        if cleaned.contains("\n") { return true }
        return cleaned.count > limit
    }

    /// True when the measured full height exceeds the measured 2-line height beyond a small rounding tolerance.
    public static func overflowsTwoLines(fullHeight: Double, clampedHeight: Double, tolerance: Double = 1.0) -> Bool {
        clampedHeight > 0 && fullHeight > clampedHeight + tolerance
    }

    /// Pure expand/collapse state for a clamped question card.
    public struct ClampState: Equatable, Sendable {
        public var isExpanded: Bool

        public init(isExpanded: Bool = false) {
            self.isExpanded = isExpanded
        }

        public mutating func toggle() {
            isExpanded.toggle()
        }

        public var lineLimit: Int? { isExpanded ? nil : AgentQuestionText.clampedLines }
        public var toggleTitle: String { isExpanded ? "Less" : "More…" }
        public var toggleAccessibilityLabel: String {
            isExpanded ? "Show less of the question" : "Show the whole question"
        }
    }
}
