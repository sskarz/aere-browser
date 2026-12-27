//
//  AgentUpdater.swift
//  Aere Browser
//
//  (2026-12-19) "Update" for every agent. Sanskar's ask: the update that Antigravity's usage meter offers (agy before
//  1.5.31 has no `/usage`, so no plan limits) should exist for every harness.
//
//  Owner's rules: Aere never changes how a harness behaves and never hand-rolls an install of the person's own copy. So
//  the person's own program updates itself with its OWN updater, the same as typing it in Terminal:
//
//      Claude Code `claude update` · Codex `codex update` · Antigravity `agy update` · OpenCode `opencode upgrade`
//      GitHub Copilot `copilot update`
//
//  (each harness's documented command, checked 2026-12-19; each finds out itself how it was installed: native, npm or
//  Homebrew). A copy Aere installed itself (in Aere's own Agent Adapters folder) is installed again instead: the build
//  Aere pins and checks (npm versions, Google's and OpenCode's archives with their SHA-256), which moves with Aere's own
//  updates. Nothing outside those two routes changes, and no sudo.
//

import Foundation

nonisolated enum AgentUpdater {
    /// The harness's own update command, after its program.
    static func ownCommand(_ kind: AgentPaneAgentKind) -> [String] {
        switch kind {
        case .opencode: ["upgrade"]
        case .claude, .codex, .antigravity, .copilot: ["update"]
        }
    }

    enum Failure: LocalizedError, Equatable {
        case notFound(String)
        case alreadyUpdating(String)
        case stopped(name: String, why: String)
        /// The updater did its part, but what it installed doesn't start.
        case doesNotStart(name: String, why: String)

        var errorDescription: String? {
            switch self {
            case .notFound(let name): "Aere couldn't find \(name) on this Mac."
            case .alreadyUpdating(let name): "\(name) is already updating."
            case .stopped(let name, let why): "\(name)'s updater stopped: \(why)"
            case .doesNotStart(_, let why): "The new version doesn't start: \(why). Open chats stay on the one before."
            }
        }
    }

    /// The program's last line worth showing ("Claude Code is up to date (2.1.345)"), at most 200 characters.
    static func lastLine(_ output: String) -> String? {
        // Box-drawing frames around a line ("└  Done", OpenCode's) go too.
        let frame = CharacterSet(charactersIn: "\u{2500}"..."\u{257F}").union(.whitespaces)
        let lines = output.split(whereSeparator: \.isNewline).map { AgentDetector.sanitized($0).trimmingCharacters(in: frame) }
        return lines.last { !$0.isEmpty }.map { String($0.prefix(200)) }
    }

    /// What people read after the agent's own updater ended well. Its own words are for a terminal ("Please restart agy"), so they show
    /// only when it changed nothing and doesn't say that nothing was to be done: then it says what is ("Installed with Homebrew: run …").
    static func outcome(_ output: String, name: String, hasChanged: Bool) -> String {
        let done = "\(name) is up to date."
        guard !hasChanged, let line = lastLine(output),
              line.range(of: #"up[ -]to[ -]date|success|already|^done\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return done }
        return line
    }

    /// What a fresh copy of Aere's own says.
    static func reinstalledLine(_ kind: AgentPaneAgentKind, name: String) -> String {
        let version = switch kind {
        case .antigravity: AgentAntigravityRuntime.version
        case .opencode: AgentOpenCodeRuntime.version
        default: AgentAdapterInstaller.packages[kind]?.version ?? ""
        }
        // Claude Code's chats run its chat adapter, which is what Aere keeps a copy of.
        let what = kind == .claude ? "\(name)'s chat adapter" : name
        return version.isEmpty ? "\(what) is up to date." : "\(what) is up to date (\(version), the newest Aere has checked)."
    }

    /// Aere installed a copy of `kind` in its own folder (the program its chats run when the person has none).
    static func hasAereCopy(_ kind: AgentPaneAgentKind) -> Bool {
        switch kind {
        case .antigravity: AgentAntigravityRuntime.installedProgram() != nil
        case .opencode: AgentOpenCodeRuntime.installedProgram() != nil
        case .claude: AgentAdapterInstaller.installedClaudeAdapter() != nil
        case .codex, .copilot: AgentAdapterInstaller.packages[kind].flatMap { AgentAdapterInstaller.installedProgram($0.program) } != nil
        }
    }

    /// Updates `kind`'s program (`program`, the person's own as Terminal finds it; nil: none) and returns one line for
    /// people. With no program of the person's own, Aere's own copy is installed again.
    /// `reinstall`: installs Aere's copy again (the app passes the launcher's setup); nil: `AgentAdapterInstaller` directly.
    static func update(_ kind: AgentPaneAgentKind, name: String, program: AgentToolsProgram?, loginPath: String?,
                       reinstall: (@Sendable () async throws -> Void)? = nil,
                       progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        guard let program, !AgentAdapterInstaller.isAereProgram(program.executable.path) else {
            guard program != nil || hasAereCopy(kind) else { throw Failure.notFound(name) }
            // Aere's own copy: installed again at the build Aere pins (Antigravity and OpenCode from their archives),
            // through the launcher's setup when there is one, so it joins a setup already running for this agent.
            if let reinstall {
                try await reinstall()
            } else {
                _ = try await AgentAdapterInstaller.install(kind, loginPath: loginPath, progress: progress)
            }
            return reinstalledLine(kind, name: name)
        }
        progress("Updating \(name)…")
        let before = AgentProgramStamp([program.executable.path])
        let result = await AgentDetector.run(program.executable.path, program.prefix + ownCommand(kind), environment: program.environment,
                                             timeout: 300, keepsTail: true, includeErrors: true)
        guard result.status == 0 else {
            let why = result.timedOut ? "it took too long."
                : result.launchError.map { "it couldn't start (\($0))." } ?? lastLine(result.output) ?? "it didn't say why."
            throw Failure.stopped(name: name, why: why)
        }
        return outcome(result.output, name: name, hasChanged: AgentProgramStamp([program.executable.path]) != before)
    }
}

/// The app's side of an update: one at a time per agent, whichever screen started it (Settings' row menu, the usage
/// meter's "Update Antigravity"), and the agents looked for again afterwards so the next chat starts the new version, and
/// the open ones go on with it (`AgentNewVersions`).
@MainActor
enum AgentUpdates {
    /// Agents being updated now.
    private(set) static var running: Set<AgentPaneAgentKind> = []

    /// Updates `kind` and waits for it; throws `alreadyUpdating` when an update of it is running.
    static func run(_ kind: AgentPaneAgentKind, name: String, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        guard begin(kind) else { throw AgentUpdater.Failure.alreadyUpdating(name) }
        return try await perform(kind, name: name, progress: progress)
    }

    /// (2026-12-20) Starts updating `kind` without waiting: it counts as running at once (before the update's Task
    /// starts, so a menu reopened meanwhile no longer offers it), and the returned Task clears that however it ends. Nil
    /// when it is already updating.
    static func start(_ kind: AgentPaneAgentKind, name: String, progress: @escaping @Sendable (String) -> Void = { _ in }) -> Task<String, any Error>? {
        guard begin(kind) else { return nil }
        return Task { @MainActor in try await perform(kind, name: name, progress: progress) }
    }

    /// (Tests; app code calls `run` or `start`, which pair it with the update and `end`.) Marks `kind` as updating;
    /// false when it already is. A `true` not followed by `perform` would leave it "Updating…" for good.
    static func begin(_ kind: AgentPaneAgentKind) -> Bool {
        running.insert(kind).inserted
    }

    /// (Tests; `perform` does this when the update ends.) `kind` no longer counts as updating.
    static func end(_ kind: AgentPaneAgentKind) {
        running.remove(kind)
    }

    /// The update itself, after `begin(kind)` returned true; ends it however it goes.
    private static func perform(_ kind: AgentPaneAgentKind, name: String, progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        defer { end(kind) }
        let program = await AgentToolsServices.program(for: kind)
        // Aere's own copy goes through the launcher's setup: one install per agent (a setup already running is joined)
        // and the login PATH it found.
        let reinstall: @Sendable () async throws -> Void = { @MainActor in
            if let launcher = AgentPaneServices.launcher { try await launcher.setUp(kind, progress: { progress($0) }) }
            else { _ = try await AgentAdapterInstaller.install(kind, loginPath: nil, progress: progress) }
        }
        let line = try await AgentUpdater.update(kind, name: name, program: program, loginPath: nil, reinstall: reinstall, progress: progress)
        AgentPaneServices.launcher?.forgetDetection()
        // Found again before anybody hears of it: until then no chat can start.
        _ = await AgentPaneServices.launcher?.choices()
        if kind == .claude {
            AgentPaneLauncher.shared.forgetOwnClaudeCode()
            await AgentPaneLauncher.shared.ownClaudeCode()
        }
        try await AgentNewVersions.arrived(kind, name: name)
        return line
    }
}
