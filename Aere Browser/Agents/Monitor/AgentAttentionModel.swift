//
//  AgentAttentionModel.swift
//  Aere Browser
//
//  (M18b, stream attention) Feeds `AgentMonitorCenter` from sessions. One entry per session whose task runs:
//    - appears with the task's first call (`begin`); never for a private window (sessions have none);
//    - `working` while calls run, `needsYou` while something waits for the user (a grant / download card, `handoff`, a
//      refused password / card / code field, a refused OAuth / payment / security page), back to `working` when the card
//      is answered, the user gives back, or the next step succeeds;
//    - `done` when the client closes the session (or the task goes idle) with nothing in flight, removed after
//      `doneRemovalDelay`; `failed(reason)` when the session ends mid-call or a call fails for good (internal error,
//      crashed page), removed after `failedRemovalDelay` or when a new call starts;
//    - gone at once on the user's Stop (no tick).
//  Nothing here owns a timer while no entry exists.
//

import Foundation

@MainActor
final class AgentAttentionModel {
    static let shared = AgentAttentionModel()

    /// How long a `done` entry stays (the tick shows, then it fades to the pill and goes).
    nonisolated(unsafe) static var doneRemovalDelay: TimeInterval = 6
    /// How long an over one stays on after the pointer was seen on its page.
    nonisolated static let pointedRemovalDelay: TimeInterval = 1
    /// (Tests) How often the pointer has kept one.
    private(set) var heldRemovals = 0
    /// How long a `failed` entry stays unless a new task starts.
    nonisolated(unsafe) static var failedRemovalDelay: TimeInterval = 20
    /// A session with nothing in flight and no call for this long has finished its task: `done`.
    nonisolated(unsafe) static var idleDoneDelay: TimeInterval = 90

    private struct Need {
        var token: UUID
        var value: AgentNeedsYou
        /// Stays until a step succeeds, the user gives back, or the session ends (refused field / page); otherwise
        /// the owner clears it (card answered, give back).
        var untilSuccess: Bool
    }

    private var needs: [AgentSessionID: [Need]] = [:]
    private var inflight: [AgentSessionID: Int] = [:]
    private var removals: [AgentSessionID: DispatchWorkItem] = [:]
    private var idles: [AgentSessionID: DispatchWorkItem] = [:]
    /// (#1640) Sessions that ended while they needed the person: the entry stays "needs you" (no timers) until the person
    /// looks (Take over, Expand, unfolding the pill, Stop / Pause on it), then it is done.
    private var waitingForLook: Set<AgentSessionID> = []
    private var center: AgentMonitorCenter { .shared }

    private init() {}

    /// Pending timers (tests: zero cost with no entry).
    var timerCount: Int { removals.count + idles.count }
    var hasState: Bool { !needs.isEmpty || !inflight.isEmpty || !removals.isEmpty || !idles.isEmpty
        || waitingForLook.contains { center.entry(for: $0) != nil } }

    /// (#1640) The session ended while it needed the person and they haven't looked yet.
    func isWaitingForLook(_ session: AgentSessionID) -> Bool {
        if center.entry(for: session) == nil { waitingForLook.remove(session); return false }
        return waitingForLook.contains(session)
    }

    /// (#1641) A session that ended while it needed the person and still waits for them acts in `tabID` (the tab row
    /// keeps its red dot through `AgentMarkingHooks.keepRowSlot`).
    func isWaitingForLook(tab tabID: UUID) -> Bool {
        center.entries.contains { $0.tabID == tabID && isWaitingForLook($0.sessionID) }
    }

    /// Agents switched off: entries still waiting for a look (their sessions already ended) go too.
    func agentsTurnedOff() {
        for session in waitingForLook { cancelTimers(session); center.remove(session) }
        waitingForLook = []
    }

    /// (#1640) The person looked at an entry that waits for them after its session ended: it is done (tick, then the
    /// normal fade). Anything else: nothing.
    func personLooked(_ session: AgentSessionID) {
        guard waitingForLook.remove(session) != nil, center.entry(for: session) != nil else { return }
        set(session, .done)
        scheduleRemoval(session, after: Self.doneRemovalDelay)
    }

