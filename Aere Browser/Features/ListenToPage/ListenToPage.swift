//
//  ListenToPage.swift
//  Aere Browser
//
//  (Reading round 2026-12-10) Listen to Page (Safari's "Listen to Page", Edge's Read Aloud). One session for the whole
//  app (one voice speaks at a time):
//    • Start: page right-click "Listen to Page" (`aere.menu.listenToPage`), the Reader card's Listen button
//      (`aere.readerListenButton`), or `ListenToPage.perform(in:)` (for the Command Bar / View menu). The Peek page
//      when a Peek is open, else the focused tab.
//    • What is read: `ListenPlan` (Reader's article blocks, else the rendered-text walk), planned off the main actor,
//      spoken one sentence at a time (never the whole queue at once) in the page's language
//      (`TabWebState.pageLanguage`, else the system language).
//    • The player card (`ListenPlayerView`, `aere.listenPlayer`) sits at the bottom of the page card of the window it
//      started in: play / pause, previous / next paragraph, speed 0.75–2×, voice, close.
//    • It follows the page: a navigation of that tab to another page stops it; closing the tab (or its window) stops
//      it; switching tabs keeps it speaking (`speakingTabID` says which tab); muting the tab pauses it and unmuting
//      resumes what the mute paused. With the Reader card open on that page, the sentence being read is marked there.
//    • Nothing is stored (incognito included); speed and voice choices last until the app quits.
//

import AppKit
import Foundation
import WebKit

@MainActor
@Observable
final class ListenToPage {
    static let shared = ListenToPage()

    enum Status: String { case idle, preparing, playing, paused }

    /// Why the last session ended (tests and the docs).
    enum StopReason: String { case user, closed, navigated, tabClosed, windowClosed, finished, nothingToRead, replaced }

    /// The tab being read (playing, paused or still preparing), nil when nothing is. Observable: the Reader card follows it.
    private(set) var speakingTabID: UUID?
    private(set) var status = Status.idle
    /// The sentence being read (index into `plan.sentences`).
    private(set) var index = 0
    private(set) var plan: ListenPlan?
    private(set) var language = "en"
    /// The voice the next utterance uses (nil: the system's default for `language`).
    private(set) var voiceIdentifier: String?
    /// The playback speed (0.75–2×); it lasts until the app quits.
    private(set) var speed = ListenSpeed.normal
    /// The tab's title when the session started (the player shows it).
    private(set) var title = ""
    /// The tab is muted, so the session waits (`status == .paused`).
    private(set) var isPausedByMute = false

    @ObservationIgnored private(set) var lastStopReason: StopReason?
    /// Main-thread milliseconds spent between the request and the first utterance (the extraction and the planning
    /// run elsewhere), the wall-clock milliseconds to the first utterance, and the plan's size (tests, docs).
    @ObservationIgnored private(set) var lastStartMetrics: (mainThreadMilliseconds: Double, totalMilliseconds: Double,
                                                              sentences: Int, characters: Int)?

    @ObservationIgnored private(set) var synthesizer: ListenSpeechSynthesizer
    @ObservationIgnored private weak var tab: WebKitTab?
    @ObservationIgnored private(set) weak var browser: BrowserWindowController?
    @ObservationIgnored private(set) var player: ListenPlayerView?
    @ObservationIgnored private var pageURL: URL?
    @ObservationIgnored private var generation = 0
    /// An utterance was handed to the synthesizer and has neither finished nor been stopped.
    @ObservationIgnored private var utteranceInFlight = false
    @ObservationIgnored private var closeToken: UUID?
    @ObservationIgnored private var windowCloseObserver: NSObjectProtocol?
    @ObservationIgnored private var muteLoop: ObservationLoop?
    @ObservationIgnored private var lastMuted = false
    /// The voice chosen per language (primary subtag).
    @ObservationIgnored private var voiceChoices: [String: String] = [:]
    @ObservationIgnored private var voiceCache: (language: String, voices: [ListenVoice])?

    private init() {
        synthesizer = AereLaunchOptions.current.isUITesting || AereLaunchOptions.current.isXCTestHost
            ? RecordingListenSynthesizer() : SystemListenSynthesizer()
    }

    // MARK: Entry points

    /// Listen to the page in front of `browser` (the Peek page, else the focused tab). On the tab already being read,
    /// pauses or resumes instead. For the Command Bar / View menu; refused (beep) with no page.
    @discardableResult
    static func perform(in browser: BrowserWindowController) -> Bool {
        guard let tab = (browser.peek?.tab ?? browser.selectedTab) as? WebKitTab, canListen(to: tab) else {
            AereSound.beep()
            return false
        }
        let shared = ListenToPage.shared
        if shared.speakingTabID == tab.id {
            shared.togglePlayPause()
        } else {
            shared.start(tab: tab, in: browser)
        }
        return true
    }

