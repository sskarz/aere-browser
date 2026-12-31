//
//  AereStore+Artifacts.swift
//  Aere Browser
//
//  (Agent experience PR C, schema v32) Artifacts: finished things an agent made for the person to look at and keep (a
//  page, a doc, a diagram, an image). One row per artifact, one per version, and the person's comments (PR D). The
//  files themselves live on disk under `<storage>/Artifacts/<id>/v<n>/` (`ArtifactFiles`); these rows say what they are.
//

import Foundation

/// One stored artifact (see `AereArtifact` for what the fields mean).
nonisolated struct ArtifactRecord: Sendable, Equatable {
    var id: UUID
    var profileID: UUID
    var projectID: UUID?
    var chatKey: UUID
    var number: Int
    var title: String
    var kind: String
    var summary: String
    var madeBy: String
    var madeByAgent: String
    var latestVersion: Int
    var thumbnail: Data?
    var createdAt: Date
    var updatedAt: Date
    var basedOnArtifactID: UUID? = nil
    var basedOnVersion: Int? = nil
    var pinned: Bool = false
}

nonisolated struct ArtifactVersionRecord: Sendable, Equatable {
    var artifactID: UUID
    var version: Int
    var madeBy: String
    var madeByAgent: String
    var note: String
    var entry: String
    var bytes: Int
    var sha256: String
    var createdAt: Date
}

nonisolated struct ArtifactCommentRecord: Sendable, Equatable {
    var id: UUID
    var artifactID: UUID
    var version: Int
    /// JSON `{selector, text, nth, rect}`.
    var anchor: String
    var body: String
    /// draft | sent | done
    var state: String
    /// "t3" | "coordinator"
    var sentTo: String?
    var createdAt: Date
}

