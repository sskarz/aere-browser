//
//  AgentSession.swift
//  Aere Browser
//
//  (M18 Phase 2, stream sessions-profile) One agent session: the bridge's handle (`AgentSessionHandle`) and what safety
//  asks about it (`AgentSessionContext`). Every call runs the same pipeline: session still open and Agents on →
//  the tab isn't paused (the user took over) → safety authorizes (fails closed with no checker) → the driver → one
//  audit row, also for refused calls. A batch is authorized step by step before the driver sees any of it. Stop (⌘.,
//  Esc twice, the chip's Stop) ends the task and cancels whatever the session has in flight.
//

import AppKit
import Foundation
import WebKit

extension AgentError {
    /// `AgentError(.paused, "…", "next step")`.
    nonisolated static func make(_ code: Code, _ message: String, _ nextStep: String? = nil) -> AgentError {
        AgentError(code: code, message: message, nextStep: nextStep)
    }

    nonisolated static var pausedByUser: AgentError {
        make(.paused, "The user has control of this tab.",
             "The user took over this tab; wait until they give it back.")
    }

    nonisolated static var stoppedByUser: AgentError {
        make(.paused, "Stopped by the user.",
             "The user stopped this task; wait until they give control back or ask them what to do next.")
    }
}

@MainActor
final class AgentSession: AgentSessionHandle, AgentSessionContext {
    let id: AgentSessionID
    let agent: AgentIdentity
    /// The ring colour, `#RRGGBB`.
    let colorHex: String
    let profileID: UUID
    let usesSignedInSessions: Bool
    /// (Your Machines, step 4b) The other Mac of the person's its agent runs on (`RemoteGuests`), and what its tabs' cookies go by
    /// (`TabProfile.guest`).
    let guestOf: UUID?
    let guestData: UUID?
    var isGuest: Bool { guestOf != nil }
    /// (2026-12-12) The browser window whose Agent pane chat owns this session: its pages open as tabs in that
    /// window's sidebar (in its current Space), marked as the agent's. Nil for agents connected from outside (MCP /
    /// command line), whose tabs stay in the Agents Space.
    weak var homeWindow: BrowserWindowController?
    private(set) var taskID = UUID()
    /// When the session last made a call (the task ends after `AgentSessionContextRules.taskIdleTimeout` without one).
    var lastCallAt: Date
    /// The session's tabs, oldest first (a pop-up an agent tab opened joins them).
    private(set) var tabIDs: [UUID] = []
    /// (Lend a tab) The person's own tabs they handed to this session ("Let an Agent Use This Tab" in a tab's right-click
    /// menu, `AgentSessionManager.lend`). Also in `tabIDs`. They stay the person's: never closed with the session, never
    /// moved under a project's thread, and they go back to the person, open, when the session ends or they take one
    /// back (`takeBack`).
    private(set) var lentTabIDs: Set<UUID> = []
    private(set) var isClosed = false

    private unowned let manager: AgentSessionManager

    init(id: AgentSessionID, agent: AgentIdentity, colorHex: String, profileID: UUID, usesSignedInSessions: Bool,
         guestOf: UUID? = nil, manager: AgentSessionManager) {
        self.id = id
        self.agent = agent
        self.colorHex = colorHex
        self.profileID = profileID
        self.usesSignedInSessions = usesSignedInSessions
        self.guestOf = guestOf
        guestData = guestOf == nil ? nil : UUID()
        self.manager = manager
        lastCallAt = manager.clock()
    }

    var controlState: AgentControlState {
        AgentControlState(sessionID: id, agentName: agent.displayName, colorHex: colorHex)
    }

    // MARK: Tabs

    /// Whether the session ever had a tab: only its very first read opens the address in front (`openUsersAddress`), once.
    private(set) var hasHadTab = false
    var triedUsersAddress = false
    /// The tab that read opened, until the agent's next call but one (the read of it belongs to the opening).
    private var quietTab: (id: UUID, isRead: Bool)?

    /// The agent uses its tabs itself now: the tab its first read opened asks like any other.
    private func endQuiet(readsFirst: Bool = false) {
        guard let quiet = quietTab else { return }
        if readsFirst, !quiet.isRead {
            quietTab?.isRead = true
            return
        }
        quietTab = nil
        AgentSafety.shared?.quietTabs.remove(quiet.id)
    }

    /// `navigate` for `openUsersAddress`: a new tab that asks nothing (`AgentSafety.quietTabs`). When it fails the tab goes, unless
    /// the person took it over or another call uses it by then.
    func navigateQuietly(_ url: String) async throws -> AgentActionReply {
        let call = AgentAttentionCall(session: self)
        do {
            let reply = try await navigateNow(url, tab: nil, newTab: true, call: call, quiet: true)
            call.end(nil)
            return reply
        } catch {
            call.end(error)
            if let id = quietTab?.id, let tab = liveTabs.first(where: { $0.id == id }), tab.state.agentControl?.isPaused != true,
               !inflight.values.contains(where: { $0.tab == id }) {
                AereAppController.shared.openWorkspaces.first { $0.items[id] != nil }?.closeItem(id)
            }
            endQuiet()
            throw error
        }
    }

    func adopt(_ tab: WebKitTab) {
        hasHadTab = true
        if !tabIDs.contains(tab.id) {
            tabIDs.append(tab.id)
            noteUse(of: tab)
            ProjectSpaces.changed()  // (Project Spaces, step 2) the tab moves under its thread in a project's sidebar
        }
        if tab.state.agentAwakeUntil == nil { refreshAwake(tab.id) }
    }

    /// The session's own tabs (the agent opened them, or a page of the session did), without the ones the person lent, nor
    /// one that became the person's (moved to another profile: `tabIDs` forgets it only at the agent's next call).
    var ownTabIDs: [UUID] { liveTabs.map(\.id).filter { !lentTabIDs.contains($0) } }

    func isLent(_ tabID: UUID) -> Bool { lentTabIDs.contains(tabID) }

    /// (Lend a tab) Adopts a tab the person lent (`AgentSessionManager.lend`), or one a lent tab's page opened
    /// (`AgentSessionManager.tabDidOpenChild`; its `agentControl.lentTabID` names the lent tab). It is noted as lent
    /// before it joins, so the project sidebar's refresh `adopt` asks for never moves it under the thread.
    func adoptLent(_ tab: WebKitTab) {
        lentTabIDs.insert(tab.id)
        adopt(tab)
    }

    /// (Lend a tab) The `lentTabID`s still in use by the session's tabs (the grants kept for each, `AgentGrants`).
    private var lentTabsInUse: Set<UUID> { Set(liveTabs.compactMap { $0.state.agentControl?.lentTabID }) }

