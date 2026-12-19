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
    /// The pinned build (ACP registry `antigravity-acp` 1.5.32, checked 2026-12-19: the registry's hashes match the
    /// archives downloaded from Google's bucket). 1.5.31 and later answer `/usage`, which Inkwell reads plan limits from.
    static let version = "1.5.32"
    private static let build = "1.5.32-6473668667244544"
    /// Per architecture: the archive's folder and file in Google's bucket, and its SHA-256.
    private static let archives: [String: (path: String, sha256: String)] = [
        "arm64": ("darwin-arm/cli_mac_arm64.tar.gz", "635d63a0ef40890a9f5ed2079278925e3de568ae543e777309ead23b33699c82"),
        "x64": ("darwin-x64/cli_mac_x64.tar.gz", "788ffe1d0044d2b927a3764d51abbc60d2a03cb45882489d4f149dfd473db992"),
    ]
    /// (Inkwell, 2026-12-19) The first `agy` that lists `/usage` over ACP: an older one can't show plan limits.
    static let usageVersion = "1.5.31"

    /// `version` is older than `minimum` (dotted numbers, "1.5.29" < "1.5.31" < "1.6.0"); nil when it can't be read.
    static func isOlder(_ version: String?, than minimum: String) -> Bool? {
        func parts(_ text: String) -> [Int]? {
            let numbers = text.split(separator: ".").map { Int($0.prefix { $0.isNumber }) }
            guard !numbers.isEmpty, !numbers.contains(nil) else { return nil }
            return numbers.compactMap { $0 }
        }
        guard let version, let have = parts(version), let want = parts(minimum) else { return nil }
        for index in 0..<max(have.count, want.count) {
            let a = index < have.count ? have[index] : 0
            let b = index < want.count ? want[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    /// (Inkwell) Brings the `agy` chats use up to date: Aere's own copy is downloaded afresh (the pinned build, verified as
    /// above); the person's own copy runs its own updater, `agy update` (Google's, unchanged: the same as typing it in
    /// Terminal). Throws a sentence for people.
    static func update(_ program: AgentToolsProgram) async throws {
        if AgentAdapterInstaller.isAereProgram(program.executable.path) {
            _ = try await install()
            return
        }
        let result = await AgentDetector.run(program.executable.path, program.prefix + ["update"], environment: program.environment,
                                             timeout: 300, keepsTail: true, includeErrors: true)
        guard result.status == 0 else {
            let last = result.output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .last { !$0.isEmpty }
            let why = result.timedOut ? "it took too long." : last.map { String($0.prefix(200)) } ?? "it didn't say why."
            throw Failure.updateFailed(why)
        }
        log.notice("antigravity updated with its own updater")
    }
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
        case updateFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed(let why): "Aere couldn't download Antigravity (\(why)). Check your connection and try again."
            case .checksumMismatch: "The Antigravity download didn't match the copy Aere expects, so Aere deleted it. Try again later."
            case .unpackFailed(let why): "Aere couldn't unpack Antigravity (\(why))."
            case .updateFailed(let why): "Antigravity's updater stopped: \(why)"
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
