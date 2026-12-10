//
//  SpaceSuggestScoring.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, space-suggest) The pure part of "Move to <Space>?": what is embedded, how a page is scored
//  against each Space, and the rule that decides whether the best other Space wins clearly enough to be worth a banner.
//  Everything here is `nonisolated` (no main actor, no model call of its own).
//
//  Privacy: the only text that ever reaches the embedder is "<page title> — <host words>" of the new tab and
//  "<title> — <host words>" of the tabs already pinned or in Today (the same title the sidebar shows). No address path,
//  query, page text or profile data.
//

import Foundation

nonisolated enum SpaceSuggestText {
    private static let dropped: Set<String> = ["www", "com", "org", "net", "io", "co", "app", "dev", "html", "htm", "php",
                                               "localhost", "http", "https", "amp"]
    static let maxTitleCharacters = 200

    /// Lower-cased host without a leading "www." — the key the learned counts and "Never for this site" use.
    static func normalizedHost(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// The words of a host that carry a meaning (no "www", "com", numbers: an IP address or "localhost" says nothing).
    static func hostWords(_ host: String) -> [String] {
        host.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { $0.lowercased() }
            .filter { $0.count > 1 && !dropped.contains($0) && !$0.allSatisfy(\.isNumber) }
    }

    /// "Title — host words": what a tab is embedded as. Nil when there is nothing to embed.
    static func text(title: String, host: String) -> String? {
        let clean = String(HTMLTextExtractor.sanitized(String(title.prefix(maxTitleCharacters))).prefix(maxTitleCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = hostWords(host).joined(separator: " ")
        let text = [clean, words].filter { !$0.isEmpty }.joined(separator: " — ")
        return text.isEmpty ? nil : text
    }
}

nonisolated struct SpaceSuggestThresholds: Sendable, Equatable {
    /// The best other Space's cosine must reach this (the embedder's own `minimumScore`).
    var minimumScore: Float
    /// …and its total must beat the current Space's by this much: a small win is noise.
    var margin: Float
    /// What each learned move of this host to a Space adds (capped at `learnedCap` moves).
    var learnedStep: Float = 0.10
    var learnedCap = 3
    /// A host moved to the same Space this often counts as evidence on its own, without an embedding.
    var learnedAloneCount = 2

    /// (#1237) Real contextual vectors are all close: on 20 invented titles over three Spaces (RealSpaceSuggestE2ETests) pages
    /// that belong to another Space scored 0.915–0.964 against it, unrelated pages 0.877–0.932, and the winner led the
    /// current Space by 0.02–0.13 (median 0.075). The history search's 0.8 is far too low a bar for "belongs there", so the
    /// bar is 0.91 and the lead 0.05. (Tuned on that one set of titles; the doc lists it as an open check on real browsing.)
    /// The test embedder's bag-of-words cosines spread widely and need a larger margin and a low bar.
    static func forEmbedder(minimumScore: Float) -> SpaceSuggestThresholds {
        minimumScore >= 0.5
            ? SpaceSuggestThresholds(minimumScore: max(minimumScore, 0.91), margin: 0.05)
            : SpaceSuggestThresholds(minimumScore: minimumScore, margin: 0.12)
    }
}

nonisolated struct SpaceSuggestScore: Sendable, Equatable {
    var spaceID: UUID
    /// Cosine of the page against the Space's tabs; nil when the Space has fewer than two embedded tabs (it doesn't count).
    var cosine: Float?
    /// How often this host was moved here by the user.
    var learned: Int
}

nonisolated enum SpaceSuggestScoring {
    static func total(_ score: SpaceSuggestScore, _ t: SpaceSuggestThresholds) -> Float {
        (score.cosine ?? 0) + t.learnedStep * Float(min(score.learned, t.learnedCap))
    }

    /// The Space to offer, or nil. A candidate must have evidence of its own (cosine at the bar, or the host moved
    /// there `learnedAloneCount` times) and beat the current Space by `margin`. A current Space with too few tabs to
    /// judge by is held to the bar itself, so a nearly empty Space doesn't turn every page into a suggestion.
    static func choose(current: UUID, scores: [SpaceSuggestScore], _ t: SpaceSuggestThresholds) -> UUID? {
        let here = scores.first { $0.spaceID == current }
        let hereTotal = here.map { here in
            here.cosine == nil ? max(total(here, t), t.minimumScore + t.learnedStep * Float(min(here.learned, t.learnedCap))) : total(here, t)
        } ?? t.minimumScore
        var best: (id: UUID, total: Float)?
        for score in scores where score.spaceID != current {
            guard (score.cosine ?? 0) >= t.minimumScore || score.learned >= t.learnedAloneCount else { continue }
            let value = total(score, t)
            if best == nil || value > best!.total { best = (score.spaceID, value) }
        }
        guard let best, best.total - hereTotal >= t.margin else { return nil }
        return best.id
    }

    /// Unit-length mean of unit vectors (same model only); nil for fewer than `minimumCount` vectors.
    static func centroid(_ vectors: [EmbeddedVector], minimumCount: Int = 2) -> EmbeddedVector? {
        guard vectors.count >= minimumCount, let first = vectors.first else { return nil }
        var sum = [Float](repeating: 0, count: first.values.count)
        var used = 0
        for vector in vectors where vector.model == first.model && vector.values.count == sum.count {
            for index in 0..<sum.count { sum[index] += vector.values[index] }
            used += 1
        }
        guard used >= minimumCount else { return nil }
        return EmbeddedVector(model: first.model, values: VectorMath.normalized(sum))
    }

    static func cosine(_ a: EmbeddedVector, _ b: EmbeddedVector) -> Float? {
        guard a.model == b.model, a.values.count == b.values.count, !a.values.isEmpty else { return nil }
        var dot: Float = 0
        for index in 0..<a.values.count { dot += a.values[index] * b.values[index] }
        return dot
    }
}

/// One Space as the scorer sees it: the texts of its pinned and Today tabs.
nonisolated struct SpaceSuggestInput: Sendable {
    var spaceID: UUID
    var texts: [String]
    var learned: Int
}

/// Embeds texts once each (a bounded cache), thread-safe: scoring runs off the main actor.
nonisolated final class SpaceSuggestVectorCache: @unchecked Sendable {
    private let lock = NSLock()
    private var vectors: [String: EmbeddedVector] = [:]
    private var misses: Set<String> = []
    private let limit: Int

    init(limit: Int = 800) { self.limit = limit }

    func vector(for text: String, embedder: PageEmbedder) -> EmbeddedVector? {
        lock.lock()
        if let hit = vectors[text] { lock.unlock(); return hit }
        if misses.contains(text) { lock.unlock(); return nil }
        lock.unlock()
        let made = embedder.embed(text)
        lock.lock()
        defer { lock.unlock() }
        if vectors.count + misses.count >= limit { vectors.removeAll(); misses.removeAll() }
        if let made { vectors[text] = made } else { misses.insert(text) }
        return made
    }

    func removeAll() {
        lock.lock()
        vectors.removeAll()
        misses.removeAll()
        lock.unlock()
    }
}

nonisolated enum SpaceSuggestEvaluator {
    /// Scores `pageText` against every Space and returns the per-Space scores (nil when the page itself can't be embedded).
    static func scores(pageText: String, spaces: [SpaceSuggestInput], embedder: PageEmbedder,
                       cache: SpaceSuggestVectorCache) -> [SpaceSuggestScore]? {
        let page = cache.vector(for: pageText, embedder: embedder)
        // A page with no vector can still be judged by what was learned about its host.
        var result: [SpaceSuggestScore] = []
        for space in spaces {
            var cosine: Float?
            if let page {
                let vectors = space.texts.compactMap { cache.vector(for: $0, embedder: embedder) }
                if let centroid = SpaceSuggestScoring.centroid(vectors) { cosine = SpaceSuggestScoring.cosine(page, centroid) }
            }
            result.append(SpaceSuggestScore(spaceID: space.spaceID, cosine: cosine, learned: space.learned))
        }
        return result
    }
}
