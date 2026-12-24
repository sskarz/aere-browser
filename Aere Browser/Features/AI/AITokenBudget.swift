//
//  AITokenBudget.swift
//  Aere Browser
//
//  (M16a) Fitting input into the model's context window. Pure and `nonisolated`: no model, no main actor.
//
//  Context window: 4,096 tokens on macOS 26, `SystemLanguageModel.contextSize` on 27 (8,192 on an M4 Pro). The model,
//  instructions, schema, prompt and answer all count.
//    input budget = context − instructions − schema − answer (max response tokens) − safety margin (64)
//  Token counts: `AIService.tokenCount` asks the model (`tokenCount(for:)`, macOS 26.4+, ~25 ms); everything
//  synchronous here uses `estimateTokens`, which errs high:
//    • CJK (Han, kana, Hangul): 1 token per character
//    • other non-Latin scripts (Cyrillic, Arabic, Thai, …): 1 token per 1.5 characters
//    • Latin, digits, punctuation, emoji: 1 token per 3.5 characters (Apple says 3–4 for Latin; real text measured 4.8)
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Foundation

nonisolated struct AITokenBudget: Sendable, Equatable {
    /// The model's context window (tokens).
    var contextSize: Int
    var instructionTokens = 0
    var schemaTokens = 0
    var answerTokens = 0
    var safetyMargin = AITokenBudget.defaultSafetyMargin

    static let defaultSafetyMargin = 64

    /// Tokens left for the prompt's data.
    var inputTokens: Int { max(0, contextSize - instructionTokens - schemaTokens - answerTokens - safetyMargin) }

    // MARK: Estimating

    /// A deliberately high estimate (see the file header).
    static func estimateTokens(_ text: String) -> Int {
        var cjk = 0, other = 0, latin = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            switch value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FA1F: cjk += 1
            case 0x0250...0x1FFF, 0x2C00...0x2DFF, 0xA640...0xA7FF, 0xFB00...0xFDFF, 0xFE70...0xFEFF: other += 1
            default: latin += 1
            }
        }
        return cjk + Int((Double(other) / 1.5).rounded(.up)) + Int((Double(latin) / 3.5).rounded(.up))
    }

    /// The text's longest prefix that estimates to at most `tokens` (cut at a character boundary).
    static func truncated(_ text: String, toTokens tokens: Int) -> String {
        guard tokens > 0 else { return "" }
        if estimateTokens(text) <= tokens { return text }
        var low = 0, high = text.count
        while low < high {
            let mid = (low + high + 1) / 2
            if estimateTokens(String(text.prefix(mid))) <= tokens { low = mid } else { high = mid - 1 }
        }
        return String(text.prefix(low))
    }

    // MARK: Chunking

    /// Splits `text` into pieces of at most `budget` tokens (by `measure`), at paragraph boundaries when it can, else
    /// sentence boundaries, else anywhere. Every chunk after the first starts with the previous chunk's last sentence
    /// (one overlapping sentence) when that is no more than a quarter of the budget. Text is never dropped or
    /// reordered; concatenating the chunks without their overlap gives the text back (whitespace normalised to single
    /// newlines between paragraphs).
    static func chunks(of text: String, budget: Int, measure: (String) -> Int = estimateTokens) -> [String] {
        let budget = max(1, budget)
        // Units: paragraphs, broken into sentences (and then characters) while they exceed the budget.
        var units: [String] = []
        for paragraph in text.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !paragraph.isEmpty {
            units.append(contentsOf: split(paragraph, within: budget, measure: measure))
        }
        guard !units.isEmpty else { return [] }

        var result: [String] = []
        var current: [String] = []
        var currentTokens = 0
        var overlap: String?
        func flush() {
            guard !current.isEmpty else { return }
            result.append(current.joined(separator: "\n"))
            let last = lastSentence(of: current.last!)
            overlap = measure(last) * 4 <= budget ? last : nil
            current = []
            currentTokens = 0
        }
        for unit in units {
            let cost = measure(unit) + 1
            if !current.isEmpty, currentTokens + cost > budget { flush() }
            if current.isEmpty, let carried = overlap, measure(carried) + cost + 1 <= budget {
                current.append(carried)
                currentTokens += measure(carried) + 1
            }
            current.append(unit)
            currentTokens += cost
        }
        flush()
        return result
    }

    /// `text` as pieces that each measure at most `budget`: whole, else by sentence, else by character count.
    private static func split(_ text: String, within budget: Int, measure: (String) -> Int) -> [String] {
        if measure(text) + 1 <= budget { return [text] }
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespaces), !sentence.isEmpty { sentences.append(sentence) }
        }
        if sentences.isEmpty { sentences = [text] }
        var pieces: [String] = []
        for sentence in sentences {
            if measure(sentence) + 1 <= budget { pieces.append(sentence); continue }
            // One sentence longer than the budget: cut by characters.
            var rest = Substring(sentence)
            while !rest.isEmpty {
                var low = 1, high = rest.count
                while low < high {
                    let mid = (low + high + 1) / 2
                    if measure(String(rest.prefix(mid))) + 1 <= budget { low = mid } else { high = mid - 1 }
                }
                pieces.append(String(rest.prefix(low)))
                rest = rest.dropFirst(low)
            }
        }
        // Several short sentences of one paragraph were split only because the paragraph was long: put neighbours
        // back together while they fit, so chunks are not one sentence each.
        var merged: [String] = []
        for piece in pieces {
            if let last = merged.last, measure(last + " " + piece) + 1 <= budget {
                merged[merged.count - 1] = last + " " + piece
            } else {
                merged.append(piece)
            }
        }
        return merged
    }

    private static func lastSentence(of text: String) -> String {
        var last = text
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .reverse]) { sentence, _, _, stop in
            if let sentence = sentence?.trimmingCharacters(in: .whitespaces), !sentence.isEmpty {
                last = sentence
                stop = true
            }
        }
        return last
    }

    // MARK: Packing

    /// One batch of `pack(_:budget:)`.
    struct Batch: Sendable, Equatable {
        /// Positions in the input list.
        var indices: [Int]
        /// The lines, in the same order (an over-long line is truncated to the budget).
        var lines: [String]
    }

    /// Packs short items (tab titles with their numbers, for Tidy Tabs) into batches of at most `budget` tokens, in
    /// order, a line costing its tokens plus one for the newline. An item longer than the budget on its own is
    /// truncated to fit (it never makes an empty or oversized batch). `maxItems` caps a batch's length.
    static func pack(_ items: [String], budget: Int, maxItems: Int = .max,
                     measure: (String) -> Int = estimateTokens) -> [Batch] {
        let budget = max(2, budget)
        var batches: [Batch] = []
        var current = Batch(indices: [], lines: [])
        var used = 0
        for (index, item) in items.enumerated() {
            var line = item
            if measure(line) + 1 > budget { line = truncated(line, toTokens: budget - 1) }
            let cost = measure(line) + 1
            if !current.indices.isEmpty, used + cost > budget || current.indices.count >= maxItems {
                batches.append(current)
                current = Batch(indices: [], lines: [])
                used = 0
            }
            current.indices.append(index)
            current.lines.append(line)
            used += cost
        }
        if !current.indices.isEmpty { batches.append(current) }
        return batches
    }
}
