//
//  AgentSafety.swift
//  Aere Browser
//
//  (M18 Phase 2, stream grants-enforcement) Grants, the guarded grant card, the navigation gate, hard blocks, strict
//  mode and the audit log (`AgentSafetyChecking`, `AgentPolicyReading`). One instance behind the static `install()` /
//  `resetForTests()`; the gate itself is in AgentNavigationPolicy.swift, the pure rules in AgentHardBlocks.swift.
//
//  Rules this file keeps:
//    - Nothing a tool call carries (URL text, step fields, page text) can create or widen a grant: grants come from
//      the Aere-drawn card (`AgentGrantPresenter`), the user typing an address (`userTyped`) or the user lending a
//      tab of theirs (`userLent`, read on its page's origin), nowhere else.
//    - Fail closed: no session behind a tab, no checker, a driver that can't describe a ref, Agents off = refuse.
//    - Private windows, hard-blocked pages and password / card / one-time-code fields are refused whatever the grants.
//    - Cheap while Agents are off: `install()` sets hooks and one observer; the daily audit prune timer exists only
//      while Agents are on.
//

import AppKit
import Foundation
import WebKit

@MainActor
final class AgentSafety: AgentSafetyChecking, AgentPolicyReading, AgentGrantEditing, AgentAuditReading {
    // MARK: Entry points

    private(set) static var shared: AgentSafety?

    static func install() {
        let safety = shared ?? AgentSafety()
        shared = safety
        safety.installHooks()
    }

    /// Tests: drops every grant, card, lease and strict list, stops the prune timer, switches Agents off and puts the
    /// hooks back as `install()` left them.
    static func resetForTests() {
        guard let safety = shared else { return install() }
        safety.reset()
        AgentDataHooks.clearAgentActivity = nil
        AgentDataHooks.showsAgentActivityOption = nil
        AgentHardBlocks.testWatchHosts = []
        AgentGrantCardView.answerGuardDelay = 0.5
        AgentGrantPresenter.answerTimeout = 120
        safety.installHooks()
        AereSettings.shared.setAgentsEnabled(false)
    }

    /// Unit tests: one of their own in place of the app's, with no hook installed. Put the answer back afterwards.
    static func swapForTests() -> AgentSafety? {
        defer { shared = AgentSafety() }
        return shared
    }
    static func putBackForTests(_ safety: AgentSafety?) { shared = safety }

    /// The user typed `url` into an agent tab (the address pill / Command Bar): read for the session on that origin.
    static func userTyped(_ url: URL, in tab: WebKitTab) { shared?.userTyped(url, in: tab) }
    /// (Lend a tab) The person handed their tab on `url` to the agent behind it (`AgentSessionManager.lend`): read for
    /// the session on that origin, the same grant as typing an address. Acting still asks the card.
    static func userLent(_ url: URL, in tab: WebKitTab) { shared?.userLent(url, in: tab) }
    /// (Review round, #1688) `AgentProfileHooks.profileWasDeleted` (through Agents/Settings): its cached folder grants go.
    static func profileWasDeleted(_ profileID: UUID) { shared?.grants.profileWasDeleted(profileID) }

    /// Lets `session` use `run` (JS in the agent world, which could set a password field's value or click anything and so
    /// bypass the field hard blocks). Off by default; only Aere's own UI calls this, never a tool call. Even when on,
    /// `run` needs an act grant on the page's origin.
    static func setRunAllowed(_ allowed: Bool, for session: AgentSessionID) { shared?.setRunAllowed(allowed, for: session) }

    static func isRunAllowed(for session: AgentSessionID) -> Bool { shared?.runAllowed.contains(session) == true }

    // MARK: State

