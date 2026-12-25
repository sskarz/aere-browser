//
//  AgentStrictMode.swift
//  Aere Browser
//
//  (M18 Phase 2, grants-enforcement) Optional strict mode of one session (off by default): a WKContentRuleList that
//  blocks every third-party request of the session's agent tabs except to origins the session holds a grant for, so a
//  page can't make the browser talk to a site the user never allowed (beacons, pixels, scripts, frames). Compiled into
//  a temporary `WKContentRuleListStore` under the launch's storage root (never WebKit's default store), attached to the
//  session's tabs' `userContentController`, recompiled when grants change and removed when the session ends.
//

import Foundation
import WebKit

@MainActor
final class AgentStrictMode {
    private var enabled: Set<AgentSessionID> = []
    private var lists: [AgentSessionID: WKContentRuleList] = [:]
    private var generations: [AgentSessionID: Int] = [:]
    private var store: WKContentRuleListStore?
    private struct WeakTab { weak var tab: WebKitTab? }
    private var identifiers: [AgentSessionID: String] = [:]
    private var attached: [AgentSessionID: [WeakTab]] = [:]
    /// Lists compiled (tests).
    private(set) var compileCount = 0

    /// Tests give a list that WebKit refuses.
    var makeRules: ([String]) -> String = { AgentStrictMode.rulesJSON(grantedOrigins: $0) }

    /// The last compile failure (tests read it; nil when every compile worked).
    private(set) var lastCompileError: String?

    func attachedCount(_ session: AgentSessionID) -> Int { (attached[session] ?? []).compactMap(\.tab).count }

    func isEnabled(_ session: AgentSessionID) -> Bool { enabled.contains(session) }

    /// Its list is there: before that nothing is blocked.
    func isReady(_ session: AgentSessionID) -> Bool { enabled.contains(session) && lists[session] != nil }

