//
//  VideoOnlyPresentation.swift
//  Aere Browser
//
//  (PiP research 2026-12-08, lessons #950–#969; docs/features/pip-zen-2026-12-08.md) Two ways to show ONLY a page's
//  video in Aere's own floating panel — never the page around it (YouTube's search suggestions, masthead, overlays).
//
//  A. `VideoOnlyPresentation` (chosen): WebKit's own video presentation. The page's video is put into picture in
//     picture the normal way (`webkitSetPresentationMode('picture-in-picture')` from the "aere" world). WebKit then
//     builds a `WebVideoViewContainer` (an NSView whose only content is a `WebAVPlayerLayer` holding the video's
//     `CALayerHost` from the GPU process) and hands it to PIP.framework's
//     `-[PIPViewController presentViewControllerAsPictureInPicture:]`. A guarded swizzle of that method (and of
//     `-dismissViewController:`) takes the container into a view of OUR panel instead of Apple's PiP window. The web
//     view never moves: nothing of the page can be drawn in the panel, and the panel's event path holds no web view.
//     Private API, every name checked at install (`responds(to:)` / `NSClassFromString` / IMP re-read); if anything
//     is missing the type reports `unavailable` and callers must fall back. Under the XCTest host a presentation
//     nobody claimed is swallowed, so no system PiP window can ever open on the owner's desktop (#241).
//
//  B. `VideoOnlyStyleSheet` (fallback): a user style sheet scoped to ONE web view (`_WKUserStyleSheet`
//     `initWithSource:forWKWebView:…`, `-[WKUserContentController _addUserStyleSheet:]`) that makes every element
//     `visibility: hidden` except the chosen video (a structural `:nth-child` path computed in the "aere" world). No
//     DOM write, no layout change; removed exactly on return. Used with the existing crop lens.
//

import AppKit
import ObjectiveC
import QuartzCore
import WebKit

// MARK: - A. WebKit's video-only layer in our panel

/// The view in the miniplayer's viewport that WebKit's video container is placed into. It never takes events (the
/// HUD above it does) and tells its owner when WebKit takes the container away (`invalidateFullscreenState`).
@MainActor
final class VideoOnlyHostView: NSView {
    var onSubviewRemoved: ((NSView) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        autoresizesSubviews = true
        identifier = NSUserInterfaceItemIdentifier("aere.miniplayerVideoOnlyHost")
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        onSubviewRemoved?(subview)
    }
}

@MainActor
final class VideoOnlyPresentation {
    enum Availability: Equatable, CustomStringConvertible {
        case available
        case unavailable(String)

        var isAvailable: Bool { self == .available }
        var description: String {
            switch self {
            case .available: return "available"
            case let .unavailable(reason): return "unavailable(\(reason))"
            }
        }
    }

    enum Failure: Error, Equatable, CustomStringConvertible {
        case unavailable(String)
        case busy
        case noWebView
        case page(String)
        case timedOut
        /// The claim was withdrawn (the miniplayer moved on) or its host view went away before WebKit presented.
        case cancelled

        var description: String {
            switch self {
            case let .unavailable(reason): return "unavailable:\(reason)"
            case .busy: return "busy"
            case .noWebView: return "no-web-view"
            case let .page(answer): return "page:\(answer)"
            case .timedOut: return "timed-out"
            case .cancelled: return "cancelled"
            }
        }
    }

    enum EndReason: String {
        /// WebKit dismissed the presentation (our exit, the page's `exitPictureInPicture()`, navigation, tab closed).
        case dismissed
        /// WebKit took the container away without a dismissal (`invalidateFullscreenState`).
        case containerRemoved
        /// `exit` found the web view already freed (its tab closed).
        case webViewGone
    }

    /// One video shown in a host view. WebKit owns the container and the PIP controller; the session only watches.
    final class Session {
        let id = UUID()
        private(set) weak var webView: WKWebView?
        private(set) weak var host: VideoOnlyHostView?
        fileprivate(set) weak var pipController: NSObject?
        fileprivate(set) var container: NSView?
        fileprivate(set) var isEnded = false
        fileprivate(set) var endReason: EndReason?
        let requestedAt: TimeInterval
        fileprivate(set) var presentedAt: TimeInterval?
        fileprivate(set) var dismissedAt: TimeInterval?
        var onEnd: ((EndReason) -> Void)?