    let grants = AgentGrants()
    /// Sessions whose Strict mode is being switched.
    private var strictStarts: [AgentSessionID: Task<Void, Never>] = [:]
    let presenter = AgentGrantPresenter()
    let strict = AgentStrictMode()
    /// Origins a session's own navigation call just opened (same-origin redirects and the load itself pass the gate for
    /// a short while even when the grant was `once` and is spent).
    var leases: [AgentSessionID: [String: Date]] = [:]
    /// (Lend a tab, review 2) The same for a tab the person lent, per session and lent tab (`lentKey`): a lease the
    /// agent's own tab got never lets the person's tab load that origin, nor the other way round.
    var lentLeases: [AgentSessionID: [UUID: [String: Date]]] = [:]
    nonisolated(unsafe) static var leaseSeconds: TimeInterval = 30
    /// What the driver said about refs in the call being authorized, for the audit text (tab → ref → kind / frame).
    var fieldKinds: [UUID: [AgentRef: AgentFieldKind]] = [:]
    var frameOrigins: [UUID: [AgentRef: String]] = [:]
    /// Origins the last `authorize` of a tab checked (page + frames): reads may return their text even when a `once` grant
    /// was spent by that very call.
    var authorizedOrigins: [UUID: Set<String>] = [:]
    /// Upload folders the user granted per session (memory only; Aere's UI is the only way in).
    private var uploadFolderGrants: [AgentSessionID: [URL]] = [:]
    /// Gate bookkeeping between `gate` / `askUser` and `didDecide`.
    var gateNotes: [String: GateNote] = [:]
    /// Questions being asked right now and the calls waiting for their answer (`ensure`).
    private var askingKeys: Set<String> = []
    private var askWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    /// The last refused main-frame navigation of each agent tab (a session's own navigate reports it instead of "ok").
    private var mainFrameDenials: [UUID: (at: Date, reason: String)] = [:]
    /// (2026-12-18, redirects) The origin each agent tab's main frame was last let go to (a navigation, a redirect hop
    /// or a submit): the source of its next redirect, which carries the grant to the same site.
    var mainFrameTargets: [UUID: String] = [:]
    /// (Lend a tab, review 3) Agent tabs whose current main-frame load the gate let through while the agent had control:
    /// if the person takes over a lent tab while it is still loading, its redirects are still gated (`decide`).
    var agentMainFrameLoads: Set<UUID> = []
    /// (Lend a tab, review 3) Lent tabs whose last pop-up the gate saw was opened by the person's own click while they
    /// browse (`decide`): the tab it opens is theirs too (`tabDidOpenChild`). Any other pop-up is gated until they use it.
    var personOpenedPopups: Set<UUID> = []
    /// (2026-12-22) Checkouts the person allowed, by tab, and those for a tab the session is about to open
    /// (AgentSafety+Checkout.swift).
    var checkoutPasses: [UUID: AgentCheckoutPass] = [:]
    var newTabCheckouts: [AgentSessionID: AgentCheckoutPass] = [:]
    /// (2026-12-22) The addresses a session's `navigate` calls are opening, and the tabs whose main-frame load is one of them: a text
    /// file there is shown (`showsAsText`).
    var openingAddresses: [AgentSessionID: [URL]] = [:]
    var openedLoads: Set<UUID> = []
    /// (2026-12-23) The tab a session's first read opened for the address in front (`AgentSession.openUsersAddress`), until the agent
    /// uses it again: nobody asked to go anywhere, so whatever its page would ask about (a redirect or a script that goes to a
    /// sign-in on another site, a file) is refused without a card.
    var quietTabs: Set<UUID> = []
    /// Sessions the user allowed to use `run` (default none).
    private(set) var runAllowed: Set<AgentSessionID> = []
    /// Tabs adopted as a session's through `tabDidOpenChild` (tests).
    private(set) var adoptedChildren = 0
    private var observer: NSObjectProtocol?
    private var pruneTimer: Timer?
    var isPruneTimerRunning: Bool { pruneTimer != nil }

    struct GateNote {
        var decision: String
        var asked: String?
        var scope: AgentGrantScope?
    }

    var isEnabled: Bool { AereSettings.shared.agentsEnabled }

    private init() {}

