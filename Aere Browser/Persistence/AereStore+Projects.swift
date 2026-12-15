//
//  AereStore+Projects.swift
//  Aere Browser
//
//  (Agents redesign PR 3, schema v31) A profile's projects: labels for agent work (a name, an icon, the folders agents
//  may work in, the coordinator agent), no longer Spaces. One row per project; folders are a small JSON list.
//

import Foundation

/// One stored project (see `AereProject` for what the fields mean).
nonisolated struct ProjectRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    var name: String
    /// "stamp:<shape>:<colour>" or "picture" (then `picture` holds the PNG).
    var icon: String
    var picture: Data?
    /// JSON: `[{"path": "/…", "mode": "ownCopy" | "inPlace", "isGit": true}]`.
    var folders: String
    var coordinator: String?
    var isArchived: Bool
    /// (Agent experience PR A, 2026-12-15) `projects.shows_finished` stays in the table (SQLite can't drop a column
    /// cheaply) but is no longer read: finished threads live in the threads panel's Resolved group. Written as false.
    var showsFinished: Bool
    var sortOrder: Int
    var createdAt: Date
}

extension AereStore {
    func saveProject(_ record: ProjectRecord) {
        write("saveProject") { db in
            try db.run("""
            INSERT INTO projects (id, profile_id, name, icon, picture, folders, coordinator, archived, shows_finished,
                                  sort_order, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, icon = excluded.icon, picture = excluded.picture,
                folders = excluded.folders, coordinator = excluded.coordinator, archived = excluded.archived,
                shows_finished = excluded.shows_finished, sort_order = excluded.sort_order
            """, [.uuid(record.id), .uuid(record.profileID), .text(record.name), .text(record.icon),
                  .optionalBlob(record.picture), .text(record.folders), .optionalText(record.coordinator),
                  .bool(record.isArchived), .bool(record.showsFinished), .int(record.sortOrder), .date(record.createdAt)])
        }
    }

    func deleteProject(id: UUID) {
        write("deleteProject") { db in
            try db.run("DELETE FROM projects WHERE id = ?", [.uuid(id)])
        }
    }

    func projects() async -> [ProjectRecord] {
        await read([]) { db in
            var result: [ProjectRecord] = []
            try db.query("""
            SELECT id, profile_id, name, icon, picture, folders, coordinator, archived, shows_finished, sort_order, created_at
            FROM projects ORDER BY sort_order, created_at
            """) { row in
                guard let id = row.uuid(0), let profile = row.uuid(1) else { return }
                result.append(ProjectRecord(id: id, profileID: profile, name: row.string(2) ?? "Project",
                                            icon: row.string(3) ?? "", picture: row.data(4), folders: row.string(5) ?? "[]",
                                            coordinator: row.string(6), isArchived: row.bool(7), showsFinished: row.bool(8),
                                            sortOrder: row.int(9), createdAt: row.date(10)))
            }
            return result
        }
    }

    /// (Migration) Waits for the writes queued so far (a project saved before its Space's folder is cleared).
    func projectsFlushed() async {
        _ = await read(0) { _ in 0 }
    }
}
