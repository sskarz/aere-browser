//
//  AgentNodeRuntime.swift
//  Aere Browser
//
//  (Agent setup, beta 20) Claude Code's chat adapter, GitHub Copilot CLI and Codex are installed with npm and
//  run on Node.js. Beta 19 stopped with "needs Node.js 22 or newer, install it from nodejs.org" when a Mac had no Node (or
//  an old one). The owner's rule: when an agent isn't fully set up, Aere sets it up itself, without harming the Mac. So
//  when the user's own Node.js is missing or too old, Aere downloads its OWN private copy:
//
//      ~/Library/Application Support/<Aere Browser | Aere Browser Dev>/Agent Adapters/Node/node-v<version>-darwin-<arch>/
//
//  - Pinned: one Node.js LTS release (`version`), the official build from nodejs.org/dist.
//  - Verified: the archive's SHA-256 must equal the value compiled in here (`sha256`) before anything is unpacked. The
//    pinned values were copied from that release's SHASUMS256.txt after checking its PGP signature against the Node.js
//    release keys (github.com/nodejs/release-keys). A mismatch deletes the download and stops.
//  - Private: nothing outside Aere's folder changes. No sudo, no /usr/local, no shell profile edits, no PATH change for the
//    rest of the Mac. Only programs Aere installed (and npm while installing them) see this Node, through the PATH of the
//    processes Aere starts.
//  - Atomic: unpacked into a staging folder next to the final one and moved into place in one rename, so a half-unpacked
//    runtime is never used. Older pinned versions are removed after a newer one is in place.
//
//  A user's own Node.js 22+ on the login PATH is used as it is and nothing is downloaded.
//

import CryptoKit
import Foundation
import os

/// Why a copy that Aere downloads itself couldn't be made; each runtime says it with its own name.
nonisolated protocol AgentRuntimeFailure: Error {
    static func downloadFailed(_ why: String) -> Self
    static var checksumMismatch: Self { get }
    static func unpackFailed(_ why: String) -> Self
}