        fileprivate init(webView: WKWebView?, host: VideoOnlyHostView) {
            self.webView = webView
            self.host = host
            requestedAt = ProcessInfo.processInfo.systemUptime
        }

        /// Seconds from the request to WebKit handing over the container.
        var presentLatency: TimeInterval? { presentedAt.map { $0 - requestedAt } }
    }

    static let shared = VideoOnlyPresentation()

    /// Under the XCTest host a presentation nobody claimed is never shown (no system PiP window on the owner's
    /// desktop, #241) unless the run opted into real PiP (`TEST_RUNNER_AERE_REAL_PIP=1`).
    static var swallowsUnclaimedPresentations = AutoPictureInPicture.defaultRecordsInsteadOfPresenting
    /// (Tests) Pretends a private name is missing, to prove the refusal path.
    static var forcedUnavailableReason: String?

    /// Presentations taken into a host for a claim, oldest first (tests and diagnostics).
    private(set) var claimedPresentations = 0
    /// Presentations nobody claimed that were swallowed (tests: must stay 0).
    private(set) var swallowedPresentations = 0
    /// Presentations nobody claimed that went on to Apple's PiP window (the app's native-PiP setting).
    private(set) var passedThroughPresentations = 0
    /// Claims WebKit presented after their deadline but before their time-out ran (still claimed, #976; tests).
    private(set) var claimsPresentedAfterDeadline = 0
    private(set) var sessions: [Session] = []
    /// Swallowed containers are kept here (never in a window) until WebKit ends them.
    private let swallowHolder = VideoOnlyHostView(frame: NSRect(x: 0, y: 0, width: 16, height: 9))
    /// Every PIP controller whose presentation we took. Its dismissal is ours too, even after the session ended
    /// (#951): AppKit never presented it, so NSViewController's own `dismissViewController:` throws
    /// "maybe this view controller was not presented?".
    private let presentedControllers = NSHashTable<NSObject>.weakObjects()

    private struct PendingClaim {
        let session: Session
        let deadline: TimeInterval
        var completion: ((Result<Session, Failure>) -> Void)?
    }
    private var pending: PendingClaim?
    /// (#966) After a claim timed out or was withdrawn, WebKit may still present the request it already got. Until
    /// this deadline such a presentation is swallowed and ended in the app too, so it can never open Apple's own PiP
    /// window: the request was ours.
    private var lateClaimDeadline: TimeInterval = 0
    private let lateClaimWebViews = NSHashTable<WKWebView>.weakObjects()
    static let lateClaimWindow: TimeInterval = 4
    /// Presentations that arrived for a withdrawn / timed-out claim and were ended at once (tests).
    private(set) var lateSwallowedPresentations = 0

    /// A claim is waiting for WebKit to present.
    var hasPendingClaim: Bool { pending != nil }

    // MARK: Install (guarded swizzle)

    private struct Hooks {
        let pipClass: AnyClass
        let originalPresent: IMP
        let ourPresent: IMP
        let originalPresentWithCompletion: IMP?
        let ourPresentWithCompletion: IMP?
        let originalDismiss: IMP
        let ourDismiss: IMP
    }
    private static var hooks: Hooks?
    private(set) static var lastInstallReport: [String] = []

    static let presentSelector = NSSelectorFromString("presentViewControllerAsPictureInPicture:")
    static let presentWithCompletionSelector = NSSelectorFromString("presentViewControllerAsPictureInPicture:completionHandler:")
    static let dismissSelector = NSSelectorFromString("dismissViewController:")
    static let pipDidCloseSelector = NSSelectorFromString("pipDidClose:")
    static let delegateSelector = NSSelectorFromString("delegate")
    static let pipFrameworkPath = "/System/Library/PrivateFrameworks/PIP.framework"

