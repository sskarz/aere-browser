//
//  ListenPlan.swift
//  Aere Browser
//
//  (Reading round 2026-12-10, Listen to Page) What is read aloud, built off the main actor: the page's paragraphs
//  split into sentences with `NLTokenizer`. Paragraphs come from Reader's extraction (`ReaderContent`: the article
//  root only, no navigation / footers / asides / furniture / hidden text) when the page is an article, else from the
//  AI page text's rendered-text walk (`AIPageTextExtraction.fallbackScript`, which skips nav, footer, forms and
//  hidden text too). Both are read in Aere's "aere" content world, so the page's own scripts can't change them.
//  At most `AIPageTextExtraction.maxCharacters` (200,000) characters are planned. A sentence keeps its block index
//  and its range in that block's text, so the Reader card can mark the sentence being read.
//

import Foundation
import NaturalLanguage

nonisolated struct ListenPlan: Sendable, Equatable {
    struct Sentence: Sendable, Equatable {
        var text: String
        /// Index into `paragraphs`.
        var paragraph: Int
        /// The Reader block it came from (nil: the title, or a page read through the fallback walk).
        var block: Int?
        /// The sentence's range in that block's text (UTF-16), for the Reader card's mark.
        var range: NSRange
    }

    struct Paragraph: Sendable, Equatable {
        var block: Int?
        var firstSentence: Int
        var sentenceCount: Int
    }

    var title: String
    var sentences: [Sentence]
    var paragraphs: [Paragraph]
    /// The Reader blocks' texts the plan was made from (empty for the fallback walk): the Reader card marks a
    /// sentence only when its own block text is the same.
    var readerBlocks: [String]
    var characterCount: Int
    /// The page had more text than `AIPageTextExtraction.maxCharacters`; the rest isn't read.
    var wasCapped: Bool

    /// The longest utterance: a "sentence" longer than this (a page without punctuation) is cut at word boundaries.
    static let maxSentenceLength = 600

    /// The plan for an article (Reader content) or, without one, the fallback walk's lines. Nil when there is
    /// nothing to read.
    static func make(reader: ReaderContent?, fallback: String?, pageTitle: String, language: String) -> ListenPlan? {
        var sources: [(block: Int?, text: String)] = []
        var readerBlocks: [String] = []
        var title = pageTitle
        if let reader, !reader.blocks.isEmpty {
            if !reader.title.isEmpty { title = reader.title }
            let heading = AIPageTextExtraction.cleanLine(reader.title, maxLength: 500)
            if !heading.isEmpty { sources.append((nil, heading)) }
            readerBlocks = reader.blocks.map(\.text)
            for (index, block) in reader.blocks.enumerated() { sources.append((index, block.text)) }
        } else if let fallback {
            let (text, _) = AIPageTextExtraction.clean(fallback, maxCharacters: AIPageTextExtraction.maxCharacters + 1)
            for line in text.split(separator: "\n") { sources.append((nil, String(line))) }
        }
        let tokenizer = NLTokenizer(unit: .sentence)
        let primary = ListenLanguage.primary(language)
        if !primary.isEmpty { tokenizer.setLanguage(NLLanguage(rawValue: primary)) }

        var sentences: [Sentence] = []
        var paragraphs: [Paragraph] = []
        var total = 0
        var capped = false
        for source in sources {
            var text = source.text
            let length = (text as NSString).length
            guard length > 0 else { continue }
            if total + length > AIPageTextExtraction.maxCharacters {
                capped = true
                let room = AIPageTextExtraction.maxCharacters - total
                guard room > 200 else { break }
                text = String((text as NSString).substring(to: room))
            }
            total += (text as NSString).length
            let pieces = split(text, with: tokenizer)
            guard !pieces.isEmpty else { if capped { break } else { continue } }
            let paragraph = paragraphs.count
            paragraphs.append(Paragraph(block: source.block, firstSentence: sentences.count, sentenceCount: pieces.count))
            for piece in pieces {
                sentences.append(Sentence(text: piece.text, paragraph: paragraph, block: source.block, range: piece.range))
            }
            if capped { break }
        }
        guard !sentences.isEmpty else { return nil }
        return ListenPlan(title: AIPageTextExtraction.cleanLine(title, maxLength: 300), sentences: sentences,
                          paragraphs: paragraphs, readerBlocks: readerBlocks, characterCount: total, wasCapped: capped)
    }

    /// `text`'s sentences (trimmed, with their UTF-16 ranges), skipping pieces with no letter or digit; long ones are
    /// cut at word boundaries into pieces of at most `maxSentenceLength`.
    static func split(_ text: String, with tokenizer: NLTokenizer) -> [(text: String, range: NSRange)] {
        tokenizer.string = text
        let ns = text as NSString
        var result: [(text: String, range: NSRange)] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            var nsRange = NSRange(range, in: text)
            trim(&nsRange, in: ns)
            guard nsRange.length > 0 else { return true }
            if nsRange.length <= maxSentenceLength {
                append(nsRange, in: ns, to: &result)
            } else {
                for piece in cut(nsRange, in: ns) { append(piece, in: ns, to: &result) }
            }
            return true
        }
        return result
    }

    private static func append(_ range: NSRange, in ns: NSString, to result: inout [(text: String, range: NSRange)]) {
        let piece = ns.substring(with: range)
        guard piece.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return }
        result.append((piece, range))
    }

    private static func trim(_ range: inout NSRange, in ns: NSString) {
        let whitespace = CharacterSet.whitespacesAndNewlines
        while range.length > 0, let scalar = Unicode.Scalar(ns.character(at: range.location)), whitespace.contains(scalar) {
            range.location += 1
            range.length -= 1
        }
        while range.length > 0, let scalar = Unicode.Scalar(ns.character(at: NSMaxRange(range) - 1)), whitespace.contains(scalar) {
            range.length -= 1
        }
    }

    /// A too-long range cut at the last space before each `maxSentenceLength` (or hard when there is none).
    private static func cut(_ range: NSRange, in ns: NSString) -> [NSRange] {
        var pieces: [NSRange] = []
        var start = range.location
        let end = NSMaxRange(range)
        while start < end {
            var stop = min(end, start + maxSentenceLength)
            if stop < end {
                let window = NSRange(location: start, length: stop - start)
                let space = ns.rangeOfCharacter(from: .whitespaces, options: .backwards, range: window)
                if space.location != NSNotFound, space.location > start + maxSentenceLength / 3 {
                    stop = space.location
                } else {
                    // A hard cut never splits a character (an emoji is two UTF-16 units, a flag four).
                    let composed = ns.rangeOfComposedCharacterSequence(at: stop)
                    if composed.location > start, composed.location < stop { stop = composed.location }
                }
            }
            var piece = NSRange(location: start, length: stop - start)
            trim(&piece, in: ns)
            if piece.length > 0 { pieces.append(piece) }
            start = stop
        }
        return pieces
    }
}
