//
//  AereStore+Reading.swift
//  Aere Browser
//
//  (2026-12-10 round 2, reading area) SQL of the reading features, as extensions of `AereStore` (its `write` / `read`
//  are internal): the Reading List (`reading_list`, schema v25) and Highlights (`highlights`, schema v26). Rows are
//  per profile and cascade with it. Nothing here runs on the main actor.
//

import Foundation

// MARK: - Reading List

extension AereStore {
    /// A profile's Reading List, newest first.
    func readingListItems(profileID: UUID) async -> [ReadingListRecord] {
        await read([]) { db in
            try db.rows("""
                SELECT id, profile_id, url, title, excerpt, added_at, read_at, archive_path
                FROM reading_list WHERE profile_id = ? ORDER BY added_at DESC, id
                """, [.uuid(profileID)], Self.readingListRecord)
        }
    }

    /// One item by id (nil when it is gone).
    func readingListItem(id: UUID) async -> ReadingListRecord? {
        await read(nil) { db in
            try db.rows("""
                SELECT id, profile_id, url, title, excerpt, added_at, read_at, archive_path
                FROM reading_list WHERE id = ?
                """, [.uuid(id)], Self.readingListRecord).first
        }
    }

    /// The profile's item for exactly this address, if it already has one.
    func readingListItem(profileID: UUID, url: String) async -> ReadingListRecord? {
        await read(nil) { db in
            try db.rows("""
                SELECT id, profile_id, url, title, excerpt, added_at, read_at, archive_path
                FROM reading_list WHERE profile_id = ? AND url = ? ORDER BY added_at DESC LIMIT 1
                """, [.uuid(profileID), .text(url)], Self.readingListRecord).first
        }
    }

    /// Every item's saved-copy path (relative to the storage root), all profiles.
    func readingListArchivePaths() async -> [UUID: String] {
        await read([:]) { db in
            var paths: [UUID: String] = [:]
            try db.query("SELECT id, archive_path FROM reading_list WHERE archive_path IS NOT NULL") { row in
                if let id = row.uuid(0), let path = row.string(1) { paths[id] = path }
            }
            return paths
        }
    }

    /// Adds an item or replaces the one with the same id.
    func saveReadingListItem(_ record: ReadingListRecord) {
        write("saveReadingListItem", changesShelf: true) { db in
            try db.run("""
                INSERT INTO reading_list(id, profile_id, url, title, excerpt, added_at, read_at, archive_path)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET url = excluded.url, title = excluded.title, excerpt = excluded.excerpt,
                    added_at = excluded.added_at, read_at = excluded.read_at, archive_path = excluded.archive_path
                """, [.uuid(record.id), .uuid(record.profileID), .text(record.url), .text(record.title),
                      .text(record.excerpt), .date(record.addedAt), .optionalDate(record.readAt),
                      .optionalText(record.archivePath)])
        }
    }

    /// Marks an item read (a date) or unread (nil).
    func setReadingListReadAt(_ date: Date?, id: UUID) {
        write("setReadingListReadAt", changesShelf: true) { db in
            try db.run("UPDATE reading_list SET read_at = ? WHERE id = ?", [.optionalDate(date), .uuid(id)])
        }
    }

    /// Forgets the saved copies of these items (their files were dropped by the size cap or went missing).
    func clearReadingListArchives(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        write("clearReadingListArchives") { db in
            try db.transaction {
                for id in ids {
                    try db.run("UPDATE reading_list SET archive_path = NULL WHERE id = ?", [.uuid(id)])
                }
            }
        }
    }

    func deleteReadingListItem(id: UUID) {
        write("deleteReadingListItem", changesShelf: true) { db in
            try db.run("DELETE FROM reading_list WHERE id = ?", [.uuid(id)])
        }
    }

    nonisolated static func readingListRecord(_ row: SQLiteRow) -> ReadingListRecord? {
        guard let id = row.uuid(0), let profileID = row.uuid(1), let url = row.string(2) else { return nil }
        return ReadingListRecord(id: id, profileID: profileID, url: url, title: row.string(3) ?? "",
                                 excerpt: row.string(4) ?? "", addedAt: row.date(5), readAt: row.optionalDate(6),
                                 archivePath: row.string(7))
    }
}

// MARK: - Highlights

extension AereStore {
    nonisolated static let highlightColumns =
        "id, profile_id, page_key, url, page_title, text, prefix, suffix, color, note, created_at"

    nonisolated static func highlightRecord(_ row: SQLiteRow) -> HighlightRecord? {
        guard let id = row.uuid(0), let profileID = row.uuid(1), let key = row.string(2), let url = row.string(3),
              let text = row.string(5) else { return nil }
        return HighlightRecord(id: id, profileID: profileID, pageKey: key, url: url, pageTitle: row.string(4) ?? "",
                               text: text, prefix: row.string(6) ?? "", suffix: row.string(7) ?? "",
                               color: HighlightColor.parse(row.string(8)), note: row.string(9) ?? "",
                               createdAt: row.date(10))
    }

    /// The highlights of one page (oldest first: the order they were made in).
    func highlights(profileID: UUID, pageKey: String) async -> [HighlightRecord] {
        await read([]) { db in
            try db.rows("SELECT \(Self.highlightColumns) FROM highlights WHERE profile_id = ? AND page_key = ? ORDER BY created_at, id",
                        [.uuid(profileID), .text(pageKey)], Self.highlightRecord)
        }
    }

    /// Every highlight of a profile, newest first (the Library).
    func highlights(profileID: UUID) async -> [HighlightRecord] {
        await read([]) { db in
            try db.rows("SELECT \(Self.highlightColumns) FROM highlights WHERE profile_id = ? ORDER BY created_at DESC, id",
                        [.uuid(profileID)], Self.highlightRecord)
        }
    }

    /// Inserts or replaces one highlight (a new one, a colour or a note change).
    func saveHighlight(_ record: HighlightRecord) {
        write("saveHighlight", changesShelf: true) { db in try Self.upsertHighlight(record, in: db) }
    }

    nonisolated static func upsertHighlight(_ record: HighlightRecord, in db: SQLiteConnection) throws {
        try db.run("""
            INSERT INTO highlights(\(highlightColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET profile_id = excluded.profile_id, page_key = excluded.page_key, url = excluded.url,
                page_title = excluded.page_title, text = excluded.text, prefix = excluded.prefix,
                suffix = excluded.suffix, color = excluded.color, note = excluded.note
            """, [.uuid(record.id), .uuid(record.profileID), .text(record.pageKey), .text(record.url),
                  .text(record.pageTitle), .text(record.text), .text(record.prefix), .text(record.suffix),
                  .text(record.color.rawValue), .text(record.note), .date(record.createdAt)])
    }

    /// A new colour or note, only while it is there.
    func updateHighlight(id: UUID, color: HighlightColor, note: String) {
        write("updateHighlight", changesShelf: true) { db in
            try db.run("UPDATE highlights SET color = ?, note = ? WHERE id = ?", [.text(color.rawValue), .text(note), .uuid(id)])
        }
    }

    func deleteHighlight(id: UUID) {
        write("deleteHighlight", changesShelf: true) { db in
            try db.run("DELETE FROM highlights WHERE id = ?", [.uuid(id)])
        }
    }

    /// Rows of a profile (tests and the profile-isolation checks).
    func highlightCount(profileID: UUID) async -> Int {
        await read(0) { db in
            try db.scalarInt("SELECT COUNT(*) FROM highlights WHERE profile_id = ?", [.uuid(profileID)])
        }
    }
}
