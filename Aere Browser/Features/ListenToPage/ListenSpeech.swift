//
//  ListenSpeech.swift
//  Aere Browser
//
//  (Reading round 2026-12-10, Listen to Page) The speech seam. `ListenToPage` speaks one sentence at a time through a
//  `ListenSpeechSynthesizer`:
//    • `SystemListenSynthesizer` wraps `AVSpeechSynthesizer` (real app only). Personal and novelty voices are never
//      listed, so nothing ever asks for Personal Voice access.
//    • `RecordingListenSynthesizer` is used under the XCTest host / `--ui-testing`: it records every utterance (text,
//      rate, speed, voice), pause / resume / stop, and makes no sound. A test "finishes" the current utterance with
//      `finishCurrent()` to move on, exactly as the real synthesizer's `didFinish` does.
//

import AVFoundation
import Foundation

/// One installed voice, as the player's voice picker lists it.
nonisolated struct ListenVoice: Equatable, Sendable {
    var identifier: String
    var name: String
    /// BCP 47, e.g. "en-US".
    var language: String
}

/// What is spoken next: one sentence.
nonisolated struct ListenUtterance: Equatable, Sendable {
    var text: String
    /// The playback speed the user chose (0.75–2×).
    var speed: Double
    /// `AVSpeechUtterance.rate` for that speed.
    var rate: Float
    var voiceIdentifier: String?
    var language: String
}

/// Speeds the player offers, and how one maps onto `AVSpeechUtterance.rate`.
nonisolated enum ListenSpeed {
    static let all: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static let normal: Double = 1

    /// The default rate times the speed, kept inside AVFoundation's range (2× is the maximum rate).
    static func rate(for speed: Double) -> Float {
        let rate = AVSpeechUtteranceDefaultSpeechRate * Float(speed)
        return min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
    }

    static func label(_ speed: Double) -> String {
        speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%g×", speed)
    }
}

@MainActor
protocol ListenSpeechSynthesizer: AnyObject {
    /// Installed voices for `language` (its primary subtag decides: "en" lists en-US, en-GB, …), the best match first.
    func voices(forLanguage language: String) -> [ListenVoice]
    /// Speaks one utterance; `onFinish` runs when it was spoken to the end (never after `stop()`).
    func speak(_ utterance: ListenUtterance, onFinish: @escaping @MainActor () -> Void)
    /// Pauses mid-utterance (at the next word); `resume()` goes on from there.
    func pause()
    func resume()
    /// Ends the current utterance without calling its `onFinish`.
    func stop()
}

nonisolated enum ListenLanguage {
    /// "en-GB" → "en", "zh-Hant" → "zh".
    static func primary(_ language: String) -> String {
        String(language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(language)).lowercased()
    }

    /// Sorts voices for `language`: same full code first (en-GB for an en-GB page), then the system's own region,
    /// then by name.
    static func ordered(_ voices: [ListenVoice], for language: String) -> [ListenVoice] {
        let primary = primary(language)
        let wanted = language.replacingOccurrences(of: "_", with: "-").lowercased()
        let regional = (Locale.current.region?.identifier).map { "\(primary)-\($0.lowercased())" }
        func rank(_ voice: ListenVoice) -> Int {
            let code = voice.language.lowercased()
            if code == wanted { return 0 }
            if code == regional { return 1 }
            return 2
        }
        return voices.filter { Self.primary($0.language) == primary }
            .sorted { (rank($0), $0.name) < (rank($1), $1.name) }
    }
}

// MARK: - Real synthesizer

@MainActor
final class SystemListenSynthesizer: NSObject, ListenSpeechSynthesizer, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var current: (id: ObjectIdentifier, onFinish: @MainActor () -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func voices(forLanguage language: String) -> [ListenVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.voiceTraits.contains(.isPersonalVoice) && !$0.voiceTraits.contains(.isNoveltyVoice)
        }
        return ListenLanguage.ordered(all.map { ListenVoice(identifier: $0.identifier, name: $0.name, language: $0.language) },
                                      for: language)
    }

    func speak(_ utterance: ListenUtterance, onFinish: @escaping @MainActor () -> Void) {
        stop()
        let spoken = AVSpeechUtterance(string: utterance.text)
        spoken.rate = utterance.rate
        spoken.voice = utterance.voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? AVSpeechSynthesisVoice(language: utterance.language)
        current = (ObjectIdentifier(spoken), onFinish)
        synthesizer.speak(spoken)
    }

    func pause() { synthesizer.pauseSpeaking(at: .word) }
    func resume() { synthesizer.continueSpeaking() }

    func stop() {
        current = nil
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.current, current.id == id else { return }
            self.current = nil
            current.onFinish()
        }
    }
}

// MARK: - Recording synthesizer (tests)

/// Under the XCTest host: records, never speaks.
@MainActor
final class RecordingListenSynthesizer: ListenSpeechSynthesizer {
    enum Event: Equatable { case speak(String), pause, resume, stop }

    /// Every utterance passed to `speak`, in order.
    private(set) var spoken: [ListenUtterance] = []
    private(set) var events: [Event] = []
    /// The utterance being "spoken" (nil after it finished or was stopped).
    private(set) var current: ListenUtterance?
    private(set) var isPaused = false
    private var onFinish: (@MainActor () -> Void)?

    static let testVoices: [ListenVoice] = [
        ListenVoice(identifier: "test.voice.en-US.ava", name: "Ava (Test)", language: "en-US"),
        ListenVoice(identifier: "test.voice.en-GB.daniel", name: "Daniel (Test)", language: "en-GB"),
        ListenVoice(identifier: "test.voice.fr-FR.amelie", name: "Amélie (Test)", language: "fr-FR"),
        ListenVoice(identifier: "test.voice.fr-CA.thomas", name: "Thomas (Test)", language: "fr-CA"),
        ListenVoice(identifier: "test.voice.de-DE.anna", name: "Anna (Test)", language: "de-DE"),
    ]

    /// How many times the voice list was asked for (the real one is not free; `ListenToPage` caches it).
    private(set) var voiceLookups = 0

    func voices(forLanguage language: String) -> [ListenVoice] {
        voiceLookups += 1
        return ListenLanguage.ordered(Self.testVoices, for: language)
    }

    func speak(_ utterance: ListenUtterance, onFinish: @escaping @MainActor () -> Void) {
        if current != nil { stop() }
        spoken.append(utterance)
        events.append(.speak(utterance.text))
        current = utterance
        isPaused = false
        self.onFinish = onFinish
    }

    func pause() {
        guard current != nil, !isPaused else { return }
        isPaused = true
        events.append(.pause)
    }

    func resume() {
        guard current != nil, isPaused else { return }
        isPaused = false
        events.append(.resume)
    }

    func stop() {
        guard current != nil else { return }
        current = nil
        isPaused = false
        onFinish = nil
        events.append(.stop)
    }

    /// The current utterance was spoken to its end (as `AVSpeechSynthesizerDelegate.didFinish`). Returns false when
    /// nothing is being spoken or it is paused.
    @discardableResult
    func finishCurrent() -> Bool {
        guard current != nil, !isPaused, let finish = onFinish else { return false }
        current = nil
        onFinish = nil
        finish()
        return true
    }
}