    /// A loaded web page (http or https) can be read.
    static func canListen(to tab: WebKitTab) -> Bool {
        guard !tab.isClosed, tab.webView != nil, let scheme = tab.state.url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Starts reading `tab` in `browser` (stops any other session first). `reader`: the content the Reader card shows,
    /// read as is (no second extraction).
    func start(tab: WebKitTab, in browser: BrowserWindowController, reader: ReaderContent? = nil) {
        stop(.replaced)
        generation += 1
        let token = generation
        let requested = ContinuousClock.now
        var mainThread = Duration.zero
        let began = ContinuousClock.now
        self.tab = tab
        self.browser = browser
        speakingTabID = tab.id
        status = .preparing
        title = tab.state.displayTitle
        pageURL = tab.webView?.url ?? tab.state.url
        language = tab.state.pageLanguage ?? Locale.preferredLanguages.first ?? "en"
        voiceCache = nil
        let voices = installedVoices(for: language)
        let chosen = voiceChoices[ListenLanguage.primary(language)]
        voiceIdentifier = voices.first { $0.identifier == chosen }?.identifier ?? voices.first?.identifier
        index = 0
        plan = nil
        showPlayer(in: browser)
        watch(tab, in: browser)
        mainThread += ContinuousClock.now - began
        let language = self.language
        let pageTitle = tab.state.title
        Task { @MainActor [weak self, weak tab] in
            var readerJSON: Any?
            var fallback: String?
            if reader == nil, let tab {
                readerJSON = await tab.evaluateInAereWorld(ReaderExtraction.extractionScript)
                if readerJSON == nil || readerJSON is NSNull {
                    fallback = await tab.evaluateInAereWorld(AIPageTextExtraction.fallbackScript) as? String
                }
            }
            guard let self, self.generation == token else { return }
            nonisolated(unsafe) let json = readerJSON
            let made = await Task.detached(priority: .userInitiated) { () -> ListenPlan? in
                let content = reader ?? (json as? [String: Any]).flatMap(ReaderContent.init(json:))
                return ListenPlan.make(reader: content, fallback: fallback, pageTitle: pageTitle, language: language)
            }.value
            guard self.generation == token else { return }
            let applied = ContinuousClock.now
            guard let made else {
                if let browser = self.browser {
                    browser.rootView.pageNotice.show("There's no text on this page to listen to.", kind: .problem)
                }
                self.stop(.nothingToRead)
                return
            }
            // The translation detector may have finished while the page was read: its language wins over the
            // system's from here on.
            if let detected = tab?.state.pageLanguage, detected != self.language {
                self.language = detected
                let voices = self.installedVoices(for: detected)
                let chosen = self.voiceChoices[ListenLanguage.primary(detected)]
                self.voiceIdentifier = voices.first { $0.identifier == chosen }?.identifier ?? voices.first?.identifier
            }
            self.plan = made
            self.index = 0
            if self.isPausedByMute {
                self.status = .paused
            } else {
                self.status = .playing
                self.speakCurrent()
            }
            mainThread += ContinuousClock.now - applied
            self.lastStartMetrics = (Self.milliseconds(mainThread), Self.milliseconds(ContinuousClock.now - requested),
                                     made.sentences.count, made.characterCount)
        }
    }

    // MARK: Player actions

    func togglePlayPause() {
        status == .playing ? pause() : play()
    }

    /// Pause (the user's): the current utterance stops at the next word and resumes from there.
    func pause() {
        guard status == .playing else { return }
        status = .paused
        if utteranceInFlight { synthesizer.pause() }
    }

    /// Play: resumes a paused utterance, else speaks the current sentence. On a muted tab the user's press wins
    /// (muting again pauses again).
    func play() {
        guard status == .paused, let plan, index < plan.sentences.count else { return }
        isPausedByMute = false
        status = .playing
        if utteranceInFlight { synthesizer.resume() } else { speakCurrent() }
    }

    /// The next paragraph's first sentence (nothing on the last paragraph).
    func skipForward() { skip(by: 1) }

    /// The previous paragraph's first sentence (the first paragraph starts again).
    func skipBack() { skip(by: -1) }

    var canSkipForward: Bool {
        guard let plan, index < plan.sentences.count else { return false }
        return plan.sentences[index].paragraph + 1 < plan.paragraphs.count
    }

    private func skip(by step: Int) {
        guard let plan, index < plan.sentences.count, status == .playing || status == .paused else { return }
        let current = plan.sentences[index].paragraph
        let target = current + step
        guard target < plan.paragraphs.count else { return }
        restart(at: plan.paragraphs[max(0, target)].firstSentence)
    }

    /// Speed for the next utterance; the sentence being read starts again at the new speed.
    func setSpeed(_ value: Double) {
        let clamped = min(ListenSpeed.all.last!, max(ListenSpeed.all.first!, value))
        guard clamped != speed else { return }
        speed = clamped
        if plan != nil { restart(at: index) }
    }

    /// Voice for the next utterance (remembered for this language until the app quits); the sentence being read starts
    /// again in it.
    func setVoice(_ identifier: String) {
        guard identifier != voiceIdentifier, voices.contains(where: { $0.identifier == identifier }) else { return }
        voiceIdentifier = identifier
        voiceChoices[ListenLanguage.primary(language)] = identifier
        if plan != nil { restart(at: index) }
    }

    /// Installed voices for the session's language. Asked once per session and language: the player reads this on
    /// every sentence, and listing the system's voices is not free.
    var voices: [ListenVoice] { installedVoices(for: language) }

    private func installedVoices(for language: String) -> [ListenVoice] {
        if let voiceCache, voiceCache.language == language { return voiceCache.voices }
        let voices = synthesizer.voices(forLanguage: language)
        voiceCache = (language, voices)
        return voices
    }

    /// Ends the session and closes the player.
    func stop(_ reason: StopReason = .user) {
        guard status != .idle || speakingTabID != nil else { return }
        generation += 1
        if utteranceInFlight || status != .idle { synthesizer.stop() }
        utteranceInFlight = false
        tab?.unwatchClose(closeToken)
        closeToken = nil
        if let windowCloseObserver { NotificationCenter.default.removeObserver(windowCloseObserver) }
        windowCloseObserver = nil
        muteLoop?.cancel()
        muteLoop = nil
        player?.removeFromSuperview()
        player = nil
        tab = nil
        browser = nil
        pageURL = nil
        plan = nil
        index = 0
        status = .idle
        speakingTabID = nil
        isPausedByMute = false
        lastStopReason = reason
    }

    /// The sentence being read, nil while preparing / idle.
    var currentSentence: ListenPlan.Sentence? {
        guard let plan, status == .playing || status == .paused, index < plan.sentences.count else { return nil }
        return plan.sentences[index]
    }

    // MARK: Speaking

    private func restart(at newIndex: Int) {
        guard let plan else { return }
        index = min(max(0, newIndex), plan.sentences.count - 1)
        if utteranceInFlight {
            synthesizer.stop()
            utteranceInFlight = false
        }
        if status == .playing { speakCurrent() }
    }

    private func speakCurrent() {
        guard let plan, index < plan.sentences.count else { return }
        let token = generation
        let sentence = plan.sentences[index]
        let utterance = ListenUtterance(text: sentence.text, speed: speed, rate: ListenSpeed.rate(for: speed),
                                        voiceIdentifier: voiceIdentifier, language: language)
        utteranceInFlight = true
        let spokenIndex = index
        synthesizer.speak(utterance) { [weak self] in
            guard let self, self.generation == token, self.index == spokenIndex else { return }
            self.utteranceFinished()
        }
    }

    private func utteranceFinished() {
        utteranceInFlight = false
        guard let plan else { return }
        if index + 1 >= plan.sentences.count {
            stop(.finished)
            return
        }
        index += 1
        if status == .playing { speakCurrent() }
    }

    // MARK: Following the page

    /// A main-frame navigation committed in `tab` (from `ListenPageFeature`): another page ends the session; the same
    /// page again (a woken tab reloading it, a fragment) doesn't.
    func tabDidCommit(_ tab: WebKitTab) {
        guard tab === self.tab, speakingTabID != nil else { return }
        let committed = tab.webView?.url ?? tab.state.url
        if Self.withoutFragment(committed) != Self.withoutFragment(pageURL) { stop(.navigated) }
    }

    nonisolated static func withoutFragment(_ url: URL?) -> String? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = nil
        return components.string
    }

