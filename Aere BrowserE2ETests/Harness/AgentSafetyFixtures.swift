@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2) Test doubles for agent sessions: a driver that does real things on the real web view, and a safety
/// checker that records what sessions ask of it and refuses what a test tells it to.

/// A driver that drives the real page through `evaluateJavaScript` (wrapped in `deliveringAgentInput`, as the real
/// one wraps its events) and records every call.
@MainActor
final class FakeAgentDriver: AgentDriving {
    private(set) var attached: [AgentTabID] = []
    private(set) var detached: [AgentTabID] = []
    private(set) var calls: [String] = []
    /// Tools that wait (cancellably) this long before answering: for stop / take over tests.
    var holdsSeconds: TimeInterval = 0
    /// Calls that ran to the end (a held call that was cancelled doesn't count).
    private(set) var completedCalls: [String] = []
    var attachError: AgentError?
    /// Refs described from the real DOM (`target`) and the texts typed (never written anywhere by safety).
    private(set) var describeCalls: [AgentRef] = []
    /// The `allowedFrameOrigins` of every `read`, in order.
    private(set) var readAllowedOrigins: [Set<String>?] = []
    /// (Integration) The same for `find`, `batch` and `setFrameFilter` (sessions call it before each action).
    private(set) var findAllowedOrigins: [Set<String>?] = []
    private(set) var batchAllowedOrigins: [Set<String>?] = []
    private(set) var actionFrameFilters: [Set<String>?] = []

    func setFrameFilter(_ allowedFrameOrigins: Set<String>?, for tab: AgentTabID) async throws {
        actionFrameFilters.append(allowedFrameOrigins)
    }
    /// A driver that can't describe refs yet (Core's default `target`): sessions fail closed.
    var unsupportedTargets = false
    /// Set by Agents/Sessions (`AgentSafety.wireDriver`): the upload folders granted per tab.
    var uploadFolders: (@MainActor (AgentTabID) -> [URL])?
    private(set) var typedTexts: [String] = []
    /// A test sets this to decide a ref's target itself (other refs are read from the DOM).
    var describeOverrides: [AgentRef: AgentTargetInfo] = [:]

    private func webView(_ tab: AgentTabID) throws -> WKWebView {
        guard let tab = AgentTabLookup.tab(tab), let webView = tab.webView else {
            throw AgentError(code: .noSuchTab, message: "no tab", nextStep: nil)
        }
        return webView
    }

    private func record(_ name: String) async throws {
        calls.append(name)
        if holdsSeconds > 0 { try await Task.sleep(for: .seconds(holdsSeconds)) }
        completedCalls.append(name)
    }

    private func reply(_ effect: String) -> AgentActionReply {
        AgentActionReply(effect: effect, diff: nil, revision: 1, elapsedMilliseconds: 1)
    }

    private func evaluate(_ script: String, in webView: WKWebView) async throws -> Any? {
        // A script's own click() makes no NSEvent, so nothing here can count as the user's input.
        try await webView.evaluateJavaScript(script)
    }

    /// A ref the page doesn't have is an error here too, as with the real driver: the test then fails at its cause.
    private func clickElement(_ ref: AgentRef, in tab: AgentTabID) async throws {
        let script = """
        (function () {
          var el = document.querySelector('[data-ref="\(ref.rawValue)"]');
          if (!el) { return false; }
          el.click();
          return true;
        })()
        """
        guard try await evaluate(script, in: webView(tab)) as? Bool == true else {
            throw AgentError(code: .staleRef, message: "No such ref \(ref) to click.", nextStep: nil)
        }
    }

    func attach(_ tab: AgentTabID) async throws {
        if let attachError { throw attachError }
        attached.append(tab)
    }

    func detach(_ tab: AgentTabID) async { detached.append(tab) }

    func read(_ tab: AgentTabID, mode: AgentSnapshotMode, ref: AgentRef?, allowedFrameOrigins: Set<String>?) async throws
        -> AgentSnapshot {
        readAllowedOrigins.append(allowedFrameOrigins)
        try await record("read")
        let page = try await evaluate("document.title + '|' + document.body.innerText", in: webView(tab)) as? String ?? ""
        return AgentSnapshot(text: page, revision: 1, mode: mode)
    }

