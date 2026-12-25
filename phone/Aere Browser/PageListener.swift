//
//  PageListener.swift
//  Aere Browser (iPhone)
//
//  Listen to Page: the Mac's plan and voices (`ListenPlan`, `ListenSpeech`), one sentence after the other. One page at a time, also while
//  another tab is on screen or the phone is locked. Nothing is kept: the speed and the voice last until the app ends.
//

import AVFoundation
import AereBrowserKit
import Foundation
import MediaPlayer
import Observation
import WebKit

@Observable
final class PageListener {
    enum State { case preparing, playing, paused }

    /// The tab whose page is read.
    private(set) var tab: UUID?
    private(set) var state = State.preparing
    private(set) var plan: ListenPlan?
    private(set) var index = 0
    private(set) var title = ""
    private(set) var speed = ListenSpeed.normal
    private(set) var voices: [ListenVoice] = []
    private(set) var voice: String?

    /// Said when there is nothing to read.
    @ObservationIgnored var isEmpty: () -> Void = {}
    @ObservationIgnored private let synthesizer: any ListenSpeechSynthesizer = SystemListenSynthesizer()
    @ObservationIgnored private var chosen: [String: String] = [:]
    @ObservationIgnored private var language = "en"
    @ObservationIgnored private var page: URL?
    /// Of this reading. What an earlier one still says doesn't count.
    @ObservationIgnored private var turn = 0
    /// A sentence was begun, and is neither over nor stopped.
    @ObservationIgnored private var isSpeaking = false
    /// iOS paused it (a call), not the person.
    @ObservationIgnored private var isInterrupted = false
    /// Its name isn't written on the locked screen.
    private(set) var isPrivate = false
    @ObservationIgnored private var hasControls = false

