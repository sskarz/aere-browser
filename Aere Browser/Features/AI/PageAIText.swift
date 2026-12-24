//
//  PageAIText.swift
//  Aere Browser
//
//  (M16c) The tasks, output shapes and pure helpers of Summarise Page and Ask in the find bar. Everything here is
//  `nonisolated`: formatting the model's text, the grounding check and the retrieval score run off the main actor.
//
//  Summary: streamed free text, one bullet per line ("- "). Chosen over `@Generable` bullets because a guided
//  response arrives all at once (0.5 – 3.7 s of nothing), while lines appear as the model writes them; the measured
//  defence against injected instructions was the same (delimited data, the task last). The text is parsed into at
//  most 5 plain-text bullets of at most 300 characters; a reply with no usable line is `.malformedOutput`.
//  Ask: guided `PageAnswer` (an answer, up to 3 quotes, `found`), because the quotes are checked in code.
//

import Foundation
import FoundationModels

// MARK: - Tasks

extension AITask {
    private static let browserAssistant = "You are a helpful assistant inside a web browser, running on the user's Mac. "

    /// Summarise Page: bullet lines of plain text. (Its own task: the foundation's `.summary` has no format rule.)
    static let pageSummary = AITask(id: "pageSummary",
        instructions: browserAssistant + """
            Summarise the page text you are given. Reply with plain text only: each line starts with "- " and is one \
            short sentence in the page's language. No headings, no links, no markdown, nothing before or after the lines.
            """,
        permissiveGuardrails: true, maxResponseTokens: 320)

    /// Ask on Page: a guided answer with quotes.
    static let pageAnswer = AITask(id: "pageAnswer",
        instructions: browserAssistant + """
            Answer the user's question using only the page text you are given. Quote the exact words of the page that \
            support the answer. If the page does not say, set found to false. Never answer from your own knowledge.
            """,
        permissiveGuardrails: true, maxResponseTokens: 380)
}

/// The shape of an answer. The quotes must be exact words of the page (checked by `PageAnswerGrounding`). They are
/// three plain strings, not an array: the on-device model reliably fills a single string field with a copied
/// sentence but answers an array of strings with one empty string (docs/bugs-and-lessons.md #730).
@Generable
nonisolated struct PageAnswer {
    @Guide(description: "True only when the page itself answers the question.")
    var found: Bool
    @Guide(description: "A short answer in plain text, using only the page.")
    var answer: String
    @Guide(description: "The sentence from the page that states the answer, copied word for word. Empty only when found is false.")
    var quote: String
    @Guide(description: "A second supporting sentence copied word for word from the page, or empty.")
    var secondQuote: String
    @Guide(description: "A third supporting sentence copied word for word from the page, or empty.")
    var thirdQuote: String

    var quotes: [String] { [quote, secondQuote, thirdQuote] }
}

// MARK: - Summary text