    private typealias PresentFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias PresentWithCompletionFn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?) -> Void
    private typealias DismissFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void

    static var isInstalled: Bool { hooks != nil }

    /// Every private name technique A needs, checked without changing anything (`forcedUnavailableReason` wins).
    static func availability() -> Availability {
        if let forced = forcedUnavailableReason { return .unavailable(forced) }
        return runtimeAvailability()
    }

    /// The runtime check alone (no test override).
    static func runtimeAvailability() -> Availability {
        if NSClassFromString("PIPViewController") == nil {
            // WebKit soft-links PIP.framework on first use; load it the same way (read-only, no UI).
            _ = Bundle(path: pipFrameworkPath)?.load()
        }
        guard let pip = NSClassFromString("PIPViewController") else { return .unavailable("PIPViewController") }
        guard class_getInstanceMethod(pip, presentSelector) != nil else {
            return .unavailable("-[PIPViewController presentViewControllerAsPictureInPicture:]")
        }
        guard class_getInstanceMethod(pip, dismissSelector) != nil else {
            return .unavailable("-[PIPViewController dismissViewController:]")
        }
        guard class_getInstanceMethod(pip, delegateSelector) != nil else { return .unavailable("-[PIPViewController delegate]") }
        guard let delegateClass = NSClassFromString("WebVideoPresentationInterfaceMacObjC") else {
            return .unavailable("WebVideoPresentationInterfaceMacObjC")
        }
        for name in ["pipDidClose:", "boundsDidChangeForVideoViewContainer:", "superviewDidChangeForVideoViewContainer:"] {
            guard class_getInstanceMethod(delegateClass, NSSelectorFromString(name)) != nil else {
                return .unavailable("-[WebVideoPresentationInterfaceMacObjC \(name)]")
            }
        }
        guard let container = NSClassFromString("WebVideoViewContainer"), container.isSubclass(of: NSView.self) else {
            return .unavailable("WebVideoViewContainer")
        }
        return .available
    }

    /// Installs the interception once and verifies it by reading the IMPs back. Idempotent. The interception is
    /// installed whenever the runtime allows it, even while a test forces "unavailable" (callers still get the forced
    /// answer): unclaimed presentations are then still swallowed under the test host (#954).
    @discardableResult
    static func install() -> Availability {
        if hooks != nil {
            return forcedUnavailableReason.map { .unavailable($0) } ?? .available
        }
        let available = runtimeAvailability()
        guard available.isAvailable, let pipClass = NSClassFromString("PIPViewController") else { return available }
        var report: [String] = []

        // present
        guard let presentMethod = class_getInstanceMethod(pipClass, presentSelector) else {
            return .unavailable("present method vanished")
        }
        let presentBlock: @convention(block) (AnyObject, AnyObject) -> Void = { pip, controller in
            MainActor.assumeIsolated {
                if VideoOnlyPresentation.shared.handlePresent(pip: pip, controller: controller) { return }
                guard let original = VideoOnlyPresentation.hooks?.originalPresent else { return }
                unsafeBitCast(original, to: PresentFn.self)(pip, VideoOnlyPresentation.presentSelector, controller)
            }
        }
        let ourPresent = imp_implementationWithBlock(presentBlock)
        let originalPresent = method_setImplementation(presentMethod, ourPresent)
        report.append("present: replaced")

        // present + completion (WebKit doesn't call it today; intercepted so nothing can reach Apple's window)
        var originalPresentWithCompletion: IMP?
        var ourPresentWithCompletion: IMP?
        if let method = class_getInstanceMethod(pipClass, presentWithCompletionSelector) {
            let block: @convention(block) (AnyObject, AnyObject, AnyObject?) -> Void = { pip, controller, completion in
                MainActor.assumeIsolated {
                    if VideoOnlyPresentation.shared.handlePresent(pip: pip, controller: controller) { return }
                    guard let original = VideoOnlyPresentation.hooks?.originalPresentWithCompletion else { return }
                    unsafeBitCast(original, to: PresentWithCompletionFn.self)(
                        pip, VideoOnlyPresentation.presentWithCompletionSelector, controller, completion)
                }
            }
            let ours = imp_implementationWithBlock(block)
            ourPresentWithCompletion = ours
            originalPresentWithCompletion = method_setImplementation(method, ours)
            report.append("presentWithCompletion: replaced")
        }

        // dismiss: inherited from NSViewController on macOS 27.3 — add an override on PIPViewController only, so
        // every other view controller keeps NSViewController's own.
        guard let inherited = class_getInstanceMethod(pipClass, dismissSelector) else {
            method_setImplementation(presentMethod, originalPresent)
            return .unavailable("dismiss method vanished")
        }
        let originalDismiss = method_getImplementation(inherited)
        let dismissBlock: @convention(block) (AnyObject, AnyObject) -> Void = { pip, controller in
            MainActor.assumeIsolated {
                if VideoOnlyPresentation.shared.handleDismiss(pip: pip, controller: controller) { return }
                guard let original = VideoOnlyPresentation.hooks?.originalDismiss else { return }
                unsafeBitCast(original, to: DismissFn.self)(pip, VideoOnlyPresentation.dismissSelector, controller)
            }
        }
        let ourDismiss = imp_implementationWithBlock(dismissBlock)
        if Self.classDefinesOwn(pipClass, dismissSelector) {
            _ = method_setImplementation(inherited, ourDismiss)
            report.append("dismiss: replaced own")
        } else {
            let added = class_addMethod(pipClass, dismissSelector, ourDismiss, method_getTypeEncoding(inherited))
            report.append("dismiss: added override \(added)")
        }

        hooks = Hooks(pipClass: pipClass, originalPresent: originalPresent, ourPresent: ourPresent,
                      originalPresentWithCompletion: originalPresentWithCompletion,
                      ourPresentWithCompletion: ourPresentWithCompletion,
                      originalDismiss: originalDismiss, ourDismiss: ourDismiss)
        lastInstallReport = report
        // Verify: the methods the runtime will dispatch to are ours.
        guard verifyInstalled() else {
            uninstall()
            return .unavailable("swizzle could not be verified")
        }
        return forcedUnavailableReason.map { .unavailable($0) } ?? .available
    }

    /// The runtime dispatches `present` / `dismiss` on PIPViewController to our blocks.
    static func verifyInstalled() -> Bool {
        guard let hooks else { return false }
        let present = class_getMethodImplementation(hooks.pipClass, presentSelector)
        let dismiss = class_getMethodImplementation(hooks.pipClass, dismissSelector)
        var ok = present == hooks.ourPresent && dismiss == hooks.ourDismiss
        if let ours = hooks.ourPresentWithCompletion {
            ok = ok && class_getMethodImplementation(hooks.pipClass, presentWithCompletionSelector) == ours
        }
        return ok
    }

    /// Puts the original implementations back (tests; only with no live session).
    static func uninstall() {
        guard let hooks, shared.sessions.allSatisfy(\.isEnded) else { return }
        if let method = class_getInstanceMethod(hooks.pipClass, presentSelector) {
            method_setImplementation(method, hooks.originalPresent)
        }
        if let original = hooks.originalPresentWithCompletion,
           let method = class_getInstanceMethod(hooks.pipClass, presentWithCompletionSelector) {
            method_setImplementation(method, original)
        }
        // The added override stays (a method can't be removed); it dispatches to NSViewController's own again.
        if let method = class_getInstanceMethod(hooks.pipClass, dismissSelector) {
            method_setImplementation(method, hooks.originalDismiss)
        }
        Self.hooks = nil
    }

    private static func classDefinesOwn(_ cls: AnyClass, _ selector: Selector) -> Bool {
        var count: UInt32 = 0
        guard let list = class_copyMethodList(cls, &count) else { return false }
        defer { free(list) }
        return (0..<Int(count)).contains { method_getName(list[$0]) == selector }
    }

    // MARK: Enter / exit

    /// Puts the page's chosen video into WebKit's picture-in-picture presentation and takes WebKit's video container
    /// into `host`. Refuses (never touching the page) when the interception isn't installed and verified.
    func enter(webView: WKWebView, host: VideoOnlyHostView, timeout: TimeInterval = 4,
               completion: @escaping (Result<Session, Failure>) -> Void) {
        let available = Self.install()
        guard available.isAvailable, Self.verifyInstalled() else {
            if case let .unavailable(reason) = available { completion(.failure(.unavailable(reason))) }
            else { completion(.failure(.unavailable("not verified"))) }
            return
        }
        guard pending == nil else {
            completion(.failure(.busy))
            return
        }
        let session = Session(webView: webView, host: host)
        host.onSubviewRemoved = { [weak self, weak session] subview in
            guard let self, let session, subview === session.container, !session.isEnded else { return }
            self.end(session, reason: .containerRemoved)
        }
        pending = PendingClaim(session: session, deadline: ProcessInfo.processInfo.systemUptime + timeout,
                               completion: completion)
        webView.callAsyncJavaScript(Self.enterScript, arguments: [:], in: nil, in: AerePageScript.world) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self else { return }
                let answer = (try? result.get()) as? String ?? "error:none"
                guard answer != "requested" else { return }
                // WebKit may already have presented (a page answering late): only fail a claim that is still open.
                if let claim = self.pending, claim.session === session {
                    self.pending = nil
                    claim.completion?(.failure(.page(answer)))
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak webView] in
            guard let self, let claim = self.pending, claim.session === session else { return }
            self.pending = nil
            self.expectLatePresentation(from: webView)
            claim.completion?(.failure(.timedOut))
            // A presentation already under way is swallowed when it arrives (`expectLatePresentation`); ask WebKit
            // to end whatever it started.
            webView?.closeAllMediaPresentations { }
        }
    }

    /// Withdraws a claim that hasn't been presented yet (the miniplayer moved on). A presentation WebKit still makes
    /// for it is swallowed and ended, never shown anywhere.
    func cancelPendingClaim() {
        guard let claim = pending else { return }
        pending = nil
        expectLatePresentation(from: claim.session.webView)
        claim.completion?(.failure(.cancelled))
    }

    private func expectLatePresentation(from webView: WKWebView?) {
        lateClaimDeadline = ProcessInfo.processInfo.systemUptime + Self.lateClaimWindow
        if let webView { lateClaimWebViews.add(webView) }
    }

    /// Asks WebKit to return the video inline. The session ends when WebKit dismisses the container.
    func exit(_ session: Session) {
        guard !session.isEnded else { return }
        guard let webView = session.webView else {
            // The web view is gone (tab closed): WebKit tears its presentation down with the page; take ours down now.
            end(session, reason: .webViewGone)
            return
        }
        webView.callAsyncJavaScript(Self.exitScript, arguments: [:], in: nil, in: AerePageScript.world) { _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak session, weak webView] in
            guard let session, !session.isEnded else { return }
            webView?.closeAllMediaPresentations { }
        }
    }

    /// WebKit asked PIP.framework to show `controller.view` (its `WebVideoViewContainer`).
    fileprivate func handlePresent(pip: AnyObject, controller: AnyObject) -> Bool {
        guard let controller = controller as? NSViewController else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let session: Session
        let host: VideoOnlyHostView
        // (#976) A claim is open until its time-out has actually run, not until its deadline: a presentation that
        // arrives after the deadline but before the time-out's turn (a busy main thread) is still ours. Checking the
        // deadline here let it fall through as "unclaimed": swallowed under tests, Apple's PiP window in the app.
        if let claim = pending {
            pending = nil
            if now > claim.deadline { claimsPresentedAfterDeadline += 1 }
            if let claimHost = claim.session.host {
                session = claim.session
                host = claimHost
                claimedPresentations += 1
                session.presentedAt = now
                hostContainer(controller.view, pip: pip, in: host, session: session)
                claim.completion?(.success(session))
                return true
            }
            // Our host went away before WebKit answered: still ours, never Apple's window.
            expectLatePresentation(from: claim.session.webView)
            claim.completion?(.failure(.cancelled))
        }
        if now <= lateClaimDeadline {
            lateSwallowedPresentations += 1
            session = Session(webView: nil, host: swallowHolder)
            session.presentedAt = now
            hostContainer(controller.view, pip: pip, in: swallowHolder, session: session)
            for webView in lateClaimWebViews.allObjects {
                webView.closeAllMediaPresentations { }
            }
            return true
        }
        guard Self.swallowsUnclaimedPresentations else {
            passedThroughPresentations += 1
            return false
        }
        swallowedPresentations += 1
        session = Session(webView: nil, host: swallowHolder)
        host = swallowHolder
        session.presentedAt = now
        hostContainer(controller.view, pip: pip, in: host, session: session)
        return true
    }

    private func hostContainer(_ container: NSView, pip: AnyObject, in host: VideoOnlyHostView, session: Session) {
        session.pipController = pip as? NSObject
        if let pipObject = pip as? NSObject { presentedControllers.add(pipObject) }
        session.container = container
        sessions.removeAll { $0.isEnded }
        sessions.append(session)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.addSubview(container)
        container.frame = host.bounds
        container.autoresizingMask = [.width, .height]
        CATransaction.commit()
        // WebKit marks the presentation entered on the container's first resize after `present` returns (it sets
        // its state to "entering" right after the call): resize once, in the next turn, with no size change.
        DispatchQueue.main.async { [weak container, weak host] in
            guard let container, let host, container.superview === host else { return }
            container.resize(withOldSuperviewSize: host.bounds.size)
        }
    }

    /// WebKit asked PIP.framework to dismiss: leave the container to WebKit and tell its delegate the window closed
    /// (next turn: WebKit sets its "exiting" state right after this call returns).
    fileprivate func handleDismiss(pip: AnyObject, controller: AnyObject) -> Bool {
        guard let pipObject = pip as? NSObject, presentedControllers.contains(pipObject) else { return false }
        if let session = sessions.last(where: { $0.pipController === pip && !$0.isEnded }) {
            session.dismissedAt = ProcessInfo.processInfo.systemUptime
            end(session, reason: .dismissed)
        }
        DispatchQueue.main.async {
            guard let pipObject = pip as? NSObject, pipObject.responds(to: Self.delegateSelector),
                  let delegate = pipObject.perform(Self.delegateSelector)?.takeUnretainedValue() as? NSObject,
                  delegate.responds(to: Self.pipDidCloseSelector) else { return }
            delegate.perform(Self.pipDidCloseSelector, with: pipObject)
        }
        return true
    }

    private func end(_ session: Session, reason: EndReason) {
        guard !session.isEnded else { return }
        session.isEnded = true
        session.endReason = reason
        if let container = session.container, container.superview === session.host {
            session.host?.onSubviewRemoved = nil
            container.removeFromSuperview()
        }
        session.container = nil
        // The host went away first (panel closed, host view freed): WebKit still thinks the video is in picture in
        // picture. Ask it to come back inline; a no-op when WebKit itself ended the presentation.
        if reason == .containerRemoved {
            session.webView?.closeAllMediaPresentations { }
        }
        session.onEnd?(reason)
    }

    // MARK: Page scripts ("aere" world; nothing is written to the page)

    /// Chooses the video as the miniplayer does (the probe's remembered element, else the audible / playing one) and
    /// asks WebKit for picture in picture. Answers "requested", "no-video", "unsupported" or "error:<name>".
    static let enterScript = """
    return (() => {
      const media = Array.from(document.querySelectorAll('video'));
      const s = window.__aereMiniplayer;
      const remembered = s && s.ref ? s.ref.deref() : null;
      const v = (remembered && remembered.isConnected ? remembered : null)
        || media.find((m) => !m.paused && !m.muted && !m.disablePictureInPicture)
        || media.find((m) => !m.paused && !m.disablePictureInPicture) || media[0] || null;
      if (!v) { return 'no-video'; }
      if (typeof v.webkitSetPresentationMode !== 'function') { return 'unsupported'; }
      try { v.webkitSetPresentationMode('picture-in-picture'); return 'requested'; }
      catch (e) { return 'error:' + (e && e.name ? e.name : String(e)); }
    })();
    """

    static let exitScript = """
    return (() => {
      const v = document.pictureInPictureElement
        || Array.from(document.querySelectorAll('video')).find((m) => m.webkitPresentationMode === 'picture-in-picture');
      if (!v) { return 'none'; }
      try { v.webkitSetPresentationMode('inline'); return 'requested'; }
      catch (e) { return 'error:' + (e && e.name ? e.name : String(e)); }
    })();
    """
}