    init() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] news in
            let kind = (news.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let goesOn = (news.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            MainActor.assumeIsolated { self?.interrupted(kind, goesOn: goesOn) }
        }
        // Headphones that are taken out: nobody else should hear it.
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] news in
            let isGone = (news.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            MainActor.assumeIsolated { if isGone { self?.pause() } }
        }
    }

    var sentence: ListenPlan.Sentence? { plan.flatMap { $0.sentences.indices.contains(index) ? $0.sentences[index] : nil } }

    func start(_ page: TabPage, title: String, isPrivate: Bool) {
        stop()
        let turn = turn, web = page.web, reader = page.reader
        (tab, state, index, plan, self.title, self.isPrivate, self.page) = (page.id, .preparing, 0, nil, title, isPrivate, web.backForwardList.currentItem?.url)
        Task { [weak self] in
            var found = reader, words: String?
            if found == nil { found = await page.article() }
            if found == nil { words = await Self.ask(web, AIPageTextExtraction.fallbackScript) as? String }
            let said = await Self.ask(web, "return document.documentElement.lang || ''") as? String ?? ""
            let text = found.map { $0.blocks.map(\.text).joined(separator: "\n") } ?? words ?? ""
            let (content, rest) = (found, words)
            let (language, plan) = await Task.detached(priority: .userInitiated) {
                // (Many sites say "en" whatever they are written in.)
                let language = AIPageTextExtraction.language(of: String(text.prefix(4000))) ?? (said.isEmpty ? Locale.preferredLanguages.first ?? "en" : said)
                return (language, ListenPlan.make(reader: content, fallback: rest, pageTitle: title, language: language))
            }.value
            guard let self, self.turn == turn else { return }
            guard let plan else {
                stop()
                return isEmpty()
            }
            self.language = language
            voices = synthesizer.voices(forLanguage: language)
            let mine = chosen[ListenLanguage.primary(language)]
            voice = voices.first { $0.identifier == mine }?.identifier
            self.plan = plan
            takeControls()
            if state == .preparing {
                state = .playing
                try? AVAudioSession.sharedInstance().setActive(true)
                speak()
            }
            tellPhone()
        }
    }

    static func ask(_ web: WKWebView, _ script: String) async -> Any? { try? await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .corner) }

    func stop() {
        turn += 1
        synthesizer.stop()
        (isSpeaking, isInterrupted) = (false, false)
        guard tab != nil else { return }
        (tab, plan, page) = (nil, nil, nil)
        guard hasControls else { return }
        let center = MPRemoteCommandCenter.shared()
        for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand, center.nextTrackCommand, center.previousTrackCommand] { command.removeTarget(nil) }
        hasControls = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // What played before may go on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Another page is there. (The same one again, or another place in it, changes nothing.)
    func moved(_ id: UUID, to url: URL?) {
        guard id == tab, Self.withoutPlace(url) != Self.withoutPlace(page) else { return }
        stop()
    }
    private static func withoutPlace(_ url: URL?) -> String? { url.map { String($0.absoluteString.prefix { $0 != "#" }) } }

    func toggle() { if state == .paused { play() } else { pause() } }

    func pause() {
        guard tab != nil, state != .paused else { return }
        state = .paused
        if isSpeaking { synthesizer.pause() }
        tellPhone()
    }

    func play() {
        guard tab != nil, state == .paused else { return }
        isInterrupted = false
        // (Paused before there was anything to read.)
        guard plan != nil else { return state = .preparing }
        state = .playing
        try? AVAudioSession.sharedInstance().setActive(true)
        if isSpeaking { synthesizer.resume() } else { speak() }
        tellPhone()
    }

    /// To the next paragraph, or back to where this one or the one before it begins.
    func skip(_ step: Int) {
        guard let plan, let sentence else { return }
        // (In the middle of a paragraph, back is to its own beginning.)
        let isInside = step < 0 && index > plan.paragraphs[sentence.paragraph].firstSentence + 1
        let next = max(0, sentence.paragraph + (isInside ? 0 : step))
        guard plan.paragraphs.indices.contains(next) else { return }
        index = plan.paragraphs[next].firstSentence
        again()
    }

    func setSpeed(_ new: Double) {
        speed = new
        again()
    }

    func setVoice(_ new: String?) {
        voice = new
        chosen[ListenLanguage.primary(language)] = new
        again()
    }

    private func again() {
        synthesizer.stop()
        isSpeaking = false
        if state == .playing { speak() }
        tellPhone()
    }

    private func speak() {
        guard let sentence else { return stop() }
        let turn = turn, now = index
        isSpeaking = true
        synthesizer.speak(ListenUtterance(text: sentence.text, speed: speed, rate: ListenSpeed.rate(for: speed), voiceIdentifier: voice, language: voices.first?.language ?? language)) { [weak self] in
            guard let self, self.turn == turn, index == now, let plan else { return }
            isSpeaking = false
            guard index + 1 < plan.sentences.count else { return stop() }
            index += 1
            if state == .playing { speak() }
        }
    }

    private func interrupted(_ kind: AVAudioSession.InterruptionType?, goesOn: Bool) {
        guard tab != nil else { return }
        if kind == .began, state == .playing {
            pause()
            isInterrupted = true
        } else if kind == .ended, isInterrupted {
            isInterrupted = false
            if goesOn { play() }
        }
    }

    // MARK: The locked screen, headphones

    private func takeControls() {
        guard !hasControls else { return }
        hasControls = true
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ act: @escaping @MainActor (PageListener) -> Void) {
            // (iOS doesn't say which thread it comes on.)
            command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in if let self { act(self) } }
                return .success
            }
        }
        on(center.playCommand) { $0.play() }
        on(center.pauseCommand) { $0.pause() }
        on(center.togglePlayPauseCommand) { $0.toggle() }
        on(center.nextTrackCommand) { $0.skip(1) }
        on(center.previousTrackCommand) { $0.skip(-1) }
    }

    private func tellPhone() {
        guard hasControls else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: isPrivate ? "Private Tab" : title,
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? 1.0 : 0.0,
        ]
    }
}
