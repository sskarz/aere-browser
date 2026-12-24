//
//  HistoryRank.swift
//  Aere Browser
//
//  How History is searched and which page comes first.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation in here.
//

import Foundation

nonisolated enum HistoryRank {
    /// A visit counts half as much after a week.
    static let halfLife: TimeInterval = 7 * 24 * 3600

    /// At most this many terms of at most `maxFTSTermLength` characters reach FTS5 (M7): a pasted 10 000-
    /// character query otherwise becomes thousands of prefix terms that each scan the index.
    static let maxFTSTerms = 12
    static let maxFTSTermLength = 64

    /// Splits typed text into FTS5 prefix terms: `aere fre` → `"aere"* "fre"*` (every term must match).
    /// Only letters and digits survive, so user input can never inject FTS5 syntax (`"`, `*`, `NEAR(`, `-`,
    /// `:`, `AND`/`OR`/`NOT` are all just separators or quoted words).
    static func ftsQuery(for text: String) -> String? {
        let terms = text.prefix(maxFTSTerms * (maxFTSTermLength + 1) * 4).lowercased()
            .split { !($0.isLetter || $0.isNumber) }
            .prefix(maxFTSTerms)
            .map { "\"\($0.prefix(maxFTSTermLength))\"*" }
        return terms.isEmpty ? nil : terms.joined(separator: " ")
    }

    /// The new frecency key after a visit at `now`, given the previous key (nil = first visit).
    /// Score = visits decayed with a one-week half-life; the key log2(score) + t/halfLife orders entries by
    /// their *current* score without having to re-decay every row at query time.
    static func key(previous: Double?, at now: TimeInterval) -> Double {
        let t = now / halfLife
        let decayed = previous.map { pow(2, $0 - t) } ?? 0
        return log2(decayed + 1) + t
    }
}
