//
//  AereStore.swift
//  Aere Browser
//
//  The SQLite + FTS5 store: profiles, spaces, sidebar items (favorites / pinned / today, folders,
//  interaction-state blobs), history with an FTS5 index and a frecency key, archived tabs, and each feature's
//  own tables (site settings, ATC rules, Boosts, extensions, Easels, Notes, Live Folders, …).
//
//  Threading: one SQLiteConnection confined to a private serial DispatchQueue. Writes are enqueued
//  (`queue.async`) and never block the caller; reads are `async` and resume when the queue has run them.
//  Because the queue is serial, a read always sees every write enqueued before it. `close()` is the only
//  call that waits (`queue.sync`): it drains pending writes and closes the database at shutdown.
//

import CoreGraphics
import Foundation
import os
import SQLite3

nonisolated final class AereStore: @unchecked Sendable {
    static var schemaVersion: Int { migrations.count }
    static let fileName = "aere.sqlite"
    /// Frecency half-life: a visit counts half as much after a week.
    static let frecencyHalfLife = HistoryRank.halfLife

    let url: URL
    private let queue = DispatchQueue(label: "com.sanskarthapa.AereBrowser.store", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "store")
    /// Only touched on `queue`.
    private var db: SQLiteConnection?
    /// (Sync) How often the Reading List, highlights and notes changed here: `SyncMacShelf` reads them again when it moved on.
    private let shelfChanges = OSAllocatedUnfairLock(initialState: 0)
    var shelfRevision: Int { shelfChanges.withLock { $0 } }
    /// (Sync) What another device sent and couldn't be written, by record name with this Mac's id, and other versions of notes.
    struct ShelfFailures: Sendable {
        var names: Set<String> = []
        var notes: [ShelfNote] = []
    }
    let shelfFailures = OSAllocatedUnfairLock(initialState: ShelfFailures())
    /// Posted on the main thread when `shelfRevision` went up.
    static let shelfDidChange = Notification.Name("AereStoreShelfDidChange")

    /// Where Sketchbook pictures go: `EaselImages/` in here.
    private let picturesRoot: URL

    private init(url: URL, picturesRoot: URL? = nil) {
        self.url = url
        self.picturesRoot = picturesRoot ?? url.deletingLastPathComponent()
    }

    // MARK: Open / close

    /// Opens (creating and migrating) the database and reads the launch snapshot, all on the store queue.
    static func open(at url: URL, seedDefaults: Bool = true) async throws -> (AereStore, WorkspaceSnapshot) {
        let store = AereStore(url: url)
        let snapshot: WorkspaceSnapshot = try await withCheckedThrowingContinuation { continuation in
            store.queue.async {
                continuation.resume(with: Result { try store.openOnQueue(seedDefaults: seedDefaults) })
            }
        }
        return (store, snapshot)
    }

    // MARK: Opening with recovery (M7)

    /// What opening the database ran into. The app still launches in every case; the window says what happened.
    enum OpenIssue: Equatable, Sendable {
        /// The file wasn't a database (or was damaged). It was renamed to `movedTo` and a new one started.
        case corruptMovedAside(movedTo: URL)
        /// A newer Aere wrote it (`user_version` above what this build knows). It is left untouched and this
        /// session saves nothing.
        case newerSchema(found: Int, supported: Int)
        /// It couldn't be opened or created at all (read-only folder, no disk space…). Nothing is saved.
        case unavailable(String)

        var title: String {
            switch self {
            case .corruptMovedAside: "Your saved tabs couldn't be read"
            case .newerSchema: "Opened without saving"
            case .unavailable: "Aere can't save right now"
            }
        }

        var message: String {
            switch self {
            case .corruptMovedAside(let movedTo):
                "The database was damaged, so Aere started a fresh one. The old file was kept as “\(movedTo.lastPathComponent)”."
            case .newerSchema:
                "Your data was saved by a newer version of Aere. It was left untouched; tabs you open now won't be saved."
            case .unavailable(let reason):
                "Aere couldn't open its database (\(reason)). Tabs you open now won't be saved."
            }
        }
    }

    /// Opening never fails: the store (nil if this session can't save), the launch snapshot, and what went wrong.
    struct RecoveredOpen: @unchecked Sendable {
        var store: AereStore?
        var snapshot: WorkspaceSnapshot
        var issue: OpenIssue?
    }

    /// `openRecoveringWaiting` on a background queue (the real app's launch).
    static func openRecovering(at url: URL, picturesRoot: URL? = nil, seedDefaults: Bool = true) async -> RecoveredOpen {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: openRecoveringWaiting(at: url, picturesRoot: picturesRoot, seedDefaults: seedDefaults))
            }
        }
    }

    /// Opens the database, recovering from what a damaged or foreign file can throw at a launch:
    /// - not a database / damaged (SQLITE_NOTADB, SQLITE_CORRUPT) → the file and its -wal/-shm are renamed to
    ///   `aere.sqlite.corrupt-<timestamp>` (never deleted) and a fresh database is created;
    /// - `user_version` newer than this build's migrations → the file is not touched (no WAL switch, no
    ///   migration) and the session runs without a store;
    /// - can't open or create (read-only folder…) → no store.
    /// The SQL runs on the store queue (this call waits for it); the XCTest host's synchronous launch calls it
    /// directly, the app through `openRecovering`.
    static func openRecoveringWaiting(at url: URL, picturesRoot: URL? = nil, seedDefaults: Bool = true) -> RecoveredOpen {
        func unsaved(_ issue: OpenIssue) -> RecoveredOpen {
            RecoveredOpen(store: nil, snapshot: WorkspaceSnapshot(profiles: [], spaces: [], items: [], lastSpaceID: nil),
                          issue: issue)
        }
        func attempt() -> Result<(AereStore, WorkspaceSnapshot), Error> {
            let store = AereStore(url: url, picturesRoot: picturesRoot)
            return Result { (store, try store.queue.sync { try store.openOnQueue(seedDefaults: seedDefaults) }) }
        }
        switch attempt() {
        case .success(let (store, snapshot)):
            return RecoveredOpen(store: store, snapshot: snapshot, issue: nil)
        case .failure(let error):
            if let newer = error as? NewerSchemaError {
                log.error("Database schema \(newer.found) is newer than \(newer.supported); running without saving")
                return unsaved(.newerSchema(found: newer.found, supported: newer.supported))
            }
            guard let sqlite = error as? SQLiteError, isCorruption(sqlite) else {
                log.error("Could not open the database: \(String(describing: error), privacy: .public)")
                return unsaved(.unavailable(describe(error)))
            }
            let movedTo: URL
            do {
                movedTo = try moveAside(url)
            } catch {
                log.error("Could not move the damaged database aside: \(String(describing: error), privacy: .public)")
                return unsaved(.unavailable(describe(error)))
            }
            log.error("Damaged database moved to \(movedTo.lastPathComponent, privacy: .public); starting fresh")
            switch attempt() {
            case .success(let (store, snapshot)):
                return RecoveredOpen(store: store, snapshot: snapshot, issue: .corruptMovedAside(movedTo: movedTo))
            case .failure(let error):
                return unsaved(.unavailable(describe(error)))
            }
        }
    }

    struct NewerSchemaError: Error {
        let found: Int
        let supported: Int
    }

    private static func isCorruption(_ error: SQLiteError) -> Bool {
        // Primary result codes: SQLITE_CORRUPT (11), SQLITE_NOTADB (26).
        let primary = error.code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }

    private static func describe(_ error: Error) -> String {
        if let sqlite = error as? SQLiteError { return sqlite.message }
        return (error as NSError).localizedDescription
    }

    /// Renames `aere.sqlite` (and `-wal`, `-shm`) to `aere.sqlite.corrupt-<yyyyMMdd-HHmmss>[-n]…`.
    private static func moveAside(_ url: URL) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let fileManager = FileManager.default
        var suffix = "corrupt-\(stamp)"
        var counter = 2
        while fileManager.fileExists(atPath: url.path + "." + suffix) {
            suffix = "corrupt-\(stamp)-\(counter)"
            counter += 1
        }
        let target = URL(fileURLWithPath: url.path + "." + suffix)
        try fileManager.moveItem(at: url, to: target)
        for sidecar in ["-wal", "-shm"] where fileManager.fileExists(atPath: url.path + sidecar) {
            try? fileManager.moveItem(atPath: url.path + sidecar, toPath: target.path + sidecar)
        }
        return target
    }

    private func openOnQueue(seedDefaults: Bool) throws -> WorkspaceSnapshot {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let connection = try SQLiteConnection(url: url)
        do {
            // Read the version before anything writes: a database from a newer Aere must stay exactly as it is,
            // and this is also the first read, so a file that isn't a database fails here (SQLITE_NOTADB).
            let found = try connection.scalarInt("PRAGMA user_version")
            if found > Self.migrations.count { throw NewerSchemaError(found: found, supported: Self.migrations.count) }
            // WAL: readers never block the writer and commits are a single append; NORMAL sync is durable
            // across app crashes (only a power loss can drop the last commits).
            _ = try connection.scalarString("PRAGMA journal_mode=WAL")
            try connection.execute("PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY;")
            // (Security audit 2026-12-12, DA-2) Deleted rows (Clear History, Forget This Site, deleted notes, a deleted
            // profile) are overwritten where that costs no extra I/O, instead of lingering readable in free space of
            // the file. FAST, not ON: no extra page writes on the hot paths. Never fails the open.
            try? connection.execute("PRAGMA secure_delete=FAST;")
            try Self.migrate(connection)
            // (M15b) Clip pictures out of the documents. Never fails the
            // open: a database that opened is not damaged because a picture couldn't move.
            do {
                try Self.moveEaselImagesToFiles(connection, root: picturesRoot
                    .appendingPathComponent(EaselImageStore.folderName, isDirectory: true))
            } catch {
                Self.log.error("Moving Sketchbook pictures to files failed: \(error.localizedDescription, privacy: .public)")
            }
            if seedDefaults { try Self.seedDefaultsIfEmpty(connection) }
            let snapshot = try Self.loadSnapshot(connection)
            db = connection
            return snapshot
        } catch {
            // Never keep a half-opened connection: the caller may move the file aside and start again.
            connection.close()
            throw error
        }
    }

    /// Drains pending writes and closes the database. Safe to call twice.
    func close() {
        queue.sync {
            db?.close()
            db = nil
        }
    }

    /// Waits until every write enqueued so far has run.
    func flush() {
        queue.sync {}
    }

    // MARK: Schema

    private static let migrations: [@Sendable (SQLiteConnection) throws -> Void] = [
        { db in
            try db.execute("""
            CREATE TABLE meta (
                key TEXT PRIMARY KEY,
                value TEXT
            );
            CREATE TABLE profiles (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                data_store_id TEXT,
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL
            );
            CREATE TABLE spaces (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                theme TEXT NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                selected_item_id TEXT,
                created_at REAL NOT NULL
            );
            CREATE INDEX spaces_profile ON spaces(profile_id);
            CREATE TABLE sidebar_items (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                space_id TEXT REFERENCES spaces(id) ON DELETE CASCADE,
                section TEXT NOT NULL CHECK (section IN ('favorite', 'pinned', 'today')),
                kind TEXT NOT NULL CHECK (kind IN ('tab', 'folder')),
                parent_id TEXT REFERENCES sidebar_items(id) ON DELETE CASCADE,
                sort_order INTEGER NOT NULL DEFAULT 0,
                url TEXT,
                title TEXT NOT NULL DEFAULT '',
                interaction_state BLOB,
                is_expanded INTEGER NOT NULL DEFAULT 1,
                last_active_at REAL NOT NULL,
                created_at REAL NOT NULL
            );
            CREATE INDEX sidebar_items_space ON sidebar_items(space_id, section, parent_id, sort_order);
            CREATE INDEX sidebar_items_profile ON sidebar_items(profile_id, section);
            CREATE TABLE history (
                id INTEGER PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                url TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                visit_count INTEGER NOT NULL DEFAULT 0,
                last_visit_at REAL NOT NULL,
                frecency REAL NOT NULL DEFAULT 0,
                UNIQUE (profile_id, url)
            );
            CREATE INDEX history_frecency ON history(profile_id, frecency DESC);
            CREATE VIRTUAL TABLE history_fts USING fts5(
                title, url,
                content='history', content_rowid='id',
                tokenize='unicode61 remove_diacritics 2',
                prefix='2 3'
            );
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
            CREATE TABLE archived_tabs (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                space_id TEXT,
                url TEXT,
                title TEXT NOT NULL DEFAULT '',
                interaction_state BLOB,
                archived_at REAL NOT NULL,
                last_active_at REAL NOT NULL
            );
            CREATE INDEX archived_tabs_profile ON archived_tabs(profile_id, archived_at DESC);
            -- Reserved for M6 (Boosts, Air Traffic Control, Easels).
            CREATE TABLE boosts (
                id TEXT PRIMARY KEY,
                profile_id TEXT REFERENCES profiles(id) ON DELETE CASCADE,
                host TEXT NOT NULL,
                css TEXT NOT NULL DEFAULT '',
                js TEXT NOT NULL DEFAULT '',
                is_enabled INTEGER NOT NULL DEFAULT 1,
                created_at REAL NOT NULL
            );
            CREATE TABLE atc_rules (
                id TEXT PRIMARY KEY,
                sort_order INTEGER NOT NULL DEFAULT 0,
                match_kind TEXT NOT NULL,
                pattern TEXT NOT NULL,
                target_space_id TEXT,
                created_at REAL NOT NULL
            );
            CREATE TABLE easels (
                id TEXT PRIMARY KEY,
                space_id TEXT REFERENCES spaces(id) ON DELETE CASCADE,
                title TEXT NOT NULL DEFAULT '',
                document BLOB,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            """)
        },
        // v2 (M5): Split View groups. Pane order and widths are stored as comma-separated lists; a group whose
        // Space is deleted goes with it, and the Workspace drops groups whose tabs are gone when it loads.
        { db in
            try db.execute("""
            CREATE TABLE split_groups (
                id TEXT PRIMARY KEY,
                space_id TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                item_ids TEXT NOT NULL,
                fractions TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            CREATE INDEX split_groups_space ON split_groups(space_id);
            """)
        },
        // v3 (M5): per-origin site settings for each profile — page zoom and remembered camera / microphone /
        // location decisions (NULL = default / ask, 1 = allow, 0 = deny).
        { db in
            try db.execute("""
            CREATE TABLE site_settings (
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                origin TEXT NOT NULL,
                zoom REAL,
                camera INTEGER,
                microphone INTEGER,
                location INTEGER,
                PRIMARY KEY (profile_id, origin)
            );
            """)
        },
        // v4 (M6): Air Traffic Control rules can be switched off. A NULL target_space_id means Little Arc;
        // the fallback for unmatched links lives in meta ('atc_fallback_space_id', absent = Little Arc).
        { db in
            try db.execute("ALTER TABLE atc_rules ADD COLUMN is_enabled INTEGER NOT NULL DEFAULT 1;")
        },
        // v5 (M6): per-site content-blocking switch (NULL = on, 0 = off for this origin and profile).
        { db in
            try db.execute("ALTER TABLE site_settings ADD COLUMN content_blocking INTEGER;")
        },
        // v6 (M6): web extensions installed in each profile. The unpacked files live in
        // `<storage root>/Extensions/<directory>`; `permissions` is a JSON object of the user's answers
        // ({"granted": [...], "denied": [...], "grantedPatterns": [...], "deniedPatterns": [...]}).
        { db in
            try db.execute("""
            CREATE TABLE extensions (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                directory TEXT NOT NULL,
                name TEXT NOT NULL,
                version TEXT NOT NULL DEFAULT '',
                is_enabled INTEGER NOT NULL DEFAULT 1,
                permissions TEXT NOT NULL DEFAULT '{}',
                created_at REAL NOT NULL
            );
            CREATE INDEX extensions_profile ON extensions(profile_id);
            """)
        },
        // v7 (M6): sidebar items can be Easels. SQLite can't change a CHECK constraint in place, so the table is
        // rebuilt. The old table is renamed first: that rewrites its self-reference (parent_id) to the old name,
        // so dropping it can't cascade into the new table's rows, and frees the index names.
        { db in
            try db.execute("""
            ALTER TABLE sidebar_items RENAME TO sidebar_items_v6;
            CREATE TABLE sidebar_items (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                space_id TEXT REFERENCES spaces(id) ON DELETE CASCADE,
                section TEXT NOT NULL CHECK (section IN ('favorite', 'pinned', 'today')),
                kind TEXT NOT NULL CHECK (kind IN ('tab', 'folder', 'easel')),
                parent_id TEXT REFERENCES sidebar_items(id) ON DELETE CASCADE,
                sort_order INTEGER NOT NULL DEFAULT 0,
                url TEXT,
                title TEXT NOT NULL DEFAULT '',
                interaction_state BLOB,
                is_expanded INTEGER NOT NULL DEFAULT 1,
                last_active_at REAL NOT NULL,
                created_at REAL NOT NULL
            );
            INSERT INTO sidebar_items (id, profile_id, space_id, section, kind, parent_id, sort_order, url, title,
                                       interaction_state, is_expanded, last_active_at, created_at)
                SELECT id, profile_id, space_id, section, kind, parent_id, sort_order, url, title,
                       interaction_state, is_expanded, last_active_at, created_at
                FROM sidebar_items_v6;
            DROP TABLE sidebar_items_v6;
            CREATE INDEX sidebar_items_space ON sidebar_items(space_id, section, parent_id, sort_order);
            CREATE INDEX sidebar_items_profile ON sidebar_items(profile_id, section);
            """)
        },
        // v8 (M9): the browser windows open at quit (or the last one closed), front to back, for multi-window
        // restore. A window's Space going away removes it; its selected item going away just clears it.
        { db in
            try db.execute("""
            CREATE TABLE windows (
                id TEXT PRIMARY KEY,
                space_id TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
                x REAL NOT NULL,
                y REAL NOT NULL,
                width REAL NOT NULL,
                height REAL NOT NULL,
                selected_item_id TEXT REFERENCES sidebar_items(id) ON DELETE SET NULL,
                sidebar_collapsed INTEGER NOT NULL DEFAULT 0,
                is_full_screen INTEGER NOT NULL DEFAULT 0,
                sort_order INTEGER NOT NULL DEFAULT 0
            );
            """)
        },
        // v9 (M9): "Allow in Private Windows" per extension (off for every extension installed before).
        { db in
            try db.execute("ALTER TABLE extensions ADD COLUMN allow_private INTEGER NOT NULL DEFAULT 0;")
        },
        // v10: a Space's custom colour from the colour picker (`SpaceColor` JSON; NULL = its preset theme).
        { db in
            try db.execute("ALTER TABLE spaces ADD COLUMN color TEXT;")
        },
        // v11 (M12c): "Never save passwords for this site", per profile and exact origin. The passwords themselves
        // are never in SQLite (Keychain, or an in-memory store under tests); a deleted profile takes its rows along.
        { db in
            try db.execute("""
            CREATE TABLE password_exceptions (
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                origin TEXT NOT NULL,
                created_at REAL NOT NULL,
                PRIMARY KEY (profile_id, origin)
            );
            """)
        },
        // v12 (M12e): website notifications per profile and origin (NULL = ask, 1 = allowed, 0 = don't allow) and
        // when that answer was given (Clear Browsing Data by time range clears answers given in the range).
        { db in
            try db.execute("""
            ALTER TABLE site_settings ADD COLUMN notifications INTEGER;
            ALTER TABLE site_settings ADD COLUMN notifications_at REAL;
            """)
        },
        // v13 (M12f): saved addresses for autofill, several per profile (no card data, ever). A deleted profile takes
        // its rows along; Clear Browsing Data never touches them.
        { db in
            try db.execute("""
            CREATE TABLE addresses (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                name TEXT NOT NULL DEFAULT '',
                organization TEXT NOT NULL DEFAULT '',
                street TEXT NOT NULL DEFAULT '',
                city TEXT NOT NULL DEFAULT '',
                region TEXT NOT NULL DEFAULT '',
                postal_code TEXT NOT NULL DEFAULT '',
                country TEXT NOT NULL DEFAULT '',
                phone TEXT NOT NULL DEFAULT '',
                email TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                modified_at REAL NOT NULL,
                last_used_at REAL
            );
            CREATE INDEX addresses_by_profile ON addresses(profile_id);
            """)
        },
        // v14 (M15a): a Split View's layout (side by side, stacked or a 2 × 2 grid) and the grid's column / row split.
        { db in
            try db.execute("""
            ALTER TABLE split_groups ADD COLUMN layout TEXT NOT NULL DEFAULT 'horizontal';
            ALTER TABLE split_groups ADD COLUMN grid_fractions TEXT;
            """)
        },
        // v15 (M15b): an Easel's undo history (JSON array of earlier documents, oldest first, bounded by the canvas).
        // Skipped if the column is there already (a database whose user_version was set back by hand).
        { db in
            var hasUndo = false
            try db.query("SELECT name FROM pragma_table_info('easels')") { row in
                if row.string(0) == "undo" { hasUndo = true }
            }
            if !hasUndo { try db.execute("ALTER TABLE easels ADD COLUMN undo BLOB;") }
        },
        // v16 (UI fixes): an archived row can be an Easel ('easel'; its document stays in `easels`, only its sidebar row
        // is archived). Skipped if the column is there already.
        { db in
            var hasKind = false
            try db.query("SELECT name FROM pragma_table_info('archived_tabs')") { row in
                if row.string(0) == "kind" { hasKind = true }
            }
            if !hasKind { try db.execute("ALTER TABLE archived_tabs ADD COLUMN kind TEXT NOT NULL DEFAULT 'tab';") }
        },
        // v17 (M14): Notes. `sidebar_items.kind` may now be 'note' (SQLite can't change a CHECK in place, so the table is
        // rebuilt the documented way: new table, copy, drop the old, rename; `migrate` runs this with foreign keys off
        // so dropping the old table doesn't cascade into `windows` or its children). A note's text lives in `notes`
        // (one row per note item, same id; it outlives the sidebar row while the note is archived, and goes with its
        // profile). `notes_fts` is the Command Bar's index over title + plain text, kept by triggers on `notes`'
        // integer key, so deleting a note, a profile or an expired archive row can't leave index rows behind.
        // (QA #560) The notes objects are IF NOT EXISTS: tests (and a downgraded file) re-run this on a file that has them.
        { db in
            try db.execute("""
            CREATE TABLE sidebar_items_v17 (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                space_id TEXT REFERENCES spaces(id) ON DELETE CASCADE,
                section TEXT NOT NULL CHECK (section IN ('favorite', 'pinned', 'today')),
                kind TEXT NOT NULL CHECK (kind IN ('tab', 'folder', 'easel', 'note')),
                parent_id TEXT REFERENCES sidebar_items(id) ON DELETE CASCADE,
                sort_order INTEGER NOT NULL DEFAULT 0,
                url TEXT,
                title TEXT NOT NULL DEFAULT '',
                interaction_state BLOB,
                is_expanded INTEGER NOT NULL DEFAULT 1,
                last_active_at REAL NOT NULL,
                created_at REAL NOT NULL
            );
            INSERT INTO sidebar_items_v17 (id, profile_id, space_id, section, kind, parent_id, sort_order, url, title,
                                           interaction_state, is_expanded, last_active_at, created_at)
                SELECT id, profile_id, space_id, section, kind, parent_id, sort_order, url, title,
                       interaction_state, is_expanded, last_active_at, created_at
                FROM sidebar_items;
            DROP TABLE sidebar_items;
            ALTER TABLE sidebar_items_v17 RENAME TO sidebar_items;
            CREATE INDEX sidebar_items_space ON sidebar_items(space_id, section, parent_id, sort_order);
            CREATE INDEX sidebar_items_profile ON sidebar_items(profile_id, section);
            CREATE TABLE IF NOT EXISTS notes (
                seq INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                title TEXT NOT NULL DEFAULT '',
                body BLOB NOT NULL,
                plain_text TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS notes_profile ON notes(profile_id);
            CREATE VIRTUAL TABLE IF NOT EXISTS notes_fts USING fts5(
                title, body,
                tokenize='unicode61 remove_diacritics 2',
                prefix='2 3'
            );
            CREATE TRIGGER IF NOT EXISTS notes_ai AFTER INSERT ON notes BEGIN
                INSERT INTO notes_fts(rowid, title, body) VALUES (new.seq, new.title, new.plain_text);
            END;
            CREATE TRIGGER IF NOT EXISTS notes_ad AFTER DELETE ON notes BEGIN
                DELETE FROM notes_fts WHERE rowid = old.seq;
            END;
            CREATE TRIGGER IF NOT EXISTS notes_au AFTER UPDATE OF title, plain_text ON notes BEGIN
                DELETE FROM notes_fts WHERE rowid = old.seq;
                INSERT INTO notes_fts(rowid, title, body) VALUES (new.seq, new.title, new.plain_text);
            END;
            """)
        },
        // v18 (Live Folders) — v17 is Notes; renumbered by position at merge. A pinned folder bound to a feed, and the
        // feed's items that became rows in it. Both vanish with their sidebar rows (a deleted folder, profile or item).
        // IF NOT EXISTS: the downgrade tests set `user_version` back without dropping later tables.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS live_folders (
                folder_id TEXT PRIMARY KEY REFERENCES sidebar_items(id) ON DELETE CASCADE,
                feed_url TEXT NOT NULL,
                etag TEXT,
                last_modified TEXT,
                last_refresh_at REAL,
                last_error TEXT
            );
            CREATE TABLE IF NOT EXISTS live_folder_items (
                item_id TEXT PRIMARY KEY REFERENCES sidebar_items(id) ON DELETE CASCADE,
                folder_id TEXT NOT NULL REFERENCES live_folders(folder_id) ON DELETE CASCADE,
                guid TEXT NOT NULL,
                published_at REAL,
                is_read INTEGER NOT NULL DEFAULT 0,
                detached INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS live_folder_items_by_folder ON live_folder_items(folder_id);
            """)
        },
        // v19 (M16d): the history index. One unit vector (half precision, see `VectorMath`) per profile and page, made
        // from the page's title and URL words (and, when the user allowed it and read the page, its first text). The
        // `history_vectors_ad` trigger removes a page's vector whenever its history row goes (a delete, a clear of any range,
        // Forget This Site), and a profile's vectors go with the profile. IF NOT EXISTS: downgrade tests set the version back.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS page_vectors (
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                url TEXT NOT NULL,
                model TEXT NOT NULL,
                title_hash INTEGER NOT NULL,
                has_text INTEGER NOT NULL DEFAULT 0,
                vector BLOB NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (profile_id, url)
            );
            CREATE TRIGGER IF NOT EXISTS history_vectors_ad AFTER DELETE ON history BEGIN
                DELETE FROM page_vectors WHERE profile_id = old.profile_id AND url = old.url;
            END;
            """)
        },
        // v20: extension store/update/side-panel metadata (crx_id, source_store, update_url, side_panel_path).
        // Each column is checked against pragma_table_info so downgrade tests setting user_version back stay idempotent.
        { db in
            var existing = Set<String>()
            try db.query("SELECT name FROM pragma_table_info('extensions')") { row in
                if let name = row.string(0) { existing.insert(name) }
            }
            for col in ["crx_id", "source_store", "update_url", "side_panel_path"] where !existing.contains(col) {
                try db.execute("ALTER TABLE extensions ADD COLUMN \(col) TEXT;")
            }
        },
        // v21: a Space's icon (an emoji or an SF Symbol name; NULL = the coloured dot).
        { db in
            var existing = Set<String>()
            try db.query("SELECT name FROM pragma_table_info('spaces')") { row in
                if let name = row.string(0) { existing.insert(name) }
            }
            if !existing.contains("icon") { try db.execute("ALTER TABLE spaces ADD COLUMN icon TEXT;") }
        },
        // v22: per-site media and appearance answers: `autoplay` ('allow' | 'blockAudio' | 'block', NULL = default)
        // and `force_dark` (1 = force a dark look on this site, 0 = never, NULL = default).
        { db in
            var existing = Set<String>()
            try db.query("SELECT name FROM pragma_table_info('site_settings')") { row in
                if let name = row.string(0) { existing.insert(name) }
            }
            if !existing.contains("autoplay") { try db.execute("ALTER TABLE site_settings ADD COLUMN autoplay TEXT;") }
            if !existing.contains("force_dark") { try db.execute("ALTER TABLE site_settings ADD COLUMN force_dark INTEGER;") }
        },
        // v23: per-site privacy switches `https_upgrade`, `link_cleaning`, `cookie_banners`
        // (NULL = follow the global switch, 0 = off for this site, 1 = on for this site).
        { db in
            var existing = Set<String>()
            try db.query("SELECT name FROM pragma_table_info('site_settings')") { row in
                if let name = row.string(0) { existing.insert(name) }
            }
            for col in ["https_upgrade", "link_cleaning", "cookie_banners"] where !existing.contains(col) {
                try db.execute("ALTER TABLE site_settings ADD COLUMN \(col) INTEGER;")
            }
        },
        // v24 (2026-12-10 round 2): per-site pop-up answer `popups` (1 = allow pop-ups, 0 = block, NULL = default).
        { db in
            var existing = Set<String>()
            try db.query("SELECT name FROM pragma_table_info('site_settings')") { row in
                if let name = row.string(0) { existing.insert(name) }
            }
            if !existing.contains("popups") { try db.execute("ALTER TABLE site_settings ADD COLUMN popups INTEGER;") }
        },
        // v25: Reading List per profile. `archive_path` is a saved copy for offline reading (relative to the storage
        // root), `read_at` NULL = unread.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS reading_list (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                url TEXT NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                excerpt TEXT NOT NULL DEFAULT '',
                added_at REAL NOT NULL,
                read_at REAL,
                archive_path TEXT
            );
            CREATE INDEX IF NOT EXISTS reading_list_profile ON reading_list(profile_id, added_at);
            """)
        },
        // v26: Highlights per profile and page. `page_key` is the normalized page address the highlight belongs to;
        // `prefix` / `suffix` are a few characters around `text` so it can be found again (text-quote anchoring).
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS highlights (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                page_key TEXT NOT NULL,
                url TEXT NOT NULL,
                page_title TEXT NOT NULL DEFAULT '',
                text TEXT NOT NULL,
                prefix TEXT NOT NULL DEFAULT '',
                suffix TEXT NOT NULL DEFAULT '',
                color TEXT NOT NULL DEFAULT 'yellow',
                note TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS highlights_page ON highlights(profile_id, page_key);
            """)
        },
        // v27: Privacy Report: blocked trackers per profile, day ('yyyy-MM-dd', local), first-party site and tracker
        // host. Kept 30 days.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS privacy_report (
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                day TEXT NOT NULL,
                site TEXT NOT NULL,
                tracker TEXT NOT NULL,
                count INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (profile_id, day, site, tracker)
            );
            """)
        },
        // v28: Web apps ("Add to Dock"): a site saved as its own app, per profile. `icon_path` is relative to the
        // storage root; `launcher_path` is the generated launcher app's location, if one was made.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS web_apps (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                name TEXT NOT NULL,
                start_url TEXT NOT NULL,
                scope TEXT NOT NULL,
                theme_color TEXT,
                icon_path TEXT,
                launcher_path TEXT,
                created_at REAL NOT NULL
            );
            """)
        },
        // v29 (M18 agents): per-site agent grants and the agent audit log, per profile (owned by Agents/Sessions, SQL in
        // AereStore+Agents.swift). A grant is `read` or `act` for one origin; only the persistent `folder` scope is
        // stored here (once / task / session live in memory), `expires_at` NULL = no expiry. The audit log keeps 30
        // days; typed text is never stored (its length and field kind only, in `action`).
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS agent_grants (
                id INTEGER PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                origin TEXT NOT NULL,
                level TEXT NOT NULL CHECK (level IN ('read', 'act')),
                scope TEXT NOT NULL DEFAULT 'folder',
                expires_at REAL,
                created_at REAL NOT NULL
            );
            CREATE UNIQUE INDEX IF NOT EXISTS agent_grants_origin ON agent_grants(profile_id, origin);
            CREATE TABLE IF NOT EXISTS agent_audit (
                id INTEGER PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                session_id TEXT NOT NULL,
                agent TEXT NOT NULL,
                at REAL NOT NULL,
                tool TEXT NOT NULL,
                origin TEXT,
                action TEXT NOT NULL DEFAULT '',
                decision TEXT NOT NULL,
                grant_scope TEXT
            );
            CREATE INDEX IF NOT EXISTS agent_audit_at ON agent_audit(at);
            """)
        },
        // v30 (Project Spaces, step 2): a Space's project folder (an absolute path; NULL = an ordinary Space). Agents
        // started in that Space work in the folder (or their own copy of it).
        { db in
            var existing = Set<String>()
            try db.query("SELECT name FROM pragma_table_info('spaces')") { row in
                if let name = row.string(0) { existing.insert(name) }
            }
            if !existing.contains("project_folder") { try db.execute("ALTER TABLE spaces ADD COLUMN project_folder TEXT;") }
        },
        // v31 (Agents redesign PR 3): projects are labels of a profile, not Spaces. A project has a name, an icon (a
        // stamp, or a picture of the person's own in `picture`), the folders agents may work in (JSON: path, mode, git)
        // and its coordinator agent. `spaces.project_folder` is read once to move project Spaces over, then cleared.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS projects (
                id TEXT PRIMARY KEY,
                profile_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
                name TEXT NOT NULL,
                icon TEXT NOT NULL,
                picture BLOB,
                folders TEXT NOT NULL DEFAULT '[]',
                coordinator TEXT,
                archived INTEGER NOT NULL DEFAULT 0,
                shows_finished INTEGER NOT NULL DEFAULT 0,
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS projects_profile ON projects(profile_id);
            """)
        },
        // v32 (Agent experience PR C): artifacts (pages, docs, diagrams, images agents made), their versions and the
        // person's comments on them; SQL in AereStore+Artifacts.swift. The files live under `<storage>/Artifacts/`.
        { db in try AereStore.createArtifactTables(db) },
        // v33 (Sync): what this Mac and iCloud last agreed on (one row per record, see `SyncLedger`), and sync's own state.
        // SQL in AereStore+Sync.swift.
        { db in
            try db.execute("""
            CREATE TABLE IF NOT EXISTS sync_records (
                name TEXT PRIMARY KEY,
                local_id TEXT NOT NULL,
                payload BLOB NOT NULL,
                applied BLOB NOT NULL,
                is_here INTEGER NOT NULL,
                server BLOB,
                needs_upload INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS sync_state (
                key TEXT PRIMARY KEY,
                value BLOB NOT NULL
            );
            """)
        },
        // v34 (light and dark pages): `force_dark` 0 means "light" from here on. Until now it meant "not forced", what a
        // site gets without an answer.
        { db in try AereStore.forgetOldLightAnswers(db) },
        // v35 (Artifact standards Phase 1): optional `based_on` lineage columns on `artifacts`.
        { db in try AereStore.addArtifactLineageColumns(db) },
        // v36 (Artifact standards Phase 2): optional `pinned` column on `artifacts`.
        { db in try AereStore.addArtifactPinnedColumn(db) },
    ]

    private static func migrate(_ db: SQLiteConnection) throws {
        let current = try db.scalarInt("PRAGMA user_version")
        guard current < migrations.count else { return }
        // (v17) A table rebuild must not cascade through foreign keys while the old table is dropped; the pragma can't
        // change inside a transaction, so it is off around all the pending migrations and back on afterwards.
        let hadForeignKeys = try db.scalarInt("PRAGMA foreign_keys") == 1
        if hadForeignKeys { try db.execute("PRAGMA foreign_keys=OFF") }
        defer { if hadForeignKeys { try? db.execute("PRAGMA foreign_keys=ON") } }
        for version in current..<migrations.count {
            try db.transaction {
                try migrations[version](db)
                // PRAGMA can't take a bound parameter; the value is our own integer constant.
                try db.execute("PRAGMA user_version = \(version + 1)")
            }
        }
    }

    /// A fresh database gets one profile ("Personal", its own data store) and one Space ("Home", Paper).
    private static func seedDefaultsIfEmpty(_ db: SQLiteConnection) throws {
        guard try db.scalarInt("SELECT COUNT(*) FROM profiles") == 0 else { return }
        let now = Date()
        let profile = ProfileRecord(id: UUID(), name: "Personal", dataStoreID: UUID(), sortOrder: 0, createdAt: now)
        let space = SpaceRecord(id: UUID(), name: "Home", profileID: profile.id, theme: SpaceTheme.paper.rawValue,
                                sortOrder: 0, selectedItemID: nil, createdAt: now)
        try db.transaction {
            try upsert(profile, in: db)
            try upsert(space, in: db)
            try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('last_space_id', ?)", [.uuid(space.id)])
        }
    }

    private static func loadSnapshot(_ db: SQLiteConnection) throws -> WorkspaceSnapshot {
        let profiles = try db.rows("SELECT id, name, data_store_id, sort_order, created_at FROM profiles ORDER BY sort_order, created_at") { row in
            row.uuid(0).map { ProfileRecord(id: $0, name: row.string(1) ?? "", dataStoreID: row.uuid(2),
                                            sortOrder: row.int(3), createdAt: row.date(4)) }
        }
        let spaces = try db.rows("""
            SELECT id, name, profile_id, theme, sort_order, selected_item_id, created_at, color
            FROM spaces ORDER BY sort_order, created_at
            """) { row -> SpaceRecord? in
            guard let id = row.uuid(0), let profileID = row.uuid(2) else { return nil }
            return SpaceRecord(id: id, name: row.string(1) ?? "", profileID: profileID,
                               theme: row.string(3) ?? SpaceTheme.paper.rawValue, sortOrder: row.int(4),
                               selectedItemID: row.uuid(5), createdAt: row.date(6), color: row.string(7))
        }
        let items = try db.rows("""
            SELECT id, profile_id, space_id, section, kind, parent_id, sort_order, url, title, interaction_state,
                   is_expanded, last_active_at, created_at
            FROM sidebar_items ORDER BY sort_order, created_at
            """) { row -> SidebarItemRecord? in
            guard let id = row.uuid(0), let profileID = row.uuid(1),
                  let section = row.string(3).flatMap(SidebarSection.init(rawValue:)),
                  let kind = row.string(4).flatMap(SidebarItemKind.init(rawValue:)) else { return nil }
            return SidebarItemRecord(id: id, profileID: profileID, spaceID: row.uuid(2), section: section,
                                     kind: kind, parentID: row.uuid(5), sortOrder: row.int(6), url: row.string(7),
                                     title: row.string(8) ?? "", interactionState: row.data(9),
                                     isExpanded: row.bool(10), lastActiveAt: row.date(11), createdAt: row.date(12))
        }
        let lastSpace = try db.scalarString("SELECT value FROM meta WHERE key = 'last_space_id'").flatMap(UUID.init(uuidString:))
        var snapshot = try WorkspaceSnapshot(profiles: profiles, spaces: spaces, items: items, lastSpaceID: lastSpace,
                                             splitGroups: readSplitGroups(db), siteSettings: readSiteSettings(db))
        snapshot.atcRules = try readATCRules(db)
        snapshot.boosts = try readBoosts(db)
        snapshot.extensions = try readExtensions(db)
        snapshot.easels = try readEasels(db)
        snapshot.notes = try readNotes(db)
        snapshot.windows = try readWindows(db)
        snapshot.passwordExceptions = try readPasswordExceptions(db)
        snapshot.addresses = try readAddresses(db)
        snapshot.liveFolders = try readLiveFolders(db)
        snapshot.liveFolderItems = try readLiveFolderItems(db)
        try db.query("SELECT key, value FROM meta") { row in
            if let key = row.string(0), let value = row.string(1) { snapshot.meta[key] = value }
        }
        return snapshot
    }

    // MARK: Live Folders (M14)

    fileprivate static func readLiveFolders(_ db: SQLiteConnection) throws -> [LiveFolderRecord] {
        try db.rows("SELECT folder_id, feed_url, etag, last_modified, last_refresh_at, last_error FROM live_folders") { row in
            guard let id = row.uuid(0), let url = row.string(1) else { return nil }
            return LiveFolderRecord(folderID: id, feedURL: url, etag: row.string(2), lastModified: row.string(3),
                                    lastRefreshAt: row.optionalDate(4), lastError: row.string(5))
        }
    }

    fileprivate static func readLiveFolderItems(_ db: SQLiteConnection) throws -> [LiveFolderItemRecord] {
        try db.rows("SELECT item_id, folder_id, guid, published_at, is_read, detached FROM live_folder_items") { row in
            guard let itemID = row.uuid(0), let folderID = row.uuid(1), let guid = row.string(2) else { return nil }
            return LiveFolderItemRecord(itemID: itemID, folderID: folderID, guid: guid, publishedAt: row.optionalDate(3),
                                        isRead: row.bool(4), detached: row.bool(5))
        }
    }

    /// Live Folder rows as stored (tests).
    func storedLiveFolders() async -> (folders: [LiveFolderRecord], items: [LiveFolderItemRecord]) {
        await read(([], [])) { db in (try Self.readLiveFolders(db), try Self.readLiveFolderItems(db)) }
    }

    /// Adds or replaces a live folder's settings and status. Its sidebar row must have been saved before.
    func saveLiveFolder(_ folder: LiveFolderRecord) {
        write("saveLiveFolder") { db in
            try db.run("""
                INSERT INTO live_folders(folder_id, feed_url, etag, last_modified, last_refresh_at, last_error)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(folder_id) DO UPDATE SET feed_url = excluded.feed_url, etag = excluded.etag,
                    last_modified = excluded.last_modified, last_refresh_at = excluded.last_refresh_at,
                    last_error = excluded.last_error
                """, [.uuid(folder.folderID), .text(folder.feedURL), .optionalText(folder.etag),
                      .optionalText(folder.lastModified), .optionalDate(folder.lastRefreshAt), .optionalText(folder.lastError)])
        }
    }

    /// Adds or updates feed-item rows (their sidebar rows must have been saved before).
    func saveLiveFolderItems(_ items: [LiveFolderItemRecord]) {
        guard !items.isEmpty else { return }
        write("saveLiveFolderItems") { db in
            try db.transaction {
                for item in items {
                    try db.run("""
                        INSERT INTO live_folder_items(item_id, folder_id, guid, published_at, is_read, detached)
                        VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT(item_id) DO UPDATE SET guid = excluded.guid, published_at = excluded.published_at,
                            is_read = excluded.is_read, detached = excluded.detached
                        """, [.uuid(item.itemID), .uuid(item.folderID), .text(item.guid), .optionalDate(item.publishedAt),
                              .bool(item.isRead), .bool(item.detached)])
                }
            }
        }
    }

    /// Forgets feed-item rows that no longer have a sidebar row (a detached item's guid stays until the folder goes).
    func deleteLiveFolderItems(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        write("deleteLiveFolderItems") { db in
            try db.transaction {
                for id in ids { try db.run("DELETE FROM live_folder_items WHERE item_id = ?", [.uuid(id)]) }
            }
        }
    }

    // MARK: Queue helpers

    /// Internal (not private) so feature areas can keep their store methods in `AereStore+<Area>.swift` files.
    /// `changesShelf`: what was kept in the Reading List, highlights or notes is another now, and sync has to hear of it.
    /// `onFailure`: on the database's queue, before anything that was written later.
    func write(_ label: StaticString, changesShelf: Bool = false, onFailure: (@Sendable () -> Void)? = nil, _ body: @escaping @Sendable (SQLiteConnection) throws -> Void) {
        // (After it is in the queue: whoever reads the new number and then asks the database gets the new things.)
        defer { if changesShelf { shelfChanged() } }
        queue.async { [self] in
            guard let db else { return }
            do {
                try body(db)
            } catch {
                Self.log.error("store write \(label, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                onFailure?()
            }
        }
    }

    func shelfChanged() {
        shelfChanges.withLock { $0 += 1 }
        DispatchQueue.main.async { [self] in NotificationCenter.default.post(name: Self.shelfDidChange, object: self) }
    }

    func read<T: Sendable>(_ fallback: T, _ body: @escaping @Sendable (SQLiteConnection) throws -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let db else {
                    continuation.resume(returning: fallback)
                    return
                }
                do {
                    continuation.resume(returning: try body(db))
                } catch {
                    Self.log.error("store read failed: \(String(describing: error), privacy: .public)")
                    continuation.resume(returning: fallback)
                }
            }
        }
    }

    // MARK: Profiles & Spaces

    private static func upsert(_ profile: ProfileRecord, in db: SQLiteConnection) throws {
        try db.run("""
            INSERT INTO profiles(id, name, data_store_id, sort_order, created_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, sort_order = excluded.sort_order
            """, [.uuid(profile.id), .text(profile.name), .optionalUUID(profile.dataStoreID), .int(profile.sortOrder),
                  .date(profile.createdAt)])
    }

    private static func upsert(_ space: SpaceRecord, in db: SQLiteConnection) throws {
        try db.run("""
            INSERT INTO spaces(id, name, profile_id, theme, sort_order, selected_item_id, created_at, color)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, profile_id = excluded.profile_id,
                theme = excluded.theme, sort_order = excluded.sort_order, selected_item_id = excluded.selected_item_id,
                color = excluded.color
            """, [.uuid(space.id), .text(space.name), .uuid(space.profileID), .text(space.theme), .int(space.sortOrder),
                  .optionalUUID(space.selectedItemID), .date(space.createdAt), .optionalText(space.color)])
    }

    func saveProfile(_ profile: ProfileRecord) {
        write("saveProfile") { db in try Self.upsert(profile, in: db) }
    }

    /// Deletes the profile and (by cascade) its Spaces, sidebar items, history and archive.
    func deleteProfile(_ id: UUID) {
        write("deleteProfile", changesShelf: true) { db in
            try db.transaction {
                // An archived Easel may have outlived its Space (`deleteSpace`): no cascade reaches its drawing then.
                try db.run("DELETE FROM easels WHERE id IN (SELECT id FROM archived_tabs WHERE profile_id = ? AND kind = 'easel')", [.uuid(id)])
                // Another profile's archived Easel whose Space had moved to this one keeps its drawing, as in `deleteSpace`.
                try db.run("""
                    UPDATE easels SET space_id = NULL WHERE space_id IN (SELECT id FROM spaces WHERE profile_id = ?)
                        AND id IN (SELECT id FROM archived_tabs WHERE kind = 'easel')
                    """, [.uuid(id)])
                try db.run("DELETE FROM profiles WHERE id = ?", [.uuid(id)])
            }
        }
    }

    func saveSpace(_ space: SpaceRecord) {
        write("saveSpace") { db in try Self.upsert(space, in: db) }
    }

    func deleteSpace(_ id: UUID) {
        write("deleteSpace", changesShelf: true) { db in
            try db.transaction {
                // (M14) The space's notes (their sidebar rows go with it by cascade; the text is deleted here).
                try db.run("DELETE FROM notes WHERE id IN (SELECT id FROM sidebar_items WHERE space_id = ?)", [.uuid(id)])
                // An archived Easel stays in the archive, so its drawing does too: without this the cascade takes it and
                // Restore has nothing to bring back.
                try db.run("UPDATE easels SET space_id = NULL WHERE space_id = ? AND id IN (SELECT id FROM archived_tabs WHERE kind = 'easel')", [.uuid(id)])
                try db.run("DELETE FROM spaces WHERE id = ?", [.uuid(id)])
            }
        }
    }

    func setLastSpace(_ id: UUID?) {
        write("setLastSpace") { db in
            try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('last_space_id', ?)", [.optionalUUID(id)])
        }
    }

    // MARK: Sidebar items

    /// Inserts or updates items (everything except `interaction_state`, which has its own writer).
    func saveItems(_ items: [SidebarItemRecord]) {
        guard !items.isEmpty else { return }
        write("saveItems") { db in
            try db.transaction {
                for item in items {
                    try db.run("""
                        INSERT INTO sidebar_items(id, profile_id, space_id, section, kind, parent_id, sort_order, url,
                                                  title, is_expanded, last_active_at, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET profile_id = excluded.profile_id, space_id = excluded.space_id,
                            section = excluded.section, kind = excluded.kind, parent_id = excluded.parent_id,
                            sort_order = excluded.sort_order, url = excluded.url, title = excluded.title,
                            is_expanded = excluded.is_expanded, last_active_at = excluded.last_active_at
                        """, [.uuid(item.id), .uuid(item.profileID), .optionalUUID(item.spaceID), .text(item.section.rawValue),
                              .text(item.kind.rawValue), .optionalUUID(item.parentID), .int(item.sortOrder),
                              .optionalText(item.url), .text(item.title), .bool(item.isExpanded), .date(item.lastActiveAt),
                              .date(item.createdAt)])
                }
            }
        }
    }

    func deleteItems(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        write("deleteItems") { [self] db in
            var hadNotes = false
            try db.transaction {
                for id in ids {
                    try db.run("DELETE FROM sidebar_items WHERE id = ?", [.uuid(id)])
                    try db.run("DELETE FROM notes WHERE id = ?", [.uuid(id)])  // (M14) a note's text goes with its row
                    if db.changes > 0 { hadNotes = true }
                }
            }
            // (Closing a tab is no reason to read every note again.)
            if hadNotes { shelfChanged() }
        }
    }

    /// Without the forms that were sent and what was typed (`SavedTabState`).
    func saveInteractionState(_ data: Data?, for itemID: UUID) {
        write("saveInteractionState") { db in
            try db.run("UPDATE sidebar_items SET interaction_state = ? WHERE id = ?",
                       [.optionalBlob(data.flatMap { SavedTabState.forDisk($0) }), .uuid(itemID)])
        }
    }

    /// (2026-12-26) The same for the tabs saved before Aere left them out: once with every version of Aere (`build`), since an
    /// older one may have written meanwhile. Whether there was anything; nil: it didn't get done, so it has to be tried again.
    func cleanSavedTabs(build: String) async -> Bool? {
        let mark = "SELECT value FROM meta WHERE key = 'saved_tabs_clean'"
        guard let rows = await read([SavedTabPlace]?.none, { db in try db.scalarString(mark) == build ? [] : try Self.savedTabs(db) }) else { return nil }
        var found = false
        // (A few at a time: what else waits for the database comes in between.)
        for start in stride(from: 0, to: rows.count, by: 20) {
            let some = rows[start..<min(start + 20, rows.count)]
            guard let isChanged = await read(Bool?.none, { db in try Self.cleanSavedTabs(some, in: db) }) else { return nil }
            found = found || isChanged
        }
        let isFound = found
        return await read(nil) { db in
            let last = try db.scalarString(mark)
            guard last != build else { return isFound }
            // (Earlier states of the same tabs lie in the free pages.)
            if try isFound || (last == nil && db.scalarInt("PRAGMA freelist_count") > 0) {
                defer { try? db.execute("PRAGMA temp_store=MEMORY") }
                try db.execute("PRAGMA temp_store=FILE; VACUUM")
            }
            try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES ('saved_tabs_clean', ?)", [.text(build)])
            _ = try db.scalarString("PRAGMA wal_checkpoint(TRUNCATE)")
            return isFound
        }
    }

    struct SavedTabPlace: Sendable {
        var table: String
        var row: Int64
    }

    static func savedTabs(_ db: SQLiteConnection) throws -> [SavedTabPlace] {
        try ["sidebar_items", "archived_tabs"].flatMap { table in
            try db.rows("SELECT rowid FROM \(table) WHERE interaction_state IS NOT NULL", []) { SavedTabPlace(table: table, row: $0.int64(0)) }
        }
    }

    /// Whether anything had to be left out. The caller writes the file anew then.
    static func cleanSavedTabs(_ rows: some Sequence<SavedTabPlace>, in db: SQLiteConnection) throws -> Bool {
        var found = false
        try db.transaction {
            for row in rows {
                guard let state = try db.rows("SELECT interaction_state FROM \(row.table) WHERE rowid = ?", [.integer(row.row)], { $0.data(0) }).first else { continue }
                let kept = SavedTabState.forDisk(state)
                guard kept != state else { continue }
                try db.run("UPDATE \(row.table) SET interaction_state = ? WHERE rowid = ?", [.optionalBlob(kept), .integer(row.row)])
                found = true
            }
            // (A stop before the file is written anew: the next start does it.)
            if found { try db.run("DELETE FROM meta WHERE key = 'saved_tabs_clean'") }
        }
        return found
    }

    // MARK: Windows (M9)

    /// Replaces the saved window set (front to back).
    func saveWindows(_ windows: [WindowRecord]) {
        write("saveWindows") { db in
            try db.transaction {
                try db.execute("DELETE FROM windows")
                for (index, window) in windows.enumerated() {
                    try db.run("""
                        INSERT INTO windows(id, space_id, x, y, width, height, selected_item_id, sidebar_collapsed,
                                            is_full_screen, sort_order)
                        SELECT ?, ?, ?, ?, ?, ?, (SELECT id FROM sidebar_items WHERE id = ?), ?, ?, ?
                        WHERE EXISTS (SELECT 1 FROM spaces WHERE id = ?)
                        """, [.uuid(window.id), .uuid(window.spaceID), .real(window.frame.origin.x),
                              .real(window.frame.origin.y), .real(window.frame.size.width),
                              .real(window.frame.size.height), .optionalUUID(window.selectedItemID),
                              .bool(window.isSidebarCollapsed), .bool(window.isFullScreen), .int(index),
                              .uuid(window.spaceID)])
                }
            }
        }
    }

    /// The saved windows (tests).
    func storedWindows() async -> [WindowRecord] {
        await read([]) { db in try Self.readWindows(db) }
    }

    private static func readWindows(_ db: SQLiteConnection) throws -> [WindowRecord] {
        try db.rows("""
            SELECT id, space_id, x, y, width, height, selected_item_id, sidebar_collapsed, is_full_screen
            FROM windows ORDER BY sort_order
            """) { row in
            guard let id = row.uuid(0), let spaceID = row.uuid(1) else { return nil }
            return WindowRecord(id: id, spaceID: spaceID,
                                frame: CGRect(x: row.double(2), y: row.double(3), width: row.double(4), height: row.double(5)),
                                selectedItemID: row.uuid(6), isSidebarCollapsed: row.bool(7), isFullScreen: row.bool(8))
        }
    }

    // MARK: Split View

    func saveSplitGroup(_ group: SplitGroupRecord) {
        write("saveSplitGroup") { db in
            try db.run("""
                INSERT INTO split_groups(id, space_id, item_ids, fractions, created_at, layout, grid_fractions)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET space_id = excluded.space_id, item_ids = excluded.item_ids,
                    fractions = excluded.fractions, layout = excluded.layout, grid_fractions = excluded.grid_fractions
                """, [.uuid(group.id), .uuid(group.spaceID), .text(group.itemIDs.map(\.uuidString).joined(separator: ",")),
                      .text(group.fractions.map { String($0) }.joined(separator: ",")), .date(group.createdAt),
                      .text(group.layout), .text(group.gridFractions.map { String($0) }.joined(separator: ","))])
        }
    }

    /// (M15a) Split groups with their layout (v14), oldest first.
    private static func readSplitGroups(_ db: SQLiteConnection) throws -> [SplitGroupRecord] {
        try db.rows("SELECT id, space_id, item_ids, fractions, created_at, layout, grid_fractions FROM split_groups ORDER BY created_at") { row in
            guard let id = row.uuid(0), let spaceID = row.uuid(1) else { return nil }
            func doubles(_ text: String?) -> [Double] { (text ?? "").split(separator: ",").compactMap { Double(String($0)) } }
            return SplitGroupRecord(id: id, spaceID: spaceID,
                                    itemIDs: (row.string(2) ?? "").split(separator: ",").compactMap { UUID(uuidString: String($0)) },
                                    fractions: doubles(row.string(3)), createdAt: row.date(4),
                                    layout: row.string(5) ?? "horizontal", gridFractions: doubles(row.string(6)))
        }
    }

    func deleteSplitGroup(_ id: UUID) {
        write("deleteSplitGroup") { db in try db.run("DELETE FROM split_groups WHERE id = ?", [.uuid(id)]) }
    }

    /// Split groups as stored (tests: persistence across relaunch).
    func storedSplitGroups() async -> [SplitGroupRecord] {
        await read([]) { db in try Self.readSplitGroups(db) }
    }

    // MARK: Site settings

    /// The permissions in columns 3–5 of `site_settings`.
    private static let permissionColumns: [SitePermission] = [.camera, .microphone, .location]

    fileprivate static func readSiteSettings(_ db: SQLiteConnection) throws -> [SiteSettingsRecord] {
        try db.rows("""
            SELECT profile_id, origin, zoom, camera, microphone, location, content_blocking, notifications, notifications_at
            FROM site_settings
            """) { row in
            guard let profileID = row.uuid(0), let origin = row.string(1) else { return nil }
            var record = SiteSettingsRecord(profileID: profileID, origin: origin, zoom: row.optionalDouble(2))
            for (index, permission) in permissionColumns.enumerated() where !row.isNull(Int32(3 + index)) {
                record.permissions[permission] = row.bool(Int32(3 + index))
            }
            record.contentBlockingDisabled = !row.isNull(6) && !row.bool(6)
            // (M12e)
            if !row.isNull(7) {
                record.permissions[.notifications] = row.bool(7)
                record.notificationsDecidedAt = row.isNull(8) ? Date(timeIntervalSince1970: 0) : row.date(8)
            }
            return record
        }
    }

    /// Upserts an origin's settings, or deletes the row when nothing is left to remember.
    func saveSiteSettings(_ record: SiteSettingsRecord) {
        write("saveSiteSettings") { db in
            if record.isEmpty {
                // Only the generic answers are empty: the v22 / v23 columns (written by AereStore+Privacy) may still
                // hold answers, so clear the generic columns and drop the row only when nothing at all is left.
                let key: [SQLiteValue] = [.uuid(record.profileID), .text(record.origin)]
                try db.run("""
                    UPDATE site_settings SET zoom = NULL, camera = NULL, microphone = NULL, location = NULL,
                        content_blocking = NULL, notifications = NULL, notifications_at = NULL
                    WHERE profile_id = ? AND origin = ?
                    """, key)
                try db.run("""
                    DELETE FROM site_settings WHERE profile_id = ? AND origin = ? AND autoplay IS NULL
                        AND force_dark IS NULL AND https_upgrade IS NULL AND link_cleaning IS NULL
                        AND cookie_banners IS NULL AND popups IS NULL
                    """, key)
                return
            }
            func value(_ permission: SitePermission) -> SQLiteValue {
                record.permissions[permission].map(SQLiteValue.bool) ?? .null
            }
            let notificationsAt: SQLiteValue = record.permissions[.notifications] == nil ? .null
                : .real((record.notificationsDecidedAt ?? Date()).timeIntervalSince1970)
            try db.run("""
                INSERT INTO site_settings(profile_id, origin, zoom, camera, microphone, location, content_blocking,
                                          notifications, notifications_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(profile_id, origin) DO UPDATE SET zoom = excluded.zoom, camera = excluded.camera,
                    microphone = excluded.microphone, location = excluded.location,
                    content_blocking = excluded.content_blocking, notifications = excluded.notifications,
                    notifications_at = excluded.notifications_at
                """, [.uuid(record.profileID), .text(record.origin), .optionalReal(record.zoom),
                      value(.camera), value(.microphone), value(.location),
                      record.contentBlockingDisabled ? .integer(0) : .null, value(.notifications), notificationsAt])
        }
    }

    /// Site settings as stored (tests).
    func storedSiteSettings() async -> [SiteSettingsRecord] {
        await read([]) { db in try Self.readSiteSettings(db) }
    }

    // MARK: Password exceptions (M12c)

    fileprivate static func readPasswordExceptions(_ db: SQLiteConnection) throws -> [PasswordExceptionRecord] {
        try db.rows("SELECT profile_id, origin, created_at FROM password_exceptions ORDER BY created_at") { row in
            guard let profileID = row.uuid(0), let origin = row.string(1) else { return nil }
            return PasswordExceptionRecord(profileID: profileID, origin: origin, createdAt: row.date(2))
        }
    }

    func addPasswordException(_ record: PasswordExceptionRecord) {
        write("addPasswordException") { db in
            try db.run("""
                INSERT INTO password_exceptions(profile_id, origin, created_at) VALUES (?, ?, ?)
                ON CONFLICT(profile_id, origin) DO UPDATE SET created_at = excluded.created_at
                """, [.uuid(record.profileID), .text(record.origin), .date(record.createdAt)])
        }
    }

    func removePasswordException(profileID: UUID, origin: String) {
        write("removePasswordException") { db in
            try db.run("DELETE FROM password_exceptions WHERE profile_id = ? AND origin = ?", [.uuid(profileID), .text(origin)])
        }
    }

    /// Exceptions as stored (tests).
    func storedPasswordExceptions() async -> [PasswordExceptionRecord] {
        await read([]) { db in try Self.readPasswordExceptions(db) }
    }

    // MARK: Addresses (M12f)

    fileprivate static func readAddresses(_ db: SQLiteConnection) throws -> [SavedAddress] {
        try db.rows("""
            SELECT id, profile_id, name, organization, street, city, region, postal_code, country, phone, email,
                   created_at, modified_at, last_used_at
            FROM addresses ORDER BY created_at
            """) { row in
            guard let id = row.uuid(0), let profileID = row.uuid(1) else { return nil }
            return SavedAddress(id: id, profileID: profileID, name: row.string(2) ?? "",
                                organization: row.string(3) ?? "", street: row.string(4) ?? "",
                                city: row.string(5) ?? "", region: row.string(6) ?? "",
                                postalCode: row.string(7) ?? "", country: row.string(8) ?? "",
                                phone: row.string(9) ?? "", email: row.string(10) ?? "",
                                created: row.date(11), modified: row.date(12), lastUsed: row.optionalDate(13))
        }
    }

    /// Adds the address, or replaces the one with its id.
    func upsertAddress(_ address: SavedAddress) {
        write("upsertAddress") { db in
            try db.run("""
                INSERT INTO addresses(id, profile_id, name, organization, street, city, region, postal_code, country, phone,
                                      email, created_at, modified_at, last_used_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, organization = excluded.organization,
                    street = excluded.street, city = excluded.city, region = excluded.region,
                    postal_code = excluded.postal_code, country = excluded.country, phone = excluded.phone,
                    email = excluded.email, modified_at = excluded.modified_at, last_used_at = excluded.last_used_at
                """, [.uuid(address.id), .uuid(address.profileID), .text(address.name), .text(address.organization),
                      .text(address.street), .text(address.city), .text(address.region), .text(address.postalCode),
                      .text(address.country), .text(address.phone), .text(address.email), .date(address.created),
                      .date(address.modified), .optionalDate(address.lastUsed)])
        }
    }

    func deleteAddress(_ id: UUID) {
        write("deleteAddress") { db in try db.run("DELETE FROM addresses WHERE id = ?", [.uuid(id)]) }
    }

    /// Addresses as stored (tests).
    func storedAddresses() async -> [SavedAddress] {
        await read([]) { db in try Self.readAddresses(db) }
    }

    // MARK: Meta settings (M6)

    /// (M15b) One `meta` value as stored (tests).
    func storedMeta(_ key: String) async -> String? {
        await read(nil) { db in try db.scalarString("SELECT value FROM meta WHERE key = ?", [.text(key)]) }
    }

    /// Sets (or with nil, removes) an app setting in `meta`.
    func setMeta(_ key: String, _ value: String?) {
        write("setMeta") { db in
            if let value {
                try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [.text(key), .text(value)])
            } else {
                try db.run("DELETE FROM meta WHERE key = ?", [.text(key)])
            }
        }
    }

    // MARK: Agent profile (M18 Phase 0)

    /// The `meta` key holding the Agent profile's id (a hidden profile; see `Workspace.agentProfileID`).
    nonisolated static let agentProfileMetaKey = "agent_profile_id"

    /// Stores (or with nil, forgets) which profile is the Agent profile.
    func setAgentProfileID(_ id: UUID?) {
        setMeta(Self.agentProfileMetaKey, id?.uuidString)
    }

    /// The stored Agent profile id, if any (also in `WorkspaceSnapshot.meta` at launch).
    func agentProfileID() async -> UUID? {
        await storedMeta(Self.agentProfileMetaKey).flatMap(UUID.init(uuidString:))
    }

    // MARK: Air Traffic Control (M6)

    fileprivate static func readATCRules(_ db: SQLiteConnection) throws -> [ATCRuleRecord] {
        try db.rows("""
            SELECT id, sort_order, match_kind, pattern, target_space_id, is_enabled, created_at
            FROM atc_rules ORDER BY sort_order, created_at
            """) { row in
            guard let id = row.uuid(0), let kind = row.string(2).flatMap(ATCMatchKind.init(rawValue:)) else { return nil }
            return ATCRuleRecord(id: id, sortOrder: row.int(1), kind: kind, pattern: row.string(3) ?? "",
                                 targetSpaceID: row.uuid(4), isEnabled: row.bool(5), createdAt: row.date(6))
        }
    }

    /// Replaces the stored rule list (rules are few; one transaction keeps the order consistent).
    func saveATCRules(_ rules: [ATCRuleRecord]) {
        write("saveATCRules") { db in
            try db.transaction {
                try db.execute("DELETE FROM atc_rules")
                for rule in rules {
                    try db.run("""
                        INSERT INTO atc_rules(id, sort_order, match_kind, pattern, target_space_id, is_enabled, created_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, [.uuid(rule.id), .int(rule.sortOrder), .text(rule.kind.rawValue), .text(rule.pattern),
                              .optionalUUID(rule.targetSpaceID), .bool(rule.isEnabled), .date(rule.createdAt)])
                }
            }
        }
    }

    /// Rules as stored (tests).
    func storedATCRules() async -> [ATCRuleRecord] {
        await read([]) { db in try Self.readATCRules(db) }
    }

    // MARK: Boosts (M6)

    fileprivate static func readBoosts(_ db: SQLiteConnection) throws -> [BoostRecord] {
        try db.rows("SELECT id, profile_id, host, css, js, is_enabled, created_at FROM boosts ORDER BY created_at") { row in
            guard let id = row.uuid(0), let profileID = row.uuid(1), let origin = row.string(2) else { return nil }
            return BoostRecord(id: id, profileID: profileID, origin: origin, css: row.string(3) ?? "",
                               js: row.string(4) ?? "", isEnabled: row.bool(5), createdAt: row.date(6))
        }
    }

    func saveBoost(_ boost: BoostRecord) {
        write("saveBoost") { db in
            try db.run("""
                INSERT INTO boosts(id, profile_id, host, css, js, is_enabled, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET host = excluded.host, css = excluded.css, js = excluded.js,
                    is_enabled = excluded.is_enabled
                """, [.uuid(boost.id), .uuid(boost.profileID), .text(boost.origin), .text(boost.css), .text(boost.js),
                      .bool(boost.isEnabled), .date(boost.createdAt)])
        }
    }

    func deleteBoost(_ id: UUID) {
        write("deleteBoost") { db in try db.run("DELETE FROM boosts WHERE id = ?", [.uuid(id)]) }
    }

    /// Boosts as stored (tests).
    func storedBoosts() async -> [BoostRecord] {
        await read([]) { db in try Self.readBoosts(db) }
    }

    // MARK: Notes (M14)

    /// The notes with their bodies (not their plain text: only the index needs it).
    fileprivate static func readNotes(_ db: SQLiteConnection, onlyShown: Bool = true, id only: UUID? = nil) throws -> [NoteRecord] {
        // An archived note's text stays in `notes` for its restore but isn't loaded with the sidebar.
        let filter = only != nil ? " WHERE id = ?" : onlyShown ? " WHERE id IN (SELECT id FROM sidebar_items)" : ""
        let args: [SQLiteValue] = only.map { [.uuid($0)] } ?? []
        return try db.rows("SELECT id, profile_id, title, body, created_at, updated_at FROM notes" + filter, args, note)
    }

    /// A row of `SELECT id, profile_id, title, body, created_at, updated_at` (no plain text).
    private static func note(_ row: SQLiteRow) -> NoteRecord? {
        guard let id = row.uuid(0), let profile = row.uuid(1) else { return nil }
        return NoteRecord(id: id, profileID: profile, title: row.string(2) ?? "", body: row.data(3) ?? Data(),
                          createdAt: row.date(4), updatedAt: row.date(5))
    }

    /// Saves a note's body and its plain text (the Command Bar index follows through triggers).
    func saveNote(_ note: NoteRecord) {
        write("saveNote", changesShelf: true) { db in
            try Self.upsertNote(db, id: note.id, profileID: note.profileID, title: note.title, body: note.body,
                                plainText: note.plainText, createdAt: note.createdAt, updatedAt: note.updatedAt)
        }
    }

    /// Saves a note from its document: the JSON and the plain text are made here, on the store's queue.
    func saveNote(id: UUID, profileID: UUID, document: NoteDocument, createdAt: Date, updatedAt: Date) {
        write("saveNote", changesShelf: true) { db in
            try Self.upsertNote(db, id: id, profileID: profileID, title: document.title, body: document.encoded(),
                                plainText: document.plainText, createdAt: createdAt, updatedAt: updatedAt)
        }
    }

    static func upsertNote(_ db: SQLiteConnection, id: UUID, profileID: UUID, title: String, body: Data,
                                   plainText: String, createdAt: Date, updatedAt: Date) throws {
        try db.run("""
            INSERT INTO notes(id, profile_id, title, body, plain_text, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET profile_id = excluded.profile_id, title = excluded.title,
                body = excluded.body, plain_text = excluded.plain_text, updated_at = excluded.updated_at
            """, [.uuid(id), .uuid(profileID), .text(title), .blob(body), .text(plainText), .date(createdAt),
                  .date(updatedAt)])
    }

    func deleteNote(_ id: UUID) {
        write("deleteNote", changesShelf: true) { db in try db.run("DELETE FROM notes WHERE id = ?", [.uuid(id)]) }
    }

    /// A note moved to another profile (its sidebar row was rebound).
    func rebindNote(_ id: UUID, profileID: UUID) {
        write("rebindNote", changesShelf: true) { db in
            try db.run("UPDATE notes SET profile_id = ? WHERE id = ?", [.uuid(profileID), .uuid(id)])
        }
    }

    /// One stored note (an archived note isn't loaded with the sidebar; restoring it reads it back here).
    func storedNote(_ id: UUID) async -> NoteRecord? {
        await read(nil) { db in try Self.readNotes(db, id: id).first }
    }

    /// Notes as stored, with their plain text (tests).
    func storedNotes() async -> [NoteRecord] {
        await read([]) { db in
            try db.rows("SELECT id, profile_id, title, body, created_at, updated_at, plain_text FROM notes ORDER BY seq") { row in
                var note = Self.note(row)
                note?.plainText = row.string(6) ?? ""
                return note
            }
        }
    }

    /// (M14 Library) Every note of the profile, shown or archived, newest edit first, with the first 400 characters of its
    /// text (the Library's snippet and search text). No schema change: a read over `notes` and `sidebar_items`.
    func noteSummaries(profileID: UUID) async -> [NoteSummary] {
        await read([]) { db in
            try db.rows("""
                SELECT id, title, substr(plain_text, 1, 400), updated_at, created_at,
                       EXISTS(SELECT 1 FROM sidebar_items s WHERE s.id = notes.id)
                FROM notes WHERE profile_id = ? ORDER BY updated_at DESC
                """, [.uuid(profileID)]) { row in
                row.uuid(0).map { NoteSummary(id: $0, title: row.string(1) ?? "", text: row.string(2) ?? "",
                                              updatedAt: row.date(3), createdAt: row.date(4), isShown: row.bool(5)) }
            }
        }
    }

    /// Number of rows in the note search index (tests: deleting a note must delete its index row).
    func noteIndexRowCount() async -> Int {
        await read(0) { db in try db.scalarInt("SELECT COUNT(*) FROM notes_fts") }
    }

    /// FTS5 match over title + text of the profile's notes, best match first, with a short snippet of the text.
    func searchNotes(profileID: UUID, text: String, limit: Int = 8) async -> [NoteHit] {
        guard let match = Self.ftsQuery(for: text) else { return [] }
        return await read([]) { db in
            try db.rows("""
                SELECT n.id, n.title, snippet(notes_fts, 1, '', '', '…', 10)
                FROM notes_fts JOIN notes n ON n.seq = notes_fts.rowid
                WHERE notes_fts MATCH ? AND n.profile_id = ? AND n.id IN (SELECT id FROM sidebar_items)
                ORDER BY rank
                LIMIT ?
                """, [.text(match), .uuid(profileID), .int(limit)]) { row in
                row.uuid(0).map { NoteHit(id: $0, title: row.string(1) ?? "", snippet: row.string(2) ?? "") }
            }
        }
    }

    // MARK: Easels (M6)

    /// Every Easel, or (`id`) only that one.
    fileprivate static func readEasels(_ db: SQLiteConnection, id only: UUID? = nil) throws -> [EaselRecord] {
        let filter = only != nil ? " WHERE id = ?" : ""
        let args: [SQLiteValue] = only.map { [.uuid($0)] } ?? []
        return try db.rows("SELECT id, space_id, title, document, created_at, updated_at, undo FROM easels" + filter, args) { row in
            guard let id = row.uuid(0) else { return nil }
            let raw = row.data(3)
            let decoded = raw.flatMap { try? JSONDecoder().decode(EaselDocument.self, from: $0) }
            let undo = row.data(6).flatMap { try? JSONDecoder().decode([EaselDocument].self, from: $0) } ?? []
            // (#362) Bytes that don't decode are kept as they are (an empty document is shown), never dropped.
            let damaged = decoded == nil && raw.map { !$0.isEmpty } == true ? raw : nil
            return EaselRecord(id: id, spaceID: row.uuid(1), title: row.string(2) ?? "", document: decoded ?? EaselDocument(),
                               createdAt: row.date(4), updatedAt: row.date(5), undo: undo, damagedDocument: damaged)
        }
    }

    /// Saves an Easel and its undo history (the JSON is encoded on the store's queue, not the main actor).
    func saveEasel(_ easel: EaselRecord) {
        write("saveEasel") { db in
            let data = try JSONEncoder().encode(easel.document)
            let undo: SQLiteValue = easel.undo.isEmpty ? .null : .blob(try JSONEncoder().encode(easel.undo))
            try db.run("""
                INSERT INTO easels(id, space_id, title, document, created_at, updated_at, undo) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET space_id = excluded.space_id, title = excluded.title,
                    document = excluded.document, updated_at = excluded.updated_at, undo = excluded.undo
                """, [.uuid(easel.id), .optionalUUID(easel.spaceID), .text(easel.title), .blob(data), .date(easel.createdAt),
                      .date(easel.updatedAt), undo])
        }
    }

    /// (M15b) Moves clip pictures saved inline (before M15b) into files under `root`
    /// (`EaselImageStore.folder`), on the store queue while the store opens. Idempotent: a document without inline
    /// pictures is left alone; a picture whose file can't be written stays inline.
    fileprivate static func moveEaselImagesToFiles(_ db: SQLiteConnection, root: URL) throws {
        let pending = try db.rows("""
            SELECT e.id, s.profile_id, e.document, e.undo FROM easels e JOIN spaces s ON s.id = e.space_id
            WHERE instr(e.document, '"image"') > 0 OR instr(e.undo, '"image"') > 0
            """) { row -> (id: UUID, profileID: UUID, document: Data, undo: Data?)? in
            guard let id = row.uuid(0), let profileID = row.uuid(1), let document = row.data(2) else { return nil }
            return (id, profileID, document, row.data(3))
        }
        guard !pending.isEmpty else { return }
        let decoder = JSONDecoder()
        for entry in pending {
            guard var document = try? decoder.decode(EaselDocument.self, from: entry.document) else { continue }
            var undo = entry.undo.flatMap { try? decoder.decode([EaselDocument].self, from: $0) } ?? []
            let folder = EaselImageStore.folder(root: root, profileID: entry.profileID, easelID: entry.id)
            var changed = false
            func moveOut(_ doc: inout EaselDocument) {
                for index in doc.clips.indices {
                    guard let data = doc.clips[index].image else { continue }
                    let name = EaselImageStore.fileName(for: doc.clips[index].id)
                    let file = folder.appendingPathComponent(name, isDirectory: false)
                    guard FileManager.default.fileExists(atPath: file.path) || EaselImageStore.writeNow(data, to: file) else {
                        continue
                    }
                    doc.clips[index].image = nil
                    doc.clips[index].imageFile = name
                    changed = true
                }
            }
            moveOut(&document)
            for index in undo.indices { moveOut(&undo[index]) }
            guard changed else { continue }
            let undoValue: SQLiteValue = undo.isEmpty ? .null : .blob(try JSONEncoder().encode(undo))
            try db.run("UPDATE easels SET document = ?, undo = ? WHERE id = ?",
                       [.blob(try JSONEncoder().encode(document)), undoValue, .uuid(entry.id)])
        }
    }

    /// (#362) Renames an Easel without touching its document (a damaged one must keep its bytes).
    func renameEasel(_ id: UUID, title: String, updatedAt: Date) {
        write("renameEasel") { db in
            try db.run("UPDATE easels SET title = ?, updated_at = ? WHERE id = ?", [.text(title), .date(updatedAt), .uuid(id)])
        }
    }

    /// Only its Space: a drawing that couldn't be read keeps its bytes (`EaselRecord.damagedDocument`), which `saveEasel` would replace.
    func moveEasel(_ id: UUID, to spaceID: UUID) {
        write("moveEasel") { db in
            try db.run("UPDATE easels SET space_id = ? WHERE id = ?", [.uuid(spaceID), .uuid(id)])
        }
    }

    /// (Managing things) Renames an Easel that is in the archive: its archive row says its name too.
    func renameArchivedEasel(_ id: UUID, title: String) {
        write("renameArchivedEasel") { db in
            try db.transaction {
                try db.run("UPDATE easels SET title = ? WHERE id = ?", [.text(title), .uuid(id)])
                try db.run("UPDATE archived_tabs SET title = ? WHERE id = ? AND kind = 'easel'", [.text(title), .uuid(id)])
            }
        }
    }

    func deleteEasel(_ id: UUID) {
        write("deleteEasel") { db in try db.run("DELETE FROM easels WHERE id = ?", [.uuid(id)]) }
    }

    /// One stored Easel (an archived Easel isn't loaded with the sidebar; restoring it reads it back here).
    func storedEasel(_ id: UUID) async -> EaselRecord? {
        await read(nil) { db in try Self.readEasels(db, id: id).first }
    }

    /// (M14 Library) One Easel's document alone (an archived Easel's thumbnail), without reading every Easel.
    func storedEaselDocument(_ id: UUID) async -> EaselDocument? {
        await read(nil) { db in
            try db.rows("SELECT document FROM easels WHERE id = ?", [.uuid(id)]) { row in
                row.data(0).flatMap { try? JSONDecoder().decode(EaselDocument.self, from: $0) }
            }.first
        }
    }

    /// Easels as stored (tests).
    func storedEasels() async -> [EaselRecord] {
        await read([]) { db in try Self.readEasels(db) }
    }

    // MARK: Extensions (M6)

    private nonisolated struct ExtensionPermissions: Codable {
        var granted: [String] = []
        var denied: [String] = []
        var grantedPatterns: [String] = []
        var deniedPatterns: [String] = []
    }

    fileprivate static func readExtensions(_ db: SQLiteConnection) throws -> [ExtensionRecord] {
        try db.rows("""
            SELECT id, profile_id, directory, name, version, is_enabled, permissions, created_at, allow_private,
                   crx_id, source_store, update_url, side_panel_path
            FROM extensions ORDER BY created_at
            """) { row in
            guard let id = row.uuid(0), let profileID = row.uuid(1), let directory = row.string(2) else { return nil }
            let permissions = (row.string(6)?.data(using: .utf8))
                .flatMap { try? JSONDecoder().decode(ExtensionPermissions.self, from: $0) } ?? ExtensionPermissions()
            return ExtensionRecord(id: id, profileID: profileID, directory: directory, name: row.string(3) ?? "",
                                   version: row.string(4) ?? "", isEnabled: row.bool(5),
                                   grantedPermissions: permissions.granted, deniedPermissions: permissions.denied,
                                   grantedMatchPatterns: permissions.grantedPatterns,
                                   deniedMatchPatterns: permissions.deniedPatterns, allowsPrivate: row.bool(8),
                                   crxID: row.string(9), sourceStore: row.string(10), updateURL: row.string(11),
                                   sidePanelPath: row.string(12), createdAt: row.date(7))
        }
    }

    func saveExtension(_ record: ExtensionRecord) {
        let permissions = ExtensionPermissions(granted: record.grantedPermissions, denied: record.deniedPermissions,
                                               grantedPatterns: record.grantedMatchPatterns,
                                               deniedPatterns: record.deniedMatchPatterns)
        let json = (try? JSONEncoder().encode(permissions)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        write("saveExtension") { db in
            try db.run("""
                INSERT INTO extensions(id, profile_id, directory, name, version, is_enabled, permissions, created_at,
                                       allow_private, crx_id, source_store, update_url, side_panel_path)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, version = excluded.version,
                    is_enabled = excluded.is_enabled, permissions = excluded.permissions,
                    allow_private = excluded.allow_private, crx_id = excluded.crx_id,
                    source_store = excluded.source_store, update_url = excluded.update_url,
                    side_panel_path = excluded.side_panel_path
                """, [.uuid(record.id), .uuid(record.profileID), .text(record.directory), .text(record.name),
                      .text(record.version), .bool(record.isEnabled), .text(json), .date(record.createdAt),
                      .bool(record.allowsPrivate), .optionalText(record.crxID), .optionalText(record.sourceStore),
                      .optionalText(record.updateURL), .optionalText(record.sidePanelPath)])
        }
    }

    func deleteExtension(_ id: UUID) {
        write("deleteExtension") { db in try db.run("DELETE FROM extensions WHERE id = ?", [.uuid(id)]) }
    }

    /// Extensions as stored (tests).
    func storedExtensions() async -> [ExtensionRecord] {
        await read([]) { db in try Self.readExtensions(db) }
    }

    // MARK: History

    static func ftsQuery(for text: String) -> String? { HistoryRank.ftsQuery(for: text) }
    static func frecencyKey(previous: Double?, at now: TimeInterval) -> Double { HistoryRank.key(previous: previous, at: now) }

    /// Records a finished main-frame navigation (only http/https/file are worth remembering).
    func recordVisit(profileID: UUID, url: URL, title: String, at date: Date = Date()) {
        write("recordVisit") { db in
            let urlString = url.absoluteString
            var previous: Double?
            try db.query("SELECT frecency FROM history WHERE profile_id = ? AND url = ?",
                         [.uuid(profileID), .text(urlString)]) { row in previous = row.double(0) }
            let key = Self.frecencyKey(previous: previous, at: date.timeIntervalSince1970)
            try db.run("""
                INSERT INTO history(profile_id, url, title, visit_count, last_visit_at, frecency)
                VALUES (?, ?, ?, 1, ?, ?)
                ON CONFLICT(profile_id, url) DO UPDATE SET
                    title = CASE WHEN excluded.title <> '' THEN excluded.title ELSE history.title END,
                    visit_count = history.visit_count + 1,
                    last_visit_at = excluded.last_visit_at,
                    frecency = excluded.frecency
                """, [.uuid(profileID), .text(urlString), .text(title), .date(date), .real(key)])
        }
    }

    /// (M8) History imported from another browser, in one transaction. Each entry's frecency key treats its
    /// visit count as if all visits happened at its last visit (key = log2(visits) + lastVisit / halfLife), so
    /// imported pages rank like pages visited in Aere. A URL Aere already knows keeps the larger visit count,
    /// the later visit and the larger key. Returns the number of entries written.
    func importHistory(profileID: UUID, entries: [ImportedHistoryEntry]) async -> Int {
        let counts = await importHistoryCounting(profileID: profileID, entries: entries)
        return counts.added + counts.existing
    }

    /// (K4) `importHistory` that says what was new: history is one row per address, so importing the same browser
    /// again never adds visits (the larger count and later visit win). An entry that changes nothing (the address is
    /// here with at least as many visits, a visit at least as recent and a title) counts as `existing`; anything
    /// that adds or raises a row counts as `added`.
    func importHistoryCounting(profileID: UUID, entries: [ImportedHistoryEntry]) async -> Workspace.ImportCounts {
        guard !entries.isEmpty else { return Workspace.ImportCounts() }
        // (Import test 2026-12-19) Up to 50,000 entries: written in transactions of `historyImportChunk`, one queue turn
        // each, so the Command Bar and visit recording aren't held up for the whole import.
        var total = Workspace.ImportCounts()
        for start in stride(from: 0, to: entries.count, by: Self.historyImportChunk) {
            let chunk = Array(entries[start..<min(start + Self.historyImportChunk, entries.count)])
            total = total + (await importHistoryChunk(profileID: profileID, entries: chunk))
        }
        return total
    }

    static let historyImportChunk = 2_000

    private func importHistoryChunk(profileID: UUID, entries: [ImportedHistoryEntry]) async -> Workspace.ImportCounts {
        await read(Workspace.ImportCounts()) { db in
            var counts = Workspace.ImportCounts()
            try db.transaction {
                for entry in entries {
                    let key = log2(Double(max(entry.visitCount, 1))) + entry.lastVisit.timeIntervalSince1970 / Self.frecencyHalfLife
                    // The WHERE leaves a row that would not change untouched, so `changes` is 0 for it.
                    try db.run("""
                        INSERT INTO history(profile_id, url, title, visit_count, last_visit_at, frecency)
                        VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT(profile_id, url) DO UPDATE SET
                            title = CASE WHEN history.title = '' THEN excluded.title ELSE history.title END,
                            visit_count = MAX(history.visit_count, excluded.visit_count),
                            last_visit_at = MAX(history.last_visit_at, excluded.last_visit_at),
                            frecency = MAX(history.frecency, excluded.frecency)
                        WHERE excluded.visit_count > history.visit_count
                            OR excluded.last_visit_at > history.last_visit_at
                            OR excluded.frecency > history.frecency
                            OR (history.title = '' AND excluded.title <> '')
                        """, [.uuid(profileID), .text(entry.url.absoluteString), .text(PageText.singleLine(entry.title)),
                              .int(max(entry.visitCount, 1)), .date(entry.lastVisit), .real(key)])
                    if db.changes > 0 { counts.added += 1 } else { counts.existing += 1 }
                }
            }
            return counts
        }
    }

    func updateHistoryTitle(profileID: UUID, url: URL, title: String) {
        guard !title.isEmpty else { return }
        write("updateHistoryTitle") { db in
            try db.run("UPDATE history SET title = ? WHERE profile_id = ? AND url = ? AND title <> ?",
                       [.text(title), .uuid(profileID), .text(url.absoluteString), .text(title)])
        }
    }

    /// FTS5 match over title + URL, best frecency first.
    func searchHistory(profileID: UUID, text: String, limit: Int = 8) async -> [HistoryHit] {
        guard let match = Self.ftsQuery(for: text) else { return [] }
        return await read([]) { db in
            try db.rows("""
                SELECT h.url, h.title, h.visit_count, h.last_visit_at, h.frecency
                FROM history_fts JOIN history h ON h.id = history_fts.rowid
                WHERE history_fts MATCH ? AND h.profile_id = ?
                ORDER BY h.frecency DESC
                LIMIT ?
                """, [.text(match), .uuid(profileID), .int(limit)], HistoryHit.init(row:))
        }
    }

    /// (M12a) The History card's rows: newest visit first. With text, the same safe FTS5 prefix match as
    /// `searchHistory` (title + URL, every term must match), still ordered by the last visit.
    func historyEntries(profileID: UUID, text: String = "", limit: Int = 200) async -> [HistoryHit] {
        let match = Self.ftsQuery(for: text)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Text with no letters or digits ("*", "\"") matches nothing rather than everything.
        if match == nil, !trimmed.isEmpty { return [] }
        return await read([]) { db in
            if let match {
                return try db.rows("""
                    SELECT h.url, h.title, h.visit_count, h.last_visit_at, h.frecency
                    FROM history_fts JOIN history h ON h.id = history_fts.rowid
                    WHERE history_fts MATCH ? AND h.profile_id = ?
                    ORDER BY h.last_visit_at DESC, h.id DESC
                    LIMIT ?
                    """, [.text(match), .uuid(profileID), .int(limit)], HistoryHit.init(row:))
            }
            return try db.rows("""
                SELECT url, title, visit_count, last_visit_at, frecency
                FROM history WHERE profile_id = ?
                ORDER BY last_visit_at DESC, id DESC
                LIMIT ?
                """, [.uuid(profileID), .int(limit)], HistoryHit.init(row:))
        }
    }

    /// (M12a) Deletes these pages from the profile's history. Returns the number of rows removed. The
    /// `history_ad` trigger removes them from the FTS index too.
    @discardableResult
    func deleteHistory(profileID: UUID, urls: [URL]) async -> Int {
        guard !urls.isEmpty else { return 0 }
        return await read(0) { db in
            var removed = 0
            try db.transaction {
                for url in urls {
                    try db.run("DELETE FROM history WHERE profile_id = ? AND url = ?",
                               [.uuid(profileID), .text(url.absoluteString)])
                    removed += db.changes
                }
            }
            return removed
        }
    }

    /// (M12a) Deletes every page whose host is `host` or a subdomain of it ("example.com" also takes
    /// "www.example.com", never "notexample.com"). URLs are parsed in Swift: a LIKE on the raw text would
    /// also match the host appearing in a path or query.
    @discardableResult
    func deleteHistory(profileID: UUID, host: String) async -> Int {
        let site = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !site.isEmpty else { return 0 }
        let removed = await read(0) { db in
            let doomed = try db.rows("SELECT id, url FROM history WHERE profile_id = ?", [.uuid(profileID)]) { row -> Int? in
                guard let url = row.string(1).flatMap(URL.init(string:)), Self.host(of: url, isWithin: site) else { return nil }
                return row.int(0)
            }
            try db.transaction {
                for id in doomed { try db.run("DELETE FROM history WHERE id = ?", [.int(id)]) }
            }
            return doomed.count
        }
        if removed > 0 { forgetWordsOfDeletedPages() }
        return removed
    }

    /// The search index keeps the words of deleted pages, for a while and in every backup, until it is written anew.
    private func forgetWordsOfDeletedPages() {
        write("forgetWordsOfDeletedPages") { db in try db.execute(Self.rebuildHistoryIndex) }
    }
    nonisolated static let rebuildHistoryIndex = "INSERT INTO history_fts(history_fts) VALUES ('rebuild')"

    /// (M12a) Deletes the profile's pages last visited at or after `since` (nil: all of its history). A page
    /// is one row with its latest visit, so a page also visited before `since` goes too (as in Safari).
    @discardableResult
    func deleteHistory(profileID: UUID, since: Date?) async -> Int {
        let removed = await read(0) { db in
            if let since {
                try db.run("DELETE FROM history WHERE profile_id = ? AND last_visit_at >= ?",
                           [.uuid(profileID), .date(since)])
            } else {
                try db.run("DELETE FROM history WHERE profile_id = ?", [.uuid(profileID)])
            }
            return db.changes
        }
        if removed > 0 { forgetWordsOfDeletedPages() }
        return removed
    }

    /// What `takeHistory` took: the page with its visits, and its vector in the history index (nil: it had none).
    struct TakenHistory: Sendable {
        struct Vector: Sendable {
            var model: String
            var titleHash: Int64
            var hasText: Bool
            var data: Data
            var updatedAt: Date
        }
        var hit: HistoryHit
        var vector: Vector?
    }

    /// Which pages to take: one, or every page of a site (`deleteHistory(profileID:host:)`).
    enum HistoryPages: Sendable {
        case page(URL)
        case site(String)
    }

    /// Deletes pages from the profile's history and returns them whole, for Undo (`restoreHistory`).
    func takeHistory(profileID: UUID, _ pages: HistoryPages) async -> [TakenHistory] {
        var which = "h.profile_id = ?", values = [SQLiteValue.uuid(profileID)]
        if case .page(let url) = pages {
            which += " AND h.url = ?"
            values.append(.text(url.absoluteString))
        }
        return await read([]) { [which, values] db in
            let rows = try db.rows("""
                SELECT h.url, h.title, h.visit_count, h.last_visit_at, h.frecency, v.model, v.title_hash, v.has_text, v.vector, v.updated_at, h.id
                FROM history h LEFT JOIN page_vectors v ON v.profile_id = h.profile_id AND v.url = h.url
                WHERE \(which)
                """, values) { row -> (id: Int, taken: TakenHistory)? in
                guard let hit = HistoryHit(row: row) else { return nil }
                if case .site(let site) = pages, !Self.host(of: hit.url, isWithin: site) { return nil }
                let vector = row.data(8).map {
                    TakenHistory.Vector(model: row.string(5) ?? "", titleHash: row.int64(6), hasText: row.bool(7), data: $0, updatedAt: row.date(9))
                }
                return (row.int(10), TakenHistory(hit: hit, vector: vector))
            }
            // `history_ad` takes them from the search index too, `history_vectors_ad` their vectors.
            try db.transaction { for row in rows { try db.run("DELETE FROM history WHERE id = ?", [.int(row.id)]) } }
            return rows.map(\.taken)
        }
    }

    /// Undo of `takeHistory`: the same titles, visit counts and times. A page visited again meanwhile has both: the visits
    /// added up, the later time.
    func restoreHistory(profileID: UUID, _ taken: [TakenHistory]) {
        guard !taken.isEmpty else { return }
        write("restoreHistory") { db in
            try db.transaction {
                // The profile was deleted meanwhile: there is nothing to put it back into.
                guard try db.scalarInt("SELECT COUNT(*) FROM profiles WHERE id = ?", [.uuid(profileID)]) > 0 else { return }
                for entry in taken {
                    let hit = entry.hit, url = SQLiteValue.text(hit.url.absoluteString)
                    var since: Double?
                    try db.query("SELECT frecency FROM history WHERE profile_id = ? AND url = ?", [.uuid(profileID), url]) { since = $0.double(0) }
                    // Keys are log2 of a decayed count: counts add up, keys don't.
                    let key = since.map { max($0, hit.frecency) + log2(1 + pow(2, -abs($0 - hit.frecency))) } ?? hit.frecency
                    try db.run("""
                        INSERT INTO history(profile_id, url, title, visit_count, last_visit_at, frecency) VALUES (?, ?, ?, ?, ?, ?)
                        ON CONFLICT(profile_id, url) DO UPDATE SET
                            title = CASE WHEN history.title <> '' THEN history.title ELSE excluded.title END,
                            visit_count = history.visit_count + excluded.visit_count,
                            last_visit_at = MAX(history.last_visit_at, excluded.last_visit_at), frecency = excluded.frecency
                        """, [.uuid(profileID), url, .text(hit.title), .int(hit.visitCount), .date(hit.lastVisitAt), .real(key)])
                    guard let vector = entry.vector else { continue }
                    try db.run("""
                        INSERT INTO page_vectors(profile_id, url, model, title_hash, has_text, vector, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(profile_id, url) DO NOTHING
                        """, [.uuid(profileID), url, .text(vector.model), .integer(vector.titleHash), .bool(vector.hasText),
                              .blob(vector.data), .date(vector.updatedAt)])
                }
            }
        }
    }

    /// True when `url`'s host is `site` or a subdomain of the same site (case-insensitive; IPv6 brackets ignored).
    nonisolated static func host(of url: URL, isWithin site: String) -> Bool {
        url.host().map { SiteIdentity.host($0, isWithin: site) } ?? false
    }

    func historyCount(profileID: UUID? = nil) async -> Int {
        await rowCount("history", profileID: profileID)
    }

    /// Rows of `table`, of one profile or of all (tests).
    private func rowCount(_ table: String, profileID: UUID?) async -> Int {
        await read(0) { db in
            guard let profileID else { return try db.scalarInt("SELECT COUNT(*) FROM \(table)") }
            return try db.scalarInt("SELECT COUNT(*) FROM \(table) WHERE profile_id = ?", [.uuid(profileID)])
        }
    }

    // MARK: Archive

    /// Moves a Today tab into the archive in one transaction.
    func archive(_ record: ArchivedTabRecord) {
        write("archive") { db in
            try db.transaction {
                try db.run("""
                    INSERT OR REPLACE INTO archived_tabs(id, profile_id, space_id, url, title, interaction_state,
                                                         archived_at, last_active_at, kind)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.uuid(record.id), .uuid(record.profileID), .optionalUUID(record.spaceID), .optionalText(record.url),
                          .text(record.title), .optionalBlob(record.interactionState.flatMap { SavedTabState.forDisk($0) }), .date(record.archivedAt),
                          .date(record.lastActiveAt), .text(record.kind)])
                try db.run("DELETE FROM sidebar_items WHERE id = ?", [.uuid(record.id)])
            }
        }
    }

    /// The profile's archive, newest first (without interaction-state blobs).
    func archivedTabs(profileID: UUID, limit: Int = 200) async -> [ArchivedTabRecord] {
        await read([]) { db in
            try db.rows("""
                SELECT id, profile_id, space_id, url, title, NULL, archived_at, last_active_at, kind
                FROM archived_tabs WHERE profile_id = ? ORDER BY archived_at DESC LIMIT ?
                """, [.uuid(profileID), .int(limit)], ArchivedTabRecord.init(row:))
        }
    }

    /// Everything of this kind ("tab", "note", "easel") the profile's archive holds.
    func archivedIDs(profileID: UUID, kind: String) async -> [UUID] {
        await read([]) { db in
            try db.rows("SELECT id FROM archived_tabs WHERE profile_id = ? AND kind = ?", [.uuid(profileID), .text(kind)]) { $0.uuid(0) }
        }
    }

    /// When this was archived; nil when it isn't in the archive.
    func archivedDate(_ id: UUID) async -> Date? {
        await read(nil) { db in
            try db.rows("""
                SELECT id, profile_id, space_id, url, title, NULL, archived_at, last_active_at, kind
                FROM archived_tabs WHERE id = ?
                """, [.uuid(id)], ArchivedTabRecord.init(row:)).first?.archivedAt
        }
    }

    /// Removes one archived tab and returns it with its interaction state (for restore).
    func takeArchivedTab(_ id: UUID) async -> ArchivedTabRecord? {
        await read(nil) { db in
            let record = try db.rows("""
                SELECT id, profile_id, space_id, url, title, interaction_state, archived_at, last_active_at, kind
                FROM archived_tabs WHERE id = ?
                """, [.uuid(id)], ArchivedTabRecord.init(row:)).first
            try db.run("DELETE FROM archived_tabs WHERE id = ?", [.uuid(id)])
            return record
        }
    }

    /// Ends what is in the archive for good: its archive row, and a note's text or a Sketchbook's drawing. Nothing happens to
    /// one that isn't in the archive (it was brought back meanwhile).
    func deleteArchivedItems(_ ids: [UUID]) {
        write("deleteArchivedItems", changesShelf: true) { db in
            try db.transaction {
                for id in ids {
                    try db.run("DELETE FROM notes WHERE id IN (SELECT id FROM archived_tabs WHERE id = ? AND kind = 'note')", [.uuid(id)])
                    try db.run("DELETE FROM easels WHERE id IN (SELECT id FROM archived_tabs WHERE id = ? AND kind = 'easel')", [.uuid(id)])
                    try db.run("DELETE FROM archived_tabs WHERE id = ?", [.uuid(id)])
                }
            }
        }
    }

    /// Deletes every archived row older than `cutoff` and, for archived Easels, their `easels` documents (only rows of
    /// `kind = 'easel'`: an Easel still in the sidebar has no archive row). Returns the expired Easels so the caller
    /// can remove their picture folders. (Sync) A note that sync brought (`space_id` is null) stays, and so does every
    /// note while sync is on, and one that synced before, or turning sync on again would take it from the person's other devices:
    /// not because a month went by.
    func expireArchive(before cutoff: Date) async -> [ExpiredEasel] {
        await read([]) { db in
            var easels: [ExpiredEasel] = []
            let isSyncing = try db.scalarInt("SELECT COUNT(*) FROM sync_state WHERE key = 'on' AND value = ?", [.blob(Data("1".utf8))]) > 0
            let stays = isSyncing ? "kind = 'note'" : "kind = 'note' AND (space_id IS NULL OR EXISTS(SELECT 1 FROM sync_records r WHERE r.is_here = 1 AND r.local_id = archived_tabs.id AND r.name LIKE 'note.%'))"
            try db.transaction {
                // (M14) An archived note's text goes with its archive row (the index follows by trigger).
                try db.run("""
                    DELETE FROM notes WHERE id IN (SELECT id FROM archived_tabs WHERE kind = 'note' AND archived_at < ? AND NOT (\(stays)))
                    """, [.date(cutoff)])
                easels = try db.rows("SELECT id, profile_id FROM archived_tabs WHERE kind = 'easel' AND archived_at < ?",
                                     [.date(cutoff)]) { row in
                    guard let id = row.uuid(0), let profile = row.uuid(1) else { return nil }
                    return ExpiredEasel(profileID: profile, easelID: id)
                }
                try db.run("""
                    DELETE FROM easels WHERE id IN (SELECT id FROM archived_tabs WHERE kind = 'easel' AND archived_at < ?)
                    """, [.date(cutoff)])
                try db.run("DELETE FROM archived_tabs WHERE archived_at < ? AND NOT (\(stays))", [.date(cutoff)])
            }
            return easels
        }
    }

    struct ExpiredEasel: Sendable {
        let profileID: UUID
        let easelID: UUID
    }

    // MARK: Diagnostics (tests, debugging)

    struct Diagnostics: Sendable, Equatable {
        var journalMode: String
        var userVersion: Int
        var foreignKeys: Bool
        var tables: [String]
    }

    func diagnostics() async -> Diagnostics? {
        await read(nil) { db in
            let tables = try db.rows("SELECT name FROM sqlite_master WHERE type IN ('table') ORDER BY name") { $0.string(0) }
            return Diagnostics(journalMode: try db.scalarString("PRAGMA journal_mode") ?? "",
                               userVersion: try db.scalarInt("PRAGMA user_version"),
                               foreignKeys: try db.scalarInt("PRAGMA foreign_keys") == 1,
                               tables: tables)
        }
    }
}

// MARK: - History index (M16d)

/// A page's vector row, for tests and diagnostics (the vector itself is not exposed).
nonisolated struct PageVectorInfo: Sendable, Equatable {
    var model: String
    var hasText: Bool
    var titleHash: Int64
}

extension AereStore {
    /// Stores the page's vector. The page must have a history row (a vector without one would outlive a clear). A
    /// title-only vector never replaces one made from the page's text.
    func upsertPageVector(profileID: UUID, url: URL, model: String, titleHash: Int64, hasText: Bool, vector: Data) {
        write("upsertPageVector") { db in
            try db.run("""
                INSERT INTO page_vectors(profile_id, url, model, title_hash, has_text, vector, updated_at)
                SELECT ?, ?, ?, ?, ?, ?, ?
                WHERE EXISTS (SELECT 1 FROM history WHERE profile_id = ? AND url = ?)
                ON CONFLICT(profile_id, url) DO UPDATE SET
                    model = excluded.model, title_hash = excluded.title_hash, has_text = excluded.has_text,
                    vector = excluded.vector, updated_at = excluded.updated_at
                WHERE excluded.has_text = 1 OR page_vectors.has_text = 0
                """, [.uuid(profileID), .text(url.absoluteString), .text(model), .integer(titleHash), .bool(hasText),
                      .blob(vector), .date(Date()), .uuid(profileID), .text(url.absoluteString)])
        }
    }

    func pageVectorInfo(profileID: UUID, url: URL) async -> PageVectorInfo? {
        await read(nil) { db in
            try db.rows("SELECT model, has_text, title_hash FROM page_vectors WHERE profile_id = ? AND url = ?",
                        [.uuid(profileID), .text(url.absoluteString)]) { row in
                PageVectorInfo(model: row.string(0) ?? "", hasText: row.bool(1), titleHash: row.int64(2))
            }.first
        }
    }

    func pageVectorCount(profileID: UUID? = nil) async -> Int {
        await rowCount("page_vectors", profileID: profileID)
    }

    /// Deletes the history index of every profile; the history itself stays.
    func deletePageVectors(now: Date = Date()) {
        write("deletePageVectors") { db in
            try db.transaction {
                try db.run("DELETE FROM page_vectors")
                try db.run("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)",
                           [.text(Self.historyIndexDeletedKey), .text(String(now.timeIntervalSince1970))])
            }
        }
    }

    /// The `meta` key of when the history index was last deleted.
    nonisolated static let historyIndexDeletedKey = "history_index_deleted_at"

    /// History rows with no vector yet (newest first), for the background catch-up: only pages visited since the index was
    /// last deleted, or a deleted index would fill itself again.
    func pagesWithoutVectors(profileID: UUID, limit: Int) async -> [(url: URL, title: String)] {
        await read([]) { db in
            try db.rows("""
                SELECT h.url, h.title FROM history h
                LEFT JOIN page_vectors v ON v.profile_id = h.profile_id AND v.url = h.url
                WHERE h.profile_id = ? AND v.url IS NULL
                    AND h.last_visit_at > COALESCE((SELECT CAST(value AS REAL) FROM meta WHERE key = ?), 0)
                ORDER BY h.last_visit_at DESC LIMIT ?
                """, [.uuid(profileID), .text(Self.historyIndexDeletedKey), .int(limit)]) { row in
                row.string(0).flatMap(URL.init(string:)).map { (url: $0, title: row.string(1) ?? "") }
            }
        }
    }

    /// The pages whose vectors are closest to `query` (a unit vector from `model`), best first, scoring at least
    /// `minScore`. Brute-force cosine inside the store queue: rows stream through one reused buffer, so nothing the
    /// size of the index is held in memory.
    func nearestPages(profileID: UUID, model: String, query: [Float], limit: Int, minScore: Float) async -> [(hit: HistoryHit, score: Float)] {
        guard !query.isEmpty, limit > 0 else { return [] }
        return await read([]) { db in
            var best: [(url: String, score: Float)] = []
            var buffer: [Float] = []
            try db.query("SELECT url, vector FROM page_vectors WHERE profile_id = ? AND model = ?",
                         [.uuid(profileID), .text(model)]) { row in
                guard let url = row.string(0), let blob = row.data(1),
                      VectorMath.decode(blob, count: query.count, into: &buffer) else { return }
                let score = VectorMath.dot(query, buffer)
                guard score >= minScore else { return }
                if best.count < limit {
                    best.append((url, score))
                } else if let lowest = best.indices.min(by: { best[$0].score < best[$1].score }), score > best[lowest].score {
                    best[lowest] = (url, score)
                }
            }
            best.sort { $0.score > $1.score }
            return try best.compactMap { entry in
                try db.rows("""
                    SELECT url, title, visit_count, last_visit_at, frecency FROM history WHERE profile_id = ? AND url = ?
                    """, [.uuid(profileID), .text(entry.url)], HistoryHit.init(row:)).first.map { (hit: $0, score: entry.score) }
            }
        }
    }
}

extension HistoryHit {
    /// A row of `SELECT url, title, visit_count, last_visit_at, frecency` (nil when the stored URL no longer parses).
    fileprivate nonisolated init?(row: SQLiteRow) {
        guard let url = row.string(0).flatMap(URL.init(string:)) else { return nil }
        self.init(url: url, title: row.string(1) ?? "", visitCount: row.int(2), lastVisitAt: row.date(3), frecency: row.double(4))
    }
}

extension ArchivedTabRecord {
    /// A row of `SELECT id, profile_id, space_id, url, title, interaction_state, archived_at, last_active_at, kind`.
    fileprivate nonisolated init?(row: SQLiteRow) {
        guard let id = row.uuid(0), let profile = row.uuid(1) else { return nil }
        self.init(id: id, profileID: profile, spaceID: row.uuid(2), url: row.string(3), title: row.string(4) ?? "",
                  interactionState: row.data(5), archivedAt: row.date(6), lastActiveAt: row.date(7),
                  kind: row.string(8) ?? "tab")
    }
}