    func find(_ tab: AgentTabID, query: String, allowedFrameOrigins: Set<String>?) async throws -> AgentSnapshot {
        findAllowedOrigins.append(allowedFrameOrigins)
        try await record("find")
        return AgentSnapshot(text: query, revision: 1, mode: .overview)
    }

    func click(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentActionReply {
        try await record("click \(ref)")
        try await clickElement(ref, in: tab)
        return reply("ok click \(ref)")
    }

    func type(_ tab: AgentTabID, ref: AgentRef, text: String, submit: Bool) async throws -> AgentActionReply {
        try await record("type \(ref)")
        typedTexts.append(text)
        return reply("ok type \(ref)")
    }

    func fill(_ tab: AgentTabID, fields: [AgentFillField]) async throws -> AgentActionReply {
        try await record("fill")
        typedTexts.append(contentsOf: fields.map(\.value))
        return reply("ok fill")
    }

    func select(_ tab: AgentTabID, ref: AgentRef, values: [String]) async throws -> AgentActionReply {
        try await record("select")
        return reply("ok select")
    }

    func key(_ tab: AgentTabID, _ key: String) async throws -> AgentActionReply {
        try await record("key \(key)")
        return reply("ok key")
    }

    func scroll(_ tab: AgentTabID, ref: AgentRef?, direction: AgentScrollDirection, amount: Double?) async throws
        -> AgentActionReply {
        try await record("scroll")
        return reply("ok scroll")
    }

    func wait(_ tab: AgentTabID, for condition: AgentWaitCondition, timeout: TimeInterval) async throws -> AgentActionReply {
        try await record("wait")
        return reply("ok wait")
    }

    func screenshot(_ tab: AgentTabID, ref: AgentRef?, boxes: Bool) async throws -> AgentScreenshot {
        try await record("screenshot")
        return AgentScreenshot(png: Data(), pixelWidth: 1, pixelHeight: 1, boxes: nil)
    }

    func batch(_ tab: AgentTabID, steps: [AgentStep], allowedFrameOrigins: Set<String>?) async throws -> AgentActionReply {
        batchAllowedOrigins.append(allowedFrameOrigins)
        try await record("batch \(steps.map(\.tool.rawValue).joined(separator: ","))")
        for step in steps where step.tool == .click {
            if let ref = step.ref {
                try await clickElement(ref, in: tab)
            }
        }
        return reply("ok batch")
    }

    func console(_ tab: AgentTabID, since: Int?) async throws -> AgentLogPage {
        try await record("console")
        return AgentLogPage(entries: [], next: 0)
    }

    func network(_ tab: AgentTabID, since: Int?) async throws -> AgentLogPage {
        try await record("network")
        return AgentLogPage(entries: [], next: 0)
    }

    func inspect(_ tab: AgentTabID, ref: AgentRef) async throws -> String {
        try await record("inspect")
        return "inspect \(ref)"
    }

    func run(_ tab: AgentTabID, js: String) async throws -> String {
        try await record("run")
        return "\(try await evaluate(js, in: webView(tab)) ?? "null")"
    }

    /// What a real driver's describe does, from the real DOM: the element carrying `data-ref`, its type / autocomplete
    /// and the origin of the document it lives in (the main frame, or an iframe of the same origin as the page).
    func target(_ tab: AgentTabID, ref: AgentRef) async throws -> AgentTargetInfo {
        describeCalls.append(ref)
        if unsupportedTargets { throw AgentError(code: .unsupported, message: "This driver can't describe refs yet.") }
        if let override = describeOverrides[ref] { return override }
        let script = """
        (function () {
          var el = document.querySelector('[data-ref="\(ref.rawValue)"]');
          if (!el) { return null; }
          return JSON.stringify({tag: el.tagName, type: (el.getAttribute('type') || el.type || '').toLowerCase(),
            ac: (el.getAttribute('autocomplete') || '').toLowerCase(), origin: location.origin});
        })()
        """
        guard let text = try await evaluate(script, in: webView(tab)) as? String,
              let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String] else {
            throw AgentError(code: .staleRef, message: "No such ref \(ref).", nextStep: nil)
        }
        let type = object["type"] ?? ""
        let autocomplete = object["ac"] ?? ""
        let kind: AgentFieldKind
        if autocomplete.contains("cc-") { kind = .card }
        else if autocomplete.contains("one-time-code") { kind = .oneTimeCode }
        else if type == "password" { kind = .password }
        else if object["tag"] == "TEXTAREA" || (object["tag"] == "INPUT" && !["button", "submit", "checkbox", "radio", "file", "image", "reset", "range", "color"].contains(type)) { kind = .text }
        else { kind = .none }
        return AgentTargetInfo(ref: ref, frameOrigin: object["origin"].flatMap { $0 == "null" ? nil : $0 }, isMainFrame: true,
                               fieldKind: kind)
    }
}