extension AereStore {
    /// The v32 tables (appended to `AereStore.migrations`).
    static func createArtifactTables(_ db: SQLiteConnection) throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS artifacts (
            id TEXT PRIMARY KEY,
            profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
            project_id TEXT,
            chat_key TEXT NOT NULL,
            number INTEGER NOT NULL,
            title TEXT NOT NULL,
            kind TEXT NOT NULL,
            summary TEXT NOT NULL DEFAULT '',
            made_by TEXT NOT NULL,
            made_by_agent TEXT NOT NULL,
            latest_version INTEGER NOT NULL,
            thumbnail BLOB,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            UNIQUE (profile_id, project_id, number)
        );
        -- (UNIQUE above takes every NULL project as a different one.)
        CREATE UNIQUE INDEX IF NOT EXISTS artifacts_chats_number ON artifacts (profile_id, number) WHERE project_id IS NULL;
        CREATE INDEX IF NOT EXISTS artifacts_project ON artifacts (project_id, updated_at DESC);
        CREATE TABLE IF NOT EXISTS artifact_versions (
            artifact_id TEXT NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
            version INTEGER NOT NULL,
            made_by TEXT NOT NULL,
            made_by_agent TEXT NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            entry TEXT NOT NULL,
            bytes INTEGER NOT NULL,
            sha256 TEXT NOT NULL,
            created_at REAL NOT NULL,
            PRIMARY KEY (artifact_id, version)
        );
        CREATE TABLE IF NOT EXISTS artifact_comments (
            id TEXT PRIMARY KEY,
            artifact_id TEXT NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
            version INTEGER NOT NULL,
            anchor TEXT NOT NULL,
            body TEXT NOT NULL,
            state TEXT NOT NULL,
            sent_to TEXT,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS artifact_comments_artifact ON artifact_comments (artifact_id);
        """)
    }

    /// v35 (Artifact standards Phase 1): optional `based_on` lineage columns on `artifacts`.
    nonisolated static func addArtifactLineageColumns(_ db: SQLiteConnection) throws {
        var existing = Set<String>()
        try db.query("SELECT name FROM pragma_table_info('artifacts')") { row in
            if let name = row.string(0) { existing.insert(name) }
        }
        if !existing.contains("based_on_artifact_id") {
            try db.execute("ALTER TABLE artifacts ADD COLUMN based_on_artifact_id TEXT;")
        }
        if !existing.contains("based_on_version") {
            try db.execute("ALTER TABLE artifacts ADD COLUMN based_on_version INTEGER;")
        }
    }

    /// v36 (Artifact standards Phase 2): optional `pinned` column on `artifacts`.
    nonisolated static func addArtifactPinnedColumn(_ db: SQLiteConnection) throws {
        var existing = Set<String>()
        try db.query("SELECT name FROM pragma_table_info('artifacts')") { row in
            if let name = row.string(0) { existing.insert(name) }
        }
        if !existing.contains("pinned") {
            try db.execute("ALTER TABLE artifacts ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0;")
        }
    }

    // MARK: Artifacts

    /// Writes the artifact's row, with `versions` (new ones) in the same step: never one without the other.
    func saveArtifact(_ record: ArtifactRecord, versions: [ArtifactVersionRecord] = []) {
        write("saveArtifact") { db in
            try db.transaction {
                try Self.upsert(record, in: db)
                for version in versions { try Self.upsert(version, in: db) }
            }
        }
    }

    private static func upsert(_ record: ArtifactRecord, in db: SQLiteConnection) throws {
        try db.run("""
        INSERT INTO artifacts (id, profile_id, project_id, chat_key, number, title, kind, summary, made_by,
                               made_by_agent, latest_version, thumbnail, created_at, updated_at,
                               based_on_artifact_id, based_on_version, pinned)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET title = excluded.title, summary = excluded.summary,
            latest_version = excluded.latest_version, thumbnail = excluded.thumbnail, updated_at = excluded.updated_at,
            pinned = excluded.pinned
        """, [.uuid(record.id), .uuid(record.profileID), record.projectID.map { .uuid($0) } ?? .null, .uuid(record.chatKey),
              .int(record.number), .text(record.title), .text(record.kind), .text(record.summary), .text(record.madeBy),
              .text(record.madeByAgent), .int(record.latestVersion), .optionalBlob(record.thumbnail),
              .date(record.createdAt), .date(record.updatedAt),
              .optionalUUID(record.basedOnArtifactID), record.basedOnVersion.map { .int($0) } ?? .null,
              .int(record.pinned ? 1 : 0)])
    }

    func setArtifactThumbnail(id: UUID, png: Data?) {
        write("setArtifactThumbnail") { db in
            try db.run("UPDATE artifacts SET thumbnail = ? WHERE id = ?", [.optionalBlob(png), .uuid(id)])
        }
    }

    func setArtifactPinned(id: UUID, pinned: Bool) {
        write("setArtifactPinned") { db in
            try db.run("UPDATE artifacts SET pinned = ? WHERE id = ?", [.int(pinned ? 1 : 0), .uuid(id)])
        }
    }

    /// Removes the artifact, its versions and comments (the files are `ArtifactFiles.remove`'s).
    func deleteArtifact(id: UUID) {
        write("deleteArtifact") { db in
            try db.transaction {
                try db.run("DELETE FROM artifact_comments WHERE artifact_id = ?", [.uuid(id)])
                try db.run("DELETE FROM artifact_versions WHERE artifact_id = ?", [.uuid(id)])
                try db.run("DELETE FROM artifacts WHERE id = ?", [.uuid(id)])
            }
        }
    }

    /// nil: they couldn't be read (so nothing may be concluded from one that is missing).
    func artifacts() async -> [ArtifactRecord]? {
        await read(nil) { db in
            var result: [ArtifactRecord] = []
            try db.query("""
            SELECT id, profile_id, project_id, chat_key, number, title, kind, summary, made_by, made_by_agent, latest_version,
                   thumbnail, created_at, updated_at, based_on_artifact_id, based_on_version, pinned
            FROM artifacts ORDER BY pinned DESC, updated_at DESC
            """) { row in
                guard let id = row.uuid(0), let profile = row.uuid(1), let chat = row.uuid(3) else { return }
                result.append(ArtifactRecord(id: id, profileID: profile, projectID: row.uuid(2), chatKey: chat, number: row.int(4),
                                             title: row.string(5) ?? "Artifact", kind: row.string(6) ?? "page",
                                             summary: row.string(7) ?? "", madeBy: row.string(8) ?? "chat",
                                             madeByAgent: row.string(9) ?? "", latestVersion: row.int(10),
                                             thumbnail: row.data(11), createdAt: row.date(12), updatedAt: row.date(13),
                                             basedOnArtifactID: row.uuid(14),
                                             basedOnVersion: row.isNull(15) ? nil : row.int(15),
                                             pinned: row.int(16) != 0))
            }
            return result
        }
    }

    // MARK: Versions

    private static func upsert(_ record: ArtifactVersionRecord, in db: SQLiteConnection) throws {
        try db.run("""
        INSERT OR REPLACE INTO artifact_versions (artifact_id, version, made_by, made_by_agent, note, entry, bytes, sha256,
                                                  created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """, [.uuid(record.artifactID), .int(record.version), .text(record.madeBy), .text(record.madeByAgent),
              .text(record.note), .text(record.entry), .int(record.bytes), .text(record.sha256), .date(record.createdAt)])
    }

    func deleteArtifactVersion(artifactID: UUID, version: Int) {
        write("deleteArtifactVersion") { db in
            try db.run("DELETE FROM artifact_versions WHERE artifact_id = ? AND version = ?", [.uuid(artifactID), .int(version)])
        }
    }

    func artifactVersions() async -> [ArtifactVersionRecord] {
        await read([]) { db in
            var result: [ArtifactVersionRecord] = []
            try db.query("""
            SELECT artifact_id, version, made_by, made_by_agent, note, entry, bytes, sha256, created_at
            FROM artifact_versions ORDER BY artifact_id, version
            """) { row in
                guard let id = row.uuid(0) else { return }
                result.append(ArtifactVersionRecord(artifactID: id, version: row.int(1), madeBy: row.string(2) ?? "chat",
                                                    madeByAgent: row.string(3) ?? "", note: row.string(4) ?? "",
                                                    entry: row.string(5) ?? "", bytes: row.int(6), sha256: row.string(7) ?? "",
                                                    createdAt: row.date(8)))
            }
            return result
        }
    }

    // MARK: Comments (PR D)

    func saveArtifactComment(_ record: ArtifactCommentRecord) {
        write("saveArtifactComment") { db in
            try db.run("""
            INSERT OR REPLACE INTO artifact_comments (id, artifact_id, version, anchor, body, state, sent_to, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, [.uuid(record.id), .uuid(record.artifactID), .int(record.version), .text(record.anchor), .text(record.body),
                  .text(record.state), .optionalText(record.sentTo), .date(record.createdAt)])
        }
    }

    func deleteArtifactComment(id: UUID) {
        write("deleteArtifactComment") { db in
            try db.run("DELETE FROM artifact_comments WHERE id = ?", [.uuid(id)])
        }
    }

    /// Nil: they couldn't be read.
    func artifactComments(artifactID: UUID) async -> [ArtifactCommentRecord]? {
        await read(nil) { db in
            var result: [ArtifactCommentRecord] = []
            try db.query("""
            SELECT id, artifact_id, version, anchor, body, state, sent_to, created_at
            FROM artifact_comments WHERE artifact_id = ? ORDER BY created_at
            """, [.uuid(artifactID)]) { row in
                guard let id = row.uuid(0), let artifact = row.uuid(1) else { return }
                result.append(ArtifactCommentRecord(id: id, artifactID: artifact, version: row.int(2), anchor: row.string(3) ?? "{}",
                                                    body: row.string(4) ?? "", state: row.string(5) ?? "draft",
                                                    sentTo: row.string(6), createdAt: row.date(7)))
            }
            return result
        }
    }
}
