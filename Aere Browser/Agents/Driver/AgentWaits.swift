//
//  AgentWaits.swift
//  Aere Browser
//
//  (M18 Phase 1, actions stream) How an action knows the page has reacted, and the `wait` tool.
//
//  The settle rule (after every action): whichever comes first
//    • a navigation: the next main-frame commit, then its finish, capped at 3 s from the action;
//    • 80 ms with no DOM changes (a style attribute counts once per element; mutations are seen by a MutationObserver in
//      the agent world), capped at 800 ms for in-page updates;
//    • (2026-12-18, quick settle; an action's final settle, not the short one between batch steps) 24 ms with no DOM
//      change since the settle began and no sign of a navigation in the page (submit, formdata, a click on a link or a
//      submit control, beforeunload): the reply doesn't wait out the 80 ms. A change made by the action itself before
//      the settle began doesn't stop it; one 24-80 ms later is then not in the reply (the old rule caught it). A
//      navigation the page can't see coming (`location.assign`, `form.submit()`, a jump menu) is caught natively: its
//      allow is recorded in `WebKitTab.mainFrameNavigationAllowedAt` before the settle answer arrives. Measured before:
//      ~87-99 ms of a ~113 ms click/type/fill/select was this wait;
//    • (2026-12-23) after typing into a field that suggests (a combobox, a search field), up to 350 ms for the page to begin
//      to change, then the rule above, and as long as it says it is loading, capped at 1.2 s;
//    • a JavaScript dialog: it stops the page's script, so nothing in the page answers until it is answered.
//  then the page has painted (`_doAfterNextPresentationUpdate:` on the web view, guarded, 120 ms at most; without it the
//  wait ends at once).
//  Before the settle, native waits until the page has *seen* the event it sent (`mouseup` / `keyup` counters in the
//  agent world): WebKit holds a mouse-up until the web process acknowledged the mouse-down, so a settle sent first
//  could find a quiet page that hasn't received the click yet.
//

import AppKit
import Foundation
import WebKit

/// One running action: what the page looked like when it began, and what to report afterwards.
@MainActor
final class AgentActionContext {
    let tab: WebKitTab
    let state: AgentDriverTabState
    let started = Date()
    let generationBefore: Int
    let urlBefore: URL?
    let loadingBefore: Bool
    /// (Quick settle) The tab already showed a failed load when the action began (a stale failure says nothing about
    /// this action's navigation).
    let failedBefore: Bool
    let downloadsBefore: Int
    /// (Review round, #1645) The session driving the tab when the action began (`ensureStillDriving`).
    let sessionID: AgentSessionID?
    var gateMark = 0
    /// (2026-12-23) Text went into a field that answers with a list (`suggests` in AgentActionScript): the next settle gives
    /// that list a moment to appear.
    var suggests = false
    var notes: [String] = []
    /// (2026-12-18, card waits) When the navigation's own time started: the action's start, or the person's Allow on a
    /// card the action raised (the navigation was held while the card was up).
    var navigationClock: Date?
    /// (2026-12-18, card waits) Until when the action waits for the person's answers to its cards (set at the first).
    var cardWaitDeadline: Date?

    init(tab: WebKitTab, state: AgentDriverTabState) {
        self.tab = tab
        self.state = state
        generationBefore = state.documentGeneration
        urlBefore = tab.state.url
        loadingBefore = tab.state.isLoading
        failedBefore = tab.state.navigationFailure != nil
        downloadsBefore = tab.downloadedNavigationURLs.count
        sessionID = tab.state.agentControl?.sessionID
    }

    var navigated: Bool { state.documentGeneration != generationBefore }
    /// (Quick settle) A main-frame navigation to another document was allowed since the action began
    /// (`WebKitTab.mainFrameNavigationAllowedAt`); its load may not have started yet.
    var requestedNavigation: Bool { tab.mainFrameNavigationAllowedAt.map { $0 >= started } ?? false }
    var elapsedMilliseconds: Int { Int(Date().timeIntervalSince(started) * 1000) }
}

enum AgentSettleOutcome: Equatable {
    case quiet
    case navigated
    case prompt
    case timedOut
}

@MainActor
final class AgentRaceBox<T> {
    var result: Result<T, Error>?
}

@MainActor
private final class AgentOneShot {
    var done = false
    var continuation: CheckedContinuation<Void, Never>?
    func finish() {
        guard !done else { return }
        done = true
        continuation?.resume()
        continuation = nil
    }
}

extension AgentDriver {
    // MARK: Racing a page call against dialogs

