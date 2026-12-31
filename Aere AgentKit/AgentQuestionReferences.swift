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
    private static let fencedCodePattern = try! NSRegularExpression(
        pattern: #"(?ms)^[ \t]*(```|~~~).*?^[ \t]*\1[^\n]*$"#
    )
    private static let inlineCodePattern = try! NSRegularExpression(
        pattern: #"`[^`\n]+`"#
    )
    private static let urlPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:https?|file|aere-[a-z]+)://[^\s)\]>]+|\bmailto:[^\s)\]>]+|\bwww\.[^\s)\]>]+"#
    )

    /// Returns deduplicated artifact numbers referenced in `text` (in order of first appearance),
    /// ignoring URLs, fenced code blocks, and inline code spans.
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
    /// Priority: explicit mention in `question.text`, then `question.header`, then choice labels/details,
    /// and finally `fallbackID` (e.g., an artifact created or updated earlier in the same turn) if it still exists.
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
        for number in artifactNumbers(in: question.text) {
            if let found = byNumber[number] { return found }
        }
        if let header = question.header {
            for number in artifactNumbers(in: header) {
                if let found = byNumber[number] { return found }
            }
        }
        for option in question.options {
            for number in artifactNumbers(in: option.label) {
                if let found = byNumber[number] { return found }
            }
            if let detail = option.detail {
                for number in artifactNumbers(in: detail) {
                    if let found = byNumber[number] { return found }
                }
            }
        }
        if let fallbackID, let fallback = byID[fallbackID] {
            return fallback
        }
        return nil
    }

    private static func stripIgnoredSpans(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = replace(fencedCodePattern, in: text, with: " ")
        text = replace(inlineCodePattern, in: text, with: " ")
        text = replace(urlPattern, in: text, with: " ")
        return text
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
