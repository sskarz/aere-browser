//
//  CueController.swift
//  Aere Browser
//
//  (Cue, 2026-12-18) Voice control for one browser window, step 1 of docs/features/cue-voice.md: Aere's own
//  commands, Spaces, sites and searches, spoken. Experimental: Settings ▸ AI ▸ "Cue voice control", off by default,
//  and only while "Use on-device AI" is on. Never in private windows.
//
//  How a turn goes:
//    resting ──(hold ⌃⌥, or click Cue)──▶ listening (words write out as they come)
//    listening ──(let go of ⌃⌥, or click again)──▶ thinking ──▶ done ("New Tab") | confused | failed ──▶ resting
//    Esc at any point while Cue is busy stops everything; nothing runs.
//  A hold shorter than `minimumHold` is a stray tap and ends quietly. Pressing any other key while ⌃⌥ is held means a
//  ⌃⌥ shortcut, not talking: listening ends quietly and the key goes on as usual.
//
//  Cue acts only through things the person could do themselves: `BrowserShortcut`s (the same path as their keys),
//  switching Space, opening a tab, scrolling, and (step 2) a real click on a button or link of the shown page, found
//  by name (CuePage.swift; Apple's on-device model picks only when the words don't settle it, CuePicker.swift).
//  Nothing final happens without a yes: closing a tab is undone with ⇧⌘T, and before pressing an item that could be
//  final (buy, send, delete…) Cue asks ("Press “Buy now”?"): Return or a spoken "yes" presses, Esc, "no", silence
//  or 20 s leave it alone, any other words are a new command. "ask my agent to …" puts the words in the agent pane's
//  message box for the person to send (step 3); Cue never sends anything to an agent itself. While Cue looks for an item it is still "thinking", so Esc stops it
//  before anything is pressed.
//

import AppKit
import Foundation

/// What a window does for Cue (the window controller; a recorder in unit tests).
@MainActor
protocol CueActing: AnyObject {
    var cueSpaces: [(id: UUID, name: String)] { get }
    var cueIsPrivate: Bool { get }
    func cuePerform(_ shortcut: BrowserShortcut) -> Bool
    func cueSwitchSpace(_ id: UUID)
    func cueOpen(_ url: URL)
    func cueShow(_ state: CueState)
    /// Scrolls the shown page.
    func cueScroll(_ scroll: CueScroll) async -> CueScrollResult
    /// The shown page's buttons and links, nil when there's no page to read.
    func cuePageItems() async -> CuePageList?
    /// Presses `item` of `list` like a click of the person's own, only while `stillWanted()` (checked right before the
    /// click, after every wait) and only in the tab the list was read from.
    func cuePress(_ item: CuePageItem, in list: CuePageList, stillWanted: @escaping () -> Bool) async -> CuePressResult
    /// Puts `request` in the agent pane's message box (opening the pane) for the person to send. False when no
    /// message box can show (no agent set up).
    func cueHandOff(_ request: String) -> Bool
}

/// What Cue is doing; the mascot draws it and its accessibility value is `code`.
enum CueState: Equatable {
    /// Cue is turned off (or this is a private window): nothing is shown.
    case off
    case resting
    case listening(String)
    case thinking(String)
    case done(String)
    /// Asking before a press that could be final ("Press “Buy now”?"): Return or "yes" presses, Esc or "no" doesn't.
    case asking(String)
    /// Heard words, but no command in them.
    case confused(String)
    case failed(String)

    var code: String {
        switch self {
        case .off: "off"
        case .resting: "resting"
        case .listening: "listening"
        case .thinking: "thinking"
        case .done: "done"
        case .asking: "asking"
        case .confused: "confused"
        case .failed: "failed"
        }
    }

    /// The line in Cue's bubble (empty when there is none).
    var line: String {
        switch self {
        case .off, .resting: ""
        case .listening(let words): words.isEmpty ? "Listening…" : words
        case .thinking(let words): words
        case .done(let line), .asking(let line), .confused(let line), .failed(let line): line
        }
    }

    var isBusy: Bool {
        switch self {
        case .listening, .thinking: true
        default: false
        }
    }
}

