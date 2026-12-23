//
//  AgentDriveControl.swift
//  Aere Browser
//
//  (M18 review round 2026-12-11, #1645–#1659) What keeps a running driver step honest:
//    • `AgentDriveGuard.ensure` — the one check made right before anything that reaches the page (a real click or key,
//      a script click, inserted text, a set value, a scroll, the next fill field, the next batch step): the call wasn't
//      cancelled (Stop, take over and an MCP cancel cancel the call's task, #1556), the tab is still open, still under
//      the same session's control and not paused. A step that began before the user took control stops at the next
//      side effect, so no text is typed and no form submitted afterwards.
//    • Event-driven waits instead of main-actor sleep-polling: `AgentTabEvents.waitFor` re-checks its condition only
//      when something it depends on changed — the tab closed (`WebKitTab.watchClose`), an observed `TabWebState`
//      property changed (loading, URL, dialog, navigation failure, agent control), the driver saw a commit or an upload
//      answer (`AgentTabEvents.signal`), the deadline passed or the caller was cancelled. `race` runs a page call in a
//      child task that is cancelled on every way out (none outlives its caller).
//  Details and the list of waits that still poll: docs/features/m18-agent-driver.md, "Review round (2026-12-11): Stop
//  halts a running step".
//

import AppKit
import Foundation
import Observation

/// (Review round, #1645) Counts the driver's main-actor wake-ups while it waits (event wake-ups, sleeps of the waits),
/// for the `PERF-AGENT` probe.
@MainActor
enum AgentWaitProbe {
    static var wakeups = 0
    /// Tests: whether the last action's settle took the quick exit (AgentWaits' settle rule).
    static var lastSettleWasQuick = false
}

// MARK: - The guard

@MainActor
enum AgentDriveGuard {
    /// Tests: called with the checkpoint's name right before each check (a test does the user's press here to land
    /// a take over or Stop exactly between two side effects). Reset in tearDown.
    static var beforeCheck: (@MainActor (String, WebKitTab) -> Void)?

    /// (2026-12-22) Why the agent may not go on with the page the tab shows now, although the call was allowed when it began: an
    /// app turned it into a checkout (`AgentSafety.pageBlock`). Nil: it may.
    static var pageBlock: (@MainActor (WebKitTab) -> AgentError?)?
    /// (2026-12-23) Asks the user whether `file`, which no folder they shared holds, may go to `site` (`AgentSafety.askUpload`).
    /// Returns when they allow it, for this once; throws what to tell the agent otherwise.
    static var askUpload: (@MainActor (_ tab: WebKitTab, _ file: URL, _ site: String) async throws -> Void)?
    /// Where the page isn't checked: before the session asks about a batch's next step, and while only waiting.
    static let waitingCheckpoints: Set<String> = ["batch.step", "card", "wait"]

    static var cancelled: AgentError {
        AgentError(code: .cancelled, message: "The call was cancelled.", nextStep: nil)
    }

    static var closed: AgentError {
        AgentError(code: .noSuchTab, message: "The tab was closed.", nextStep: "Open another with `navigate`.")
    }

    /// Throws unless the step may still touch `tab`: not cancelled, open, controlled by `session` (the session that
    /// drove it when the step began; nil = any) and not paused by the user.
    static func ensure(_ tab: WebKitTab, session: AgentSessionID?, at checkpoint: String) throws {
        beforeCheck?(checkpoint, tab)
        if Task.isCancelled { throw cancelled }
        if tab.isClosed { throw closed }
        guard let control = tab.state.agentControl, session == nil || control.sessionID == session else {
            throw AgentError(code: .notAllowed, message: "The tab isn't under this agent's control any more.",
                             nextStep: "Open your own tab with `navigate` (newTab).")
        }
        if control.isPaused {
            throw AgentError(code: .paused, message: "The user has control of this tab.",
                             nextStep: "The user took over this tab; wait until they give it back.")
        }
        if !waitingCheckpoints.contains(checkpoint), let block = pageBlock?(tab) { throw block }
    }
}

