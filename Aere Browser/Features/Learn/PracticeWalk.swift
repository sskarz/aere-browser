//
//  PracticeWalk.swift
//  Aere Browser
//
//  (Learn Aere, docs/features/learn-aere.md) The five quick moves: Cue's cards over the practice window, one move after the
//  other, each done for real. A step is over when its move was used (`AereMoveLog.didUseNotification`), however it was done.
//  Nothing goes on by itself, and × or closing the window ends it.
//

import AppKit

@MainActor
final class PracticeWalk {
    enum Step: Equatable, CaseIterable {
        case go, split, sort, shot, hide, end

        var move: AereMove? {
            switch self {
            case .go: .goAnywhere
            case .split: .split
            case .sort: .group
            case .shot: .capture
            case .hide: .hide
            case .end: nil
            }
        }

        /// The steps of a walk; where Group Tabs can never run (this Mac can't, or it was switched off) there are four moves.
        static func all(canSort: Bool) -> [Step] { allCases.filter { $0 != .sort || canSort } }

        /// `needsAI`: on-device AI is still off, so sorting works here but asks to be turned on in the person's own tabs.
        func card(in steps: [Step], needsAI: Bool = false) -> CueCard {
            let moves = steps.filter { $0.move != nil }
            guard let move, let now = moves.firstIndex(of: self) else {
                return CueCard(title: "That’s the lot",
                               text: "The practice Space folds itself away. There are \(AereMove.allCases.count - moves.count) more moves whenever you’re curious.",
                               button: "Start Browsing", other: "See Them All")
            }
            let text = switch self {
            case .split: "Drag this tab to the side of the page. Both stay open."
            // (The hyphen doesn't break: "On-" at the end of a line read as a slip.)
            case .sort where needsAI: "One press puts loose tabs into named folders. For your own tabs, turn on On\u{2011}Device AI in Settings."
            case .sort: "One press puts loose tabs into named folders. Undo is always there."
            case .shot: "Press these, then point at any part of the page and click."
            case .hide: "Tuck the sidebar away. Press again, or touch the edge, to get it back."
            default: "Press these, or click New Tab. One bar searches, opens sites and finds tabs."
            }
            return CueCard(title: move.title, text: text, keys: move.keys, pips: .init(count: moves.count, now: now))
        }
    }

    enum Outcome: Equatable {
        /// Start Browsing.
        case finished
        /// See Them All.
        case learnMore
        /// × or the window closed.
        case left
    }

    let steps: [Step]
    private let needsAI: Bool
    private(set) var step: Step
    private(set) var outcome: Outcome?
    private unowned let window: BrowserWindowController
    private var observer: NSObjectProtocol?
    private var onEnd: ((Outcome) -> Void)?
    /// The move of this step was used; its card is being put away.
    private(set) var isStepDone = false
    /// The move was used in the moment before its card came.
    private var isAlreadyDone = false

    /// How long things take: next to nothing under tests.
    private static var pace: TimeInterval { AereLaunchOptions.current.isXCTestHost ? 0.05 : 1 }

    init(window: BrowserWindowController, canSort: Bool, needsAI: Bool, onEnd: @escaping (Outcome) -> Void) {
        self.window = window
        self.onEnd = onEnd
        self.needsAI = needsAI
        steps = Step.all(canSort: canSort)
        step = steps[0]
    }

    func start() {
        observer = NotificationCenter.default.addObserver(forName: AereMoveLog.didUseNotification, object: window, queue: .main) { [weak self] note in
            let move = note.userInfo?["move"] as? AereMove
            MainActor.assumeIsolated { self?.used(move) }
        }
        PracticePage.first.forEach { openTab($0) }
        select(.kyoto)
        after(0.7) { [weak self] in self?.showCard() }
    }

    /// The window goes (its close button, ⌘W, the end of the walk).
    func windowWillClose() { end(.left) }

    // MARK: Steps

    private func showCard() {
        isStepDone = false
        let layer = window.cueCards, step = step
        layer.onGo = { [weak self] in self?.end(.finished) }
        layer.onOther = { [weak self] in self?.end(.learnMore) }
        layer.onClose = { [weak self] in self?.end(.left) }
        layer.show(step.card(in: steps, needsAI: needsAI), target: { [weak self] in self?.target(of: step) },
                   way: { [weak self] in step == .split ? self.flatMap { $0.window.splitGlide(of: $0.tabToBring) } : nil })
        layer.onFollow = { [weak self] in self?.mend(step) }
        guard isAlreadyDone else { return }
        // Done before its card was there: the card says so.
        isAlreadyDone = false
        used(step.move)
    }

