//
//  BackupHistory.swift
//  Aere Browser
//
//  (Owner 2026-12-24) Clear History and Forget This Site reach the backups too, and what a restore set aside (`Replaced-*`).
//  Each folder is worked on as a copy and swapped in whole, so a crash or a full disk leaves the old one as it was. A damaged
//  backup, which can't be restored, is left alone. `BackupCenter` does this in the background and finishes it at the next start.
//  (2026-12-26) So does what tabs saved of sent forms before Aere left it out (`SavedTabState`), once.
//

import Foundation
import SQLite3

/// History that was cleared in Aere, for the backups to follow.
nonisolated struct HistoryClearing: Codable, Equatable, Sendable {
    enum Pages: Codable, Equatable, Sendable {
        /// Visited at or after the date (nil: all of them).
        case since(Date?)
        /// Of the site and its subdomains.
        case site(String)
    }

    var profileID: UUID
    var pages: Pages
    /// When it was cleared. Nothing of it is in a newer backup, but what was visited or imported since is.
    var date = Date()

    fileprivate func takes(_ page: URL, visited: Date) -> Bool {
        switch pages {
        case .since(let start): return visited >= start ?? .distantPast
        case .site(let site): return AereStore.host(of: page, isWithin: site)
        }
    }
}

nonisolated extension BackupFiles {
    /// Clears every backup and `Replaced-*` folder under `root`. False: one couldn't be written, so it has to be tried again.
    static func clear(_ clearing: HistoryClearing, inAllUnder root: URL, takenOff: BackupsTakenOff) -> Bool {
        change(allUnder: root, madeBefore: clearing.date) { try clear(clearing, in: $0, takenOff: takenOff) }
    }

    /// The same for what tabs saved of sent forms.
    static func cleanSavedTabs(inAllUnder root: URL, takenOff: BackupsTakenOff, now: Date = Date()) -> Bool {
        change(allUnder: root, madeBefore: now) { folder in
            let manifest = folder.lastPathComponent.hasPrefix(replacedPrefix) ? nil : try quickCheck(folder)
            try change(folder, manifest: manifest, takenOff: takenOff, database: cleanSavedTabs(inDatabase:))
        }
    }

    private static func change(allUnder root: URL, madeBefore date: Date, _ change: (URL) throws -> Void) -> Bool {
        guard FileManager.default.fileExists(atPath: root.path) else { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return false }
        // (What a crash in the middle of one left holds what was cleared.)
        for name in names where name.hasPrefix(stagingPrefix) { try? FileManager.default.removeItem(at: root.appendingPathComponent(name)) }
        // (And a backup that never got done. One that began since the clearing is being written.)
        for name in names where name.hasSuffix(".partial") && isBackupFolderName(String(name.dropLast(".partial".count))) {
            let url = root.appendingPathComponent(name)
            let began = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
            if let began, began < date { try? FileManager.default.removeItem(at: url) }
        }
        var isDone = true
        for name in names where isBackupFolderName(name) || name.hasPrefix(replacedPrefix) {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            do {
                try change(folder)
            } catch is BackupError {
                continue  // damaged
            } catch let error as SQLiteError where [SQLITE_ERROR, SQLITE_CORRUPT, SQLITE_NOTADB].contains(error.code & 0xFF) {
                continue  // damaged, or not a database of Aere's
            } catch {
                if FileManager.default.fileExists(atPath: folder.path) { isDone = false }
            }
        }
        return isDone
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// False: the folder held nothing of it and is as it was.
    @discardableResult
    static func clear(_ clearing: HistoryClearing, in folder: URL, takenOff: BackupsTakenOff, compressing: Bool = true) throws -> Bool {
        let name = folder.lastPathComponent
        var manifest: BackupManifest?
        /// The earliest and the latest it can be from.
        let made: (Date, Date)
        if name.hasPrefix(replacedPrefix) {
            // (The name is in the time zone the Mac was in then.)
            let named = date(fromFolderName: String(name.dropFirst(replacedPrefix.count))) ?? clearing.date
            let modified = modificationDate(of: folder) ?? named
            made = (min(named, modified), max(named, modified))
        } else {
            let read = try quickCheck(folder)
            manifest = read
            made = (read.created, read.created)
        }
        if made.0 > clearing.date { return false }
        // (A minute more: the name and the manifest have whole seconds, and the database is copied a little later.)
        if case .since(let start?) = clearing.pages, made.1.addingTimeInterval(60) < start { return false }
        return try change(folder, manifest: manifest, takenOff: takenOff, compressing: compressing,
                          database: { try clear(clearing, inDatabase: $0) }, settings: { try clear(clearing, inSettings: $0) })
    }

    /// Works on a copy and swaps it in. `database` and `settings` say whether they changed their file. False: neither did.
    @discardableResult
    private static func change(_ folder: URL, manifest: BackupManifest?, takenOff: BackupsTakenOff, compressing: Bool = true,
                               database changeDatabase: (URL) throws -> Bool, settings changeSettings: (URL) throws -> Bool = { _ in false }) throws -> Bool {
        let fileManager = FileManager.default
        // (Named like a restore's: `rotate` removes what a crash leaves.)
        let copy = folder.deletingLastPathComponent().appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: copy, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: copy) }
        for item in try fileManager.contentsOfDirectory(atPath: folder.path) {
            try fileManager.copyItem(at: folder.appendingPathComponent(item), to: copy.appendingPathComponent(item))
        }

        /// Whether the file is what the manifest says. What is damaged must not get a new checksum that says it is sound.
        func check(_ path: String) throws {
            guard let entry = manifest?.files.first(where: { $0.path == path }) else { return }
            guard try sha256(of: copy.appendingPathComponent(path)) == entry.sha256 else { throw BackupError.hashMismatch(path) }
        }
        let database = copy.appendingPathComponent(databaseName), settings = copy.appendingPathComponent(settingsName)
        var changed: [String] = []
        // (Never through a link: it would be another database's.)
        if fileManager.fileExists(atPath: database.path), ProtectedStorage.kind(of: database) == .item {
            try check(databaseName)
            if try changeDatabase(database) { changed.append(databaseName) }
        }
        if fileManager.fileExists(atPath: settings.path), manifest == nil || manifest?.files.contains(where: { $0.path == settingsName }) == true {
            try check(settingsName)
            if try changeSettings(settings) { changed.append(settingsName) }
        }
        guard !changed.isEmpty else { return false }

        if var updated = manifest {
            for path in changed {
                guard let index = updated.files.firstIndex(where: { $0.path == path }) else { continue }
                let url = copy.appendingPathComponent(path)
                updated.files[index].size = try size(of: url)
                updated.files[index].sha256 = try sha256(of: url)
            }
            try BackupManifest.encoder().encode(updated).write(to: copy.appendingPathComponent(BackupManifest.fileName), options: .atomic)
            changed.append(BackupManifest.fileName)
        }
        if compressing, changed.contains(databaseName) { compress(database) }
        // The old ones are deleted next: a power cut must not find the new ones half written.
        for path in changed { try writeThrough(copy.appendingPathComponent(path)) }
        let modified = modificationDate(of: folder)
        guard takenOff.swap(folder, with: copy) else { throw CocoaError(.fileWriteUnknown) }
        // (`rotate` goes by it for `Replaced-*`.)
        if let modified { try? fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: folder.path) }
        return true
    }

    /// Deletes the pages and, like Aere does, the Privacy Report's rows of the same days or site; then writes the database anew,
    /// so that nothing of them is left in its free pages or in the words of the search index.
    private static func clear(_ clearing: HistoryClearing, inDatabase url: URL) throws -> Bool {
        let db = try SQLiteConnection(url: url)
        defer { db.close() }
        let tables = Set(try db.rows("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.string(0) })
        let profile = SQLiteValue.uuid(clearing.profileID)
        var removed = 0
        func delete(_ sql: String, _ parameters: [SQLiteValue]) throws {
            try db.run(sql, parameters)
            removed += db.changes
        }
        try db.transaction {
            switch clearing.pages {
            case .since(let start):
                try delete("DELETE FROM history WHERE profile_id = ? AND last_visit_at >= ?", [profile, .date(start ?? .distantPast)])
                if tables.contains("privacy_report") {
                    try delete("DELETE FROM privacy_report WHERE profile_id = ? AND day >= ?",
                               [profile, .text(start.map { PrivacyReportRecorder.dayString($0) } ?? "")])
                }
            case .site(let site):
                let ids = try db.rows("SELECT id, url, last_visit_at FROM history WHERE profile_id = ?", [profile]) { row -> Int? in
                    guard let page = row.string(1).flatMap(URL.init(string:)), clearing.takes(page, visited: row.date(2)) else { return nil }
                    return row.int(0)
                }
                for id in ids { try delete("DELETE FROM history WHERE id = ?", [.int(id)]) }
                if tables.contains("privacy_report") {
                    let names = try db.rows("SELECT site FROM privacy_report WHERE profile_id = ?1 UNION SELECT tracker FROM privacy_report WHERE profile_id = ?1",
                                            [profile]) { $0.string(0) }
                    for name in names where SiteIdentity.host(name, isWithin: site) {
                        try delete("DELETE FROM privacy_report WHERE profile_id = ? AND (site = ? OR tracker = ?)", [profile, .text(name), .text(name)])
                    }
                }
            }
        }
        // (Sync) What a restore set aside still has them.
        if tables.contains("sync_records") { try delete(AereStore.forgetDevices, []) }
        guard removed > 0 else { return false }
        if tables.contains("history_fts") { try db.execute(AereStore.rebuildHistoryIndex) }
        try writeAnew(db, at: url)
        return true
    }

    private static func cleanSavedTabs(inDatabase url: URL) throws -> Bool {
        let db = try SQLiteConnection(url: url)
        defer { db.close() }
        guard try AereStore.cleanSavedTabs(AereStore.savedTabs(db), in: db) || db.scalarInt("PRAGMA freelist_count") > 0 else { return false }
        try writeAnew(db, at: url)
        return true
    }

    /// Closes the database and puts one without free pages in its place.
    private static func writeAnew(_ db: SQLiteConnection, at url: URL) throws {
        let written = url.appendingPathExtension("new")
        let schema = try db.scalarInt("PRAGMA user_version")
        try db.execute("VACUUM INTO '\(written.path.replacingOccurrences(of: "'", with: "''"))'")
        db.close()
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        try FileManager.default.moveItem(at: written, to: url)
        // (Not a `BackupError`, which says that the backup itself is damaged.)
        do { try checkDatabase(url, expectedSchema: schema) } catch { throw CocoaError(.fileWriteUnknown) }
    }

    /// The names opened without a search (`OpenedNameAddresses`), which are in the settings.
    private static func clear(_ clearing: HistoryClearing, inSettings url: URL) throws -> Bool {
        let key = OpenedNameAddresses.defaultsKey, profile = clearing.profileID.uuidString
        guard var settings = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any],
              var all = settings[key] as? [String: [String: Double]], let names = all[profile] else { return false }
        let kept = names.filter { origin, opened in
            guard let page = URL(string: origin) else { return false }
            return !clearing.takes(page, visited: Date(timeIntervalSinceReferenceDate: opened))
        }
        guard kept.count < names.count else { return false }
        all[profile] = kept.isEmpty ? nil : kept
        settings[key] = all.isEmpty ? nil : all
        try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0).write(to: url, options: .atomic)
        return true
    }
}