extension AgentActionContext {
    /// `AgentDriveGuard.ensure` for this action's tab and session.
    func ensureStillDriving(_ checkpoint: String) throws {
        try AgentDriveGuard.ensure(tab, session: sessionID, at: checkpoint)
    }
}

// MARK: - Wake-ups

/// One waiter's wake-up: signals before the wait are kept (never lost), several signals make one wake-up.
@MainActor
final class AgentWake {
    private var continuation: CheckedContinuation<Void, Never>?
    private var pending = false

    func signal() {
        if let continuation {
            self.continuation = nil
            continuation.resume()
        } else {
            pending = true
        }
    }

    func next() async {
        defer { AgentWaitProbe.wakeups += 1 }
        if pending { pending = false; return }
        await withCheckedContinuation { continuation = $0 }
        pending = false
    }
}

/// What wakes one wait on one tab: the tab closing, the tab state it reads changing, the driver's signals for the tab,
/// a deadline. `end()` removes everything (always called).
@MainActor
final class AgentTabWatch {
    let wake = AgentWake()
    private weak var tab: WebKitTab?
    private var closeToken: UUID?
    private var isEnded = false
    private var deadline: DispatchWorkItem?

    init(_ tab: WebKitTab, timeout: TimeInterval?) {
        self.tab = tab
        closeToken = tab.watchClose { [weak self] in self?.wake.signal() }
        AgentTabEvents.add(wake, for: tab.id, observing: tab.state)
        if let timeout {
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.wake.signal() } }
            deadline = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, timeout), execute: work)
        }
    }

    func end() {
        guard !isEnded else { return }
        isEnded = true
        deadline?.cancel()
        deadline = nil
        if let tab {
            tab.unwatchClose(closeToken)
            AgentTabEvents.remove(wake, for: tab.id)
        }
        wake.signal()
    }
}

// MARK: - Waits

enum AgentRaceOutcome<T> {
    case answered(T)
    /// The stop condition held first (a dialog, a navigation…).
    case stopped
    case timedOut
}

@MainActor
enum AgentTabEvents {
    private static var wakes: [UUID: [AgentWake]] = [:]
    /// Tests (probe): `withObservationTracking` registrations on tab states that haven't fired yet.
    static var armedObservations = 0

    /// Tabs whose state has a `withObservationTracking` registration armed (at most one per tab).
    private static var observing: Set<UUID> = []

    static func add(_ wake: AgentWake, for tab: UUID, observing state: TabWebState? = nil) {
        wakes[tab, default: []].append(wake)
        if let state { observe(state, tab: tab) }
    }

    /// (Review round QA, #1705) One registration per tab, shared by every wait on it, re-armed after each change only
    /// while a wait still listens. A registration per wait can't be withdrawn when the wait ends (Observation has no
    /// cancel), so on a tab whose loading / address / dialog / control never changed they piled up — about three per
    /// action — until the next navigation woke them all at once. The reads are the state a wait may depend on.
    private static func observe(_ state: TabWebState, tab: UUID) {
        guard wakes[tab] != nil, !observing.contains(tab) else { return }
        observing.insert(tab)
        armedObservations = observing.count
        withObservationTracking {
            _ = state.isLoading
            _ = state.url
            _ = state.pendingPrompt
            _ = state.navigationFailure
            _ = state.agentControl
        } onChange: { [weak state] in
            // `willSet`: the new value is read on the next turn.
            Task { @MainActor [weak state] in
                observing.remove(tab)
                armedObservations = observing.count
                signal(tab)
                if let state { observe(state, tab: tab) }
            }
        }
    }

    /// Tests: waits listening on `tab` right now.
    static func waitCount(for tab: UUID) -> Int { wakes[tab]?.count ?? 0 }

    static func remove(_ wake: AgentWake, for tab: UUID) {
        wakes[tab]?.removeAll { $0 === wake }
        if wakes[tab]?.isEmpty == true { wakes[tab] = nil }
    }

