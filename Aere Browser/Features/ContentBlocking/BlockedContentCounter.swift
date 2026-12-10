//
//  BlockedContentCounter.swift
//  Aere Browser
//
//  (fix round 2026-12-08, "real and visible") How many requests WebKit's content rule lists actually blocked on
//  the page a tab shows, so "is the ad blocker working?" has an answer the owner can see.
//
//  Source: WebKit's private navigation-delegate callback
//  `_webView:contentRuleListWithIdentifier:performedAction:forURL:` (what Safari's blocked-tracker count uses).
//  WebKitTab implements it and forwards here through `WebContentServices`. The action object is a private
//  `_WKContentRuleListAction`; only its `blockedLoad` flag is read, behind `responds(to:)`, so an OS that drops
//  the class or the property counts nothing (and the card says so) instead of crashing.
//
//  Scope: network loads blocked by a rule list ("block" actions). Cosmetic hides, scriptlets, ExtendedCss and
//  `$removeparam` are not counted. Each distinct blocked address counts once per page (WebKit reports a preloaded
//  resource twice). Counts live in memory only (incognito included), per tab, reset when the tab
//  commits a new main-frame page, and forgotten when the tab goes away.
//

import Foundation
import WebKit

@MainActor
final class BlockedContentCounter {
    private final class Entry {
        weak var tab: WebKitTab?
        var count = 0
        var hosts: [String: Int] = [:]
        var pageURL: URL?
        /// Distinct blocked addresses (WebKit reports a preloaded resource twice: preload scanner, then the real load).
        var seen = Set<URL>()
        /// The last few blocked addresses (diagnostics, never persisted).
        var recent: [URL] = []
    }

    private var entries: [UUID: Entry] = [:]
    /// Observers called after every change (each open Content Blocking card refreshes its label).
    private var observers: [UUID: () -> Void] = [:]
    func addObserver(_ observer: @escaping () -> Void) -> UUID {
        let token = UUID()
        observers[token] = observer
        return token
    }
    var observerCount: Int { observers.count }
    /// Tabs with a remembered count (closed ones are dropped on the next record once more than 8 are kept).
    var trackedTabCount: Int { entries.count }
    func removeObserver(_ token: UUID?) { if let token { observers[token] = nil } }
    private func notify() { for observer in observers.values { observer() } }
    /// Total blocked loads recorded since launch (never reset; a test / diagnostics number).
    private(set) var totalRecorded = 0

    /// True when this macOS still has the private action class and its `blockedLoad` property.
    nonisolated static var isSupported: Bool {
        guard let cls = NSClassFromString("_WKContentRuleListAction") else { return false }
        return class_getInstanceMethod(cls, NSSelectorFromString("blockedLoad")) != nil
    }

    /// Reads the private action's `blockedLoad` flag; false for anything unexpected.
    static func isBlockedLoad(_ action: NSObject) -> Bool {
        let selector = NSSelectorFromString("blockedLoad")
        guard action.responds(to: selector) else { return false }
        return (action.value(forKey: "blockedLoad") as? Bool) ?? false
    }

    // MARK: Recording

    func record(tab: WebKitTab, url: URL) {
        let entry = entry(for: tab)
        guard entry.seen.count < 5000, entry.seen.insert(url).inserted else { return }
        entry.count += 1
        totalRecorded += 1
        // (2026-12-10 round 2) The Privacy Report counts it too (batched; never incognito).
        PrivacyReportRecorder.shared.record(tab: tab, blockedURL: url)
        entry.recent.append(url)
        if entry.recent.count > 40 { entry.recent.removeFirst(entry.recent.count - 40) }
        if let host = url.host?.lowercased(), !host.isEmpty {
            // Bounded: a page that hits thousands of hosts can't grow this without limit.
            if entry.hosts[host] != nil || entry.hosts.count < 64 { entry.hosts[host, default: 0] += 1 }
        }
        notify()
    }

    /// The main frame committed a new page (WebKit's `didCommit`): the new page starts at zero. Counting restarts
    /// here, not when the navigation starts, because until it commits the old page is still on screen and its late
    /// loads (beacons, slow scripts) must stay with it; a navigation that never commits (download, 204, error
    /// page, Stop, cancelled by a rule) keeps the old page's count. Same-document navigation does not commit.
    func pageDidCommit(tab: WebKitTab) {
        guard let entry = entries[tab.id], entry.count != 0 || !entry.hosts.isEmpty || !entry.seen.isEmpty else { return }
        entry.count = 0
        entry.hosts = [:]
        entry.recent = []
        entry.seen = []
        notify()
    }

    private func entry(for tab: WebKitTab) -> Entry {
        prune()
        if let entry = entries[tab.id] { return entry }
        let entry = Entry()
        entry.tab = tab
        entries[tab.id] = entry
        return entry
    }

    /// Forgets tabs that were closed.
    private func prune() {
        guard entries.count > 8 else { return }
        entries = entries.filter { $0.value.tab != nil && !($0.value.tab?.isClosed ?? true) }
    }

    // MARK: Reading

    /// The last blocked addresses on the tab's page (≤ 40, oldest first).
    func recentBlockedURLs(for tabID: UUID) -> [URL] { entries[tabID]?.recent ?? [] }

    func count(for tabID: UUID) -> Int { entries[tabID]?.count ?? 0 }

    /// The most-blocked hosts on the tab's page, most first (ties alphabetical).
    func topHosts(for tabID: UUID, limit: Int = 3) -> [(host: String, count: Int)] {
        guard let hosts = entries[tabID]?.hosts else { return [] }
        return hosts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map { (host: $0.key, count: $0.value) }
    }
}
