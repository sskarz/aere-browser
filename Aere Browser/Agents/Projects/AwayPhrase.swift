//
//  AwayPhrase.swift
//  Aere Browser
//
//  What the on-device model may read about a thread for "While you were away" (`AwaySummary`), and which of its answers may be shown.
//  Pure (no views, no model).
//

import Foundation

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

    static func parts(of text: String, lowercased: Bool = true) -> [String] {
        (lowercased ? text.lowercased() : text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "beta45", "GitHub", "README", "Discord": what a made-up detail would look like.
    private static func isName(_ word: String) -> Bool { word.contains { $0.isNumber || $0.isUppercase } }

    /// "compare", "comparing" and "compared" alike; nil for short words ("the", "with").
    static func stem(_ word: String) -> String? {
        guard word.count >= 5 else { return word.count == 4 && !["with", "from", "that", "this", "into", "have", "what"].contains(word) ? word : nil }
        return String(word.prefix(5))
    }
}
