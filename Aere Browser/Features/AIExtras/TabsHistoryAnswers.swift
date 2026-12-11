//
//  TabsHistoryAnswers.swift
//  Aere Browser
//
//  (AI extras, docs/features/m16-ai-extras.md) Command Bar answers about the user's OWN tabs and History: "which tab had the
//  flight booking", "the recipe I read yesterday", "github issue from last week". Retrieval only, no generative call:
//    • a question is recognised by its shape (a leading which / what / where / when / find / did I, a trailing "?", or "I
//      read / saw / opened …") or by a time phrase (`TimePhrase`); English only;
//    • open tabs (every Space of the window's profile; a sleeping tab contributes only its stored title and address, no tab
//      is woken) are scored by the shared `PageEmbedder` against the question's content words; vectors are cached per text;
//    • History (only with AI History search on): the full-text match and the meaning index, limited to the visit window
//      the time phrase names;
//    • at most 3 rows (`tabAnswer` first, then `historyAnswer`), none in incognito, none with the switches off. Nothing
//      leaves the Mac and no text is sent anywhere.
//

import Foundation

// MARK: - The question

nonisolated enum AnswerQuestion {
    struct Parsed: Equatable {
        /// The question without its question words and time phrase ("which tab had the flight booking?" → "flight booking").
        var content: String
        var window: DateInterval?
        var timePhrase: String?
        /// Asked as a question (shape), as opposed to a bare time phrase ("github issue from last week").
        var isQuestion: Bool

        var hasTime: Bool { window != nil }
        /// Worth looking for answers at all: a question or a time phrase, with something to look for.
        var isAnswerable: Bool { (isQuestion || hasTime) && (!content.isEmpty || hasTime) }
    }

    private static let questionStarts = ["which", "what", "whats", "what's", "where", "where's", "wheres", "when", "find", "locate", "show me",
                                         "did i", "do i", "have i", "was the", "was that", "is there"]
    private static let stopWords: Set<String> = [
        "which", "what", "whats", "what's", "where", "where's", "wheres", "when", "who", "whose", "why", "how", "is", "are", "was", "were",
        "did", "do", "does", "have", "has", "had", "i", "me", "my", "we", "our", "the", "a", "an", "of", "in", "on", "at", "to",
        "from", "for", "with", "and", "or", "that", "this", "these", "those", "it", "its", "tab", "tabs", "page", "pages", "site",
        "sites", "article", "articles", "link", "links", "read", "reading", "saw", "seen", "opened", "open", "visited", "visit",
        "looked", "look", "viewed", "watched", "find", "show", "search", "locate", "about", "there", "up", "one", "any", "some",
        "last", "earlier", "recently", "ago", "again", "was", "left", "came", "across", "found", "ve", "ll", "d", "s",
    ]
    private static let iForm = try? NSRegularExpression(
        pattern: #"\b(?:i|we)\s+(?:read|saw|opened|visited|viewed|watched|looked at|was reading|had open|came across|found|bookmarked|were reading)\b"#)

    static func parse(_ text: String, now: Date, calendar: Calendar = .current) -> Parsed {
        var lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var window: DateInterval?
        var phrase: String?
        if let match = TimePhrase.find(in: lowered, now: now, calendar: calendar) {
            window = match.window
            phrase = match.phrase
            lowered.removeSubrange(match.range)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var isQuestion = trimmed.hasSuffix("?")
        if !isQuestion {
            isQuestion = questionStarts.contains { trimmed == $0 || trimmed.hasPrefix($0 + " ") }
        }
        if !isQuestion, let iForm {
            isQuestion = iForm.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil
        }
        let words = lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        // A one-word line is a search, not a question ("flights?" is still a plain search for the word).
        if words.count + (phrase == nil ? 0 : 1) < 2 { isQuestion = false }
        // (QA) One token with no space is an address or a keyword ("https://example.com/a?"), never a question.
        if !trimmed.contains(where: \.isWhitespace) { isQuestion = false }
        let content = words.filter { !stopWords.contains($0) }.prefix(12).joined(separator: " ")
        return Parsed(content: content, window: window, timePhrase: phrase, isQuestion: isQuestion)
    }
}

// MARK: - Vector cache

/// Vectors of tab texts (title + address words), kept per text so typing re-embeds nothing that was embedded before; a changed
/// title is a different text. Written from the scoring task, so a scoring pass that missed its time budget still leaves the
/// vectors for the next keystroke.
nonisolated final class AnswerVectorCache: @unchecked Sendable {
    private let lock = NSLock()
    private var vectors: [String: EmbeddedVector] = [:]
    static let limit = 2_000

    func vector(for text: String, embedder: PageEmbedder, model: String?) -> EmbeddedVector? {
        lock.lock()
        let cached = vectors[text]
        lock.unlock()
        if let cached, model == nil || cached.model == model { return cached }
        guard let made = embedder.embed(text) else { return nil }
        lock.lock()
        if vectors.count >= Self.limit { vectors.removeAll() }
        vectors[text] = made
        lock.unlock()
        return made
    }

    /// Drops vectors of texts that are no longer open tabs.
    func keepOnly(_ texts: Set<String>) {
        lock.lock()
        vectors = vectors.filter { texts.contains($0.key) }
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return vectors.count
    }
}

// MARK: - Result

struct TabsHistoryAnswers {
    /// ≤ 3 answer rows: tabs first, then History.
    var rows: [CommandBarSuggestion]
    /// The question is clear and an answer is confident: the rows go above the normal matches.
    var leads: Bool
}

// MARK: - Engine

@MainActor
final class TabsHistoryAnswerEngine {
    static let maxRows = 3
    /// History rows read when a time phrase limits the visits (newest first, then filtered to the window).
    static let windowReadLimit = 5_000
    /// Tests pin "now" for the time phrases and the visit labels.
    static var nowOverride: Date?
    /// Matches this far below the best are dropped (as the History index does).
    static let scoreWindow: Float = 0.12
    /// How far between the embedder's minimum and a perfect 1.0 a score must be to count as a confident answer.
    static let confidenceShare: Float = 0.4

    private let isIncognito: Bool
    private let entries: () -> [CommandBarSuggestion.Entry]
    private let currentSpaceName: () -> String
    private let profileID: () -> UUID
    private let store: AereStore?
    private let historyIndex: () -> HistoryVectorIndex?
    private let sharedEmbedder: () -> PageEmbedder?
    private var fallbackEmbedder: PageEmbedder?
    let cache = AnswerVectorCache()

    /// Counters for tests.
    private(set) var runCount = 0
    private(set) var tabsConsidered = 0

    init(isIncognito: Bool, store: AereStore?, entries: @escaping () -> [CommandBarSuggestion.Entry],
         currentSpaceName: @escaping () -> String, profileID: @escaping () -> UUID,
         historyIndex: @escaping () -> HistoryVectorIndex?, sharedEmbedder: @escaping () -> PageEmbedder?) {
        self.isIncognito = isIncognito
        self.store = store
        self.entries = entries
        self.currentSpaceName = currentSpaceName
        self.profileID = profileID
        self.historyIndex = historyIndex
        self.sharedEmbedder = sharedEmbedder
    }

    private var embedder: PageEmbedder {
        if let shared = sharedEmbedder() { return shared }
        if let fallbackEmbedder { return fallbackEmbedder }
        let made: PageEmbedder = HistoryVectorIndex.embedderOverride ?? {
            let options = AereLaunchOptions.current
            return (options.isXCTestHost || options.isUITesting) ? FakePageEmbedder() : NLPageEmbedder()
        }()
        fallbackEmbedder = made
        return made
    }

    /// Answers for `text`, or nil (switches off, incognito, not a question, nothing found).
    func answers(for text: String) async -> TabsHistoryAnswers? {
        let settings = AereSettings.shared
        guard !isIncognito, settings.aiFeatureEnabled(.askTabsHistory) else { return nil }
        let now = Self.nowOverride ?? Date()
        let calendar = Calendar.current
        let parsed = AnswerQuestion.parse(text, now: now, calendar: calendar)
        guard parsed.isAnswerable else { return nil }
        runCount += 1
        var confident = false
        var tabRows: [CommandBarSuggestion] = []
        var tabURLs = Set<String>()

        // Open tabs.
        let embedder = self.embedder
        if !parsed.content.isEmpty, embedder.status == .ready {
            let all = entries()
            let space = currentSpaceName()
            tabsConsidered = all.count
            let items = all.map { (id: $0.id, text: HistoryIndexText.titleText(title: $0.title, url: $0.url ?? URL(string: "about:blank")!)) }
            let query = parsed.content
            let cache = self.cache
            let minimum = embedder.minimumScore
            // (QA) A keystroke that cancels this pass also stops the scoring: a detached task is not cancelled by its parent, and
            // 300 tabs on the real embedder would otherwise keep several passes running at once.
            let job = Task.detached(priority: .userInitiated) {
                Self.score(items: items, query: query, embedder: embedder, cache: cache, minimum: minimum)
            }
            let scored: [(id: UUID, score: Float)] = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if let best = scored.first?.score {
                confident = best >= minimum + (1 - minimum) * Self.confidenceShare
                for hit in scored where hit.score >= best - Self.scoreWindow {
                    guard let entry = byID[hit.id] else { continue }
                    let place = entry.spaceName ?? space
                    let label = entry.kind == .favorite ? "Open favorite" : "Open tab"
                    tabRows.append(CommandBarSuggestion(kind: .tabAnswer, title: Self.rowTitle(entry.title).isEmpty ? "Untitled" : Self.rowTitle(entry.title),
                                                        subtitle: place.isEmpty ? label : "\(label) · \(place)",
                                                        action: .switchTab(entry.id), pageURL: entry.url))
                    if let url = entry.url { tabURLs.insert(Self.key(url)) }
                    if tabRows.count == Self.maxRows { break }
                }
            }
        }

        // History.
        var historyRows: [CommandBarSuggestion] = []
        if settings.aiFeatureEnabled(.historySearch), let store, let index = historyIndex() {
            let profile = profileID()
            var found: [HistoryHit] = []
            var exact = false
            // (QA) With a time window the store's newest-first list is the one to filter: the frecency-ranked top 20 of a
            // long History holds none of yesterday's pages. Up to 5,000 rows are read (about 10 ms), older ones are out of reach.
            let windowed = parsed.window != nil
            if parsed.content.isEmpty {
                found = await store.historyEntries(profileID: profile, text: "", limit: windowed ? Self.windowReadLimit : 200)
            } else {
                let text = windowed
                    ? await store.historyEntries(profileID: profile, text: parsed.content, limit: Self.windowReadLimit)
                    : await store.searchHistory(profileID: profile, text: parsed.content, limit: 20)
                exact = !text.isEmpty
                // The open tabs' own History rows would crowd the others out of the score window: drop them first.
                let scored = await index.searchScored(profileID: profile, text: parsed.content, limit: 30)
                    .filter { !tabURLs.contains(Self.key($0.hit.url)) }
                let best = scored.map(\.score).max() ?? 0
                found = text + scored.filter { $0.score >= best - Self.scoreWindow }.map(\.hit)
            }
            var seen = Set<String>()
            for hit in found {
                if let window = parsed.window, !window.contains(hit.lastVisitAt) { continue }
                let key = Self.key(hit.url)
                guard !tabURLs.contains(key), seen.insert(key).inserted else { continue }
                let host = hit.url.host() ?? hit.url.absoluteString
                let cleaned = Self.rowTitle(hit.title)
                let title = cleaned.isEmpty ? host : cleaned
                historyRows.append(CommandBarSuggestion(
                    kind: .historyAnswer, title: title,
                    subtitle: "History · \(Self.visitLabel(hit.lastVisitAt, now: now, calendar: calendar)) · \(host)",
                    action: .open(hit.url), pageURL: hit.url))
                if historyRows.count == Self.maxRows { break }
            }
            if !historyRows.isEmpty, exact || parsed.hasTime { confident = true }
        }

        let tabsTaken = min(2, tabRows.count)
        var rows = Array(tabRows.prefix(tabsTaken))
        rows += historyRows.prefix(Self.maxRows - rows.count)
        if rows.count < Self.maxRows { rows += tabRows.dropFirst(tabsTaken).prefix(Self.maxRows - rows.count) }
        guard !rows.isEmpty else { return nil }
        return TabsHistoryAnswers(rows: rows, leads: parsed.isQuestion && confident)
    }

    /// (#1416) What a word of the question shared with a tab's title or address adds to its score, in proportion to the
    /// question's words: a tab named in the question's own words is the answer even when the meaning score is modest.
    static let sharedWordBoost: Float = 0.2

    /// Scores every tab text against `query`, best first: the meaning score plus `sharedWordBoost` for shared words. Kept:
    /// tabs that share a word, and the meaning matches `MeaningMatch` keeps. Runs off the main actor.
    nonisolated static func score(items: [(id: UUID, text: String)], query: String, embedder: PageEmbedder,
                                  cache: AnswerVectorCache, minimum: Float) -> [(id: UUID, score: Float)] {
        guard let q = embedder.embed(query) else { return [] }
        let queryWords = MeaningMatch.words(query)
        var meaning: [(id: UUID, cosine: Float, shared: Int)] = []
        for item in items where !item.text.isEmpty {
            if Task.isCancelled { return [] }
            guard let vector = cache.vector(for: item.text, embedder: embedder, model: q.model),
                  vector.values.count == q.values.count else { continue }
            let shared = queryWords.isEmpty ? 0 : queryWords.intersection(MeaningMatch.words(item.text)).count
            meaning.append((item.id, VectorMath.dot(q.values, vector.values), shared))
        }
        if Task.isCancelled { return [] }
        cache.keepOnly(Set(items.map(\.text)))
        meaning.sort { $0.cosine > $1.cosine }
        let keptByMeaning = Set(meaning.prefix(MeaningMatch.kept(meaning.map(\.cosine), minimum: minimum, window: scoreWindow)).map(\.id))
        return meaning.compactMap { hit -> (id: UUID, score: Float)? in
            guard hit.shared > 0 || keptByMeaning.contains(hit.id) else { return nil }
            let boost = queryWords.isEmpty ? 0 : sharedWordBoost * Float(hit.shared) / Float(queryWords.count)
            return (hit.id, hit.cosine + boost)
        }.sorted { $0.score > $1.score }
    }

    /// A page title as one safe line for a row: control characters and line breaks become spaces, direction overrides are
    /// dropped, at most 200 characters.
    nonisolated static func rowTitle(_ title: String) -> String {
        let bidi: Set<UInt32> = [0x200E, 0x200F, 0x061C, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200B, 0xFEFF]
        var out = ""
        for scalar in title.unicodeScalars {
            if bidi.contains(scalar.value) { continue }
            if scalar.properties.generalCategory == .control || scalar.properties.isWhitespace { out.unicodeScalars.append(" ") } else { out.unicodeScalars.append(scalar) }
        }
        let collapsed = out.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return String(collapsed.prefix(200))
    }

    /// "yesterday 14:05", "Monday 09:30", "3 Mar 18:20".
    static func visitLabel(_ date: Date, now: Date, calendar: Calendar) -> String {
        let time = DateFormatter()
        time.calendar = calendar
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm"
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 99
        let day: String
        switch days {
        case 0: day = "today"
        case 1: day = "yesterday"
        case 2...6:
            time.dateFormat = "EEEE HH:mm"
            return time.string(from: date)
        default:
            time.dateFormat = "d MMM HH:mm"
            return time.string(from: date)
        }
        return "\(day) \(time.string(from: date))"
    }

    private static func key(_ url: URL) -> String {
        var string = url.absoluteString
        if let hash = string.firstIndex(of: "#") { string = String(string[..<hash]) }
        if string.hasSuffix("/") { string.removeLast() }
        return string.lowercased()
    }
}
