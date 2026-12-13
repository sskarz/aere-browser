//
//  OpenedNameAddresses.swift
//  Aere Browser
//
//  (Decisions 2026-12-13) A bare `name.word` whose last word isn't a public top-level domain (`jira.acme`, `grafana.k8s`)
//  is searched first, with "Open jira.acme" one row down (AddressResolver, `.searchFirst`). Once the person opens such a
//  name (chooses that row, or a page there loads as the tab's main page), it is remembered for the profile, and typing
//  exactly that name again opens it first, with the search one row down.
//  • Per profile, in the app's defaults (`aere.commandBar.openedNames`: profile id → origin → when), at most
//    `maxPerProfile` per profile (the oldest go). Never from a private window (the Workspace records nothing there and
//    the private window's Command Bar never asks).
//  • Clear Browsing Data with History forgets the range; Forget This Site forgets the site's names; a deleted profile
//    forgets its list.
//  • Only names AddressResolver searches first are kept (a name with a public suffix opens anyway), and only without
//    a port or path: what is remembered is the origin that loaded (`http://jira.acme` stays http).
//

import Foundation

@MainActor
enum OpenedNameAddresses {
    static let defaultsKey = "aere.commandBar.openedNames"
    static let maxPerProfile = 200

    private static var defaults: UserDefaults { AereSettings.shared.defaults }

    private static func table() -> [String: [String: Double]] {
        defaults.dictionary(forKey: defaultsKey) as? [String: [String: Double]] ?? [:]
    }

    private static func save(_ table: [String: [String: Double]]) {
        let kept = table.filter { !$0.value.isEmpty }
        if kept.isEmpty { defaults.removeObject(forKey: defaultsKey) } else { defaults.set(kept, forKey: defaultsKey) }
    }

    /// The origin to remember for `url`: http(s), the default port, a name AddressResolver searches first. Nil otherwise.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.port == nil,
              let host = url.host()?.lowercased(), !host.isEmpty,
              AddressResolver.searchFirstAddress(from: host, remember: false) != nil else { return nil }
        return "\(scheme)://\(host)"
    }

    /// The person opened `url` in `profileID` (never call it for a private window).
    static func noteOpened(_ url: URL, profileID: UUID, at date: Date = Date()) {
        guard let origin = origin(of: url) else { return }
        var all = table()
        var names = all[profileID.uuidString] ?? [:]
        names[origin] = date.timeIntervalSinceReferenceDate
        if names.count > maxPerProfile {
            for (old, _) in names.sorted(by: { $0.value < $1.value }).prefix(names.count - maxPerProfile) {
                names[old] = nil
            }
        }
        all[profileID.uuidString] = names
        save(all)
    }

    /// The remembered address for exactly what was typed (`jira.acme`, any case), or nil.
    static func address(for text: String, profileID: UUID) -> URL? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !typed.isEmpty, AddressResolver.searchFirstAddress(from: typed, remember: false) != nil,
              let names = table()[profileID.uuidString] else { return nil }
        let best = names.filter { URL(string: $0.key)?.host()?.lowercased() == typed }.max { $0.value < $1.value }
        return best.flatMap { URL(string: $0.key) }
    }

    /// Clear Browsing Data (History) for `profileID` from `since` (nil: all).
    static func clear(profileID: UUID, since: Date?) {
        var all = table()
        guard var names = all[profileID.uuidString] else { return }
        if let since {
            names = names.filter { $0.value < since.timeIntervalSinceReferenceDate }
        } else {
            names = [:]
        }
        all[profileID.uuidString] = names
        save(all)
    }

    /// Forget This Site: `site` and its subdomains.
    static func forgetSite(_ site: String, profileID: UUID) {
        let site = site.lowercased()
        var all = table()
        guard let names = all[profileID.uuidString] else { return }
        all[profileID.uuidString] = names.filter { origin, _ in
            guard let host = URL(string: origin)?.host()?.lowercased() else { return false }
            return host != site && !host.hasSuffix("." + site)
        }
        save(all)
    }

    /// A deleted profile.
    static func forgetProfile(_ profileID: UUID) {
        var all = table()
        guard all.removeValue(forKey: profileID.uuidString) != nil else { return }
        save(all)
    }
}