    /// Something a wait on `tab` may depend on changed outside `TabWebState` (a commit, an upload answer).
    static func signal(_ tab: UUID) {
        for wake in wakes[tab] ?? [] { wake.signal() }
    }

    /// Waits until `check` answers (re-checked on every change of the tab, its close and the deadline). nil after
    /// `timeout`. Throws `AgentDriveGuard.cancelled` when the caller is cancelled. A closed tab is for `check` to decide.
    static func waitFor<R>(_ tab: WebKitTab, timeout: TimeInterval?, _ check: @escaping @MainActor () throws -> R?) async throws -> R? {
        if let answer = try check() { return answer }
        let watch = AgentTabWatch(tab, timeout: timeout)
        defer { watch.end() }
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        return try await withTaskCancellationHandler {
            while true {
                await watch.wake.next()
                if let answer = try check() { return answer }
                if Task.isCancelled { throw AgentDriveGuard.cancelled }
                if let deadline, Date() >= deadline { return nil }
            }
        } onCancel: {
            Task { @MainActor in watch.wake.signal() }
        }
    }

    /// Runs `operation` in a child task and waits (event-driven) until it answers, `stop` holds, the tab closes
    /// (`.noSuchTab`), the caller is cancelled (`.cancelled`) or `timeout` passes. The child task is cancelled on every
    /// way out except its own answer, so its page call ends at once (`AgentDriver.evaluate` honours cancellation).
    static func race<T>(_ tab: WebKitTab, timeout: TimeInterval?, stop: (@MainActor () -> Bool)? = nil,
                        _ operation: @escaping @MainActor () async throws -> T) async throws -> AgentRaceOutcome<T> {
        if tab.isClosed { throw AgentDriveGuard.closed }
        let watch = AgentTabWatch(tab, timeout: timeout)
        let box = AgentRaceBox<T>()
        let child = Task { @MainActor in
            do { box.result = .success(try await operation()) } catch { box.result = .failure(error) }
            watch.wake.signal()
        }
        defer {
            child.cancel()
            watch.end()
        }
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        return try await withTaskCancellationHandler {
            while true {
                if let result = box.result { return .answered(try result.get()) }
                if let stop, stop() { return .stopped }
                if tab.isClosed { throw AgentDriveGuard.closed }
                if Task.isCancelled { throw AgentDriveGuard.cancelled }
                if let deadline, Date() >= deadline { return .timedOut }
                await watch.wake.next()
            }
        } onCancel: {
            Task { @MainActor in watch.wake.signal() }
        }
    }
}

// MARK: - Page calls that end with their tab or caller

/// One page call's continuation, resumed once: by WebKit's answer, the tab closing or the caller's cancellation.
@MainActor
final class AgentCallShot<T> {
    private var continuation: CheckedContinuation<T, Error>?
    private var result: Result<T, Error>?

    func attach(_ continuation: CheckedContinuation<T, Error>) {
        if let result { continuation.resume(with: result) } else { self.continuation = continuation }
    }

    func finish(_ result: Result<T, Error>) {
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }

    /// Starts `start` (which must call `finish` once) and waits; ends early on `tab` closing or cancellation. Nothing of
    /// the caller (or the web view) is kept after it ends: a late answer from WebKit only finds a finished shot.
    static func run(tab: WebKitTab?, _ start: @escaping @MainActor (AgentCallShot<T>) -> Void) async throws -> T {
        let shot = AgentCallShot<T>()
        let token = tab?.watchClose { [weak shot] in shot?.finish(.failure(AgentDriveGuard.closed)) }
        defer { tab?.unwatchClose(token) }
        if let tab, tab.isClosed { throw AgentDriveGuard.closed }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                shot.attach(continuation)
                if Task.isCancelled { shot.finish(.failure(AgentDriveGuard.cancelled)); return }
                start(shot)
            }
        } onCancel: {
            Task { @MainActor in shot.finish(.failure(AgentDriveGuard.cancelled)) }
        }
    }
}