    // MARK: Calls

    /// A call of `session` starts (after its checks passed). Returns false when the call must not show anything (the
    /// user has the tab and no entry exists: a retry after Stop).
    @discardableResult
    func begin(session: AgentSession, step: AgentStep, tab: WebKitTab?) -> Bool {
        let id = session.id
        guard AereSettings.shared.agentsEnabled, !session.isClosed else { return false }
        if center.entry(for: id) == nil, tab?.state.agentControl?.isPaused == true { return false }
        cancelTimers(id)
        inflight[id, default: 0] += 1
        let name = tab.flatMap { Self.refName(step, in: $0) }
        let caption = AgentAttentionCaption.text(for: step, refName: name)
        let paused = tab?.state.agentControl?.isPaused ?? false
        var entry = center.entry(for: id) ?? AgentMonitorEntry(
            sessionID: id, agentName: AgentAttentionCaption.singleLine(session.agent.displayName, limit: 40), colorHex: session.colorHex, tabID: tab?.id,
            caption: caption, state: .working, isPaused: paused, startedAt: AgentSessionManager.shared.clock())
        switch entry.state {
        case .done, .failed:  // a new task
            needs[id] = nil
            entry.startedAt = AgentSessionManager.shared.clock()
            entry.state = .working
        default: break
        }
        entry.caption = caption
        if let tab { entry.tabID = tab.id }
        entry.isPaused = paused
        entry.state = displayState(id, fallback: entry.state)
        center.upsert(entry)
        return true
    }

    /// The call that `begin` started ended. `error` nil = it succeeded.
    func end(session id: AgentSessionID, error: AgentError?) {
        if let count = inflight[id] { inflight[id] = count <= 1 ? nil : count - 1 }
        guard center.entry(for: id) != nil, !waitingForLook.contains(id) else { return }
        if let error {
            switch Self.classify(error) {
            case .failed(let reason):
                needs[id] = nil
                set(id, .failed(reason: reason))
                scheduleRemoval(id, after: Self.failedRemovalDelay)
                return
            case .need(let value):
                add(id, value, untilSuccess: true)
            case .none: break
            }
        } else {
            needs[id]?.removeAll { $0.untilSuccess }
            if needs[id]?.isEmpty == true { needs[id] = nil }
            refresh(id)
        }
        if inflight[id] == nil { scheduleIdleDone(id) }
    }

    /// (2026-12-14) An Agent pane chat's turn ended: its session (and a command-line session its agent used) no longer
    /// reads "Reading the page" in the monitor until the idle timer runs out; it is done now, when no call is in flight.
    func turnEnded(_ session: AgentSessionID) {
        guard (inflight[session] ?? 0) == 0, !waitingForLook.contains(session), let entry = center.entry(for: session) else { return }
        switch entry.state {
        case .working, .needsYou: break
        case .done, .failed: return
        }
        // Clear stale untilSuccess needs (e.g. a refused field the agent worked past) so the tab picture doesn't keep
        // "Needs you" after the turn finishes; keep active hand-offs, grants, and downloads.
        if let open = needs[session], !open.isEmpty {
            let remaining = open.filter { !$0.untilSuccess }
            needs[session] = remaining.isEmpty ? nil : remaining
            if !remaining.isEmpty { return refresh(session) }
        }
        idles.removeValue(forKey: session)?.cancel()
        set(session, .done)
        scheduleRemoval(session, after: Self.doneRemovalDelay)
        AgentSessionManager.shared.sessions[session]?.setIdle(true)
    }

    // MARK: Needs the user

