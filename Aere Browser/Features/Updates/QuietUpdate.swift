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
//  A page that wants to ask "Leave this page?" after all gets Stay (`LeavePageGate.nobodyIsThere`), never Leave: the
//  update then waits for another hour.
//

import AppKit
import OSLog

nonisolated private let quietLog = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "updates")

@MainActor
final class QuietUpdate {
    static let shared = QuietUpdate()

    /// Why a waiting update isn't installed now. The first one that holds, the most lasting first.
    enum Obstacle: Equatable {
        case personIsHere
        /// A private window, a Little Arc: gone after a restart.
        case passingWindow
        case sheet, download
        /// Words for an agent that weren't sent.
        case draft
        case agentsWork(Int), questionsWait(Int)
        /// The agents have only just finished: a project's coordinator may be about to go on.
        case justFinished
        /// Aere restarted by itself, or tried to, not long ago.
        case lately
    }

    /// What `obstacle` goes by.
    struct Look: Equatable {
        /// Every window was put away, or nobody can be at the screen.
        var nobodyIsHere = true
        var passingWindows = false
        var sheets = false
        var downloads = false
        var drafts = false
        var working = 0
        var questions = 0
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
    static let lastKey = "aere.updates.quietAt"
    /// Aere was put away when it quit for an update, so it comes up put away again.
    static let returnsAwayKey = "aere.updates.returnsAway"

    private var timer: Timer?
    private var quietSince: TimeInterval?
    private var refusedAt: TimeInterval?
    private var isAsking = false
    private var app: AereAppController { .shared }
    private var defaults: UserDefaults { AereSettings.shared.defaults }

    nonisolated static func obstacle(_ look: Look) -> Obstacle? {
        if !look.nobodyIsHere { return .personIsHere }
        if look.passingWindows { return .passingWindow }
        if look.sheets { return .sheet }
        if look.downloads { return .download }
        if look.drafts { return .draft }
        if look.working > 0 { return .agentsWork(look.working) }
        if look.questions > 0 { return .questionsWait(look.questions) }
        if look.quietFor < 180 { return .justFinished }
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
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { QuietUpdate.shared.check() } }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check() {
        guard isReady, KeepWorking.shared.isOn, AereSettings.shared.agentsEnabled, !isAsking else { return }
        guard Self.obstacle(look()) == nil else { return }
        isAsking = true
        Self.pagesMayGo(LeavePageGate.tabsThatMayAsk(app.engine.openTabs)) { [weak self] mayGo in
            guard let self else { return }
            self.isAsking = false
            // The pages took a moment: somebody may be back.
            guard self.isReady, Self.obstacle(self.look()) == nil else { return }
            guard mayGo else { return self.wasRefused() }
            self.install()
        }
    }

    /// An update waits, and the card isn't in the middle of something else.
    private var isReady: Bool {
        let center = AereUpdateCenter.shared
        return center.waitingOffer != nil && (center.phase == .hidden || center.phase == .ready)
    }

    private func look() -> Look {
        let now = ProcessInfo.processInfo.systemUptime
        let work = KeepWorking.shared.work()
        if work.isAny { quietSince = nil } else if quietSince == nil { quietSince = now }
        return Look(nobodyIsHere: KeepWorking.shared.isAway || Self.nobodyIsAtTheScreen,
                    passingWindows: app.browserControllers.contains { $0.isIncognito } || !app.littleArcControllers.isEmpty,
                    sheets: NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil } || app.onboarding != nil,
                    downloads: app.engine.downloads.items.contains { $0.status == .inProgress },
                    drafts: AgentPaneDrafts.somethingIsUnsent(in: NSApp.windows, controllers: app.browserControllers
                        .filter(\.hasAgentPaneController).map(\.agentPaneController)),
                    working: work.working, questions: work.needsYou,
                    quietFor: quietSince.map { now - $0 } ?? 0,
                    // The clock may have been set back: then it isn't known, and counts as long ago.
                    sinceLast: (defaults.object(forKey: Self.lastKey) as? Date).map { -$0.timeIntervalSinceNow }.flatMap { $0 < 0 ? nil : $0 } ?? .infinity,
                    sinceRefusal: refusedAt.map { now - $0 } ?? .infinity)
    }

    /// The screen is locked, or nobody touched the Mac for hours.
    static var nobodyIsAtTheScreen: Bool {
        if RemoteHostAlerts.isScreenLocked { return true }
        guard let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) >= untouched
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

    private func install() {
        quietLog.notice("installing an update while nobody is here")
        defaults.set(Date(), forKey: Self.lastKey)
        LeavePageGate.nobodyIsThere = true
        AereUpdateCenter.shared.installWaiting()
        // Still here, whatever became of it: from now on a page asks the person again.
        DispatchQueue.main.asyncAfter(deadline: .now() + AereUpdateCenter.quitSeconds + 5) {
            MainActor.assumeIsolated { if LeavePageGate.nobodyIsThere { self.wasRefused() } }
        }
    }

    /// The restart didn't happen (`AereUpdateCenter.quitWasRefused`), or a page wouldn't come back as it is.
    func wasRefused() {
        refusedAt = ProcessInfo.processInfo.systemUptime
        guard LeavePageGate.nobodyIsThere else { return }
        LeavePageGate.nobodyIsThere = false
        defaults.removeObject(forKey: Self.lastKey)
        quietLog.notice("the update waits: something kept Aere open")
    }

    /// Aere quits, whatever for.
    func willQuit() {
        if AereUpdateCenter.shared.phase == .installing, KeepWorking.shared.isAway { defaults.set(true, forKey: Self.returnsAwayKey) }
    }

    /// Asked once, at launch.
    func takeReturnsAway() -> Bool {
        defer { defaults.removeObject(forKey: Self.returnsAwayKey) }
        return defaults.bool(forKey: Self.returnsAwayKey)
    }
}
