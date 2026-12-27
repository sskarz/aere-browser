//
//  ProtectedStorage+Move.swift
//  Aere Browser
//
//  (Beta 54) The files' side of `ProtectedStorage`: what moves, in which order, and what wins when an item is in both places.
//

import Foundation

nonisolated extension ProtectedStorage {
    enum Kind { case nothing, link, item }

    /// What is at `url` itself: a link isn't followed.
    static func kind(of url: URL) -> Kind {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .nothing }
        return info.st_mode & S_IFMT == S_IFLNK ? .link : .item
    }

    /// Moves what is still in the old places and gives the storage root to use from here on.
    func settle(now: Date = Date()) -> URL {
        let files = FileManager.default
        do {
            for folder in [storageRoot, protectedRoot] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        } catch {
            Self.log.error("The protected folder can't be used: \(error.localizedDescription, privacy: .public)")
            return storageRoot
        }
        // WebKit's folder doesn't depend on the rest: through its link, or in the old place, WebKit always finds it.
        attempt("WebKit") {
            try move(webKitFolder, to: protectedWebKit, now: now) { mergeWebKit(now: now) }
            // A new Aere, or one whose container was emptied: WebKit makes no folder behind a link that leads nowhere.
            if Self.kind(of: webKitFolder) != .item, Self.kind(of: protectedWebKit) == .nothing {
                try files.createDirectory(at: protectedWebKit, withIntermediateDirectories: true)
                if Self.kind(of: webKitFolder) == .nothing { try link(from: webKitFolder, to: protectedWebKit) }
            }
        }
        // The database decides for the rest: Aere has one storage root, not two.
        let moved = attempt(Self.databaseName) { try moveDatabase(now: now) }
        // (Without its link, but in the container, it is used there: in the old place Aere would start an empty one.)
        guard Self.kind(of: storageRoot.appendingPathComponent(Self.databaseName)) != .item,
              moved || Self.kind(of: protectedRoot.appendingPathComponent(Self.databaseName)) != .nothing else { return storageRoot }
        for name in Self.storageNames {
            let old = storageRoot.appendingPathComponent(name), new = protectedRoot.appendingPathComponent(name)
            attempt(name) {
                try move(old, to: new, now: now) {
                    // An older Aere wrote these since, or they couldn't move until now. Of backups both sides stay.
                    if name == "Backups" {
                        try mergeFolder(old, into: new, now: now)
                    } else {
                        try setAside(Self.lastWritten(old) >= Self.lastWritten(new) ? new : old, now: now)
                    }
                }
            }
        }
        // What was moved aside as damaged holds the same. No Aere looks for it, so no link stays.
        for name in (try? files.contentsOfDirectory(atPath: storageRoot.path)) ?? [] where name.hasPrefix(Self.databaseName + ".corrupt-") {
            attempt(name) { try put(storageRoot.appendingPathComponent(name), at: protectedRoot.appendingPathComponent(name)) }
        }
        attempt("Set Aside") { try clearSetAside(now: now) }
        return protectedRoot
    }

    @discardableResult
    private func attempt(_ name: String, _ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch {
            Self.log.error("\(name, privacy: .public) stays where it is for now: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    // MARK: One item

    /// `old` becomes a link to `new`. `makeWay` is asked when both are there: afterwards one of them must be gone.
    private func move(_ old: URL, to new: URL, now: Date, makeWay: () throws -> Void) throws {
        switch (Self.kind(of: old), Self.kind(of: new)) {
        case (.nothing, .nothing): return
        case (.link, _):
            // Somebody else's link (a folder kept on another disk) is moved like any item, unless ours is there already.
            guard !isOurs(old, pointsTo: new) else { return }
            if Self.kind(of: new) == .nothing, isAbsoluteLink(old) { return try swap(old, for: new) }
            guard Self.kind(of: new) != .nothing else { throw Problem.foreignLink(old.lastPathComponent) }
            try setAside(old, now: now)
            try link(from: old, to: new)
        case (.nothing, _):
            // Stopped between the two renames, or a cleaner took the link.
            try link(from: old, to: new)
        case (.item, .nothing):
            try swap(old, for: new)
        case (.item, _):
            try makeWay()
            if Self.kind(of: old) == .nothing { try link(from: old, to: new) } else { try swap(old, for: new) }
        }
    }

    private func swap(_ old: URL, for new: URL) throws {
        let waiting = try waitingLink(for: old, to: new)
        try put(old, at: new)
        do {
            try put(waiting, at: old)
        } catch {
            // Without its link WebKit wouldn't find the folder.
            try? put(new, at: old)
            throw error
        }
    }

    private func link(from old: URL, to new: URL) throws {
        try put(try waitingLink(for: old, to: new), at: old)
    }

    /// The link, beside its later place under a name of its own.
    private func waitingLink(for old: URL, to new: URL) throws -> URL {
        let waiting = old.deletingLastPathComponent().appendingPathComponent(".\(old.lastPathComponent).aere-link")
        if Self.kind(of: waiting) == .link { unlink(waiting.path) }
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try beforeStep("prepare \(old.lastPathComponent)")
        guard symlink(new.path, waiting.path) == 0 else { throw Problem.system("symlink", errno) }
        return waiting
    }

    private func isOurs(_ link: URL, pointsTo new: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == new.path
    }

    private func isAbsoluteLink(_ link: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))?.hasPrefix("/") == true
    }

    /// Never over something: an item that is there already is a mistake here, and stays.
    private func put(_ item: URL, at target: URL) throws {
        try beforeStep("put \(item.lastPathComponent)")
        guard Self.kind(of: target) == .nothing else { throw Problem.isThere(target.lastPathComponent) }
        guard rename(item.path, target.path) == 0 else { throw Problem.system("rename", errno) }
    }

    enum Problem: Error {
        case system(String, Int32)
        case isThere(String)
        case foreignLink(String)
        /// The database's log couldn't be written back into it.
        case databaseInUse
    }

    // MARK: The database

    /// The file goes alone: what is in its `-wal` is written into it first, and if that can't be done it doesn't move.
    private func moveDatabase(now: Date) throws {
        let old = storageRoot.appendingPathComponent(Self.databaseName), new = protectedRoot.appendingPathComponent(Self.databaseName)
        if Self.kind(of: old) == .item { try Self.emptyLog(of: old) }
        try move(old, to: new, now: now) {
            // An older Aere started a database of its own (it restored a backup, or the link was gone): that is the one the person saw last.
            try Self.emptyLog(of: new)
            try setAside(new, now: now)
        }
        for sidecar in ["-wal", "-shm"] { unlink(old.path + sidecar) }
    }

    static func emptyLog(of database: URL) throws {
        func logBytes() -> Int64 {
            ["-wal", "-journal"].reduce(0) { total, sidecar in
                total + (((try? FileManager.default.attributesOfItem(atPath: database.path + sidecar)[.size]) as? NSNumber)?.int64Value ?? 0)
            }
        }
        guard logBytes() > 0 else { return }
        do {
            let connection = try SQLiteConnection(url: database)
            defer { connection.close() }
            // (A transaction that was cut off is undone by the first read. Whether a reader was in the way shows in the size.)
            _ = try connection.scalarInt("PRAGMA user_version")
            _ = try connection.scalarString("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        guard logBytes() == 0 else { throw Problem.databaseInUse }
    }

    // MARK: In both places

    /// What `folder` holds and `target` doesn't goes over; the rest of it is set aside.
    private func mergeFolder(_ folder: URL, into target: URL, now: Date) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let new = target.appendingPathComponent(name)
            if Self.kind(of: new) == .nothing { try put(folder.appendingPathComponent(name), at: new) }
        }
        try setAside(folder, now: now)
    }

    /// When a file, or one straight in a folder, was last written.
    private static func lastWritten(_ item: URL) -> Date {
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: item.path)) ?? []
        return ([item] + inside.map(item.appendingPathComponent)).compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }.max() ?? .distantPast
    }

    /// WebKit keeps one folder per profile (`WebsiteDataStore/<id>/`) and per extension. Those are whole or useless, so each comes from
    /// one side: the old place's where the container has none, or where its cookies are newer (an older Aere ran without the link).
    private func mergeWebKit(now: Date) {
        attempt("WebKit, in both places") {
            let files = FileManager.default
            for kind in try files.contentsOfDirectory(atPath: webKitFolder.path) {
                let old = webKitFolder.appendingPathComponent(kind), new = protectedWebKit.appendingPathComponent(kind)
                if Self.kind(of: new) == .nothing {
                    try put(old, at: new)
                    continue
                }
                for name in (try? files.contentsOfDirectory(atPath: old.path)) ?? [] {
                    let mine = old.appendingPathComponent(name), theirs = new.appendingPathComponent(name)
                    if Self.kind(of: theirs) != .nothing {
                        guard let written = Self.cookiesWritten(mine), written > Self.cookiesWritten(theirs) ?? .distantPast else { continue }
                        try setAside(theirs, now: now)
                    }
                    try put(mine, at: theirs)
                }
            }
            try setAside(webKitFolder, now: now)
        }
    }

    private static func cookiesWritten(_ store: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: store.appendingPathComponent("Cookies/Cookies.binarycookies").path))?[.modificationDate] as? Date
    }

    // MARK: Set aside

    private func setAside(_ url: URL, now: Date) throws {
        // The date is in the name: the folder's own changes when somebody looks into it.
        let folder = setAsideRoot.appendingPathComponent("\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try put(url, at: folder.appendingPathComponent(url.lastPathComponent))
        Self.log.notice("\(url.lastPathComponent, privacy: .public) was in both places; one is in Set Aside for 30 days")
    }

    private func clearSetAside(now: Date) throws {
        guard Self.kind(of: setAsideRoot) == .item else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: setAsideRoot.path) {
            guard let written = name.split(separator: "-").first.flatMap({ TimeInterval($0) }), now.timeIntervalSince1970 - written > Self.keepSeconds else { continue }
            try FileManager.default.removeItem(at: setAsideRoot.appendingPathComponent(name, isDirectory: true))
        }
    }
}
