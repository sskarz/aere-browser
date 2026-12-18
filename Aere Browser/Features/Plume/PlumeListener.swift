//
//  PlumeListener.swift
//  Aere Browser
//
//  (Plume, 2026-12-18) Where Plume's words come from.
//    • `PlumeSpeechListener`: the microphone through Apple's on-device recognizer (SpeechAnalyzer + SpeechTranscriber,
//      macOS 26). Partial ("volatile") words arrive while you talk and are shown at once; final words replace them.
//      Nothing is sent anywhere: the recognizer runs on this Mac (its language files may download once, through the
//      system). Audio is never kept.
//    • `PlumeScriptedListener`: the XCTest host and `--ui-testing`. Tests push partial and final words; the
//      microphone is never touched under tests.
//  The listener only hears. What the words mean is `PlumeIntentParser`; what happens is `PlumeController`.
//

import AVFoundation
import Foundation
import Speech

/// What the listener heard. `partial` is the whole utterance so far (a snapshot, not a delta).
enum PlumeHeard: Equatable {
    case partial(String)
    case final(String)
    case failed(PlumeListenFailure)
}

enum PlumeListenFailure: Error, Equatable {
    /// The person said no to the microphone (System Settings ▸ Privacy & Security ▸ Microphone).
    case microphoneDenied
    /// The recognizer doesn't support this Mac's language yet.
    case languageNotSupported
    /// The recognizer's language files aren't on this Mac and couldn't be fetched.
    case notReady
    /// Anything else (an error type name, never a message built from audio).
    case failed(String)

    /// A plain line for Plume's bubble.
    var line: String {
        switch self {
        case .microphoneDenied: "Aere needs the microphone to hear you (System Settings ▸ Privacy ▸ Microphone)"
        case .languageNotSupported: "I can't understand this Mac's language yet"
        case .notReady: "Speech isn't ready on this Mac yet"
        case .failed: "I couldn't listen just now"
        }
    }

    var code: String {
        switch self {
        case .microphoneDenied: "microphoneDenied"
        case .languageNotSupported: "languageNotSupported"
        case .notReady: "notReady"
        case .failed: "failed"
        }
    }
}

@MainActor
protocol PlumeListening: AnyObject {
    /// Called on the main actor for each partial / final result or failure.
    var onHeard: ((PlumeHeard) -> Void)? { get set }
    /// Starts hearing. Throws `PlumeListenFailure` when it can't.
    func start() async throws
    /// The person stopped talking: finish the words heard so far (a `.final` follows, possibly empty).
    func finish()
    /// Drop everything at once (Esc Esc); no `.final` follows.
    func cancel()
}

// MARK: - Tests

/// Under tests: words come from `hear(_:)`; `start` never touches the microphone.
@MainActor
final class PlumeScriptedListener: PlumeListening {
    var onHeard: ((PlumeHeard) -> Void)?
    private(set) var isListening = false
    private(set) var startCount = 0
    private var latest = ""
    /// Set to make the next `start` fail.
    var nextStartFailure: PlumeListenFailure?

    func start() async throws {
        startCount += 1
        if let failure = nextStartFailure {
            nextStartFailure = nil
            throw failure
        }
        latest = ""
        isListening = true
    }

    /// The words so far, as the real recognizer reports them (each call is the whole utterance).
    func hear(_ words: String) {
        guard isListening else { return }
        latest = words
        onHeard?(.partial(words))
    }

    func finish() {
        guard isListening else { return }
        isListening = false
        onHeard?(.final(latest))
    }

    func cancel() {
        isListening = false
        latest = ""
    }
}

// MARK: - The microphone

/// Apple's on-device recognizer on the default microphone (or, for play-tests, on a sound file instead).
@MainActor
final class PlumeSpeechListener: PlumeListening {
    var onHeard: ((PlumeHeard) -> Void)?
    /// (Play-tests) `--plume-audio-file=<path>` in the Dev build: each turn hears this file (a `say -o` recording)
    /// through the real recognizer instead of the microphone, which is never opened.
    let audioFile: URL?

    init(audioFile: URL? = nil) {
        self.audioFile = audioFile
    }