    /// The rule list JSON: block third-party requests, then let granted origins through again. Pure.
    nonisolated static func rulesJSON(grantedOrigins: [String]) -> String {
        var rules: [[String: Any]] = [[
            "trigger": ["url-filter": ".*", "load-type": ["third-party"]],
            "action": ["type": "block"],
        ]]
        // (The format has no alternation: a request URL always has its "/" after the origin.)
        for origin in grantedOrigins {
            rules.append([
                "trigger": ["url-filter": "^" + filterPattern(origin) + "/", "load-type": ["third-party"]],
                "action": ["type": "ignore-previous-rules"],
            ])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules), let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    /// An origin as a content-blocker URL filter ("http://127.0.0.1:8080" → "http://127\\.0\\.0\\.1:8080"); IPv6 brackets
    /// become wildcards (the format has no escapes for them).
    nonisolated static func filterPattern(_ origin: String) -> String {
        var pattern = ""
        for character in origin {
            switch character {
            case ".": pattern += "\\."
            case "[", "]": pattern += "."
            case "a"..."z", "A"..."Z", "0"..."9", ":", "/", "-", "_": pattern.append(character)
            default: pattern += "."
            }
        }
        return pattern
    }

    private func ruleStore() -> WKContentRuleListStore? {
        if let store { return store }
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("AgentStrict", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = WKContentRuleListStore(url: root)
        return store
    }

    private func tabs(of session: AgentSessionID) -> [WebKitTab] {
        var result: [WebKitTab] = []
        for workspace in AereAppController.shared.openWorkspaces {
            for item in workspace.items.values {
                if let tab = item.tab as? WebKitTab, tab.state.agentControl?.sessionID == session { result.append(tab) }
            }
        }
        return result
    }

    /// Switches strict mode of `session` on or off; on compiles and attaches at once (awaits the first list).
    func setEnabled(_ on: Bool, session: any AgentSessionContext, grantedOrigins: [String]) async {
        if on {
            enabled.insert(session.id)
            await refresh(session: session.id, grantedOrigins: grantedOrigins)
        } else {
            enabled.remove(session.id)
            detach(session: session.id)
        }
    }

    /// Recompiles after the grants changed (and attaches the list to tabs that joined since).
    func refresh(session: AgentSessionID, grantedOrigins: [String]) async {
        guard enabled.contains(session), let store = ruleStore() else { return }
        let generation = (generations[session] ?? 0) + 1
        generations[session] = generation
        let identifier = "aere-agent-strict-\(session.rawValue)-\(generation)"
        let list: WKContentRuleList?
        do {
            list = try await store.compileContentRuleList(forIdentifier: identifier,
                                                          encodedContentRuleList: makeRules(grantedOrigins))
        } catch {
            list = nil
            lastCompileError = "\(error)"
        }
        compileCount += 1
        guard enabled.contains(session), generations[session] == generation, let list else { return }
        let old = lists[session]
        var known = (attached[session] ?? []).compactMap(\.tab)
        for tab in tabs(of: session) where !known.contains(where: { $0 === tab }) { known.append(tab) }
        for tab in known {
            guard let controller = tab.webView?.configuration.userContentController else { continue }
            if let old { controller.remove(old) }
            controller.add(list)
        }
        attached[session] = known.map { WeakTab(tab: $0) }
        lists[session] = list
        // The previous generation's file goes (the compiled list lives on in the tabs that hold it).
        if let oldIdentifier = identifiers.updateValue(identifier, forKey: session) { Task { try? await store.removeContentRuleList(forIdentifier: oldIdentifier) } }
    }

    /// Adds the current list to a tab that joined the session (called before a navigation of that tab).
    func attach(_ tab: WebKitTab, session: AgentSessionID) {
        guard let list = lists[session], let controller = tab.webView?.configuration.userContentController else { return }
        controller.add(list)  // adding the same list twice is a no-op in WebKit
        var known = attached[session] ?? []
        if !known.contains(where: { $0.tab === tab }) { known.append(WeakTab(tab: tab)) }
        attached[session] = known
    }

    /// The tab's content rule lists were just rebuilt (`AgentNavigationHooks.contentRuleListsDidReset`): puts the list
    /// back on `controller`.
    func reapply(_ tab: WebKitTab, session: AgentSessionID, to controller: WKUserContentController) {
        guard enabled.contains(session), let list = lists[session] else { return }
        controller.add(list)
        var known = attached[session] ?? []
        if !known.contains(where: { $0.tab === tab }) { known.append(WeakTab(tab: tab)) }
        attached[session] = known
    }

    /// (Lend a tab, review) `tab` left the session (the person took it back): the list comes off it and it is no longer
    /// one of the session's tabs a refresh puts the list on.
    func detach(_ tab: WebKitTab, session: AgentSessionID) {
        attached[session] = attached[session]?.filter { $0.tab != nil && $0.tab !== tab }
        guard let list = lists[session] else { return }
        tab.webView?.configuration.userContentController.remove(list)
    }

    /// Tests: whether strict mode's list of `session` counts `tab` among its tabs.
    func isAttached(_ tab: WebKitTab, session: AgentSessionID) -> Bool {
        (attached[session] ?? []).contains { $0.tab === tab }
    }

    private func detach(session: AgentSessionID) {
        generations[session] = nil
        if let identifier = identifiers.removeValue(forKey: session), let store { Task { try? await store.removeContentRuleList(forIdentifier: identifier) } }
        let known = attached.removeValue(forKey: session) ?? []
        guard let list = lists.removeValue(forKey: session) else { return }
        for tab in known.compactMap(\.tab) { tab.webView?.configuration.userContentController.remove(list) }
    }

    func sessionDidEnd(_ session: AgentSessionID) {
        enabled.remove(session)
        detach(session: session)
    }

    func reset() {
        for session in Array(lists.keys) { detach(session: session) }
        enabled = []
        lists = [:]
        attached = [:]
        identifiers = [:]
        generations = [:]
        compileCount = 0
        if store != nil {
            // Leave nothing behind in the temporary store.
            let root = AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("AgentStrict", isDirectory: true)
            try? FileManager.default.removeItem(at: root)
        }
        store = nil
    }
}
