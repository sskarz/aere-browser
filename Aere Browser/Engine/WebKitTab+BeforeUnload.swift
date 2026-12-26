//
//  WebKitTab+BeforeUnload.swift
//  Aere Browser
//
//  (Pages 2026-12-13) "Leave this page?" for pages with a `beforeunload` handler (an unsaved form, an editor).
//  • WebKit asks through `WKUIDelegatePrivate`'s `_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:
//    completionHandler:` (the public `WKUIDelegate` has no such method in the macOS 27 SDK). WebKit only calls it when
//    the delegate responds to the selector. Only a page the person pressed or typed in may ask (a page nobody touched
//    can't hold anyone back): WebKit doesn't enforce that on the `_tryClose` path, so the panel checks Aere's own record
//    of real input on the document (#1842). It covers navigating away, reload, back / forward. The page's own message
//    is never shown (browsers stopped showing it: it was used to scare people into staying).
//  • Closing a tab goes through `requestClose`: WebKit's private `-[WKWebView _tryClose]` runs the page's handlers;
//    without one it answers at once, otherwise WebKit asks the panel above and then calls `webViewDidClose` when the
//    page may go. A page that doesn't answer in `closeAnswerTimeout` (hung) doesn't keep its tab. WebKit itself waits only
//    50 ms and then calls `webViewDidClose` too, also after Stay, so Aere finds out whether the page has got that far
//    (`whenPageHasAnswered`).
//  • Closing a window and quitting ask each live tab in turn (`LeavePageGate`), showing the tab that asks.
//  • (Decisions 2026-12-13) A tab already asking (⌘W, reload, closing its window) when the person quits: the quit joins
//    that question instead of being cancelled. The tab and its window come forward; Leave lets the quit go on (the
//    other pages are still asked), Stay cancels it. A hung page still answers within `closeAnswerTimeout`.
//  • An agent-controlled tab never asks (it leaves, as it always did); "Block Dialogs" on the page leaves too.
//  Both selectors are looked up at run time; a WebKit without them closes and navigates as before.
//

import AppKit
import ObjectiveC
import WebKit

/// What came of asking a page whether it may go.
enum LeaveAnswer {
    /// The person chose Leave, or nobody had to be asked (no handler, a hung page).
    case leave
    /// The person chose Stay, or another question took this one's place unanswered: the page is still there.
    case stay
    /// The tab closed some other way while it was asked (it moved to another profile, an extension or its Space's deletion
    /// closed it), or its page crashed. A quit may go on; nobody agreed to anything.
    case gone

    var mayGo: Bool { self != .stay }
}

/// One "may this tab close?" question waiting for the page.
@MainActor
final class TabCloseRequest {
    fileprivate var completion: ((LeaveAnswer) -> Void)?
    fileprivate let reveal: (() -> Void)?
    /// (Decisions 2026-12-13) Others waiting on the same answer (a quit or a window close that came while this one
    /// waited): their reveal runs with the question, their completion with the answer.
    fileprivate var joined: [(reveal: () -> Void, completion: (LeaveAnswer) -> Void)] = []
    /// The answer, once given (nil while waiting).
    private var answer: LeaveAnswer?
    fileprivate var timeout: Task<Void, Never>?
    fileprivate(set) var askedPerson = false
    /// WebKit said the page may go; it is being checked that the page itself did.
    fileprivate var isChecked = false

    fileprivate init(reveal: (() -> Void)?, completion: @escaping (LeaveAnswer) -> Void) {
        self.reveal = reveal
        self.completion = completion
    }

    /// The tab closed some other way: it may go (whoever waits moves on).
    func drop() { finish(.gone) }

    /// (Decisions 2026-12-13) Waits for this request's answer too. Already on screen: `reveal` brings it forward now.
    fileprivate func join(reveal: @escaping () -> Void, completion: @escaping (LeaveAnswer) -> Void) {
        // Already answered (a stale reference): answer at once rather than wait for nothing.
        if let answer { return completion(answer) }
        joined.append((reveal, completion))
        if askedPerson { reveal() }
    }

