//
//  MeaningMatch.swift
//  Aere Browser
//
//  Which of the pages and tabs found by meaning are close enough to be shown. (Out of VectorMath.swift, which the iPhone app uses too.)
//

import Foundation

/// (#1416) Which meaning matches to keep from a best-first list of cosines. A short query ("pasta recipe") against a
/// page title scores 0.65–0.90 on the real contextual embedder, and unrelated titles reach 0.84, so a fixed bar either
/// keeps noise or (the old 0.8) drops most right answers: on twelve everyday tabs 9 of 12 questions got nothing. A match
/// is kept when it clears the model's minimum, or when it stands out from the rest (`lead` above the score at
/// `referenceRank`, or above `candidateFloor` when there are fewer candidates); then every score within `window` of it.
nonisolated enum MeaningMatch {
    static let candidateFloor: Float = 0.70
    static let lead: Float = 0.06
    static let referenceRank = 4

    /// How many of `scores` (sorted best first) to keep.
    static func kept(_ scores: [Float], minimum: Float, window: Float) -> Int {
        guard let best = scores.first, best >= candidateFloor else { return 0 }
        let reference = scores.count > referenceRank ? scores[referenceRank] : candidateFloor
        guard best >= minimum || best - reference >= lead else { return 0 }
        let bar = max(candidateFloor, best - window)
        return scores.prefix { $0 >= bar }.count
    }

    /// Lower-cased words of at least three letters, a plural "s" dropped ("flights" → "flight").
    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).compactMap { raw -> String? in
            var word = String(raw)
            guard word.count >= 3 else { return nil }
            if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { word.removeLast() }
            return word
        })
    }

    /// (2026-12-21) Words that say nothing about a search's subject, on top of `AnswerQuestion.stopWords`.
    private static let fillerWords: Set<String> = [
        "can", "could", "should", "would", "will", "need", "want", "get", "make", "use", "using", "much", "many", "more", "most",
        "best", "good", "way", "you", "your", "not", "does", "doesn't", "don't", "can't", "isn't", "i'm", "if", "than", "then",
        "but", "so", "be", "been", "being", "by", "as", "into", "too", "very", "just", "like", "mean", "means", "someone",
        "anyone", "something", "without", "between", "before", "after", "take", "long", "new", "free", "am", "they", "them",
    ]

    /// (2026-12-21) Whether `text` and a page (its title and address words, what it is indexed by) have a word of the subject in
    /// common. The Command Bar needs it for a History page found by meaning that nobody asked for: on the real embedder a
    /// similar score says little (32 everyday searches over 30 pages gave 9 right rows and 75 wrong ones, wrong pairs up to
    /// 0.889, right ones from 0.79, and no cut-off tells them apart). The History card's "By meaning" search, which the user
    /// turns on, keeps every match.
    static func sharesSubject(_ text: String, title: String, url: URL) -> Bool {
        let subject = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
            .filter { !fillerWords.contains($0) && !AnswerQuestion.stopWords.contains($0) }.joined(separator: " ")
        let subjectWords = words(subject)
        // Text without spaces between words (Japanese, Chinese) can't be compared this way: the score decides alone.
        if subject.unicodeScalars.contains(where: { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) }) { return true }
        var page = HistoryIndexText.titleText(title: title, url: url)
        // "flights to rome - Google Search": the search engine's name is not what that page was about.
        if let dash = title.range(of: " - ", options: .backwards), title.lowercased().hasSuffix(" search") {
            page = String(title[..<dash.lowerBound])
        }
        return !subjectWords.isDisjoint(with: words(page))
    }
}
