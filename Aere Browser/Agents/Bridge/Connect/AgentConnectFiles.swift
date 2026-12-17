//
//  AgentConnectFiles.swift
//  Aere Browser
//
//  (M18 Phase 3, connect-setup) File access for the one-click setup, always against an explicit home folder: reads,
//  SHA-256 of what a preview saw, and the atomic write that keeps permissions, writes through symlinks, makes folders
//  0700 / files 0600 and saves one `.aere-backup` copy the first time a file changes. Nothing here reads the real home
//  by itself.
//

import CryptoKit
import Darwin
import Foundation

nonisolated enum AgentConnectFiles {
    /// The largest config file Aere will scan (Claude Code's own `.claude.json` stays far below this).
    static let maxFileBytes = 32 * 1024 * 1024

    static func read(_ url: URL) throws -> Data? {
        var info = stat()
        if stat(url.path, &info) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            if errno == ELOOP {
                throw AgentError(code: .invalidArguments, message: "\(url.path) is a symbolic link that loops back on itself.",
                                 nextStep: "Fix the link and connect again.")
            }
            throw unreadable(url, errno)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
            throw AgentError(code: .invalidArguments, message: "\(url.path) is \(isFolder ? "a folder" : "not a regular file"), not a config file.",
                             nextStep: "Move it away and connect again.")
        }
        guard info.st_size <= maxFileBytes else {
            throw AgentError(code: .invalidArguments, message: "\(url.path) is larger than \(maxFileBytes / 1_048_576) MB, so Aere won't edit it.",
                             nextStep: "Add Aere by hand.")
        }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            return try handle.readToEnd() ?? Data()
        } catch {
            throw unreadable(url, (error as NSError).code == NSFileReadNoPermissionError ? EACCES : EIO)
        }
    }

    private static func unreadable(_ url: URL, _ code: Int32) -> AgentError {
        AgentError(code: .invalidArguments, message: "Aere can't read \(url.path) (\(String(cString: strerror(code)))).",
                   nextStep: "Fix the file's permissions and connect again.")
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// SHA-256 of the bytes, or `missing` for no file.
    static func fingerprint(_ data: Data?) -> String {
        guard let data else { return "missing" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Follows a chain of symlinks (also dangling ones) to the file that will really be written.
    static func resolve(_ url: URL) -> URL {
        var current = url
        for _ in 0..<16 {
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else { return current }
            current = destination.hasPrefix("/")
                ? URL(fileURLWithPath: destination)
                : current.deletingLastPathComponent().appendingPathComponent(destination)
        }
        return current
    }

    /// `resolve`, refusing a link chain that never ends (a loop).
    static func resolveStrict(_ url: URL) throws -> URL {
        let target = resolve(url)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil {
            throw AgentError(code: .invalidArguments, message: "\(url.path) is a symbolic link that loops back on itself.",
                             nextStep: "Fix the link and connect again.")
        }
        return target
    }

    /// The real path of `url`'s folder must lie inside the real `home` (a skills folder linked elsewhere isn't ours to write).
    static func checkInside(_ url: URL, home: URL) throws {
        let realHome = home.resolvingSymlinksInPath().standardizedFileURL.path
        // Resolve the deepest existing ancestor; what doesn't exist yet will be created under it.
        var cursor = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: cursor.path), cursor.path != "/" { cursor = cursor.deletingLastPathComponent() }
        let real = cursor.resolvingSymlinksInPath().standardizedFileURL.path
        guard real == realHome || real.hasPrefix(realHome + "/") else {
            throw AgentError(code: .invalidArguments,
                             message: "\(url.path) is linked to \(real), outside your home folder, so Aere won't write there.",
                             nextStep: "Make it a real folder, or copy the skill there yourself.")
        }
    }

    /// Creates `directory` and any missing parents below `home` with 0700.
    static func makeDirectories(_ directory: URL, below home: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) { return }
        let homePath = home.standardizedFileURL.path
        var missing: [URL] = []
        var cursor = directory.standardizedFileURL
        while !fm.fileExists(atPath: cursor.path), cursor.path != "/" {
            missing.append(cursor)
            cursor = cursor.deletingLastPathComponent()
        }
        for folder in missing.reversed() {
            // Only the folders inside home are ours to give a mode; anything outside gets the default.
            let inside = folder.path.hasPrefix(homePath + "/")
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false,
                                       attributes: inside ? [.posixPermissions: 0o700] : nil)
            } catch {
                // Another setup running at the same moment may have made it first.
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw error }
            }
        }
    }

    /// Writes a new file that is never readable by others, not even before its mode is set.
    private static func create(_ data: Data, at url: URL, mode: Int) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            throw AgentError(code: .internalError, message: "Couldn't create \(url.path) (\(String(cString: strerror(errno)))).",
                             nextStep: "Check the folder's permissions and connect again.")
        }
        defer { close(descriptor) }
        var offset = 0
        try data.withUnsafeBytes { buffer in
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw AgentError(code: .internalError, message: "Couldn't write \(url.path) (\(String(cString: strerror(errno)))).")
                }
                offset += written
            }
        }
        fchmod(descriptor, mode_t(mode))
    }

    /// (Nightly 2026-12-15, SEC-B4) Replaces each of `secrets` (a key that was just replaced) with `placeholder` in the
    /// `.aere-backup` copy `write(…, backup: true)` keeps next to `url`'s real file, if that copy is a plain file holding
    /// one. Keeps its permissions; best effort (a backup that can't be rewritten is left as it is).
    static func scrubBackup(of url: URL, removing secrets: [String], placeholder: String) {
        let secrets = secrets.filter { !$0.isEmpty }
        guard !secrets.isEmpty, let target = try? resolveStrict(url) else { return }
        let backupURL = URL(fileURLWithPath: target.path + ".aere-backup")
        var info = stat()
        guard lstat(backupURL.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= maxFileBytes,
              let data = try? Data(contentsOf: backupURL), var text = String(data: data, encoding: .utf8),
              secrets.contains(where: { text.contains($0) }) else { return }
        for secret in secrets { text = text.replacingOccurrences(of: secret, with: placeholder) }
        let temporary = backupURL.deletingLastPathComponent().appendingPathComponent(".aere-tmp-\(UUID().uuidString)")
        do {
            try create(Data(text.utf8), at: temporary, mode: Int(info.st_mode) & 0o7777)
            if rename(temporary.path, backupURL.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    /// What a file an edit was made from held: `write` looks again right before it replaces the file.
    enum Expected {
        case anything
        /// These bytes (nil: no file).
        case bytes(Data?)
    }

    /// (Tests) Runs between writing the new file and the last look at the old one.
    nonisolated(unsafe) static var beforeReplaceForTests: ((URL) -> Void)?

    static func changedJustNow(_ url: URL) -> AgentError {
        AgentError(code: .invalidArguments, message: "\(url.lastPathComponent) changed just now, so Aere didn't write to it.",
                   nextStep: "Try again.")
    }

    /// Writes `data` to `url` (through a symlink), atomically, keeping the file's permissions (new: 0600).
    /// With `insideHome` the real folder it lands in must be inside the real home. With `expecting` a file that says something
    /// else by now (the agent wrote it meanwhile) is left as it is, and this throws.
    /// Returns the `.aere-backup` copy when this call made it.
    @discardableResult
    static func write(_ data: Data, to url: URL, home: URL, backup: Bool, insideHome: Bool = false,
                      expecting: Expected = .anything) throws -> URL? {
        let fm = FileManager.default
        let target = try resolveStrict(url)
        if insideHome { try checkInside(target.deletingLastPathComponent(), home: home) }
        try makeDirectories(target.deletingLastPathComponent(), below: home)
        var permissions: Int = 0o600
        var madeBackup: URL?
        if fm.fileExists(atPath: target.path) {
            if let mode = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber {
                permissions = mode.intValue & 0o7777
            }
            let backupURL = URL(fileURLWithPath: target.path + ".aere-backup")
            // lstat: anything already at that path (even a dangling link) means "backup taken or not ours to touch".
            var info = stat()
            if backup, lstat(backupURL.path, &info) != 0, let old = try? Data(contentsOf: target) {
                try create(old, at: backupURL, mode: permissions)
                madeBackup = backupURL
            }
        }
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".aere-tmp-\(UUID().uuidString)")
        do {
            try create(data, at: temporary, mode: permissions)
            beforeReplaceForTests?(target)
            if case .bytes(let old) = expecting, try read(target) != old { throw changedJustNow(url) }
            guard rename(temporary.path, target.path) == 0 else {
                throw AgentError(code: .internalError, message: "Couldn't replace \(target.path) (error \(errno)).",
                                 nextStep: "Check the file's permissions and connect again.")
            }
        } catch {
            try? fm.removeItem(at: temporary)
            if let madeBackup { try? fm.removeItem(at: madeBackup) }
            throw error
        }
        return madeBackup
    }
}
