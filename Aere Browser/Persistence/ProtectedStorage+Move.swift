//
//  ProtectedStorage+Move.swift
//  Aere Browser
//
//  (Beta 54) The files' side of `ProtectedStorage`: what moves, in which order, and what wins when an item is in both places.
//

import Foundation
import os

nonisolated extension ProtectedStorage {
    enum Kind { case nothing, link, item }

    /// What is at `url` itself: a link isn't followed.
    static func kind(of url: URL) -> Kind {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .nothing }
        return info.st_mode & S_IFMT == S_IFLNK ? .link : .item
    }

    /// Where the data is when nothing may move.
    var rootAsItIs: URL {
        let old = storageRoot.appendingPathComponent(Self.databaseName), new = protectedRoot.appendingPathComponent(Self.databaseName)
        return Self.kind(of: old) != .item && Self.kind(of: new) != .nothing ? protectedRoot : storageRoot
    }

    /// Moves what is still in the old places and gives the storage root to use from here on.
    func settle(now: Date = Date()) -> URL {
        let files = FileManager.default
        do {
            for folder in [storageRoot, protectedRoot] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        } catch {
            Self.log.error("The protected folder can't be used: \(error.localizedDescription, privacy: .public)")
            return rootAsItIs
        }
        // WebKit's folder doesn't depend on the rest: through its link, or in the old place, WebKit always finds it.
        attempt("WebKit") {
            try moveLeavingALink(webKitFolder, to: protectedWebKit) { mergeWebKit(now: now) }
            // A new Aere, or one whose container was emptied: WebKit makes no folder behind a link that leads nowhere.
            if isOurs(webKitFolder, pointsTo: protectedWebKit) { try files.createDirectory(at: protectedWebKit, withIntermediateDirectories: true) }
        }
        // Aere has one storage root, not two, and the database says which: it goes last, once the rest is there.
        var isAllThere = true
        for name in Self.storageNames where !attempt(name, { try moveItem(name, now: now) }) { isAllThere = false }
        if isAllThere || rootAsItIs == protectedRoot { attempt(Self.databaseName) { try moveDatabase(now: now) } }
        let database = storageRoot.appendingPathComponent(Self.databaseName)
        guard rootAsItIs == protectedRoot || isOurs(database, pointsTo: protectedRoot.appendingPathComponent(Self.databaseName)) else {
            // What did move goes back, or this launch would miss it.
            for name in Self.storageNames { attempt("\(name), going back") { try goBack(name) } }
            return storageRoot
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

    /// `old` becomes a link to `new`: WebKit's folder and the database, which an older Aere must find, or it starts without data.
    /// `makeWay` is asked when both are there: afterwards `new` is gone, or `old` is the link.
    private func moveLeavingALink(_ old: URL, to new: URL, makeWay: () throws -> Void) throws {
        // (What `swap` was stopped before.)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: new.path)) == new.path { unlink(new.path) }
        switch (Self.kind(of: old), Self.kind(of: new)) {
        case (.nothing, _):
            // A new Aere, or stopped between the two renames, or a cleaner took the link.
            try link(from: old, to: new)
        case (.link, _):
            if isOurs(old, pointsTo: new) {
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: old.path)) != new.path {
                    // The home folder has another name now, or came to another Mac.
                    let waiting = try waitingLink(for: old, to: new)
                    try beforeStep("relink \(old.lastPathComponent)")
                    guard rename(waiting.path, old.path) == 0 else { throw Problem.system("rename", errno) }
                }
                return
            }
            // Somebody else's link (a folder kept on another disk) is moved like any item, unless the disk isn't there.
            let leadsSomewhere = (try? FileManager.default.destinationOfSymbolicLink(atPath: old.path))?.hasPrefix("/") == true
                && FileManager.default.fileExists(atPath: old.path)
            guard Self.kind(of: new) == .nothing, leadsSomewhere else { throw Problem.foreignLink(old.lastPathComponent) }
            try swap(old, for: new)
        case (.item, .nothing):
            try swap(old, for: new)
        case (.item, _):
            try makeWay()
            if Self.kind(of: old) == .item { try swap(old, for: new) }
        }
    }

    /// The item goes to `new` and its link to `old` in one step, so an older Aere never finds nothing there and starts anew.
    private func swap(_ old: URL, for new: URL) throws {
        try beforeStep("prepare \(old.lastPathComponent)")
        // Until then the link leads to itself.
        guard symlink(new.path, new.path) == 0 else { throw Problem.system("symlink", errno) }
        try beforeStep("swap \(old.lastPathComponent)")
        if renamex_np(old.path, new.path, UInt32(RENAME_SWAP)) == 0 { return }
        // A disk that can't (not APFS): in two steps.
        unlink(new.path)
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

    /// Also when the home folder had another name when the link was made.
    private func isOurs(_ link: URL, pointsTo new: URL) -> Bool {
        let inContainer = new.path.dropFirst(container.deletingLastPathComponent().path.count)
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))?.hasSuffix(inContainer) == true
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
        case notWritten(String)
        /// The database's log couldn't be written back into it.
        case databaseInUse
    }

    /// One of `storageNames`. No link stays: an older Aere does without these, and it would write beside a link, delete it with
    /// the last download, or not write through it.
    private func moveItem(_ name: String, now: Date) throws {
        let old = storageRoot.appendingPathComponent(name), new = protectedRoot.appendingPathComponent(name)
        guard Self.kind(of: old) != .nothing else { return }
        if Self.kind(of: old) == .link, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: old.path), !target.hasPrefix("/") {
            // A person's own, to a place beside it: it must still lead there.
            let place = URL(fileURLWithPath: target, relativeTo: storageRoot).standardizedFileURL.path
            guard symlink(place, old.path + ".absolute") == 0, rename(old.path + ".absolute", old.path) == 0 else { throw Problem.system("symlink", errno) }
        }
        guard Self.kind(of: new) != .nothing else { return try put(old, at: new) }
        // An older Aere, or a launch that couldn't move everything, made this one since. The container's has what was there before.
        switch name {
        case "Backups":
            try fill(new, from: old)
        case TabTitleFile.folderName:
            for profile in TabTitleFile.profilesWithFiles(root: storageRoot) {
                let since = TabTitleFile.read(root: storageRoot, profile: profile)
                // (An older Aere doesn't see the names people gave, and may have shortened the page's title.)
                let entries = TabTitleFile.read(root: protectedRoot, profile: profile)
                    .merging(since) { before, since in before.named == true && since.named != true ? before : since }
                TabTitleFile.write(root: protectedRoot, profile: profile, entries: entries)
                guard TabTitleFile.read(root: protectedRoot, profile: profile) == entries else { throw Problem.notWritten(name) }
            }
        case _ where name.hasSuffix(" Downloads.json") || name.hasSuffix(" Downloads.json.next"):
            // (`DownloadCenter` puts a list and the `.next` beside it together.)
            let next = name.hasSuffix(".next") ? new : new.appendingPathExtension("next")
            guard Self.kind(of: next) != .nothing else { return try put(old, at: next) }
            if let before = Self.records(in: next), let since = Self.records(in: old) {
                try beforeStep("write \(next.lastPathComponent)")
                try JSONSerialization.data(withJSONObject: before + since).write(to: next, options: .atomic)
            }
        default: break
        }
        try setAside(old, now: now)
    }

    private static func records(in list: URL) -> [Any]? {
        (try? Data(contentsOf: list)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [Any]
    }

    private func goBack(_ name: String) throws {
        let old = storageRoot.appendingPathComponent(name), new = protectedRoot.appendingPathComponent(name)
        guard Self.kind(of: new) != .nothing else { return }
        if Self.kind(of: old) == .nothing { return try put(new, at: old) }
        guard name == "Backups" else { return }
        try fill(old, from: new)
    }

    /// What `folder` lacks.
    private func fill(_ folder: URL, from other: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: other.path) where Self.kind(of: folder.appendingPathComponent(name)) == .nothing {
            try put(other.appendingPathComponent(name), at: folder.appendingPathComponent(name))
        }
    }

    // MARK: The database

    /// The file goes alone: what is in its `-wal` is written into it first, and if that can't be done it doesn't move.
    private func moveDatabase(now: Date) throws {
        let old = storageRoot.appendingPathComponent(Self.databaseName), new = protectedRoot.appendingPathComponent(Self.databaseName)
        if Self.kind(of: old) == .item {
            try Self.emptyLog(of: old)
            // (A log without its database would be read into the one that comes.)
            for sidecar in ["-wal", "-journal"].map({ URL(fileURLWithPath: new.path + $0) }) where Self.kind(of: new) == .nothing && Self.kind(of: sidecar) != .nothing {
                try setAside(sidecar, now: now)
            }
        }
        try moveLeavingALink(old, to: new) {
            // An older Aere started another: it restored a backup, or moved a damaged one aside, and that moved only the link. The
            // file goes where its link went, and otherwise where a restore puts what it replaces.
            var place = linksElsewhere().first
            if place?.lastPathComponent.contains(".corrupt-") != true { try? Self.emptyLog(of: new) }
            if place == nil {
                let folder = protectedRoot.appendingPathComponent("Backups/\(BackupFiles.replacedPrefix)\(BackupFiles.timestampName(now))", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                place = folder.appendingPathComponent(Self.databaseName)
            }
            guard let place else { return }
            if Self.kind(of: place) == .link { unlink(place.path) }
            // (A damaged one may still have them.)
            for sidecar in ["-wal", "-journal"] where Self.kind(of: URL(fileURLWithPath: new.path + sidecar)) != .nothing {
                try put(URL(fileURLWithPath: new.path + sidecar), at: URL(fileURLWithPath: place.path + sidecar))
            }
            unlink(new.path + "-shm")
            try put(new, at: place)
        }
        for sidecar in ["-wal", "-shm"] { unlink(old.path + sidecar) }
        // Whoever takes one of these for a copy would change the database itself.
        for link in linksElsewhere() { unlink(link.path) }
        // What was moved aside as damaged holds the same. No Aere looks for it.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: storageRoot.path)) ?? [] where name.hasPrefix(Self.databaseName + ".corrupt-") {
            attempt(name) { try put(storageRoot.appendingPathComponent(name), at: protectedRoot.appendingPathComponent(name)) }
        }
    }

    /// Links to the container's database that an older Aere moved, taking them for the file.
    private func linksElsewhere() -> [URL] {
        func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        let database = protectedRoot.appendingPathComponent(Self.databaseName)
        let damaged = names(storageRoot).filter { $0.hasPrefix(Self.databaseName + ".corrupt-") }.map(storageRoot.appendingPathComponent)
        let replaced = [storageRoot, protectedRoot].flatMap { root in
            let backups = root.appendingPathComponent("Backups", isDirectory: true)
            return names(backups).filter { $0.hasPrefix(BackupFiles.replacedPrefix) }
                .map { backups.appendingPathComponent($0).appendingPathComponent(Self.databaseName) }
        }
        return (damaged + replaced).filter { isOurs($0, pointsTo: database) }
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

    // MARK: WebKit, in both places

    /// WebKit keeps one folder per profile (`WebsiteDataStore/<id>/`) and per extension. Those are whole or useless, so each comes from
    /// one side: the old place's where the container has none, or where its cookies are newer (an older Aere ran without the link).
    private func mergeWebKit(now: Date) {
        var moved: [(from: URL, to: URL)] = []
        func take(_ item: URL, to place: URL) throws {
            try put(item, at: place)
            moved.append((item, place))
        }
        let isDone = attempt("WebKit, in both places") {
            let files = FileManager.default
            for kind in try files.contentsOfDirectory(atPath: webKitFolder.path) {
                let old = webKitFolder.appendingPathComponent(kind), new = protectedWebKit.appendingPathComponent(kind)
                if Self.kind(of: new) == .nothing {
                    try take(old, to: new)
                    continue
                }
                for name in (try? files.contentsOfDirectory(atPath: old.path)) ?? [] {
                    let mine = old.appendingPathComponent(name), theirs = new.appendingPathComponent(name)
                    if Self.kind(of: theirs) != .nothing {
                        let mineWritten = Self.cookiesWritten(mine), theirsWritten = Self.cookiesWritten(theirs)
                        let isNewer = mineWritten == nil && theirsWritten == nil ? Self.lastWritten(mine) > Self.lastWritten(theirs)
                            : mineWritten ?? .distantPast > theirsWritten ?? .distantPast
                        guard isNewer else { continue }
                        try take(theirs, to: try placeAside(for: theirs, now: now))
                    }
                    try take(mine, to: theirs)
                }
            }
            try take(webKitFolder, to: try placeAside(for: webKitFolder, now: now))
            try link(from: webKitFolder, to: protectedWebKit)
        }
        guard !isDone else { return }
        // WebKit uses the old folder now: it must have all it had, and what only the container has, or people would look signed out.
        for step in moved.reversed() { attempt("WebKit, going back") { try put(step.to, at: step.from) } }
        attempt("WebKit, going back") {
            try fill(webKitFolder, from: protectedWebKit)
            for kind in try FileManager.default.contentsOfDirectory(atPath: protectedWebKit.path) {
                let old = webKitFolder.appendingPathComponent(kind, isDirectory: true), new = protectedWebKit.appendingPathComponent(kind, isDirectory: true)
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: new.path, isDirectory: &isFolder), isFolder.boolValue { try fill(old, from: new) }
            }
        }
    }

    /// When an item, or one straight in it, was last written.
    private static func lastWritten(_ item: URL) -> Date {
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: item.path)) ?? []
        return ([item] + inside.map(item.appendingPathComponent)).compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date
        }.max() ?? .distantPast
    }

    private static func cookiesWritten(_ store: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: store.appendingPathComponent("Cookies/Cookies.binarycookies").path))?[.modificationDate] as? Date
    }

    // MARK: Set aside

    private func setAside(_ url: URL, now: Date) throws { try put(url, at: try placeAside(for: url, now: now)) }

    private func placeAside(for url: URL, now: Date) throws -> URL {
        // The date is in the name: the folder's own changes when somebody looks into it.
        let folder = setAsideRoot.appendingPathComponent("\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Self.log.notice("\(url.lastPathComponent, privacy: .public) was in both places; one goes to Set Aside for 30 days")
        return folder.appendingPathComponent(url.lastPathComponent)
    }

    /// Clear Browsing Data and Forget This Site: sites can't be told apart in there, so all of it goes.
    func forgetSetAside() { try? FileManager.default.removeItem(at: setAsideRoot) }

    private func clearSetAside(now: Date) throws {
        guard Self.kind(of: setAsideRoot) == .item else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: setAsideRoot.path) {
            guard let written = name.split(separator: "-").first.flatMap({ TimeInterval($0) }), now.timeIntervalSince1970 - written > Self.keepSeconds else { continue }
            try FileManager.default.removeItem(at: setAsideRoot.appendingPathComponent(name, isDirectory: true))
        }
    }
}
