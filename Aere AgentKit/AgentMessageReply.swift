//
//  AgentMessageReply.swift
//  AereAgentKit
//
//  (Beta 60, a6 Option A) Optional metadata linking a user message to an earlier message in the same chat.
//  Delivered to agents purely as normal quoted user message text (no CLI flags, no injected system prompts, no
//  harness settings changes).
//

import Foundation

/// Reference to an earlier message in the same chat that a user message replies to.
nonisolated public struct AgentMessageReply: Codable, Equatable, Sendable {
    /// Entry ID of the referenced message in the transcript.
    public var messageID: Int
    /// Short speaker label ("You", "Claude Code", "Codex", etc.).
    public var speaker: String
    /// Single-line clamped excerpt shown in the composer quote bar and sent-message quote chip.
    public var excerpt: String

    public static let maxSpeakerLength = 60
    public static let maxExcerptLength = 160

    public init(messageID: Int, speaker: String, excerpt: String) {
        self.messageID = messageID
        self.speaker = Self.clean(speaker, limit: Self.maxSpeakerLength)
        self.excerpt = Self.clean(excerpt, limit: Self.maxExcerptLength)
    }

    /// Normalizes whitespace to a single line and trims to `limit` characters with an ellipsis when truncated.
    public static func clean(_ text: String, limit: Int = maxExcerptLength) -> String {
        guard limit > 0 else { return "" }
        let collapsed = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        guard limit > 1 else { return String(collapsed.prefix(limit)) }
        let prefix = collapsed.prefix(limit - 1)
        let cut = prefix.lastIndex(where: \.isWhitespace).map { String(prefix[..<$0]) } ?? String(prefix)
        let trimmed = (cut.count >= max(1, limit / 2) ? cut : String(prefix)).trimmingCharacters(in: .whitespaces)
        return trimmed + "\u{2026}"
    }

    /// Returns a clipped copy guaranteed to fit within wire limits.
    public func fitted() -> AgentMessageReply {
        AgentMessageReply(messageID: messageID, speaker: speaker, excerpt: excerpt)
    }

    /// Roughly how many UTF-8 bytes this metadata adds on the wire.
    public var roughBytes: Int {
        24 + speaker.utf8.count + excerpt.utf8.count
    }

    /// Header prefix added to the quoted user message text sent to agents.
    public var quotePrefix: String {
        let header = speaker.isEmpty ? "Replying to:" : "Replying to \(speaker):"
        return "\(header)\n> \(excerpt)"
    }

    /// Formats the user message delivered to the agent as normal quoted message text (idempotent if already prefixed).
    public func formattedMessage(_ body: String) -> String {
        let trimmed = displayText(from: body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpt.isEmpty else { return trimmed }
        if trimmed.isEmpty { return quotePrefix }
        return "\(quotePrefix)\n\n\(trimmed)"
    }

    /// Strips the matching quoted header from `text` for bubble display when the clickable quote chip is already shown above it.
    public func displayText(from text: String) -> String {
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
}