    /// (Lend a tab) The person takes back a tab they lent ("Take This Tab Back" in its right-click menu): it leaves the
    /// session the way `end()` lets each tab go (the ring goes, the driver detaches, the input host lets its web view
    /// go) and stays open where it is. Calls waiting on it end at once and its grant cards go; the agent's next call on
    /// it fails (`.noSuchTab`: not one of this session's tabs). (Review) The tabs its pages opened (pop-ups, on the
    /// person's data too) go back with it, open; one of those can also be taken back on its own. Strict mode's list
    /// leaves them, and the grants kept for the lent tab go once no tab is under them. Also undoes a lend whose attach
    /// failed. False when `tabID` isn't a tab lent to this session.
    @discardableResult
    func takeBack(_ tabID: UUID) -> Bool {
        guard lentTabIDs.contains(tabID) else { return false }
        let opened = tabIDs.filter { uuid in
            uuid != tabID && lentTabIDs.contains(uuid)
                && AgentTabLookup.tab(AgentTabID(uuid))?.state.agentControl?.lentTabID == tabID
        }
        for uuid in [tabID] + opened { returnLentTab(uuid) }
        AgentSafety.shared?.purgeTabState()
        ProjectSpaces.changed()
        return true
    }

    /// One lent tab goes back to the person (`takeBack`).
    private func returnLentTab(_ tabID: UUID) {
        AgentSafetyServices.checker?.tabWasPaused(tabID)  // its grant cards are dismissed
        cancelInflight(tab: tabID, with: AgentError.make(.noSuchTab, "The user took this tab back.",
                                                         "Call tabs to see this session's tabs."))
        lentTabIDs.remove(tabID)
        tabIDs.removeAll { $0 == tabID }
        let tab = AgentTabLookup.tab(AgentTabID(tabID))
        if let tab, tab.state.agentControl?.sessionID == id {
            if tab.state.agentControl?.isPaused == true { AgentAttentionModel.shared.pausedChanged(id, tab: tabID, paused: false) }
            tab.state.agentControl = nil
            tab.state.agentAwakeUntil = nil
            AgentOffscreenHost.shared.release(tab.webView)
        }
        AgentSafety.shared?.tabWasReturned(tabID, tab: tab, session: id, lentTabsInUse: lentTabsInUse)
        if currentTabID == tabID {
            currentTabID = nil
            NotificationCenter.default.post(name: Self.currentTabDidChangeNotification, object: self)
        }
        if let driver = AgentServices.shared.driver {
            Task { @MainActor in await driver.detach(AgentTabID(tabID)) }
        }
    }

    // MARK: Sleep holds (review round 2026-12-11, #1696)

    /// The tab of the session's last call (its "current" tab): kept awake, like a tab with a call in flight. Every
    /// other tab of the session is held for `AgentSleepRules.untouchedSeconds` after its last use and then sleeps like
    /// any background tab; the driver wakes it when the agent uses it again.
    private(set) var currentTabID: UUID?
    /// (2026-12-23) The session's own tabs in the order they were last used or opened: where a call without a tab goes. A list,
    /// so that a pop-up that closes leads back to the tab before it.
    private var usedTabIDs: [UUID] = []

    private func noteUse(of tab: WebKitTab) {
        guard !lentTabIDs.contains(tab.id) else { return }
        usedTabIDs.removeAll { $0 == tab.id }
        usedTabIDs.append(tab.id)
    }

    private var lastUsedOwnTab: WebKitTab? {
        let own = liveTabs.filter { !lentTabIDs.contains($0.id) }
        return usedTabIDs.reversed().lazy.compactMap { id in own.first { $0.id == id } }.first ?? own.last
    }

    private func markCurrent(_ tab: WebKitTab) {
        let previous = currentTabID
        currentTabID = tab.id
        noteUse(of: tab)
        if let previous, previous != tab.id { refreshAwake(previous) }
        refreshAwake(tab.id)
        // (2026-12-12) The Agent pane's Watch chip follows the agent to the tab it works in now.
        if previous != tab.id { NotificationCenter.default.post(name: Self.currentTabDidChangeNotification, object: self) }
    }

    /// Posted (object: the session) when the session's current tab changes.
    static let currentTabDidChangeNotification = Notification.Name("aere.agents.sessionCurrentTabDidChange")

    /// Sets `tab`'s hold from what the session does with it now.
    private func refreshAwake(_ uuid: UUID) {
        guard let tab = AgentTabLookup.tab(AgentTabID(uuid)), tab.state.agentControl?.sessionID == id else { return }
        let pinned = uuid == currentTabID || inflight.values.contains { $0.tab == uuid }
        tab.state.agentAwakeUntil = pinned ? .distantFuture
            : Date().addingTimeInterval(AgentSleepRules.untouchedSeconds)
    }

    /// The session's tabs that are still open and still ours.
    var liveTabs: [WebKitTab] {
        tabIDs.compactMap { uuid in
            guard let tab = AgentTabLookup.tab(AgentTabID(uuid)), tab.state.agentControl?.sessionID == id else { return nil }
            return tab
        }
    }

    /// Forgets tabs that were closed (the driver drops their state).
    private func pruneClosedTabs() {
        let live = Set(liveTabs.map(\.id))
        let gone = tabIDs.filter { !live.contains($0) }
        guard !gone.isEmpty else { return }
        tabIDs.removeAll { gone.contains($0) }
        usedTabIDs.removeAll { gone.contains($0) }
        let goneLent = gone.filter { lentTabIDs.contains($0) }
        if !goneLent.isEmpty {
            lentTabIDs.subtract(goneLent)
            // (Lend a tab) A lent tab closed: the grants kept for it go once no tab is under them.
            for uuid in goneLent { AgentSafety.shared?.tabWasReturned(uuid, tab: nil, session: id, lentTabsInUse: lentTabsInUse) }
        }
        AgentSafety.shared?.purgeTabState()  // (#1689) safety's per-tab bookkeeping of the closed tabs
        if let driver = AgentServices.shared.driver {
            Task { @MainActor in for uuid in gone { await driver.detach(AgentTabID(uuid)) } }
        }
    }

    /// (Lend a tab, review) The tab a call with no tab uses: the own tab used or opened last (2026-12-23; it was the newest one,
    /// which an agent that had gone back to an older tab didn't expect); a tab the person lent only when the session has no
    /// tab of its own (it is theirs: the agent names it to use it).
    private var defaultTab: WebKitTab? { lastUsedOwnTab ?? liveTabs.last }

