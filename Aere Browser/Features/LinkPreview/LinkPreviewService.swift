//
//  LinkPreviewService.swift
//  Aere Browser
//
//  (M16d) What a link preview shows and how it is made (docs/features/m16-previews-ask-history.md):
//    1. the text of the link's page: the text of a tab that already shows it (never fetched), else `LinkFetcher`
//       (credential-less GET, ≤ 2 MB, 5 s) parsed off the main actor by `HTMLTextExtractor`;
//    2. a page with too little text needs JavaScript: "Open in Peek to see this page" (no model call);
//    3. guided output `LinkPreviewAnswer { gist, points }` from the on-device model at `.hoverPreview` priority, the page
//       text and title as untrusted data blocks; the answer is cut to plain text with word / length caps;
//    4. cached per address for 10 minutes (in memory, per window).
//  Incognito windows get nothing: no fetch, no model call, no cache entry.
//

import Foundation
import FoundationModels

/// The model's answer for a preview.
@Generable
nonisolated struct LinkPreviewAnswer {
    @Guide(description: "One sentence of at most 25 words saying what the page is about")
    var gist: String
    @Guide(description: "Two or three short key points from the page, each under 20 words", .count(2...3))
    var points: [String]
}

nonisolated struct LinkPreviewContent: Sendable, Equatable {
    var title: String
    var gist: String
    var points: [String]
    /// The text came from a tab that already shows the page (nothing was fetched).
    var fromOpenTab = false

    static let maxGistWords = 25
    static let maxPoints = 3
    static let maxPointLength = 140

    /// Plain, capped text from the model's answer; nil when there is no gist to show.
    static func make(from answer: LinkPreviewAnswer, title: String, fromOpenTab: Bool) -> LinkPreviewContent? {
        let gist = clip(words: HTMLTextExtractor.sanitized(answer.gist), to: maxGistWords)
        guard !gist.isEmpty else { return nil }
        var points: [String] = []
        for raw in answer.points {
            var point = HTMLTextExtractor.sanitized(raw)
            while let first = point.first, "-–—•*· ".contains(first) { point.removeFirst() }
            guard !point.isEmpty, !points.contains(point) else { continue }
            points.append(point.count > maxPointLength ? String(point.prefix(maxPointLength - 1)) + "…" : point)
            if points.count == maxPoints { break }
        }
        return LinkPreviewContent(title: String(HTMLTextExtractor.sanitized(title).prefix(120)), gist: gist, points: points,
                                  fromOpenTab: fromOpenTab)
    }

    private static func clip(words text: String, to limit: Int) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count > limit else { return words.joined(separator: " ") }
        return words.prefix(limit).joined(separator: " ") + "…"
    }
}

/// What a preview ended as.
nonisolated enum LinkPreviewState: Sendable, Equatable {
    case ready(LinkPreviewContent)
    /// Little or no text without JavaScript: open it in Peek.
    case needsPeek(title: String)
    /// AI can't run (off, Apple Intelligence off, model not ready, incognito, unsupported language, …).
    case unavailable(AIFailure)
    /// The address is never fetched.
    case refused(LinkSafety.Refusal)
    /// The page couldn't be read or summarised (a short code).
    case failed(String)

    /// A stable word for accessibility values and tests.
    var code: String {
        switch self {
        case .ready: "ready"
        case .needsPeek: "needsPeek"
        case .unavailable(let failure): "unavailable.\(AIService.code(failure))"
        case .refused(let why): "refused.\(why.rawValue)"
        case .failed(let code): "failed.\(code)"
        }
    }
}

/// The text of a page a tab already shows.
nonisolated struct OpenPageText: Sendable {
    var title: String
    var text: String
    var language: String?
}

@MainActor
final class LinkPreviewService {
    static let cacheLifetime: TimeInterval = 600
    static let maxCacheEntries = 64
    /// Characters of page text given to the model at most (the token budget cuts it further).
    static let maxPageCharacters = 6000

    private struct Entry { var content: LinkPreviewContent; var storedAt: Date }

    private var cache: [String: Entry] = [:]
    /// The clock the cache lifetime reads (tests move it).
    var now: () -> Date = { Date() }
    /// Asks the window for the text of a tab that already shows `url`.
    var openPageText: (URL) async -> OpenPageText? = { _ in nil }
    var fetchTimeout = LinkFetcher.timeout
    var fetchMaxBytes = LinkFetcher.maxBytes

    // Counters (tests, diagnostics): nothing about pages is kept.
    private(set) var fetchCount = 0
    private(set) var cacheHitCount = 0
    private(set) var openTabUseCount = 0
    private(set) var modelRequestCount = 0
    private(set) var lastFetchedURL: URL?

    private let ai: @MainActor () -> AIService

