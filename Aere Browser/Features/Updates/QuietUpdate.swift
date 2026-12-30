//
//  QuietUpdate.swift
//  Aere Browser
//
//  (Update from the phone, 2026-12-26) Installs a downloaded update by itself on a Mac that stays reachable.
//
//  Sparkle installs an update when Aere quits. With "Stay reachable" on and a device allowed, ⌘Q only puts Aere away, so the
//  Macs that are used from elsewhere were the ones that never got an update. Here Aere restarts for it once nobody would notice:
//  nobody is at the Mac, the agents have been done for a while, and nothing would be lost (`obstacle`, `pagesMayGo`).
//  It is looked at once a minute, only while an update waits.
//
//  A page that wants to ask "Leave this page?" after all gets Stay (`LeavePageGate.answersForPerson`), never Leave: the
//  update then waits for another hour.
//
//  A phone can ask for the same (`RemoteHostUpdates`): then it needn't be night, only nothing may get lost.
//

import AppKit
import OSLog

nonisolated private let quietLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "updates")

@MainActor
final class QuietUpdate {
    static let shared = QuietUpdate()

    /// Why a waiting update isn't installed now. The first one that holds, the most lasting first.
    nonisolated enum Obstacle: Equatable {
        case personIsHere
        /// Another device just asked for something, or somebody looks at a chat or a site of this Mac there.
        case usedFromAfar
        /// A private window, a Little Arc, a web app's window, an app's sign-in: gone after a restart.
        case passingWindow
        /// A sheet, or a card with something half done.
        case sheet
        /// A page is read aloud.
        case listening
        case download
        /// Words for an agent that weren't sent.
        case draft
        case agentsWork(Int), questionsWait(Int)
        /// The agents have only just finished: a project's coordinator may be about to go on.
        case justFinished
        /// Aere restarted by itself, or tried to, not long ago.
        case lately
    }

    /// What `obstacle` goes by.
    nonisolated struct Look: Equatable {
        /// Every window was put away, or nobody can be at the screen.
        var nobodyIsHere = true
        /// Somebody touched it in the last minutes.
        var isTouched = false
        var passingWindows = false
        var sheets = false
        var listening = false
        var downloads = false
        var drafts = false
        var working = 0
        var questions = 0
        /// An agent outside Aere, or another Mac's, used the browser lately.
        var guestsWork = false
        /// Since a device last asked for something to be done here.
        var sincePress: TimeInterval = .infinity
        /// Since somebody began to look at a chat or a site of this Mac from elsewhere; nil: nobody does.
        var lookedAtFor: TimeInterval?
        /// Since the agents finished.
        var quietFor: TimeInterval = .infinity
        /// Since Aere last restarted for an update by itself.
        var sinceLast: TimeInterval = .infinity
        /// Since a try that a page or a sheet stopped.
        var sinceRefusal: TimeInterval = .infinity
    }

    /// Once a day at most: releases can come more often, and each restart takes a minute from whoever uses this Mac from afar.
    nonisolated static let pause: TimeInterval = 20 * 3600
    nonisolated static let pauseAfterRefusal: TimeInterval = 3600
    /// A Mac that is never locked: nobody touched it for this long.
    nonisolated static let untouched: TimeInterval = 2 * 3600
    /// Somebody who uses this Mac from elsewhere may only be reading or writing the next message.
    nonisolated static let pauseAfterPress: TimeInterval = 600
    /// A phone or a site left open doesn't hold an update up for good.
    nonisolated static let longestLook: TimeInterval = 2 * 3600
    static let lastKey = "aere.updates.quietAt"
    /// Aere was put away when it quit for an update, so it comes up put away again.
    static let returnsAwayKey = "aere.updates.returnsAway"
    /// After this long it is somebody who opens Aere, not the update.
    static let returnsWithin: TimeInterval = 600

    private var timer: Timer?
    private var quietSince: TimeInterval?
    private var refusedAt: TimeInterval?
    private var lookedAtSince: TimeInterval?
    private var isAsking = false
    /// Counts the times the pages were asked: a late answer changes nothing.
    private var asked = 0
    /// Counts the restarts begun here.
    private var installs = 0
    private var app: AereAppController { .shared }
    private var defaults: UserDefaults { AereSettings.shared.defaults }

    /// A phone asked for it: how long the agents have to be done, the Mac untouched, and a page left alone after it held it up.
    nonisolated static let askedQuiet: TimeInterval = 20, askedUntouched: TimeInterval = 120, askedPause: TimeInterval = 60

