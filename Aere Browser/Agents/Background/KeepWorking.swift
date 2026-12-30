//
//  KeepWorking.swift
//  Aere Browser
//
//  (Your Machines, step 3) "Keep agents working when Aere is closed", off until the person turns it on.
//
//  A window owns its chats, so a window with an agent at work isn't closed: it is put away. It leaves the screen, its pages
//  are unloaded, and nothing of the app counts it as open (`AereAppController.currentBrowser`, the saved session), but its
//  chats go on. ⌘Q puts every window away the same way, and Aere leaves the Dock. Aere's mark in the menu bar
//  (`KeepWorkingMark`) says what goes on, opens Aere again and really quits it.
//
//  Only the person's own Quit is taken this way. The Dock's Quit, logging out, a restart and an update quit Aere for real.
//

import AereAgentKit
import AppKit

@MainActor
final class KeepWorking {
    static let shared = KeepWorking()
    static let key = "aere.agents.keepWorking"

    /// Why a window is off the screen though it isn't closed.
    enum PutAway {
        /// The person closed it while others stayed open: it goes for good once its agents are done.
        case closed
        /// It was the last one open, or Aere was quit: it comes back with Aere.
        case withAere
    }

    /// What the mark in the menu bar says.
    struct Work: Equatable {
        var working = 0
        var needsYou = 0
        /// Another device may open this Mac's projects at any time.
        var isShared = false
        var isAny: Bool { working + needsYou > 0 }
    }

    /// The person quit Aere, and it stayed for its agents.
    private(set) var isAway = false
    /// What the mark says now; nil: no mark.
    private(set) var shown: Work?
    /// Agents worked since the person quit (so there is something to tell when they are done).
    private var hadWork = false
    /// "Your agents are done" may still be in Notification Center, also from before this launch.
    private var mayShowDone = true
    private static let doneNote = "aere.keepWorking.done"
    /// Quit means quit: "Quit and Stop Agents", the move to Applications.
    private var quitsForReal = false
    private var wentAwayAt: TimeInterval = 0
    /// The window that was in front when the person quit.
    private weak var front: BrowserWindowController?
    /// Since when a closed window, or (under `self`) Aere, has nothing to stay for.
    private var idleSince: [ObjectIdentifier: TimeInterval] = [:]
    /// The questions asked in put-away windows, each told about once: note identifier → whether its notification went out.
    private var questions: [String: Bool] = [:]
    private var lookPending = false
    private var idleTimer: Timer?
    private var activity: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private let mark = KeepWorkingMark()

    /// How long nothing may be at work before Aere quits, or a closed window goes: much longer than the coordinator waits
    /// before it reads its threads' reports (`ProjectInbox.maxHold`), so a project isn't cut off between two of its steps.
    static var idleTime: TimeInterval = 180
    /// Aere becomes active for a moment while it leaves the Dock: that isn't the person coming back.
    private static let leavingTime: TimeInterval = 1
    /// The updater makes Aere active too, a moment after it came up put away.
    private static let arrivingTime: TimeInterval = 10

    private var app: AereAppController { .shared }
    /// Tests share the screen with the person: no Dock, no menu bar, no focus.
    private var isQuiet: Bool { app.launchOptions.isNonIntrusiveTesting || app.launchOptions.isXCTestHost }

    // MARK: The setting

    var isOn: Bool { AereSettings.shared.defaults.bool(forKey: Self.key) }

    func set(_ on: Bool) {
        AereSettings.shared.defaults.set(on, forKey: Self.key)
        // Asked for while the person is here: "Your agents are done" comes when they aren't.
        if on, !isQuiet { SystemNotificationSink.shared.requestAuthorizationIfNeeded() }
        RemoteHost.shared.changed()
        look()
    }

    // MARK: Starting

    /// This launch shows no window: macOS opened Aere at login, or it was put away when it restarted for an update. Decided
    /// once (`decideHowToComeUp`), and over as soon as the person asks for a window.
    private(set) var comesUpAway = false

    func decideHowToComeUp() {
        let returnsAway = QuietUpdate.shared.takeReturnsAway()
        let isLogin = OpensAtLogin.isPossible && OpensAtLogin.isThisLaunch && OpensAtLogin.isAeres
        // (At a login with nobody to stay for, Aere would only quit again.)
        comesUpAway = isOn && AereSettings.shared.agentsEnabled && (returnsAway || isLogin && isShared)
    }

    /// The person wants to see Aere before it is up, or it came up another way.
    func comesUpInSight() { comesUpAway = false }

    // MARK: Closing and quitting