    /// Runs `operation` and returns its answer, or nil when a JavaScript dialog appeared first (the page's script is
    /// stopped, so the call would not return until the dialog is answered). Throws `.timeout` after `timeout`.
    /// (Review round, #1647) Event-driven (`AgentTabEvents.race`): the page call runs in a child task cancelled on every
    /// way out, so nothing keeps running after the caller is cancelled or the tab closes.
    func raced<T>(_ tab: WebKitTab, timeout: TimeInterval = 20, _ operation: @escaping @MainActor () async throws -> T) async throws -> T? {
        if blockingPrompt(tab) != nil { return nil }
        switch try await AgentTabEvents.race(tab, timeout: timeout, stop: { [weak self] in self?.blockingPrompt(tab) != nil },
                                             operation) {
        case .answered(let value): return value
        case .stopped: return nil
        case .timedOut:
            throw AgentError(code: .timeout, message: "The page didn't answer in \(Int(timeout)) s.",
                             nextStep: "Read the page again; it may be busy or stuck.")
        }
    }

    /// `__aereAgentActions.<call>` in `frame`, decoded as a dictionary (the page answered nothing usable: empty).
    func actionsCall(_ call: String, in tab: WebKitTab, frame: AgentFrameHandle? = nil,
                     arguments: [String: Any] = [:]) async throws -> [String: Any] {
        let answer = try await callAgent("return await __aereAgentActions.\(call);", in: tab, frame: frame, arguments: arguments)
        return answer as? [String: Any] ?? [:]
    }

    // MARK: Waiting for the page to have seen the input

    /// Waits (at most 400 ms) until the page's agent world has seen the `mouseup` / `keyup` that follows `baseline`.
    func awaitInput(_ tab: WebKitTab, frame: AgentFrameHandle, key: Bool, baseline: (mouseup: Int, keyup: Int)) async {
        _ = try? await raced(tab, timeout: 2) {
            try await self.actionsCall("awaitInput(args.base, args.which, 400)", in: tab, frame: frame,
                                       arguments: ["base": ["mouseup": baseline.mouseup, "keyup": baseline.keyup],
                                                   "which": key ? "key" : "mouse"])
        }
    }

    // MARK: Settle

    /// The quick exit's window for single actions (ms): see the settle rule above.
    static let quickSettle: Double = 24
    /// How long a field that suggests gets to begin to (ms), and the most until its list is there.
    static let suggestionStart: Double = 350, suggestionCap: Double = 1200

    @discardableResult
    func settle(_ ctx: AgentActionContext, quiet: Double = 80, cap: Double = 800, quick: Double = 0,
                navigationCap: TimeInterval = 3, paint: Bool = true) async -> AgentSettleOutcome {
        let tab = ctx.tab
        if blockingPrompt(tab) != nil { return .prompt }
        let first = ctx.suggests ? Self.suggestionStart : 0
        let cap = ctx.suggests ? max(cap, Self.suggestionCap) : cap
        ctx.suggests = false
        // (Review round, #1647) The page's quiet answer, a navigation (commit or loading), a dialog or the hard deadline,
        // whichever comes first; woken by those events, not a 3 ms poll.
        var navigating = false
        let outcome = try? await AgentTabEvents.race(tab, timeout: cap / 1000 + 1.5, stop: { [weak self] in
            if self?.blockingPrompt(tab) != nil { return true }
            if ctx.navigated || (tab.state.isLoading && !ctx.loadingBefore) || ctx.requestedNavigation {
                navigating = true
                return true
            }
            return false
        }) {
            // A failed settle call (the document went away) still ends the wait, as an answer.
            let answer = try? await self.callAgent("return await __aereAgentActions.settle(args.quiet, args.cap, args.quick, args.first);",
                                                   in: tab, arguments: ["quiet": quiet, "cap": cap, "quick": quick, "first": first])
            if quick > 0 { AgentWaitProbe.lastSettleWasQuick = (answer as? [String: Any])?["quick"] as? Bool == true }
            return true
        }
        if blockingPrompt(tab) != nil { return .prompt }
        guard let outcome else { return .timedOut }  // closed or cancelled
        // (Quick settle) `requestedNavigation`: a navigation this action started was allowed (not loading yet).
        if ctx.navigated || (tab.state.isLoading && !ctx.loadingBefore) || ctx.requestedNavigation { navigating = true }
        switch outcome {
        case .timedOut: return .timedOut
        case .answered, .stopped:
            guard navigating else {
                if paint { await presented(tab) }
                return .quiet
            }
        }
        let result = await finishNavigation(ctx, navigationCap: navigationCap, quiet: quiet, cap: cap)
        if result == .navigated, paint { await presented(tab) }
        return result
    }

