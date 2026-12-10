//
//  AereStore+Apps.swift
//  Aere Browser
//
//  (Apps 2026-12-10) Store methods of the apps area. Web apps ("Add to Dock…", schema v28 `web_apps`): one row per
//  app, keyed by profile (deleting the profile drops its rows by cascade; its icon files and launchers are removed by
//  `WebAppCenter.profileWasDeleted`).
//

import Foundation

/// One web app as stored. `iconPath` is relative to the storage root (`WebApps/<profile>/<id>.png`), `launcherPath`
/// is the launcher bundle's absolute path (outside the storage root), both nil when there is none.
nonisolated struct WebAppRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    var name: String
    var startURL: URL
    var scope: URL
    /// "#rrggbb" (lower case), or nil for the paper strip.
    var themeColor: String?
    var iconPath: String?
    var launcherPath: String?
    var createdAt: Date
}

extension AereStore {
    /// Inserts or replaces a web app.
    func saveWebApp(_ app: WebAppRecord) {
        write("saveWebApp") { db in
            try db.run("""
                INSERT INTO web_apps(id, profile_id, name, start_url, scope, theme_color, icon_path, launcher_path, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, start_url = excluded.start_url, scope = excluded.scope,
                    theme_color = excluded.theme_color, icon_path = excluded.icon_path, launcher_path = excluded.launcher_path
                """, [.uuid(app.id), .uuid(app.profileID), .text(app.name), .text(app.startURL.absoluteString),
                      .text(app.scope.absoluteString), .optionalText(app.themeColor), .optionalText(app.iconPath),
                      .optionalText(app.launcherPath), .date(app.createdAt)])
        }
    }

    func deleteWebApp(_ id: UUID) {
        write("deleteWebApp") { db in
            try db.run("DELETE FROM web_apps WHERE id = ?", [.uuid(id)])
        }
    }

    /// Every stored web app, oldest first. Rows whose addresses don't parse are left out.
    func webApps() async -> [WebAppRecord] {
        await read([]) { db in
            try db.rows("""
                SELECT id, profile_id, name, start_url, scope, theme_color, icon_path, launcher_path, created_at
                FROM web_apps ORDER BY created_at, id
                """) { row -> WebAppRecord? in
                guard let id = row.uuid(0), let profileID = row.uuid(1), let name = row.string(2),
                      let start = row.string(3).flatMap(URL.init(string:)), let scope = row.string(4).flatMap(URL.init(string:))
                else { return nil }
                return WebAppRecord(id: id, profileID: profileID, name: name, startURL: start, scope: scope,
                                    themeColor: row.string(5), iconPath: row.string(6), launcherPath: row.string(7),
                                    createdAt: row.date(8))
            }
        }
    }
}