    /// Something waits for the user. Returns a token for `clear`.
    @discardableResult
    func needsYou(_ session: AgentSessionID, _ value: AgentNeedsYou) -> UUID? {
        guard AereSettings.shared.agentsEnabled, let live = AgentSessionManager.shared.sessions[session], !live.isClosed else { return nil }
        if center.entry(for: session) == nil {
            cancelTimers(session)
            center.upsert(AgentMonitorEntry(sessionID: session, agentName: AgentAttentionCaption.singleLine(live.agent.displayName, limit: 40), colorHex: live.colorHex,
                                            tabID: live.liveTabs.last?.id, caption: "Waiting for you", state: .working,
                                            isPaused: false, startedAt: AgentSessionManager.shared.clock()))
        } else {
            switch center.entry(for: session)?.state ?? .working {
            case .done, .failed:
                // Something waits for the user after the task looked over (a download card, a late hand-over): the task lives again.
                needs[session] = nil
                center.update(session) { $0.state = .working }
            default: break
            }
        }
        cancelTimers(session)
        return add(session, value, untilSuccess: false)
    }

    func clear(_ token: UUID, session: AgentSessionID) {
        needs[session]?.removeAll { $0.token == token }
        if needs[session]?.isEmpty == true { needs[session] = nil }
        refresh(session)
        if inflight[session] == nil, center.entry(for: session) != nil, needs[session] == nil { scheduleIdleDone(session) }
    }

    /// The user acted on the session's tab (gave control back): nothing waits for them any more.
    func userGaveBack(_ session: AgentSessionID) {
        guard needs[session] != nil else { return }
        needs[session] = nil
        refresh(session)
    }

    /// The call now acts in `tab` (a navigation that opened its tab).
    func setTab(_ session: AgentSessionID, _ tab: UUID) {
        center.update(session) { $0.tabID = tab }
    }

    /// The user took over or gave back a tab of the session.
    func pausedChanged(_ session: AgentSessionID, tab: UUID, paused: Bool) {
        center.update(session) { entry in
            if entry.tabID == tab || entry.tabID == nil { entry.isPaused = paused }
        }
    }

    // MARK: Ending

    /// The user pressed Stop: the entry goes at once.
    func stopped(_ session: AgentSessionID) {
        waitingForLook.remove(session)
        needs[session] = nil
        inflight[session] = nil
        cancelTimers(session)
        center.remove(session)
    }

    /// The session is being closed (before its calls are cancelled).
    func sessionClosing(_ session: AgentSessionID) {
        defer { needs[session] = nil; inflight[session] = nil }
        guard let entry = center.entry(for: session) else { return cancelTimers(session) }
        cancelTimers(session)
        guard AereSettings.shared.agentsEnabled else { return center.remove(session) }
        if case .needsYou(let need) = entry.state, need.kind != .grant, need.kind != .download {
            // (#1640) It still needs the person (a hand-over, a field or page that is theirs): it stays "needs you"
            // (circle, note, row dot, badge), no idle or removal timer, until they look. A grant / download card goes
            // with its session (nothing is left to answer), so those end as before.
            waitingForLook.insert(session)
            return
        }
        if case .failed = entry.state {
            scheduleRemoval(session, after: Self.failedRemovalDelay)
        } else if (inflight[session] ?? 0) > 0 {
            set(session, .failed(reason: "The connection ended mid-task."))
            scheduleRemoval(session, after: Self.failedRemovalDelay)
        } else {
            set(session, .done)
            scheduleRemoval(session, after: Self.doneRemovalDelay)
        }
    }

    func resetForTests() {
        for work in removals.values { work.cancel() }
        for work in idles.values { work.cancel() }
        removals = [:]
        idles = [:]
        waitingForLook = []
        needs = [:]
        inflight = [:]
        Self.doneRemovalDelay = 6
        Self.failedRemovalDelay = 20
        Self.idleDoneDelay = 90
    }

    // MARK: Internals

    @discardableResult
    private func add(_ session: AgentSessionID, _ value: AgentNeedsYou, untilSuccess: Bool) -> UUID {
        let token = UUID()
        needs[session, default: []].append(Need(token: token, value: value, untilSuccess: untilSuccess))
        refresh(session)
        return token
    }

