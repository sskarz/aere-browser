//
//  AwaySummary.swift
//  Aere Browser
//
//  (2026-12-22) "While you were away" as one line: what a project's threads worked on while Aere was in the background.
//  "Finished redrawing the toolbar icons. Still fixing the export button. +5 more"
//
//  Two halves, so the line is never wrong about how a thread stands:
//    • the status words ("Finished", "Still", "Waiting for you") are Aere's, from the thread's real state (`State`);
//    • what it worked on ("redrawing the toolbar icons") is a phrase by the on-device model (`AwaySummaries`), checked by
//      `AwayPhrase.accept`. Without one the thread's title stands there: "Finished: Redraw the icons."
//
//  Pure (no views, no model): what is said, and what the model may read and answer. `AwaySummaryRow` draws it.
//

import Foundation

/// The line of one project, kept with its card.
nonisolated struct AwaySummary: Codable, Equatable, Sendable {
    /// How a thread stands when the person comes back, in the order the line says it.
    enum State: String, Codable, Sendable, CaseIterable {
        /// It asked the person something.
        case waiting
        case failed
        /// Resolved: nothing is left for it (it said so, its pull request merged, or the person did).
        case finished
        /// It reported, with no word that it is done.
        case reported
        /// Its turn ended without a report.
        case paused
        case working

        /// The bold words, and what joins them to a phrase that starts with an "-ing" word.
        var words: (bold: String, joint: String) {
            switch self {
            case .waiting: ("Waiting for you", " while ")
            case .failed: ("Ran into a problem", " while ")
            case .finished: ("Finished", " ")
            case .reported: ("Reported back", " after ")
            case .paused: ("Paused", " after ")
            case .working: ("Still", " ")
            }
        }

        /// The bold words before thread titles.
        var titleWords: String { self == .working ? "Still working:" : words.bold + ":" }

        var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    struct Part: Codable, Equatable, Sendable {
        /// The thread's `projectKey`.
        var thread: UUID
        /// "t3" ("" when it has none).
        var label: String
        var title: String
        /// "redrawing the toolbar icons"; nil: the title stands in.
        var phrase: String?
        var state: State

        var name: String { label.isEmpty ? title : "\(label) · \(title)" }
    }

    /// What the line is made of, in order.
    enum Piece: Equatable {
        case bold(String)
        case text(String)
        /// A part's words (they open its thread).
        case part(Part, String)
        /// "+5 more" (opens the list of threads).
        case more(Int)

        var string: String {
            switch self {
            case .bold(let text), .text(let text), .part(_, let text): text
            case .more(let count): "+\(count) more"
            }
        }
    }

    /// In the order the line says them.
    var parts: [Part]
    /// "1 min".
    var away: String

    /// Parts kept with a card.
    static let maxParts = 40

    /// `parts` newest first; the ones that need the person come to the front. Those of one state with a phrase go before
    /// those with a title, so each group is said once.
    init(parts: [Part], away: String) {
        func rank(_ part: Part) -> Int { part.state.rank * 2 + (part.phrase == nil ? 1 : 0) }
        self.parts = Array(parts.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element).prefix(Self.maxParts))
        self.away = away
    }

    /// The line with its first `count` parts; the others are counted.
    func pieces(showing count: Int) -> [Piece] {
        let shown = Array(parts.prefix(max(1, count)))
        var pieces: [Piece] = []
        var start = 0
        while start < shown.count {
            let first = shown[start]
            let isPhrase = first.phrase != nil
            let end = shown[start...].firstIndex { $0.state != first.state || ($0.phrase != nil) != isPhrase } ?? shown.count
            if start > 0 { pieces.append(.text(" ")) }
            pieces.append(.bold(isPhrase ? first.state.words.bold : first.state.titleWords))
            pieces.append(.text(isPhrase ? first.state.words.joint : " "))
            for index in start..<end {
                if index > start { pieces.append(.text(index == end - 1 ? " and " : ", ")) }
                pieces.append(.part(shown[index], shown[index].phrase ?? shown[index].title))
            }
            // A title can end its own sentence ("Why is the page slow?").
            let last = (shown[end - 1].phrase ?? shown[end - 1].title).last
            if last.map({ !".!?…".contains($0) }) ?? true { pieces.append(.text(".")) }
            start = end
        }
        if parts.count > shown.count { pieces += [.text(" "), .more(parts.count - shown.count)] }
        return pieces
    }

    /// The whole line in words (VoiceOver, tests).
    var text: String { pieces(showing: parts.count).map(\.string).joined() }

    /// "1 min", "2 h", "3 days".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 24 * 60 { return "\(minutes / 60) h" }
        let days = minutes / (24 * 60)
        return days == 1 ? "1 day" : "\(days) days"
    }
}

// MARK: - What the model reads and answers

