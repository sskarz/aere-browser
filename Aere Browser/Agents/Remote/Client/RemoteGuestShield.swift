//
//  RemoteGuestShield.swift
//  Aere Browser
//
//  (Your Machines, step 4b, 2026-12-23) What a page of another Mac's agent loads by itself (a script's fetch, a picture, a
//  socket) never goes to this Mac's own "localhost": the navigation gate only sees pages and frames. A content rule list for each
//  of the other Macs blocks every spelling of it, except the ports where that Mac's own sites are (`RemotePages`).
//
//  Not caught: a name that leads to 127.0.0.1 by DNS.
//

import Foundation
import WebKit

@MainActor
final class RemoteGuestShield {
    static let shared = RemoteGuestShield()

    private var lists: [UUID: (ports: [Int], list: WKContentRuleList)] = [:]
    private var store: WKContentRuleListStore?
    private var made = 0

    private init() {}

    /// The rules, with the ports that stay open. (The format has no "or", and no escape for brackets: a dot stands for them.)
    nonisolated static func rulesJSON(ports: [Int]) -> String {
        // WebKit has written every number form of an address out by the time the rules see it.
        let hosts = ["localhost", "localhost\\.", "127\\.[0-9.]+", "0\\.[0-9.]+", ".::1?.", ".::ffff:7f[0-9a-f]*:[0-9a-f]+.", ".::ffff:0:[0-9a-f]+."]
        // A host may have a name before it only where it is one of "localhost"'s own.
        var rules: [[String: Any]] = hosts.enumerated().map { index, host in
            ["trigger": ["url-filter": "^[a-z]+://([^/]*@)?" + (index < 2 ? "([^/]*\\.)?" : "") + host + "[:/]"], "action": ["type": "block"]]
        }
        for port in ports {
            for scheme in ["https?", "wss?"] {
                rules.append(["trigger": ["url-filter": "^\(scheme)://localhost:\(port)/"], "action": ["type": "ignore-previous-rules"]])
            }
        }
        // WebKit asks the rules about a new window too, by the address the page wrote ("localhost:8000" of the other Mac), and then
        // nobody hears of it. The gate decides about windows (`guestRefusal`); what one loads is still up to the rules above.
        rules.append(["trigger": ["url-filter": ".*", "resource-type": ["popup"]], "action": ["type": "ignore-previous-rules"]])
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: .sortedKeys) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Before a tab of an agent of `machine` opens. False: it can't be shielded, so nothing may open.
    func prepare(for machine: UUID) async -> Bool {
        while true {
            let ports = RemotePages.shared.localPorts(of: machine)
            if lists[machine]?.ports == ports { return true }
            guard let store = ruleStore() else { return false }
            made += 1
            guard let list = try? await store.compileContentRuleList(forIdentifier: "aere-guest-\(made)", encodedContentRuleList: Self.rulesJSON(ports: ports)) else { return false }
            // A site came or went meanwhile.
            guard RemotePages.shared.localPorts(of: machine) == ports else { continue }
            let old = lists.updateValue((ports, list), forKey: machine)?.list
            for tab in AgentSessionManager.shared.sessions.values.filter({ $0.guestOf == machine }).flatMap(\.liveTabs) {
                guard let controller = tab.webView?.configuration.userContentController else { continue }
                controller.add(list)
                if let old { controller.remove(old) }
            }
            return true
        }
    }

    /// `machine` has a new site here, which its agents' pages may load from too.
    func sitesChanged(of machine: UUID) async {
        if lists[machine] != nil { _ = await prepare(for: machine) }
    }

    /// The rules of a tab were set up (`AgentSafety.contentRuleListsDidReset`).
    func put(on controller: WKUserContentController, of machine: UUID) {
        if let list = lists[machine]?.list { controller.add(list) }
    }

    private func ruleStore() -> WKContentRuleListStore? {
        if let store { return store }
        let root = AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("AgentGuests", isDirectory: true)
        // From an earlier launch: the ports were other ones.
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = WKContentRuleListStore(url: root)
        return store
    }

    func resetForTests() {
        lists = [:]
        store = nil
    }
}