    private func resolveTab(_ requested: AgentTabID?) throws -> WebKitTab {
        guard let requested else {
            pruneClosedTabs()
            guard let current = defaultTab else {
                throw AgentError.make(.noSuchTab, "This session has no tab yet.", "Call navigate with a url first, or page for the one the user has in front.")
            }
            return current
        }
        guard let tab = AgentTabLookup.tab(requested) else {
            throw AgentError.make(.noSuchTab, "There is no tab \(requested).", "Call tabs to see this session's tabs.")
        }
        if tab.profile.isIncognito {
            throw AgentError.make(.blocked, "Private windows are off limits to agents.",
                                  "Use a tab from tabs, or open a new one with navigate.")
        }
        guard tab.state.agentControl?.sessionID == id else {
            throw AgentError.make(.noSuchTab, "Tab \(requested) isn't one of this session's tabs.",
                                  "Call tabs to see this session's tabs.")
        }
        return tab
    }

    // MARK: The pipeline's checks

    func preflight() throws {
        guard !isClosed else { throw AgentError.make(.noSession, "This session ended.", "Open a new session.") }
        guard AereSettings.shared.agentsEnabled else {
            throw AgentError.make(.agentsOff, "Agents are switched off in Aere.",
                                  "Ask the user to turn on Settings > Agents > Let coding agents use Aere.")
        }
        // (Review round, #1685) Belt and braces: the manager ends such sessions when the switch goes off.
        if usesSignedInSessions, !AereSettings.shared.agentsMayUseSignedInSessions {
            throw AgentError.make(.noSession, "This session ended: the user turned off signed-in sessions for agents.",
                                  "Open a new session (it uses Aere's separate Agent profile).")
        }
        let now = manager.clock()
        if now.timeIntervalSince(lastCallAt) > AgentSessionContextRules.taskIdleTimeout { endTask() }
        lastCallAt = now
        setIdle(false)
    }

    /// Marks the session's tabs idle (between tasks) or busy again; the page's "is browsing" chip follows.
    func setIdle(_ idle: Bool) {
        for tabID in tabIDs {
            guard let tab = AgentTabLookup.tab(AgentTabID(tabID)), var state = tab.state.agentControl,
                  state.sessionID == id, state.isIdle != idle else { continue }
            state.isIdle = idle
            tab.state.agentControl = state
        }
    }

    func ensureNotPaused(_ tab: WebKitTab) throws {
        if tab.state.agentControl?.isPaused == true { throw AgentError.pausedByUser }
        // (Lend a tab) Taken back (or the session's control gone) while the call waited.
        guard tab.state.agentControl?.sessionID == id else {
            throw AgentError.make(.noSuchTab, "Tab \(AgentTabID(tab.id)) isn't one of this session's tabs.",
                                  "Call tabs to see this session's tabs.")
        }
    }

    func requireChecker() throws -> any AgentSafetyChecking {
        guard let checker = AgentSafetyServices.checker else {
            throw AgentError.make(.internalError, "Safety is unavailable, so Aere refuses every call.",
                                  "Ask the user to restart Aere.")
        }
        return checker
    }

    func requireDriver() throws -> any AgentDriving {
        guard let driver = AgentServices.shared.driver else {
            throw AgentError.make(.unsupported, "This build of Aere can't drive pages yet.",
                                  "Ask the user to update Aere.")
        }
        AgentSafety.wireDriver(driver)
        return driver
    }

    /// The error as an `AgentError`, audited (when a checker exists): `denied:<code>: <message>` before the driver ran,
    /// `allowed` plus the failure after it.
    func refuse(_ error: Error, step: AgentStep, tab: WebKitTab?, authorization: AgentAuthorization?) -> AgentError {
        let agentError: AgentError
        var logged: String?
        if let known = error as? AgentError {
            agentError = known
        } else if let naming = error as? AgentNamingFailure {
            agentError = naming.error
            logged = "no single element has that name"  // the message quotes the page
        } else if error is CancellationError {
            agentError = AgentError.make(.cancelled, "The call was cancelled.")
        } else {
            agentError = AgentError.make(.internalError, error.localizedDescription)
        }
        let decision = authorization == nil ? "denied:\(agentError.code.rawValue): \(logged ?? agentError.message)"
                                            : "allowed;failed:\(agentError.code.rawValue)"
        AgentSafetyServices.checker?.audit(step, on: tab, session: self, decision: decision, authorization: authorization)
        return agentError
    }

    /// A call that was waiting (for a grant card, say) when the user stopped the task fails as `.paused`, whatever the
    /// cancelled question made of it (`.notGranted` from the denied card).
    /// The same for a call waiting on a tab the user took over: its card was dismissed, which reads as `.notGranted`.
    func ifStopped(_ error: Error, since task: UUID, tab: WebKitTab? = nil) -> Error {
        guard !isClosed, let known = error as? AgentError, known.code != .paused, known.code != .noSession else { return error }
        if taskID != task { return AgentError.stoppedByUser }
        if known.code == .notGranted, tab?.state.agentControl?.isPaused == true { return AgentError.pausedByUser }
        // (Lend a tab, review) Its card was dismissed because the person took the tab back.
        if known.code == .notGranted, let tab, !tab.isClosed, tab.state.agentControl?.sessionID != id {
            return AgentError.make(.noSuchTab, "The user took this tab back.", "Call tabs to see this session's tabs.")
        }
        return error
    }

    // MARK: Task

    /// The task ends (stop, or idle): `task` and `once` grants go and the id changes.
    func endTask() {
        AgentSafetyServices.checker?.taskDidEnd(id)
        taskID = UUID()
    }

    // MARK: In-flight calls (so Stop and Take over end a waiting call at once)

    private final class OneShot<T> {
        var finished = false
        var continuation: CheckedContinuation<T, Error>?
        func finish(_ result: Result<T, Error>) {
            guard !finished, let continuation else { return }
            finished = true
            self.continuation = nil
            continuation.resume(with: result)
        }
    }

    private struct Inflight {
        var tab: UUID
        var cancel: (Error) -> Void
    }

    private var inflight: [UUID: Inflight] = [:]

    /// Runs `work`, ending early with `error` if the session is stopped, the user takes over `tab` or the session
    /// closes meanwhile. The work is cancelled too (a driver that honours cancellation stops).
    /// (#1556) The work runs in its own task, so cancelling the CALLER (an MCP `notifications/cancelled`, a closed
    /// connection) used to drop only the answer while the driver went on clicking and typing. The caller's cancellation
    /// now ends the call the same way a Stop does: `.cancelled`, and the work's task is cancelled with it.
    func guarded<T>(tab: UUID, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        let callID = UUID()
        let shot = OneShot<T>()
        let cancelled = AgentError(code: .cancelled, message: "The call was cancelled.", nextStep: nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                shot.continuation = continuation
                let task = Task { @MainActor [weak self] in
                    do {
                        let value = try await work()
                        self?.inflight[callID] = nil
                        self?.refreshAwake(tab)
                        shot.finish(.success(value))
                    } catch {
                        self?.inflight[callID] = nil
                        self?.refreshAwake(tab)
                        shot.finish(.failure(error))
                    }
                }
                inflight[callID] = Inflight(tab: tab) { [weak self] error in
                    task.cancel()
                    self?.inflight[callID] = nil
                    self?.refreshAwake(tab)
                    shot.finish(.failure(error))
                }
                refreshAwake(tab)
                // Cancelled before the handler below could see the call: end it now.
                if Task.isCancelled { inflight[callID]?.cancel(cancelled) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.inflight[callID]?.cancel(cancelled) }
        }
    }