    /// `asked`: from a phone, for when nothing is in the way.
    nonisolated static func obstacle(_ look: Look, asked: Bool = false) -> Obstacle? {
        if asked ? look.isTouched : !look.nobodyIsHere { return .personIsHere }
        if look.passingWindows { return .passingWindow }
        if look.sheets { return .sheet }
        if look.listening { return .listening }
        if look.downloads { return .download }
        if look.drafts { return .draft }
        if look.working > 0 || look.guestsWork { return .agentsWork(look.working) }
        if look.questions > 0 { return .questionsWait(look.questions) }
        if look.quietFor < (asked ? askedQuiet : 180) { return .justFinished }
        if asked { return look.sinceRefusal < askedPause ? .lately : nil }
        if look.sincePress < pauseAfterPress { return .usedFromAfar }
        if let time = look.lookedAtFor, time < longestLook { return .usedFromAfar }
        if look.sinceLast < pause || look.sinceRefusal < pauseAfterRefusal { return .lately }
        return nil
    }

    // MARK: Looking

    /// An update began or stopped waiting.
    func follow() {
        guard AereUpdateCenter.shared.waitingOffer != nil, !app.launchOptions.isXCTestHost else {
            timer?.invalidate()
            timer = nil
            quietSince = nil
            lookedAtSince = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { QuietUpdate.shared.check() } }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check() {
        guard KeepWorking.shared.isOn, AereSettings.shared.agentsEnabled else { return }
        attempt(asked: false)
    }

    /// How long the pages may take to answer.
    static func answerTime(of tabs: [WebKitTab]) -> TimeInterval { 10 + Double(tabs.count) / 2 }

    /// Restarts if nothing is in the way. `asked`: a phone did, and still does (`isWanted`).
    func attempt(asked byPhone: Bool, while isWanted: @escaping @MainActor () -> Bool = { true }) {
        guard isReady, !isAsking, Self.obstacle(look(), asked: byPhone) == nil else { return }
        isAsking = true
        asked += 1
        let ask = asked, tabs = LeavePageGate.tabsThatMayAsk(app.engine.openTabs)
        // A page that hangs never answers.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.answerTime(of: tabs)) {
            MainActor.assumeIsolated {
                guard self.isAsking, self.asked == ask else { return }
                self.asked += 1
                self.isAsking = false
                self.pageHeldItUp()
            }
        }
        Self.pagesMayGo(tabs) { [weak self] mayGo in
            guard let self, self.asked == ask else { return }
            self.isAsking = false
            // The pages took a moment: somebody may be back.
            guard isWanted(), self.isReady, Self.obstacle(self.look(), asked: byPhone) == nil else { return }
            guard mayGo else { return self.pageHeldItUp() }
            self.install(pagesGet: byPhone ? .stay : nil)
        }
    }

    private var isReady: Bool { AereUpdateCenter.shared.canInstallWaiting }

    func look() -> Look {
        let now = ProcessInfo.processInfo.systemUptime
        let work = KeepWorking.shared.work()
        if work.isAny { quietSince = nil } else if quietSince == nil { quietSince = now }
        if !RemoteHost.shared.isLookedAt { lookedAtSince = nil } else if lookedAtSince == nil { lookedAtSince = now }
        let windows = app.browserControllers, panes = windows.filter(\.hasAgentPaneController).map(\.agentPaneController)
        let remote = windows.compactMap(\.remote.view).flatMap { [$0.coordinator, $0.thread] }
        // Short turns fall between two looks.
        let lastDone = ProjectSpaces.allChats.map { -$0.idleSince.timeIntervalSinceNow }.min() ?? .infinity
        // (Aere's own chats have one each too. Their work is counted above.)
        let sessions = AgentSessionManager.shared, ours = Set(ProjectSpaces.allChats.compactMap(\.openSessionID))
        return Look(nobodyIsHere: nobodyIsHere, isTouched: !KeepWorking.shared.isAway && !Self.isUntouched(for: Self.askedUntouched),
                    passingWindows: windows.contains(where: \.isIncognito) || !app.littleArcControllers.isEmpty || !WebAppCenter.shared.windows.isEmpty
                        || !AppSignInCenter.shared.slips.isEmpty,
                    sheets: NSApp.modalWindow != nil || app.isAskingPagesBeforeQuitting || app.onboarding != nil || windows.contains { $0.rootView.overlay != nil }
                        || NSApp.windows.contains { $0.attachedSheet != nil || Self.isTypedIn($0) },
                    listening: ListenToPage.shared.speakingTabID != nil && ListenToPage.shared.status != .paused,
                    // (An agent that is being updated would be left half there, and the code of a sign-in no longer be good for anything.)
                    downloads: app.engine.downloads.items.contains { $0.status == .inProgress } || !AgentUpdates.running.isEmpty
                        || RemoteHostSignIns.shared.isBusy || MacTerminals.shared.isBusy,
                    drafts: AgentPaneDrafts.somethingIsUnsent(controllers: panes, remote: remote),
                    working: work.working + panes.count(where: \.isStartPending), questions: work.needsYou,
                    guestsWork: sessions.sessions.values.contains { !ours.contains($0.id) && sessions.clock().timeIntervalSince($0.lastCallAt) < AgentBridgeCLI.idleTimeout },
                    sincePress: RemoteHost.shared.lastPressAt.map { now - $0 } ?? .infinity,
                    lookedAtFor: lookedAtSince.map { now - $0 },
                    quietFor: min(quietSince.map { now - $0 } ?? 0, lastDone),
                    // The clock may have been set back: then it isn't known, and counts as long ago.
                    sinceLast: (defaults.object(forKey: Self.lastKey) as? Date).map { -$0.timeIntervalSinceNow }.flatMap { $0 < 0 ? nil : $0 } ?? .infinity,
                    sinceRefusal: refusedAt.map { now - $0 } ?? .infinity)
    }

