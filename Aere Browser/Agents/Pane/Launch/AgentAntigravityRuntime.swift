//
//  AgentAntigravityRuntime.swift
//  Aere Browser
//
//  (Antigravity, beta 21) Google deprecated Gemini CLI in favour of the Antigravity CLI, `agy`. Aere chats with it in the
//  Agent pane through its own Agent Client Protocol server, `agy acp`, and it signs in with the person's own Google
//  account (`agy login`). No API key.
//
//  Owner's rule: Aere provides the UI, the skill and the MCP server, and never changes how the harness behaves. So the
//  launch is `agy acp` and nothing more (no permission, sandbox, model, telemetry or process flags); Aere never edits
//  Antigravity's own settings, and its copy keeps Google's own self-update.
//
//  Finding it. Google's installer (antigravity.google/cli/install.sh) puts the program at `~/.local/bin/agy` and adds
//  that folder to PATH in ~/.zprofile and ~/.zshrc; the Homebrew cask `antigravity-cli` links `agy` into Homebrew's bin.
//  `AgentDetector` looks for `agy` on the login PATH AND in those folders, so a copy is found even when the login shell
//  doesn't list them (a PATH set only in ~/.zshrc, which a non-interactive login shell never reads).
//
//  Setting it up. When `agy` isn't on this Mac, one press downloads Google's official build into Aere's own folder:
//
//      ~/Library/Application Support/<Aere Browser | Aere Browser Dev>/Agent Adapters/Antigravity/antigravity
//
//  - Pinned: the build the ACP registry lists (`version`), from Google's own storage bucket.
//  - Verified: the archive's SHA-256 must equal the value compiled in here before anything is unpacked (copied from the
//    registry entry, and checked against Google's Developer ID signature, team EQHXZ8M8AV, on the Mac mini). A mismatch
//    deletes the download and stops.
//  - Private: nothing outside Aere's folder changes. No sudo, no ~/.local/bin, no shell profile edits (unlike Google's
//    installer, Aere never runs `agy install`). The person's own `agy` always wins over Aere's copy.
//  - Atomic: unpacked into a staging folder and moved into place in one rename.
//

import Foundation
import os

