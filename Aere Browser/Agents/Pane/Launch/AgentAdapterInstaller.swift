//
//  AgentAdapterInstaller.swift
//  Aere Browser
//
//  (Agent pane setup, beta 19) Claude Code chats in the Agent pane through `claude-agent-acp`, a small adapter that
//  speaks the Agent Client Protocol. Settings ▸ AI Agents ▸ "Connected" only means Claude Code can use Aere (its MCP
//  config points at Aere's helper); it says nothing about the adapter. This file closes that gap: Aere installs what an
//  agent needs itself, in one press, into its OWN folder (never a global npm install, never sudo):
//
//      ~/Library/Application Support/<Aere Browser | Aere Browser Dev>/Agent Adapters/
//          Claude Code/<version>/node_modules/.bin/claude-agent-acp      (`AgentAdapterCopies`)
//          node_modules/.bin/copilot | codex
//          Antigravity/antigravity                    (Google's official build, not npm: `AgentAntigravityRuntime`)
//          OpenCode/opencode                          (OpenCode's official release, not npm: `AgentOpenCodeRuntime`)
//          Node/node-v<version>-darwin-<arch>/        (only when the Mac has no Node.js 22+: `AgentNodeRuntime`)
//
//  (Agent setup, beta 20) Owner's rule: if an agent isn't fully set up, Aere sets it up, installing what's missing in a
//  way that can't harm the Mac. So:
//    - no Node.js, or an old one: Aere downloads its own pinned, checksum-verified Node.js (`AgentNodeRuntime`);
//    - GitHub Copilot CLI and Codex that aren't on this Mac install with one press, the same way (`packages`), each
//      pinned to a reviewed version; Antigravity (which replaced the deprecated Gemini CLI) installs with one press
//      from Google's own checksum-pinned build (`AgentAntigravityRuntime`);
//    - Claude Code's adapter brings Claude Code itself (its SDK ships the `claude` program), so it installs even on a Mac
//      without Claude Code; signing in happens in Aere's sign-in sheet (`AgentSignInSheetController`).
//
//  Each install is `npm install --prefix <that folder> --ignore-scripts --before=<the day the versions were reviewed>
//  <package>@<pinned version>`: what a package is built on comes as it was that day, never newer (the registry lets nobody
//  replace a version). It runs with the chosen Node first on PATH, and only when the user asks (a press, or finishing
//  onboarding with agents on).
//  `--ignore-scripts`: no package runs code at install time. npm checks every package against the registry's integrity
//  hash. The user's own copy of a program (on the login PATH) always wins over Aere's.
//

import AereAgentKit
import AppKit
import Foundation

