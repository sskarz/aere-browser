//
//  AgentSessionManager.swift
//  Aere Browser
//
//  (M18 Phase 2, stream sessions-profile) Owns agent sessions (`AgentSessionProviding`), the Agent profile and its
//  Agents Space (`AgentProfile`), the agent window (`AgentWindowCoordinator`), marking (`AgentMarking`) and take over /
//  give back / stop (`AgentControl`). `install()` only sets cheap hooks and one settings observer; nothing runs while
//  `AereSettings.agentsEnabled` is false (the off rule): no profile, no window, no timers.
//

import AppKit
import Foundation

@MainActor
final class AgentSessionManager: AgentSessionProviding {
    static let shared = AgentSessionManager()

    /// Ring colours, distinct per open session (readable on paper and on dark paper; none is the cursor red).
    static let palette = ["#2F6FDE", "#2E9E6B", "#E08A1E", "#8A4FD6", "#14A3B8", "#C2417A"]

    private(set) var sessions: [AgentSessionID: AgentSession] = [:]
    private var openOrder: [AgentSessionID] = []
    private var settingsObserver: NSObjectProtocol?
    private var signedInObserver: NSObjectProtocol?

    let windows = AgentWindowCoordinator()
    let control = AgentControl()
    /// Time source (tests move it to check the idle task rule).
    var clock: () -> Date = { Date() }

    var openSessionIDs: [AgentSessionID] { openOrder }

    private init() {}

    // MARK: Install / reset

    /// Called by `AgentSessionsFeature.install()` at launch: hooks and one observer, no work.
    static func install() {
        shared.applyHooks()
        shared.observeSettings()
    }

    /// Tests: closes every session, forgets the agent window and every in-memory marking / control state, and sets the
    /// hooks again as `install()` left them.
    static func resetForTests() {
        shared.closeAllSessions()
        shared.windows.forget()
        shared.control.reset()
        AgentMarking.resetForTests()
        AgentOffscreenHost.shared.resetForTests()
        shared.clock = { Date() }
        shared.applyHooks()
    }

    func applyHooks() {
        AgentServices.shared.sessions = self
        AgentSessionDirectory.context = { [weak self] id in self?.sessions[id] }
        AgentSessionDirectory.all = { [weak self] in self.map { Array($0.sessions.values) } ?? [] }
        AgentMarking.install()
        AgentInputHooks.userInput = { [weak self] tab, input in self?.userDidInput(tab, input) }
        AgentInputHooks.stopRequested = { [weak self] tab in self?.stopRequested(tab) ?? false }
        AgentInputHosting.install()
        // `AgentNavigationHooks.tabDidOpenChild` belongs to AgentSafety (strict mode, the audit); it hands the child to
        // the session through `AgentSessionChildTabTracking`.
    }