@MainActor
final class CueController {
    weak var owner: CueActing?
    let listener: CueListening
    private(set) var state: CueState = .off
    /// The last thing Cue understood (tests, the play-test log). Never logged with the words.
    private(set) var lastIntent: CueIntent?
    private(set) var turns = 0
    /// Whether VoiceOver is running (tests replace it).
    var voiceOverIsOn: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    /// Holds shorter than this are stray taps.
    var minimumHold: TimeInterval = 0.25
    /// How long to wait for the recognizer's final words after letting go before using the last partial ones.
    var finalWait: TimeInterval = 2.0
    /// How long a result stays in the bubble.
    var resultLinger: TimeInterval = 2.5
    private var heldSince: Date?
    private var latestWords = ""
    private var finalTimer: DispatchWorkItem?
    private var restTimer: DispatchWorkItem?
    private var startTask: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?
    private var turnID = 0
    /// The last item Cue pressed (tests, the play-test log).
    private(set) var lastPressed: CuePageItem?
    /// A press that could be final, waiting for the person's yes (`asking`).
    private(set) var pendingPress: (item: CuePageItem, list: CuePageList)?
    /// How long Cue waits for that yes before leaving the item alone.
    var askTimeout: TimeInterval = 20
    private var askTimer: DispatchWorkItem?
    /// Picks the item the words mean when they don't settle it (Apple's on-device model; tests replace it).
    var picker: (String, [CuePageItem]) async -> CuePick = { target, items in
        await CuePicker.pick(target, from: items)
    }

    private var settingsObserver: NSObjectProtocol?

