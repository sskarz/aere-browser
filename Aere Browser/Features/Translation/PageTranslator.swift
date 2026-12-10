//
//  PageTranslator.swift
//  Aere Browser
//
//  (M12d) What translates page text, on this Mac only:
//    • `PageTranslator`: the protocol the manager talks to (status of a language pair, translate a batch, and
//      ask for a language download).
//    • `AppleTranslator` (the app): Apple's Translation framework. `LanguageAvailability().status(from:to:)` says
//      whether a pair is installed, can be downloaded, or isn't supported; `TranslationSession(installedSource:
//      target:)` (macOS 26) translates with installed languages only, so it never shows UI or downloads by
//      itself. A download needs a session from SwiftUI's `.translationTask`, whose `prepareTranslation()` shows
//      the system's download sheet: `requestDownload` hosts a 1 × 1 SwiftUI view with that modifier in the
//      browser window for the length of the request. None of this runs under tests.
//    • `FakePageTranslator` (the XCTest host and `--ui-testing`): deterministic word tables (French, German,
//      Spanish → English), an injectable status per pair, delay, failure and download answer, and counters.
//  `TranslationLanguage` normalises language codes and names them.
//

import AppKit
import Foundation
import NaturalLanguage
import os
import SwiftUI
import Translation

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

/// Translates page text on this Mac. Every method may be called from any task; batches keep their order (one
/// output string per input string).
protocol PageTranslator: AnyObject, Sendable {
    nonisolated func status(from source: String, to target: String) async -> TranslationAvailability
    nonisolated func translate(_ texts: [String], from source: String, to target: String) async throws -> [String]
    /// Asks to download the languages of a pair (the system shows its own sheet in the app). True when the pair
    /// is installed afterwards.
    @MainActor func requestDownload(from source: String, to target: String, in window: NSWindow?) async -> Bool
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

// MARK: - Apple's Translation framework (the app)

/// Holds one `TranslationSession` per installed pair (sessions aren't Sendable, so they stay in this actor).
private actor AppleTranslationSessions {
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
}

/// The app's translator: Apple's on-device Translation framework. **Not run by any E2E test** (tests use
/// `FakePageTranslator`, so no model is ever downloaded and no system sheet appears).
nonisolated final class AppleTranslator: PageTranslator {
    private let sessions = AppleTranslationSessions()

    func status(from source: String, to target: String) async -> TranslationAvailability {
        let status = await LanguageAvailability().status(from: Locale.Language(identifier: source),
                                                         to: Locale.Language(identifier: target))
        switch status {
        case .installed: return .installed
        case .supported: return .downloadable
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }

    func translate(_ texts: [String], from source: String, to target: String) async throws -> [String] {
        try await sessions.translate(texts, from: source, to: target)
    }

    /// SwiftUI's `.translationTask` is the only public way to get a session that may download languages
    /// (`TranslationSession.canRequestDownloads`). A 1 × 1 clear SwiftUI view carrying the modifier is added to the
    /// window's content view; its task calls `prepareTranslation()`, which shows the system's download sheet on
    /// that window and returns when the user downloads or cancels. The view is removed afterwards.
    @MainActor func requestDownload(from source: String, to target: String, in window: NSWindow?) async -> Bool {
        guard let content = window?.contentView else { return false }
        let configuration = TranslationSession.Configuration(source: Locale.Language(identifier: source),
                                                             target: Locale.Language(identifier: target))
        let finished: Bool = await withCheckedContinuation { continuation in
            let once = TranslationDownloadView.Once()
            let finish: @MainActor (Bool) -> Void = { ok in
                guard !once.done else { return }
                once.done = true
                continuation.resume(returning: ok)
            }
            let host = NSHostingView(rootView: TranslationDownloadView(configuration: configuration, onDone: finish))
            host.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            host.identifier = NSUserInterfaceItemIdentifier("aere.translationDownloadHost")
            host.setAccessibilityElement(false)
            content.addSubview(host)
            TranslationDownloadView.hosts.append(host)
            // If SwiftUI never runs the task (or the sheet never answers), the request ends as "not downloaded"
            // instead of leaving the card waiting for ever.
            DispatchQueue.main.asyncAfter(deadline: .now() + TranslationDownloadView.timeout) {
                MainActor.assumeIsolated { finish(false) }
            }
        }
        TranslationDownloadView.hosts.forEach { $0.removeFromSuperview() }
        TranslationDownloadView.hosts.removeAll()
        await sessions.reset()
        guard finished else { return false }
        return await status(from: source, to: target) == .installed
    }
}

/// Runs `prepareTranslation()` in a `.translationTask` (see `AppleTranslator.requestDownload`).
private struct TranslationDownloadView: View {
    @MainActor static var hosts: [NSView] = []
    /// How long a download request may take before it counts as not downloaded (the user may be on a slow link).
    static let timeout: TimeInterval = 600

    @MainActor final class Once { var done = false }

    let configuration: TranslationSession.Configuration
    let onDone: @MainActor (Bool) -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                do {
                    try await session.prepareTranslation()
                    await onDone(true)
                } catch {
                    await onDone(false)
                }
            }
    }
}