    /// The play-test sound file, Dev build only (the shipped app ignores the switch).
    static var audioFileFromLaunch: URL? {
        guard AereBuildIdentity.current.isDev else { return nil }
        let prefix = "--plume-audio-file="
        guard let raw = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) && $0.count > prefix.count })
        else { return nil }
        return URL(fileURLWithPath: String(raw.dropFirst(prefix.count)))
    }
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    /// Final text of earlier segments of this utterance (the recognizer finalizes in pieces).
    private var settled = ""
    /// The newest volatile text after `settled`.
    private var volatile = ""
    private var generation = 0
    /// `finish()` came while `start()` was still preparing: finish as soon as the microphone would start.
    private var finishRequested = false

    func start() async throws {
        // A `finish()` can arrive before this runs at all (a quick press and release): keep it.
        let finishedEarly = finishRequested
        cancel()
        finishRequested = finishedEarly
        generation += 1
        let mine = generation
        settled = ""
        volatile = ""
        if audioFile == nil {
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw PlumeListenFailure.microphoneDenied }
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw PlumeListenFailure.languageNotSupported
        }
        // `.fastResults` too: with `.volatileResults` alone the recognizer held every word back until the input ended
        // (checked 2026-12-18 on macOS 27.2 with audio fed in real time), so the bubble showed nothing while you talked.
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw PlumeListenFailure.notReady
        }
        guard mine == generation, !finishRequested else { return endedWhilePreparing(mine) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw PlumeListenFailure.notReady
        }
        guard mine == generation, !finishRequested else { return endedWhilePreparing(mine) }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try? await analyzer.prepareToAnalyze(in: format)
        guard mine == generation, !finishRequested else { return endedWhilePreparing(mine) }
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.analyzer = analyzer
        input = continuation
        resultsTask = Task { @MainActor [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self, mine == self.generation else { return }
                    let text = String(result.text.characters)
                    if result.isFinal {
                        self.settled = Self.join(self.settled, text)
                        self.volatile = ""
                    } else {
                        self.volatile = text
                    }
                    self.onHeard?(.partial(Self.join(self.settled, self.volatile)))
                }
                guard let self, mine == self.generation else { return }
                self.onHeard?(.final(Self.join(self.settled, self.volatile)))
            } catch {
                guard let self, mine == self.generation else { return }
                self.onHeard?(.failed(.failed(String(describing: type(of: error)))))
            }
        }
        do {
            try await analyzer.start(inputSequence: stream)
            // Never open the microphone for a turn that was stopped (Esc, a stray tap) or ended while preparing.
            guard mine == generation, self.analyzer === analyzer else { return }  // finished during `start`
            if finishRequested {
                finish()
                return
            }
            if let audioFile {
                try feed(audioFile, into: continuation, format: format)
            } else {
                try startMicrophone(into: continuation, format: format)
            }
        } catch {
            cancel()
            throw (error as? PlumeListenFailure) ?? PlumeListenFailure.failed(String(describing: type(of: error)))
        }
    }

    /// The tap block runs on the audio thread, so it is built outside the main actor: convert and hand over, nothing else.
    nonisolated private static func installTap(on node: AVAudioInputNode, micFormat: AVAudioFormat, format: AVAudioFormat,
                                               converter: AVAudioConverter,
                                               continuation: AsyncStream<AnalyzerInput>.Continuation) {
        node.installTap(onBus: 0, bufferSize: 2048, format: micFormat) { buffer, _ in
            let ratio = format.sampleRate / micFormat.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed {
                    status.pointee = .noDataNow
                    return nil
                }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 {
                continuation.yield(AnalyzerInput(buffer: out, bufferStartTime: nil))
            }
        }
    }

    /// Taps the default input, converts each buffer to the recognizer's format and feeds it.
    private func startMicrophone(into continuation: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) throws {
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let micFormat = node.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: micFormat, to: format) else {
            throw PlumeListenFailure.failed("AVAudioConverter")
        }
        Self.installTap(on: node, micFormat: micFormat, format: format, converter: converter, continuation: continuation)
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// (Play-tests) The whole file, converted to the recognizer's format, as if it had been said into the microphone.
    /// The input stays open until `finish()`, like a held ⌃⌥.
    private func feed(_ url: URL, into continuation: AsyncStream<AnalyzerInput>.Continuation, format: AVAudioFormat) throws {
        let file = try AVAudioFile(forReading: url)
        let fileFormat = file.processingFormat
        guard let converter = AVAudioConverter(from: fileFormat, to: format),
              let source = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw PlumeListenFailure.failed("AVAudioConverter")
        }
        try file.read(into: source)
        let capacity = AVAudioFrameCount(Double(source.frameLength) * format.sampleRate / fileFormat.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw PlumeListenFailure.failed("AVAudioPCMBuffer")
        }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .endOfStream
                return nil
            }
            fed = true
            status.pointee = .haveData
            return source
        }
        if let error { throw PlumeListenFailure.failed(error.domain) }
        continuation.yield(AnalyzerInput(buffer: out, bufferStartTime: nil))
    }

    /// The turn was stopped or ended before the microphone opened: say so with an empty final (if it was a finish).
    private func endedWhilePreparing(_ turn: Int) {
        guard turn == generation, finishRequested else { return }
        finishRequested = false
        onHeard?(.final(""))
    }

    func finish() {
        guard analyzer != nil else {
            finishRequested = true  // still preparing: `start` finishes as soon as it can
            return
        }
        stopMicrophone()
        input?.finish()
        input = nil
        if let analyzer {
            Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
        }
        analyzer = nil
    }

    func cancel() {
        generation += 1
        finishRequested = false
        stopMicrophone()
        input?.finish()
        input = nil
        resultsTask?.cancel()
        resultsTask = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
    }

    private func stopMicrophone() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    private static func join(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespaces)
        let right = b.trimmingCharacters(in: .whitespaces)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        return left + " " + right
    }
}