    /// The navigation an action started, up to its finish (3 s from the action at most), then the new document's quiet.
    private func finishNavigation(_ ctx: AgentActionContext, navigationCap: TimeInterval, quiet: Double,
                                  cap: Double) async -> AgentSettleOutcome {
        let tab = ctx.tab
        let deadline = (ctx.navigationClock ?? ctx.started).addingTimeInterval(navigationCap)
        var sawLoading = tab.state.isLoading && !ctx.loadingBefore
        enum Step { case prompt, closed, done }
        let step = try? await AgentTabEvents.waitFor(tab, timeout: max(0, deadline.timeIntervalSinceNow)) { [weak self] () -> Step? in
            if self?.blockingPrompt(tab) != nil { return .prompt }
            if tab.isClosed { return .closed }
            if tab.state.isLoading { sawLoading = true }
            // (Quick settle) A failure already shown when the action began isn't this navigation's.
            let failed = tab.state.navigationFailure != nil && (!ctx.failedBefore || sawLoading)
            if !tab.state.isLoading, ctx.navigated || sawLoading || failed { return .done }
            return nil
        }
        if step == .prompt { return .prompt }
        if step == .closed || Task.isCancelled { return .timedOut }
        let remaining = max(0.1, deadline.timeIntervalSinceNow)
        _ = try? await raced(tab, timeout: remaining + 0.5) {
            try await self.callAgent("return await __aereAgentActions.settle(args.quiet, args.cap);", in: tab,
                                     arguments: ["quiet": quiet, "cap": min(cap, remaining * 1000)])
        }
        return .navigated
    }

    // MARK: Painting

    private static let presentationSelector = Selector(("_doAfterNextPresentationUpdate:"))

