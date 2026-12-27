//
//  AereStore+Sync.swift
//  Aere Browser
//
//  (Sync, schema v33) `sync_records` holds the `SyncLedger`, `sync_state` what else sync has to remember: its settings and
//  where CloudKit's engine is. They are in the same database as the tabs, so a backup or a copy of it always fits together.
//  And the Reading List, highlights and notes as `SyncMacShelf` reads and writes them.
//

import Foundation
import os

extension AereStore {
    /// Writes changed records and, in the same step, state (nil: forget it).
    func saveSync(_ records: [SyncRecord], dropped: Set<String> = [], state: [String: Data?] = [:]) {
        guard !records.isEmpty || !dropped.isEmpty || !state.isEmpty else { return }
        write("saveSync") { [self] db in
            // What couldn't be written a moment ago isn't here, whatever the ledger thought: or the next launch would take it for deleted.
            let failed = shelfFailures.withLock { $0.names }
            try db.transaction {
                for name in dropped { try db.run("DELETE FROM sync_records WHERE name = ?", [.text(name)]) }
                for var record in records {
                    if !failed.isEmpty, let kind = record.kind, failed.contains(kind.recordName(record.localID)) {
                        // (One that couldn't be deleted is still here.)
                        record.isHere = record.payload.isDeleted
                        if !record.isHere { record.applied = [:] }
                    }
                    try db.run("""
                        INSERT OR REPLACE INTO sync_records(name, local_id, payload, applied, is_here, server, needs_upload)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, [.text(record.name), .text(record.localID), .blob(record.payload.encoded),
                              .blob(try JSONEncoder().encode(record.applied)), .bool(record.isHere), .optionalBlob(record.server),
                              .bool(record.needsUpload)])
                }
                for (key, value) in state {
                    if let value {
                        try db.run("INSERT OR REPLACE INTO sync_state(key, value) VALUES (?, ?)", [.text(key), .blob(value)])
                    } else {
                        try db.run("DELETE FROM sync_state WHERE key = ?", [.text(key)])
                    }
                }
            }
        }
    }

    func syncRecords() async -> [SyncRecord] {
        await read([]) { db in
            try db.rows("SELECT name, local_id, payload, applied, is_here, server, needs_upload FROM sync_records") { row in
                guard let name = row.string(0), let localID = row.string(1), let payload = row.data(2).flatMap(SyncPayload.decode) else { return nil }
                var record = SyncRecord(name: name, localID: localID, payload: payload)
                record.applied = row.data(3).flatMap { try? JSONDecoder().decode([String: SyncRecord.Applied].self, from: $0) } ?? [:]
                record.isHere = row.bool(4)
                record.server = row.data(5)
                record.needsUpload = row.bool(6)
                return record
            }
        }
    }

    func syncState() async -> [String: Data] {
        await read([:]) { db in
            Dictionary(try db.rows("SELECT key, value FROM sync_state") { row in row.string(0).flatMap { key in row.data(1).map { (key, $0) } } },
                       uniquingKeysWith: { a, _ in a })
        }
    }

    /// Sync starts over: this Mac has never met iCloud.
    func forgetSync() {
        write("forgetSync") { db in
            try db.transaction {
                try db.run("DELETE FROM sync_records")
                try db.run("DELETE FROM sync_state")
            }
        }
    }
}

// MARK: - Reading List, highlights and notes

extension AereStore {
    /// Every profile's, as sync sees them. Nil: they couldn't be read, which isn't the same as none.
    func shelf() async -> [SyncEntity]? {
        await read(nil) { db in
            var all: [SyncEntity] = try db.rows("SELECT id, profile_id, url, title, excerpt, added_at, read_at, archive_path FROM reading_list") { row in
                Self.readingListRecord(row).flatMap(ShelfPage.init)?.entity
            }
            all += try db.rows("SELECT \(Self.highlightColumns) FROM highlights") { row in Self.highlightRecord(row).flatMap(ShelfMark.init)?.entity }
            all += try db.rows("""
                SELECT id, profile_id, body, created_at, updated_at,
                       EXISTS(SELECT 1 FROM sidebar_items s WHERE s.id = notes.id) OR EXISTS(SELECT 1 FROM archived_tabs a WHERE a.id = notes.id AND a.kind = 'note')
                FROM notes
                """) { row -> SyncEntity? in
                guard let id = row.uuid(0), let profile = row.uuid(1) else { return nil }
                var entity = ShelfNote(id: id, profile: profile, body: row.data(2) ?? Data(), made: row.date(3), changed: row.date(4)).entity
                // On its way between the sidebar and the Library, or one that neither has: nothing is said about it.
                if !row.bool(5) { entity.isSilent = true }
                return entity
            }
            return all
        }
    }

    /// For `write`: `SyncCenter` hears that it isn't as the ledger thinks. (First that it has to be read again, then what: between the two nobody asks.)
    private func failed(_ kind: SyncKind, _ id: UUID) -> @Sendable () -> Void {
        { [self] in
            shelfChanged()
            shelfFailures.withLock { _ = $0.names.insert(kind.recordName(id.uuidString)) }
        }
    }

    /// Another device's page. The saved copy of one that is here already stays with it.
    func saveSyncedPage(_ record: ReadingListRecord) {
        write("saveSyncedPage", onFailure: failed(.page, record.id)) { db in
            try db.run("""
                INSERT INTO reading_list(id, profile_id, url, title, excerpt, added_at, read_at, archive_path)
                VALUES (?, ?, ?, ?, ?, ?, ?, NULL)
                ON CONFLICT(id) DO UPDATE SET archive_path = CASE WHEN url = excluded.url AND profile_id = excluded.profile_id THEN archive_path END,
                    profile_id = excluded.profile_id, url = excluded.url, title = excluded.title, excerpt = excluded.excerpt,
                    added_at = excluded.added_at, read_at = excluded.read_at
                """, [.uuid(record.id), .uuid(record.profileID), .text(record.url), .text(record.title), .text(record.excerpt),
                      .date(record.addedAt), .optionalDate(record.readAt)])
        }
    }

    func deleteSyncedPage(_ id: UUID) {
        write("deleteSyncedPage", onFailure: failed(.page, id)) { db in try db.run("DELETE FROM reading_list WHERE id = ?", [.uuid(id)]) }
    }

    func saveSyncedHighlight(_ record: HighlightRecord) {
        write("saveSyncedHighlight", onFailure: failed(.mark, record.id)) { db in try Self.upsertHighlight(record, in: db) }
    }

    func deleteSyncedHighlight(_ id: UUID) {
        write("deleteSyncedHighlight", onFailure: failed(.mark, id)) { db in try db.run("DELETE FROM highlights WHERE id = ?", [.uuid(id)]) }
    }

    /// Another device's note, its text as it came. One that isn't in the sidebar is in the Library. `isNew`: written down here
    /// (the other version of a note), so sync has to hear of it.
    func saveSyncedNote(_ note: ShelfNote, isNew: Bool = false) {
        let again: @Sendable () -> Void = { [self] in shelfFailures.withLock { $0.notes.append(note) } }
        write("saveSyncedNote", changesShelf: isNew, onFailure: isNew ? again : failed(.note, note.id)) { db in
            let document = NoteDocument.decode(note.body) ?? NoteDocument()
            try db.transaction {
                try Self.upsertNote(db, id: note.id, profileID: note.profile, title: document.title, body: note.body, plainText: document.plainText,
                                    createdAt: note.made, updatedAt: note.changed)
                try db.run("""
                    INSERT INTO archived_tabs(id, profile_id, space_id, url, title, interaction_state, archived_at, last_active_at, kind)
                    SELECT ?, ?, NULL, NULL, ?, NULL, ?, ?, 'note' WHERE NOT EXISTS(SELECT 1 FROM sidebar_items WHERE id = ?)
                    ON CONFLICT(id) DO UPDATE SET profile_id = excluded.profile_id, title = excluded.title
                    """, [.uuid(note.id), .uuid(note.profile), .text(document.title), .date(note.changed), .date(note.changed), .uuid(note.id)])
            }
        }
    }

    /// The note as it is, as a new one in the Library.
    func keepCopy(ofNote id: UUID) {
        let copy = UUID()
        write("keepCopyOfNote", changesShelf: true) { db in
            try db.transaction {
                try db.run("""
                    INSERT INTO notes(id, profile_id, title, body, plain_text, created_at, updated_at)
                    SELECT ?, profile_id, title, body, plain_text, created_at, updated_at FROM notes WHERE id = ?
                    """, [.uuid(copy), .uuid(id)])
                try db.run("""
                    INSERT INTO archived_tabs(id, profile_id, space_id, url, title, interaction_state, archived_at, last_active_at, kind)
                    SELECT id, profile_id, NULL, NULL, title, NULL, updated_at, updated_at, 'note' FROM notes WHERE id = ?
                    """, [.uuid(copy)])
            }
        }
    }

    func deleteSyncedNote(_ id: UUID) {
        write("deleteSyncedNote", onFailure: failed(.note, id)) { db in
            try db.transaction {
                try db.run("DELETE FROM notes WHERE id = ?", [.uuid(id)])
                try db.run("DELETE FROM archived_tabs WHERE id = ? AND kind = 'note'", [.uuid(id)])
            }
        }
    }

    /// Sync goes off, and this Mac keeps everything it has: notes put away long ago, which only stayed because of sync, too. (Nothing if it wasn't on.)
    func keepNotesPutAway() {
        write("keepNotesPutAway") { db in
            try db.run("UPDATE archived_tabs SET space_id = NULL WHERE kind = 'note' AND EXISTS(SELECT 1 FROM sync_state WHERE key = 'on' AND value = ?)", [.blob(Data("1".utf8))])
        }
    }
}