    /// The person closes `window` (its pages agreed already). True: it was put away instead.
    func putsAway(_ window: BrowserWindowController) -> Bool {
        guard isOn, AereSettings.shared.agentsEnabled, !window.isIncognito, window.putAway == nil, !isAgentWindow(window) else { return false }
        let isLast = !app.openBrowserControllers.contains { $0 !== window && !$0.isIncognito && !isAgentWindow($0) }
        let now = work()
        guard hasWork(window) || isLast && (now.isAny || now.isShared) else { return false }
        app.saveWindowSession(closing: window)
        leaveScreen(window, isLast ? .withAere : .closed)
        app.browserWindowLeft(window)
        AgentSafety.shared?.presenter.placeAgain()  // a question in it goes to a window that is still open
        unloadPages(of: window.workspace)
        leaveNextFullScreen()
        look()
        return true
    }

    /// The person quits (⌘Q, the menu): whether Aere stays for its agents. Asked before the pages are.
    var staysWhenQuit: Bool {
        guard isOn, AereSettings.shared.agentsEnabled, !quitsForReal, app.onboarding == nil,
              // The Dock, logging out, a restart and the updater ask with an Apple event.
              NSAppleEventManager.shared().currentAppleEvent == nil else { return false }
        let now = work()
        return now.isAny || now.isShared
    }

    /// Every page agreed to go: the windows leave the screen and Aere the Dock.
    func goAway() {
        follow()
        // An app that waits for a sign-in here hears that it was cancelled (`prepareForTermination`).
        AppSignInCenter.shared.cancelAll()
        app.saveWindowSession()
        front = app.orderedBrowserControllers.first { !$0.isIncognito && !isAgentWindow($0) }
        for window in app.browserControllers where window.isIncognito { window.window?.close() }
        app.closeSideWindows()
        let windows = app.openBrowserControllers
        for window in windows { leaveScreen(window, .withAere) }
        for window in windows { app.browserWindowLeft(window) }
        var workspaces: [Workspace] = []
        for window in windows where !workspaces.contains(where: { $0 === window.workspace }) { workspaces.append(window.workspace) }
        workspaces.forEach(unloadPages(of:))
        // A copied password doesn't outlive the app (`prepareForTermination`).
        app.passwords?.shutDown()
        isAway = true
        hadWork = false
        wentAwayAt = ProcessInfo.processInfo.systemUptime
        AgentMonitorController.shared.refresh()
        leaveNextFullScreen()
        look()
    }

    /// Windows in full screen leave it one after the other (macOS refuses two at once) before they leave the screen; then Aere
    /// leaves the Dock. Told by each window that is done (`windowDidExitFullScreen`).
    func leaveNextFullScreen() {
        if let next = putAwayWindows.compactMap(\.window).first(where: { $0.isVisible && $0.styleMask.contains(.fullScreen) }) {
            next.toggleFullScreen(nil)
        } else if isAway, !isQuiet, NSApp.activationPolicy() != .accessory {
            wentAwayAt = ProcessInfo.processInfo.systemUptime
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
        }
    }

    /// Quits, whatever is at work.
    func quitForReal() {
        quitsForReal = true
        NSApp.terminate(nil)
        // Still here: a page asked and the person stayed.
        quitsForReal = false
    }

    /// Runs `quit`, which quits Aere, whatever is at work.
    func lettingQuit(_ quit: () -> Void) {
        quitsForReal = true
        quit()
        quitsForReal = false
    }

    private func leaveScreen(_ window: BrowserWindowController, _ why: PutAway) {
        follow()
        window.putAway = why
        window.leaveScreen()
        // The person saw these: only a new question is news.
        for (note, _, _) in waitingQuestions() where questions[note] == nil { questions[note] = false }
    }

    /// As when the last window of a workspace closes; an agent keeps the page it works on.
    private func unloadPages(of workspace: Workspace) {
        guard !app.openBrowserControllers.contains(where: { $0.workspace === workspace }) else { return }
        workspace.hibernateAll(exceptAgents: true)
    }

    // MARK: Coming back

    /// Shows the windows that left with Aere, unless the person has a window open. The front one, or nil when there was nothing
    /// to show. A window that was closed while others stayed open doesn't come back by itself.
    @discardableResult
    func comeBack() -> BrowserWindowController? {
        guard !app.openBrowserControllers.contains(where: { !$0.isIncognito && !isAgentWindow($0) }) else { return nil }
        let windows = app.browserControllers.filter { $0.putAway == .withAere && !isAgentWindow($0) }
        guard let window = windows.first(where: { $0 === front }) ?? windows.last else { return nil }
        returned(window)
        if isQuiet {
            window.window?.orderBack(nil)
        } else {
            NSApp.activate()
            window.window?.makeKeyAndOrderFront(nil)
        }
        return window
    }