// MARK: - Fake (tests)

/// A deterministic stand-in for Apple's translator, used under the XCTest host and `--ui-testing`: no
/// Translation framework call, no model, no sheet. French, German and Spanish words it knows become English
/// (keeping a leading capital); unknown words are wrapped as `⟦word⟧`; punctuation, digits and spaces stay. Any
/// other target gives `[target] original`. Status per pair, a delay per batch, a failure after N batches and the
/// download answer are injectable; batches and characters are counted.
nonisolated final class FakePageTranslator: PageTranslator, @unchecked Sendable {
    struct Configuration: Sendable {
        /// "fr>en" → status; pairs not listed get `defaultStatus`.
        var statuses: [String: TranslationAvailability] = [:]
        var defaultStatus: TranslationAvailability = .installed
        /// Seconds each batch takes.
        var delay: TimeInterval = 0
        /// Batches that succeed before every later one throws (nil: never fails).
        var failAfterBatches: Int?
        var failureReason = "The translation model stopped responding."
        /// What a download request comes to (true: the pair is installed afterwards).
        var downloadSucceeds = true
        /// (QA) Stands in for the word tables: gets each batch and returns what the "model" answered, any number
        /// of strings with any text (wrong counts, empty strings, markup). Nil: the word tables.
        var transform: (@Sendable ([String]) -> [String])?
    }

    struct Counters: Sendable, Equatable {
        var batches = 0
        var characters = 0
        var strings = 0
        var failedBatches = 0
        var statusChecks = 0
        var downloadRequests: [String] = []
        /// The largest batch seen (strings).
        var largestBatch = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: (configuration: Configuration(), counters: Counters()))

    var configuration: Configuration {
        get { state.withLock { $0.configuration } }
        set { state.withLock { $0.configuration = newValue } }
    }

    var counters: Counters { state.withLock { $0.counters } }

    func resetCounters() { state.withLock { $0.counters = Counters() } }

    func setStatus(_ status: TranslationAvailability, from source: String, to target: String) {
        state.withLock { $0.configuration.statuses["\(source)>\(target)"] = status }
    }

    func status(from source: String, to target: String) async -> TranslationAvailability {
        state.withLock { box in
            box.counters.statusChecks += 1
            if source == target { return .unsupported }
            return box.configuration.statuses["\(source)>\(target)"] ?? box.configuration.defaultStatus
        }
    }

    func translate(_ texts: [String], from source: String, to target: String) async throws -> [String] {
        let configuration = configuration
        if configuration.delay > 0 { try? await Task.sleep(for: .seconds(configuration.delay)) }
        let failed: Bool = state.withLock { box in
            let status = source == target ? TranslationAvailability.unsupported
                : box.configuration.statuses["\(source)>\(target)"] ?? box.configuration.defaultStatus
            if status != .installed { box.counters.failedBatches += 1; return true }
            if let limit = box.configuration.failAfterBatches, box.counters.batches >= limit {
                box.counters.failedBatches += 1
                return true
            }
            box.counters.batches += 1
            box.counters.strings += texts.count
            box.counters.characters += texts.reduce(0) { $0 + $1.count }
            box.counters.largestBatch = max(box.counters.largestBatch, texts.count)
            return false
        }
        if failed { throw TranslationFailure(reason: configuration.failureReason) }
        if let transform = configuration.transform { return transform(texts) }
        // The word mapping runs off the main actor, like a real model would.
        return await Task.detached(priority: .userInitiated) {
            texts.map { Self.fakeTranslation($0, from: source, to: target) }
        }.value
    }

    @MainActor func requestDownload(from source: String, to target: String, in window: NSWindow?) async -> Bool {
        let succeeds: Bool = state.withLock { box in
            box.counters.downloadRequests.append("\(source)>\(target)")
            if box.configuration.downloadSucceeds { box.configuration.statuses["\(source)>\(target)"] = .installed }
            return box.configuration.downloadSucceeds
        }
        try? await Task.sleep(for: .milliseconds(50))
        return succeeds
    }

    static let words: [String: [String: String]] = [
        "fr": ["bonjour": "hello", "le": "the", "la": "the", "les": "the", "monde": "world", "et": "and", "chat": "cat",
               "chien": "dog", "est": "is", "sur": "on", "maison": "house", "livre": "book", "rouge": "red", "bleu": "blue",
               "petit": "small", "grand": "big", "je": "I", "suis": "am", "nous": "we", "un": "a", "une": "a", "de": "of",
               "bienvenue": "welcome", "recherche": "search", "rechercher": "search", "nom": "name", "fermer": "close",
               "image": "picture", "merci": "thanks", "page": "page", "texte": "text", "nouveau": "new",
               "nouvelle": "new", "paragraphe": "paragraph", "ligne": "line", "jour": "day", "dans": "in", "avec": "with",
               "pour": "for", "il": "he", "elle": "she", "dort": "sleeps", "mange": "eats", "pomme": "apple",
               "jardin": "garden", "ville": "city", "beau": "beautiful", "belle": "beautiful", "très": "very",
               "aussi": "also", "titre": "title", "article": "article", "message": "message", "votre": "your",
               "courriel": "email", "envoyer": "send", "menu": "menu", "accueil": "home", "lien": "link"],
        "de": ["hallo": "hello", "welt": "world", "der": "the", "die": "the", "das": "the", "und": "and", "katze": "cat",
               "hund": "dog", "ist": "is", "haus": "house", "buch": "book", "rot": "red", "guten": "good", "tag": "day",
               "willkommen": "welcome", "suche": "search", "suchen": "search", "schließen": "close", "bild": "picture",
               "danke": "thanks", "neu": "new", "neue": "new", "absatz": "paragraph", "zeile": "line", "ein": "a",
               "eine": "a", "im": "in the", "auf": "on", "mit": "with", "für": "for", "sehr": "very", "schön": "beautiful",
               "garten": "garden", "stadt": "city", "schläft": "sleeps", "apfel": "apple", "auch": "also",
               "titel": "title", "seite": "page", "text": "text"],
        "es": ["hola": "hello", "mundo": "world", "el": "the", "la": "the", "los": "the", "las": "the", "y": "and",
               "gato": "cat", "perro": "dog", "es": "is", "casa": "house", "libro": "book", "rojo": "red",
               "buenos": "good", "días": "days", "bienvenido": "welcome", "bienvenida": "welcome", "buscar": "search",
               "cerrar": "close", "imagen": "picture", "gracias": "thanks", "nuevo": "new", "nueva": "new",
               "párrafo": "paragraph", "línea": "line", "un": "a", "una": "a", "en": "in", "con": "with",
               "para": "for", "muy": "very", "bonito": "beautiful", "jardín": "garden", "ciudad": "city",
               "duerme": "sleeps", "manzana": "apple", "también": "also", "título": "title", "página": "page",
               "texto": "text", "de": "of"],
    ]

    /// The fake's translation of one string (pure; see the type's comment).
    static func fakeTranslation(_ text: String, from source: String, to target: String) -> String {
        if source == target { return text }
        guard target == "en" else { return "[\(target)] \(text)" }
        let table = words[source] ?? [:]
        var output = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            if let mapped = table[word.lowercased()] {
                output += word.first?.isUppercase == true ? mapped.prefix(1).uppercased() + mapped.dropFirst() : mapped
            } else {
                output += "⟦\(word)⟧"
            }
            word = ""
        }
        for character in text {
            if character.isLetter {
                word.append(character)
            } else {
                flush()
                output.append(character)
            }
        }
        flush()
        return output
    }
}