/// What the model reads about one thread: a few short pieces of it, each cut to a fixed length, so a request is about 700
/// tokens however long the chat is or however many threads there are (the smallest model takes 4,096).
nonisolated struct AwayPhraseInput: Equatable, Sendable {
    static let titleCharacters = 80
    static let firstAskCharacters = 500
    static let latestAskCharacters = 300
    static let lastWordsCharacters = 700

    var title: String
    var firstAsk: String
    /// The newest message to the thread, when it isn't the first one.
    var latestAsk: String?
    /// The start of its last report or answer.
    var lastWords: String?

    /// nil: there is nothing to go by.
    init?(title: String, asks: [String], lastWords: String?) {
        let asks = asks.map { Self.clean($0, limit: Self.firstAskCharacters) }
        guard let first = asks.first(where: { !$0.isEmpty }) else { return nil }
        self.title = Self.clean(title, limit: Self.titleCharacters)
        firstAsk = first
        if asks.count > 1, let last = asks.last, !last.isEmpty, last != first {
            latestAsk = Self.clean(last, limit: Self.latestAskCharacters)
        }
        let words = lastWords.map { Self.clean($0, limit: Self.lastWordsCharacters) } ?? ""
        self.lastWords = words.isEmpty ? nil : words
    }

    /// The same work was asked for (only what the thread said since differs).
    func asksTheSame(as other: AwayPhraseInput) -> Bool { firstAsk == other.firstAsk && latestAsk == other.latestAsk }

    var blocks: [(label: String, text: String)] {
        [("title", title), ("first request", firstAsk), ("latest request", latestAsk ?? ""), ("last message", lastWords ?? "")]
            .filter { !$0.1.isEmpty }.map { (label: $0.0, text: $0.1) }
    }

    /// One line without Markdown's marks.
    static func clean(_ text: String, limit: Int) -> String {
        let line = AgentAttentionCaption.singleLine(text, limit: limit * 2)
            .replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
        return AgentAttentionCaption.singleLine(line, limit: limit)
    }
}

/// The model's phrase: "comparing the three repos".
nonisolated enum AwayPhrase {
    static let words = 2...12
    static let maxCharacters = 90
    /// First words that aren't the work: no verbs, or how it stands (that is Aere's to say).
    private static let notVerbs: Set<String> = ["nothing", "something", "anything", "everything", "during", "morning", "evening",
                                                "being", "bring", "string", "spring", "finishing", "completing", "waiting", "failing"]
    /// Words that say how it stands, further on ("fixing the login, which is done").
    private static let standing: Set<String> = ["done", "finished", "completed", "failed", "still", "unfinished"]

    /// The answer as the line may show it; nil: the thread's title is better. It must be one short phrase that starts with
    /// an "-ing" word, name nothing the thread didn't (a word with a digit or a capital inside), and share a word with it.
    static func accept(_ answer: String, for input: AwayPhraseInput) -> String? {
        let trimmed = AgentAttentionCaption.singleLine(answer)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!…\"'“”‘’"))
        guard trimmed.count <= maxCharacters, !trimmed.contains(where: { ",`/\\<>{}[]|*_#:;\n".contains($0) }) else { return nil }
        // One phrase, not two sentences.
        guard !trimmed.contains(". "), !trimmed.contains("? "), !trimmed.contains("! ") else { return nil }
        var list = trimmed.split(separator: " ").map(String.init)
        guard words.contains(list.count) else { return nil }
        list[0] = list[0].lowercased()
        guard list[0].count >= 5, list[0].hasSuffix("ing"), list[0].allSatisfy({ $0.isASCII && $0.isLetter }),
              !notVerbs.contains(list[0]), !list.contains(where: { standing.contains($0.lowercased()) }) else { return nil }

        let known = Set(input.blocks.flatMap { parts(of: $0.text) })
        let stems = Set(known.compactMap(stem))
        for word in list.dropFirst() {
            for part in parts(of: word, lowercased: false) where isName(part) && !known.contains(part.lowercased()) { return nil }
        }
        guard list.contains(where: { word in parts(of: word).contains { stem($0).map(stems.contains) ?? false } }) else { return nil }
        return list.joined(separator: " ")
    }

    private static func parts(of text: String, lowercased: Bool = true) -> [String] {
        (lowercased ? text.lowercased() : text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "beta45", "GitHub", "README", "Discord": what a made-up detail would look like.
    private static func isName(_ word: String) -> Bool { word.contains { $0.isNumber || $0.isUppercase } }

    /// "compare", "comparing" and "compared" alike; nil for short words ("the", "with").
    private static func stem(_ word: String) -> String? {
        guard word.count >= 5 else { return word.count == 4 && !["with", "from", "that", "this", "into", "have", "what"].contains(word) ? word : nil }
        return String(word.prefix(5))
    }
}