    /// `window` is on its way to the screen again, whoever asked for it (`BrowserWindow.makeKeyAndOrderFront`). The windows that
    /// left with Aere come back together, behind it.
    func returned(_ window: BrowserWindowController) {
        guard window.putAway != nil else { return }
        let others = isAway || window.putAway == .withAere ? app.browserControllers.filter { $0.putAway == .withAere && $0 !== window } : []
        window.putAway = nil
        others.forEach { $0.putAway = nil }
        endAway()
        for other in others {
            other.returnToScreen()
            // An agent's own window stays behind the person's, as when it was opened.
            if isQuiet || isAgentWindow(other) { other.window?.orderBack(nil) } else { other.window?.orderFront(nil) }
        }
        window.returnToScreen()
        app.showStoreIssueOnce(in: window)
        look()
        RemoteHost.shared.changed()  // a device that asks meanwhile shows its card now
    }

    /// A window that wasn't put away comes up: the person is back, or never had one.
    func windowOpened() {
        takeDoneNoteBack()
        guard isAway else { return }
        endAway()
        look()
    }

    private func isAgentWindow(_ window: BrowserWindowController) -> Bool { AgentSessionManager.shared.windows.isAgentWindow(window) }

    private func endAway() {
        guard isAway else { return }
        isAway = false
        comesUpAway = false
        takeDoneNoteBack()
        if !isQuiet {
            NSApp.setActivationPolicy(.regular)
            NSApp.unhideWithoutActivation()
        }
        AgentMonitorController.shared.refresh()
    }

    /// The person has Aere open again: they see for themselves.
    private func takeDoneNoteBack() {
        guard mayShowDone else { return }
        mayShowDone = false
        AgentAttentionSignals.system.removeNote(identifier: Self.doneNote)
    }