    func cancelInflight(tab: UUID?, with error: AgentError) {
        for call in inflight.values where tab == nil || call.tab == tab { call.cancel(error) }
    }

    // MARK: Control (take over, give back, stop)

    /// `byPerson`: the person paused it (`AgentControlState.personHasControl`, kept until Give back); a tab the agent
    /// paused itself (`handoff`) that the person then uses gets it too, though it was paused already.
    private func setPaused(_ paused: Bool, tabID: UUID, byPerson: Bool = false) {
        guard let tab = AgentTabLookup.tab(AgentTabID(tabID)), var state = tab.state.agentControl,
              state.sessionID == id else { return }
        let person = paused && (byPerson || state.personHasControl)
        guard state.isPaused != paused || state.personHasControl != person else { return }
        let changed = state.isPaused != paused
        state.isPaused = paused
        state.personHasControl = person
        tab.state.agentControl = state
        if changed { AgentAttentionModel.shared.pausedChanged(id, tab: tabID, paused: paused) }
    }

    /// The user took over `tab`: its calls fail with `.paused` until they give it back. (Lend a tab, review 3)
    /// `byPerson`: the person did (a click or key in the page, the Take over / Pause buttons:
    /// `AgentSessionManager.userDidInput` / `takeOver(tab:)`); false for the agent's own `handoff`, which pauses the tab
    /// but never makes a lent tab's page the person's own browsing (`AgentSafety.isPersonBrowsing`).
    func takeOver(_ tabID: UUID, byPerson: Bool = false) {
        setPaused(true, tabID: tabID, byPerson: byPerson)
        AgentSafetyServices.checker?.tabWasPaused(tabID)
        cancelInflight(tab: tabID, with: .pausedByUser)
    }

    /// (Lend a tab, review 3) Giving back a lent tab gives back the tabs its pages opened too (pop-ups on the person's
    /// data, `AgentControlState.lentTabID` naming it), so none stays the person's own browsing, gate-free, once the
    /// agent has the lent tab again.
    func giveBack(_ tabID: UUID) {
        guard !isClosed else { return }
        setPaused(false, tabID: tabID)
        if lentTabIDs.contains(tabID),
           AgentTabLookup.tab(AgentTabID(tabID))?.state.agentControl?.lentTabID == tabID {
            let opened = tabIDs.filter { uuid in
                uuid != tabID && lentTabIDs.contains(uuid)
                    && AgentTabLookup.tab(AgentTabID(uuid))?.state.agentControl?.lentTabID == tabID
            }
            for uuid in opened { setPaused(false, tabID: uuid) }
        }
        AgentAttentionModel.shared.userGaveBack(id)
    }

    /// Stop: every tab of the session pauses, the task ends (new id, grants of the task go), waiting calls return
    /// `.paused` at once.
    func stop() {
        guard !isClosed else { return }
        AgentAttentionModel.shared.stopped(id)
        endTask()
        for uuid in tabIDs { setPaused(true, tabID: uuid, byPerson: true) }  // (Lend a tab, review 3) the person's Stop
        cancelInflight(tab: nil, with: .stoppedByUser)
        setIdle(true)
    }

    /// Stops active browser work and clears the active-page indicator when the user presses Stop on a chat turn,
    /// without permanently locking tabs the person did not manually take over.
    func stopTurn() {
        guard !isClosed else { return }
        AgentAttentionModel.shared.stopped(id)
        endTask()
        cancelInflight(tab: nil, with: .stoppedByUser)
        setIdle(true)
    }

    // MARK: AgentSessionHandle

    func tabs() async throws -> [AgentTabSummary] {
        let call = AgentAttentionCall(session: self)
        do {
            let list = try await tabsNow(call)
            call.end(nil)
            return list
        } catch {
            call.end(error)
            throw error
        }
    }

    private func tabsNow(_ call: AgentAttentionCall) async throws -> [AgentTabSummary] {
        let step = AgentStep(tool: .tabs)
        do {
            try preflight()
            call.begin(step, tab: nil)
            let checker = try requireChecker()
            pruneClosedTabs()
            let shown = manager.shownTabIDs()
            let list = liveTabs.map { tab -> AgentTabSummary in
                let page = tab.state.currentItemURL ?? tab.state.url
                var title = tab.state.displayTitle
                var url = page?.absoluteString
                if let hidden = Self.lentTabHiddenTitle(tab, page: page, session: self) {
                    title = hidden
                    url = page.flatMap { AgentOrigin.string(of: $0) }
                } else if let page, AgentHardBlocks.isCheckout(page), AgentDriveGuard.pageBlock?(tab) != nil {
                    title = "A checkout (needs the user's OK)"
                    url = AgentOrigin.string(of: page)
                }
                return AgentTabSummary(tab: AgentTabID(tab.id), title: title, url: url,
                                       isActive: shown.contains(tab.id), isAgentControlled: true,
                                       isAsleep: tab.isLoaded ? nil : true)
            }
            checker.audit(step, on: nil, session: self, decision: "allowed", authorization: .notNeeded)
            return list
        } catch {
            throw refuse(error, step: step, tab: nil, authorization: nil)
        }
    }

    /// (SEC-H1) A tab the person lent (or one its pages opened) is their own browsing: `tabs` lists its full address
    /// and title only while the session may read it. While the person uses it themselves (`AgentSafety.isPersonBrowsing`)
    /// or the session holds no read on its origin for that lent tab, the agent sees the origin alone (no path, query or
    /// fragment) and this title instead of the page's. Nil: list the tab as it is.
    static let lentTabInUseTitle = "Your tab (in use by you)"
    static let lentTabNotReadableTitle = "Your tab (not shared with the agent)"

    static func lentTabHiddenTitle(_ tab: WebKitTab, page: URL?, session: AgentSession) -> String? {
        guard let lentTab = tab.state.agentControl?.lentTabID else { return nil }
        guard let safety = AgentSafety.shared else { return lentTabInUseTitle }
        if safety.isPersonBrowsing(tab) { return lentTabInUseTitle }
        guard let page, let origin = AgentOrigin.string(of: page),
              safety.grants.coverage(origin: origin, needed: .read, session: session, lentTab: lentTab) != nil else {
            return lentTabNotReadableTitle
        }
        return nil
    }

