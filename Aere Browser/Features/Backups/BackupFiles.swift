//
//  BackupFiles.swift
//  Aere Browser
//
//  (Gap round 2026-12-10, local backups) Everything a backup does to files, off the main actor: the manifest, the
//  folder names, SHA-256 hashing, verification, rotation (7 daily + 4 weekly + a size cap) and the restore swap.
//
//  A backup is `<backups root>/<yyyy-MM-dd-HHmmss>/` holding `aere.sqlite` (a VACUUM INTO snapshot taken on the
//  store's own queue), `settings.plist` (the launch's `aere.*` defaults, never WebKit data, cookies or passwords),
//  `EaselImages/`, `Captures/`, `TabTitles/` and `manifest.json` (version, app version, created, schema version,
//  counts, and every file's size and SHA-256). It is written as `<name>.partial` and renamed when complete, so a
//  folder with a final name is never half written by Aere itself.
//

import CryptoKit
import Foundation
import os

nonisolated enum BackupError: Error, Equatable, Sendable, LocalizedError {
    case storeUnavailable
    case alreadyRunning
    case snapshotFailed(String)
    case copyFailed(String)
    case noManifest
    case unreadableManifest
    case newerBackup(Int)
    case newerSchema(found: Int, supported: Int)
    case missingDatabase
    case unsafePath(String)
    case missingFile(String)
    case sizeMismatch(String)
    case hashMismatch(String)
    case integrityFailed(String)
    case notFound(String)
    case restoreFailed(String)
    case waitingToRestore

    var errorDescription: String? {
        switch self {
        case .storeUnavailable: "Aere can't save right now, so there is nothing to back up."
        case .alreadyRunning: "A backup is already running."
        case .snapshotFailed(let why): "The database couldn't be copied (\(why))."
        case .copyFailed(let why): "The backup couldn't be written (\(why))."
        case .noManifest: "This backup has no manifest, so it is incomplete."
        case .unreadableManifest: "This backup's manifest is damaged."
        case .newerBackup: "This backup was made by a newer version of Aere."
        case .newerSchema: "This backup holds data from a newer version of Aere."
        case .missingDatabase: "This backup has no database."
        case .unsafePath(let path): "This backup lists a file outside itself (\(path))."
        case .missingFile(let path): "This backup is incomplete: “\(path)” is missing."
        case .sizeMismatch(let path): "This backup is damaged: “\(path)” has the wrong size."
        case .hashMismatch(let path): "This backup is damaged: “\(path)” doesn't match its checksum."
        case .integrityFailed(let why): "This backup's database failed its check (\(why))."
        case .notFound(let name): "The backup “\(name)” no longer exists."
        case .restoreFailed(let why): "The backup couldn't be restored (\(why)). Your current data was not changed."
        case .waitingToRestore: "it is swapped in the next time Aere starts."
        }
    }
}

nonisolated struct BackupManifest: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var path: String
        var size: Int64
        var sha256: String
    }

    struct Counts: Codable, Equatable, Sendable {
        var spaces: Int
        var notes: Int
        var easels: Int
    }

    static let currentVersion = 1
    static let fileName = "manifest.json"

    var version: Int
    var appVersion: String
    var created: Date
    var schemaVersion: Int
    var counts: Counts
    var files: [Entry]
    /// (Sync) Until then a newer backup of the same day doesn't take this one's place. Set when the backup is the only way back.
    var keepUntil: Date?

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// What the restore card and the status line know about one folder under the backups root.
nonisolated struct BackupListing: Equatable, Sendable, Identifiable {
    var id: String { name }
    let name: String
    let url: URL
    let created: Date
    /// nil when the manifest is missing or unreadable.
    let manifest: BackupManifest?
    /// Set when a quick check (manifest readable, listed files present with their sizes) failed.
    let damage: String?
    /// On-disk size when there is no manifest.
    let bytes: Int64

    var isDamaged: Bool { damage != nil }
}