nonisolated enum AgentNodeRuntime {
    /// The pinned Node.js release (LTS "Lithium", 2026-12-07).
    static let version = "26.15.0"
    /// The oldest Node.js the agents Aere installs run on (claude-agent-acp's and Copilot's `engines.node`).
    static let minimumMajor = 22
    /// SHA-256 of `node-v<version>-darwin-<arch>.tar.gz`, from the release's signed SHASUMS256.txt.
    static let sha256: [String: String] = [
        "arm64": "6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406",
        "x64": "4cb7bb2d4757f21159359588d340a77df31c6055af4948e0891de910474f7f06",
    ]
    /// The archive's size, for "Downloading Node.js (56 MB)…".
    static let approximateMegabytes = 56

    static var arch: String {
        #if arch(arm64)
        "arm64"
        #else
        "x64"
        #endif
    }

    static var folderName: String { "node-v\(version)-darwin-\(arch)" }

    enum Failure: AgentRuntimeFailure, LocalizedError, Equatable {
        case downloadFailed(String)
        case checksumMismatch
        case unpackFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed(let why): "Aere couldn't download Node.js, which the agent runs on (\(why)). Check your connection and try again."
            case .checksumMismatch: "The Node.js download didn't match the copy Aere expects, so Aere deleted it. Try again later."
            case .unpackFailed(let why): "Aere couldn't unpack Node.js (\(why))."
            }
        }
    }

    // MARK: Test seams

    struct Source: Sendable, Equatable {
        var url: URL
        var sha256: String
    }

    private static let sourceLock = NSLock()
    nonisolated(unsafe) private static var _sourceOverride: Source?
    /// (Tests) Downloads this archive (a local `file://` tarball) and checks this hash instead of nodejs.org's.
    static var sourceOverride: Source? {
        get { sourceLock.withLock { _sourceOverride } }
        set { sourceLock.withLock { _sourceOverride = newValue } }
    }

    static var source: Source {
        if let sourceOverride { return sourceOverride }
        let url = URL(string: "https://nodejs.org/dist/v\(version)/\(folderName).tar.gz")!
        return Source(url: url, sha256: sha256[arch] ?? "")
    }

    // MARK: Where

    /// `<Agent Adapters>/Node`.
    static var parent: URL { AgentAdapterInstaller.root.appendingPathComponent("Node", isDirectory: true) }

    /// `<Agent Adapters>/Node/node-v…/bin`, whether or not it is there.
    static var binDirectory: URL {
        parent.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("bin", isDirectory: true)
    }

    /// Aere's own Node's `bin` folder, when it is installed and `node` is executable.
    static func installedBin() -> String? {
        let bin = binDirectory
        return FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("node").path) ? bin.path : nil
    }

    // MARK: Choosing a Node

    /// The Node.js the installers use: the user's own when it is new enough, else Aere's private copy (downloaded now
    /// when it isn't there yet). Returns the folder holding `node` and `npm`, and whether it is Aere's.
    static func ensure(searchPath: String, environment: [String: String],
                       progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> (bin: String, isPrivate: Bool) {
        if let bin = installedBin() { return (bin, true) }
        if let node = AgentDetector.resolve("node", inPath: searchPath),
           AgentDetector.resolve("npm", inPath: searchPath) != nil {
            let result = await AgentDetector.run(node, ["--version"], environment: environment, timeout: 5)
            if result.status == 0, let major = AgentAdapterInstaller.nodeMajor(result.output), major >= minimumMajor {
                return ((node as NSString).deletingLastPathComponent, false)
            }
        }
        progress("Downloading Node.js (\(approximateMegabytes) MB), which it runs on…")
        return (try await install(progress: progress), true)
    }

    // MARK: Installing

    private static let log = Logger(subsystem: "com.aere.browser", category: "agent-setup")

    /// Downloads, verifies and unpacks the pinned Node.js into `parent`. Returns its `bin` folder.
    static func install(progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        try await fetch("Node.js", label: "Node.js, which it runs on", from: source, into: parent, archive: "node.tar.gz",
                        failure: Failure.self, progress: progress) { unpacked in
            let manager = FileManager.default
            // The archive holds one top-level folder, `node-v<version>-darwin-<arch>` (tests may use another name).
            let top = (try? manager.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil))?
                .first { !$0.lastPathComponent.hasPrefix(".") }
            guard let top, manager.isExecutableFile(atPath: top.appendingPathComponent("bin/node").path) else {
                throw Failure.unpackFailed("node wasn't in the archive")
            }
            let final = parent.appendingPathComponent(folderName, isDirectory: true)
            try? manager.removeItem(at: final)
            do {
                try manager.moveItem(at: top, to: final)
            } catch {
                throw Failure.unpackFailed("it couldn't be moved into place")
            }
        }
        removeOtherVersions(keeping: folderName)
        log.notice("node runtime \(version, privacy: .public) installed")
        guard let bin = installedBin() else { throw Failure.unpackFailed("node isn't runnable") }
        return bin
    }

    /// The steps every copy Aere downloads itself goes through (also Antigravity's and OpenCode's): the pinned archive into a
    /// staging folder in `folder`, its SHA-256, and unpacking. `place` moves what it needs out of the unpacked folder.
    static func fetch<Problem: AgentRuntimeFailure>(_ name: String, label: String? = nil, from source: Source, into folder: URL,
                                                    archive archiveName: String, failure: Problem.Type,
                                                    progress: @escaping @Sendable (String) -> Void,
                                                    place: (_ unpacked: URL) throws -> Void) async throws {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Problem.unpackFailed("its folder couldn't be made")
        }
        let staging = folder.appendingPathComponent(".staging-\(UUID().uuidString.lowercased())", isDirectory: true)
        try? manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        let archive = staging.appendingPathComponent(archiveName)
        do {
            try await download(source.url, to: archive, label: label ?? name, progress: progress)
        } catch AgentNodeRuntime.Failure.downloadFailed(let why) {
            throw Problem.downloadFailed(why)
        }

        progress("Checking the \(name) download…")
        guard let digest = sha256Hex(of: archive), !source.sha256.isEmpty,
              digest.caseInsensitiveCompare(source.sha256) == .orderedSame else {
            try? manager.removeItem(at: archive)
            log.error("\(name, privacy: .public) checksum mismatch")
            throw Problem.checksumMismatch
        }

        progress("Unpacking \(name)…")
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try? manager.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let env = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        // ditto for a zip (not unzip): keeps the program's mode and refuses entries that would land outside `unpacked`.
        let (tool, arguments) = archiveName.hasSuffix(".zip")
            ? ("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path])
            : ("/usr/bin/tar", ["-xzf", archive.path, "-C", unpacked.path, "--no-same-owner"])
        let result = await AgentDetector.run(tool, arguments, environment: env, timeout: 180, keepsTail: true, includeErrors: true)
        guard result.status == 0 else {
            throw Problem.unpackFailed(result.timedOut ? "it took too long" : AgentAdapterInstaller.summarize(result.output))
        }
        try place(unpacked)
    }

    /// Removes runtimes of other (older) pinned versions and leftover staging folders.
    static func removeOtherVersions(keeping name: String) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.lastPathComponent != name && entry.lastPathComponent.hasPrefix("node-v") {
            try? manager.removeItem(at: entry)
        }
    }

    /// SHA-256 of a file as lowercase hex, read in 1 MiB chunks.
    static func sha256Hex(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            // `read(upToCount:)` returns nil at the end of the file (not only on errors), so only a thrown error fails.
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Downloading

    /// Downloads `url` to `destination` (a `file://` URL is copied: tests), reporting "Downloading <label>… 40%". Throws
    /// `Failure.downloadFailed` with the reason. Also used for Antigravity (`AgentAntigravityRuntime`).
    static func download(_ url: URL, to destination: URL, label: String,
                         progress: @escaping @Sendable (String) -> Void) async throws {
        if url.isFileURL {
            do { try FileManager.default.copyItem(at: url, to: destination) } catch {
                throw Failure.downloadFailed("the file couldn't be read")
            }
            return
        }
        let delegate = DownloadProgress(label: label, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Aere-Browser", forHTTPHeaderField: "User-Agent")
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: request)
        } catch {
            throw Failure.downloadFailed((error as NSError).localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure.downloadFailed("the server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            throw Failure.downloadFailed("the download couldn't be saved")
        }
    }

    /// Reports "Downloading <label>… 40%" at most once per 10%.
    private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let label: String
        private let progress: @Sendable (String) -> Void
        private var lastTenth = -1

        init(label: String, progress: @escaping @Sendable (String) -> Void) {
            self.label = label
            self.progress = progress
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let tenth = Int(totalBytesWritten * 10 / totalBytesExpectedToWrite)
            guard tenth != lastTenth else { return }
            lastTenth = tenth
            progress("Downloading \(label)… \(tenth * 10)%")
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
