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
//    page may go. A page that doesn't answer in `closeAnswerTimeout` (hung) doesn't keep its tab.
//  • Closing a window and quitting ask each live tab in turn (`LeavePageGate`), showing the tab that asks.
//  • An agent-controlled tab never asks (it leaves, as it always did); "Block Dialogs" on the page leaves too.
//  Both selectors are looked up at run time; a WebKit without them closes and navigates as before.
//

import AppKit
import ObjectiveC
import WebKit

/// One "may this tab close?" question waiting for the page.
@MainActor
final class TabCloseRequest {
    fileprivate var completion: ((Bool) -> Void)?
    fileprivate let reveal: (() -> Void)?
    fileprivate var timeout: Task<Void, Never>?
    fileprivate(set) var askedPerson = false

    fileprivate init(reveal: (() -> Void)?, completion: @escaping (Bool) -> Void) {
        self.reveal = reveal
        self.completion = completion
    }

    /// The tab closed some other way: it may go (whoever waits moves on).
    func drop() { finish(true) }

    fileprivate func finish(_ allowed: Bool) {
        timeout?.cancel()
        timeout = nil
        let completion = completion
        self.completion = nil
        completion?(allowed)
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

    /// The person asked to close this tab (⌘W, the row's ×, Close Tab, closing the window, quitting). `completion(true)`
    /// when it may close: at once without a handler or a page, else after the page (and maybe the person) answered.
    /// `reveal` brings the tab on screen before its question shows. A second request while one waits is ignored (false,
    /// and `completion` is never called).
    @discardableResult
    func requestClose(reveal: (() -> Void)? = nil, completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard !isClosed, let webView, !isAgentControlled, !state.isCrashed else {
            completion(true)
            return true
        }
        guard pendingCloseRequest == nil else { return false }
        guard let closesNow = Self.tryClose(webView), !closesNow else {
            completion(true)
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
            request.finish(true)
        }
        return true
    }

    /// WebKit's `webViewDidClose` after `_tryClose`: the page agreed. True when it was ours (nothing else to do).
    func closeRequestDidSucceed() -> Bool {
        guard awaitingTryClose else { return false }
        awaitingTryClose = false
        if let request = pendingCloseRequest {
            pendingCloseRequest = nil
            request.finish(true)
        }
        return true
    }

    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func aereWebView(_ webView: WKWebView, runBeforeUnloadConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        beforeUnloadAsks += 1
        // (M18) An agent's tab leaves, as it always did; a page whose dialogs the person blocked can't ask either.
        guard !isClosed, !isAgentControlled, !dialogsBlocked else { return completionHandler(true) }
        // Only a page the person pressed or typed in may hold them back. WebKit doesn't check this on the `_tryClose`
        // path (#1842), so Aere does: a real mouse or key press on this document (`AereWebView.lastUserInputAt`, reset
        // at every commit).
        guard (webView as? AereWebView)?.lastUserInputAt != nil else {
            beforeUnloadSkippedWithoutInput += 1
            return completionHandler(true)
        }
        let request = pendingCloseRequest
        if let request {
            request.askedPerson = true
            request.timeout?.cancel()
            request.reveal?()
        }
        var prompt: TabPrompt!
        prompt = TabPrompt(kind: .beforeUnload, title: "Leave this page?",
                           message: "Changes you made may not be saved.") { [weak self] leave, _ in
            guard let self else { return completionHandler(leave) }
            self.finishPrompt(prompt)
            if let request, self.pendingCloseRequest === request {
                self.pendingCloseRequest = nil
                // No more `webViewDidClose` after Stay; after Leave it still comes and is swallowed (`awaitingTryClose`).
                if !leave { self.awaitingTryClose = false }
                request.finish(leave || self.isClosed)
            }
            completionHandler(leave)
        }
        present(prompt)
    }
}

/// (Pages 2026-12-13) Closing a window or quitting: each tab that may ask is asked in turn; the first "Stay" stops it.
@MainActor
enum LeavePageGate {
    /// Tabs whose pages may ask before they go: live (not hibernated), not an agent's, not crashed.
    static func tabsThatMayAsk(_ tabs: [WebKitTab]) -> [WebKitTab] {
        tabs.filter { !$0.isClosed && $0.webView != nil && !$0.isAgentControlled && !$0.state.isCrashed }
    }

    /// Asks `tabs` one after the other; `completion(true)` when all may go.
    static func ask(_ tabs: [(tab: WebKitTab, reveal: () -> Void)], completion: @escaping @MainActor (Bool) -> Void) {
        guard let first = tabs.first else { return completion(true) }
        let (tab, reveal) = first
        let rest = Array(tabs.dropFirst())
        let asked = tab.requestClose(reveal: reveal) { allowed in
            guard allowed else { return completion(false) }
            ask(rest, completion: completion)
        }
        // The tab is already asking (⌘W just before): that question is on screen; the window stays until it is answered.
        if !asked { completion(false) }
    }
}
