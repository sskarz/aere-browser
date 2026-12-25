//
//  AereStore+Privacy.swift
//  Aere Browser
//
//  (Privacy round 2026-12-10) Per-site privacy and media answers in `site_settings`: `autoplay` and `force_dark`
//  (v22), `https_upgrade`, `link_cleaning` and `cookie_banners` (v23). NULL means "follow the global setting".
//  These columns are written only here, each on its own (an UPSERT that sets one column), and a row is deleted
//  only when every column of it is NULL, so the Workspace's zoom / permission saves and these never wipe
//  each other (the Workspace's `saveSiteSettings` leaves these columns alone).
//

import Foundation

/// One per-site answer column of `site_settings` owned by the privacy features.
nonisolated enum PrivacySiteColumn: String, Sendable, CaseIterable {
    /// TEXT: 'allow' | 'blockAudio' | 'block' (`AutoplayPolicy.rawValue`).
    case autoplay
    /// INTEGER: 1 = dark, 0 = light (`PageLook`).
    case forceDark = "force_dark"
    /// INTEGER: 0 = never upgrade this site to https, 1 = upgrade even when the global switch is off.
    case httpsUpgrade = "https_upgrade"
    /// INTEGER: 0 = keep tracking parameters on this site's links, 1 = strip even when the global switch is off.
    case linkCleaning = "link_cleaning"
    /// INTEGER: 0 = leave this site's cookie banner alone, 1 = reject even when the global switch is off.
    case cookieBanners = "cookie_banners"

    var isText: Bool { self == .autoplay }
}

/// A stored per-site value: text for `autoplay`, a bool for the others.
nonisolated enum PrivacySiteValue: Sendable, Equatable {
    case text(String)
    case flag(Bool)

    var text: String? { if case .text(let value) = self { value } else { nil } }
    var flag: Bool? { if case .flag(let value) = self { value } else { nil } }
}

/// The privacy columns of one `site_settings` row (only the non-NULL ones).
nonisolated struct PrivacySiteRecord: Sendable, Equatable {
    var profileID: UUID
    var origin: String
    var values: [PrivacySiteColumn: PrivacySiteValue] = [:]
}

extension AereStore {
    /// Every row's non-NULL privacy columns. Columns the database doesn't have yet (an older schema) are skipped.
    func storedPrivacySiteSettings() async -> [PrivacySiteRecord] {
        await read([]) { db in
            let existing = try Self.siteSettingsColumns(db)
            let columns = PrivacySiteColumn.allCases.filter { existing.contains($0.rawValue) }
            guard !columns.isEmpty else { return [] }
            let list = columns.map(\.rawValue).joined(separator: ", ")
            let anyNotNull = columns.map { "\($0.rawValue) IS NOT NULL" }.joined(separator: " OR ")
            return try db.rows("SELECT profile_id, origin, \(list) FROM site_settings WHERE \(anyNotNull)") { row in
                guard let profileID = row.uuid(0), let origin = row.string(1) else { return nil }
                var record = PrivacySiteRecord(profileID: profileID, origin: origin)
                for (index, column) in columns.enumerated() {
                    let position = Int32(2 + index)
                    guard !row.isNull(position) else { continue }
                    if column.isText {
                        if let text = row.string(position) { record.values[column] = .text(text) }
                    } else {
                        record.values[column] = .flag(row.bool(position))
                    }
                }
                return record.values.isEmpty ? nil : record
            }
        }
    }

    /// Sets (or clears, with nil) one privacy column of a site; deletes the row when nothing is left in it.
    func savePrivacySiteValue(_ value: PrivacySiteValue?, column: PrivacySiteColumn, profileID: UUID, origin: String) {
        write("savePrivacySiteValue") { db in
            let sqlValue: SQLiteValue = switch value {
            case .text(let text): .text(text)
            case .flag(let flag): .bool(flag)
            case nil: .null
            }
            let name = column.rawValue
            if value == nil {
                try db.run("UPDATE site_settings SET \(name) = NULL WHERE profile_id = ? AND origin = ?",
                           [.uuid(profileID), .text(origin)])
                try Self.deleteSiteRowIfEmpty(db, profileID: profileID, origin: origin)
            } else {
                try db.run("""
                    INSERT INTO site_settings(profile_id, origin, \(name)) VALUES (?, ?, ?)
                    ON CONFLICT(profile_id, origin) DO UPDATE SET \(name) = excluded.\(name)
                    """, [.uuid(profileID), .text(origin), sqlValue])
            }
        }
    }

    /// The column names `site_settings` has (an older schema lacks the newer ones).
    nonisolated static func siteSettingsColumns(_ db: SQLiteConnection) throws -> Set<String> {
        var names: Set<String> = []
        try db.query("SELECT name FROM pragma_table_info('site_settings')") { row in
            if let name = row.string(0) { names.insert(name) }
        }
        return names
    }

    /// (v34) Clears `force_dark` 0, and the rows that held nothing else.
    nonisolated static func forgetOldLightAnswers(_ db: SQLiteConnection) throws {
        let columns = try siteSettingsColumns(db)
        guard columns.contains("force_dark") else { return }
        let others = columns.subtracting(["profile_id", "origin", "force_dark"]).sorted().map { "\($0) IS NULL" }
        try db.run("DELETE FROM site_settings WHERE \((["force_dark = 0"] + others).joined(separator: " AND "))", [])
        try db.run("UPDATE site_settings SET force_dark = NULL WHERE force_dark = 0", [])
    }

    /// Deletes a `site_settings` row whose columns are all NULL (the Workspace's, the privacy and the pop-up ones).
    nonisolated static func deleteSiteRowIfEmpty(_ db: SQLiteConnection, profileID: UUID, origin: String) throws {
        let valueColumns = try siteSettingsColumns(db).subtracting(["profile_id", "origin"]).sorted()
        guard !valueColumns.isEmpty else { return }
        let allNull = valueColumns.map { "\($0) IS NULL" }.joined(separator: " AND ")
        try db.run("DELETE FROM site_settings WHERE profile_id = ? AND origin = ? AND \(allNull)",
                   [.uuid(profileID), .text(origin)])
    }
}