/// (Managing things) The names of the backups that were deleted a moment ago and whose Undo is still offered. Their folders are
/// still there, and the pruning, which deletes for good and works off the main actor, must leave them alone.
nonisolated final class BackupsTakenOff: Sendable {
    private let names = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    func contains(_ name: String) -> Bool { names.withLock { $0.contains(name) } }
    /// False: it was in already.
    @discardableResult
    func insert(_ name: String) -> Bool { names.withLock { $0.insert(name).inserted } }
    func remove(_ name: String) { names.withLock { _ = $0.remove(name) } }
    func removeAll() { names.withLock { $0 = [] } }

    /// Deletes the folder at `url` unless it is in here. Nothing can get in meanwhile.
    func deleteFolder(at url: URL) -> Bool {
        names.withLock { !$0.contains(url.lastPathComponent) && (try? FileManager.default.removeItem(at: url)) != nil }
    }

    /// `folder` and `other` change places in one step, never while one is being deleted. False: `folder` is gone.
    func swap(_ folder: URL, with other: URL) -> Bool {
        names.withLock { _ in renamex_np(other.path, folder.path, UInt32(RENAME_SWAP)) == 0 }
    }
}

nonisolated struct DatabaseSnapshotInfo: Sendable, Equatable {
    let schemaVersion: Int
    let spaces: Int
    let notes: Int
    let easels: Int
}