    fileprivate func revealAll() {
        reveal?()
        for waiter in joined { waiter.reveal() }
    }

    fileprivate func finish(_ given: LeaveAnswer) {
        guard answer == nil else { return }
        answer = given
        timeout?.cancel()
        timeout = nil
        let completion = completion
        let joined = joined
        self.completion = nil
        self.joined = []
        completion?(given)
        for waiter in joined { waiter.completion(given) }
    }
}

extension WebKitTab {
    /// How long a page may take to answer a close request before the tab closes anyway (seconds).
    static var closeAnswerTimeout: TimeInterval = 3

    private static let tryCloseSelector = NSSelectorFromString("_tryClose")

    /// WebKit's `_tryClose`: true = no handler, close now; false = WebKit asks the page (and maybe the person) and calls
    /// `webViewDidClose` if it may close. Nil when this WebKit doesn't have it.
    private static func tryClose(_ webView: WKWebView) -> Bool? {
        guard webView.responds(to: tryCloseSelector),
              let method = class_getInstanceMethod(type(of: webView), tryCloseSelector) else { return nil }
        typealias TryClose = @convention(c) (AnyObject, Selector) -> ObjCBool
        return unsafeBitCast(method_getImplementation(method), to: TryClose.self)(webView, tryCloseSelector).boolValue
    }

    /// The person asked to close this tab (⌘W, the row's ×, Close Tab, closing the window, quitting). `completion(.leave)`
    /// when it may close: at once without a handler or a page, else after the page (and maybe the person) answered.
    /// `reveal` brings the tab on screen before its question shows. A second request while one waits is ignored (false,
    /// and `completion` is never called).
    @discardableResult
    func requestClose(reveal: (() -> Void)? = nil, completion: @escaping @MainActor (LeaveAnswer) -> Void) -> Bool {
        guard !isClosed else {
            completion(.gone)
            return true
        }
        // (Lend a tab) Not on a tab the person lent: it is theirs, and their unsaved work still asks before it goes.
        guard let webView, !isAgentsOwnTab, !state.isCrashed else {
            completion(.leave)
            return true
        }
        guard pendingCloseRequest == nil else { return false }
        // The page's own alert or question holds it up: it couldn't be asked, and what is typed in it would go unasked.
        if state.pendingPrompt?.blocksPage == true { cancelPendingPrompt() }
        guard let closesNow = Self.tryClose(webView), !closesNow else {
            completion(.leave)
            return true
        }
        let request = TabCloseRequest(reveal: reveal, completion: completion)
        pendingCloseRequest = request
        awaitingTryClose = true
        closeRequestsAsked += 1
        request.timeout = Task { [weak self, weak request] in
            try? await Task.sleep(for: .seconds(Self.closeAnswerTimeout))
            guard !Task.isCancelled, let self, let request, self.pendingCloseRequest === request, !request.askedPerson else {
                return
            }
            self.pendingCloseRequest = nil
            request.finish(.leave)
        }
        return true
    }

    /// (Decisions 2026-12-13) A quit or window close reaching a tab that is already asking: waits for that question's
    /// answer instead of asking again, and brings the question forward with `reveal`. The question is either a close
    /// request (⌘W, a window close) still waiting on the page, or a "Leave this page?" from reload / navigation on
    /// screen. `.leave`: the page may go (Leave, or a hung page timed out). False
    /// (and `completion` never called) when the tab isn't asking.
    func joinPendingLeaveQuestion(reveal: @escaping () -> Void, completion: @escaping @MainActor (LeaveAnswer) -> Void) -> Bool {
        // (Update from the phone) The question stands there already, and nobody comes to answer it.
        let isShown = pendingCloseRequest?.askedPerson ?? (!isClosed && state.pendingPrompt?.kind == .beforeUnload)
        if isShown, AereAppController.shared.isAskingPagesBeforeQuitting, let answer = LeavePageGate.answersForPerson?() {
            completion(answer)
            return true
        }
        if let request = pendingCloseRequest {
            request.join(reveal: reveal, completion: completion)
            return true
        }
        guard !isClosed, state.pendingPrompt?.kind == .beforeUnload else { return false }
        leaveAnswerWaiters.append(completion)
        reveal()
        return true
    }

