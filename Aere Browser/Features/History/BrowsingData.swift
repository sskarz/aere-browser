//
//  BrowsingData.swift
//  Aere Browser
//
//  "Clear Browsing Data": how far back, and what counts as which kind of data.
//  The iPhone app uses this file too (docs/features/iphone-browser.md): only Foundation and WebKit in here.
//

import Foundation
import WebKit

nonisolated enum BrowsingDataRange: String, CaseIterable, Sendable {
    case lastHour, today, todayAndYesterday, all

    var title: String {
        switch self {
        case .lastHour: "Last Hour"
        case .today: "Today"
        case .todayAndYesterday: "Today and Yesterday"
        case .all: "All History"
        }
    }

    /// The earliest moment cleared (nil: everything).
    func since(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .lastHour: now.addingTimeInterval(-3600)
        case .today: calendar.startOfDay(for: now)
        case .todayAndYesterday: calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))
        case .all: nil
        }
    }
}

extension WKWebsiteDataStore {
    /// What "Cached files" removes.
    static let cachedFileTypes: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                               WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeFetchCache]

    /// Everything else WebKit keeps for a site ("Cookies and site data"): cookies, local and session storage,
    /// IndexedDB, WebSQL, service workers, file system, media keys, hash salts…
    static var siteDataTypes: Set<String> { allWebsiteDataTypes().subtracting(cachedFileTypes) }
}
