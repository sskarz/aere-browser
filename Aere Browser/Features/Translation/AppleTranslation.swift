//
//  AppleTranslation.swift
//  Aere Browser
//
//  (M12d) Translating on the device with Apple's Translation framework: which pairs it can do, one session for each,
//  and `TranslationLanguage`, which normalises language codes, names them and recognises them. The Mac asks through
//  `PageTranslator`. The iPhone browser has this file by link.
//

import Foundation
import NaturalLanguage
// (Its session isn't marked Sendable, and the iPhone app is built in Swift 6 mode.)
@preconcurrency import Translation

/// Whether a language pair can be translated on this Mac.
nonisolated enum TranslationAvailability: String, Sendable, Equatable {
    /// Both languages are on this Mac: translation works offline at once.
    case installed
    /// Supported, but the languages have to be downloaded first (once, from Apple).
    case downloadable
    /// This Mac can't translate between these two languages.
    case unsupported
}

nonisolated struct TranslationFailure: Error, Sendable, Equatable {
    var reason: String
}

// MARK: - Languages

nonisolated enum TranslationLanguage {
    /// Targets the picker offers (the languages Apple's Translation framework supports on macOS 26), plus the
    /// current page's and preferred languages when they aren't listed.
    static let pickerLanguages = ["ar", "zh-Hans", "zh-Hant", "nl", "en", "fr", "de", "hi", "id", "it", "ja", "ko",
                                  "pl", "pt", "ru", "es", "th", "tr", "uk", "vi"]

    /// A BCP 47 tag as Aere compares languages: the primary language subtag in lower case ("fr-FR" → "fr",
    /// "EN_us" → "en"), except Chinese, which keeps its script ("zh-TW" → "zh-Hant", "zh" → "zh-Hans"). Nil for
    /// anything that isn't a language: empty, "und", "mul", "zxx", private use ("x-…"), digits, over-long text.
    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        guard !text.isEmpty, text.count <= 35 else { return nil }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { String($0) }
        let primary = parts[0].lowercased()
        guard (2...3).contains(primary.count), primary.allSatisfy({ $0.isASCII && $0.isLetter }),
              !["und", "mul", "zxx", "mis"].contains(primary) else { return nil }
        // (M12d QA, #146) Only real languages: `lang="xx"` or `lang="qq"` used to become a page "in xx", offered
        // for a translation this Mac could never do, instead of falling back to the recognizer. Old codes that
        // pages still use are mapped to today's ("iw" → "he").
        if let current = legacyCodes[primary] { return current }
        guard Locale.LanguageCode(primary).isISOLanguage else { return nil }
        if primary == "zh" {
            let rest = parts.dropFirst().map { $0.lowercased() }
            if rest.contains("hant") || rest.contains(where: { ["tw", "hk", "mo"].contains($0) }) { return "zh-Hant" }
            return "zh-Hans"
        }
        return primary
    }

    /// Withdrawn ISO 639 codes and what they became.
    private static let legacyCodes = ["iw": "he", "in": "id", "ji": "yi", "jw": "jv", "mo": "ro"]

    /// The language's English name ("fr" → "French", "zh-Hant" → "Chinese, Traditional"), or the code itself.
    static func name(_ code: String) -> String {
        let english = Locale(identifier: "en")
        let name = english.localizedString(forIdentifier: code) ?? english.localizedString(forLanguageCode: code)
        guard let name, !name.isEmpty else { return code }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// The user's first preferred language (System Settings ▸ Language & Region), normalised; English if none.
    static var systemPreferred: String {
        Locale.preferredLanguages.lazy.compactMap { normalized($0) }.first ?? "en"
    }

    /// Below this many letters NLLanguageRecognizer's guess isn't trusted.
    static let minimumLettersToRecognise = 20
    static let minimumConfidence = 0.5
    /// (#147) A declared `lang` is overridden only by a long sample the recognizer is sure about.
    static let minimumLettersToOverrideLang = 200
    static let minimumConfidenceToOverrideLang = 0.9

    /// NaturalLanguage's guess for `text` (normalised), when it is confident; nil for too little text. Pure, so
    /// callers run it off the main actor.
    /// Words with a digit in them (ids, hashes, codes such as "3f9a2c1e-…", "v2", "A4") are dropped first: they
    /// aren't language, and on a page with little else they swayed the guess (#143).
    static func recognise(_ text: String, minimumLetters: Int = TranslationLanguage.minimumLettersToRecognise,
                          minimumConfidence: Double = TranslationLanguage.minimumConfidence) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace })
            .filter { !$0.contains(where: { $0.isNumber }) }
            .joined(separator: " ")
        guard words.unicodeScalars.lazy.filter({ $0.properties.isAlphabetic }).prefix(minimumLetters).count
                >= minimumLetters else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= minimumConfidence else { return nil }
        return normalized(best.key.rawValue)
    }
}

// MARK: - Apple's Translation framework

/// Holds one `TranslationSession` per installed pair (sessions aren't Sendable, so they stay in this actor).
actor AppleTranslationSessions {
    private var sessions: [String: TranslationSession] = [:]

    func translate(_ texts: [String], from source: String, to target: String) async throws -> [String] {
        let key = "\(source)>\(target)"
        let session: TranslationSession
        if let cached = sessions[key] {
            session = cached
        } else {
            session = TranslationSession(installedSource: Locale.Language(identifier: source),
                                         target: Locale.Language(identifier: target))
            sessions[key] = session
        }
        let requests = texts.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }
        do {
            let responses = try await session.translations(from: requests)
            var output = texts
            for response in responses {
                if let id = response.clientIdentifier.flatMap(Int.init), output.indices.contains(id) {
                    output[id] = response.targetText
                }
            }
            return output
        } catch {
            // A session that failed (languages removed, model reset) is made again next time.
            sessions[key] = nil
            throw TranslationFailure(reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func reset() { sessions.removeAll() }

    nonisolated static func status(from source: String, to target: String) async -> TranslationAvailability {
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: source),
                                                         to: Locale.Language(identifier: target))
        switch status {
        case .installed: return .installed
        case .supported: return .downloadable
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }
}