nonisolated enum AgentAdapterInstaller {
    static let claudeProgram = AgentAdapterCopies.program
    /// Aere's own copies of Claude Code's adapter.
    static var claudeCopies: AgentAdapterCopies { AgentAdapterCopies(root: root) }
    /// The oldest Node.js the adapter runs on (its `engines.node`).
    static let minimumNodeMajor = AgentNodeRuntime.minimumMajor

    /// One npm package Aere can install for an agent, pinned to a reviewed version.
    struct Package: Sendable, Equatable {
        var name: String
        var version: String
        /// Its program in `node_modules/.bin`.
        var program: String
        /// For people: "Claude Code", "Codex", …
        var displayName: String
    }

    /// (AG-6) Nothing published after this gets in with a package. Moves with `packages`: npm refuses a version newer than it.
    /// Claude Code's has its own (`AgentAdapterCopies.reviewed`).
    static let packagesReviewed = "2026-12-12T00:00:00Z"

    /// What one press installs for each pane agent. Bump a version to move it (and check its `engines.node`).
    static let packages: [AgentPaneAgentKind: Package] = [
        .claude: Package(name: AgentAdapterCopies.package, version: AgentAdapterCopies.version, program: claudeProgram, displayName: "Claude Code"),
        .copilot: Package(name: "@github/copilot", version: "1.0.125", program: "copilot", displayName: "GitHub Copilot"),
        .codex: Package(name: "@openai/codex", version: "0.177.3", program: "codex", displayName: "Codex"),
    ]

    enum Failure: LocalizedError, Equatable {
        case noNode
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .noNode:
                "Aere couldn't get Node.js \(AgentAdapterInstaller.minimumNodeMajor) or newer ready for the agent. Press again to retry."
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
        if AereBuildIdentity.isXCTestHostProcess {
            return FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-agent-adapters", isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return support.appendingPathComponent(AereBuildIdentity.current.storageFolderName, isDirectory: true)
            .appendingPathComponent("Agent Adapters", isDirectory: true)
    }

    /// `<root>/node_modules/.bin`, where npm links the programs it installs.
    static var binDirectory: URL { root.appendingPathComponent("node_modules/.bin", isDirectory: true) }

    /// A program Aere installed with npm (`copilot`, `codex`), when it is there and executable.
    static func installedProgram(_ name: String) -> String? {
        let path = binDirectory.appendingPathComponent(name).path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// The adapter Aere installed, when it is there and executable.
    static func installedClaudeAdapter() -> String? { claudeCopies.current?.program }

    /// `name` on the login PATH (found by `AgentDetector`), else Aere's own copy.
    static func programPath(_ name: String, _ detection: AgentDetection) -> String? {
        detection.program(name)?.path ?? installedProgram(name)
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

    /// The usual folders, when the login shell's PATH couldn't be read.
    static func searchPath(_ loginPath: String?) -> String {
        loginPath ?? "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    }

    /// The PATH for a program Aere installed: Aere's Node first (when it has one), so `#!/usr/bin/env node` finds a Node
    /// new enough even when the user's is old, then Aere's programs, then the user's own PATH.
    static func pathForAereProgram(loginPath: String?) -> String {
        var parts: [String] = []
        if let node = AgentNodeRuntime.installedBin() { parts.append(node) }
        parts.append(binDirectory.path)
        parts.append(searchPath(loginPath))
        return parts.joined(separator: ":")
    }

    /// Whether `path` is a program Aere installed (it then runs with `pathForAereProgram`).
    static func isAereProgram(_ path: String) -> Bool {
        let rootPath = root.standardizedFileURL.path
        return URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(rootPath + "/")
    }

    /// Installs `kind`'s package into `root` (and Node.js first, when the Mac has no Node 22+), returns the program's path.
    /// `loginPath` is the user's login-shell PATH (nil: the usual folders). Throws a `LocalizedError` with a sentence for
    /// people. `progress` gets plain one-line updates ("Downloading Node.js… 40%", "Installing Codex…").
    /// Antigravity and OpenCode aren't installed with npm: their official builds are downloaded instead
    /// (`AgentAntigravityRuntime`, `AgentOpenCodeRuntime`).
    static func install(_ kind: AgentPaneAgentKind, loginPath: String?, timeout: TimeInterval = 600,
                        progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        if kind == .antigravity { return try await AgentAntigravityRuntime.install(progress: progress) }
        if kind == .opencode { return try await AgentOpenCodeRuntime.install(progress: progress) }
        guard let package = packages[kind] else { throw Failure.installFailed("Aere doesn't know how to install this agent.") }
        let home = NSHomeDirectory()
        let search = searchPath(loginPath)
        var env: [String: String] = ["HOME": home, "PATH": search, "TERM": "dumb"]
        let process = ProcessInfo.processInfo.environment
        for key in ["USER", "LOGNAME", "LANG", "TMPDIR", "SHELL"] { if let value = process[key] { env[key] = value } }

        progress("Getting \(package.displayName) ready…")
        let node = try await AgentNodeRuntime.ensure(searchPath: search, environment: env, progress: progress)
        let npm = (node.bin as NSString).appendingPathComponent("npm")
        guard FileManager.default.isExecutableFile(atPath: npm) else { throw Failure.noNode }
        // The system folders always come last, so npm finds `sh`, `mkdir` and friends even when the login PATH is odd.
        let system = ["/usr/bin", "/bin"].filter { !search.split(separator: ":").map(String.init).contains($0) }
        env["PATH"] = ([node.bin, search] + system).joined(separator: ":")
        // npm's cache stays in Aere's folder too, never ~/.npm.
        env["npm_config_cache"] = root.appendingPathComponent(".npm-cache", isDirectory: true).path
        env["npm_config_update_notifier"] = "false"

        let folder = root
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Failure.installFailed("Aere couldn't make its folder for agent add-ons.")
        }
        progress("Installing \(package.displayName)… this can take a minute.")
        if kind == .claude {
            let path = try await installClaude(npm: npm, environment: env, timeout: timeout)
            progress("\(package.displayName) is set up.")
            return path
        }
        let result = await AgentDetector.run(npm, ["install", "--prefix", folder.path, "--ignore-scripts", "--no-audit", "--no-fund",
                                                   "--loglevel=error", "--before=\(packagesReviewed)", "\(package.name)@\(package.version)"],
                                             environment: env, timeout: timeout, keepsTail: true, includeErrors: true)
        try check(result)
        guard let path = installedProgram(package.program) else {
            throw Failure.installFailed("npm finished, but \(package.displayName) wasn't where it should be.")
        }
        progress("\(package.displayName) is set up.")
        return path
    }

    private static func check(_ npm: AgentDetector.RunResult) throws {
        if let launchError = npm.launchError { throw Failure.installFailed("npm couldn't start (\(launchError)).") }
        if npm.timedOut { throw Failure.installFailed("npm took too long. Check your connection and try again.") }
        guard npm.status == 0 else { throw Failure.installFailed(summarize(npm.output)) }
    }

    /// Claude Code's adapter goes beside the copy that is there, which chats may be running, and takes over once it has answered.
    private static func installClaude(npm: String, environment: [String: String], timeout: TimeInterval) async throws -> String {
        let copies = claudeCopies
        guard let staging = try? copies.staging() else { throw Failure.installFailed("Aere couldn't make its folder for agent add-ons.") }
        defer { try? FileManager.default.removeItem(at: staging) }
        try check(await AgentDetector.run(npm, AgentAdapterCopies.npmArguments(into: staging), environment: environment, timeout: timeout,
                                          keepsTail: true, includeErrors: true))
        guard let new = AgentAdapterCopies.program(inStaging: staging),
              await AgentDetector.run(new, AgentAdapterCopies.checkArguments, environment: environment, timeout: 60).status == 0,
              let path = try? copies.keep(staging) else {
            throw Failure.installFailed("Claude Code arrived, but it didn't start. Try again.")
        }
        return path
    }
}