    private func displayState(_ session: AgentSessionID, fallback: AgentAttentionState) -> AgentAttentionState {
        if let last = needs[session]?.last { return .needsYou(last.value) }
        switch fallback {
        case .needsYou: return .working
        default: return fallback
        }
    }

    private func refresh(_ session: AgentSessionID) {
        // (#1640) An ended session's "needs you" is frozen until the person looks (its cards going away don't clear it).
        if waitingForLook.contains(session) { return }
        guard let entry = center.entry(for: session) else { return }
        switch entry.state {
        case .done, .failed: return
        default: set(session, displayState(session, fallback: entry.state))
        }
    }

    private func set(_ session: AgentSessionID, _ state: AgentAttentionState) {
        if waitingForLook.contains(session), state != .done { return }
        center.update(session) { $0.state = state }
    }

    private func cancelTimers(_ session: AgentSessionID) {
        removals.removeValue(forKey: session)?.cancel()
        idles.removeValue(forKey: session)?.cancel()
    }

    private func scheduleRemoval(_ session: AgentSessionID, after delay: TimeInterval) {
        idles.removeValue(forKey: session)?.cancel()
        removals.removeValue(forKey: session)?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // (#2488) Never from under the pointer: its Open may be about to be pressed.
                if AgentMonitorController.shared.isPointed(at: session) {
                    self.heldRemovals += 1
                    return self.scheduleRemoval(session, after: Self.pointedRemovalDelay)
                }
                self.removals[session] = nil
                self.needs[session] = nil
                self.center.remove(session)
            }
        }
        removals[session] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleIdleDone(_ session: AgentSessionID) {
        idles.removeValue(forKey: session)?.cancel()
        guard let current = center.entry(for: session), case .working = current.state else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.idles[session] = nil
                guard (self.inflight[session] ?? 0) == 0, let entry = self.center.entry(for: session),
                      case .working = entry.state else { return }
                self.set(session, .done)
                self.scheduleRemoval(session, after: Self.doneRemovalDelay)
                AgentSessionManager.shared.sessions[session]?.setIdle(true)
            }
        }
        idles[session] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDoneDelay, execute: work)
    }

    // MARK: Classification

    private enum Outcome {
        case none
        case need(AgentNeedsYou)
        case failed(String)
    }

    private static func classify(_ error: AgentError) -> Outcome {
        switch error.code {
        case .blocked:
            let message = error.message
            if message.contains("password, card or one-time-code") || message.contains("can't tell what kind of field") {
                return .need(AgentNeedsYou(kind: .blockedField, note: "Needs you: this field is yours to fill in"))
            }
            if [AgentHardBlocks.payment, AgentHardBlocks.oauth, AgentHardBlocks.security].contains(where: { message.contains($0) }) {
                return .need(AgentNeedsYou(kind: .consent, note: "Needs you: finish this page yourself"))
            }
            return .none
        case .internalError:
            return .failed(oneLine(error.message))
        case .pageError:
            let lower = error.message.lowercased()
            if lower.contains("crash") || lower.contains("terminated") { return .failed(oneLine(error.message)) }
            return .none
        case .noSession:
            return .failed("The connection ended mid-task.")
        default:
            return .none
        }
    }

    static func oneLine(_ text: String, limit: Int = 80) -> String {
        let flat = AgentAttentionCaption.singleLine(text)
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    /// The visible name of the step's ref from the snapshot the agent last read (nil when unknown).
    private static func refName(_ step: AgentStep, in tab: WebKitTab) -> String? {
        guard step.tool == .click, let ref = step.ref?.rawValue,
              let driver = AgentServices.shared.driver as? AgentDriver, let state = driver.state(of: tab) else { return nil }
        for mode in [AgentSnapshotMode.interactive, .overview, .text] {
            if let body = state.lastBody[mode], let name = AgentAttentionCaption.name(of: ref, in: body) { return name }
        }
        return nil
    }

    /// Note text for a grant card: "Needs you: allow github.com?" (≤ 60 characters).
    static func note(for question: AgentGrantQuestion) -> AgentNeedsYou {
        // (Your Machines) A site of another Mac by the address the person knows, not the port it has here.
        let host = AgentAttentionCaption.singleLine(RemotePages.shared.shownHost(of: URL(string: question.origin)) ?? AgentOrigin.display(question.origin))
        switch question {
        case .open, .act:
            return AgentNeedsYou(kind: .grant, note: limited("Needs you: allow \(host)?"))
        case .download:
            return AgentNeedsYou(kind: .download, note: limited("Needs you: allow a download from \(host)?"))
        case .history:
            return AgentNeedsYou(kind: .grant, note: limited("Needs you: allow searching your history?"))
        case .userPage:
            return AgentNeedsYou(kind: .grant, note: limited("Needs you: let it read your page?"))
        case .checkout:
            return AgentNeedsYou(kind: .grant, note: limited("Needs you: allow an order on \(host)?"))
        case .machine(_, let name):
            return AgentNeedsYou(kind: .grant, note: limited("Needs you: let \(AgentAttentionCaption.singleLine(name, limit: 30)) use this browser?"))
        case .upload:
            return AgentNeedsYou(kind: .grant, note: limited("Needs you: allow an upload to \(host)?"))
        }
    }

    nonisolated static func limited(_ text: String, limit: Int = 60) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}

