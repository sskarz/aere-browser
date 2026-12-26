//
//  ProjectMemoryTidyStore.swift
//  Aere Browser
//
//  (Project memory, part 3, 2026-12-17) The files of the background tidy, kept beside the projects' memory folders in
//  `<storage>/Project Memory/.tidy/<project id>/`:
//
//  - `tally.json`: when the last tidy finished and which chats of the project ended a turn since (Claude Code's own
//    triggers: 24 hours and 5 chats). It survives quits and sleep, so a laptop that is off at night still gets its tidy
//    the next time Aere runs; there is no clock time and no catching up of missed days.
//  - `lock`: the process id of the Aere that tidies this project now (and when it started). Two copies of Aere (or a
//    crash) never tidy at once: a lock whose process is gone, or older than an hour, counts as free.
//  - `staged/`: the copy the tidy works on. It replaces the project's memory only when the tidy finished cleanly and
//    nothing changed the memory meanwhile; otherwise it is thrown away.
//  - `snapshots/<stamp>/`: the memory as it was before each tidy (and before each "Put back"), the newest 7.
//
//  Everything here is plain file work, safe off the main thread; `ProjectMemoryTidy` decides when.
//

import CryptoKit
import Darwin
import Foundation

nonisolated enum ProjectMemoryTidyStore {
    static let keptSnapshots = 7
    /// A lock older than this is free whatever its process (the tidy itself stops after 15 minutes).
    static let lockExpiry: TimeInterval = 60 * 60
    static let folderName = ".tidy"

    // MARK: The tally

    struct Tally: Codable, Equatable, Sendable {
        /// When the last tidy finished cleanly (nil: never).
        var lastTidyAt: Date?
        /// When counting started (the first chat counted, or the last tidy): the 24 hours count from here when the
        /// project was never tidied.
        var countingSince: Date?
        /// The chats (their keys) that ended a turn since the last tidy.
        var chats: [String] = []
        /// What the last tidy changed, for the Memory section's line and its Undo.
        var last: Outcome?
        /// The project's agent asks before each memory call and the project has no "Use the project's memory" rule: the
        /// tidy can't save, so it waits until the person allows it.
        var needsRule = false
        /// (2026-12-26) The memory's fingerprint as the last tidy left it: while it is still that, nothing was saved since.
        var tidiedFingerprint: String?

        /// Counted chats are capped: only "at least 5" matters.
        static let maxChats = 50

        mutating func count(_ chat: String, now: Date) {
            if countingSince == nil { countingSince = now }
            guard !chats.contains(chat) else { return }
            chats.append(chat)
            if chats.count > Self.maxChats { chats.removeFirst(chats.count - Self.maxChats) }
        }

        /// Due by Claude Code's triggers: `hours` since the last tidy (or since counting started) and `chats` chats.
        func isDue(now: Date, hours: Double, chats needed: Int) -> Bool {
            guard chats.count >= needed, let since = lastTidyAt ?? countingSince else { return false }
            return now.timeIntervalSince(since) >= hours * 3_600
        }

        /// A memory nobody saved to since its last tidy waits this many times longer (a week): the notes themselves need
        /// no tidying again, only what chats said and no agent saved is left to find.
        static let unchangedFactor = 7.0

        /// `isDue`, for a memory that is `fingerprint` now.
        func isDue(now: Date, hours: Double, chats needed: Int, memoryIs fingerprint: @autoclosure () -> String) -> Bool {
            guard isDue(now: now, hours: hours, chats: needed) else { return false }
            guard let tidiedFingerprint, !isDue(now: now, hours: hours * Self.unchangedFactor, chats: needed) else { return true }
            return fingerprint() != tidiedFingerprint
        }

        /// How long it has been due (the most overdue project goes first).
        func overdue(now: Date) -> TimeInterval {
            now.timeIntervalSince(lastTidyAt ?? countingSince ?? now)
        }
    }

    /// What one tidy changed.
    struct Outcome: Codable, Equatable, Sendable {
        var at: Date
        var added: [String] = []
        var updated: [String] = []
        var removed: [String] = []
        /// The snapshot of the memory as it was before (its folder name), for Undo.
        var snapshot: String?
        /// Undo was used.
        var undone = false

        var isEmpty: Bool { added.isEmpty && updated.isEmpty && removed.isEmpty }

        /// "updated 2 notes, added 1, removed 1"
        var words: String {
            var parts: [String] = []
            func notes(_ count: Int) -> String { count == 1 ? "1 note" : "\(count) notes" }
            if !updated.isEmpty { parts.append("updated \(notes(updated.count))") }
            if !added.isEmpty { parts.append(parts.isEmpty ? "added \(notes(added.count))" : "added \(added.count)") }
            if !removed.isEmpty { parts.append(parts.isEmpty ? "removed \(notes(removed.count))" : "removed \(removed.count)") }
            return parts.isEmpty ? "nothing to change" : parts.joined(separator: ", ")
        }
    }

    static func folder(_ memoryRoot: URL, project: UUID) -> URL {
        memoryRoot.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(project.uuidString, isDirectory: true)
    }

    private static func tallyFile(_ folder: URL) -> URL { folder.appendingPathComponent("tally.json") }

    static func tally(in folder: URL) -> Tally {
        guard let data = try? Data(contentsOf: tallyFile(folder)) else { return Tally() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Tally.self, from: data)) ?? Tally()
    }

    static func saveTally(_ tally: Tally, in folder: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(tally) else { return }
        try? ProjectMemoryStore.prepare(folder)
        try? data.write(to: tallyFile(folder), options: .atomic)
    }

    /// Reads, changes and writes the tally under the memory lock (two windows counting at once lose nothing).
    @discardableResult
    static func updateTally(in folder: URL, _ change: (inout Tally) -> Void) -> Tally {
        ProjectMemoryStore.locked {
            var tally = tally(in: folder)
            change(&tally)
            saveTally(tally, in: folder)
            return tally
        }
    }

    // MARK: The lock

    struct Lock: Codable, Equatable, Sendable {
        var pid: Int32
        var at: Date
    }

    private static func lockFile(_ folder: URL) -> URL { folder.appendingPathComponent("lock") }

    static func lock(in folder: URL) -> Lock? {
        guard let data = try? Data(contentsOf: lockFile(folder)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Lock.self, from: data)
    }

    /// Whether `lock` still holds: its process runs and it isn't older than an hour.
    static func holds(_ lock: Lock, now: Date) -> Bool {
        guard now.timeIntervalSince(lock.at) < lockExpiry, lock.pid > 0 else { return false }
        if kill(lock.pid, 0) == 0 { return true }
        return errno == EPERM  // it runs, as another user
    }

    /// Takes the project's tidy lock for process `pid`; false when another live process holds it.
    static func acquire(in folder: URL, pid: Int32 = getpid(), now: Date = Date()) -> Bool {
        ProjectMemoryStore.locked {
            // (Review) Held by this same process too: one tidy per project, even within one Aere.
            if let held = lock(in: folder), holds(held, now: now) { return false }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(Lock(pid: pid, at: now)), (try? ProjectMemoryStore.prepare(folder)) != nil,
                  (try? data.write(to: lockFile(folder), options: .atomic)) != nil else { return false }
            return true
        }
    }

    static func release(in folder: URL, pid: Int32 = getpid()) {
        ProjectMemoryStore.locked {
            guard lock(in: folder)?.pid == pid else { return }
            try? FileManager.default.removeItem(at: lockFile(folder))
        }
    }

    // MARK: The staged copy

    static func stagedFolder(_ folder: URL) -> URL { folder.appendingPathComponent("staged", isDirectory: true) }

    /// A fresh copy of `memory` to work on (an earlier, interrupted one is thrown away first).
    static func stage(_ memory: URL, in folder: URL) throws -> URL {
        try ProjectMemoryStore.locked {
            let staged = stagedFolder(folder)
            try? FileManager.default.removeItem(at: staged)
            try ProjectMemoryStore.prepare(folder)
            if FileManager.default.fileExists(atPath: memory.path) {
                try FileManager.default.copyItem(at: memory, to: staged)
            } else {
                try ProjectMemoryStore.prepare(staged)
            }
            return staged
        }
    }

    static func discardStaged(in folder: URL) {
        ProjectMemoryStore.locked { _ = try? FileManager.default.removeItem(at: stagedFolder(folder)) }
    }

    /// The notes' names and texts (the index included), for comparing two sets.
    static func texts(of root: URL) -> [String: String] {
        var texts: [String: String] = [:]
        for name in ProjectMemoryStore.fileNames(in: root) {
            texts[name] = ProjectMemoryStore.read(name, in: root)
        }
        return texts
    }

    /// One hash of every note's name and text: a save made while the tidy ran changes it.
    static func fingerprint(of root: URL) -> String {
        ProjectMemoryStore.locked { currentFingerprint(root) }
    }

    /// What changed from `old` to `new` (notes only; a changed index alone counts as one updated note: "Index").
    static func changes(from old: URL, to new: URL, at now: Date = Date()) -> Outcome {
        let before = texts(of: old), after = texts(of: new)
        var outcome = Outcome(at: now)
        let index = ProjectMemoryStore.indexName
        func name(_ file: String, _ text: String?) -> String {
            file == index ? "Index" : text.flatMap(ProjectMemoryStore.frontMatter)?.name ?? String(file.dropLast(3))
        }
        for file in after.keys.sorted() {
            if let was = before[file] {
                if was != after[file] { outcome.updated.append(name(file, after[file])) }
            } else {
                outcome.added.append(name(file, after[file]))
            }
        }
        for file in before.keys.sorted() where after[file] == nil { outcome.removed.append(name(file, before[file])) }
        return outcome
    }

    // MARK: Swapping and snapshots

    static func snapshotsFolder(_ folder: URL) -> URL { folder.appendingPathComponent("snapshots", isDirectory: true) }

    struct Snapshot: Equatable, Sendable {
        var name: String
        var at: Date
        var url: URL
    }

    nonisolated(unsafe) private static let stampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// The snapshots, newest first.
    static func snapshots(in folder: URL) -> [Snapshot] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: snapshotsFolder(folder), includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            let name = url.lastPathComponent
            let stamp = name.replacingOccurrences(of: "_", with: ":")
            guard let at = stampFormatter.date(from: stamp) else { return nil }
            return Snapshot(name: name, at: at, url: url)
        }.sorted { $0.at > $1.at }
    }

    /// Moves `memory` aside as a snapshot (named by `now`) and keeps only the newest `keptSnapshots`. Call under the lock.
    private static func snapshot(_ memory: URL, in folder: URL, now: Date) throws -> String? {
        guard FileManager.default.fileExists(atPath: memory.path) else { return nil }
        let snapshots = snapshotsFolder(folder)
        try ProjectMemoryStore.prepare(snapshots)
        var at = now
        var name = stampFormatter.string(from: at).replacingOccurrences(of: ":", with: "_")
        while FileManager.default.fileExists(atPath: snapshots.appendingPathComponent(name).path) {
            at = at.addingTimeInterval(0.001)
            name = stampFormatter.string(from: at).replacingOccurrences(of: ":", with: "_")
        }
        try FileManager.default.moveItem(at: memory, to: snapshots.appendingPathComponent(name, isDirectory: true))
        for old in Self.snapshots(in: folder).dropFirst(keptSnapshots) { try? FileManager.default.removeItem(at: old.url) }
        return name
    }

    /// The tidy finished cleanly: the staged copy becomes the memory, if the memory is still what the tidy started
    /// from (`fingerprint`). The old set is kept as a snapshot. Nil when the memory changed meanwhile (nothing swapped).
    static func swapIn(staged: URL, for memory: URL, in folder: URL, startedFrom fingerprint: String, now: Date = Date()) throws -> Outcome? {
        try ProjectMemoryStore.locked {
            guard FileManager.default.fileExists(atPath: staged.path), currentFingerprint(memory) == fingerprint else { return nil }
            var outcome = changes(from: memory, to: staged, at: now)
            guard !outcome.isEmpty else {
                try? FileManager.default.removeItem(at: staged)
                return outcome
            }
            outcome.snapshot = try snapshot(memory, in: folder, now: now)
            do {
                try FileManager.default.moveItem(at: staged, to: memory)
            } catch {
                // (Review) Never leave the project without its memory: the old set goes back.
                if let name = outcome.snapshot, !FileManager.default.fileExists(atPath: memory.path) {
                    try? FileManager.default.moveItem(at: snapshotsFolder(folder).appendingPathComponent(name, isDirectory: true), to: memory)
                }
                throw error
            }
            return outcome
        }
    }

    /// `fingerprint(of:)` for callers already holding the lock.
    private static func currentFingerprint(_ root: URL) -> String {
        let texts = texts(of: root)
        var hasher = SHA256()
        for name in texts.keys.sorted() {
            hasher.update(data: Data("\(name)\u{0}\(texts[name] ?? "")\u{0}".utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Puts snapshot `name` back as the memory; what is there now becomes a snapshot itself (nothing is lost).
    static func putBack(_ name: String, memory: URL, in folder: URL, now: Date = Date()) throws {
        try ProjectMemoryStore.locked {
            let source = snapshotsFolder(folder).appendingPathComponent(name, isDirectory: true)
            guard !name.contains("/"), FileManager.default.fileExists(atPath: source.path) else {
                throw ProjectMemoryRefusal("That earlier set isn't there any more.")
            }
            // Moved out first, so trimming the snapshots after the current set is kept can't remove it.
            let taking = folder.appendingPathComponent("putting-back", isDirectory: true)
            try? FileManager.default.removeItem(at: taking)
            try FileManager.default.moveItem(at: source, to: taking)
            do {
                _ = try snapshot(memory, in: folder, now: now)
                try FileManager.default.moveItem(at: taking, to: memory)
            } catch {
                // (Review) Nothing is lost: the set goes back where it was, or becomes the memory if there is none.
                if !FileManager.default.fileExists(atPath: memory.path) {
                    try? FileManager.default.moveItem(at: taking, to: memory)
                } else {
                    try? FileManager.default.moveItem(at: taking, to: source)
                }
                throw error
            }
        }
    }

    /// The person forgot the project's memory, or deleted the project: its snapshots and staged copy go too.
    static func removeAll(in folder: URL, keepingTally: Bool) {
        ProjectMemoryStore.locked {
            if keepingTally {
                for name in ["staged", "snapshots", "putting-back"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
                // Its Undo would point at a snapshot that is gone.
                var tally = tally(in: folder)
                tally.last = nil
                saveTally(tally, in: folder)
            } else {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
}
