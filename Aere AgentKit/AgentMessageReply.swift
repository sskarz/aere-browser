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
    /// Entry ID of the referenced message in the transcript (`discardedMessageID` when trimmed away).
    public var messageID: Int
    /// Short speaker label ("You", "Claude Code", "Codex", etc.).
    public var speaker: String
    /// Single-line clamped excerpt shown in the composer quote bar and sent-message quote chip.
    public var excerpt: String

    /// Sentinel ID meaning the referenced message was discarded (e.g. trimmed out of history): the chip remains visible,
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
        self.speaker = Self.clean(speaker, limit: Self.maxSpeakerLength, maxBytes: Self.maxSpeakerBytes)
        self.excerpt = Self.clean(excerpt, limit: Self.maxExcerptLength, maxBytes: Self.maxExcerptBytes)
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

    /// Strips bidi/format and control characters, collapses all whitespace/newlines to a single line, and trims to both
    /// character and UTF-8 byte limits (safe against oversized combining grapheme clusters).
    public static func clean(_ text: String, limit: Int = maxExcerptLength, maxBytes: Int = maxExcerptBytes) -> String {
        guard limit > 0, maxBytes > 0 else { return "" }
        var normalized = ""
        normalized.reserveCapacity(min(text.utf8.count, maxBytes + 16))
        for scalar in text.unicodeScalars {
            if Self.isDroppedControlOrBidi(scalar) { continue }
            if scalar == "\u{2028}" || scalar == "\u{2029}" || scalar.properties.isWhitespace {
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

    /// Strips the matching quoted header from `text` for bubble display when the clickable quote chip is already shown above it.
    public func displayText(from text: String) -> String {
        let safe = sanitized()
        guard !safe.excerpt.isEmpty else { return text }
        let prefixWithGap = safe.quotePrefix + "\n\n"
        if text.hasPrefix(prefixWithGap) {
            return String(text.dropFirst(prefixWithGap.count))
        }
        if text == safe.quotePrefix {
            return ""
        }
        return text
    }
}
