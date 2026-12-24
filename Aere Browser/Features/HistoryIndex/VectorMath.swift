//
//  VectorMath.swift
//  Aere Browser
//
//  (M16d) The history index's vectors: unit-length Float vectors stored as half-precision (IEEE 754 binary16 bit patterns,
//  little endian, 2 bytes per value; ≈ 1 KB per page at 512 dimensions). The conversion is done by hand rather than with
//  `Float16` so the universal build also compiles for Intel. Cosine similarity of unit vectors is their dot product
//  (Accelerate).
//  The iPhone app uses this file too (docs/features/iphone-browser.md): nothing of the Mac app that isn't linked there too.
//

import Accelerate
import Foundation

nonisolated enum VectorMath {
    /// `values` scaled to unit length (a zero vector stays zero).
    static func normalized(_ values: [Float]) -> [Float] {
        var sum: Float = 0
        vDSP_svesq(values, 1, &sum, vDSP_Length(values.count))
        guard sum > 0 else { return values }
        var scale = 1 / sum.squareRoot()
        var result = [Float](repeating: 0, count: values.count)
        vDSP_vsmul(values, 1, &scale, &result, 1, vDSP_Length(values.count))
        return result
    }

    static func half(from value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF) - 127 + 15
        var mantissa = bits & 0x7FFFFF
        if value.isNaN { return sign | 0x7E00 }
        if exponent >= 0x1F { return sign | 0x7C00 }  // overflow (and infinity) → infinity
        if exponent <= 0 {
            if exponent < -10 { return sign }  // underflow → zero
            mantissa |= 0x800000
            let shift = UInt32(14 - exponent)
            var half = UInt16(mantissa >> shift)
            if (mantissa >> (shift - 1)) & 1 == 1 { half &+= 1 }
            return sign | half
        }
        var half = sign | UInt16(exponent << 10) | UInt16(mantissa >> 13)
        if mantissa & 0x1000 != 0 { half &+= 1 }  // round to nearest
        return half
    }

    static func float(fromHalf half: UInt16) -> Float {
        let sign = UInt32(half & 0x8000) << 16
        let exponent = UInt32((half >> 10) & 0x1F)
        let mantissa = UInt32(half & 0x3FF)
        if exponent == 0 {
            if mantissa == 0 { return Float(bitPattern: sign) }
            // Subnormal: normalise.
            var e: UInt32 = 127 - 15 + 1
            var m = mantissa
            while m & 0x400 == 0 { m <<= 1; e -= 1 }
            m &= 0x3FF
            return Float(bitPattern: sign | (e << 23) | (m << 13))
        }
        if exponent == 0x1F { return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13)) }
        return Float(bitPattern: sign | ((exponent + 127 - 15) << 23) | (mantissa << 13))
    }

    static func encode(_ values: [Float]) -> Data {
        var data = Data(count: values.count * 2)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt16.self)
            for (index, value) in values.enumerated() { out[index] = half(from: value).littleEndian }
        }
        return data
    }

    /// Decodes `data` into `buffer` (reused between rows); false when its length isn't `count` values.
    static func decode(_ data: Data, count: Int, into buffer: inout [Float]) -> Bool {
        guard data.count == count * 2 else { return false }
        if buffer.count != count { buffer = [Float](repeating: 0, count: count) }
        data.withUnsafeBytes { raw in
            let input = raw.bindMemory(to: UInt16.self)
            for index in 0..<count { buffer[index] = float(fromHalf: UInt16(littleEndian: input[index])) }
        }
        return true
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    /// FNV-1a of the text (a stable change detector for titles).
    static func hash(_ text: String) -> Int64 {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return Int64(bitPattern: value)
    }
}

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
