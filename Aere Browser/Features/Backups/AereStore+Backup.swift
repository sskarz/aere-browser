//
//  AereStore+Backup.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, local backups) A consistent copy of the database taken on the store's own serial queue:
//  every write enqueued before it is in the copy, every write after it is not, and the main actor never waits.
//

import Foundation

extension AereStore {
    /// (Sync) The person's other devices, with what is open on them (`SyncOpenTabs`): nothing for a backup to keep, where Clear History and
    /// Forget This Site couldn't reach it. A restore turns sync off anyway, and it learns them anew.
    nonisolated static let forgetDevices = "DELETE FROM sync_records WHERE name LIKE 'mac.%'"

    /// Writes a snapshot of the database to `destination` with `VACUUM INTO` (a single read transaction, so it is
    /// consistent with in-flight writes: it holds a point in time, never half of a batch) and reports what it holds.
    /// The counts are read on the same queue turn, so they describe the snapshot exactly. (#1213)
    func snapshot(to destination: URL) async -> Result<DatabaseSnapshotInfo, BackupError> {
        let path = destination.path
        return await read(Result<DatabaseSnapshotInfo, BackupError>.failure(.storeUnavailable)) { db in
            do {
                try? FileManager.default.removeItem(atPath: path)
                let info = DatabaseSnapshotInfo(
                    schemaVersion: try db.scalarInt("PRAGMA user_version"),
                    spaces: try db.scalarInt("SELECT COUNT(*) FROM spaces"),
                    notes: try db.scalarInt("SELECT COUNT(*) FROM notes"),
                    easels: try db.scalarInt("SELECT COUNT(*) FROM easels"))
                try db.execute("VACUUM INTO '\(path.replacingOccurrences(of: "'", with: "''"))'")
                if try db.scalarInt("SELECT COUNT(*) FROM sync_records WHERE name LIKE 'mac.%'") > 0 {
                    let copy = try SQLiteConnection(url: destination)
                    defer { copy.close() }
                    // (Overwritten, not only let go of: the words would still be in the file.)
                    try copy.execute("PRAGMA secure_delete = ON")
                    try copy.run(Self.forgetDevices)
                }
                return .success(info)
            } catch {
                return .failure(.snapshotFailed(String(describing: error)))
            }
        }
    }
}
