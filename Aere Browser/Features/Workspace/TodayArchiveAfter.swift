//
//  TodayArchiveAfter.swift
//  Aere Browser
//
//  How long a tab in Today may go unused before it is put away (`TodayArchiveSetting`). Aere Browser for iPhone uses this file too
//  (phone/BrowserKit, `PhoneClosed`): Foundation only.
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
