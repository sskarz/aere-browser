//
//  TodayArchiveSetting.swift
//  Aere Browser
//
//  (2026-12-13) Settings ▸ Tabs & Spaces ▸ "Archive Today tabs after": 12 hours (the default, and the only choice
//  before), 1 day, 1 week, 1 month or Never. Pinned tabs and Favorites are never archived, whatever the choice.
//
//  Applying a change (`Workspace.setArchiveClock`): the next sweep (within 5 minutes) uses the new time against each
//  Today item's last use. A LONGER time (or Never) only keeps items longer. A SHORTER time never archives a pile of tabs
//  at once: the moment it changes is stored (`aere.tabs.archiveClockStart`) and items already open count the new time
//  from that moment or from their last use, whichever is later (so 1 week → 12 hours archives nothing for 12 hours,
//  then each tab 12 hours after its last use or the change). Items opened or used after the change are unaffected.
//
//  `--archive-threshold-seconds=N` (tests) shortens only the default choice; the other choices are their real lengths.
//

import Foundation

nonisolated enum TodayArchiveAfter: String, CaseIterable, Sendable {
    case twelveHours, oneDay, oneWeek, oneMonth, never

    /// Seconds a Today item may sit unused (nil: never archived). A month is 30 days.
    var seconds: TimeInterval? {
        switch self {
        case .twelveHours: 12 * 3600
        case .oneDay: 24 * 3600
        case .oneWeek: 7 * 24 * 3600
        case .oneMonth: 30 * 24 * 3600
        case .never: nil
        }
    }

    /// The picker's label.
    var label: String {
        switch self {
        case .twelveHours: "12 hours"
        case .oneDay: "1 day"
        case .oneWeek: "1 week"
        case .oneMonth: "1 month"
        case .never: "Never"
        }
    }

    /// The Workspace's archive threshold for this choice (0 = never). The default choice uses the launch's value
    /// (12 h, or a test's `--archive-threshold-seconds`).
    func threshold(launchDefault: TimeInterval) -> TimeInterval {
        self == .twelveHours ? launchDefault : (seconds ?? 0)
    }
}

extension AereSettings {
    static let todayArchiveAfterKey = "aere.tabs.archiveTodayAfter"
    static let todayArchiveClockStartKey = "aere.tabs.archiveClockStart"

    /// The chosen time (unknown stored values: the default).
    var todayArchiveAfter: TodayArchiveAfter {
        defaults.string(forKey: Self.todayArchiveAfterKey).flatMap(TodayArchiveAfter.init(rawValue:)) ?? .twelveHours
    }

    /// When the time was last shortened (nil: never). Kept when it is made longer again: it only ever delays.
    var todayArchiveClockStart: Date? {
        let stored = defaults.double(forKey: Self.todayArchiveClockStartKey)
        return stored > 0 && stored.isFinite ? Date(timeIntervalSinceReferenceDate: stored) : nil
    }

    func setTodayArchiveAfter(_ choice: TodayArchiveAfter, now: Date = Date()) {
        let old = todayArchiveAfter
        guard choice != old else { return }
        let oldSeconds = old.seconds ?? .infinity
        let newSeconds = choice.seconds ?? .infinity
        if newSeconds < oldSeconds {
            // Shorter: items already open get the new time from now (no mass archive).
            defaults.set(now.timeIntervalSinceReferenceDate, forKey: Self.todayArchiveClockStartKey)
        }
        if choice == .twelveHours {
            defaults.removeObject(forKey: Self.todayArchiveAfterKey)
        } else {
            defaults.set(choice.rawValue, forKey: Self.todayArchiveAfterKey)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