// MARK: - B. Fallback: a user style sheet that hides everything but the video

@MainActor
final class VideoOnlyStyleSheet {
    static let styleSheetClassName = "_WKUserStyleSheet"
    static let scopedInitSelector = NSSelectorFromString(
        "initWithSource:forWKWebView:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:baseURL:level:contentWorld:")
    static let addSelector = NSSelectorFromString("_addUserStyleSheet:")
    static let removeSelector = NSSelectorFromString("_removeUserStyleSheet:")

    private let sheet: NSObject
    private weak var controller: WKUserContentController?
    let selector: String
    private(set) var isRemoved = false

    private init(sheet: NSObject, controller: WKUserContentController, selector: String) {
        self.sheet = sheet
        self.controller = controller
        self.selector = selector
    }

    static func availability() -> VideoOnlyPresentation.Availability {
        guard let cls = NSClassFromString(styleSheetClassName) else { return .unavailable(styleSheetClassName) }
        guard class_getInstanceMethod(cls, scopedInitSelector) != nil else { return .unavailable("scoped init") }
        guard class_getClassMethod(cls, NSSelectorFromString("alloc")) != nil else { return .unavailable("alloc") }
        let probe = WKUserContentController()
        guard probe.responds(to: addSelector), probe.responds(to: removeSelector) else {
            return .unavailable("_addUserStyleSheet: / _removeUserStyleSheet:")
        }
        return .available
    }