    private func watch(_ tab: WebKitTab, in browser: BrowserWindowController) {
        lastMuted = tab.state.isAudioMuted
        isPausedByMute = lastMuted
        muteLoop = ObservationLoop { [weak self, weak tab] in
            guard let tab else { return }
            let muted = tab.state.isAudioMuted
            Task { @MainActor [weak self] in self?.muteChanged(muted, for: tab) }
        }
        closeToken = tab.watchClose { [weak self, weak tab] in
            guard let self, let tab, tab === self.tab else { return }
            self.stop(.tabClosed)
        }
        if let window = browser.window {
            windowCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self, weak browser] _ in
                MainActor.assumeIsolated {
                    guard let self, let browser else { return }
                    self.browserWindowWillClose(browser)
                }
            }
        }
        if tab.isClosed { stop(.tabClosed) }
    }

    /// Called by `BrowserWindowController.windowWillClose(_:)` and `NSWindow.willCloseNotification`: stops the session
    /// immediately when its window closes (no polling timer).
    func browserWindowWillClose(_ browser: BrowserWindowController) {
        guard browser === self.browser, speakingTabID != nil else { return }
        stop(.windowClosed)
    }

    private func muteChanged(_ muted: Bool, for tab: WebKitTab) {
        guard tab === self.tab, muted != lastMuted else { return }
        lastMuted = muted
        if muted {
            // Only a reading the mute interrupts is the mute's to resume: a pause the user pressed stays a pause.
            if status == .playing || status == .preparing { isPausedByMute = true }
            if status == .playing {
                status = .paused
                if utteranceInFlight { synthesizer.pause() }
            }
        } else if isPausedByMute {
            isPausedByMute = false
            if status == .paused, plan != nil {
                status = .playing
                if utteranceInFlight { synthesizer.resume() } else { speakCurrent() }
            }
        }
    }

    /// Stops when the tab closed or the player's window went away.
    func checkStillThere() {
        guard speakingTabID != nil else { return }
        guard let tab, !tab.isClosed else { return stop(.tabClosed) }
        // A closed window can outlive its controller's tabs (a saved window's tabs aren't closed) and keep its
        // `NSWindow`: the app's own list of open windows is the truth.
        guard let player, player.window != nil, let browser, browser.window != nil,
              AereAppController.shared.openBrowserControllers.contains(where: { $0 === browser }) else { return stop(.windowClosed) }
        // The page card moves without the window resizing (sidebar collapse / expand, sidebar width): follow it.
        player.place()
    }

    /// Event-driven lifecycle observers exist (tests: all are gone once a session ends, and no polling timer is used).
    var isWatching: Bool { closeToken != nil || windowCloseObserver != nil || muteLoop != nil }

    // MARK: Player

    private func showPlayer(in browser: BrowserWindowController) {
        let view = ListenPlayerView(controller: self)
        browser.rootView.addSubview(view)
        player = view
        view.place()
    }

    /// Keeps the player above a card opened after it (the Reader card's overlay).
    func bringPlayerToFront() {
        guard let player, let superview = player.superview else { return }
        superview.addSubview(player, positioned: .above, relativeTo: nil)
    }

    // MARK: Page menu

    /// "Listen to Page" (or Pause / Resume / Stop Listening on the page being read) in a page's right-click menu.
    static func decoratePageMenu(_ menu: NSMenu, for tab: WebKitTab) {
        guard menu.item(withIdentifier: "aere.menu.listenToPage") == nil,
              menu.item(withIdentifier: "aere.menu.pauseListening") == nil,
              let window = tab.webView?.window,
              let browser = AereAppController.shared.browserControllers.first(where: { $0.window === window }),
              canListen(to: tab) else { return }
        let shared = ListenToPage.shared
        menu.addItem(.separator())
        if shared.speakingTabID == tab.id {
            let paused = shared.status == .paused
            menu.addAction(paused ? "Resume Listening" : "Pause Listening", "aere.menu.pauseListening") { [weak tab] in
                guard tab != nil else { return }
                ListenToPage.shared.togglePlayPause()
            }
            menu.addAction("Stop Listening", "aere.menu.stopListening") { ListenToPage.shared.stop(.user) }
        } else {
            menu.addAction("Listen to Page", "aere.menu.listenToPage") { [weak tab, weak browser] in
                guard let tab, let browser, canListen(to: tab) else { return }
                ListenToPage.shared.start(tab: tab, in: browser)
            }
        }
    }

    // MARK: Tests

    /// Ends any session and gives the next one a fresh recording synthesizer (tests only).
    func resetForTests() {
        stop(.user)
        synthesizer = RecordingListenSynthesizer()
        speed = ListenSpeed.normal
        voiceChoices = [:]
        voiceCache = nil
        lastStopReason = nil
        lastStartMetrics = nil
    }

    var recordingSynthesizer: RecordingListenSynthesizer? { synthesizer as? RecordingListenSynthesizer }

    private static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }
}
