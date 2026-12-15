//
//  AgentOpenCodeRuntime.swift
//  Aere Browser
//
//  (2026-12-13, OpenCode) OpenCode (anomalyco/opencode, MIT) is the agent for models that no other harness runs: local
//  models in Ollama or LM Studio, and API keys for Anthropic, OpenAI, Gemini or OpenRouter. Aere chats with it in the
//  Agent pane through its own Agent Client Protocol server, `opencode acp` (the launch the ACP registry lists).
//
//  Owner's rule: Aere provides the UI, the skill and the MCP server, and never changes how the harness behaves. So the
//  launch is `opencode acp` and nothing more (no model, permission or config flags), models and modes are read live
//  over ACP (its `configOptions`), and Aere never edits OpenCode's settings files (it only adds its skill to OpenCode's
//  skills folder, as for every agent: `ProjectSkill`). OpenCode finds Ollama and LM Studio on
//  their usual ports by itself, and reads the API keys from the variables it documents (ANTHROPIC_API_KEY, …): see
//  `AgentOpenCodeEnvironment` (AereAgentKit).
//
//  Finding it. OpenCode's installer (opencode.ai/install) puts the program at `~/.opencode/bin/opencode` and adds that
//  folder to PATH in the shell's rc file; Homebrew links it into Homebrew's bin; `npm i -g opencode-ai` into npm's.
//  `AgentDetector` looks for `opencode` on the login PATH AND in those folders.
//
//  Setting it up. When `opencode` isn't on this Mac, and only when the person picks OpenCode (its row's Set up, or the
//  pane), one press downloads OpenCode's official build into Aere's own folder:
//
//      ~/Library/Application Support/<Aere Browser | Aere Browser Dev>/Agent Adapters/OpenCode/opencode
//
//  - Pinned: the release the ACP registry lists (`version`), from OpenCode's own GitHub releases.
//  - Verified: the archive's SHA-256 must equal the value compiled in here before anything is unpacked (copied from the
//    registry entry `opencode/agent.json`, and re-checked by downloading both archives). A mismatch deletes it and stops.
//    The program inside is signed by Anomaly Innovations' Developer ID (team 5NZ4Q7NXJ4), checked on the Mac mini.
//  - Private: nothing outside Aere's folder changes. No sudo, no ~/.opencode, no shell profile edits (unlike OpenCode's
//    installer). The person's own `opencode` always wins over Aere's copy.
//  - Atomic: unpacked into a staging folder and moved into place in one rename.
//

import Foundation
import os

