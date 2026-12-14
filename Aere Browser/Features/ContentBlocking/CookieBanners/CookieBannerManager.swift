//
//  CookieBannerManager.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) Rejects cookie banners of the common consent platforms, never accepts one.
//
//  • The handlers are a fixed in-app script (`CookieBannerScript`, one handler per platform, nothing downloaded),
//    injected as a user script into every frame of every web view, in the isolated "aere" content world only.
//  • The script finds a banner by that platform's own markers, then asks this manager (script message handler
//    "aereCookies", answered through WKScriptMessageHandlerWithReply) whether it may act: the answer is read now from
//    the site's switch in Site Settings, else the global "Reject cookie banners" switch (incognito behaves the same;
//    rejecting is protective). So a switch change applies to the next banner, with no script rebuild.
//  • It reports what it did ("rejected" or "hidden") and this manager keeps the latest result per tab, reset when the
//    tab commits a new main-frame page (same rule as `BlockedContentCounter`). The Content Blocking card shows it.
//  • Every message is untrusted page input: strict shapes, the platform name must be one of `known`, the outcome one
//    of the two, and nothing the page says changes what the script may click (that is all in the fixed script).
//

import Foundation
import WebKit

@MainActor
final class CookieBannerManager {
    enum Outcome: String, Sendable {
        /// The platform's own reject / "necessary only" / "save my choices (all off)" path was followed.
        case rejected
        /// No reject path was found for an identified platform, so only its container was hidden.
        case hidden
    }

    struct Result: Equatable {
        var cmp: String
        var outcome: Outcome
    }

    /// The platforms the script has handlers for (the names it reports).
    nonisolated static let known: Set<String> = [
        "OneTrust", "Cookiebot", "Didomi", "Quantcast", "TrustArc", "Sourcepoint", "Usercentrics",
        "Funding Choices", "Osano", "Complianz", "CookieYes", "Iubenda",
    ]

    static let messageHandlerName = "aereCookies"

    private let router = CookieBannerRouter()
    private let installedControllers = NSHashTable<WKUserContentController>.weakObjects()
    /// The latest result per tab for the page it shows; one per platform.
    private var results: [UUID: [Result]] = [:]
    private var observers: [UUID: () -> Void] = [:]
    /// Banners handled since launch (a test / diagnostics number, never reset).
    private(set) var totalRejected = 0
    private(set) var totalHidden = 0
    /// Every button the script pressed (platform, its visible text), for tests.
    private(set) var pressLog: [(cmp: String, label: String)] = []
    /// Candidates the script refused to press and why (diagnostics, tests).
    private(set) var skipLog: [(cmp: String, label: String, why: String)] = []
    /// Answers given to the page's "may I act" question (tests), the latest 100–200. `seq` counts every answer since
    /// launch (it never resets and the trimming never changes it): a test takes `permitSequence` before its action and
    /// looks for an answer with a higher `seq`, which the trimming can't shift.
    private(set) var permitAnswers: [(seq: Int, tabID: UUID, cmp: String, allowed: Bool)] = []
    /// The `seq` of the latest permit answer (0 before the first).
    private(set) var permitSequence = 0

    init() { router.manager = self }

    // MARK: Installation

    /// Adds the reply handler to `controller` once (it survives `removeAllUserScripts`).
    func install(in controller: WKUserContentController) {
        guard !installedControllers.contains(controller) else { return }
        installedControllers.add(controller)
        controller.addScriptMessageHandler(router, contentWorld: AerePageScript.world, name: Self.messageHandlerName)
    }