nonisolated enum AgentAntigravityRuntime {
    /// The program's name on PATH.
    static let programName = "agy"
    /// The pinned build (ACP registry `antigravity-acp` 1.5.29, 2026-12-10).
    static let version = "1.5.29"
    private static let build = "1.5.29-4984632496750592"
    /// Per architecture: the archive's folder and file in Google's bucket, and its SHA-256.
    private static let archives: [String: (path: String, sha256: String)] = [
        "arm64": ("darwin-arm/cli_mac_arm64.tar.gz", "66fd36a9d337ab7328d1c5fc617724c2bc1e4cd42918c4cb59dcaa8e4c26e664"),
        "x64": ("darwin-x64/cli_mac_x64.tar.gz", "3a7daf4897fca675e52cba96a81a94feb8f62d78812b22c27d80621f3acecf5d"),
    ]
    /// The program inside the archive (one file).
    static let archivedProgram = "antigravity"
    /// The arguments that start its ACP server over stdio: only what ACP needs (owner's rule, see above).
    static let acpArguments = ["acp"]
    /// Folders Google's installer and Homebrew put `agy` in, searched after the login PATH (`AgentDetector`).
    static func knownDirectories(home: String) -> [String] {
        [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    }

    enum Failure: LocalizedError, Equatable {
        case downloadFailed(String)
        case checksumMismatch
        case unpackFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed(let why): "Aere couldn't download Antigravity (\(why)). Check your connection and try again."
            case .checksumMismatch: "The Antigravity download didn't match the copy Aere expects, so Aere deleted it. Try again later."
            case .unpackFailed(let why): "Aere couldn't unpack Antigravity (\(why))."
            }
        }
    }

    // MARK: Test seams

    private static let sourceLock = NSLock()
    nonisolated(unsafe) private static var _sourceOverride: AgentNodeRuntime.Source?
    /// (Tests) Downloads this archive (a local `file://` tarball) and checks this hash instead of Google's.
    static var sourceOverride: AgentNodeRuntime.Source? {
        get { sourceLock.withLock { _sourceOverride } }
        set { sourceLock.withLock { _sourceOverride = newValue } }
    }

    static var source: AgentNodeRuntime.Source {
        if let sourceOverride { return sourceOverride }
        let archive = archives[AgentNodeRuntime.arch] ?? archives["arm64"]!
        let url = URL(string: "https://storage.googleapis.com/antigravity-public/antigravity-cli/\(build)/\(archive.path)")!
        return AgentNodeRuntime.Source(url: url, sha256: archive.sha256)
    }

    // MARK: Where

    /// `<Agent Adapters>/Antigravity`.
    static var folder: URL { AgentAdapterInstaller.root.appendingPathComponent("Antigravity", isDirectory: true) }

    /// Aere's own copy, whether or not it is there.
    static var programURL: URL { folder.appendingPathComponent(archivedProgram) }

    /// Aere's own copy, when it is there and executable.
    static func installedProgram() -> String? {
        FileManager.default.isExecutableFile(atPath: programURL.path) ? programURL.path : nil
    }

    /// The person's own `agy` (login PATH or the installer's folders, found by `AgentDetector`), else Aere's copy.
    static func programPath(_ detection: AgentDetection) -> String? {
        detection.program(programName)?.path ?? installedProgram()
    }

    /// What Terminal runs so the person can sign in (a Google sign-in in their browser).
    static func signInCommand(_ detection: AgentDetection?) -> [String]? {
        let path = detection.flatMap { programPath($0) } ?? installedProgram()
        return path.map { [$0, "login"] }
    }

    // MARK: Installing

    private static let log = Logger(subsystem: "com.aere.browser", category: "agent-setup")

    /// Downloads, verifies and unpacks the pinned build into `folder`. Returns the program's path.
    static func install(progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        let manager = FileManager.default
        let folder = folder
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Failure.unpackFailed("its folder couldn't be made")
        }
        let staging = folder.appendingPathComponent(".staging-\(UUID().uuidString.lowercased())", isDirectory: true)
        try? manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        let source = source
        let archive = staging.appendingPathComponent("antigravity.tar.gz")
        progress("Downloading Antigravity from Google…")
        do {
            try await AgentNodeRuntime.download(source.url, to: archive, label: "Antigravity", progress: progress)
        } catch AgentNodeRuntime.Failure.downloadFailed(let why) {
            throw Failure.downloadFailed(why)
        }

        progress("Checking the Antigravity download…")
        guard let digest = AgentNodeRuntime.sha256Hex(of: archive), !source.sha256.isEmpty,
              digest.caseInsensitiveCompare(source.sha256) == .orderedSame else {
            try? manager.removeItem(at: archive)
            log.error("antigravity checksum mismatch")
            throw Failure.checksumMismatch
        }

        progress("Unpacking Antigravity…")
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try? manager.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let env = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let untar = await AgentDetector.run("/usr/bin/tar", ["-xzf", archive.path, "-C", unpacked.path, "--no-same-owner"],
                                            environment: env, timeout: 180, keepsTail: true, includeErrors: true)
        guard untar.status == 0 else {
            throw Failure.unpackFailed(untar.timedOut ? "it took too long" : AgentAdapterInstaller.summarize(untar.output))
        }
        let program = unpacked.appendingPathComponent(archivedProgram)
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: program.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              manager.isExecutableFile(atPath: program.path) else {
            throw Failure.unpackFailed("the program wasn't in the archive")
        }
        let final = programURL
        // rename(2) replaces a copy already there in one step (staging is in the same folder), so a failed move leaves
        // the old copy working instead of none.
        guard rename(program.path, final.path) == 0 else {
            throw Failure.unpackFailed("it couldn't be moved into place")
        }
        log.notice("antigravity \(version, privacy: .public) installed")
        guard let path = installedProgram() else { throw Failure.unpackFailed("it isn't runnable") }
        progress("Antigravity is set up.")
        return path
    }
}