nonisolated enum AgentOpenCodeRuntime {
    /// The program's name on PATH (and inside the archive).
    static let programName = "opencode"
    /// The pinned release (ACP registry `opencode` 2.5.1, 2026-12-13).
    static let version = "2.5.1"
    /// Per architecture: the archive in OpenCode's GitHub release, and its SHA-256 (the registry's).
    private static let archives: [String: (file: String, sha256: String)] = [
        "arm64": ("opencode-darwin-arm64.zip", "f24bb17c7176a9064827b5098d953583aed4df89b01432ae99abfe3e6068e5ca"),
        "x64": ("opencode-darwin-x64.zip", "efc0f085c91830c1de26c9022b1e0f4e620695a66f0ff4dc6070afa0236d14a2"),
    ]
    /// The arguments that start its ACP server over stdio: only what ACP needs (owner's rule, see above).
    static let acpArguments = ["acp"]
    /// Folders OpenCode's installer, Homebrew and npm put `opencode` in, searched after the login PATH (`AgentDetector`).
    static func knownDirectories(home: String) -> [String] {
        [home + "/.opencode/bin"]
    }

    enum Failure: LocalizedError, Equatable {
        case downloadFailed(String)
        case checksumMismatch
        case unpackFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed(let why): "Aere couldn't download OpenCode (\(why)). Check your connection and try again."
            case .checksumMismatch: "The OpenCode download didn't match the copy Aere expects, so Aere deleted it. Try again later."
            case .unpackFailed(let why): "Aere couldn't unpack OpenCode (\(why))."
            }
        }
    }

    // MARK: Test seams

    private static let sourceLock = NSLock()
    nonisolated(unsafe) private static var _sourceOverride: AgentNodeRuntime.Source?
    /// (Tests) Downloads this archive (a local `file://` zip) and checks this hash instead of the release's.
    static var sourceOverride: AgentNodeRuntime.Source? {
        get { sourceLock.withLock { _sourceOverride } }
        set { sourceLock.withLock { _sourceOverride = newValue } }
    }

    static var source: AgentNodeRuntime.Source {
        if let sourceOverride { return sourceOverride }
        let archive = archives[AgentNodeRuntime.arch] ?? archives["arm64"]!
        let url = URL(string: "https://github.com/anomalyco/opencode/releases/download/v\(version)/\(archive.file)")!
        return AgentNodeRuntime.Source(url: url, sha256: archive.sha256)
    }

    // MARK: Where

    /// `<Agent Adapters>/OpenCode`.
    static var folder: URL { AgentAdapterInstaller.root.appendingPathComponent("OpenCode", isDirectory: true) }

    /// Aere's own copy, whether or not it is there.
    static var programURL: URL { folder.appendingPathComponent(programName) }

    /// Aere's own copy, when it is there and executable.
    static func installedProgram() -> String? {
        FileManager.default.isExecutableFile(atPath: programURL.path) ? programURL.path : nil
    }

    /// The person's own `opencode` (login PATH or the installers' folders, found by `AgentDetector`), else Aere's copy.
    static func programPath(_ detection: AgentDetection) -> String? {
        detection.program(programName)?.path ?? installedProgram()
    }

    /// What Terminal runs so the person can add a provider account (OpenCode's own picker: a key, or a sign-in).
    static func signInCommand(_ detection: AgentDetection?) -> [String]? {
        let path = detection.flatMap { programPath($0) } ?? installedProgram()
        return path.map { [$0, "auth", "login"] }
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
        let archive = staging.appendingPathComponent("opencode.zip")
        progress("Downloading OpenCode…")
        do {
            try await AgentNodeRuntime.download(source.url, to: archive, label: "OpenCode", progress: progress)
        } catch AgentNodeRuntime.Failure.downloadFailed(let why) {
            throw Failure.downloadFailed(why)
        }

        progress("Checking the OpenCode download…")
        guard let digest = AgentNodeRuntime.sha256Hex(of: archive), !source.sha256.isEmpty,
              digest.caseInsensitiveCompare(source.sha256) == .orderedSame else {
            try? manager.removeItem(at: archive)
            log.error("opencode checksum mismatch")
            throw Failure.checksumMismatch
        }

        progress("Unpacking OpenCode…")
        let unpacked = staging.appendingPathComponent("unpacked", isDirectory: true)
        try? manager.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let env = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        // ditto (not unzip): keeps the program's mode and refuses entries that would land outside `unpacked`.
        let unzip = await AgentDetector.run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path],
                                            environment: env, timeout: 180, keepsTail: true, includeErrors: true)
        guard unzip.status == 0 else {
            throw Failure.unpackFailed(unzip.timedOut ? "it took too long" : AgentAdapterInstaller.summarize(unzip.output))
        }
        let program = unpacked.appendingPathComponent(programName)
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: program.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              (try? manager.destinationOfSymbolicLink(atPath: program.path)) == nil else {
            throw Failure.unpackFailed("the program wasn't in the archive")
        }
        // Set the executable bit on the verified file in case an archive ever comes without it (rwxr-xr-x, as released).
        guard (try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)) != nil,
              manager.isExecutableFile(atPath: program.path) else {
            throw Failure.unpackFailed("the program couldn't be made runnable")
        }
        let final = programURL
        // rename(2) replaces a copy already there in one step (staging is in the same folder), so a failed move leaves
        // the old copy working instead of none.
        guard rename(program.path, final.path) == 0 else {
            throw Failure.unpackFailed("it couldn't be moved into place")
        }
        log.notice("opencode \(version, privacy: .public) installed")
        guard let path = installedProgram() else { throw Failure.unpackFailed("it isn't runnable") }
        progress("OpenCode is set up.")
        return path
    }
}