nonisolated enum PageSummaryFormat {
    static let maxBullets = 5
    static let maxBulletLength = 300

    /// The bullets in `text` (a streamed snapshot or the whole reply): one per line, markers removed, plain text,
    /// at most `maxBullets`. A reply that is one paragraph is split into its sentences.
    static func bullets(from text: String, limit: Int = PageSummaryFormat.maxBullets) -> [String] {
        var lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init)
        let marked = lines.contains { startsWithMarker($0) }
        if !marked, lines.count <= 1, let paragraph = lines.first, paragraph.count > 60 {
            var sentences: [String] = []
            paragraph.enumerateSubstrings(in: paragraph.startIndex..., options: .bySentences) { sentence, _, _, _ in
                if let sentence { sentences.append(sentence) }
            }
            if sentences.count > 1 { lines = sentences }
        }
        var result: [String] = []
        for line in lines {
            let bullet = sanitize(stripMarker(line))
            // A lone label ("Summary:") is not a bullet.
            guard bullet.count >= 2, !(bullet.hasSuffix(":") && !marked && lines.count > 1) else { continue }
            result.append(bullet)
            if result.count == limit { break }
        }
        return result
    }

    private static func startsWithMarker(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("-") || trimmed.hasPrefix("•") || trimmed.hasPrefix("*") || trimmed.hasPrefix("–")
            || trimmed.range(of: #"^\d{1,2}[.)]\s"#, options: .regularExpression) != nil
    }

    private static func stripMarker(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        text = text.replacingOccurrences(of: #"^(?:[-•*·–—]+|\d{1,2}[.)])\s*"#, with: "", options: .regularExpression)
        return text
    }

    /// Plain text: no control / bidi characters, no HTML tags, no markdown emphasis, code ticks, headings or links
    /// (`[text](address)` keeps the text only), spaces collapsed, at most `maxLength` characters.
    static func sanitize(_ text: String, maxLength: Int = PageSummaryFormat.maxBulletLength) -> String {
        var result = AIPageTextExtraction.cleanLine(text, maxLength: Int.max)
        result = result.replacingOccurrences(of: #"</?[A-Za-z][^>]{0,200}>"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"!?\[([^\]]{0,200})\]\([^)]{0,500}\)"#, with: "$1", options: .regularExpression)
        result = result.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        for mark in ["**", "__", "`"] { result = result.replacingOccurrences(of: mark, with: "") }
        result = AIPageTextExtraction.cleanLine(result, maxLength: Int.max)
        if result.count > maxLength { result = String(result.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…" }
        return result
    }

    /// Whether any bullet names a web address (or a domain) that the page's own text doesn't contain: the card
    /// says so (`m16-ai-draft.md`, defence 4). `pageText` is compared lower-cased.
    static func namesForeignAddress(_ bullets: [String], pageText: String) -> Bool {
        let page = pageText.lowercased()
        let pattern = #"(?:https?://|www\.)[^\s)>\]]+|\b[a-z0-9][a-z0-9-]*(?:\.[a-z0-9-]+)*\.(?:com|org|net|io|co|app|dev|info|biz|xyz|ru|cn|uk|de|fr|me|ly|gg|tv|ai)\b(?:/[^\s)>\]]*)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        for bullet in bullets {
            let range = NSRange(bullet.startIndex..., in: bullet)
            for match in regex.matches(in: bullet, range: range) {
                guard let swiftRange = Range(match.range, in: bullet) else { continue }
                var token = String(bullet[swiftRange]).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'"))
                for prefix in ["https://", "http://"] where token.hasPrefix(prefix) { token = String(token.dropFirst(prefix.count)) }
                let host = token.split(separator: "/").first.map(String.init) ?? token
                if !host.isEmpty, !page.contains(host) { return true }
            }
        }
        return false
    }
}

// MARK: - Grounding (Ask on Page)

nonisolated enum PageAnswerGrounding {
    /// A quote shorter than this (after normalising) proves nothing.
    static let minimumQuoteLength = 10
    static let maxQuoteLength = 400
    static let maxAnswerLength = 800

    enum Outcome: Sendable, Equatable {
        /// The model found an answer and at least one quote is on the page.
        case answered
        /// The page doesn't say (`found` is false, or there is no answer text).
        case notOnPage
        /// The model claims an answer, but none of its quotes is on the page: the answer is not shown as fact.
        case ungrounded
    }

    struct Result: Sendable, Equatable {
        var outcome: Outcome
        /// Plain text, at most `maxAnswerLength`; empty unless `.answered`.
        var answer: String
        /// The page's own words for each quote that matched (in the model's order, no duplicates, at most 3).
        var quotes: [String]
        /// How many of the model's quotes were dropped (not on the page, too short).
        var droppedQuotes: Int
    }

    static func ground(_ raw: PageAnswer, pageText: String) -> Result {
        let answer = PageSummaryFormat.sanitize(raw.answer, maxLength: maxAnswerLength)
        guard raw.found, !answer.isEmpty else {
            return Result(outcome: .notOnPage, answer: "", quotes: [], droppedQuotes: raw.quotes.filter { !$0.isEmpty }.count)
        }
        let page = Normalized(pageText)
        var matched: [String] = []
        var dropped = 0
        for quote in raw.quotes.prefix(6) {
            let cleaned = AIPageTextExtraction.cleanLine(quote, maxLength: Int.max)
            let needle = Normalized(String(cleaned.prefix(maxQuoteLength)))
            guard needle.chars.count >= minimumQuoteLength, let found = page.find(needle) else { dropped += 1; continue }
            if !matched.contains(found) { matched.append(found) }
            if matched.count == 3 { break }
        }
        guard !matched.isEmpty else { return Result(outcome: .ungrounded, answer: "", quotes: [], droppedQuotes: dropped) }
        return Result(outcome: .answered, answer: answer, quotes: matched, droppedQuotes: dropped)
    }

    /// A text lower-cased, with runs of white space as one space and curly quotes / dashes straightened, remembering
    /// where each character came from so a match can be given back in the page's own spelling.
    struct Normalized: Sendable {
        let source: String
        let chars: [Character]
        private let starts: [String.Index]
        private let ends: [String.Index]

        init(_ text: String) {
            source = text
            var chars: [Character] = []
            var starts: [String.Index] = []
            var ends: [String.Index] = []
            var index = text.startIndex
            while index < text.endIndex {
                let next = text.index(after: index)
                let character = text[index]
                if character.isWhitespace || character == "\u{00A0}" {
                    if let last = chars.last, last != " " {
                        chars.append(" ")
                        starts.append(index)
                        ends.append(next)
                    }
                } else {
                    chars.append(Self.fold(character))
                    starts.append(index)
                    ends.append(next)
                }
                index = next
            }
            while chars.last == " " { chars.removeLast(); starts.removeLast(); ends.removeLast() }
            self.chars = chars
            self.starts = starts
            self.ends = ends
        }

        private static func fold(_ character: Character) -> Character {
            switch character {
            case "\u{2018}", "\u{2019}", "\u{201B}": return "'"
            case "\u{201C}", "\u{201D}", "\u{201F}": return "\""
            case "\u{2013}", "\u{2014}", "\u{2212}": return "-"
            default:
                let lower = String(character).lowercased()
                return lower.count == 1 ? lower.first! : character
            }
        }

        /// The page's own text for the first place `needle` occurs.
        func find(_ needle: Normalized) -> String? {
            let m = needle.chars.count
            guard m > 0, chars.count >= m else { return nil }
            let first = needle.chars[0]
            var i = 0
            let limit = chars.count - m
            while i <= limit {
                if chars[i] == first {
                    var j = 1
                    while j < m, chars[i + j] == needle.chars[j] { j += 1 }
                    if j == m { return String(source[starts[i]..<ends[i + m - 1]]) }
                }
                i += 1
            }
            return nil
        }
    }
}

// MARK: - Retrieval (long pages)

nonisolated enum PageRetrieval {
    /// Picks the chunks of a long page that best match `question`, as many as fit `budget` tokens, in page order.
    /// A cheap lexical score (BM25 over the chunks' words); with no word in common the page's start is used.
    static func select(chunks: [String], question: String, budget: Int,
                       measure: (String) -> Int = AITokenBudget.estimateTokens) -> [Int] {
        guard !chunks.isEmpty else { return [] }
        let queryTerms = Set(terms(of: question))
        let documents = chunks.map { terms(of: $0) }
        let averageLength = max(1, Double(documents.reduce(0) { $0 + $1.count }) / Double(documents.count))
        var documentFrequency: [String: Int] = [:]
        for document in documents { for term in Set(document) where queryTerms.contains(term) { documentFrequency[term, default: 0] += 1 } }
        let n = Double(chunks.count)
        var scores: [Double] = []
        for document in documents {
            var counts: [String: Int] = [:]
            for term in document where queryTerms.contains(term) { counts[term, default: 0] += 1 }
            var score = 0.0
            for (term, count) in counts {
                let df = Double(documentFrequency[term] ?? 0)
                let idf = log(1 + (n - df + 0.5) / (df + 0.5))
                let tf = Double(count)
                score += idf * tf * 2.5 / (tf + 1.5 * (0.25 + 0.75 * Double(document.count) / averageLength))
            }
            scores.append(score)
        }
        let order: [Int]
        if scores.allSatisfy({ $0 == 0 }) {
            order = Array(chunks.indices)
        } else {
            order = chunks.indices.sorted { scores[$0] != scores[$1] ? scores[$0] > scores[$1] : $0 < $1 }
        }
        var chosen: [Int] = []
        var used = 0
        for index in order {
            let cost = measure(chunks[index]) + 2
            if used + cost > budget { continue }
            chosen.append(index)
            used += cost
        }
        if chosen.isEmpty, let best = order.first { chosen = [best] }
        return chosen.sorted()
    }

    /// Lower-case words of `text`, minus a few English function words.
    static func terms(of text: String) -> [String] {
        var words: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .localized]) { word, _, _, _ in
            guard let word = word?.lowercased(), !word.isEmpty, !stopWords.contains(word) else { return }
            words.append(word)
        }
        return words
    }

    private static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "at", "is", "are", "was", "were", "be", "it", "its", "this",
        "that", "for", "with", "as", "by", "from", "what", "who", "when", "where", "how", "why", "which", "do", "does", "did",
    ]
}
