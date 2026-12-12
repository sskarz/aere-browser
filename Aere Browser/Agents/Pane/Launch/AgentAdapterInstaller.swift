//
//  AgentAdapterInstaller.swift
//  Aere Browser
//
//  (Agent pane setup, beta 19) Claude Code chats in the Agent pane through `claude-agent-acp`, a small adapter that
//  speaks the Agent Client Protocol. Settings ▸ AI Agents ▸ "Connected" only means Claude Code can use Aere (its MCP
//  config points at Aere's helper); it says nothing about the adapter, so a user could see "Connected" in Settings and
//  "claude-agent-acp isn't installed" in the pane. This file closes that gap: Aere installs the adapter itself, in one
//  press, into its OWN folder (never a global npm install, never sudo):
//
//      ~/Library/Application Support/<Aere Browser | Aere Browser Dev>/Agent Adapters/
//          node_modules/.bin/claude-agent-acp
//
//  The install is `npm install --prefix <that folder> --ignore-scripts --no-audit --no-fund <package>@<pinned version>`,
//  run with the user's login-shell PATH (where their `node` / `npm` live), and only when the user presses Set up. The
//  version is pinned so what runs is what was reviewed; bump `claudeVersion` to move it. The adapter needs Node.js 22 or
//  newer: without it the user gets one plain sentence saying so.
//
//  The launcher looks here after the login PATH, so a copy the user installed themselves still wins.
//

import Foundation

nonisolated enum AgentAdapterInstaller {
    static let claudePackage = "@agentclientprotocol/claude-agent-acp"
    static let claudeVersion = "0.117.1"
    static let claudeProgram = "claude-agent-acp"
    /// The oldest Node.js the adapter runs on (its `engines.node`).
    static let minimumNodeMajor = 22

    enum Failure: LocalizedError, Equatable {
        case noNode
        case oldNode(String)
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .noNode:
                "Claude Code's chat needs Node.js \(AgentAdapterInstaller.minimumNodeMajor) or newer. Install it from nodejs.org (or `brew install node`), then press Set up again."
            case .oldNode(let version):
                "Claude Code's chat needs Node.js \(AgentAdapterInstaller.minimumNodeMajor) or newer, and this Mac has \(version). Update Node.js, then press Set up again."
            case .installFailed(let why):
                "The setup didn't finish: \(why)"
            }
        }
    }

    // MARK: Where

    private static let rootLock = NSLock()
    nonisolated(unsafe) private static var _rootOverride: URL?
    /// (Tests) Installs and lookups use this folder instead. Under XCTest with no override, a private temp folder is used,
    /// so tests never see or touch a real install.
    static var rootOverride: URL? {
        get { rootLock.withLock { _rootOverride } }
        set { rootLock.withLock { _rootOverride = newValue } }
    }

    /// Aere's own adapter folder (per build identity: Dev never shares Release's).
    static var root: URL {
        if let rootOverride { return rootOverride }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-agent-adapters", isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return support.appendingPathComponent(AereBuildIdentity.current.storageFolderName, isDirectory: true)
            .appendingPathComponent("Agent Adapters", isDirectory: true)
    }

    /// The adapter Aere installed, when it is there and executable.
    static func installedClaudeAdapter() -> String? {
        let path = root.appendingPathComponent("node_modules/.bin/\(claudeProgram)").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// The adapter to run: the one on the login PATH (found by `AgentDetector`), else Aere's own copy.
    static func claudeAdapterPath(_ detection: AgentDetection) -> String? {
        detection.program(claudeProgram)?.path ?? installedClaudeAdapter()
    }

    // MARK: Installing

    /// `node --version` as a major number, from `"v22.11.0"`.
    static func nodeMajor(_ version: String) -> Int? {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("v") ? trimmed.dropFirst() : Substring(trimmed)
        return digits.split(separator: ".").first.flatMap { Int($0) }
    }

    /// The last few meaningful lines of npm's output, for the one-line failure.
    static func summarize(_ output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let errors = lines.filter { $0.hasPrefix("npm error") || $0.hasPrefix("npm ERR!") }
        let pick = (errors.isEmpty ? lines : errors).prefix(2).joined(separator: " ")
        return pick.isEmpty ? "npm stopped without saying why." : String(pick.prefix(200))
    }

    /// Installs the Claude adapter into `root` and returns its path. `loginPath` is the user's login-shell PATH (nil:
    /// the usual folders). Throws `Failure` with a sentence for people.
    static func installClaude(loginPath: String?, timeout: TimeInterval = 300) async throws -> String {
        let home = NSHomeDirectory()
        let searchPath = loginPath ?? "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        guard let node = AgentDetector.resolve("node", inPath: searchPath),
              let npm = AgentDetector.resolve("npm", inPath: searchPath) else { throw Failure.noNode }
        var env: [String: String] = ["HOME": home, "PATH": searchPath, "TERM": "dumb"]
        let process = ProcessInfo.processInfo.environment
        for key in ["USER", "LOGNAME", "LANG", "TMPDIR", "SHELL"] { if let value = process[key] { env[key] = value } }

        let version = await AgentDetector.run(node, ["--version"], environment: env, timeout: 5)
        guard version.status == 0, let major = nodeMajor(version.output) else { throw Failure.noNode }
        guard major >= minimumNodeMajor else {
            throw Failure.oldNode(version.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let folder = root
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Failure.installFailed("Aere couldn't make its folder for agent add-ons.")
        }
        let result = await AgentDetector.run(npm, ["install", "--prefix", folder.path, "--ignore-scripts", "--no-audit", "--no-fund",
                                                   "--loglevel=error", "\(claudePackage)@\(claudeVersion)"],
                                             environment: env, timeout: timeout, keepsTail: true, includeErrors: true)
        if let launchError = result.launchError { throw Failure.installFailed("npm couldn't start (\(launchError)).") }
        if result.timedOut { throw Failure.installFailed("npm took too long. Check your connection and try again.") }
        guard result.status == 0 else { throw Failure.installFailed(summarize(result.output)) }
        guard let path = installedClaudeAdapter() else {
            throw Failure.installFailed("npm finished, but \(claudeProgram) wasn't where it should be.")
        }
        return path
    }
}
