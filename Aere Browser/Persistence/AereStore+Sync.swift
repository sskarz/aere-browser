//
//  AereStore+Sync.swift
//  Aere Browser
//
//  (Sync, schema v33) `sync_records` holds the `SyncLedger`, `sync_state` what else sync has to remember: its settings and
//  where CloudKit's engine is. They are in the same database as the tabs, so a backup or a copy of it always fits together.
//

import Foundation

extension AereStore {
    /// Writes changed records and, in the same step, state (nil: forget it).
    func saveSync(_ records: [SyncRecord], dropped: Set<String> = [], state: [String: Data?] = [:]) {
        guard !records.isEmpty || !dropped.isEmpty || !state.isEmpty else { return }
        write("saveSync") { db in
            try db.transaction {
                for name in dropped { try db.run("DELETE FROM sync_records WHERE name = ?", [.text(name)]) }
                for record in records {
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