/// One call's pairing of `begin` and `end` (a call that began nothing ends nothing).
@MainActor
final class AgentAttentionCall {
    private let session: AgentSession
    private var began = false
    /// The tabs this call works on, and the pop-ups they opened meanwhile.
    private var tabs: Set<UUID> = []
    private static var running: [AgentAttentionCall] = []
    /// When the last call on a tab ended (tab ids).
    private static var endedAt: [UUID: TimeInterval] = [:]
    /// How long after a call its page may still act on it (a button that asks the server, then opens the checkout). Tests.
    nonisolated(unsafe) static var afterCall: TimeInterval = 3

    init(session: AgentSession) { self.session = session }

    /// (2026-12-23) A call on `tab` is being carried out, or just was: what the tab asks the person now is the agent's
    /// doing, and what it asks at any other time is its page's. Per tab: one the agent left behind can't ask in its name.
    static func isBehindWhatHappens(in tab: WebKitTab?) -> Bool {
        guard let tab else { return false }
        if running.contains(where: { $0.tabs.contains(tab.id) }) { return true }
        return endedAt[tab.id].map { ProcessInfo.processInfo.systemUptime - $0 < afterCall } ?? false
    }

    /// `parent`'s page opened `child`: a pop-up of the agent's doing asks as its opener would.
    static func opened(_ child: WebKitTab, from parent: WebKitTab) {
        for call in running where call.tabs.contains(parent.id) { call.tabs.insert(child.id) }
        endedAt[child.id] = endedAt[parent.id]
    }

    private func works(on tab: WebKitTab?) {
        guard let tab, tabs.insert(tab.id).inserted else { return }
        if !Self.running.contains(where: { $0 === self }) { Self.running.append(self) }
        AgentSafety.shared?.presenter.agentCalls(on: tab.id)
    }

    private func leavesTabs() {
        let now = ProcessInfo.processInfo.systemUptime
        Self.endedAt = Self.endedAt.filter { now - $0.value < Self.afterCall }
        for tab in tabs { Self.endedAt[tab] = now }
        tabs = []
        Self.running.removeAll { $0 === self }
    }

    func begin(_ step: AgentStep, tab: WebKitTab?) {
        works(on: tab)
        guard !began else { return }
        began = AgentAttentionModel.shared.begin(session: session, step: step, tab: tab)
    }

    func tab(_ tab: WebKitTab) {
        works(on: tab)
        guard began else { return }
        AgentAttentionModel.shared.setTab(session.id, tab.id)
    }

    func end(_ error: Error?) {
        leavesTabs()
        guard began else { return }
        began = false
        AgentAttentionModel.shared.end(session: session.id, error: error.map { $0 as? AgentError ?? AgentError.make(.internalError, $0.localizedDescription) })
    }
}