/// An allow-all safety checker that records every question and every audit row; `refuse` turns steps into errors.
@MainActor
final class FakeSafetyChecker: AgentSafetyChecking {
    struct AuditRow: Equatable {
        var tool: AgentTool
        var decision: String
    }

    private(set) var authorized: [AgentStep] = []
    private(set) var navigations: [URL] = []
    private(set) var audits: [AuditRow] = []
    private(set) var taskEnds: [AgentSessionID] = []
    private(set) var sessionEnds: [AgentSessionID] = []
    /// Contexts the checker was given (the session's id / profile / task / signed-in flag at the time of the call).
    private(set) var contexts: [(profileID: UUID, taskID: UUID, signedIn: Bool)] = []
    /// A step this returns an error for is refused (before any driver call).
    var refuse: (AgentStep) -> AgentError? = { _ in nil }
    var refuseNavigation: (URL) -> AgentError? = { _ in nil }

    func authorize(_ step: AgentStep, on tab: WebKitTab, session: any AgentSessionContext) async throws -> AgentAuthorization {
        authorized.append(step)
        contexts.append((session.profileID, session.taskID, session.usesSignedInSessions))
        if let error = refuse(step) { throw error }
        return AgentAuthorization(origin: PrivacyOrigin.string(tab.state.url), level: .act, scope: .session)
    }

    func authorizeNavigation(to url: URL, in tab: WebKitTab?, session: any AgentSessionContext) async throws
        -> AgentAuthorization {
        navigations.append(url)
        contexts.append((session.profileID, session.taskID, session.usesSignedInSessions))
        if let error = refuseNavigation(url) { throw error }
        return AgentAuthorization(origin: PrivacyOrigin.string(url), level: .read, scope: .session)
    }

    func audit(_ step: AgentStep, on tab: WebKitTab?, session: any AgentSessionContext, decision: String,
               authorization: AgentAuthorization?) {
        audits.append(AuditRow(tool: step.tool, decision: decision))
    }

    /// (2026-12-12) The user-context gates: allowed (recorded like the others), audit rows recorded.
    func authorizeUserPage(_ url: URL, on tab: WebKitTab, session: any AgentSessionContext) async throws -> AgentAuthorization {
        navigations.append(url)
        if let error = refuseNavigation(url) { throw error }
        return AgentAuthorization(origin: PrivacyOrigin.string(url), level: .read, scope: .session)
    }

    var sharesSelection = true
    func maySeeUserSelection(origin: String, profileID: UUID, session: any AgentSessionContext) -> Bool { sharesSelection }

    func authorizeHistory(near tab: WebKitTab?, profileID: UUID, session: any AgentSessionContext) async throws -> AgentAuthorization {
        AgentAuthorization(origin: AgentOrigin.historyKey(profileID: profileID), level: .read, scope: .session)
    }

    func auditUserContext(_ tool: AgentTool, origin: String?, action: String, decision: String,
                          authorization: AgentAuthorization?, session: any AgentSessionContext) {
        audits.append(AuditRow(tool: tool, decision: decision))
    }

    private(set) var pausedTabs: [UUID] = []
    func readableOrigins(on tab: WebKitTab, session: any AgentSessionContext, including authorization: AgentAuthorization?)
        -> Set<String> { [authorization?.origin].compactMap { $0 }.reduce(into: Set<String>()) { $0.insert($1) } }
    func tabWasPaused(_ tab: UUID) { pausedTabs.append(tab) }
    func taskDidEnd(_ session: AgentSessionID) { taskEnds.append(session) }
    func sessionDidEnd(_ session: AgentSessionID) { sessionEnds.append(session) }
}

private enum PrivacyOrigin {
    static func string(_ url: URL?) -> String? { Workspace.origin(of: url) }
}

extension AgentIdentity {
    static func test(_ name: String = "Test Agent") -> AgentIdentity {
        AgentIdentity(displayName: name, clientID: name.lowercased().replacingOccurrences(of: " ", with: "-"), kind: .mcp,
                      version: nil)
    }
}
