//
//  PrivacyReport.swift
//  Aere Browser
//
//  (2026-12-10 round 2, security area) What the Privacy Report card shows, and how it is opened.
//
//  `PrivacyReport.perform(in:)` is the one entry point (Content Blocking card button `aere.privacyReportButton`, and
//  the shell's Command Bar command / menu item). It flushes the recorder's pending counts, reads the front window's
//  profile's last 30 days and shows `PrivacyReportCard` (`aere.privacyReportCard`). A private window keeps no report:
//  the card says so (value "incognito") instead of showing another profile's.
//

import Foundation

/// The last 30 days of one profile, ready to draw.
nonisolated struct PrivacyReportSummary: Sendable, Equatable {
    struct Tracker: Sendable, Equatable {
        var name: String
        var count: Int
        /// The sites it was seen on, most blocked first.
        var sites: [String]
    }

    struct Site: Sendable, Equatable {
        var name: String
        var count: Int
        /// How many different trackers were blocked on it.
        var trackers: Int
    }

    /// Every day of the report, oldest first, with its blocked count (0 for quiet days).
    var days: [(day: String, count: Int)]
    var total: Int
    var trackers: [Tracker]
    var sites: [Site]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.total == rhs.total && lhs.trackers == rhs.trackers && lhs.sites == rhs.sites
            && lhs.days.map(\.day) == rhs.days.map(\.day) && lhs.days.map(\.count) == rhs.days.map(\.count)
    }

    static let empty = PrivacyReportSummary(days: [], total: 0, trackers: [], sites: [])

    /// Sums `rows` over `days` (rows of other days are ignored).
    init(rows: [PrivacyReportRow], days: [String]) {
        let window = Set(days)
        let rows = rows.filter { window.contains($0.day) && $0.count > 0 }
        var perDay: [String: Int] = [:]
        var perTracker: [String: Int] = [:]
        var trackerSites: [String: [String: Int]] = [:]
        var perSite: [String: Int] = [:]
        var siteTrackers: [String: Set<String>] = [:]
        for row in rows {
            perDay[row.day, default: 0] += row.count
            perTracker[row.tracker, default: 0] += row.count
            trackerSites[row.tracker, default: [:]][row.site, default: 0] += row.count
            perSite[row.site, default: 0] += row.count
            siteTrackers[row.site, default: []].insert(row.tracker)
        }
        func ranked(_ counts: [String: Int]) -> [(String, Int)] {
            counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        self.days = days.map { ($0, perDay[$0] ?? 0) }
        total = rows.reduce(0) { $0 + $1.count }
        trackers = ranked(perTracker).map { name, count in
            Tracker(name: name, count: count, sites: ranked(trackerSites[name] ?? [:]).map(\.0))
        }
        sites = ranked(perSite).map { name, count in Site(name: name, count: count, trackers: siteTrackers[name]?.count ?? 0) }
    }

    init(days: [(day: String, count: Int)], total: Int, trackers: [Tracker], sites: [Site]) {
        self.days = days
        self.total = total
        self.trackers = trackers
        self.sites = sites
    }
}

@MainActor
enum PrivacyReport {
    /// The report of `profileID` for the 30 days up to today (pending counts are written first).
    static func summary(profileID: UUID, now: Date? = nil) async -> PrivacyReportSummary {
        let now = now ?? PrivacyReportRecorder.shared.now()
        PrivacyReportRecorder.shared.flush()
        guard let store = AereAppController.shared.store else { return .empty }
        let days = PrivacyReportRecorder.days(endingAt: now)
        let rows = await store.privacyReportRows(profileID: profileID, sinceDay: days.first ?? "")
        return PrivacyReportSummary(rows: rows, days: days)
    }

    /// Shows the Privacy Report card in `window` for the profile of its current Space.
    static func perform(in window: BrowserWindowController) {
        let card = PrivacyReportCard()
        window.presentCard(card, .centered)
        if window.isIncognito {
            card.showIncognito()
            return
        }
        let profileID = window.currentSpace.profileID
        Task { [weak card] in
            let summary = await summary(profileID: profileID)
            card?.show(summary)
        }
    }
}