    /// The user script, for every web view's rebuild.
    static func userScript() -> WKUserScript {
        // `testTimeScale` is only ever set under the XCTest host; unset, this is the fixed script byte for byte.
        let source = testTimeScale.flatMap { CookieBannerScript.testSource(timeScale: $0) } ?? CookieBannerScript.source
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                            in: AerePageScript.world)
    }

    // MARK: Tests (XCTest host only)

    /// (Test speed 2026-12-14) Scales the script's schedule (slots, limits, the hide grace, Sourcepoint's frame wait)
    /// and adds the "testSchedule" start / end messages, for pages loaded after it is set (user scripts are rebuilt
    /// on every navigation). Nil: the fixed script. Ignored anywhere but the XCTest host (same rule as
    /// `HTTPSUpgradePolicy.setTestFallbackTimeout`); tests reset it in their tearDown.
    private(set) static var testTimeScale: Double?

    private static var allowsTestHooks: Bool { AereBuildIdentity.current.isDev && AereLaunchOptions.current.isXCTestHost }

    static func setTestTimeScale(_ scale: Double?) {
        guard allowsTestHooks else { return }
        testTimeScale = scale.map { min(max($0, 0.01), 1) }
        // A target of `testSource`'s exact-text edits no longer in `source` would make `userScript()` fall back to the
        // production script without the end messages: every schedule wait would then time out with a misleading
        // message. Say so loudly here (the waiters also fail with this text: `testScheduleMismatch`).
        if let message = testScheduleMismatch {
            NSLog("%@", "AERE TEST HOOK ERROR: \(message)")
        }
    }

    /// Non-nil (the failure text) when a scale is set but `CookieBannerScript.testSource(timeScale:)` can't build the
    /// test script, so pages get the production script and no "testSchedule" messages.
    static var testScheduleMismatch: String? {
        guard let scale = testTimeScale, CookieBannerScript.testSource(timeScale: scale) == nil else { return nil }
        return "cookie-banner test schedule replacements no longer match the script "
            + "(CookieBannerScript.testSource(timeScale: \(scale)) is nil; update its targets and constants)"
    }

    /// One frame's run loop started (`ended` false) or stopped (`ended` true), in tab `tabID`. Only recorded while
    /// `testTimeScale` is set.
    struct TestScheduleEvent: Equatable {
        var tabID: UUID
        var frame: String
        var isTop: Bool
        var ended: Bool
    }

    private(set) var testScheduleEvents: [TestScheduleEvent] = []

    private func noteTestSchedule(_ body: [String: Any], from webView: AereWebView) {
        guard Self.testTimeScale != nil, let tab = webView.tab, let frame = body["frame"] as? String,
              let isTop = body["top"] as? Bool, let ended = body["ended"] as? Bool,
              testScheduleEvents.count < 20_000 else { return }
        testScheduleEvents.append(TestScheduleEvent(tabID: tab.id, frame: String(frame.prefix(32)), isTop: isTop, ended: ended))
    }

    // MARK: Observers

    func addObserver(_ observer: @escaping () -> Void) -> UUID {
        let token = UUID()
        observers[token] = observer
        return token
    }

    func removeObserver(_ token: UUID?) { if let token { observers[token] = nil } }
    private func notify() { for observer in observers.values { observer() } }

    // MARK: Messages

    /// Answers one message of the page script. `webView` is the one that sent it (the page the site key comes from).
    func handle(_ body: [String: Any], from webView: AereWebView) -> [String: Any]? {
        if Self.testTimeScale != nil, body["kind"] as? String == "testSchedule" {
            noteTestSchedule(body, from: webView)
            return nil
        }
        guard let tab = webView.tab, let kind = body["kind"] as? String,
              let cmp = body["cmp"] as? String, Self.known.contains(cmp) else { return nil }
        switch kind {
        case "permit":
            let allowed = isAllowed(in: tab, url: webView.url ?? tab.state.url)
            permitSequence += 1
            permitAnswers.append((permitSequence, tab.id, cmp, allowed))
            if permitAnswers.count > 200 { permitAnswers.removeFirst(100) }
            return ["allow": allowed]
        case "status":
            return ["handled": results[tab.id]?.contains { $0.cmp == cmp } ?? false]
        case "pressed":
            let label = String((body["label"] as? String ?? "").prefix(80))
            pressLog.append((cmp, label))
            if pressLog.count > 400 { pressLog.removeFirst(200) }
            return nil
        case "skipped":
            let label = String((body["label"] as? String ?? "").prefix(60))
            let why = String((body["why"] as? String ?? "").prefix(20))
            skipLog.append((cmp, label, why))
            if skipLog.count > 200 { skipLog.removeFirst(100) }
            return nil
        case "handled":
            guard let raw = body["outcome"] as? String, let outcome = Outcome(rawValue: raw),
                  isAllowed(in: tab, url: webView.url ?? tab.state.url) else { return nil }
            record(Result(cmp: cmp, outcome: outcome), for: tab)
            return nil
        default:
            return nil
        }
    }

    /// The site's answer, else the global switch (the Site Settings card writes the site's).
    func isAllowed(in tab: WebKitTab, url: URL?) -> Bool {
        guard let settings = PrivacySiteSettings.current else { return AereSettings.shared.cookieBannerRejectionEnabled }
        return settings.effectiveFlag(.cookieBanners, profile: tab.profile, url: url)
    }

    // MARK: Results

    private func record(_ result: Result, for tab: WebKitTab) {
        prune()
        knownTabs[tab.id] = WeakTab(tab: tab)
        var list = results[tab.id] ?? []
        guard !list.contains(where: { $0.cmp == result.cmp }), list.count < 8 else { return }
        list.append(result)
        results[tab.id] = list
        switch result.outcome {
        case .rejected: totalRejected += 1
        case .hidden: totalHidden += 1
        }
        notify()
    }

    /// The main frame committed a new page: its banners start at none.
    func pageDidCommit(tab: WebKitTab) {
        guard results.removeValue(forKey: tab.id) != nil else { return }
        notify()
    }

    private var knownTabs: [UUID: WeakTab] = [:]
    private struct WeakTab { weak var tab: WebKitTab? }

    private func prune() {
        guard results.count > 16 else { return }
        results = results.filter { !(knownTabs[$0.key]?.tab?.isClosed ?? false) }
    }

    /// What was handled on the page the tab shows (empty when nothing).
    func results(for tabID: UUID) -> [Result] { results[tabID] ?? [] }

    /// The line the Content Blocking card shows (and its accessibility value).
    func summary(for tabID: UUID) -> String {
        let list = results(for: tabID)
        guard let first = list.first else { return "No cookie banner handled on this page." }
        let verb = first.outcome == .rejected ? "rejected" : "hidden"
        let names = list.map(\.cmp).joined(separator: ", ")
        return "Cookie banner \(verb) (\(names))"
    }
}

/// The "aereCookies" handler: stateless apart from a weak manager, because WKUserContentController holds its
/// handlers strongly.
final class CookieBannerRouter: NSObject, WKScriptMessageHandlerWithReply {
    weak var manager: CookieBannerManager?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        guard let manager, let webView = message.webView as? AereWebView, let body = message.body as? [String: Any] else {
            replyHandler(nil, nil)
            return
        }
        replyHandler(manager.handle(body, from: webView), nil)
    }
}
