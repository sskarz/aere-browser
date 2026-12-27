//
//  PhoneStore.swift
//  AereBrowserKit
//
//  (iPhone browser) One small database on the phone: the sidebar, what sync agreed on, and History. The sidebar and sync's records are always
//  written together: read apart, a sidebar that is older or lost would look like tabs the person deleted, on every Mac.
//

import Foundation
import SQLite3

/// Everything it does runs on its own queue, in the order it was asked.
public nonisolated final class PhoneStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "aere.phone.store", qos: .userInitiated)
    private var database: SQLiteConnection?

    /// What was kept, or nil the first time and when it can't be read.
    struct Kept {
        var sidebar: PhoneSidebar
        /// Nil: there was none, or it can't be read.
        var shelf: PhoneShelf?
        var records: [SyncRecord]
        var state: [String: Data]
        var isWhole = true
    }

    /// What couldn't be written, the phone was full: it goes with the next. (Only on the queue.)
    private struct Unwritten {
        var sidebar: PhoneSidebar?
        var shelf: PhoneShelf?
        var records: [String: SyncRecord] = [:]
        var state: [String: Data?] = [:]
        var startsOver = false
    }
    private var unwritten = Unwritten()

    /// `folder`: nil keeps nothing (tests, the pretend Mac).
    public init(folder: URL?) {
        let folder = folder ?? FileManager.default.temporaryDirectory.appending(path: "aere-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if os(iOS)
        // Readable after the first unlock: a change from a Mac may come while the phone is locked.
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)
        #endif
        file = folder.appending(path: "browser.sqlite")
        open()
        cleanOldPlaces()
    }

    private let file: URL

    private func open() {
        do { database = try Self.open(file) } catch let error as SQLiteError where Self.isBeyondRepair(error) {
            // Put aside, not thrown away. Pinned tabs come back from iCloud.
            for end in ["", "-wal", "-shm"] {
                let old = URL(fileURLWithPath: file.path + end)
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: file.path + ".broken" + end))
                try? FileManager.default.moveItem(at: old, to: URL(fileURLWithPath: file.path + ".broken" + end))
            }
            database = try? Self.open(file)
        } catch {}
    }

    /// Nothing can be kept: the phone is full, wasn't unlocked since it started, or the file was written by a newer version.
    public var isBroken: Bool { queue.sync { database == nil } }

    /// Whether it can be read now and couldn't before. What was to be written meanwhile is forgotten: it didn't know what is in the file.
    func openAgain() -> Bool {
        queue.sync {
            guard database == nil else { return false }
            open()
            if database != nil {
                unwritten = Unwritten()
                cleanOldPlaces()
            }
            return database != nil
        }
    }

    private static func isBeyondRepair(_ error: SQLiteError) -> Bool { [SQLITE_CORRUPT, SQLITE_NOTADB].contains(error.code & 0xFF) }

    private struct TooNew: Error {}
    private static let version = 1

    private static func open(_ file: URL) throws -> SQLiteConnection {
        let db = try SQLiteConnection(url: file)
        try db.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA secure_delete = ON")
        let found = try db.scalarInt("PRAGMA user_version")
        guard found <= version else { throw TooNew() }
        if found == 0 {
            try db.transaction {
                // History is as the Mac has it (`AereStore`).
                try db.execute("""
                    CREATE TABLE kept(key TEXT PRIMARY KEY, value BLOB NOT NULL);
                    CREATE TABLE sync_records(name TEXT PRIMARY KEY, local_id TEXT NOT NULL, payload BLOB NOT NULL, applied BLOB NOT NULL,
                                              is_here INTEGER NOT NULL, server BLOB, needs_upload INTEGER NOT NULL);
                    CREATE TABLE history(id INTEGER PRIMARY KEY, profile_id TEXT NOT NULL, url TEXT NOT NULL, title TEXT NOT NULL DEFAULT '',
                                         visit_count INTEGER NOT NULL DEFAULT 1, last_visit_at REAL NOT NULL, frecency REAL NOT NULL DEFAULT 0, UNIQUE(profile_id, url));
                    CREATE INDEX history_frecency ON history(profile_id, frecency DESC);
                    CREATE INDEX history_recent ON history(profile_id, last_visit_at DESC);
                    CREATE VIRTUAL TABLE history_fts USING fts5(title, url, content='history', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
                    CREATE TRIGGER history_ai AFTER INSERT ON history BEGIN
                        INSERT INTO history_fts(rowid, title, url) VALUES (new.id, new.title, new.url);
                    END;
                    CREATE TRIGGER history_ad AFTER DELETE ON history BEGIN
                        INSERT INTO history_fts(history_fts, rowid, title, url) VALUES ('delete', old.id, old.title, old.url);
                    END;
                    CREATE TRIGGER history_au AFTER UPDATE OF title, url ON history BEGIN
                        INSERT INTO history_fts(history_fts, rowid, title, url) VALUES ('delete', old.id, old.title, old.url);
                        INSERT INTO history_fts(rowid, title, url) VALUES (new.id, new.title, new.url);
                    END;
                    PRAGMA user_version = 1;
                    """)
            }
        }
        return db
    }

    private func write(_ body: @escaping @Sendable (SQLiteConnection) throws -> Void) {
        queue.async { [self] in if let database { try? body(database) } }
    }

    private func read<Answer: Sendable>(_ otherwise: Answer, _ body: @escaping @Sendable (SQLiteConnection) throws -> Answer) async -> Answer {
        await withCheckedContinuation { done in
            queue.async { [self] in done.resume(returning: database.flatMap { try? body($0) } ?? otherwise) }
        }
    }

    /// Everything asked for so far is on the disk when this returns: the app is about to be stopped.
    public func finish() { queue.sync {} }

    // MARK: The sidebar and sync

    private static let sidebarKey = "sidebar", shelfKey = "shelf", statePrefix = "sync."

    /// Read once, before the first screen. When not all of it can be read, what sync knew is forgotten on the disk too: beside a new sidebar it
    /// would say that the person deleted everything else. The phone then joins again, which deletes nothing anywhere.
    func kept() -> Kept? {
        let kept = readKept()
        if kept?.isWhole != true { keep(nil, startsOver: true) }
        return kept
    }

    /// The Reading List, highlights and notes alone. Nil: there are none, or they can't be read. Then what is there is put aside before something takes its place.
    func keptShelf() -> PhoneShelf? {
        queue.sync {
            guard let database, let data = (try? database.rows("SELECT value FROM kept WHERE key = ?", [.text(Self.shelfKey)]) { $0.data(0) })?.first else { return nil }
            if let shelf = try? JSONDecoder().decode(PhoneShelf.self, from: data) { return shelf }
            try? database.run("INSERT OR REPLACE INTO kept(key, value) VALUES (?, ?)", [.text(Self.shelfKey + ".unreadable"), .blob(data)])
            return nil
        }
    }

    private func readKept() -> Kept? {
        let shelf = keptShelf()
        return queue.sync {
            guard let database, let data = try? database.rows("SELECT value FROM kept WHERE key = ?", [.text(Self.sidebarKey)], { $0.data(0) }).first,
                  let sidebar = try? JSONDecoder().decode(PhoneSidebar.self, from: data), sidebar.isSound else { return nil }
            var state: [String: Data] = [:]
            let hasState: Void? = try? database.query("SELECT key, value FROM kept") { row in
                if let key = row.string(0), key.hasPrefix(Self.statePrefix), let value = row.data(1) { state[String(key.dropFirst(Self.statePrefix.count))] = value }
            }
            var isWhole = true
            let records: [SyncRecord]? = try? database.rows("SELECT name, local_id, payload, applied, is_here, server, needs_upload FROM sync_records") { row in
                guard let name = row.string(0), let localID = row.string(1), let payload = row.data(2).flatMap(SyncPayload.decode),
                      let applied = row.data(3).flatMap({ try? JSONDecoder().decode([String: SyncRecord.Applied].self, from: $0) }) else {
                    isWhole = false
                    return nil
                }
                var record = SyncRecord(name: name, localID: localID, payload: payload)
                record.applied = applied
                record.isHere = row.bool(4)
                record.server = row.data(5)
                record.needsUpload = row.bool(6)
                return record
            }
            guard let records, isWhole, hasState != nil else { return Kept(sidebar: sidebar, shelf: shelf, records: [], state: [:], isWhole: false) }
            return Kept(sidebar: sidebar, shelf: shelf, records: records, state: state)
        }
    }

    /// `state`: nil forgets that one. `startsOver`: sync knows nothing any more except what is in this call.
    func keep(_ sidebar: PhoneSidebar?, shelf: PhoneShelf? = nil, records: [SyncRecord] = [], state: [String: Data?] = [:], startsOver: Bool = false) {
        queue.async { [self] in
            if startsOver { unwritten = Unwritten(sidebar: unwritten.sidebar, shelf: unwritten.shelf, startsOver: true) }
            if let sidebar { unwritten.sidebar = sidebar }
            if let shelf { unwritten.shelf = shelf }
            for record in records { unwritten.records[record.name] = record }
            unwritten.state.merge(state) { $1 }
            guard let database, (try? Self.write(unwritten, to: database)) != nil else { return }
            unwritten = Unwritten()
        }
    }

    private static func write(_ new: Unwritten, to db: SQLiteConnection) throws {
        try db.transaction {
            if new.startsOver {
                try db.run("DELETE FROM sync_records")
                try db.run("DELETE FROM kept WHERE key LIKE 'sync.%'")
            }
            if let sidebar = new.sidebar { try db.run("INSERT OR REPLACE INTO kept(key, value) VALUES (?, ?)", [.text(sidebarKey), .blob(try JSONEncoder().encode(sidebar))]) }
            if let shelf = new.shelf { try db.run("INSERT OR REPLACE INTO kept(key, value) VALUES (?, ?)", [.text(shelfKey), .blob(try JSONEncoder().encode(shelf))]) }
            for record in new.records.values {
                try db.run("""
                    INSERT OR REPLACE INTO sync_records(name, local_id, payload, applied, is_here, server, needs_upload) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, [.text(record.name), .text(record.localID), .blob(record.payload.encoded), .blob(try JSONEncoder().encode(record.applied)),
                          .bool(record.isHere), .optionalBlob(record.server), .bool(record.needsUpload)])
            }
            for (key, value) in new.state {
                let key = SQLiteValue.text(statePrefix + key)
                if let value { try db.run("INSERT OR REPLACE INTO kept(key, value) VALUES (?, ?)", [key, .blob(value)]) } else { try db.run("DELETE FROM kept WHERE key = ?", [key]) }
            }
        }
    }

    // MARK: Other things kept

    /// (Not one of the sidebar's or sync's.)
    func value(_ key: String) -> Data? {
        queue.sync { database.flatMap { try? $0.rows("SELECT value FROM kept WHERE key = ?", [.text(key)]) { $0.data(0) }.first } }
    }

    /// Nil forgets it.
    func keepValue(_ key: String, _ value: Data?) {
        write { db in
            if let value { try db.run("INSERT OR REPLACE INTO kept(key, value) VALUES (?, ?)", [.text(key), .blob(value)]) } else { try db.run("DELETE FROM kept WHERE key = ?", [.text(key)]) }
        }
    }

    // MARK: Where pages were

    private struct Place: Codable {
        var address: String
        /// Whose sign-ins it was loaded with.
        var website: UUID
        var state: Data
    }

    /// Files of their own, and in no backup: WebKit puts what was typed into forms there too.
    private var places: URL { file.deletingLastPathComponent().appending(path: "Tab Places", directoryHint: .isDirectory) }
    private var oldPlaces: URL { file.deletingLastPathComponent().appending(path: "Places", directoryHint: .isDirectory) }
    private func placeFile(_ tab: UUID) -> URL { places.appending(path: tab.uuidString, directoryHint: .notDirectory) }

    /// How far a tab was scrolled and what is behind Back, as WebKit says it, without the forms that were sent (`SavedTabState`). Nil forgets it.
    public func keepPlace(of tab: UUID, _ state: Data?, at address: URL?, website: UUID) {
        guard let state = state.flatMap({ SavedTabState.forDisk($0, keepsTyped: true) }), let address else { return forgetPlace(of: tab) }
        queue.async { [self] in write(Place(address: address.absoluteString, website: website, state: state), to: tab.uuidString) }
    }

    @discardableResult private func write(_ place: Place, to name: String) -> Bool {
        if !FileManager.default.fileExists(atPath: places.path) {
            var folder = places, values = URLResourceValues()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        return (try? PropertyListEncoder().encode(place).write(to: places.appending(path: name), options: .atomic)) != nil
    }

    /// (2026-12-26) Those kept before sent forms were left out. One goes once it is written anew: a full phone, or one that wasn't
    /// unlocked yet, tries again at the next start.
    private func cleanOldPlaces() {
        queue.async { [self] in
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: oldPlaces.path) else { return }
            for name in names {
                let old = oldPlaces.appending(path: name)
                guard let data = try? Data(contentsOf: old) else { continue }
                if var place = try? PropertyListDecoder().decode(Place.self, from: data), let state = SavedTabState.forDisk(place.state, keepsTyped: true),
                   !FileManager.default.fileExists(atPath: places.appending(path: name).path) {
                    place.state = state
                    guard write(place, to: name) else { continue }
                }
                try? FileManager.default.removeItem(at: old)
            }
            // (`rmdir`: only when it is empty.)
            rmdir(oldPlaces.path)
        }
    }

    /// Only if the tab is still at that address, with the same sign-ins.
    public func place(of tab: UUID, at address: URL?, website: UUID) -> Data? {
        let data = queue.sync { try? Data(contentsOf: placeFile(tab)) }
        guard let place = data.flatMap({ try? PropertyListDecoder().decode(Place.self, from: $0) }), place.address == address?.absoluteString, place.website == website else { return nil }
        return place.state
    }

    public func forgetPlace(of tab: UUID) { queue.async { [self] in try? FileManager.default.removeItem(at: placeFile(tab)) } }

    /// Those of tabs that are gone.
    public func forgetPlaces(but tabs: Set<UUID>) {
        let kept = Set(tabs.map(\.uuidString))
        queue.async { [self] in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: places.path)) ?? [] where !kept.contains(name) { try? FileManager.default.removeItem(at: places.appending(path: name)) }
        }
    }

    // MARK: History

    /// As it reads after a round through the file, so that what is shown can be deleted.
    static func key(_ url: URL) -> String {
        let text = URLDisplay.withoutCredentials(url).absoluteString
        return URL(string: text)?.absoluteString ?? text
    }

    /// A page that finished loading. `title` may come later (`name`).
    public func visited(_ url: URL, title: String, profile: UUID, at date: Date = Date()) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        let address = SQLiteValue.text(Self.key(url)), title = SQLiteValue.text(PageText.singleLine(title))
        write { db in
            let previous = try db.rows("SELECT frecency FROM history WHERE profile_id = ? AND url = ?", [.uuid(profile), address]) { $0.double(0) }.first
            try db.run("""
                INSERT INTO history(profile_id, url, title, visit_count, last_visit_at, frecency) VALUES (?, ?, ?, 1, ?, ?)
                ON CONFLICT(profile_id, url) DO UPDATE SET title = CASE WHEN excluded.title <> '' THEN excluded.title ELSE history.title END,
                    visit_count = history.visit_count + 1, last_visit_at = excluded.last_visit_at, frecency = excluded.frecency
                """, [.uuid(profile), address, title, .date(date), .real(HistoryRank.key(previous: previous, at: date.timeIntervalSince1970))])
        }
    }

    /// The title a page got after it was there.
    public func name(_ url: URL, _ title: String, profile: UUID) {
        let title = PageText.singleLine(title)
        guard !title.isEmpty else { return }
        write { db in
            try db.run("UPDATE history SET title = ? WHERE profile_id = ? AND url = ? AND title <> ?",
                       [.text(title), .uuid(profile), .text(Self.key(url)), .text(title)])
        }
    }

    private static let columns = "h.url, h.title, h.visit_count, h.last_visit_at, h.frecency"
    private static func hit(_ row: SQLiteRow) -> HistoryHit? {
        row.string(0).flatMap(URL.init(string:)).map { HistoryHit(url: $0, title: row.string(1) ?? "", visitCount: row.int(2), lastVisitAt: row.date(3), frecency: row.double(4)) }
    }

    func search(_ text: String, profile: UUID, limit: Int) async -> [HistoryHit] {
        guard let match = HistoryRank.ftsQuery(for: text) else { return [] }
        return await read([]) { db in
            try db.rows("SELECT \(Self.columns) FROM history_fts JOIN history h ON h.id = history_fts.rowid WHERE history_fts MATCH ? AND h.profile_id = ? ORDER BY h.frecency DESC LIMIT ?",
                        [.text(match), .uuid(profile), .int(limit)], Self.hit)
        }
    }

    /// Newest first.
    public func recent(_ text: String = "", profile: UUID, limit: Int = 200) async -> [PhoneVisit] {
        let match = HistoryRank.ftsQuery(for: text)
        if match == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let hits: [HistoryHit] = await read([]) { db in
            if let match {
                return try db.rows("SELECT \(Self.columns) FROM history_fts JOIN history h ON h.id = history_fts.rowid WHERE history_fts MATCH ? AND h.profile_id = ? ORDER BY h.last_visit_at DESC LIMIT ?",
                                   [.text(match), .uuid(profile), .int(limit)], Self.hit)
            }
            return try db.rows("SELECT \(Self.columns) FROM history h WHERE h.profile_id = ? ORDER BY h.last_visit_at DESC LIMIT ?", [.uuid(profile), .int(limit)], Self.hit)
        }
        return hits.map(PhoneVisit.init)
    }

    /// The pages last seen since then.
    public func pages(since date: Date, profile: UUID) async -> [URL] {
        await read([]) { db in
            try db.rows("SELECT url FROM history WHERE profile_id = ? AND last_visit_at >= ?", [.uuid(profile), .date(date)]) { $0.string(0).flatMap(URL.init(string:)) }
        }
    }

    /// `urls`: nil is all of it.
    public func forgetHistory(profile: UUID, _ urls: [URL]? = nil) {
        write { db in
            guard let urls else {
                return try db.run("DELETE FROM history WHERE profile_id = ?", [.uuid(profile)])
            }
            try db.transaction { for url in urls { try db.run("DELETE FROM history WHERE profile_id = ? AND url = ?", [.uuid(profile), .text(Self.key(url))]) } }
        }
    }
}

/// A page in History.
public nonisolated struct PhoneVisit: Equatable, Identifiable, Sendable {
    public let url: URL
    public let title: String
    public let date: Date
    public var id: URL { url }
    public var host: String { URLDisplay.host(of: url) }

    init(_ hit: HistoryHit) {
        url = hit.url
        title = hit.title.isEmpty ? URLDisplay.host(of: hit.url) : hit.title
        date = hit.lastVisitAt
    }
}