    init(ai: @escaping @MainActor () -> AIService = { AereAppController.shared.aiService }) {
        self.ai = ai
    }

    /// The cache key: the address without its fragment.
    static func key(for url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return (components?.string ?? url.absoluteString)
    }

    func cachedContent(for url: URL) -> LinkPreviewContent? {
        guard let entry = cache[Self.key(for: url)], now().timeIntervalSince(entry.storedAt) < Self.cacheLifetime else { return nil }
        return entry.content
    }

    func clearCache() { cache.removeAll() }

    /// Why a preview can't be made from this window right now, without doing any work (nil when it can).
    func refusal(isIncognito: Bool) -> AIFailure? {
        ai().refusal(for: .linkPreview, isIncognito: isIncognito)
    }

    /// Makes the preview for `url`. Cancelling the calling task stops the fetch and the model request.
    func preview(for url: URL, isIncognito: Bool) async -> LinkPreviewState {
        // Incognito: nothing is fetched, asked or kept.
        if isIncognito { return .unavailable(.unavailable(.incognito)) }
        if let failure = refusal(isIncognito: false) { return .unavailable(failure) }
        if let why = LinkSafety.refusal(for: url) { return .refused(why) }
        if let cached = cachedContent(for: url) {
            cacheHitCount += 1
            return .ready(cached)
        }

        // 1. The page's text.
        let page: (title: String, text: String, language: String?, fromTab: Bool)
        if let open = await openPageText(url), !open.text.isEmpty {
            openTabUseCount += 1
            page = (open.title, open.text, open.language, true)
        } else {
            guard !Task.isCancelled else { return .failed("cancelled") }
            fetchCount += 1
            lastFetchedURL = url
            let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
                + WebKitTabEngine.safariApplicationName
            let result = await LinkFetcher.fetch(url, userAgent: agent, timeout: fetchTimeout, maxBytes: fetchMaxBytes)
            if Task.isCancelled { return .failed("cancelled") }
            switch result {
            case .refused(let why): return .refused(why)
            case .unsupported: return .needsPeek(title: url.host(percentEncoded: false) ?? "")
            case .failed(let code): return .failed(code)
            case .page(let data, let contentType, _, _):
                let extracted = await Task.detached(priority: .userInitiated) {
                    HTMLTextExtractor.extract(data, contentType: contentType)
                }.value
                if extracted.isThin { return .needsPeek(title: extracted.title) }
                page = (extracted.title, extracted.text, extracted.language, false)
            }
        }
        if Task.isCancelled { return .failed("cancelled") }
        if page.text.count < HTMLTextExtractor.thinLimit { return .needsPeek(title: page.title) }

        // 2. The model.
        let service = ai()
        let task = AITask.linkPreview
        let budget = await service.budget(for: task, schemaTokens: 220)
        // An open tab's title is the page's own too: bounded like a fetched one.
        let title = String(HTMLTextExtractor.sanitized(String(page.title.prefix(HTMLTextExtractor.maxTitleCharacters * 2))).prefix(HTMLTextExtractor.maxTitleCharacters))
        let titleTokens = AITokenBudget.estimateTokens(title)
        let text = AITokenBudget.truncated(String(page.text.prefix(Self.maxPageCharacters)),
                                           toTokens: max(0, budget.inputTokens - titleTokens - 40))
        let request = AIRequest(
            feature: .linkPreview, task: task,
            prompt: AIPrompt("Say in one sentence of at most 25 words what the page is about, then give two or three short key points. Use only the page text.",
                             untrusted: [AIUntrustedBlock(label: "page title", text: title),
                                         AIUntrustedBlock(label: "page text", text: text)]),
            priority: .hoverPreview, isIncognito: false, language: page.language,
            deadline: Date().addingTimeInterval(20))
        modelRequestCount += 1
        do {
            let answer = try await service.generate(request, as: LinkPreviewAnswer.self)
            guard let content = LinkPreviewContent.make(from: answer, title: title.isEmpty ? (url.host(percentEncoded: false) ?? "") : title,
                                                        fromOpenTab: page.fromTab) else {
                return .unavailable(.malformedOutput)
            }
            store(content, for: url)
            return .ready(content)
        } catch let failure as AIFailure {
            return .unavailable(failure)
        } catch {
            return .failed("cancelled")
        }
    }

    private func store(_ content: LinkPreviewContent, for url: URL) {
        if cache.count >= Self.maxCacheEntries {
            let current = now()
            cache = cache.filter { current.timeIntervalSince($0.value.storedAt) < Self.cacheLifetime }
            if cache.count >= Self.maxCacheEntries, let oldest = cache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
                cache.removeValue(forKey: oldest)
            }
        }
        cache[Self.key(for: url)] = Entry(content: content, storedAt: now())
    }
}