    /// Waits for the page's next presentation update (WebKit private, guarded), 120 ms at most; no-op when the web view
    /// isn't in a window or doesn't have the call.
    func presented(_ tab: WebKitTab, timeout: TimeInterval = 0.12) async {
        guard let webView = tab.webView, webView.shownWindow != nil, webView.responds(to: Self.presentationSelector) else { return }
        let shot = AgentOneShot()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            shot.continuation = continuation
            typealias Call = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
            let call = unsafeBitCast(webView.method(for: Self.presentationSelector), to: Call.self)
            call(webView, Self.presentationSelector, { Task { @MainActor in shot.finish() } })
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { shot.finish() }
        }
    }

    // MARK: wait

    /// The longest `wait time`, seconds.
    nonisolated static let longestWait: Double = 30

    /// (2026-12-23) What `wait time <value>` waits, and a note when that isn't what was written. Seconds (`2`, `2s`), or
    /// milliseconds (`500ms`). A bare number of 100 or more can't be seconds (30 is the most) and is what the same call
    /// means nearly everywhere else: milliseconds. It used to be 30 s without a word.
    nonisolated static func waitTime(_ value: String?) -> (seconds: Double, note: String?) {
        let text = (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return (1, nil) }
        let isMilliseconds = text.hasSuffix("ms")
        let digits = isMilliseconds ? String(text.dropLast(2)) : text.hasSuffix("s") ? String(text.dropLast()) : text
        guard let number = Double(digits.trimmingCharacters(in: .whitespaces)), number.isFinite else {
            return (1, "a time is seconds, like 2, or 500ms")
        }
        let readAsMilliseconds = !isMilliseconds && digits == text && number >= 100
        let asked = isMilliseconds || readAsMilliseconds ? number / 1000 : number
        let seconds = min(longestWait, max(0, asked))
        if asked > longestWait { return (seconds, "the longest there is") }
        return (seconds, readAsMilliseconds ? "read as milliseconds; a plain number under 100 is seconds" : nil)
    }

    func doWait(_ ctx: AgentActionContext, condition: AgentWaitCondition, timeout: TimeInterval) async throws -> String {
        let tab = ctx.tab
        let limit = min(60, max(0.05, timeout))
        let deadline = Date().addingTimeInterval(limit)
        func timedOut(_ what: String) -> AgentError {
            AgentError(code: .timeout, message: "Timed out after \(limit.formatted(.number.precision(.fractionLength(0...1)))) s waiting for \(what).",
                       nextStep: "Read the page to see what is there, or wait longer.")
        }
        switch condition.kind {
        case .time:
            let (seconds, note) = Self.waitTime(condition.value)
            do { try await Task.sleep(for: .milliseconds(Int(seconds * 1000))) } catch { throw AgentDriveGuard.cancelled }
            AgentWaitProbe.wakeups += 1
            return "wait \(seconds.formatted(.number.precision(.fractionLength(0...2)))) s" + (note.map { " (\($0))" } ?? "")
        case .quiet:
            let outcome = await settle(ctx, quiet: 120, cap: limit * 1000, navigationCap: limit, paint: true)
            try ctx.ensureStillDriving("wait")
            if outcome == .timedOut { throw timedOut("the page to go quiet") }
            return "wait quiet"
        case .navigation:
            // (Review round, #1647) Woken by the commit, loading changes, a dialog or the tab closing.
            let answer = try await AgentTabEvents.waitFor(tab, timeout: limit) { [weak self] () -> String? in
                if self?.blockingPrompt(tab) != nil { return "wait navigation → dialog" }
                if tab.isClosed { throw AgentDriveGuard.closed }
                if ctx.navigated, !tab.state.isLoading { return "wait navigation" }
                return nil
            }
            guard let answer else { throw timedOut("a navigation") }
            return answer
        case .text:
            guard let text = condition.value, !text.isEmpty, text.count <= 500 else {
                throw AgentError(code: .invalidArguments, message: "wait text needs a short text.", nextStep: "Pass `value`.")
            }
            let found = try await pagePoll(ctx, deadline: deadline) { handle, ms in
                try await self.actionsCall("waitFor('text', args.text, args.ms)", in: tab, frame: handle,
                                           arguments: ["text": text, "ms": ms])
            } frames: { [.main] + ctx.state.frames.values.sorted { $0.id < $1.id }.map { AgentFrameHandle(id: $0.id, info: $0.info) } }
            switch found {
            case .answered: return "wait text \(Self.quoted(text, 40))"
            case .stopped: return "wait text → dialog"
            case .timedOut: throw timedOut("the text \(Self.quoted(text, 40))")
            }
        case .ref:
            guard let raw = condition.value, let parsed = Self.parse(AgentRef(rawValue: raw)) else {
                throw AgentError(code: .invalidArguments, message: "wait ref needs a ref like b7.", nextStep: "Pass `value`.")
            }
            let handle: AgentFrameHandle
            if parsed.frame == 0 { handle = .main } else if let frame = ctx.state.frames[parsed.frame] {
                handle = AgentFrameHandle(id: frame.id, info: frame.info)
            } else { handle = .main }
            let found = try await pagePoll(ctx, deadline: deadline) { handle, ms in
                try await self.actionsCall("waitFor('ref', args.ref, args.ms)", in: tab, frame: handle,
                                           arguments: ["ref": parsed.local, "ms": ms])
            } frames: { [handle] }
            switch found {
            case .answered: return "wait ref \(raw)"
            case .stopped: return "wait ref → dialog"
            case .timedOut: throw timedOut("\(raw) to appear")
            }
        }
    }

    /// (Review round, #1647) `wait text` / `wait ref`: the page's own `waitFor` waits in the page (its MutationObserver
    /// world, 25 ms checks there) for up to 1 s per call when there is one frame (250 ms when there are several; the
    /// others get a quick check), instead of a native round trip every 30 ms. `.answered` = found, `.stopped` = a dialog.
    private func pagePoll(_ ctx: AgentActionContext, deadline: Date,
                          _ call: @escaping @MainActor (AgentFrameHandle, Int) async throws -> [String: Any],
                          frames: @escaping @MainActor () -> [AgentFrameHandle]) async throws -> AgentRaceOutcome<Void> {
        let tab = ctx.tab
        while true {
            try ctx.ensureStillDriving("wait")
            if blockingPrompt(tab) != nil { return .stopped }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return .timedOut }
            let handles = frames()
            let chunk = min(handles.count > 1 ? 0.25 : 1.0, remaining)
            var failed = false
            for (index, handle) in handles.enumerated() {
                let ms = index == 0 ? Int(chunk * 1000) : 0
                do {
                    guard let answer = try await raced(tab, timeout: chunk + 2, { try await call(handle, ms) }) else { return .stopped }
                    if answer["ok"] as? Bool == true { return .answered(()) }
                } catch let error as AgentError where error.code == .cancelled || error.code == .noSuchTab {
                    throw error
                } catch {
                    failed = failed || index == 0
                }
            }
            if failed {
                // The document went away mid-call (a navigation): wait for the next change or 0.1 s, not a hot loop.
                _ = try await AgentTabEvents.waitFor(tab, timeout: min(0.1, max(0, deadline.timeIntervalSinceNow))) { () -> Bool? in nil }
            }
        }
    }

    nonisolated static func quoted(_ text: String, _ limit: Int) -> String {
        // (Review round) One line, no control / bidi characters: page text (option labels, field values) ends up here.
        let flat = AgentUntrustedText.line(text, limit: limit).replacingOccurrences(of: "\"", with: "'")
        return "\"" + flat + "\""
    }
}