    private func installHooks() {
        AgentSafetyServices.checker = self
        AgentServices.shared.policy = self
        AgentServices.shared.grantEditor = self
        AgentServices.shared.audit = self
        if let driver = AgentServices.shared.driver { Self.wireDriver(driver) }
        AgentNavigationHooks.userTypedAddress = { tab, url in AgentSafety.userTyped(url, in: tab) }
        AgentNavigationHooks.contentRuleListsDidReset = { tab, controller in AgentSafety.shared?.contentRuleListsDidReset(tab, controller) }
        AgentNavigationHooks.gate = { tab, request in AgentSafety.shared?.decide(tab, request) ?? .deny(reason: "Safety isn't running.") }
        AgentNavigationHooks.askUser = { tab, request, reason, completion in
            guard let safety = AgentSafety.shared else { return completion(false) }
            safety.askForNavigation(tab, request, reason: reason, completion: completion)
        }
        AgentNavigationHooks.didDecide = { tab, request, allowed in AgentSafety.shared?.didDecide(tab, request, allowed) }
        AgentNavigationHooks.showsAsText = { tab, url, type in AgentSafety.shared?.showsAsText(tab, url: url, mimeType: type) ?? false }
        AgentNavigationHooks.openAsText = { tab, download, response in AgentTextFile.open(download, response: response, in: tab) }
        AgentNavigationHooks.addressDidChange = { tab in AgentSafety.shared?.addressDidChange(tab) }
        AgentDriveGuard.pageBlock = { tab in AgentSafety.shared?.pageBlock(tab) }
        AgentDriveGuard.askUpload = { tab, file, site in
            guard let safety = AgentSafety.shared else { throw AgentUploadPolicy.notShared(file) }
            try await safety.askUpload(file, to: site, from: tab)
        }
        AgentNavigationHooks.tabDidOpenChild = { parent, child in AgentSafety.shared?.tabDidOpenChild(parent: parent, child: child) }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: AereSettings.agentsEnabledDidChange, object: nil,
                                                              queue: .main) { note in
                let on = note.userInfo?["enabled"] as? Bool ?? false
                MainActor.assumeIsolated { AgentSafety.shared?.agentsDidChange(enabled: on) }
            }
        }
        if isEnabled { startPruning() }
    }

    func setRunAllowed(_ allowed: Bool, for session: AgentSessionID) {
        if allowed { runAllowed.insert(session) } else { runAllowed.remove(session) }
    }

    private func reset() {
        AgentServices.shared.grantEditor = nil
        AgentServices.shared.audit = nil
        AgentNavigationHooks.userTypedAddress = nil
        AgentNavigationHooks.contentRuleListsDidReset = nil
        AgentServices.shared.driver?.uploadFolders = nil
        uploadFolderGrants = [:]
        authorizedOrigins = [:]
        runAllowed = []
        mainFrameDenials = [:]
        mainFrameTargets = [:]
        agentMainFrameLoads = []
        personOpenedPopups = []
        checkoutPasses = [:]
        newTabCheckouts = [:]
        openingAddresses = [:]
        openedLoads = []
        quietTabs = []
        presenter.reset()
        grants.reset()
        strict.reset()
        leases = [:]
        lentLeases = [:]
        fieldKinds = [:]
        frameOrigins = [:]
        gateNotes = [:]
        adoptedChildren = 0
        stopPruning()
    }

    private func agentsDidChange(enabled: Bool) {
        if enabled {
            startPruning()
        } else {
            stopPruning()
            presenter.cancelAll()
            checkoutPasses = [:]
            newTabCheckouts = [:]
        }
    }

    // MARK: Pruning (30 days)

    private func startPruning() {
        guard pruneTimer == nil else { return }
        // (2026-12-11) Not synchronously: at launch this runs inside `AereAppController.shared`'s initializer, and
        // `AgentAuditLog.store` reads `AereAppController.shared` (re-entering its dispatch_once traps: "trying to
        // lock recursively"), so every launch with agents on crashed. The first prune waits one main-queue turn.
        DispatchQueue.main.async { MainActor.assumeIsolated { AgentSafety.shared?.pruneAuditNow() } }
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { AgentSafety.shared?.pruneAuditNow() }
        }
    }

    private func stopPruning() {
        pruneTimer?.invalidate()
        pruneTimer = nil
    }

    func pruneAuditNow(now: Date = Date()) { AgentAuditLog.prune(now: now) }

    // MARK: Helpers

    func session(of tab: WebKitTab) -> (any AgentSessionContext)? {
        tab.state.agentControl.flatMap { AgentSessionDirectory.session($0.sessionID) }
    }

    func pageURL(of tab: WebKitTab) -> URL? { tab.state.currentItemURL ?? tab.webView?.url }

    /// (Lend a tab, review) The lent tab whose grants count on `tab` (`AgentControlState.lentTabID`; nil on the agent's
    /// own tabs): only those, never the session's or the profile's "Always" grants.
    func lentKey(_ tab: WebKitTab?) -> UUID? { tab?.state.agentControl?.lentTabID }

    /// (Lend a tab, review 2) The person is using their lent tab themselves: they took over (a click or a key in the
    /// page, the Take over / Pause buttons) or pressed Stop, so the agent is paused there. What the tab does then is
    /// their own browsing: the gate lets it through as on any tab of theirs, and nothing done or answered then grants
    /// the agent. (Review 3) Only when the PERSON paused it (`AgentControlState.personHasControl`): the agent's own
    /// `handoff` pauses the tab too, and its page stays gated until the person actually uses it.
    func isPersonBrowsing(_ tab: WebKitTab?) -> Bool {
        guard let control = tab?.state.agentControl else { return false }
        return control.isLent && control.isPaused && control.personHasControl
    }

    /// (Lend a tab, review 2) The profile whose data the lent tab `lentTab` runs on (the lent tab itself, while open).
    func lentProfileID(_ lentTab: UUID?) -> UUID? {
        lentTab.flatMap { AgentTabLookup.tab(AgentTabID($0))?.profile.id }
    }

    nonisolated static func blocked(_ message: String, next: String? = nil) -> AgentError {
        AgentError(code: .blocked, message: message, nextStep: next)
    }

    func notGranted(_ origin: String, needed: AgentGrantLevel) -> AgentError {
        AgentError(code: .notGranted,
                   message: "The user hasn't allowed \(needed == .act ? "acting on" : "reading") \(AgentOrigin.display(origin)).",
                   nextStep: "Ask the user to allow it in the card Aere shows, then call again.")
    }

    nonisolated static func neededLevel(for tool: AgentTool) -> AgentGrantLevel? {
        switch tool {
        case .read, .find, .wait, .screenshot, .console, .network, .inspect, .scroll: .read
        case .click, .hover, .drag, .type, .fill, .select, .key, .run: .act
        // The user-context tools aren't page tools: `page` and `history` are gated by `authorizeUserPage` /
        // `authorizeHistory` (AgentSafety+UserContext.swift), `browser` needs none.
        case .navigate, .tabs, .handoff, .batch, .browser, .page, .history: nil
        }
    }

    // MARK: Grants (the only ways in)

    /// Records a grant after the user's answer. `once` is not stored: the call that asked is the one it allows.
    /// `lentTab`: answered on a tab the person lent: kept for that tab only, and never as "Always" (session at most).
    func record(_ answer: AgentGrantAnswer, origin: String, session: any AgentSessionContext,
                lentTab: UUID? = nil) -> AgentGrantScope? {
        guard case .allow(let answered, var scope) = answer else { return nil }
        if lentTab != nil || session.guestOf != nil, scope == .folder { scope = .session }
        // The history and page keys are only ever read (the card's Allow says "act" for sites).
        let level: AgentGrantLevel = AgentOrigin.isReserved(origin) ? .read : answered
        if scope != .once {
            grants.add(origin: origin, level: level, scope: scope, session: session, lentTab: lentTab,
                       lentProfileID: lentProfileID(lentTab))
        }
        strictRefreshIfNeeded(session)
        return scope
    }

    func strictRefreshIfNeeded(_ session: any AgentSessionContext) {
        guard strict.isEnabled(session.id) else { return }
        let origins = grants.strictOrigins(session: session)
        let id = session.id
        Task { @MainActor in await self.strict.refresh(session: id, grantedOrigins: origins) }
    }

    func setStrictMode(_ on: Bool, for session: any AgentSessionContext) async {
        await grants.ensureFolderLoaded()
        await strict.setEnabled(on, session: session, grantedOrigins: grants.strictOrigins(session: session))
    }

    /// Before a session's next step: the switch in Settings (`AereSettings.agentsStrict`), on or off since the last one.
    func followStrictSetting(_ session: any AgentSessionContext) async {
        // (Two steps at once: the second waits for the first one's list.)
        if let running = strictStarts[session.id] { await running.value }
        let on = AereSettings.shared.agentsStrict
        guard on ? !strict.isReady(session.id) : strict.isEnabled(session.id) else { return }
        let start = Task { await setStrictMode(on, for: session) }
        strictStarts[session.id] = start
        await start.value
        if strictStarts[session.id] == start { strictStarts[session.id] = nil }
    }

    /// The person asked for other sites to be blocked: without the list no step goes on.
    func followStrictSettingOrStop(_ session: any AgentSessionContext) async throws {
        await followStrictSetting(session)
        // (A grant that changes while the first list is made replaces it by a newer one, which isn't there yet.)
        for _ in 0..<2 where AereSettings.shared.agentsStrict && !strict.isReady(session.id) && strict.isEnabled(session.id) {
            await followStrictSetting(session)
        }
        guard AereSettings.shared.agentsStrict, !strict.isReady(session.id) else { return }
        throw Self.blocked("Strict mode is on, but Aere couldn't make its list of allowed sites.",
                           next: "Try again. If it stays, tell the user: they can switch Strict mode off in Settings > AI Agents.")
    }

    func userTyped(_ url: URL, in tab: WebKitTab) {
        guard isEnabled, !tab.profile.isIncognito, let session = session(of: tab),
              AgentHardBlocks.reason(for: url) == nil, let origin = AgentOrigin.string(of: url) else { return }
        // (Lend a tab, review 2) Typed while the person uses their lent tab themselves (the agent paused there): their
        // own browsing, which grants the agent nothing.
        if isPersonBrowsing(tab) { return }
        // (Lend a tab, review 4) Typing an address in their own lent tab is the person taking it over (also after the
        // agent's `handoff`, which pauses without giving them control): no grant for the agent, and the load that
        // follows passes as their own browsing. Typing isn't web-view input, so `userDidInput` never sees it.
        if lentKey(tab) != nil {
            AgentSessionManager.shared.takeOver(tab: tab.id)
            return
        }
        grants.add(origin: origin, level: .read, scope: .session, session: session)
        strictRefreshIfNeeded(session)
        setLease(origin, session: session.id)
        writeAudit(session: session, tool: .navigate, origin: origin, action: "user typed \(AgentAuditText.cleanedURL(url))",
                   decision: "allowed", scope: .session, profileID: session.profileID)
    }

    /// Kept for the lent tab only (`AgentGrants` `lentTab`), never for the session's own tabs.
    func userLent(_ url: URL, in tab: WebKitTab) {
        guard isEnabled, !tab.profile.isIncognito, let session = session(of: tab), let lent = lentKey(tab),
              AgentHardBlocks.reason(for: url) == nil, let origin = AgentOrigin.string(of: url) else { return }
        grants.add(origin: origin, level: .read, scope: .session, session: session, lentTab: lent, lentProfileID: tab.profile.id)
        strictRefreshIfNeeded(session)
        writeAudit(session: session, tool: .tabs, origin: origin, action: "user lent a tab on \(AgentAuditText.cleanedURL(url))",
                   decision: "allowed", scope: .session, profileID: session.profileID)
    }

    func noteMainFrameDenial(_ tab: WebKitTab, reason: String) {
        mainFrameDenials[tab.id] = (Date(), reason)
    }

    /// Why the gate refused a main-frame load of `tab` at or after `since` (consumed), for the session's navigate.
    func mainFrameDenial(for tab: WebKitTab, since: Date) -> String? {
        guard let denial = mainFrameDenials.removeValue(forKey: tab.id), denial.at >= since else { return nil }
        return denial.reason
    }

    /// `lentTab` (`lentKey(tab)`): the lease of that lent tab; nil: the session's own tabs' lease.
    func hasLease(_ origin: String, session: AgentSessionID, lentTab: UUID? = nil) -> Bool {
        if let lentTab {
            guard let until = lentLeases[session]?[lentTab]?[origin] else { return false }
            if until > Date() { return true }
            lentLeases[session]?[lentTab]?[origin] = nil
            return false
        }
        guard let until = leases[session]?[origin] else { return false }
        if until > Date() { return true }
        leases[session]?[origin] = nil
        return false
    }

    func setLease(_ origin: String, session: AgentSessionID, lentTab: UUID? = nil) {
        let until = Date().addingTimeInterval(Self.leaseSeconds)
        if let lentTab {
            lentLeases[session, default: [:]][lentTab, default: [:]][origin] = until
            return
        }
        leases[session, default: [:]][origin] = until
    }

    /// Makes sure `session` holds `needed` on `origin`, asking with the card when it doesn't. Throws `.notGranted`.
    /// `lentTab` (`lentKey(tab)`, the call is on a tab the person lent): only that lent tab's grants count, the answer is
    /// kept for it, and the card offers no "Always allow".
    /// (2026-12-22) `checkout`: the page is a shop's checkout, which no grant covers: the card asks about this order, and the
    /// answer is a pass for `tab` (AgentSafety+Checkout.swift), not a grant.
    func ensure(origin: String, needed: AgentGrantLevel, tab: WebKitTab?, session: any AgentSessionContext,
                tool: AgentTool, leasing: Bool = false, lentTab: UUID? = nil, checkout: AgentCheckoutAsk? = nil) async throws -> AgentAuthorization {
        // (Review round, #1651) The task this call belongs to: Stop starts a new one, and a call that was waiting (for
        // the folder, behind another call's card, or on its own card) must not raise a card or record a grant for it.
        let task = session.taskID
        func stillSameTask() throws {
            if session.taskID != task { throw AgentError.stoppedByUser }
        }
        // (Lend a tab, review 2) After each wait: a call that was cancelled (take back, take over, Stop end it) or whose
        // lent tab went back to the person (or to another session) meanwhile raises no card and records no grant.
        func stillHoldsTab() throws {
            if Task.isCancelled { throw AgentError(code: .cancelled, message: "The call was cancelled.", nextStep: nil) }
            guard let lentTab else { return }
            guard let tab, lentKey(tab) == lentTab, self.session(of: tab)?.id == session.id else {
                throw AgentError.make(.noSuchTab, "The user took this tab back.", "Call tabs to see this session's tabs.")
            }
            // (Review 3) Paused meanwhile (taken over, Stop, the agent's own handoff): no new card on a paused tab.
            if tab.state.agentControl?.isPaused == true { throw AgentError.pausedByUser }
        }
        await grants.ensureFolderLoaded()
        try stillSameTask()
        try stillHoldsTab()
        func satisfied() -> AgentAuthorization? {
            if let checkout {
                guard checkout == .onPage, let tab, hasCheckoutPass(tab, session: session.id, level: needed) else { return nil }
                return AgentAuthorization(origin: origin, level: needed, scope: .once)
            }
            guard let cover = grants.coverage(origin: origin, needed: needed, session: session, lentTab: lentTab) else { return nil }
            grants.consume(cover, origin: origin, session: session.id, lentTab: lentTab)
            if leasing { setLease(origin, session: session.id, lentTab: lentTab) }
            return AgentAuthorization(origin: origin, level: needed, scope: cover.scope)
        }
        if let done = satisfied() { return done }
        // One question per (session, origin, level) at a time: concurrent calls that need the same grant wait for the
        // first answer instead of stacking identical cards (a `once` answer is spent by its call, so the next re-asks).
        let key = "\(session.id.rawValue)|\(lentTab?.uuidString ?? "")|\(origin)|"
            + (checkout == nil ? needed.rawValue : "checkout \(tab?.id.uuidString ?? "new")")
        while askingKeys.contains(key) {
            await withCheckedContinuation { askWaiters[key, default: []].append($0) }
            if AgentSessionDirectory.session(session.id) == nil {
                throw AgentError(code: .noSession, message: "This session ended.", nextStep: "Open a new session.")
            }
            try stillSameTask()
            try stillHoldsTab()
            if let done = satisfied() { return done }
        }
        askingKeys.insert(key)
        defer {
            askingKeys.remove(key)
            let waiting = askWaiters.removeValue(forKey: key) ?? []
            waiting.forEach { $0.resume() }
        }
        var questions: [AgentGrantQuestion] = []
        if checkout != nil {
            questions.append(.checkout(origin: origin))
        } else if AgentOrigin.isHistoryKey(origin) {
            questions.append(.history)  // read only: "<Agent> wants to search your history"
        } else if origin.hasPrefix(AgentOrigin.pagePrefix) {
            questions.append(.userPage(origin: AgentOrigin.pageOrigin(ofKey: origin)))  // read only
        } else {
            if grants.heldLevel(origin: origin, session: session, lentTab: lentTab) == nil { questions.append(.open(origin: origin)) }
            if needed == .act { questions.append(.act(origin: origin)) }
        }
        for question in questions {
            let answer = await presenter.ask(question, tab: tab, session: session, offersAlways: lentTab == nil && session.guestOf == nil)
            if session.taskID != task {
                writeAudit(session: session, tool: tool, origin: origin, action: Self.cardText(question),
                           decision: "asked:\(answer.auditWord)", scope: nil, profileID: session.profileID)
                throw AgentError.stoppedByUser
            }
            // (Lend a tab, review 2) Taken back, cancelled or taken over while the card was up: nothing is recorded.
            do {
                try stillHoldsTab()
                if lentTab != nil, isPersonBrowsing(tab) { throw AgentError.pausedByUser }
            } catch {
                writeAudit(session: session, tool: tool, origin: origin, action: Self.cardText(question),
                           decision: "asked:\(answer.auditWord)", scope: nil, profileID: session.profileID)
                throw error
            }
            if checkout != nil {
                let allowed = answer != .deny
                writeAudit(session: session, tool: tool, origin: origin, action: Self.cardText(question),
                           decision: "asked:\(answer.auditWord)", scope: allowed ? .once : nil, profileID: session.profileID)
                guard allowed else { throw Self.checkoutDenied }
                if checkout == .onPage {
                    // The Allow is for the checkout the person saw: not for whatever the tab moved to while the card was up.
                    guard let tab, let page = pageURL(of: tab), AgentHardBlocks.isCheckout(page), AgentOrigin.string(of: page) == origin else {
                        throw AgentError(code: .notAllowed, message: "The page left the checkout while the user was asked.",
                                         nextStep: "Read the page to see where it is.")
                    }
                    grantCheckout(origin, tab: tab, session: session.id, page: page)
                } else {
                    grantCheckout(origin, tab: tab, session: session.id)
                }
                return AgentAuthorization(origin: origin, level: needed, scope: .once)
            }
            let scope = record(answer, origin: origin, session: session, lentTab: lentTab)
            writeAudit(session: session, tool: tool, origin: origin, action: Self.cardText(question),
                       decision: "asked:\(answer.auditWord)", scope: scope, profileID: session.profileID)
            guard case .allow(let level, let given) = answer else { throw notGranted(origin, needed: needed) }
            if level.covers(needed) {
                if given == .once {
                    if leasing { setLease(origin, session: session.id, lentTab: lentTab) }
                    return AgentAuthorization(origin: origin, level: needed, scope: .once)
                }
                if let done = satisfied() { return done }
            }
        }
        throw notGranted(origin, needed: needed)
    }

    nonisolated static func cardText(_ question: AgentGrantQuestion) -> String {
        switch question {
        case .open(let origin): "card open \(origin)"
        case .act(let origin): "card act \(origin)"
        case .download(let origin, _): "card download \(origin)"
        case .history: "card history"
        case .userPage(let origin): "card page \(origin)"
        case .checkout(let origin): "card checkout \(origin)"
        case .machine(let origin, let name): "card browser for \(AgentUntrustedText.line(name, limit: 60)) \(origin)"
        case .upload(let origin, let file): "card upload \(AgentGrantCardView.fileName(file)) \(origin)"
        }
    }

    // MARK: AgentPolicyReading (Settings)

    func grantLevel(origin: String, profileID: UUID) -> AgentGrantLevel? {
        Task { @MainActor in await self.grants.ensureFolderLoaded() }
        return grants.folderGrant(origin: AgentOrigin.normalized(origin) ?? origin, profileID: profileID)?.level
    }

    // MARK: Grant editing and audit reading (Settings ▸ Agents: AgentGrantEditing, AgentAuditReading)

    func storedGrants(profileID: UUID?) async -> [AgentStoredGrant] {
        await grants.ensureFolderLoaded()
        return grants.folderGrants(profileID: profileID)
    }

    /// Changes or adds a folder grant the user typed in Settings. Only Aere's own UI calls this. Throws for an origin that
    /// isn't a web origin and for hard-blocked sites.
    func setStoredGrant(_ grant: AgentStoredGrant) async throws {
        await grants.ensureFolderLoaded()
        // (2026-12-12) The reserved history key is kept as it is (it isn't a web origin), read only. Only an existing
        // "Always allow" from the card can be edited (its expiry in Settings); Settings never types it.
        if AgentOrigin.isReserved(grant.origin) {
            var kept = grant
            kept.level = .read
            grants.setFolderGrant(kept)
            return
        }
        guard let origin = AgentOrigin.normalized(grant.origin), let url = URL(string: origin) else {
            throw Self.blocked("\"\(grant.origin)\" isn't a web address.", next: "Use an http(s) address like https://example.com.")
        }
        if let reason = AgentHardBlocks.reason(for: url) { throw Self.blocked(reason) }
        var cleaned = grant
        cleaned.origin = origin
        grants.setFolderGrant(cleaned)
        for session in AgentSessionDirectory.sessions() where session.profileID == grant.profileID { strictRefreshIfNeeded(session) }
    }

    func removeStoredGrant(origin: String, profileID: UUID) async {
        await grants.ensureFolderLoaded()
        grants.removeFolderGrant(origin: AgentOrigin.normalized(origin) ?? origin, profileID: profileID)
        for session in AgentSessionDirectory.sessions() where session.profileID == profileID { strictRefreshIfNeeded(session) }
    }

    /// Forget This Site. A running task isn't stopped: its next call on the site shows the card again.
    func forgetSite(_ site: String, profileID: UUID, agentProfileID: UUID?) async {
        await grants.ensureFolderLoaded()
        let sessions = AgentSessionDirectory.sessions()
        grants.forgetSite(site, profileID: profileID, agentProfileID: agentProfileID, sessions: sessions)
        for session in sessions {
            leases[session.id] = leases[session.id]?.filter { origin, _ in
                !AgentOrigin.isForgotten(key: origin, heldIn: session.profileID, site: site, profileID: profileID,
                                         agentProfileID: agentProfileID)
            }
            // (Lend a tab, review 2) A lent tab's leases are about its own profile's data.
            if let lent = lentLeases[session.id] {
                var kept: [UUID: [String: Date]] = [:]
                for (lentTab, byOrigin) in lent {
                    let holder = grants.lentProfileID(lentTab, session: session.id) ?? lentProfileID(lentTab) ?? session.profileID
                    kept[lentTab] = byOrigin.filter { origin, _ in
                        !AgentOrigin.isForgotten(key: origin, heldIn: holder, site: site, profileID: profileID,
                                                 agentProfileID: agentProfileID)
                    }
                }
                lentLeases[session.id] = kept
            }
            strictRefreshIfNeeded(session)
        }
    }

    func auditEntries(profileID: UUID?, before: Date?, limit: Int) async -> [AgentAuditEntry] {
        await AgentAuditLog.store?.agentAuditEntries(profileID: profileID, before: before, limit: limit) ?? []
    }

    func exportAudit(profileID: UUID?) async -> Data {
        AgentAuditLog.jsonLines(await AgentAuditLog.store?.agentAuditAll(profileID: profileID) ?? [])
    }

    func clearAudit(since: Date?) async {
        AgentAuditLog.store?.deleteAgentAudit(since: since)
    }

    // MARK: Audit

    func writeAudit(session: any AgentSessionContext, tool: AgentTool, origin: String?, action: String, decision: String,
                    scope: AgentGrantScope?, profileID: UUID? = nil, at: Date = Date()) {
        let clean = decision.replacingOccurrences(of: "\n", with: " ").prefix(200)
        AgentAuditLog.record(AgentAuditEntry(id: nil, profileID: profileID ?? session.profileID, sessionID: session.id,
                                             agent: session.agent.displayName, at: at, tool: tool, origin: origin,
                                             action: action, decision: String(clean), grantScope: scope))
    }

    func audit(_ step: AgentStep, on tab: WebKitTab?, session: any AgentSessionContext, decision: String,
               authorization: AgentAuthorization?) {
        guard isEnabled else { return }
        let isPrivate = tab?.profile.isIncognito == true
        let pageOrigin = tab.flatMap { pageURL(of: $0) }.flatMap(AgentOrigin.string(of:))
        let checked = authorization?.origin
        var frame: String?
        if let checked, let pageOrigin, checked != pageOrigin { frame = checked }
        let kinds = tab.map { fieldKinds[$0.id] ?? [:] } ?? [:]
        let action = isPrivate ? "\(step.tool.rawValue) (private window)"
            : AgentAuditText.action(for: step, fieldKinds: kinds, frameOrigin: step.tool == .navigate ? nil : frame)
        writeAudit(session: session, tool: step.tool, origin: isPrivate ? nil : (step.tool == .navigate ? checked : (checked ?? pageOrigin)),
                   action: action, decision: decision, scope: authorization?.scope, profileID: session.profileID)
        if let tab { fieldKinds[tab.id] = nil; frameOrigins[tab.id] = nil; authorizedOrigins[tab.id] = nil }
    }

    func taskDidEnd(_ session: AgentSessionID) {
        grants.taskDidEnd(session)
        dropCheckouts(of: session)
        presenter.cancel(session: session)
        leases[session] = nil
        lentLeases[session] = nil
    }

    func sessionDidEnd(_ session: AgentSessionID) {
        grants.sessionDidEnd(session)
        dropCheckouts(of: session)
        openingAddresses[session] = nil
        presenter.cancel(session: session)
        strict.sessionDidEnd(session)
        runAllowed.remove(session)
        uploadFolderGrants[session] = nil
        leases[session] = nil
        lentLeases[session] = nil
        purgeTabState()
    }

    /// (Review round, #1689) Drops the per-tab bookkeeping (`fieldKinds`, `frameOrigins`, `authorizedOrigins`,
    /// `mainFrameDenials`, `gateNotes` of a card whose `didDecide` never came) of tabs that are closed or no longer
    /// agent-controlled. Called when a session ends (its tabs lost control first) and when a session forgets closed tabs.
    func purgeTabState() {
        var live = Set<UUID>()
        var liveKeys = Set<String>()
        for workspace in AereAppController.shared.openWorkspaces {
            for item in workspace.items.values {
                guard let tab = item.tab as? WebKitTab, !tab.isClosed, tab.isAgentControlled else { continue }
                live.insert(tab.id)
                liveKeys.insert("\(ObjectIdentifier(tab).hashValue)")
            }
        }
        fieldKinds = fieldKinds.filter { live.contains($0.key) }
        frameOrigins = frameOrigins.filter { live.contains($0.key) }
        authorizedOrigins = authorizedOrigins.filter { live.contains($0.key) }
        mainFrameDenials = mainFrameDenials.filter { live.contains($0.key) }
        mainFrameTargets = mainFrameTargets.filter { live.contains($0.key) }
        agentMainFrameLoads = agentMainFrameLoads.filter { live.contains($0) }
        openedLoads = openedLoads.filter { live.contains($0) }
        quietTabs = quietTabs.filter { live.contains($0) }
        personOpenedPopups = personOpenedPopups.filter { live.contains($0) }
        checkoutPasses = checkoutPasses.filter { live.contains($0.key) }
        gateNotes = gateNotes.filter { key, _ in
            key.split(separator: "|", maxSplits: 1).first.map { liveKeys.contains(String($0)) } ?? false
        }
    }

    /// Tests: how many tabs the per-tab bookkeeping holds (and gate notes in total).
    var tabStateCounts: (fieldKinds: Int, frameOrigins: Int, authorizedOrigins: Int, denials: Int, gateNotes: Int) {
        (fieldKinds.count, frameOrigins.count, authorizedOrigins.count, mainFrameDenials.count, gateNotes.count)
    }

    // MARK: Upload folders (granted by Aere's UI only; never by a tool call)

    /// Lets `session` upload files from inside `url` (a folder). Session scope, memory only, dropped when the session ends.
    /// Standardized with symlinks resolved. Returns false for something that isn't an existing folder.
    @discardableResult
    static func grantUploadFolder(_ url: URL, for session: AgentSessionID) -> Bool { shared?.grantUploadFolder(url, for: session) ?? false }

    static func revokeUploadFolders(for session: AgentSessionID) { shared?.uploadFolderGrants[session] = nil }

    /// The folders granted to `session` (Settings ▸ Agents ▸ Active sessions lists them).
    static func uploadFolders(forSession session: AgentSessionID) -> [URL] { shared?.uploadFolderGrants[session] ?? [] }

    @discardableResult
    func grantUploadFolder(_ url: URL, for session: AgentSessionID) -> Bool {
        guard url.isFileURL else { return false }
        let folder = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        if !(uploadFolderGrants[session] ?? []).contains(folder) { uploadFolderGrants[session, default: []].append(folder) }
        return true
    }

    func uploadFolders(for tab: AgentTabID) -> [URL] {
        // (Lend a tab, review) The session's folders are for its own tabs: a tab the person lent gets none.
        guard let control = AgentTabLookup.tab(tab)?.state.agentControl, !control.isLent else { return [] }
        return uploadFolderGrants[control.sessionID] ?? []
    }

    /// (Sanskar, 2026-12-23: "Ask me for each file") `file` is in no folder the user shared: a card shows it with the site it
    /// would go to. Allow is for this one upload and is kept nowhere; a no, or no answer, throws. The driver asks once it knows
    /// that the element is a file field, and checks the file and the site again before the page gets it.
    func askUpload(_ file: URL, to site: String, from tab: WebKitTab) async throws {
        guard isEnabled, let session = session(of: tab) else { throw AgentUploadPolicy.notShared(file) }
        guard session.guestOf == nil else { throw AgentUploadPolicy.notFromThere }
        let task = session.taskID
        let question = AgentGrantQuestion.upload(origin: site, file: file.path)
        let answer = await presenter.ask(question, tab: tab, session: session, offersAlways: false, endsWithCall: true)
        writeAudit(session: session, tool: .select, origin: site, action: Self.cardText(question),
                   decision: Task.isCancelled ? "asked:withdrawn" : "asked:\(answer.auditWord)", scope: answer == .deny ? nil : .once, profileID: session.profileID)
        guard session.taskID == task else { throw AgentError.stoppedByUser }
        try Task.checkCancellation()
        guard answer != .deny else {
            throw AgentError(code: .notGranted, message: "The user didn't allow uploading \(AgentGrantCardView.fileName(file.path)).",
                             nextStep: "Don't try again: tell the user which file the page needs and let them decide.")
        }
    }

    /// Gives the driver the folders the user granted for uploads (default none: every file is asked about). Set before any
    /// attach.
    static func wireDriver(_ driver: any AgentDriving) {
        driver.uploadFolders = { tab in AgentSafety.shared?.uploadFolders(for: tab) ?? [] }
    }

    /// An agent tab's content rule lists were rebuilt: strict mode's list goes back on, in the same turn.
    func contentRuleListsDidReset(_ tab: WebKitTab, _ controller: WKUserContentController) {
        guard isEnabled, let session = session(of: tab) else { return }
        strict.reapply(tab, session: session.id, to: controller)
        if let machine = session.guestOf { RemoteGuestShield.shared.put(on: controller, of: machine) }
    }

    func tabWasPaused(_ tab: UUID) {
        presenter.cancel(tab: tab)
        AgentTextFile.drop(id: tab)
    }

    /// (Lend a tab, review) The person took `tabID` back from `session` (`AgentSession.takeBack`), or a lent tab closed:
    /// strict mode's list leaves the tab, and the grants of lent tabs no tab of the session is under any more
    /// (`lentTabsInUse`) go. Its other per-tab bookkeeping goes with `purgeTabState`.
    func tabWasReturned(_ tabID: UUID, tab: WebKitTab?, session: AgentSessionID, lentTabsInUse: Set<UUID>) {
        if let tab { strict.detach(tab, session: session) }
        mainFrameTargets[tabID] = nil
        agentMainFrameLoads.remove(tabID)
        openedLoads.remove(tabID)
        quietTabs.remove(tabID)
        personOpenedPopups.remove(tabID)
        checkoutPasses[tabID] = nil
        grants.keepLentGrants(only: lentTabsInUse, session: session)
        // (Lend a tab, review 2) And its leases: a tab lent again later starts with none.
        lentLeases[session] = lentLeases[session]?.filter { lentTabsInUse.contains($0.key) }
        if lentLeases[session]?.isEmpty == true { lentLeases[session] = nil }
        if let context = AgentSessionDirectory.session(session) { strictRefreshIfNeeded(context) }
    }

    func readableOrigins(on tab: WebKitTab, session: any AgentSessionContext, including authorization: AgentAuthorization?)
        -> Set<String> {
        var set = Set(grants.grantedOrigins(session: session, lentTab: lentKey(tab))).union(authorizedOrigins[tab.id] ?? [])
        if let origin = authorization?.origin { set.insert(origin) }
        return set
    }

    func hasReadGrant(_ origin: String, on tab: WebKitTab, session: any AgentSessionContext) -> Bool {
        // On a checkout only the person's OK for this order counts.
        if let page = pageURL(of: tab), AgentHardBlocks.isCheckout(page) { return hasCheckoutPass(tab, session: session.id) }
        guard let cover = grants.coverage(origin: origin, needed: .read, session: session, lentTab: lentKey(tab)) else { return false }
        return cover.scope != .once
    }

    func tabDidOpenChild(parent: WebKitTab, child: WebKitTab) {
        AgentAttentionCall.opened(child, from: parent)
        guard let context = session(of: child) else { return }
        adoptedChildren += 1
        // (Lend a tab, review 3) `WebKitTab.inheritAgentControl` copied the parent's state, pause included. The person
        // has control of the pop-up only when their own click in the lent tab opened it while they browse there; any
        // other (a page's own window.open, one opened while the agent had control) is gated until they use it (a click
        // or key in it, `AgentSessionManager.userDidInput`).
        let byPerson = personOpenedPopups.remove(parent.id) != nil && isPersonBrowsing(parent)
        if child.state.agentControl?.personHasControl != byPerson { child.state.agentControl?.personHasControl = byPerson }
        (context as? AgentSession)?.sessionDidOpenChildTab(child, from: parent)
        strict.attach(child, session: context.id)
    }
}