    /// Only selectors this file builds: `:root` and `> *:nth-child(N)` steps ending in `video:nth-child(N)`.
    static func isSafeSelector(_ selector: String) -> Bool {
        guard selector.hasPrefix(":root"), selector.count < 4000 else { return false }
        return selector.unicodeScalars.allSatisfy { CharacterSet(charactersIn: ":rootnh-cild()*>video 0123456789").contains($0) }
    }

    /// Everything hidden (no layout change: `visibility`, never `display`), the video visible, a black canvas.
    static func css(forVideoSelector selector: String) -> String {
        """
        :root, :root * { visibility: hidden !important; }
        :root { background: #000 !important; }
        \(selector) { visibility: visible !important; }
        """
    }

    /// Adds the sheet to `webView`'s content controller, scoped to that web view only.
    static func apply(selector: String, to webView: WKWebView) -> VideoOnlyStyleSheet? {
        guard availability().isAvailable, isSafeSelector(selector),
              let cls = NSClassFromString(styleSheetClassName) else { return nil }
        let allocSelector = NSSelectorFromString("alloc")
        guard let allocMethod = class_getClassMethod(cls, allocSelector) else { return nil }
        typealias AllocFn = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
        typealias InitFn = @convention(c) (UnsafeMutableRawPointer, Selector, NSString, WKWebView?, Bool, NSArray?,
                                           NSArray?, NSURL?, Int, WKContentWorld?) -> UnsafeMutableRawPointer?
        guard let raw = unsafeBitCast(method_getImplementation(allocMethod), to: AllocFn.self)(cls, allocSelector),
              let initIMP = class_getMethodImplementation(cls, scopedInitSelector) else { return nil }
        // alloc returns +1 and init consumes it and returns +1: raw pointers keep ARC out of it.
        guard let initialised = unsafeBitCast(initIMP, to: InitFn.self)(
            raw, scopedInitSelector, css(forVideoSelector: selector) as NSString, webView, true, nil, nil, nil,
            0 /* _WKUserStyleUserLevel */, AerePageScript.world) else { return nil }
        let sheet = Unmanaged<NSObject>.fromOpaque(initialised).takeRetainedValue()
        let controller = webView.configuration.userContentController
        controller.perform(addSelector, with: sheet)
        return VideoOnlyStyleSheet(sheet: sheet, controller: controller, selector: selector)
    }