nonisolated enum BackupFiles {
    static let databaseName = "aere.sqlite"
    static let settingsName = "settings.plist"
    /// Mirrors `EaselImageStore.folderName`, `CaptureStore.folderName` and `TabTitleFile.folderName`; a test pins the
    /// equality (these are main-actor types, this file runs off the main actor).
    static let folderNames = ["EaselImages", "Captures", "TabTitles"]
    /// Where the pieces of a backup are while Aere runs: pictures, which other programs may be given, apart from what only Aere reads.
    struct Storage: Equatable, Sendable {
        let pictures: URL
        let protected: URL

        func url(of name: String) -> URL { (["EaselImages", "Captures"].contains(name) ? pictures : protected).appendingPathComponent(name) }
    }

    static let pendingMarkerName = "pending-restore.json"
    static let replacedPrefix = "Replaced-"
    static let stagingPrefix = ".restore-staging-"
    /// How long a `Replaced-*` folder (the data a restore set aside) is kept.
    static let replacedKeepSeconds: TimeInterval = 30 * 24 * 3600
    static let defaultMaxBytes: Int64 = 2 << 30

    // MARK: Names

    /// The folder names' timestamp format (a new formatter each time: callers run on any thread).
    private static func folderNameFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }

    static func timestampName(_ date: Date) -> String { folderNameFormatter().string(from: date) }

    /// `2026-12-10-031500` or `2026-12-10-031500-2` (a second backup within the same second).
    static func isBackupFolderName(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}(-\d+)?$"#, options: .regularExpression) != nil
    }

    static func date(fromFolderName name: String) -> Date? {
        guard isBackupFolderName(name) else { return nil }
        return folderNameFormatter().date(from: String(name.prefix(17)))
    }

    /// A folder name for `date` that doesn't exist (nor as `.partial`) under `root`.
    static func uniqueName(for date: Date, in root: URL) -> String {
        let base = timestampName(date)
        let fileManager = FileManager.default
        func taken(_ name: String) -> Bool {
            fileManager.fileExists(atPath: root.appendingPathComponent(name).path)
                || fileManager.fileExists(atPath: root.appendingPathComponent(name + ".partial").path)
        }
        if !taken(base) { return base }
        var suffix = 2
        while taken("\(base)-\(suffix)") { suffix += 1 }
        return "\(base)-\(suffix)"
    }

    // MARK: Files

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func size(of url: URL) throws -> Int64 {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Returns once the file is on the disk itself, where a power cut can't take it any more.
    static func writeThrough(_ url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        if fcntl(file.fileDescriptor, F_FULLFSYNC) != 0, fsync(file.fileDescriptor) != 0 { throw CocoaError(.fileWriteUnknown) }
    }

    /// (Owner 2026-12-24) Lets the file system keep the file compressed, where that saves space. It reads as before, in an older
    /// Aere too, with the same size and checksum; opened to be written to, as a restored database is, it is a plain file again.
    static func compress(_ url: URL) {
        let packed = url.appendingPathExtension("packed")
        defer { try? FileManager.default.removeItem(at: packed) }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        // (Without --noclone ditto clones the file, as it is.)
        ditto.arguments = ["--noclone", "--hfsCompression", url.path, packed.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        guard (try? ditto.run()) != nil else { return }
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0, let hash = try? sha256(of: url), (try? sha256(of: packed)) == hash,
              (try? writeThrough(packed)) != nil else { return }
        _ = rename(packed.path, url.path)
    }

    /// Regular files (never symlinks) under `folder`, as paths relative to it.
    static func regularFiles(under folder: URL) -> [String] {
        let root = folder.resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: []) else { return [] }
        var result: [String] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  url.lastPathComponent != ".DS_Store" else { continue }
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(root.path + "/") else { continue }
            result.append(String(path.dropFirst(root.path.count + 1)))
        }
        return result.sorted()
    }

    /// A manifest path may only name a file inside the backup: no absolute path, no `..`, and only the five known roots.
    static func isSafe(relativePath path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        if parts.count == 1 { return parts[0] == databaseName || parts[0] == settingsName }
        return folderNames.contains(parts[0])
    }

    // MARK: Writing a backup

    /// Copies the folders next to the snapshot, writes the settings, hashes everything, writes the manifest and
    /// renames `partial` to `final`. `partial` must already hold `aere.sqlite`.
    static func finishBackup(partial: URL, final: URL, storage: Storage, settingsPlist: Data?, snapshot: DatabaseSnapshotInfo,
                             appVersion: String, now: Date, keepUntil: Date? = nil) throws -> BackupListing {
        let fileManager = FileManager.default
        // (#1212) A snapshot that fails its own check is never kept as a backup.
        try checkDatabase(partial.appendingPathComponent(databaseName), expectedSchema: snapshot.schemaVersion)
        for folder in folderNames {
            let source = storage.url(of: folder)
            for relative in regularFiles(under: source) {
                let target = partial.appendingPathComponent(folder).appendingPathComponent(relative)
                do {
                    try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.copyItem(at: source.appendingPathComponent(relative), to: target)
                } catch {
                    // A picture deleted between listing and copying is not a failed backup.
                    if fileManager.fileExists(atPath: source.appendingPathComponent(relative).path) {
                        throw BackupError.copyFailed(error.localizedDescription)
                    }
                }
            }
        }
        if let settingsPlist {
            do { try settingsPlist.write(to: partial.appendingPathComponent(settingsName), options: .atomic) } catch {
                throw BackupError.copyFailed(error.localizedDescription)
            }
        }
        var entries: [BackupManifest.Entry] = []
        for relative in regularFiles(under: partial) where relative != BackupManifest.fileName {
            let url = partial.appendingPathComponent(relative)
            entries.append(.init(path: relative, size: (try? size(of: url)) ?? 0, sha256: try sha256(of: url)))
        }
        compress(partial.appendingPathComponent(databaseName))
        let manifest = BackupManifest(version: BackupManifest.currentVersion, appVersion: appVersion, created: now,
                                      schemaVersion: snapshot.schemaVersion,
                                      counts: .init(spaces: snapshot.spaces, notes: snapshot.notes, easels: snapshot.easels),
                                      files: entries, keepUntil: keepUntil)
        do {
            try BackupManifest.encoder().encode(manifest)
                .write(to: partial.appendingPathComponent(BackupManifest.fileName), options: .atomic)
            try fileManager.moveItem(at: partial, to: final)
        } catch {
            throw BackupError.copyFailed(error.localizedDescription)
        }
        return BackupListing(name: final.lastPathComponent, url: final, created: now, manifest: manifest, damage: nil,
                             bytes: manifest.totalBytes)
    }

    // MARK: Reading and checking

    static func readManifest(_ folder: URL) throws -> BackupManifest {
        let url = folder.appendingPathComponent(BackupManifest.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { throw BackupError.noManifest }
        guard let data = try? Data(contentsOf: url),
              let manifest = try? BackupManifest.decoder().decode(BackupManifest.self, from: data) else {
            throw BackupError.unreadableManifest
        }
        return manifest
    }

    /// The cheap check the restore card uses: a readable manifest and every listed file present with its size.
    static func quickCheck(_ folder: URL) throws -> BackupManifest {
        let manifest = try readManifest(folder)
        try checkShape(manifest)
        for entry in manifest.files {
            let url = folder.appendingPathComponent(entry.path)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular else { throw BackupError.missingFile(entry.path) }
            guard (attributes[.size] as? NSNumber)?.int64Value == entry.size else { throw BackupError.sizeMismatch(entry.path) }
        }
        return manifest
    }

    private static func checkShape(_ manifest: BackupManifest) throws {
        guard manifest.version >= 1, manifest.version <= BackupManifest.currentVersion else {
            throw BackupError.newerBackup(manifest.version)
        }
        guard manifest.schemaVersion <= AereStore.schemaVersion else {
            throw BackupError.newerSchema(found: manifest.schemaVersion, supported: AereStore.schemaVersion)
        }
        for entry in manifest.files where !isSafe(relativePath: entry.path) { throw BackupError.unsafePath(entry.path) }
        guard manifest.files.contains(where: { $0.path == databaseName }) else { throw BackupError.missingDatabase }
    }

    /// The full check run before a restore: the quick check plus every file's SHA-256.
    @discardableResult
    static func verify(_ folder: URL) throws -> BackupManifest {
        let manifest = try quickCheck(folder)
        for entry in manifest.files {
            let hash = try? sha256(of: folder.appendingPathComponent(entry.path))
            guard hash == entry.sha256 else { throw BackupError.hashMismatch(entry.path) }
        }
        return manifest
    }

    /// `PRAGMA integrity_check` and `user_version` of a database copy.
    static func checkDatabase(_ url: URL, expectedSchema: Int) throws {
        let connection: SQLiteConnection
        do { connection = try SQLiteConnection(url: url) } catch { throw BackupError.integrityFailed("it can't be opened") }
        defer { connection.close() }
        do {
            let answer = try connection.scalarString("PRAGMA integrity_check") ?? "no answer"
            guard answer == "ok" else { throw BackupError.integrityFailed(String(answer.prefix(120))) }
            let version = try connection.scalarInt("PRAGMA user_version")
            guard version == expectedSchema else { throw BackupError.integrityFailed("schema \(version), expected \(expectedSchema)") }
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.integrityFailed("it can't be read")
        }
    }

    // MARK: Listing

    /// Every `<timestamp>` folder under `root`, newest first. Folders with other names are not ours and are ignored.
    static func listBackups(in root: URL) -> [BackupListing] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var listings: [BackupListing] = []
        for name in names where isBackupFolderName(name) {
            let url = root.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let nameDate = date(fromFolderName: name) ?? .distantPast
            do {
                let manifest = try quickCheck(url)
                listings.append(.init(name: name, url: url, created: manifest.created, manifest: manifest, damage: nil,
                                      bytes: manifest.totalBytes))
            } catch {
                let manifest = try? readManifest(url)
                let reason = (error as? BackupError)?.errorDescription ?? error.localizedDescription
                listings.append(.init(name: name, url: url, created: manifest?.created ?? nameDate, manifest: manifest,
                                      damage: reason, bytes: manifest?.totalBytes ?? folderBytes(url)))
            }
        }
        return listings.sorted { $0.created > $1.created }
    }

    static func folderBytes(_ folder: URL) -> Int64 {
        regularFiles(under: folder).reduce(Int64(0)) { total, relative in
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(relative).path)
            return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    // MARK: Rotation

    /// The newest backup that can count as "the last one": undamaged and not dated in the future. (#1222) A clock that
    /// was once set ahead left a "newest" backup in the future, so `now - newest` stayed negative and no automatic
    /// backup was made until real time caught up.
    static func newestUsable(_ listings: [BackupListing], now: Date, slack: TimeInterval = 300) -> Date? {
        listings.filter { !$0.isDamaged && $0.created <= now.addingTimeInterval(slack) }.map(\.created).max()
    }

    /// Which backups to keep: the newest of each of the 7 most recent days that have one, then the newest of each of
    /// the 4 most recent other weeks, plus `protected`; then, while the total is over `maxBytes`, the oldest go (never
    /// the newest backup and never a protected one).
    static func namesToKeep(_ items: [(name: String, date: Date, bytes: Int64)], protected: Set<String> = [],
                            dailyCount: Int = 7, weeklyCount: Int = 4, maxBytes: Int64 = defaultMaxBytes,
                            calendar: Calendar = Calendar(identifier: .iso8601)) -> Set<String> {
        let sorted = items.sorted { $0.date > $1.date }
        var keep = Set<String>()
        var days = Set<Date>()
        for item in sorted {
            let day = calendar.startOfDay(for: item.date)
            if days.contains(day) { continue }
            guard days.count < dailyCount else { break }
            days.insert(day)
            keep.insert(item.name)
        }
        var weeks = Set<DateComponents>()
        for item in sorted where !days.contains(calendar.startOfDay(for: item.date)) {
            let week = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: item.date)
            if weeks.contains(week) { continue }
            guard weeks.count < weeklyCount else { break }
            weeks.insert(week)
            keep.insert(item.name)
        }
        let known = Set(sorted.map(\.name))
        keep.formUnion(protected.intersection(known))
        let bytes = Dictionary(uniqueKeysWithValues: sorted.map { ($0.name, $0.bytes) })
        var total = keep.reduce(Int64(0)) { $0 + (bytes[$1] ?? 0) }
        for item in sorted.reversed() where total > maxBytes {
            guard keep.contains(item.name), item.name != sorted.first?.name, !protected.contains(item.name) else { continue }
            keep.remove(item.name)
            total -= item.bytes
        }
        return keep
    }

    /// Deletes every backup folder (and stale `.partial` left by a crashed run) that rotation doesn't keep. Returns
    /// the names removed. One in `takenOff` stays and takes no other's place. Never touches the pending marker or anything not named like a backup; `Replaced-*` goes after 30 days.
    @discardableResult
    static func rotate(in root: URL, protected: Set<String>, takenOff: BackupsTakenOff = .init(), maxBytes: Int64 = defaultMaxBytes, now: Date = Date(),
                       calendar: Calendar = Calendar(identifier: .iso8601)) -> [String] {
        let fileManager = FileManager.default
        // (#1222) A damaged folder neither takes a day's slot (it would push out the good backup of that day) nor is
        // deleted: Aere only deletes what it wrote and could verify; the list shows it greyed out.
        let listings = listBackups(in: root).filter { !$0.isDamaged && !takenOff.contains($0.name) }
        let promised = listings.filter { ($0.manifest?.keepUntil ?? .distantPast) > now }.map(\.name)
        let keep = namesToKeep(listings.map { ($0.name, $0.created, $0.bytes) }, protected: protected.union(promised), maxBytes: maxBytes,
                               calendar: calendar)
        var removed: [String] = []
        for listing in listings where !keep.contains(listing.name) {
            if takenOff.deleteFolder(at: listing.url) { removed.append(listing.name) }
        }
        func removeLeftovers(olderThan seconds: TimeInterval, undated: Date = .distantPast, where matches: (String) -> Bool) {
            for name in (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? [] where matches(name) {
                let url = root.appendingPathComponent(name)
                let modified = (try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date ?? undated
                if now.timeIntervalSince(modified) > seconds { try? fileManager.removeItem(at: url) }
            }
        }
        removeLeftovers(olderThan: 3600) { name in
            let base = String(name.dropLast(".partial".count))
            return name.hasSuffix(".partial") && isBackupFolderName(base) && !protected.contains(base)
        }
        // (#1222) A restore that crashed leaves its staging copy behind; nothing else ever removed it.
        removeLeftovers(olderThan: 3600) { $0.hasPrefix(stagingPrefix) }
        // (Security audit 2026-12-12, DA-1) What a restore set aside is kept 30 days, then removed: it holds the
        // notes and captures of that moment and nothing else ever deleted it.
        removeLeftovers(olderThan: replacedKeepSeconds, undated: now) { $0.hasPrefix(replacedPrefix) }
        return removed
    }

    // MARK: Restore

    /// The pieces of the live storage a restore replaces.
    static var restoredItems: [String] { [databaseName, databaseName + "-wal", databaseName + "-shm"] + folderNames }

    struct RestoreOutcome: Sendable {
        let replacedFolder: URL
        let manifest: BackupManifest
    }

    /// Verifies `backup` completely (manifest, sizes, SHA-256, integrity_check on a staged copy), then moves the
    /// current data into `<backupsRoot>/Replaced-<timestamp>/` and the staged copy into `storage`. Anything that
    /// fails before the current data moves leaves it exactly as it was; a failure while moving puts it back.
    static func restore(backup: URL, storage: Storage, backupsRoot: URL, now: Date) throws -> RestoreOutcome {
        let fileManager = FileManager.default
        let manifest = try verify(backup)
        let staging = backupsRoot.appendingPathComponent(stagingPrefix + UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            for entry in manifest.files where entry.path != settingsName {
                let target = staging.appendingPathComponent(entry.path)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: backup.appendingPathComponent(entry.path), to: target)
            }
        } catch {
            throw BackupError.restoreFailed(error.localizedDescription)
        }
        try checkDatabase(staging.appendingPathComponent(databaseName), expectedSchema: manifest.schemaVersion)

        var replacedName = replacedPrefix + timestampName(now)
        var replaced = backupsRoot.appendingPathComponent(replacedName, isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: replaced.path) {
            replacedName = "\(replacedPrefix)\(timestampName(now))-\(suffix)"
            replaced = backupsRoot.appendingPathComponent(replacedName, isDirectory: true)
            suffix += 1
        }
        var movedAside: [String] = []
        var movedIn: [String] = []
        func rollBack() {
            for name in movedIn { try? fileManager.removeItem(at: storage.url(of: name)) }
            for name in movedAside {
                try? fileManager.moveItem(at: replaced.appendingPathComponent(name), to: storage.url(of: name))
            }
        }
        do {
            try fileManager.createDirectory(at: replaced, withIntermediateDirectories: true)
            for name in restoredItems where fileManager.fileExists(atPath: storage.url(of: name).path) {
                try fileManager.moveItem(at: storage.url(of: name), to: replaced.appendingPathComponent(name))
                movedAside.append(name)
            }
            for name in [databaseName] + folderNames where fileManager.fileExists(atPath: staging.appendingPathComponent(name).path) {
                try fileManager.moveItem(at: staging.appendingPathComponent(name), to: storage.url(of: name))
                movedIn.append(name)
            }
        } catch {
            rollBack()
            throw BackupError.restoreFailed(error.localizedDescription)
        }
        return RestoreOutcome(replacedFolder: replaced, manifest: manifest)
    }
}
