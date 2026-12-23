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
    /// Quit means quit: "Quit and Stop Agents", the move to Applications.
    private var quitsForReal = false
    private var wentAwayAt: TimeInterval = 0
    /// Since when a closed window, or (under `self`) Aere, has nothing to stay for.
    private var idleSince: [ObjectIdentifier: TimeInterval] = [:]
    private var lookPending = false
    private var idleTimer: Timer?
    private var activity: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private let mark = KeepWorkingMark()

    /// How long nothing may be at work before Aere quits, or a closed window goes: longer than the coordinator waits before it
    /// reads its threads' reports (`ProjectInbox.maxHold`), so a project isn't cut off between two of its steps.
    static var idleTime: TimeInterval = 180
    /// Aere becomes active for a moment while it leaves the Dock: that isn't the person coming back.
    private static let leavingTime: TimeInterval = 1

    private var app: AereAppController { .shared }
    /// Tests share the screen with the person: no Dock, no menu bar, no focus.
    private var isQuiet: Bool { app.launchOptions.isNonIntrusiveTesting || app.launchOptions.isXCTestHost }

    // MARK: The setting

    var isOn: Bool { AereSettings.shared.defaults.bool(forKey: Self.key) }

    func set(_ on: Bool) {
        AereSettings.shared.defaults.set(on, forKey: Self.key)
        RemoteHost.shared.changed()
        look()
    }

    // MARK: Closing and quitting

    /// The person closes `window` (its pages agreed already). True: it was put away instead.
    func putsAway(_ window: BrowserWindowController) -> Bool {
        guard isOn, AereSettings.shared.agentsEnabled, !window.isIncognito, window.putAway == nil,
              !AgentSessionManager.shared.windows.isAgentWindow(window) else { return false }
        let isLast = !app.openBrowserControllers.contains { $0 !== window && !$0.isIncognito && !AgentSessionManager.shared.windows.isAgentWindow($0) }
        let now = work()
        guard hasWork(window) || isLast && (now.isAny || now.isShared) else { return false }
        app.saveWindowSession(closing: window)
        leaveScreen(window, isLast ? .withAere : .closed)
        app.browserWindowLeft(window)
        unloadPages(of: window.workspace)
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
        app.saveWindowSession()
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
        if !isQuiet {
            NSApp.hide(nil)
            NSApp.setActivationPolicy(.accessory)
        }
        AgentMonitorController.shared.refresh()
        look()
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
    }

    /// As when the last window of a workspace closes; an agent keeps the page it works on.
    private func unloadPages(of workspace: Workspace) {
        guard !app.openBrowserControllers.contains(where: { $0.workspace === workspace }) else { return }
        workspace.hibernateAll(exceptAgents: true)
    }

    // MARK: Coming back

    /// Shows the windows that come back with Aere, if no window is open. The front one, or nil when there was nothing to show.
    @discardableResult
    func comeBack() -> BrowserWindowController? {
        guard !app.openBrowserControllers.contains(where: { !AgentSessionManager.shared.windows.isAgentWindow($0) }) else { return nil }
        let all = app.browserControllers.filter { $0.putAway != nil }
        let withAere = all.filter { $0.putAway == .withAere }
        let windows = withAere.isEmpty ? all : withAere
        guard let front = windows.last(where: { !AgentSessionManager.shared.windows.isAgentWindow($0) }) else { return nil }
        for window in windows where window !== front {
            returned(window)
            // An agent's own window stays behind the person's, as when it was opened.
            if isQuiet || AgentSessionManager.shared.windows.isAgentWindow(window) { window.window?.orderBack(nil) } else { window.window?.orderFront(nil) }
        }
        returned(front)
        if isQuiet {
            front.window?.orderBack(nil)
        } else {
            NSApp.activate()
            front.window?.makeKeyAndOrderFront(nil)
        }
        return front
    }

    /// `window` is on its way to the screen again, whoever asked for it (`BrowserWindow.makeKeyAndOrderFront`).
    func returned(_ window: BrowserWindowController) {
        guard window.putAway != nil else { return }
        window.putAway = nil
        endAway()
        window.returnToScreen()
        look()
        RemoteHost.shared.changed()  // a device that asks meanwhile shows its card now
    }

    private func endAway() {
        guard isAway else { return }
        isAway = false
        if !isQuiet {
            NSApp.setActivationPolicy(.regular)
            NSApp.unhideWithoutActivation()
        }
        AgentMonitorController.shared.refresh()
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
                guard let self, self.isAway, !self.isQuiet,
                      ProcessInfo.processInfo.systemUptime - self.wentAwayAt > Self.leavingTime else { return }
                // A link's own small window, or a sign-in, is what the person asked for: the browser's windows wait.
                if NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey && $0.level.rawValue < NSWindow.Level.statusBar.rawValue
                    && $0 !== AgentOffscreenHost.shared.window }) {
                    self.endAway()
                    self.look()
                } else {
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
        work.isShared = AereSettings.shared.agentsEnabled && RemoteHost.shared.isSharing && !RemoteHost.shared.devices.isEmpty
        return work
    }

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

    /// The agents are done and the person quit long ago.
    private func finish() {
        if hadWork {
            AgentAttentionSignals.system.postNote(identifier: "aere.keepWorking.done", title: "Your agents are done",
                                                  body: "Aere has quit now too. Open it to read what they did.")
        }
        quitForReal()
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
        idleSince = [:]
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
