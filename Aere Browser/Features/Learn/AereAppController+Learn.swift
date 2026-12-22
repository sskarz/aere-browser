//
//  AereAppController+Learn.swift
//  Aere Browser
//
//  (Learn Aere, docs/features/learn-aere.md) Help ▸ Learn Aere and Help ▸ Five Quick Moves: which window they use.
//

import AppKit

extension AereAppController {
    /// Learn Aere, in the front window that isn't private (a new one if there is none).
    @discardableResult
    func showLearn(_ move: AereMove? = nil) -> BrowserWindowController? {
        // The setup has the window to itself; Help has the page afterwards.
        if let onboarding, !onboarding.isReplay { return nil }
        return showFromSettings { $0.showLearn(move) }
    }

    /// The five quick moves, in a practice window over the front one. Asked again while they are on: that window.
    @discardableResult
    func startFiveMoves() -> BrowserWindowController? {
        if let onboarding, !onboarding.isReplay { return nil }
        if let practice = browserControllers.first(where: { $0.workspace.isPractice }) {
            if !launchOptions.isNonIntrusiveTesting { practice.window?.makeKeyAndOrderFront(nil) }
            return practice
        }
        guard let home = orderedBrowserControllers.first(where: { !$0.isIncognito }) ?? openBrowserWindow() else { return nil }
        if !launchOptions.isNonIntrusiveTesting { NSApp.activate() }
        let practice = openPracticeWindow(over: home)
        let needsAI = aiService.refusal(for: .tidyTabs, isIncognito: false) != nil
        let walk = PracticeWalk(window: practice, canSort: canPractiseSorting, needsAI: needsAI) { [weak self, weak practice, weak home] outcome in
            self?.endFiveMoves(outcome, practice: practice, home: home)
        }
        practice.learn.walk = walk
        walk.start()
        return practice
    }

    /// On-device AI starts switched off, and sorting is worth knowing before it is on: only a Mac that can't run it, or a
    /// person who switched Group Tabs off, is not shown it.
    var canPractiseSorting: Bool {
        AereSettings.shared.aiFeatureSwitch(.tidyTabs) && aiService.modelAvailability != .unavailable(.deviceNotEligible)
    }

    /// The practice window folds itself away and the person's own window is back.
    private func endFiveMoves(_ outcome: PracticeWalk.Outcome, practice: BrowserWindowController?, home: BrowserWindowController?) {
        AereTips.book.rest(until: Date().addingTimeInterval(TipBook.afterFiveMoves))
        let front = home.flatMap { home in browserControllers.contains { $0 === home } ? home : nil }
        let show = { [weak self] in
            guard let browser = front ?? self?.orderedBrowserControllers.first(where: { !$0.isIncognito }) ?? self?.openBrowserWindow() else { return }
            if self?.launchOptions.isNonIntrusiveTesting == false { browser.window?.makeKeyAndOrderFront(nil) }
            if outcome == .learnMore { browser.showLearn() } else { browser.showLearnReminder() }
        }
        guard let practice, !practice.isClosingWindow, let window = practice.window else { return show() }
        guard window.isVisible, !launchOptions.isXCTestHost else {
            window.close()
            return show()
        }
        show()
        window.orderFront(nil)
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            window.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { window.close() }
        }
    }
}