    func remove() {
        guard !isRemoved else { return }
        isRemoved = true
        controller?.perform(Self.removeSelector, with: sheet)
    }

    /// The chosen video's structural path, computed in the "aere" world (read-only). Answers
    /// `{ status: 'ok', selector }`, `{ status: 'no-video' }` or `{ status: 'shadow' }` (a video inside a shadow
    /// root can't be reached by a document style sheet).
    static let selectorScript = """
    return (() => {
      const media = Array.from(document.querySelectorAll('video'));
      const s = window.__aereMiniplayer;
      const remembered = s && s.ref ? s.ref.deref() : null;
      const v = (remembered && remembered.isConnected ? remembered : null)
        || media.find((m) => !m.paused && !m.muted) || media.find((m) => !m.paused) || media[0] || null;
      if (!v) { return { status: 'no-video' }; }
      if (v.getRootNode() !== document) { return { status: 'shadow' }; }
      const steps = [];
      let el = v;
      while (el && el !== document.documentElement) {
        const parent = el.parentElement;
        if (!parent) { return { status: 'detached' }; }
        const index = Array.prototype.indexOf.call(parent.children, el) + 1;
        steps.unshift((el === v ? 'video' : '*') + ':nth-child(' + index + ')');
        el = parent;
      }
      return { status: 'ok', selector: ':root > ' + steps.join(' > ') };
    })();
    """
}