    /// Whoever asked for this tab to close is gone: its "Leave this page?" comes down, and the tab stays.
    func withdrawCloseQuestion() {
        guard let request = pendingCloseRequest, state.pendingPrompt?.kind == .beforeUnload else { return }
        // As Stay: a quit that waits for the same answer must not take the page along.
        pendingCloseRequest = nil
        request.finish(.stay)
        cancelPendingPrompt()
    }

    /// WebKit's `webViewDidClose` after `_tryClose`: the page agreed, or it didn't answer within WebKit's 50 ms. WebKit
    /// doesn't say which, and a slow page may still ask about what was typed in it. True when it was ours (nothing else to do).
    func closeRequestDidSucceed() -> Bool {
        guard awaitingTryClose else { return false }
        // The person or `closeAnswerTimeout` was faster: nothing is left to answer.
        guard let request = pendingCloseRequest else { return true }
        if !request.askedPerson, !request.isChecked, (webView as? AereWebView)?.lastUserInputAt != nil {
            request.isChecked = true
            // `closeAnswerTimeout` still counts.
            whenPageHasAnswered { [weak self, weak request] in
                guard let self else { return }
                // (Held here: the tab has the only other reference.)
                let pending = self.pendingCloseRequest
                if let pending, pending !== request || pending.askedPerson { return }
                self.awaitingTryClose = false
                self.pendingCloseRequest = nil
                pending?.finish(.leave)
            }
            return true
        }
        awaitingTryClose = false
        pendingCloseRequest = nil
        request.finish(.leave)
        return true
    }

    /// Runs `then` once the page is through with the close it was asked about: it takes the script up after its handlers, so by
    /// then it has asked, or never will.
    private func whenPageHasAnswered(_ then: @escaping @MainActor () -> Void) {
        webView?.evaluateJavaScript("0", in: nil, in: .defaultClient) { _ in then() }
    }

    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func aereWebView(_ webView: WKWebView, runBeforeUnloadConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        beforeUnloadAsks += 1
        // (M18) An agent's tab leaves, as it always did; a page whose dialogs the person blocked can't ask either.
        // (Lend a tab) A tab the person lent still asks: the page and what they typed in it are theirs.
        guard !isClosed, !isAgentsOwnTab, !dialogsBlocked else { return completionHandler(true) }
        // Only a page the person pressed or typed in may hold them back. WebKit doesn't check this on the `_tryClose`
        // path (#1842), so Aere does: a real mouse or key press on this document (`AereWebView.lastUserInputAt`, reset
        // at every commit).
        guard (webView as? AereWebView)?.lastUserInputAt != nil else {
            beforeUnloadSkippedWithoutInput += 1
            return completionHandler(true)
        }
        let request = pendingCloseRequest
        // (Update from the phone) Aere restarts by itself: a question would stand there until somebody comes. Leave only where
        // the person said so on the phone.
        if AereAppController.shared.isAskingPagesBeforeQuitting, let request, let answer = LeavePageGate.answersForPerson?() {
            request.askedPerson = true
            pendingCloseRequest = nil
            request.finish(answer)
            completionHandler(answer.mayGo)
            whenPageHasAnswered { [weak self] in
                guard let self, self.pendingCloseRequest == nil else { return }
                self.awaitingTryClose = false
            }
            return
        }
        if let request {
            request.askedPerson = true
            request.timeout?.cancel()
            request.revealAll()
        }
        leaveQuestionsShown += 1
        let question = leaveQuestionsShown
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: .beforeUnload, title: "Leave this page?",
                           message: "Changes you made may not be saved.") { [weak self] leave, _ in
            guard let self else { return completionHandler(leave) }
            self.finishPrompt(prompt)
            // Only a page that is gone (closed, crashed) is past asking. One whose question made room for another card (an
            // extension's "Open App?", a permission) still holds what was typed.
            let answer: LeaveAnswer = leave ? .leave : self.isClosed || prompt.wentWithItsPage ? .gone : .stay
            if leave { self.lastLeave = (question, ProcessInfo.processInfo.systemUptime) }
            if let request, self.pendingCloseRequest === request {
                self.pendingCloseRequest = nil
                request.finish(answer)
            }
            // (Decisions 2026-12-13) A quit that joined this question (reload / navigation) goes on after Leave, or when
            // the page went (the tab closed, it crashed); Stay, or another question in its place, cancels it.
            let waiters = self.leaveAnswerWaiters
            self.leaveAnswerWaiters = []
            for waiter in waiters { waiter(answer) }
            completionHandler(leave)
            // One more `webViewDidClose` comes after Leave, and after Stay too when the page hears of it later than 50 ms. It
            // is swallowed until the page is past this. A newer close request, if any, waits for its own answer.
            guard request != nil else { return }
            self.whenPageHasAnswered { [weak self] in
                guard let self, self.pendingCloseRequest == nil else { return }
                self.awaitingTryClose = false
            }
        }
        present(prompt)
    }
}