    func navigate(_ url: String, tab: AgentTabID?, newTab: Bool) async throws -> AgentActionReply {
        endQuiet()
        let call = AgentAttentionCall(session: self)
        do {
            let reply = try await navigateNow(url, tab: tab, newTab: newTab, call: call)
            call.end(nil)
            return reply
        } catch {
            call.end(error)
            throw error
        }
    }

    private func navigateNow(_ url: String, tab: AgentTabID?, newTab: Bool, call: AgentAttentionCall,
                             quiet: Bool = false) async throws -> AgentActionReply {
        var step = AgentStep(tool: .navigate)
        step.url = url
        step.tab = tab
        step.newTab = newTab
        var target: WebKitTab?
        var authorization: AgentAuthorization?
        var startTask = taskID
        do {
            try preflight()
            startTask = taskID
            let checker = try requireChecker()
            guard let destination = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
                  destination.scheme != nil else {
                throw AgentError.make(.invalidArguments, "\"\(url)\" isn't an address.", "Pass a full http(s) address.")
            }
            let started = Date()
            var existing: WebKitTab?
            if let tab {
                existing = try resolveTab(tab)
            } else if !newTab {
                pruneClosedTabs()
                // (Lend a tab, review) Never a tab the person lent: with no tab of its own the session opens a new one
                // instead of taking the person's page somewhere else.
                existing = lastUsedOwnTab
            }
            if let existing { try ensureNotPaused(existing) }
            target = existing
            call.begin(step, tab: existing)
            authorization = try await checker.authorizeNavigation(to: destination, in: existing, session: self)
            // (Review round, #1651) Stopped while the question was up: nothing opens or loads.
            guard taskID == startTask else { throw AgentError.stoppedByUser }
            try preflight()
            if let existing { try ensureNotPaused(existing) }
            let driver = try requireDriver()

            let gate = AgentGateObserver.shared
            let gateMark = gate.begin()
            defer { gate.end(gateMark) }
            let serial = existing?.documentSerial ?? 0  // a new tab has shown nothing yet
            let safety = checker as? AgentSafety
            safety?.beginOpening(destination, id)
            defer { safety?.endOpening(destination, id) }
            let loading: WebKitTab
            // (2026-12-24) A tab opened beside another says which one that was: agents listed their tabs each time to go back.
            var beside = ""
            if let existing {
                loading = existing
                existing.load(destination)
            } else {
                let before = quiet ? nil : liveTabs.first { $0.id == currentTabID && lentTabIDs.contains($0.id) } ?? lastUsedOwnTab
                loading = try await manager.openAgentTab(url: destination, for: self, driver: driver)
                if quiet {
                    quietTab = (loading.id, false)
                    safety?.quietTabs.insert(loading.id)
                }
                if let before { beside = " in a new tab, \(AgentTabID(loading.id)) (the tab before it: \(AgentTabID(before.id)))" }
            }
            target = loading
            call.tab(loading)
            markCurrent(loading)
            let tabUUID = loading.id
            try await guarded(tab: tabUUID) {
                try await Self.waitForNavigation(of: loading, cardKey: AgentUserWait.key(tab: loading.id), gateMark: gateMark,
                                                 serial: serial)
            }
            // The gate refused the load or a redirect on its way (an ungranted hop, a hard-blocked page): not a success.
            // (Review round, #1706) Once the destination itself committed, a denial is of a navigation the page started
            // afterwards (a script hopping to an ungranted site), not of this one: the navigate succeeded. The event-driven
            // wait (#1647) can now see such a denial land before it returns.
            let reachedDestination = Self.sameDocumentAddress(loading.state.currentItemURL, destination)
            if !reachedDestination, let reason = (checker as? AgentSafety)?.mainFrameDenial(for: loading, since: started) {
                throw AgentError.make(.blocked, "Aere refused this navigation: \(reason).",
                                      "Ask the user to open that address themselves, or choose another page.")
            }
            // (Review round) The final address is page-chosen (redirects) and sits outside the fence: one line.
            let shownURL = AgentUntrustedText.line((loading.state.currentItemURL ?? loading.state.url)?.absoluteString ?? url, limit: 300)
            let title = loading.state.title
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let reply = AgentActionReply(effect: "ok navigate \(shownURL)\(beside)\(title.isEmpty ? "" : " → \"\(title)\"") (\(ms) ms)",
                                         diff: nil, revision: nil, elapsedMilliseconds: ms, navigated: true)
            checker.audit(step, on: loading, session: self, decision: "allowed", authorization: authorization)
            return reply
        } catch {
            throw refuse(ifStopped(error, since: startTask, tab: target), step: step, tab: target, authorization: authorization)
        }
    }

    /// (2026-12-22) Whether a read of the tab's page now needs no question: the grant that let the page open may have been for
    /// that once, or for the site it came from.
    func mayReadWithoutAsking(_ tab: AgentTabID?) -> Bool {
        guard let checker = AgentSafetyServices.checker, let target = try? resolveTab(tab),
              let origin = (target.state.currentItemURL ?? target.state.url).flatMap({ AgentOrigin.string(of: $0) }) else { return false }
        return checker.hasReadGrant(origin, on: target, session: self)
    }

    /// The same address apart from the fragment (and an empty path read as "/").
    nonisolated static func sameDocumentAddress(_ a: URL?, _ b: URL) -> Bool {
        guard let a, var x = URLComponents(url: a, resolvingAgainstBaseURL: false),
              var y = URLComponents(url: b, resolvingAgainstBaseURL: false) else { return false }
        x.fragment = nil; y.fragment = nil
        if x.path.isEmpty { x.path = "/" }
        if y.path.isEmpty { y.path = "/" }
        x.scheme = x.scheme?.lowercased(); y.scheme = y.scheme?.lowercased()
        x.host = x.host?.lowercased(); y.host = y.host?.lowercased()
        return x == y
    }

    /// (2026-12-22) A load that turned out to be a file, not a page (`mark`: the gate's events since it began; `serial`: the
    /// page on screen then). A page that did open and starts a download of its own is a page.
    private static func fileInstead(of tab: WebKitTab, since mark: Int, serial: Int) -> AgentError? {
        guard tab.documentSerial == serial,
              let event = AgentGateObserver.shared.events(for: tab.id, from: mark).last(where: { $0.kind == .download && $0.isMainFrame })
        else { return nil }
        let last = event.url?.lastPathComponent ?? ""
        let name = AgentUntrustedText.line(last.isEmpty ? "it" : last, limit: 80)
        let what: String = switch event.outcome {
        case .allowed: "Its download started."
        case .denied: "Its download was refused (nothing saved)."
        case .asked: "Downloading it needs the user's OK (nothing saved yet)."
        }
        return AgentError.make(.pageError, "That address is a file (\(name)), not a page. \(what)",
                               "No new page opened. Read what you need from the site's pages, or ask the user to allow the download.")
    }

    /// Waits for the tab's navigation to finish (a failure is an error with the page's own message).
    /// (Review round, #1647) Woken by the tab's loading / failure changes, its close and the deadlines (the 0.6 s grace
    /// for a load that never showed as loading included), not a 20 ms poll.
    /// (2026-12-18, redirects) `cardKey`: the tab's `AgentUserWait` key. While a card about this tab is up (a redirect
    /// hop to another site) the load isn't done, the time it waited doesn't count toward `timeout` (up to
    /// `AgentUserWait.maxExtension`), and once it's answered the load has to start again (or 0.6 s pass) before it's done.
    /// (2026-12-22) `gateMark`: a load the gate turned into a download ends the wait at once (it used to run out the 30 s).
    private static func waitForNavigation(of tab: WebKitTab, timeout: TimeInterval = 30, cardKey: String? = nil,
                                          gateMark: Int, serial: Int) async throws {
        let start = Date()
        var sawLoading = false
        var settledFrom = start
        var hadCard = false
        enum Outcome { case done, failed(NavigationFailure), closed, file(AgentError) }
        var graces = [DispatchWorkItem]()
        func grace(after seconds: TimeInterval) {
            let item = DispatchWorkItem { AgentTabEvents.signal(tab.id) }
            graces.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        }
        grace(after: 0.65)
        defer { graces.forEach { $0.cancel() } }
        let keys = cardKey.map { [$0] } ?? []
        let observer = keys.isEmpty ? nil : AgentUserWait.shared.observe { AgentTabEvents.signal(tab.id) }
        defer { if let observer { AgentUserWait.shared.stopObserving(observer) } }
        var outcome: Outcome?
        var cards: TimeInterval = 0
        while true {
            cards = min(AgentUserWait.shared.seconds(keys, from: start), AgentUserWait.maxExtension)
            let left = start.addingTimeInterval(timeout + cards).timeIntervalSinceNow
            let waiting = AgentUserWait.shared.isWaiting(keys)
            guard left > 0 || waiting else { break }
            if Date().timeIntervalSince(start) > timeout + AgentUserWait.maxExtension { break }
            outcome = try await AgentTabEvents.waitFor(tab, timeout: waiting ? 5 : left) { () -> Outcome? in
                if tab.isClosed { return .closed }
                if let file = fileInstead(of: tab, since: gateMark, serial: serial) { return .file(file) }
                if let failure = tab.state.navigationFailure { return .failed(failure) }
                // (2026-12-22) A text file on its way (`AgentTextFile`) counts like a card: the page that shows it loads after.
                if AgentUserWait.shared.isWaiting(keys) || AgentTextFile.isOpening(tab) || tab.isFollowingToOtherMac {
                    if !hadCard { hadCard = true }
                    sawLoading = false
                    return nil
                }
                if hadCard {
                    // The card was answered: the hop's load (on Allow) starts afresh.
                    hadCard = false
                    settledFrom = Date()
                    grace(after: 0.65)
                }
                if tab.state.isLoading { sawLoading = true }
                else if tab.isLoaded, sawLoading || Date().timeIntervalSince(settledFrom) > 0.6 { return .done }
                return nil
            }
            if outcome != nil { break }
        }
        switch outcome {
        case .done: return
        case .file(let error): throw error
        case .failed(let failure):
            throw AgentError.make(.pageError, "\(failure.title): \(failure.message)", "Check the address or try again later.")
        case .closed:
            throw AgentError.make(.noSuchTab, "The tab was closed.", "Open another with `navigate`.")
        case nil:
            let waited = cards >= 1 ? " (not counting \(Int(cards)) s waiting on the user's card)" : ""
            throw AgentError.make(.timeout, "The page didn't finish loading in \(Int(timeout)) s\(waited).",
                                  "Call read to see what loaded, or navigate again.")
        }
    }

    func perform(_ step: AgentStep) async throws -> AgentToolResult {
        switch step.tool {
        case .navigate:
            guard let url = step.url else {
                throw refuse(AgentError.make(.invalidArguments, "navigate needs a url.", "Pass a full http(s) address."),
                             step: step, tab: nil, authorization: nil)
            }
            return .reply(try await navigate(url, tab: step.tab, newTab: step.newTab ?? false))
        case .tabs:
            return .tabs(try await tabs())
        case .batch:
            endQuiet()
            return .reply(try await runBatch(step))
        case .browser, .page, .history:
            // (2026-12-12) The user's own context: not a tab of this session (AgentSession+UserContext.swift).
            return try await userContext(step)
        default:
            endQuiet(readsFirst: step.tool == .read)
            return try await runSingle(step)
        }
    }

    // MARK: One tool call

    private func runSingle(_ step: AgentStep) async throws -> AgentToolResult {
        let call = AgentAttentionCall(session: self)
        do {
            let result = try await runSingleNow(step, call: call)
            call.end(nil)
            return result
        } catch {
            call.end(error)
            throw error
        }
    }

    private func runSingleNow(_ asked: AgentStep, call: AgentAttentionCall) async throws -> AgentToolResult {
        var step = asked
        var tab: WebKitTab?
        var authorization: AgentAuthorization?
        var startTask = taskID
        do {
            try preflight()
            startTask = taskID
            let checker = try requireChecker()
            let target = try resolveTab(step.tab)
            tab = target
            try ensureNotPaused(target)
            noteUse(of: target)  // also when the name isn't found: the next try is meant for the same tab
            // Said before anything is looked up: a card may come up for it.
            if step.withoutNames != step { call.begin(step, tab: target) }
            let named = try await naming(step, on: target, checker: checker)
            step = named.step
            let invocation = try Self.invocation(for: step, in: self)
            markCurrent(target)
            call.begin(step, tab: target)
            authorization = try await checker.authorize(step, on: target, session: self, covered: named.covered)
            guard taskID == startTask else { throw AgentError.stoppedByUser }  // (Review round, #1651)
            try preflight()
            try ensureNotPaused(target)
            if step.tool == .handoff {
                // (M18b) Not a guarded call: taking over the tab ends the calls waiting on it, and this one must answer.
                let result = try await invocation(try requireDriver(), AgentTabID(target.id), [])
                checker.audit(step, on: target, session: self, decision: "allowed", authorization: authorization)
                return result
            }
            let driver = try requireDriver()
            let tabID = AgentTabID(target.id)
            let allowed = checker.readableOrigins(on: target, session: self, including: authorization)
            let filtersDiff = Self.diffingTools.contains(step.tool)
            let showsPage = Self.pageTools.contains(step.tool)
            let result = try await guarded(tab: target.id) {
                // (Integration) An action's diff leaves ungranted frames out even on a tab never read.
                if filtersDiff { try await driver.setFrameFilter(allowed, for: tabID) }
                let result = try await invocation(driver, tabID, allowed)
                // (2026-12-22) The page may have gone on to a checkout meanwhile: nothing of it is told without the person's OK.
                if showsPage, let block = AgentDriveGuard.pageBlock?(target) { throw block }
                return result
            }
            checker.audit(step, on: target, session: self, decision: "allowed", authorization: authorization)
            return result
        } catch {
            throw refuse(ifStopped(error, since: startTask, tab: tab), step: step, tab: tab, authorization: authorization)
        }
    }

    /// Tools whose reply carries a diff of the page (or text from inside it): the session puts its readable origins in
    /// effect as the driver's frame filter before running them. `read` and `find` pass the set themselves; `screenshot`
    /// is pixels (not frame-filtered: it needs read on the page's origin, and an ungranted cross-origin frame on screen
    /// shows in it); `run` needs act plus the user's per-session permission; console / network are logs, not page text.
    static let diffingTools: Set<AgentTool> = [.click, .hover, .drag, .type, .fill, .select, .key, .scroll, .wait, .inspect]

    /// Tools whose result is the page itself: checked against the page once more when it is there (`AgentDriveGuard.pageBlock`).
    static let pageTools: Set<AgentTool> = [.read, .find, .inspect, .screenshot, .run]

    /// (driver, tab, the origins whose frames a read may return text from)
    typealias Invocation = @MainActor (any AgentDriving, AgentTabID, Set<String>) async throws -> AgentToolResult

    private static func need<T>(_ value: T?, _ what: String, _ tool: AgentTool) throws -> T {
        guard let value else {
            throw AgentError.make(.invalidArguments, "\(tool.rawValue) needs \(what).", "Add \(what) and call again.")
        }
        return value
    }

    /// Validates the step's arguments and says what the driver should do. Throws `.invalidArguments`.
    private static func invocation(for step: AgentStep, in session: AgentSession) throws -> Invocation {
        let tool = step.tool
        switch tool {
        case .read:
            return { driver, tab, allowed in
                let mode = step.mode ?? .overview
                return .snapshot(step.whole == true
                    ? try await driver.readWhole(tab, mode: mode, ref: step.ref, allowedFrameOrigins: allowed)
                    : try await driver.read(tab, mode: mode, ref: step.ref, allowedFrameOrigins: allowed))
            }
        case .find:
            let query = try need(step.query, "a query", tool)
            return { driver, tab, allowed in
                .snapshot(try await driver.find(tab, query: query, allowedFrameOrigins: allowed))
            }
        case .click:
            let ref = try need(step.ref, "a ref", tool)
            return { driver, tab, _ in .reply(try await driver.click(tab, ref: ref, double: step.double ?? false)) }
        case .hover:
            let ref = try need(step.ref, "a ref", tool)
            return { driver, tab, _ in .reply(try await driver.hover(tab, ref: ref)) }
        case .drag:
            let ref = try need(step.ref, "a ref", tool)
            let to = try need(step.to, "to (the ref to drop it on)", tool)
            return { driver, tab, _ in .reply(try await driver.drag(tab, ref: ref, to: to, place: step.place)) }
        case .type:
            let ref = try need(step.ref, "a ref", tool)
            let text = try need(step.text, "text", tool)
            return { driver, tab, _ in .reply(try await driver.type(tab, ref: ref, text: text, submit: step.submit ?? false, edit: step.textEdit)) }
        case .fill:
            let fields = try need(step.fields, "fields", tool)
            return { driver, tab, _ in .reply(try await driver.fill(tab, fields: fields)) }
        case .select:
            let ref = try need(step.ref, "a ref", tool)
            let values = try need(step.values, "values", tool)
            return { driver, tab, _ in .reply(try await driver.select(tab, ref: ref, values: values)) }
        case .key:
            let key = try need(step.key, "a key", tool)
            return { driver, tab, _ in .reply(try await driver.key(tab, key)) }
        case .scroll:
            return { driver, tab, _ in
                .reply(try await driver.scroll(tab, ref: step.ref, direction: step.direction ?? .down, amount: step.amount))
            }
        case .wait:
            let condition = try need(step.wait, "a wait condition", tool)
            return { driver, tab, _ in
                .reply(try await driver.wait(tab, for: condition, timeout: step.timeout ?? 10))
            }
        case .screenshot:
            return { driver, tab, _ in
                .screenshot(try await driver.screenshot(tab, ref: step.ref, boxes: step.boxes ?? false))
            }
        case .console:
            return { driver, tab, allowed in .log(try await driver.console(tab, since: step.since, allowedFrameOrigins: allowed)) }
        case .network:
            return { driver, tab, allowed in .log(try await driver.network(tab, since: step.since, allowedFrameOrigins: allowed)) }
        case .inspect:
            let ref = try need(step.ref, "a ref", tool)
            return { driver, tab, _ in .text(try await driver.inspect(tab, ref: ref)) }
        case .run:
            let js = try need(step.js, "js", tool)
            return { driver, tab, _ in .text(try await driver.run(tab, js: js)) }
        case .handoff:
            let tabUUID = (step.tab?.uuid)
            return { [weak session] _, tab, _ in
                guard let session, let uuid = tabUUID ?? tab.uuid else { return .text("Nothing to hand over.") }
                session.takeOver(uuid)
                AgentAttentionModel.shared.needsYou(session.id, AgentNeedsYou(kind: .handoff,
                                                                              note: "Needs you: log in or solve the check"))
                return .text("The user has control of this tab. Wait until they give it back.")
            }
        case .navigate, .tabs, .batch, .browser, .page, .history:
            throw AgentError.make(.invalidArguments, "\(tool.rawValue) can't run here.")
        }
    }

    // MARK: Batch

    private func runBatch(_ step: AgentStep) async throws -> AgentActionReply {
        let call = AgentAttentionCall(session: self)
        do {
            let reply = try await runBatchNow(step, call: call)
            call.end(nil)
            return reply
        } catch {
            call.end(error)
            throw error
        }
    }

    private func runBatchNow(_ step: AgentStep, call: AgentAttentionCall) async throws -> AgentActionReply {
        var tab: WebKitTab?
        var authorizations: [AgentAuthorization?] = []
        var audited = false
        var steps = step.steps ?? []
        var startTask = taskID
        do {
            try preflight()
            startTask = taskID
            let checker = try requireChecker()
            guard !steps.isEmpty else {
                throw AgentError.make(.invalidArguments, "batch needs steps.", "Add steps and call again.")
            }
            let target = try resolveTab(step.tab)
            tab = target
            try ensureNotPaused(target)
            markCurrent(target)
            for sub in steps {
                if [.navigate, .tabs, .batch].contains(sub.tool) || sub.tool.isUserContext {
                    throw AgentError.make(.invalidArguments, "\(sub.tool.rawValue) can't be a step of a batch.",
                                          "Call it on its own.")
                }
                if let other = sub.tab, other != AgentTabID(target.id) {
                    throw AgentError.make(.invalidArguments, "A batch runs on one tab.", "Call each tab's steps in its own batch.")
                }
                _ = try Self.invocation(for: sub, in: self)  // validates the arguments before anything is asked
            }
            call.begin(step, tab: target)
            // (2026-12-22) What a step calls by name becomes a ref now; a name nothing on the page has yet (an earlier step
            // brings it up) stays: the driver looks for it when that step runs and asks `checkLate` before it acts on it.
            var waiting: [Int: AgentAuthorization] = [:]
            var covered: [Int: AgentAuthorization] = [:]
            let called = steps
            for index in steps.indices {
                let named = try await naming(steps[index], on: target, checker: checker, mayComeLater: true, isFirst: index == 0)
                steps[index] = named.step
                covered[index] = named.covered
                if named.waits { waiting[index] = named.covered }
            }
            // Authorize every step first: one refusal refuses the whole batch and nothing runs.
            for (index, sub) in steps.enumerated() {
                do {
                    authorizations.append(try await checker.authorize(waiting[index] == nil ? sub : sub.withoutNames, on: target, session: self,
                                                                       covered: covered[index]))
                } catch {
                    let mapped = ifStopped(error, since: startTask, tab: target)
                    let refused = mapped as? AgentError ?? AgentError.make(.internalError, error.localizedDescription)
                    for (other, otherStep) in steps.enumerated() {
                        let decision = other == index ? "denied:\(refused.code.rawValue): \(refused.message)"
                                                      : "denied:batch refused (step \(index + 1))"
                        checker.audit(otherStep, on: target, session: self, decision: decision, authorization: nil)
                    }
                    audited = true
                    throw refused
                }
            }
            guard taskID == startTask else { throw AgentError.stoppedByUser }  // (Review round, #1651)
            try preflight()
            try ensureNotPaused(target)
            let driver = try requireDriver()
            let tabID = AgentTabID(target.id)
            // (Integration) The origins any step's authorization covered, like a single call's `read`.
            var allowed = checker.readableOrigins(on: target, session: self, including: nil)
            for authorization in authorizations { if let origin = authorization?.origin { allowed.insert(origin) } }
            let batchAllowed = allowed, named = steps, late = waiting, given = authorizations
            // The page may be another one by then (a shop's checkout, by a click): the same checks as for a call of its own,
            // before the page is searched and again with the element that was found. A step whose elements were known all along
            // is checked again when an earlier step brought the tab to a page agents need more than the site's grant for.
            let checkLate: AgentLateStepCheck = { [weak self] index, step in
                guard let self else { return }
                let page = target.state.currentItemURL ?? target.webView?.url
                let isOrdinary = page.flatMap { AgentHardBlocks.reason(for: $0) } == nil
                (checker as? AgentSafety)?.addressDidChange(target)
                if late[index] != nil || !isOrdinary {
                    let covered = late[index] ?? given[index]
                    try self.ensureNotPaused(target)
                    _ = try await checker.authorize(step.withoutNames, on: target, session: self, covered: covered)
                }
                guard index > 0, late[index] == nil, called[index] != named[index] else { return }
                try await self.ensureStillNamed(called[index], as: named[index], on: target, allowed: batchAllowed)
            }
            do {
                let reply = try await guarded(tab: target.id) {
                    try await driver.batch(tabID, steps: named, allowedFrameOrigins: batchAllowed, checkLate: checkLate)
                }
                audited = true
                for (index, sub) in steps.enumerated() {
                    checker.audit(sub, on: target, session: self, decision: "allowed", authorization: authorizations[index])
                }
                return reply
            } catch {
                let failed = error as? AgentError ?? AgentError.make(.internalError, error.localizedDescription)
                audited = true
                for (index, sub) in steps.enumerated() {
                    checker.audit(sub, on: target, session: self, decision: "allowed;failed:\(failed.code.rawValue)",
                                  authorization: authorizations[index])
                }
                throw failed
            }
        } catch {
            // Refusals and the driver's failure were audited step by step above; anything earlier is one row.
            if audited { throw error as? AgentError ?? AgentError.make(.internalError, error.localizedDescription) }
            throw refuse(ifStopped(error, since: startTask, tab: tab), step: step, tab: tab, authorization: nil)
        }
    }

    // MARK: Ending

    /// Every tab leaves agent control (the ring goes, scripts detach); the tabs stay open. A tab the person lent goes back
    /// to them, open, wherever it is (never in the close list below).
    func end() {
        guard !isClosed else { return }
        isClosed = true
        cancelInflight(tab: nil, with: AgentError.make(.noSession, "This session ended.", "Open a new session."))
        let driver = AgentServices.shared.driver
        let ids = tabIDs
        let lent = lentTabIDs
        for uuid in ids {
            if let tab = AgentTabLookup.tab(AgentTabID(uuid)), tab.state.agentControl?.sessionID == id {
                tab.state.agentControl = nil
                tab.state.agentAwakeUntil = nil
                AgentOffscreenHost.shared.release(tab.webView)  // (QA, #1694) no web view left in the input host
            }
        }
        if let driver {
            Task { @MainActor in for uuid in ids { await driver.detach(AgentTabID(uuid)) } }
        }
        tabIDs = []
        lentTabIDs = []
        currentTabID = nil
        // (2026-12-12, review) A pane chat's pages in the person's sidebar use the hidden Agent profile's data: they
        // close with the session instead of staying as unmarked tabs the person might sign in on.
        // (Lend a tab) Never a tab the person lent: it is theirs and stays open.
        BrowserWindowController.closeEndedAgentTabs(ids.filter { !lent.contains($0) }, home: homeWindow)
        AgentSafetyServices.checker?.sessionDidEnd(id)
        // (2026-12-22) A tab on the person's own data stays open: it leaves the "Agent tabs" folder for Today.
        if !ids.isEmpty { ProjectSpaces.changed() }
    }

    func close() { manager.closeSession(id) }
}
