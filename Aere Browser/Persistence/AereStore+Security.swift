//
//  AereStore+Security.swift
//  Aere Browser
//
//  (2026-12-10 round 2, security area) Store methods of the security features.
//
//  • Pop-ups per site (stream popups-and-report): `site_settings.popups` (v24), 1 = allow pop-ups, 0 = block without a
//    notice, NULL = the default (block and notify). Written only here, one column at a time (an UPSERT that sets
//    `popups`), and a row is deleted only when every column of it is NULL, so the Workspace's zoom / permission saves
//    and the privacy answers never wipe it (and it never wipes them).
//  • Privacy Report (stream popups-and-report): `privacy_report` (v27), blocked-tracker counts per profile, local day
//    ('yyyy-MM-dd'), first-party site and tracker (both registrable domains). Counts are added in batches (one
//    transaction per flush); a batch for a profile that no longer exists is dropped by the foreign key guard.
//

import Foundation

/// One stored pop-up answer.
nonisolated struct PopupSiteRecord: Sendable, Equatable {
    var profileID: UUID
    var site: String
    var allow: Bool
}

/// One `privacy_report` row.
nonisolated struct PrivacyReportRow: Sendable, Equatable, Hashable {
    var day: String
    var site: String
    var tracker: String
    var count: Int
}

/// A count to add to `privacy_report`.
nonisolated struct PrivacyReportIncrement: Sendable, Equatable, Hashable {
    var profileID: UUID
    var day: String
    var site: String
    var tracker: String
}

extension AereStore {
    // MARK: Pop-ups per site

    /// Every stored pop-up answer (none before schema v24).
    func storedPopupAnswers() async -> [PopupSiteRecord] {
        await read([]) { db in
            guard try Self.siteSettingsHasPopups(db) else { return [] }
            return try db.rows("SELECT profile_id, origin, popups FROM site_settings WHERE popups IS NOT NULL") { row in
                guard let profileID = row.uuid(0), let site = row.string(1) else { return nil }
                return PopupSiteRecord(profileID: profileID, site: site, allow: row.bool(2))
            }
        }
    }

    /// Sets (true = allow, false = block without a notice) or clears (nil) a site's pop-up answer; a row left with
    /// nothing in it is deleted.
    func savePopupAnswer(_ allow: Bool?, profileID: UUID, site: String) {
        write("savePopupAnswer") { db in
            guard try Self.siteSettingsHasPopups(db) else { return }
            let key: [SQLiteValue] = [.uuid(profileID), .text(site)]
            if let allow {
                try db.run("""
                    INSERT INTO site_settings(profile_id, origin, popups) VALUES (?, ?, ?)
                    ON CONFLICT(profile_id, origin) DO UPDATE SET popups = excluded.popups
                    """, key + [.bool(allow)])
            } else {
                try db.run("UPDATE site_settings SET popups = NULL WHERE profile_id = ? AND origin = ?", key)
                try Self.deleteSiteRowIfEmpty(db, profileID: profileID, origin: site)
            }
        }
    }

    private nonisolated static func siteSettingsHasPopups(_ db: SQLiteConnection) throws -> Bool {
        var found = false
        try db.query("SELECT name FROM pragma_table_info('site_settings')") { row in
            if row.string(0) == "popups" { found = true }
        }
        return found
    }

    /// Deletes a `site_settings` row whose every value column is NULL.
    private nonisolated static func deleteSiteRowIfEmpty(_ db: SQLiteConnection, profileID: UUID, origin: String) throws {
        var columns: Set<String> = []
        try db.query("SELECT name FROM pragma_table_info('site_settings')") { row in
            if let name = row.string(0) { columns.insert(name) }
        }
        let values = columns.subtracting(["profile_id", "origin"]).sorted()
        guard !values.isEmpty else { return }
        let allNull = values.map { "\($0) IS NULL" }.joined(separator: " AND ")
        try db.run("DELETE FROM site_settings WHERE profile_id = ? AND origin = ? AND \(allNull)",
                   [.uuid(profileID), .text(origin)])
    }

    // MARK: Privacy Report

    /// Adds `counts` in one transaction. Rows of a profile that no longer exists are skipped (never re-created).
    func addPrivacyReportCounts(_ counts: [PrivacyReportIncrement: Int]) {
        guard !counts.isEmpty else { return }
        let entries = counts.filter { $0.value > 0 }.map { ($0.key, $0.value) }
        write("addPrivacyReportCounts") { db in
            try db.transaction {
                for (key, count) in entries {
                    try db.run("""
                        INSERT INTO privacy_report(profile_id, day, site, tracker, count)
                        SELECT ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM profiles WHERE id = ?)
                        ON CONFLICT(profile_id, day, site, tracker) DO UPDATE SET count = count + excluded.count
                        """, [.uuid(key.profileID), .text(key.day), .text(key.site), .text(key.tracker), .int(count),
                              .uuid(key.profileID)])
                }
            }
        }
    }

    /// A profile's rows from `sinceDay` on ('yyyy-MM-dd', compared as text).
    func privacyReportRows(profileID: UUID, sinceDay: String) async -> [PrivacyReportRow] {
        await read([]) { db in
            try db.rows("""
                SELECT day, site, tracker, count FROM privacy_report WHERE profile_id = ? AND day >= ?
                """, [.uuid(profileID), .text(sinceDay)]) { row in
                guard let day = row.string(0), let site = row.string(1), let tracker = row.string(2) else { return nil }
                return PrivacyReportRow(day: day, site: site, tracker: tracker, count: row.int(3))
            }
        }
    }

    /// Deletes rows older than `beforeDay` (every profile).
    func prunePrivacyReport(beforeDay: String) {
        write("prunePrivacyReport") { db in
            try db.run("DELETE FROM privacy_report WHERE day < ?", [.text(beforeDay)])
        }
    }

    /// Clear Browsing Data: a profile's whole report (nil: every profile's).
    func clearPrivacyReport(profileID: UUID?) {
        write("clearPrivacyReport") { db in
            if let profileID {
                try db.run("DELETE FROM privacy_report WHERE profile_id = ?", [.uuid(profileID)])
            } else {
                try db.run("DELETE FROM privacy_report")
            }
        }
    }

    /// Forget This Site: the rows where `site` (a registrable domain) is the first-party site or the tracker, its
    /// subdomains included.
    func forgetPrivacyReportSite(_ site: String, profileID: UUID) {
        let pattern = "%." + site.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        write("forgetPrivacyReportSite") { db in
            try db.run("""
                DELETE FROM privacy_report WHERE profile_id = ? AND (site = ? OR tracker = ?
                    OR site LIKE ? ESCAPE '\\' OR tracker LIKE ? ESCAPE '\\')
                """, [.uuid(profileID), .text(site), .text(site), .text(pattern), .text(pattern)])
        }
    }
}