/// (Pages 2026-12-13) Closing a window or quitting: each tab that may ask is asked in turn; the first "Stay" stops it.
@MainActor
enum LeavePageGate {
    /// Aere quits for an update with nobody at the Mac (`QuietUpdate`): what a page that would ask gets for an answer. Asked for
    /// each page, since the person may be back: nil then. Itself nil: Aere doesn't quit by itself.
    static var answersForPerson: (() -> LeaveAnswer?)?

    /// Tabs whose pages may ask before they go: live (not hibernated), not the agent's own (a tab the person lent to an
    /// agent still asks), not crashed.
    static func tabsThatMayAsk(_ tabs: [WebKitTab]) -> [WebKitTab] {
        tabs.filter { !$0.isClosed && $0.webView != nil && !$0.isAgentsOwnTab && !$0.state.isCrashed }
    }

    /// Asks `tabs` one after the other; `completion(true)` when all may go.
    static func ask(_ tabs: [(tab: WebKitTab, reveal: () -> Void)], completion: @escaping @MainActor (Bool) -> Void) {
        ask(tabs, passes: \.mayGo) { completion($0.mayGo) }
    }

    /// For a deletion: `.leave` only when every page agreed. One that stays, or went some other way meanwhile, ends it, and so
    /// does `isWanted` turning false (the window that asks closed).
    static func askToDelete(_ tabs: [(tab: WebKitTab, reveal: () -> Void)], while isWanted: @escaping @MainActor () -> Bool,
                            completion: @escaping @MainActor (LeaveAnswer) -> Void) {
        ask(tabs, while: isWanted, passes: { $0 == .leave }, completion: completion)
    }

    private static func ask(_ tabs: [(tab: WebKitTab, reveal: () -> Void)], while isWanted: @escaping @MainActor () -> Bool = { true },
                            passes: @escaping @MainActor (LeaveAnswer) -> Bool, completion: @escaping @MainActor (LeaveAnswer) -> Void) {
        guard isWanted() else { return completion(.gone) }
        guard let first = tabs.first else { return completion(.leave) }
        let (tab, reveal) = first
        let rest = Array(tabs.dropFirst())
        let next: @MainActor (LeaveAnswer) -> Void = { answer in
            guard passes(answer) else { return completion(answer) }
            ask(rest, while: isWanted, passes: passes, completion: completion)
        }
        // (Decisions 2026-12-13) The tab is already asking (⌘W, reload or its window closing just before): its question
        // is brought forward and answers for this one too. Before, the quit (or window close) was cancelled silently.
        if tab.joinPendingLeaveQuestion(reveal: reveal, completion: next) { return }
        let asked = tab.requestClose(reveal: reveal, completion: next)
        // Can't happen (a waiting request is joined above); never leave the caller without an answer.
        if !asked { completion(.stay) }
    }
}
