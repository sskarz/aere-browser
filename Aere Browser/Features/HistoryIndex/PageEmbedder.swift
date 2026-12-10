//
//  PageEmbedder.swift
//  Aere Browser
//
//  (M16d) Text → vector for the history index. `NLContextualEmbedding` (NaturalLanguage; on this Mac, no network, no
//  Apple Intelligence needed) in the app; a deterministic bag-of-words `FakePageEmbedder` under the XCTest host /
//  `--ui-testing`. NOTHING here downloads: when the embedding assets are missing the status says so and the History card /
//  Settings show a notice with a button the USER presses (`requestAssets()`; recorded, not run, under tests).
//  All calls are blocking and nonisolated: call them off the main actor.
//

import Foundation
import NaturalLanguage

nonisolated struct EmbeddedVector: Sendable, Equatable {
    /// The model that made it (vectors of different models are never compared).
    var model: String
    /// Unit length.
    var values: [Float]
}

nonisolated enum EmbedderStatus: Sendable, Equatable {
    case ready
    case assetsMissing
}

nonisolated protocol PageEmbedder: AnyObject, Sendable {
    var status: EmbedderStatus { get }
    /// Cosine scores below this aren't matches.
    var minimumScore: Float { get }
    func embed(_ text: String) -> EmbeddedVector?
    /// The USER pressed "Download": ask the system for the assets. Returns whether they are available afterwards.
    func requestAssets() async -> Bool
}

// MARK: - Text to embed

nonisolated enum HistoryIndexText {
    static let maxCharacters = 1200

    /// A page's title plus the words of its host and path ("Lisbon trip" + example.com/bike-paths → "Lisbon trip example
    /// bike paths"), the text every visit is indexed by.
    static func titleText(title: String, url: URL) -> String {
        var words: [String] = []
        let drop: Set<String> = ["www", "com", "org", "net", "html", "htm", "php", "index", "http", "https", "co", "io", "amp"]
        if let host = url.host(percentEncoded: false) {
            words += host.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() }
        }
        words += url.path(percentEncoded: false).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() }
        let urlWords = words.filter { !drop.contains($0) && $0.count > 1 && !$0.allSatisfy(\.isNumber) }.prefix(12)
        // (QA) A page's title is its own to make as long as it likes; this runs on the main actor, so cut it first.
        let clean = HTMLTextExtractor.sanitized(String(title.prefix(maxCharacters)))
        return String(([clean] + urlWords).joined(separator: " ").prefix(maxCharacters))
    }
}

// MARK: - Real embedder

nonisolated final class NLPageEmbedder: PageEmbedder, @unchecked Sendable {
    private let lock = NSLock()
    private var loaded: [String: NLContextualEmbedding] = [:]
    private var unloadWork: DispatchWorkItem?
    /// Mean-pooled BERT-style vectors are all fairly close (unrelated titles scored 0.74–0.79 against a 0.92 match in the
    /// invented sample of RealLinksAIE2ETests); only clearly related pages are matches, and `search` also drops anything
    /// well below the best score.
    let minimumScore: Float = 0.8
    static let idleUnloadSeconds: TimeInterval = 20

    /// One instance per language (made on first use, kept while the model is loaded): building one per call cost most of an
    /// embedding's time when a whole tab list is embedded (quality round 2: 120 tabs 6 s before).
    private var instances: [String: NLContextualEmbedding] = [:]

    private func model(for language: NLLanguage?) -> NLContextualEmbedding? {
        lock.lock()
        defer { lock.unlock() }
        let key = language?.rawValue ?? ""
        if let cached = instances[key] { return cached }
        let made = language.flatMap { NLContextualEmbedding(language: $0) } ?? NLContextualEmbedding(script: .latin)
        if let made { instances[key] = made }
        return made
    }

    var status: EmbedderStatus {
        (model(for: nil)?.hasAvailableAssets ?? false) ? .ready : .assetsMissing
    }

    func embed(_ text: String) -> EmbeddedVector? {
        let trimmed = String(text.prefix(HistoryIndexText.maxCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let language = recognizer.dominantLanguage
        guard let model = model(for: language), model.hasAvailableAssets else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let key = model.modelIdentifier
        if loaded[key] == nil {
            guard (try? model.load()) != nil else { return nil }
            loaded[key] = model
        }
        scheduleUnload()
        guard let result = try? model.embeddingResult(for: trimmed, language: language) else { return nil }
        var sum = [Float](repeating: 0, count: Int(model.dimension))
        var count: Float = 0
        result.enumerateTokenVectors(in: trimmed.startIndex..<trimmed.endIndex) { vector, _ in
            guard vector.count == sum.count else { return true }
            for index in 0..<vector.count { sum[index] += Float(vector[index]) }
            count += 1
            return true
        }
        guard count > 0 else { return nil }
        return EmbeddedVector(model: key, values: VectorMath.normalized(sum.map { $0 / count }))
    }

    /// Models stay loaded while indexing runs and are released 20 s after the last use (called with `lock` held).
    private func scheduleUnload() {
        unloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            for model in self.loaded.values { model.unload() }
            self.loaded.removeAll()
            self.instances.removeAll()
            self.lock.unlock()
        }
        unloadWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.idleUnloadSeconds, execute: work)
    }

    func requestAssets() async -> Bool {
        guard let model = model(for: nil) else { return false }
        if model.hasAvailableAssets { return true }
        let result: NLContextualEmbedding.AssetsResult? = try? await model.requestAssets()
        return result == .available && model.hasAvailableAssets
    }
}