    private func observeSettings() {
        guard settingsObserver == nil else { return }
        settingsObserver = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                                  queue: .main) { [weak self] note in
            let enabled = note.userInfo?["enabled"] as? Bool ?? false
            MainActor.assumeIsolated { self?.agentsEnabledDidChange(enabled) }
        }
        signedInObserver = NotificationCenter.default.addObserver(forName: AereSettings.agentsSignedInSessionsDidChange,
                                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.signedInSessionsDidChange() }
        }
    }

    /// (Review round, #1685) "Let agents use my signed-in sessions" turned off (or its consent gone): every session
    /// already acting in the user's profile ends now (its tabs lose agent control, its cards are cancelled, calls in
    /// flight are answered); the next call gets "This session ended".
    private func signedInSessionsDidChange() {
        guard !AereSettings.shared.agentsMayUseSignedInSessions else { return }
        for id in openOrder where sessions[id]?.usesSignedInSessions == true { closeSession(id) }
    }

    private func agentsEnabledDidChange(_ enabled: Bool) {
        if enabled {
            if let workspace = AereAppController.shared.workspace { _ = try? AgentProfile.ensure(in: workspace) }
        } else {
            closeAllSessions()
            AgentAttentionModel.shared.agentsTurnedOff()
            windows.closeAll()
            AgentOffscreenHost.shared.close()
        }
    }

    // MARK: AgentSessionProviding

    func openSession(for agent: AgentIdentity) async throws -> any AgentSessionHandle {
        try await openSession(for: agent, homeWindow: nil)
    }

    /// (2026-12-12) `homeWindow`: the Agent pane's window; the session's pages open as tabs there.
    func openSession(for agent: AgentIdentity, homeWindow: BrowserWindowController?) async throws -> any AgentSessionHandle {
        let settings = AereSettings.shared
        guard settings.agentsEnabled else {
            throw AgentError.make(.agentsOff, "Agents are switched off in Aere.",
                                  "Ask the user to turn on Settings > Agents > Let coding agents use Aere.")
        }
        guard let workspace = AereAppController.shared.workspace, !workspace.isIncognito else {
            throw AgentError.make(.internalError, "Aere isn't ready yet.", "Try again in a moment.")
        }
        let signedIn = settings.agentsMayUseSignedInSessions
        let profileID: UUID
        let agentProfile = try AgentProfile.ensure(in: workspace)
        let home = homeWindow.flatMap { $0.isIncognito || windows.isAgentWindow($0) ? nil : $0 }
        if signedIn {
            profileID = (home ?? userBrowser())?.currentSpace.profileID ?? workspace.visibleProfiles.first?.id ?? agentProfile.profile.id
        } else {
            profileID = agentProfile.profile.id
        }
        let used = Set(sessions.values.map(\.colorHex))
        let color = Self.palette.first { !used.contains($0) } ?? Self.palette[sessions.count % Self.palette.count]
        let session = AgentSession(id: .make(), agent: agent, colorHex: color, profileID: profileID,
                                   usesSignedInSessions: signedIn, manager: self)
        session.homeWindow = home
        sessions[session.id] = session
        openOrder.append(session.id)
        NotificationCenter.default.post(name: AgentSessionDirectory.didChangeNotification, object: nil)
        return session
    }

    func closeSession(_ id: AgentSessionID) {
        guard let session = sessions[id] else { return }
        sessions[id] = nil
        openOrder.removeAll { $0 == id }
        AgentAttentionModel.shared.sessionClosing(id)
        session.end()
        NotificationCenter.default.post(name: AgentSessionDirectory.didChangeNotification, object: nil)
    }

    func closeAllSessions() {
        for id in openOrder { closeSession(id) }
    }

    func session(for tab: BrowserTabHandle) -> AgentSession? {
        tab.state.agentControl.flatMap { sessions[$0.sessionID] }
    }

    // MARK: Placement of agent tabs

    /// The user's own window: the front one that isn't incognito and isn't the agent window.
    func userBrowser() -> BrowserWindowController? {
        let app = AereAppController.shared
        func eligible(_ controller: BrowserWindowController) -> Bool {
            !controller.isIncognito && !windows.isAgentWindow(controller)
        }
        if let current = app.currentBrowser, eligible(current) { return current }
        return app.browserControllers.first(where: eligible)
    }

    /// Tabs some window shows as its selection.
    func shownTabIDs() -> Set<UUID> {
        Set(AereAppController.shared.browserControllers.compactMap(\.selectedTabID))
    }

    /// Opens a new agent tab for `session` (marked and attached before its first load, so the navigation gate and the
    /// driver's scripts see the first document) and starts loading `url`.
    func openAgentTab(url: URL, for session: AgentSession, driver: any AgentDriving) async throws -> WebKitTab {
        guard let workspace = AereAppController.shared.workspace else {
            throw AgentError.make(.internalError, "Aere isn't ready yet.", "Try again in a moment.")
        }
        let target: Workspace
        let space: Space
        var agentWindow: BrowserWindowController?
        /// The data (cookies, storage) the tab uses when it isn't its Space's own (the Agent profile's, in a Space of
        /// the person's).
        var dataProfile: Profile?
        if let home = session.homeWindow, !home.isIncognito, home.window != nil,
           AereAppController.shared.browserControllers.contains(where: { $0 === home }) {
            // (2026-12-12) The pane's chat: a tab in the window's sidebar, in the Space it shows, marked as the agent's.
            // Without signed-in sessions it keeps the Agent profile's separate data.
            target = home.workspace
            if session.usesSignedInSessions {
                guard let found = home.currentSpace.profileID == session.profileID ? home.currentSpace
                    : target.spaces.first(where: { $0.profileID == session.profileID }) else {
                    throw AgentError.make(.internalError, "The session's profile has no Space.")
                }
                space = found
            } else {
                space = home.currentSpace
                dataProfile = try AgentProfile.ensure(in: target).profile
            }
        } else if session.usesSignedInSessions {
            guard let browser = userBrowser() else {
                throw AgentError.make(.internalError, "There is no window of the user's to open the tab in.",
                                      "Ask the user to open an Aere window.")
            }
            guard !browser.isIncognito else { throw AgentError.make(.blocked, "Private windows are off limits to agents.") }
            target = browser.workspace
            guard let found = browser.currentSpace.profileID == session.profileID ? browser.currentSpace
                : target.spaces.first(where: { $0.profileID == session.profileID }) else {
                throw AgentError.make(.internalError, "The session's profile has no Space.")
            }
            space = found
        } else {
            target = workspace
            let placed = try AgentProfile.ensure(in: workspace)
            space = placed.space
            agentWindow = try windows.controller(for: workspace, showing: space)
        }
        guard !target.isIncognito else { throw AgentError.make(.blocked, "Private windows are off limits to agents.") }
        let item = target.openTab(url: url, in: space, load: false, dataProfile: dataProfile)
        guard let tab = target.tab(for: item) as? WebKitTab else {
            throw AgentError.make(.internalError, "The tab couldn't be created.")
        }
        tab.state.agentControl = session.controlState
        session.adopt(tab)
        AgentSafety.wireDriver(driver)  // the upload folders are set before the first attach
        do {
            try await driver.attach(AgentTabID(tab.id))
        } catch {
            tab.state.agentControl = nil
            target.closeItem(item.id)
            if let error = error as? AgentError { throw error }
            throw AgentError.make(.internalError, "The driver couldn't attach: \(error.localizedDescription)")
        }
        if let agentWindow {
            agentWindow.selectTab(id: item.id)
        } else {
            tab.wake()
        }
        // The agent window sits behind others: WebKit mustn't treat its pages as hidden (throttled timers, no frames).
        if let webView = tab.webView { WebKitTab.ignoreWindowOcclusion(webView) }
        return tab
    }

    func tabDidOpenChild(parent: WebKitTab, child: WebKitTab) {
        guard let state = parent.state.agentControl, let session = sessions[state.sessionID] else { return }
        session.adopt(child)
        if let driver = AgentServices.shared.driver {
            AgentSafety.wireDriver(driver)
            Task { @MainActor in try? await driver.attach(AgentTabID(child.id)) }
        }
    }
}

extension AgentSession: AgentSessionChildTabTracking {
    /// A page of this session opened a pop-up / new tab (called by AgentSafety's `tabDidOpenChild`).
    func sessionDidOpenChildTab(_ child: WebKitTab, from parent: WebKitTab) {
        AgentSessionManager.shared.tabDidOpenChild(parent: parent, child: child)
    }
}