    private func follow() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        // A chat's browser session may wait for the person too (a site's card).
        for name in [AgentMonitorCenter.didChangeNotification, RemoteHost.didChange, AereSettings.agentsEnabledDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.chatChanged() }
            })
        }
        // Aere was brought to the front some other way (a notification, a link, Spotlight).
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let sinceAway = ProcessInfo.processInfo.systemUptime - (self?.wentAwayAt ?? 0)
                guard let self, self.isAway, !self.isQuiet, sinceAway > Self.leavingTime else { return }
                // A link's own small window, or a sign-in, is what the person asked for: the browser's windows wait.
                if NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey && $0.level.rawValue < NSWindow.Level.statusBar.rawValue
                    && $0 !== AgentOffscreenHost.shared.window }) {
                    self.endAway()
                    self.look()
                } else if !self.comesUpAway || sinceAway > Self.arrivingTime {
                    self.comeBack()
                }
            }
        })
    }

    // MARK: What goes on

    static func isAtWork(_ chat: AgentPaneChat) -> Bool { chat.isAtWork || ProjectSpaces.status(of: chat).kind == .needsYou }

    /// A project's chats belong together: its coordinator waits for a thread that may be in another window.
    private func hasWork(_ window: BrowserWindowController) -> Bool {
        guard window.hasAgentPaneController else { return false }
        let chats = window.agentPaneController.chats, projects = Set(chats.compactMap(\.projectSpaceID))
        return ProjectSpaces.allChats.contains { chat in
            (chats.contains { $0 === chat } || chat.projectSpaceID.map(projects.contains) ?? false) && Self.isAtWork(chat)
        }
    }

    func work() -> Work {
        var work = Work()
        for chat in ProjectSpaces.allChats where Self.isAtWork(chat) {
            if ProjectSpaces.status(of: chat).kind == .needsYou { work.needsYou += 1 } else { work.working += 1 }
        }
        work.isShared = isShared
        return work
    }

    /// Another device may open this Mac's projects.
    var isShared: Bool { AereSettings.shared.agentsEnabled && RemoteHost.shared.isSharing && !RemoteHost.shared.devices.isEmpty }

    /// Told by every chat on every change: nothing to do unless a window is put away.
    func chatChanged() {
        guard shown != nil || isAway || !putAwayWindows.isEmpty, !lookPending else { return }
        lookPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            MainActor.assumeIsolated {
                self.lookPending = false
                self.look()
            }
        }
    }

    private var putAwayWindows: [BrowserWindowController] { app.browserControllers.filter { $0.putAway != nil } }

    /// Brings the mark in line with what goes on, and lets go of what is done.
    func look() {
        let windows = putAwayWindows
        let now = work()
        if isAway, now.isAny { hadWork = true }
        let isWanted = isAway || !windows.isEmpty && (now.isAny || now.isShared)
        let next = isWanted ? now : nil
        if next != shown {
            shown = next
            if !isQuiet { mark.show(next) }
        }
        holdAwake(isWanted && (now.isAny || now.isShared))
        tellQuestions()

        // Closed windows whose agents are done go for good; so does Aere once the person quit and there is nothing to stay for.
        let uptime = ProcessInfo.processInfo.systemUptime
        let isDone = isAway && !now.isAny && !now.isShared
        let idle = windows.filter { $0.putAway == .closed && !hasWork($0) }
        let ids = Set(idle.map(ObjectIdentifier.init) + (isDone ? [ObjectIdentifier(self)] : []))
        idleSince = idleSince.filter { ids.contains($0.key) }
        for id in ids where idleSince[id] == nil { idleSince[id] = uptime }
        func isOver(_ id: ObjectIdentifier) -> Bool { uptime - (idleSince[id] ?? uptime) >= Self.idleTime }
        for window in idle where isOver(ObjectIdentifier(window)) { window.window?.close() }
        if isDone, isOver(ObjectIdentifier(self)) { return finish() }
        idleTimer?.invalidate()
        idleTimer = nil
        guard let next = idleSince.values.map({ $0 + Self.idleTime - uptime }).filter({ $0 > 0 }).min() else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: next + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    /// The questions waiting in put-away windows. A project's thread says its own (`ProjectInbox.questionWaiting`), and so does a
    /// site's card (`AgentAttentionSignals`).
    private func waitingQuestions() -> [(note: String, chat: AgentPaneChat, request: AgentChatPermissionRequest)] {
        ProjectSpaces.allChats.flatMap { chat -> [(note: String, chat: AgentPaneChat, request: AgentChatPermissionRequest)] in
            guard !chat.permissionQueue.isEmpty, chat.projectSpaceID == nil || chat.isCoordinator,
                  hides(chat) else { return [] }
            return chat.permissionQueue.map { ("aere.keepWorking.question.\(chat.projectKey.uuidString)|\($0.id)", chat, $0) }
        }
    }

    /// The mark's dot is easy to miss: a new question comes as a notification too, which goes once it was answered or its window is back.
    private func tellQuestions() {
        let waiting = waitingQuestions()
        for (note, chat, request) in waiting where questions[note] == nil {
            let isMuted = chat.projectSpaceID.map(ProjectSpaces.isMuted) ?? false
            questions[note] = !isMuted
            guard !isMuted else { continue }
            let words = RemoteHostAlerts.words(request, in: chat)
            AgentAttentionSignals.system.postNote(identifier: note, title: AgentAttentionCaption.singleLine(words.title, limit: 60),
                                                  body: AgentAttentionCaption.singleLine(words.line, limit: 160))
        }
        for (note, isTold) in questions where !waiting.contains(where: { $0.note == note }) {
            questions[note] = nil
            if isTold { AgentAttentionSignals.system.removeNote(identifier: note) }
        }
    }

    /// Aere quits: nobody can answer these any more.
    func takeQuestionsBack() {
        for (note, isTold) in questions where isTold { AgentAttentionSignals.system.removeNote(identifier: note) }
        questions = [:]
    }

    /// The person doesn't see what `chat` asks, even with Aere in front: its window is put away.
    func hides(_ chat: AgentPaneChat) -> Bool { ProjectSpaces.controller(of: chat)?.browser?.putAway != nil }

    /// Every window that could show a question is put away.
    var hidesEverything: Bool {
        !putAwayWindows.isEmpty && !app.openBrowserControllers.contains { !$0.isIncognito && !isAgentWindow($0) }
    }

    /// The agents are done and the person quit long ago.
    private func finish() {
        if hadWork {
            mayShowDone = true
            AgentAttentionSignals.system.postNote(identifier: Self.doneNote, title: "Your agents are done",
                                                  body: "Aere has quit now too. Open it to read what they did.")
        }
        // The notification is on its way for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                let now = self.work()
                if self.isAway, !now.isAny, !now.isShared { self.quitForReal() }
            }
        }
    }

    /// macOS slows down an app without windows (App Nap). The Mac itself may still sleep.
    private func holdAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Agents work while Aere is closed")
        } else if !on, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    // MARK: Tests

    func resetForTests() {
        for window in putAwayWindows { window.putAway = nil }
        isAway = false
        hadWork = false
        mayShowDone = true
        idleSince = [:]
        questions = [:]
        idleTimer?.invalidate()
        idleTimer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if shown != nil, !isQuiet { mark.show(nil) }
        shown = nil
        holdAwake(false)
        Self.idleTime = 180
    }
}