// MARK: - Fake embedder (tests)

/// Bag-of-words vectors from hashed words, with a small stop-word list, a crude plural stem and an optional synonym
/// table (so a test can say "bike" and "cycle" mean the same). Deterministic; never the real model.
nonisolated final class FakePageEmbedder: PageEmbedder, @unchecked Sendable {
    static let dimensions = 192
    static let modelName = "fake-bow-192"
    private struct State {
        var status = EmbedderStatus.ready
        var synonyms: [String: String] = [:]
        var embedCount = 0
        var assetRequests = 0
        var grantsAssets = true
        var texts: [String] = []
    }
    private let state = NSLockedState()
    private final class NSLockedState: @unchecked Sendable {
        private let lock = NSLock()
        private var value = State()
        func withLock<T>(_ body: (inout State) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
    }

    let minimumScore: Float = 0.2

    var status: EmbedderStatus {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }
    /// word → canonical word.
    var synonyms: [String: String] {
        get { state.withLock { $0.synonyms } }
        set { state.withLock { $0.synonyms = newValue } }
    }
    var embedCount: Int { state.withLock { $0.embedCount } }
    /// Every text embedded, in order (the text, never more).
    var embeddedTexts: [String] { state.withLock { $0.texts } }
    var assetRequestCount: Int { state.withLock { $0.assetRequests } }
    var grantsAssets: Bool {
        get { state.withLock { $0.grantsAssets } }
        set { state.withLock { $0.grantsAssets = newValue } }
    }

    private static let stopWords: Set<String> = ["the", "a", "an", "of", "in", "to", "and", "for", "on", "with", "is", "are", "how",
                                                  "what", "about", "my", "me", "i", "it", "at", "by", "or", "from", "that", "this"]

    func embed(_ text: String) -> EmbeddedVector? {
        let snapshot = state.withLock { state -> (EmbedderStatus, [String: String]) in
            state.embedCount += 1
            state.texts.append(text)
            return (state.status, state.synonyms)
        }
        guard snapshot.0 == .ready else { return nil }
        var values = [Float](repeating: 0, count: Self.dimensions)
        var any = false
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            var word = String(raw)
            guard word.count > 1, !Self.stopWords.contains(word) else { continue }
            if word.count > 3, word.hasSuffix("s") { word.removeLast() }
            word = snapshot.1[word] ?? word
            values[Int(UInt64(bitPattern: VectorMath.hash(word)) % UInt64(Self.dimensions))] += 1
            any = true
        }
        guard any else { return nil }
        return EmbeddedVector(model: Self.modelName, values: VectorMath.normalized(values))
    }

    func requestAssets() async -> Bool {
        state.withLock { state in
            state.assetRequests += 1
            if state.grantsAssets { state.status = .ready }
            return state.status == .ready
        }
    }
}