    init(listener: CueListening) {
        self.listener = listener
        listener.onHeard = { [weak self] heard in self?.heard(heard) }
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
            listener.cancel()
        }
    }

    /// The real microphone, or the scripted listener under tests.
    static func makeListener(isTesting: Bool) -> CueListening {
        // A play-test's sound file goes through the real recognizer even in test mode.
        if let file = CueSpeechListener.audioFileFromLaunch { return CueSpeechListener(audioFile: file) }
        return isTesting || AereLaunchOptions.current.isUITesting ? CueScriptedListener() : CueSpeechListener()
    }

    /// Cue's switch: "Use on-device AI" AND "Cue voice control", and not a private window.
    var isEnabled: Bool {
        guard let owner, !owner.cueIsPrivate else { return false }
        return AereSettings.shared.aiFeatureEnabled(.voiceControl)
    }

    /// Settings changed (or the window opened): show or hide Cue.
    func refresh() {
        if isEnabled {
            if state == .off { set(.resting) }
        } else if state != .off {
            stopEverything()
            set(.off)
        }
    }

    // MARK: Input

    /// Key events from `BrowserWindow.sendEvent`, before anything else. Returns true if Cue used the event.
    func handle(_ event: NSEvent) -> Bool {
        guard state != .off else { return false }
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags == [.control, .option] {
                // ⌃⌥ is VoiceOver's own key: with VoiceOver on, Cue is started by clicking it (or its button) only.
                if heldSince == nil, !state.isBusy, !voiceOverIsOn() {
                    heldSince = Date()
                    begin()
                }
            } else if let since = heldSince {
                heldSince = nil
                // Only letting go ends the turn; an added ⌘ or ⇧ means a ⌃⌥⌘ / ⌃⌥⇧ shortcut (or ⌘-Tab), not talking.
                if !flags.isSubset(of: [.control, .option]) || Date().timeIntervalSince(since) < minimumHold {
                    cancel(quietly: true)
                } else {
                    end()
                }
            }
            return false
        case .keyDown:
            if event.keyCode == 53, state.isBusy {  // Esc
                cancel(quietly: false)
                return true
            }
            if case .asking = state, heldSince == nil {
                let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
                let composing = (event.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
                if plain, !event.isARepeat, !composing, event.keyCode == 53 {  // Esc: no
                    answerAsk(false)
                    return true
                }
                if plain, !event.isARepeat, !composing, event.keyCode == 36 || event.keyCode == 76 {  // Return: yes
                    answerAsk(true)
                    return true
                }
                // Anything else (typing in a field, a shortcut): the person moved on. The question ends; the key goes on.
                answerAsk(false)
                return false
            }
            if heldSince != nil {
                // A ⌃⌥ shortcut, not talking: stop listening quietly and let the key through.
                heldSince = nil
                cancel(quietly: true)
            }
            return false
        case .leftMouseDown, .rightMouseDown:
            // A click anywhere but Cue itself while it asks: the person moved on (Cue's own click starts listening,
            // so they can say yes).
            if case .asking = state, !clickIsOnCue(event) { answerAsk(false) }
            return false
        default:
            return false
        }
    }

    /// Whether a click lands on the mascot or its bubble (the window says; tests have none).
    var clickIsOnCue: (NSEvent) -> Bool = { _ in false }

    /// The window stopped being key: a ⌃⌥ release would never reach it, so a held turn ends quietly.
    func windowResignedKey() {
        guard heldSince != nil else { return }
        heldSince = nil
        cancel(quietly: true)
    }

    /// A click on Cue: start listening, or stop and act.
    func toggleFromClick() {
        guard state != .off else { return }
        if case .listening = state { end() } else if !state.isBusy { begin() }
    }

    // MARK: A turn

    func begin() {
        guard isEnabled else { return }
        restTimer?.cancel()
        turnID += 1
        let mine = turnID
        latestWords = ""
        set(.listening(""))
        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.listener.start()
            } catch {
                guard mine == self.turnID else { return }
                let failure = (error as? CueListenFailure) ?? .failed(String(describing: type(of: error)))
                self.heldSince = nil
                self.listener.cancel()
                self.clearAsk()
                self.finishTurn(.failed(failure.line))
            }
        }
    }

    /// The person stopped talking: finish the words and act on them.
    func end() {
        guard case .listening = state else { return }
        set(.thinking(latestWords))
        let mine = turnID
        listener.finish()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, mine == self.turnID, case .thinking = self.state else { return }
            self.act(on: self.latestWords)
        }
        finalTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + finalWait, execute: timer)
    }

    /// Esc, a stray tap, or a ⌃⌥ shortcut: nothing runs.
    func cancel(quietly: Bool) {
        guard state.isBusy else { return }
        stopEverything()
        if quietly { set(.resting) } else { finishTurn(.done("Stopped")) }
    }

    private func stopEverything() {
        turnID += 1
        heldSince = nil
        startTask?.cancel()
        startTask = nil
        pageTask?.cancel()
        pageTask = nil
        finalTimer?.cancel()
        finalTimer = nil
        listener.cancel()
        latestWords = ""
        clearAsk()
    }

    private func heard(_ heard: CueHeard) {
        switch heard {
        case .partial(let words):
            latestWords = words
            if case .listening = state { set(.listening(words)) }
            if case .thinking = state { set(.thinking(words)) }
        case .final(let words):
            if !words.isEmpty { latestWords = words }
            if case .thinking = state { act(on: latestWords) }
        case .failed(let failure):
            guard state.isBusy else { return }
            stopEverything()
            finishTurn(.failed(failure.line))
        }
    }

    /// Reads the words and does what they ask.
    func act(on words: String) {
        finalTimer?.cancel()
        finalTimer = nil
        listener.cancel()  // the microphone is closed whatever the recognizer is still doing
        turnID += 1
        turns += 1
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let owner, !trimmed.isEmpty else {
            clearAsk()  // silence is no answer: the question ends
            finishTurn(.confused("I didn't hear anything"))
            return
        }
        // Answering "Press “Buy now”?" by voice; any other words leave it alone and are a new command.
        if pendingPress != nil {
            if let yes = CueIntentParser.answer(trimmed) { return answerAsk(yes) }
            clearAsk()
        }
        let intent = CueIntentParser.parse(trimmed, spaces: owner.cueSpaces)
        lastIntent = intent
        switch intent {
        case .command(let shortcut):
            if owner.cuePerform(shortcut) {
                finishTurn(.done(intent.doneLine))
            } else {
                finishTurn(.confused("I can't do “\(shortcut.title)” here"))
            }
        case .switchSpace(let id, _):
            owner.cueSwitchSpace(id)
            finishTurn(.done(intent.doneLine))
        case .open(let url):
            owner.cueOpen(url)
            finishTurn(.done(intent.doneLine))
        case .search(let query):
            guard let url = AddressResolver.searchURL(for: query, template: AereSettings.shared.searchTemplate) else {
                finishTurn(.confused("I couldn't search for that"))
                return
            }
            owner.cueOpen(url)
            finishTurn(.done(intent.doneLine))
        case .scroll(let scroll):
            onPage { owner in
                switch await owner.cueScroll(scroll) {
                case .moved: return CueState.done(scroll.doneLine)
                case .alreadyThere:
                    return CueState.done(scroll == .down || scroll == .bottom ? "Already at the bottom" : "Already at the top")
                case .cannotScroll: return CueState.confused("This page doesn't scroll")
                case .noPage: return CueState.confused("There's no page to scroll")
                }
            }
        case .press(let name):
            set(.thinking("Looking for “\(Self.short(name))”"))
            let mine = turnID
            onPage { [weak self] owner in await self?.press(name, owner: owner, turn: mine) }
        case .handOff(let request):
            if owner.cueHandOff(request) {
                finishTurn(.done(intent.doneLine))
            } else {
                finishTurn(.confused("Set up an agent first, then ask again"))
            }
        case .unknown:
            finishTurn(.confused("I didn't catch a command in “\(Self.short(trimmed))”. For anything bigger, say “ask my agent to …”"))
        }
    }

    // MARK: The page

    /// Runs page work (still "thinking", so Esc stops it), then shows its result unless the turn was stopped.
    private func onPage(_ work: @escaping @MainActor (CueActing) async -> CueState?) {
        guard let owner else { return finishTurn(.confused("I couldn't do that here")) }
        let mine = turnID
        pageTask = Task { @MainActor [weak self] in
            let result = await work(owner)
            guard let self, mine == self.turnID, !Task.isCancelled else { return }
            self.pageTask = nil
            self.finishTurn(result ?? .confused("I couldn't do that here"))
        }
    }

    /// Finds the item `name` names on the page and presses it. Nil when the turn was stopped meanwhile.
    private func press(_ name: String, owner: CueActing, turn mine: Int) async -> CueState? {
        guard let list = await owner.cuePageItems() else { return .confused("I can't read this page") }
        guard mine == turnID else { return nil }
        var chosen: CuePageItem?
        switch CuePageMatcher.decide(name, in: list.items) {
        case .sure(let item):
            chosen = item
        case .unsure(let shortlist):
            switch await picker(name, shortlist) {
            case .item(let item): chosen = item
            case .noneFits: chosen = nil
            case .noAnswer:
                // No model: the best word match, when it is a fair one and not a coin toss between twins.
                chosen = CuePageMatcher.fallback(name, shortlist: shortlist)
                if chosen == nil, shortlist.count > 1,
                   CuePageMatcher.score(target: name, name: shortlist[0].name) >= CuePageMatcher.fallbackScore {
                    return mine == turnID ? .confused("There's more than one “\(Self.short(name))” here") : nil
                }
            }
        case .none(let onScreen):
            // Misheard or other words ("log in" for "Sign in"): only the model can tell.
            if !onScreen.isEmpty, case .item(let item) = await picker(name, onScreen) { chosen = item }
        }
        guard mine == turnID else { return nil }
        guard let item = chosen else { return .confused("I couldn't find “\(Self.short(name))” on this page") }
        if item.isFinal { return ask(item, list: list) }
        return await pressNow(item, in: list, owner: owner, turn: mine)
    }

    /// Presses now (a clear match, or a yes to the question).
    private func pressNow(_ item: CuePageItem, in list: CuePageList, owner: CueActing, turn mine: Int) async -> CueState? {
        let result = await owner.cuePress(item, in: list) { [weak self] in
            guard let self else { return false }
            return mine == self.turnID && !Task.isCancelled
        }
        let shown = Self.short(item.name)
        switch result {
        case .pressed:
            lastPressed = item
            return .done("Pressed “\(shown)”")
        case .stopped:
            return nil
        case .gone:
            return .confused("The page changed before I could press “\(shown)”")
        case .covered:
            return .confused("Something on the page covers “\(shown)”")
        case .magnified:
            return .confused("Pinch the page back to normal size, then ask again")
        case .failed:
            return .confused("I couldn't press “\(shown)”")
        }
    }

    // MARK: Asking first

    private func ask(_ item: CuePageItem, list: CuePageList) -> CueState {
        pendingPress = (item, list)
        askTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, let pending = self.pendingPress else { return }
            self.clearAsk()
            // Mid-answer (listening for the yes) the turn finishes by itself, and can no longer press anything.
            guard case .asking = self.state else { return }
            self.finishTurn(.done("Left “\(Self.short(pending.item.askName))” alone"))
        }
        askTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + askTimeout, execute: timer)
        // (SEC-H4) The text on screen when the page's label for it says something else: a yes presses what the person sees.
        return .asking("Press “\(Self.short(item.askName))”? Return: yes · Esc: no")
    }

    /// The person's answer to "Press “…”?" (Return / Esc, or said).
    func answerAsk(_ yes: Bool) {
        guard let pending = pendingPress else { return }
        clearAsk()
        stopListeningForAnswer()
        guard yes, owner != nil else { return finishTurn(.done("Left “\(Self.short(pending.item.askName))” alone")) }
        turnID += 1
        let mine = turnID
        set(.thinking("Pressing “\(Self.short(pending.item.askName))”"))
        onPage { [weak self] owner in await self?.pressNow(pending.item, in: pending.list, owner: owner, turn: mine) }
    }

    private func stopListeningForAnswer() {
        heldSince = nil
        finalTimer?.cancel()
        finalTimer = nil
        startTask?.cancel()
        startTask = nil
        listener.cancel()
    }

    private func clearAsk() {
        pendingPress = nil
        askTimer?.cancel()
        askTimer = nil
    }

    /// At most 40 characters, for the bubble.
    static func short(_ text: String) -> String {
        text.count > 40 ? String(text.prefix(39)) + "…" : text
    }

    private func finishTurn(_ result: CueState) {
        set(result)
        if case .done = result, owner?.cueIsPrivate == false { AereMoveLog.note(.voice) }
        restTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, !self.state.isBusy, self.state != .off else { return }
            if case .asking = self.state { return }  // waits for the answer (or its own timeout)
            self.set(self.isEnabled ? .resting : .off)
        }
        restTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + resultLinger, execute: timer)
    }

    private func set(_ new: CueState) {
        guard new != state else { return }
        state = new
        owner?.cueShow(new)
    }
}
