//
//  PrivacyReportRecorder.swift
//  Aere Browser
//
//  (2026-12-10 round 2, security area) Safari's Privacy Report: which trackers the content blocker kept from profiling
//  the user, on which sites, over the last 30 days.
//
//  • Source: every network load a content rule list blocked, as `BlockedContentCounter.record` sees it (WebKit's private
//    `contentRuleListWithIdentifier:performedAction:forURL:` callback; each distinct blocked address counts once per page).
//  • What is kept: profile, local day ('yyyy-MM-dd'), first-party site (registrable domain of the tab's page,
//    `Workspace.site(ofHost:)`), tracker (registrable domain of the blocked load), count. Never the addresses or paths.
//    A blocked load of the page's own site is not a tracker following the user across sites and is not counted
//    (Safari's report counts third-party trackers too).
//  • Never incognito; never a profile that is gone (the insert checks it exists); nothing without a store.
//  • Writes are batched: counts gather in memory and are written in one transaction `flushDelay` after the first one
//    (and on `flush()`), never one write per request. Rows older than 30 days are pruned at most once per day.
//  • Clear Browsing Data drops the profile's report for the chosen range (whole days; all of it for "All History");
//    Forget This Site only the rows where the site (registrable domain, as recorded) is the page or the tracker
//    (`PrivacyHousekeeping`).
//

import Foundation

@MainActor
final class PrivacyReportRecorder {
    static let shared = PrivacyReportRecorder()

    /// Days the report covers (and keeps).
    static let retentionDays = 30
    /// How long counts wait in memory before they are written together.
    static var flushDelay: TimeInterval = 2

    private var pending: [PrivacyReportIncrement: Int] = [:]
    /// The store the pending counts belong to (a relaunch opens another one).
    private weak var pendingStore: AereStore?
    private var flushTimer: Timer?
    private var lastPruneDay: String?
    /// Weak, not an ObjectIdentifier: a relaunch's new store can reuse a freed store's address (#1298).
    private weak var lastPrunedStore: AereStore?

    /// Batches written (tests: proves writes are batched).
    private(set) var flushCount = 0
    /// Blocked loads recorded since launch (tests).
    private(set) var recordedCount = 0
    /// Blocked loads skipped: incognito, first-party, no site (tests).
    private(set) var skippedCount = 0

    /// A test can pin "today".
    var now: () -> Date = { Date() }

    private init() {}

    // MARK: Recording

    /// A content rule list blocked `url` on the page `tab` shows.
    func record(tab: WebKitTab, blockedURL url: URL) {
        guard !tab.profile.isIncognito, let store = AereAppController.shared.store,
              let pageHost = (tab.state.currentItemURL ?? tab.state.url)?.host(), !pageHost.isEmpty,
              let trackerHost = url.host(), !trackerHost.isEmpty else {
            skippedCount += 1
            return
        }
        let site = Workspace.site(ofHost: pageHost)
        let tracker = Workspace.site(ofHost: trackerHost)
        guard !site.isEmpty, !tracker.isEmpty, site != tracker else {
            skippedCount += 1
            return
        }
        if let pendingStore, pendingStore !== store { flush() }
        pendingStore = store
        let key = PrivacyReportIncrement(profileID: tab.profile.id, day: Self.dayString(now()), site: site, tracker: tracker)
        pending[key, default: 0] += 1
        recordedCount += 1
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTimer == nil else { return }
        let timer = Timer(timeInterval: Self.flushDelay, repeats: false) { _ in
            MainActor.assumeIsolated { PrivacyReportRecorder.shared.flush() }
        }
        RunLoop.main.add(timer, forMode: .common)
        flushTimer = timer
    }

    /// Writes the pending counts now (one transaction), and prunes old rows once a day.
    func flush() {
        flushTimer?.invalidate()
        flushTimer = nil
        guard let store = pendingStore ?? AereAppController.shared.store else {
            pending = [:]
            return
        }
        if !pending.isEmpty {
            store.addPrivacyReportCounts(pending)
            AereMoveLog.note(.ads)
            pending = [:]
            flushCount += 1
        }
        pendingStore = nil
        let today = Self.dayString(now())
        if lastPruneDay != today || lastPrunedStore !== store {
            lastPruneDay = today
            lastPrunedStore = store
            store.prunePrivacyReport(beforeDay: Self.firstDay(of: now()))
        }
    }

    /// Pending (unwritten) blocked loads (tests).
    var pendingCount: Int { pending.values.reduce(0, +) }

    // MARK: Forgetting

    /// Clear Browsing Data: a profile's report (nil: everyone's), pending counts included. `since` (nil: all of it)
    /// keeps the days before the range: the report counts per day, so the range's first day goes whole (a "Last Hour"
    /// clear removes today's counts, never less than asked). (Polish 2026-12-13) A range used to empty the whole report.
    func clear(profileID: UUID?, since: Date? = nil) {
        let firstDay = since.map { Self.dayString(min($0, now())) }
        pending = pending.filter { key, _ in
            let profileMatches = profileID == nil || key.profileID == profileID
            let dayMatches = firstDay.map { key.day >= $0 } ?? true
            return !(profileMatches && dayMatches)
        }
        AereAppController.shared.store?.clearPrivacyReport(profileID: profileID, sinceDay: firstDay)
    }

    /// Forget This Site: rows where `site` (a registrable domain) is the page or the tracker.
    func forgetSite(_ site: String, profileID: UUID) {
        let site = site.lowercased()
        func matches(_ value: String) -> Bool { SiteIdentity.host(value, isWithin: site) }
        pending = pending.filter { !($0.key.profileID == profileID && (matches($0.key.site) || matches($0.key.tracker))) }
        AereAppController.shared.store?.forgetPrivacyReportSite(site, profileID: profileID)
    }

    /// A deleted profile (its rows go by the foreign key) or an ended incognito profile.
    func forgetProfile(_ profileID: UUID) {
        pending = pending.filter { $0.key.profileID != profileID }
    }

    // MARK: Days

    /// 'yyyy-MM-dd' in the user's calendar and time zone.
    nonisolated static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The first day the report covers (today and the 29 days before it).
    static func firstDay(of date: Date, calendar: Calendar = .current) -> String {
        let start = calendar.date(byAdding: .day, value: -(retentionDays - 1), to: calendar.startOfDay(for: date)) ?? date
        return dayString(start, calendar: calendar)
    }

    /// The report's days, oldest first.
    static func days(endingAt date: Date, calendar: Calendar = .current) -> [String] {
        let today = calendar.startOfDay(for: date)
        return (0..<retentionDays).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map { dayString($0, calendar: calendar) }
        }
    }
}