    private var nobodyIsHere: Bool { KeepWorking.shared.isAway || Self.nobodyIsAtTheScreen }

    /// A field of Settings with something typed that isn't saved yet.
    private static func isTypedIn(_ window: NSWindow) -> Bool {
        guard window.isVisible, window.windowController is AereSettingsWindowController,
              let field = window.firstResponder as? NSTextView, field.isEditable else { return false }
        for view in sequence(first: field as NSView, next: \.superview) where view is SettingsSearchField { return false }
        return field.undoManager?.canUndo == true
    }

    /// The screen is locked, or nobody touched the Mac for hours.
    static var nobodyIsAtTheScreen: Bool { isUntouched(for: untouched) }

    private static func isUntouched(for seconds: TimeInterval) -> Bool {
        if RemoteHostAlerts.isScreenLocked { return true }
        guard let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) >= seconds
    }

    /// Whether every page can come back as it is: nothing typed in it, no call, nothing playing, no question on it. The same as
    /// before a tab is put to sleep.
    static func pagesMayGo(_ tabs: [WebKitTab], completion: @escaping @MainActor (Bool) -> Void) {
        guard let tab = tabs.first else { return completion(true) }
        tab.checkCanSleep { mayGo in
            guard mayGo else { return completion(false) }
            pagesMayGo(Array(tabs.dropFirst()), completion: completion)
        }
    }

    // MARK: Installing

    /// `pagesGet`: from a phone, what a page gets that would ask. Leave: the person was told there that what is typed in it goes.
    func install(pagesGet answer: LeaveAnswer? = nil) {
        quietLog.notice("installing an update \(answer == nil ? "while nobody is here" : "from a phone", privacy: .public)")
        defaults.set(Date(), forKey: Self.lastKey)
        LeavePageGate.answersForPerson = {
            // Called off, and somebody quits Aere there: they are asked as always.
            guard AereUpdateCenter.shared.phase == .installing else { return nil }
            guard let answer else { return QuietUpdate.shared.nobodyIsHere ? .stay : nil }
            if !answer.mayGo { RemoteHostUpdates.shared.wasHeldUp() }
            return answer
        }
        installs += 1
        let install = installs
        AereUpdateCenter.shared.installWaiting()
        // Still here, whatever became of it: from now on a page asks the person again.
        DispatchQueue.main.asyncAfter(deadline: .now() + AereUpdateCenter.quitSeconds + 5) {
            MainActor.assumeIsolated { if self.installs == install, LeavePageGate.answersForPerson != nil { self.wasRefused() } }
        }
    }

    /// A page wouldn't come back as it is.
    private func pageHeldItUp() {
        RemoteHostUpdates.shared.wasHeldUp()
        wasRefused()
    }

    /// Sparkle had to open it first, and has. Whether Aere restarts now is looked at anew.
    func waitsAgain() {
        guard LeavePageGate.answersForPerson != nil else { return }
        LeavePageGate.answersForPerson = nil
        defaults.removeObject(forKey: Self.lastKey)
    }

    /// The restart didn't happen (`AereUpdateCenter.quitWasRefused`), or isn't tried.
    func wasRefused() {
        refusedAt = ProcessInfo.processInfo.systemUptime
        guard LeavePageGate.answersForPerson != nil else { return }
        LeavePageGate.answersForPerson = nil
        defaults.removeObject(forKey: Self.lastKey)
        quietLog.notice("the update waits: something kept Aere open")
    }

    /// Aere quits, whatever for.
    func willQuit() {
        if AereUpdateCenter.shared.phase == .installing, KeepWorking.shared.isAway { defaults.set(Date(), forKey: Self.returnsAwayKey) }
    }

    /// Asked once, at launch.
    func takeReturnsAway() -> Bool {
        defer { defaults.removeObject(forKey: Self.returnsAwayKey) }
        guard let quit = defaults.object(forKey: Self.returnsAwayKey) as? Date else { return false }
        return (0..<Self.returnsWithin).contains(-quit.timeIntervalSinceNow)
    }
}