    /// Puts back the tabs a step can't do without, if they were closed meanwhile.
    private func mend(_ step: Step) {
        guard outcome == nil, !isStepDone else { return }
        switch step {
        case .split:
            if window.currentSplitGroup == nil, window.tabToDrag == nil {
                [PracticePage.kyoto, .flights].filter { item($0) == nil }.forEach { openTab($0) }
                if window.selectedItemID == nil { select(.kyoto) }
            }
        case .sort:
            if !window.tidy.isRunning, window.workspace.tidyCandidates(in: window.currentSpace).count < 2 {
                PracticePage.pile.filter { item($0) == nil }.forEach { openTab($0) }
            }
        default: break
        }
    }

    private func used(_ move: AereMove?) {
        guard outcome == nil, !isStepDone, let move, move == step.move else { return }
        guard window.cueCards.isShowing else {
            isAlreadyDone = true
            return
        }
        isStepDone = true
        window.cueCards.celebrate { [weak self] in self?.goOn() }
    }

    private func goOn() {
        guard outcome == nil, let index = steps.firstIndex(of: step), steps.indices.contains(index + 1) else { return }
        let done = step, next = steps[index + 1]
        waitUntilClear(of: done) { [weak self] in
            guard let self, self.outcome == nil else { return }
            self.step = next
            (self.isStepDone, self.isAlreadyDone) = (false, false)
            self.prepare(after: done)
            self.after(0.35) { [weak self] in self?.showCard() }
        }
    }

    /// What the move opened goes first: the bar they may be typing in, the picture's card (a few seconds, then Aere puts it away).
    private func waitUntilClear(of step: Step, tries: Int = 0, then: @escaping () -> Void) {
        let isBusy = switch step {
        case .go: window.commandBar.isVisible
        case .shot: window.capture.cardLayer != nil || window.capture.overlay != nil
        default: false
        }
        guard isBusy else { return then() }
        if step == .shot, tries >= 40 { _ = window.dismissCaptureCard() }
        after(0.15) { [weak self] in
            guard let self, self.outcome == nil else { return }
            self.waitUntilClear(of: step, tries: tries + 1, then: then)
        }
    }

    /// The window as the next step needs it, whatever was done in it meanwhile.
    private func prepare(after done: Step) {
        if done == .hide || step != .end { window.rootView.setSidebarCollapsed(false, animated: true) }
        if step != .split, window.currentSplitGroup != nil { window.unsplitCurrent() }
        switch step {
        case .split:
            window.unsplitCurrent()
            [PracticePage.kyoto, .flights].filter { item($0) == nil }.forEach { openTab($0) }
            select(.kyoto)
        case .sort:
            PracticePage.pile.filter { item($0) == nil }.forEach { openTab($0) }
            select(.kyoto)
        default: break
        }
    }

    private func target(of step: Step) -> NSRect? {
        let sidebar = window.rootView.sidebar
        return switch step {
        case .go: window.learnRect(sidebar.newTabButton)
        case .split: window.learnRect(tabToBring.flatMap { sidebar.row(for: $0) })
        case .sort: window.learnRect(sidebar.tidyTabsButton)
        case .hide: window.learnRect(window.rootView.header.sidebarToggle)
        case .shot, .end: nil
        }
    }

    private func end(_ outcome: Outcome) {
        guard self.outcome == nil else { return }
        self.outcome = outcome
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let onEnd = onEnd
        self.onEnd = nil
        window.learn.cards?.leave()
        onEnd?(outcome)
    }

    // MARK: The practice tabs

    /// The tab to drag: the flights, or another one when they are on the page already.
    private var tabToBring: UUID? {
        guard let flights = item(.flights)?.id, !window.displayedItemIDs.contains(flights) else { return window.tabToDrag }
        return flights
    }

    private func item(_ page: PracticePage) -> SidebarItem? {
        window.workspace.items.values.first { $0.kind == .tab && PracticePage.page(at: $0.tab?.state.url ?? $0.url) == page }
    }

    private func openTab(_ page: PracticePage) { window.openTab(url: page.url, inBackground: true) }

    private func select(_ page: PracticePage) { if let item = item(page) { window.selectTab(id: item.id) } }

    private func after(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds * Self.pace) { [weak self] in
            guard self?.outcome == nil else { return }
            body()
        }
    }
}
