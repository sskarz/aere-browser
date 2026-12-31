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
        // the session (`AgentSession.sessionDidOpenChildTab`).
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
        // (SEC-H2) A tab the person lent runs on their own signed-in data too: every session gives its lent tabs back
        // (open, unmarked, `AgentSession.takeBack`; the tabs their pages opened go back with them).
        for session in openOrder.compactMap({ sessions[$0] }) {
            for tabID in session.lentTabIDs { session.takeBack(tabID) }
        }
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
    /// (#2415) `profileID`: the chat's own profile, whose logins it uses; nil for the one that window shows.
    func openSession(for agent: AgentIdentity, homeWindow: BrowserWindowController?,
                     profileID: UUID? = nil) async throws -> any AgentSessionHandle {
        try open(for: agent, homeWindow: homeWindow, profileID: profileID)
    }

    /// (Your Machines, step 4b) For an agent of another Mac (`RemoteGuests`): with cookies of its own, neither the person's nor
    /// this Mac's own agents', whatever the setting for those says.
    func openGuestSession(for agent: AgentIdentity, of machine: UUID, homeWindow: BrowserWindowController?) throws -> AgentSession {
        try open(for: agent, homeWindow: homeWindow, guestOf: machine)
    }

    private func open(for agent: AgentIdentity, homeWindow: BrowserWindowController?, profileID wanted: UUID? = nil,
                      guestOf: UUID? = nil) throws -> AgentSession {
        let settings = AereSettings.shared
        guard settings.agentsEnabled else {
            throw AgentError.make(.agentsOff, "Agents are switched off in Aere.",
                                  "Ask the user to turn on Settings > Agents > Let coding agents use Aere.")
        }
        guard let workspace = AereAppController.shared.workspace, !workspace.isIncognito else {
            throw AgentError.make(.internalError, "Aere isn't ready yet.", "Try again in a moment.")
        }
        let home = homeWindow.flatMap { $0.isIncognito || windows.isAgentWindow($0) ? nil : $0 }
        // A chat whose profile is gone gets no other's logins.
        let isGone = wanted.map { id in !(home?.workspace ?? workspace).spaces.contains { $0.profileID == id } } ?? false
        let signedIn = settings.agentsMayUseSignedInSessions && guestOf == nil && !isGone
        let profileID: UUID
        let agentProfile = try AgentProfile.ensure(in: workspace)
        if signedIn {
            profileID = wanted ?? (home ?? userBrowser())?.currentSpace.profileID ?? workspace.visibleProfiles.first?.id ?? agentProfile.profile.id
        } else {
            profileID = agentProfile.profile.id
        }
        let used = Set(sessions.values.map(\.colorHex))
        let color = Self.palette.first { !used.contains($0) } ?? Self.palette[sessions.count % Self.palette.count]
        let session = AgentSession(id: .make(), agent: agent, colorHex: color, profileID: profileID,
                                   usesSignedInSessions: signedIn, guestOf: guestOf, manager: self)
        session.homeWindow = home
        sessions[session.id] = session
        openOrder.append(session.id)
        NotificationCenter.default.post(name: AgentSessionDirectory.didChangeNotification, object: nil)
        return session
    }

    /// (Tests) Registers a session directly when the unit-test host has no app workspace.
    func registerForTests(_ session: AgentSession) {
        sessions[session.id] = session
        openOrder.append(session.id)
    }

    func closeSession(_ id: AgentSessionID) {
        guard let session = sessions[id] else { return }
        sessions[id] = nil
        openOrder.removeAll { $0 == id }
        AgentAttentionModel.shared.sessionClosing(id)
        session.end()
        if let data = session.guestData { AereAppController.shared.openWorkspaces.forEach { $0.engine.releaseProfile(data) } }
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
        AereMoveLog.note(.agent)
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
            if session.isGuest { dataProfile = placed.profile }
            agentWindow = try windows.controller(for: workspace, showing: space)
        }
        guard !target.isIncognito else { throw AgentError.make(.blocked, "Private windows are off limits to agents.") }
        let item = target.openTab(url: url, in: space, load: false, dataProfile: dataProfile, guestData: session.guestData)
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

    // MARK: Lending a tab (the person's own tab, by their choice)

    /// Why a tab showing `url` can't be lent to an agent (nil = it can): only an http(s) page that isn't hard-blocked.
    static func lendRefusal(for url: URL?) -> String? {
        guard let url, AgentOrigin.string(of: url) != nil else { return "Only a web page can be handed to an agent." }
        if let reason = AgentHardBlocks.reason(for: url) { return "Agents can't use this page: \(reason)." }
        return nil
    }

    /// (SEC-H2) Why no tab can be lent while "Let agents use my signed-in sessions" is off (the refusal and the menu).
    static let lendNeedsSignedInSessions = "Turn on Settings > Agents > Let agents use my signed-in sessions first."

    /// The open sessions a tab can be lent to, oldest first, named as the monitor names them (a second "Claude Code"
    /// reads "Claude Code · 2", `AgentMonitorController.displayNames`).
    /// (SEC-H3) Never a session no Connect key vouches for (`AgentIdentity.isUnverified`): its name is only what it
    /// claimed, and the 40-character cut below could drop its " (unverified)" / " (aere command line)" mark.
    func lendChoices() -> [(session: AgentSession, name: String)] {
        let open = openOrder.compactMap { sessions[$0] }.filter { !$0.isClosed && !$0.agent.isUnverified }
        let names = open.map { AgentAttentionCaption.singleLine($0.agent.displayName, limit: 40) }
        var totals: [String: Int] = [:]
        for name in names { totals[name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        var choices: [(session: AgentSession, name: String)] = []
        for (session, name) in zip(open, names) {
            let count = (seen[name] ?? 0) + 1
            seen[name] = count
            choices.append((session, totals[name, default: 1] > 1 && count > 1 ? "\(name) · \(count)" : name))
        }
        return choices
    }

    /// (Lend a tab) The person hands one of their own tabs to `session` ("Let an Agent Use This Tab" in the tab's
    /// right-click menu). It is their explicit choice for that tab, so it is consent for it. The same steps as a new
    /// agent tab (`openAgentTab`): marked, adopted, the driver attached, never treated as hidden. The tab keeps its place
    /// (window, Space, folder) and its own data, never the Agent profile's; the session gets read on its page's origin
    /// for the session, as when the person types an address in an agent tab, and acting still asks the usual card. It
    /// goes back to the person, open, when the session ends or they take it back (`AgentSession.takeBack`). Refused:
    /// Agents off, "Let agents use my signed-in sessions" off (SEC-H2: the tab runs on the person's own signed-in data),
    /// an ended session, a private window, a tab an agent already has, a page agents may never use.
    func lend(_ tab: WebKitTab, to session: AgentSession) async throws {
        guard AereSettings.shared.agentsEnabled else {
            throw AgentError.make(.agentsOff, "Agents are switched off in Aere.")
        }
        guard AereSettings.shared.agentsMayUseSignedInSessions else {
            throw AgentError.make(.blocked, Self.lendNeedsSignedInSessions)
        }
        guard !session.isClosed, sessions[session.id] === session else {
            throw AgentError.make(.noSession, "This session ended.")
        }
        guard !session.agent.isUnverified else {
            throw AgentError.make(.blocked, "Only an agent set up in Settings > Agents > Connect can use a tab of yours.")
        }
        guard !tab.isClosed else { throw AgentError.make(.noSuchTab, "The tab was closed.") }
        guard !tab.profile.isIncognito else { throw AgentError.make(.blocked, "Private windows are off limits to agents.") }
        guard tab.state.agentControl == nil else { throw AgentError.make(.blocked, "An agent already uses this tab.") }
        let url = tab.state.currentItemURL ?? tab.state.url
        if let reason = Self.lendRefusal(for: url) { throw AgentError.make(.blocked, reason) }
        guard let driver = AgentServices.shared.driver else {
            throw AgentError.make(.unsupported, "This build of Aere can't drive pages yet.")
        }
        var control = session.controlState
        control.lentTabID = tab.id  // (Review) only this tab's own grants count on it; it still asks before it leaves a page
        tab.state.agentControl = control
        session.adoptLent(tab)
        AgentSafety.wireDriver(driver)  // the upload folders are set before the first attach
        do {
            try await driver.attach(AgentTabID(tab.id))
        } catch {
            session.takeBack(tab.id)  // unmarked and out of the session again; the tab stays open
            if let error = error as? AgentError { throw error }
            throw AgentError.make(.internalError, "The driver couldn't attach: \(error.localizedDescription)")
        }
        // Ended or taken back while the driver attached: either one already gave the tab back.
        guard !session.isClosed, tab.state.agentControl?.sessionID == session.id else {
            throw AgentError.make(.noSession, "The session ended before it could use the tab.")
        }
        if let url { AgentSafety.userLent(url, in: tab) }
        // A hibernated tab comes back first (as `openAgentTab` wakes a new one); it may sit behind other windows or in a
        // background Space: WebKit mustn't treat its page as hidden.
        tab.wake()
        if let webView = tab.webView { WebKitTab.ignoreWindowOcclusion(webView) }
    }

    func tabDidOpenChild(parent: WebKitTab, child: WebKitTab) {
        guard let state = parent.state.agentControl, let session = sessions[state.sessionID] else { return }
        if let lent = state.lentTabID {
            // (Lend a tab, review) A page of a tab the person lent opened it: it runs on the person's data too, so it is
            // lent with it (that lent tab's grants, never closed with the session) and goes back with it on take back
            // (`AgentSession.takeBack`). `WebKitTab.inheritAgentControl` copied the parent's state; the lent tab is named
            // here again in case it didn't.
            child.state.agentControl?.lentTabID = lent
            session.adoptLent(child)
        } else {
            session.adopt(child)
        }
        if let driver = AgentServices.shared.driver {
            AgentSafety.wireDriver(driver)
            Task { @MainActor in try? await driver.attach(AgentTabID(child.id)) }
        }
    }
}

extension AgentSession {
    /// A page of this session opened a pop-up / new tab (called by AgentSafety's `tabDidOpenChild`).
    func sessionDidOpenChildTab(_ child: WebKitTab, from parent: WebKitTab) {
        AgentSessionManager.shared.tabDidOpenChild(parent: parent, child: child)
    }
}
