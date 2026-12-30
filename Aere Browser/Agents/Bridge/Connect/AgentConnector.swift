//
//  AgentConnector.swift
//  Aere Browser
//
//  (M18 Phase 3, connect-setup) The one-click setup behind Settings ▸ Agents ▸ Connect (`AgentConnecting`). It adds
//  `aere mcp` to Claude Code (through its own `claude mcp add`), Codex (`~/.codex/config.toml`), Gemini CLI (no longer listed)
//  (`~/.gemini/settings.json`) and Antigravity (`~/.gemini/config/mcp_config.json`), after a preview, keeping everything
//  else in those files byte for byte. (Agents redesign PR 1) Cursor (`~/.cursor/mcp.json`) is no longer a target; an
//  entry Aere wrote there before is left alone.
//
//  (#1660) Every entry has the agent's own key: `env.AERE_CLIENT_TOKEN` (JSON / TOML, or `claude mcp add -e`), a new
//  one at each apply (`AgentClientTokens.newToken`), registered with Aere (hash only) after the file was written; the
//  skill's command-line wrapper (`<skills folder>/aere/aere`, 0700) has a key of its own. A file that runs the
//  helper without a key Aere knows isn't "connected" (the user connects again to get one).
//
//  (2026-12-24) No key is written into an agent's settings or a wrapper any more: they say "file:<path>" and the key is in
//  that file (`keyFile(for:via:)`, `AgentKeyFile`). An older entry that holds its key itself still works and counts as
//  connected; at launch only its key is replaced (`renewKey(for:)`, `AgentConnectRepair`).
//
//  HOME is always a parameter (see `docs/features/m18-agent-bridge.md`, "One-click setup"): only `makeDefault()` picks
//  one, and under the XCTest host / `--ui-testing` it picks a folder inside the test's storage, never the real home.
//  Nothing runs until a method is called (no observers, no timers).
//

import AereAgentKit
import Foundation
import os

// MARK: - Environment

nonisolated struct AgentClaudeRunResult: Sendable {
    var status: Int32
    var output: String
}

/// What the connector may do outside files: find and run `claude`. Injected so tests use a fake script.
nonisolated struct AgentConnectEnvironment: Sendable {
    /// The `claude` program for this home, if any.
    var claudeExecutable: @Sendable (_ home: URL) -> URL?
    /// Runs `executable arguments` (never through a shell) with HOME = `home`, 20 s timeout. nil = nothing can run.
    var claudeRunner: (@Sendable (_ executable: URL, _ arguments: [String], _ home: URL) throws -> AgentClaudeRunResult)?

    /// No Claude CLI at all (the test host's default).
    static let none = AgentConnectEnvironment(claudeExecutable: { _ in nil }, claudeRunner: nil)

    static let live = AgentConnectEnvironment(
        claudeExecutable: { home in
            let fm = FileManager.default
            var candidates = [home.appendingPathComponent(".claude/local/claude").path,
                              home.appendingPathComponent(".local/bin/claude").path,
                              home.appendingPathComponent(".npm-global/bin/claude").path,
                              home.appendingPathComponent(".bun/bin/claude").path,
                              "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
                candidates.append(String(dir) + "/claude")
            }
            return candidates.first(where: { fm.isExecutableFile(atPath: $0) }).map { URL(fileURLWithPath: $0) }
        },
        claudeRunner: { executable, arguments, home in
            try runProcess(executable, arguments, home: home, timeout: 20)
        })

    /// Runs a program (never through a shell) with a minimal environment. The output is drained while it runs (a full
    /// pipe would stall the program) and only the first 64 KB are kept; a program that outlives `timeout` is
    /// terminated, then killed.
    static func runProcess(_ executable: URL, _ arguments: [String], home: URL, timeout: TimeInterval) throws -> AgentClaudeRunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = [
            "HOME": home.path,
            "PATH": [executable.deletingLastPathComponent().path, home.appendingPathComponent(".local/bin").path,
                     "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":"),
        ]
        process.currentDirectoryURL = home
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        let collected = OSAllocatedUnfairLock(initialState: Data())
        let drained = DispatchSemaphore(value: 0)
        do {
            try process.run()
        } catch {
            throw AgentError(code: .unsupported, message: "Claude Code's `claude` command couldn't be started (\(error.localizedDescription)).",
                             nextStep: "Run it yourself from Terminal and try again.")
        }
        let reader = pipe.fileHandleForReading
        DispatchQueue.global().async {
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                collected.withLock { if $0.count < 65_536 { $0.append(chunk.prefix(65_536 - $0.count)) } }
            }
            drained.signal()
        }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 2)
            }
        }
        // A grandchild may keep the pipe open; don't wait for it for long.
        _ = drained.wait(timeout: .now() + 1)
        if timedOut {
            throw AgentError(code: .timeout, message: "Claude Code's `claude` command didn't finish in \(Int(timeout)) seconds.",
                             nextStep: "Run it yourself from Terminal and try again.")
        }
        return AgentClaudeRunResult(status: process.terminationStatus,
                                    output: String(decoding: collected.withLock { $0 }, as: UTF8.self))
    }
}

// MARK: - Connector

@MainActor
final class AgentConnector: AgentConnecting {
    private let homeProvider: @MainActor () -> URL
    let helperPath: String
    let environment: AgentConnectEnvironment
    /// What each target's file looked like at its last preview (a fingerprint), so `apply` can refuse a changed file.
    private var previewFingerprints: [AgentConnectTarget: String] = [:]
    /// The apply running for each target. Two presses of Connect for one target must not interleave: each makes its
    /// own key, and the key store keeps one per target, so the file could end up with the key that was replaced
    /// (the agent then shows as not connected and meets the consent card). Found by the parallel unit tier.
    private var applying: [AgentConnectTarget: Task<Void, Error>] = [:]
    /// (Review, 2026-12-14) The same for skills: two overlapping installs could leave the wrapper with one key and the
    /// store with the other (the launch repair is one more caller).
    private var installingSkill: [AgentConnectTarget: Task<String?, Error>] = [:]
    /// (2026-12-14) Refuse to write any agent's settings while `helperPath` sits somewhere that goes away (a /tmp build,
    /// Xcode's build products): the agent would lose Aere once that copy is deleted. On for real launches
    /// (`makeDefault`); tests that write into a temp home turn it on only where they check it.
    var refusesTemporaryHelper = false

    init(home: URL, helperPath: String, environment: AgentConnectEnvironment) {
        self.homeProvider = { home }
        self.helperPath = helperPath
        self.environment = environment
    }

    init(homeProvider: @escaping @MainActor () -> URL, helperPath: String, environment: AgentConnectEnvironment) {
        self.homeProvider = homeProvider
        self.helperPath = helperPath
        self.environment = environment
    }

    /// Real launches: the user's home and the real `claude`. Under the XCTest host / `--ui-testing`: a folder inside the
    /// session's storage, and no Claude CLI.
    static func makeDefault() -> AgentConnector {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/aere").path
        let underTest = AereBuildIdentity.isTestProcess
        if underTest {
            return AgentConnector(homeProvider: {
                AereAppController.shared.launchOptions.isolatedStorageRoot.appendingPathComponent("agent-home", isDirectory: true)
            }, helperPath: helper, environment: .none)
        }
        let connector = AgentConnector(homeProvider: { FileManager.default.homeDirectoryForCurrentUser }, helperPath: helper,
                                       environment: .live)
        connector.refusesTemporaryHelper = true
        return connector
    }

    /// Throws when this copy may not write an agent's settings (see `refusesTemporaryHelper`).
    private func checkLastingHelper() throws {
        guard refusesTemporaryHelper, AgentConnectPlacement.isTemporary(helperPath) else { return }
        throw AgentError(code: .unsupported, message: AgentConnectPolicy.temporaryCopyMessage,
                         nextStep: AgentConnectPolicy.temporaryCopyNextStep)
    }

    var home: URL { homeProvider() }

    // MARK: AgentConnecting

    /// What an older entry's key reads as where the entry is shown.
    nonisolated static let keyPlaceholder = "(private key)"

    /// Where the key of `target`'s MCP entry (`via` "mcp") or skill wrapper ("cli") is kept: beside this copy of Aere's
    /// agent socket, in the home folder the settings are in.
    func keyFile(for target: AgentConnectTarget, via: String) -> URL { Self.keyFile(for: target, via: via, home: home) }

    nonisolated static func keyFile(for target: AgentConnectTarget, via: String, home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(AereBuildIdentity.current.storageFolderName, isDirectory: true)
            .appendingPathComponent(AgentSocketPath.folderName, isDirectory: true)
            .appendingPathComponent("keys", isDirectory: true)
            .appendingPathComponent("\(target.rawValue)-\(via)", isDirectory: false)
    }

    /// Puts `token` in `file` for `change`, which makes an agent's settings point at it. When that fails, the file is as it was.
    private func keeping<T>(_ token: String, in file: URL, while change: () async throws -> T) async throws -> T {
        let before = try AgentConnectFiles.read(file)
        // (Review) Only a plain file nobody else can read counts as a key's (`AgentKeyFile`).
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil { try FileManager.default.removeItem(at: file) }
        chmod(file.path, 0o600)
        try AgentConnectFiles.write(Data((token + "\n").utf8), to: file, home: home, backup: false)
        do {
            return try await change()
        } catch {
            if let before {
                _ = try? AgentConnectFiles.write(before, to: file, home: home, backup: false)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
            throw error
        }
    }

    /// The live MCP keys of every target (client ids), read on the main actor for the checks that run off it.
    private func knownKeys() -> [AgentConnectTarget: Set<String>] {
        // Gemini CLI isn't listed any more, but a file Aere connected for it still holds one of Aere's keys.
        Dictionary(uniqueKeysWithValues: (AgentConnectTarget.allCases + [.geminiCLI]).map {
            ($0, AgentClientTokens.shared.keyIDs(target: $0.rawValue, via: "mcp"))
        })
    }

    func targets() async -> [AgentConnectTargetStatus] {
        let home = self.home
        let helper = helperPath
        let entries = AgentClientTokens.shared.entries
        let owned = Dictionary(uniqueKeysWithValues: AgentConnectTarget.allCases.map { target in
            (target, Set(entries.filter { $0.target == target.rawValue }.map(\.keyID)))
        })
        let others = Dictionary(uniqueKeysWithValues: AgentConnectTarget.allCases.map { target in
            (target, Set(entries.filter { $0.target != target.rawValue }.map(\.keyID)))
        })
        return await Self.statuses(home: home, helper: helper, known: knownKeys(), owned: owned, others: others)
    }

    func preview(_ target: AgentConnectTarget) async throws -> AgentConnectPreview {
        let home = self.home
        let known = knownKeys()[target] ?? []
        if target == .claudeCode {
            let state = await Self.claudeState(home: home, helper: helperPath, known: known)
            let executable = environment.claudeExecutable(home)?.path ?? "claude"
            let command = Self.claudeAddCommand(executable: executable, helper: helperPath,
                                                token: AgentKeyFile.value(for: keyFile(for: target, via: "mcp")))
            var lines: [String] = []
            if let old = state.existing, !state.connected {
                lines.append("- existing \"aere\" entry: \(old)")
            }
            lines.append("+ " + command.map(Self.shellQuoted).joined(separator: " "))
            return AgentConnectPreview(target: target, filePath: nil, command: command,
                                       changeText: state.connected
                                           ? "Already connected: Claude Code runs \(helperPath) mcp. Nothing to change."
                                           : lines.joined(separator: "\n"),
                                       isAlreadyConnected: state.connected)
        }
        let plan = try await Self.plan(target: target, home: home, helper: helperPath,
                                       token: AgentKeyFile.value(for: keyFile(for: target, via: "mcp")), known: known)
        previewFingerprints[target] = plan.fingerprint
        return AgentConnectPreview(target: target, filePath: plan.file.path, command: nil, changeText: plan.changeText,
                                   isAlreadyConnected: plan.connected)
    }

    func apply(_ preview: AgentConnectPreview) async throws {
        try checkLastingHelper()
        let target = preview.target
        // A press while this target's apply runs waits for it, then is the "second press" below (a quiet no-op
        // when the file already says so); a first press that failed doesn't stop the next one.
        // Chained, not polled: awaiting a task that already finished doesn't suspend, so a loop could spin forever.
        let previous = applying[target]
        let task = Task {
            _ = try? await previous?.value
            try await self.applyNow(preview)
        }
        applying[target] = task
        defer { if applying[target] == task { applying[target] = nil } }
        try await task.value
    }

    private func applyNow(_ preview: AgentConnectPreview) async throws {
        let home = self.home
        let target = preview.target
        if target == .claudeCode {
            try await applyClaude(home: home)
            return
        }
        let expected = Self.file(for: target, home: home)
        guard preview.filePath == expected?.path else {
            throw AgentError(code: .invalidArguments, message: "That preview doesn't match \(target.displayName)'s config file.",
                             nextStep: "Preview again, then confirm.")
        }
        let known = knownKeys()[target] ?? []
        let keyFile = keyFile(for: target, via: "mcp")
        let reference = AgentKeyFile.value(for: keyFile)
        guard let saved = previewFingerprints[target] else {
            // A second press after a successful apply: nothing to do when the file already says so.
            if let again = try? await Self.plan(target: target, home: home, helper: helperPath, token: reference, known: known),
               again.connected { return }
            throw AgentError(code: .invalidArguments, message: "There's no preview of \(target.displayName)'s file to confirm.",
                             nextStep: "Preview again, then confirm.")
        }
        let plan = try await Self.plan(target: target, home: home, helper: helperPath, token: reference, known: known)
        guard plan.fingerprint == saved else {
            throw AgentError(code: .invalidArguments,
                             message: "\(plan.file.lastPathComponent) changed since the preview, so Aere didn't write to it.",
                             nextStep: "Preview again, then confirm.")
        }
        if !plan.connected, let data = plan.newData {
            let token = AgentClientTokens.newToken()
            try await keeping(token, in: keyFile) {
                try await Self.write(data, to: plan.file, home: home, expecting: plan.oldData)
            }
            AgentClientTokens.shared.register(token: token, name: target.displayName, target: target.rawValue, via: "mcp", file: keyFile)
            await retire(replacedToken: plan.oldToken, newToken: token, target: target, file: plan.file)
        }
        previewFingerprints[target] = nil
    }

    /// (Nightly 2026-12-15, SEC-B4) The key of the entry just replaced (a repair at launch, or Connect again) stops
    /// working and doesn't stay readable in the file's `.aere-backup`. `register` already drops this target's previous
    /// key; this also covers a key the store has under this target by another way in, and the backup copy.
    private func retire(replacedToken: String?, newToken: String, target: AgentConnectTarget, file: URL?) async {
        guard let old = AgentClientTokens.validated(replacedToken), old != newToken else { return }
        if let entry = AgentClientTokens.shared.entry(forToken: old), entry.target == target.rawValue, entry.via == "mcp" {
            AgentClientTokens.shared.revoke(clientID: entry.clientID)
        }
        if let file { await Self.scrubBackup(of: file, token: old) }
    }

    @concurrent
    private nonisolated static func scrubBackup(of file: URL, token: String) async {
        AgentConnectFiles.scrubBackup(of: file, removing: [token], placeholder: replacedKeyPlaceholder)
    }

    /// What a replaced key reads as in a backup copy.
    nonisolated static let replacedKeyPlaceholder = "(old key removed by Aere)"

    /// The skills folder of `target` (relative to home), or nil when it has none.
    nonisolated static func skillFolder(for target: AgentConnectTarget) -> String? {
        switch target {
        case .claudeCode: ".claude/skills/aere"
        case .codex: ".agents/skills/aere"
        // Antigravity's CLI and app both read skills from ~/.gemini/skills (the folder Gemini CLI used).
        case .geminiCLI, .antigravity: ".gemini/skills/aere"
        }
    }

    func hasSkill(for target: AgentConnectTarget) async -> Bool {
        guard let relative = Self.skillFolder(for: target) else { return false }
        let folder = home.appendingPathComponent(relative, isDirectory: true)
        guard AgentConnectFiles.exists(folder.appendingPathComponent("SKILL.md")),
              AgentConnectFiles.exists(folder.appendingPathComponent("aere")) else { return false }
        // A shared folder (~/.gemini/skills/aere, Gemini CLI then Antigravity) counts only when its key is this agent's,
        // so Antigravity never runs under a Gemini CLI key left there.
        guard let owner = Self.wrapperEntry(folder) else { return true }
        return owner.target == target.rawValue
    }

    /// The registered key in the `aere` wrapper of a skill folder, or nil (no wrapper, or a key Aere doesn't know).
    static func wrapperEntry(_ folder: URL) -> AgentClientTokens.Entry? {
        AgentClientTokens.shared.entry(inSettings: wrapperToken(folder))
    }

    /// What the wrapper says: "file:<path>", or an older one's key.
    nonisolated static func wrapperToken(_ folder: URL) -> String? {
        guard let data = try? AgentConnectFiles.read(folder.appendingPathComponent("aere")),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return AgentConnectSkill.token(inWrapper: text)
    }

    func installSkill(for target: AgentConnectTarget) async throws -> String {
        try await changingSkill(of: target) { try await self.installSkillNow(for: target) } ?? ""
    }

    /// The same without a press (Aere's own update of the skill): the command stays the same agent, with its "Always".
    func updateSkill(for target: AgentConnectTarget) async throws {
        _ = try await changingSkill(of: target) { try await self.installSkillNow(for: target, isUpdate: true) }
    }

    /// `renewKey(for:)` for the key of the `aere` command beside the skill. The skill's text stays as it is.
    func renewSkillKey(for target: AgentConnectTarget) async throws -> Bool {
        try await changingSkill(of: target) { try await self.renewSkillKeyNow(for: target) } != nil
    }

    private func changingSkill(of target: AgentConnectTarget, _ change: @escaping () async throws -> String?) async throws -> String? {
        try checkLastingHelper()
        let previous = installingSkill[target]
        let task = Task {
            _ = try? await previous?.value
            return try await change()
        }
        installingSkill[target] = task
        defer { if installingSkill[target] == task { installingSkill[target] = nil } }
        return try await task.value
    }

    private func installSkillNow(for target: AgentConnectTarget, isUpdate: Bool = false) async throws -> String {
        // (Review) Disconnected while this waited its turn, or before it was asked: nothing is put back.
        guard !AgentConnectFlow.disconnected.contains(target) else { throw AgentConnectFlow.isDisconnected(target) }
        let home = self.home
        guard let relative = Self.skillFolder(for: target) else {
            throw AgentError(code: .unsupported, message: "\(target.displayName) has no skills folder Aere can use.",
                             nextStep: "Connect Aere to it instead; its tools work without a skill.")
        }
        // The command line's own key lives in a wrapper next to the skill (#1662): every `aere` call through it is this
        // agent's session; the helper itself (no key) would ask every time.
        let folder = home.appendingPathComponent(relative, isDirectory: true)
        let wrapper = folder.appendingPathComponent("aere").path
        // Another agent's key in a shared folder (Gemini CLI's, before Antigravity took ~/.gemini/skills) is dropped
        // once the new wrapper replaces it, not left registered and unused.
        let owner = Self.wrapperEntry(folder)
        let previous = owner?.target == target.rawValue ? nil : owner
        let token = AgentClientTokens.newToken()
        let keyFile = keyFile(for: target, via: "cli")
        let text = AgentConnectSkill.text(commandPath: wrapper)
        let command = AgentConnectSkill.wrapper(helperPath: helperPath, token: AgentKeyFile.value(for: keyFile))
        let path = try await keeping(token, in: keyFile) {
            try await Self.writeSkill(text, wrapper: command, folder: folder, home: home)
        }
        let name = "\(target.displayName) (aere command line)"
        if isUpdate, owner?.target == target.rawValue {
            AgentClientTokens.shared.renew(with: token, name: name, target: target.rawValue, via: "cli", file: keyFile)
        } else {
            AgentClientTokens.shared.register(token: token, name: name, target: target.rawValue, via: "cli", file: keyFile)
        }
        if let previous { AgentClientTokens.shared.revoke(clientID: previous.clientID) }
        return path
    }

    // MARK: A new key

    /// (2026-12-24) Gives a connected agent another key and changes nothing else: an older entry that holds its key itself, or
    /// one whose key file is gone. False when there is nothing to do.
    func renewKey(for target: AgentConnectTarget) async throws -> Bool {
        try checkLastingHelper()
        let previous = applying[target]
        let renewed = OSAllocatedUnfairLock(initialState: false)
        let task = Task {
            _ = try? await previous?.value
            let done = try await self.renewKeyNow(for: target)
            renewed.withLock { $0 = done }
        }
        applying[target] = task
        defer { if applying[target] == task { applying[target] = nil } }
        try await task.value
        return renewed.withLock { $0 }
    }

    private func renewKeyNow(for target: AgentConnectTarget) async throws -> Bool {
        guard !AgentConnectFlow.disconnected.contains(target) else { throw AgentConnectFlow.isDisconnected(target) }
        let home = self.home, helper = helperPath
        let keyFile = keyFile(for: target, via: "mcp")
        let reference = AgentKeyFile.value(for: keyFile)
        let entry = await Self.entry(target, home: home)
        if target == .claudeCode, entry != nil { Self.claudeLostItsEntry = false }
        let isLost = target == .claudeCode && Self.claudeLostItsEntry
        guard isLost || entry?.command == helper else { return false }
        let isKnown = AgentClientTokens.shared.entry(inSettings: entry?.token) != nil
        let token = AgentClientTokens.newToken()
        if entry?.token == reference {
            if isKnown { return false }
            try await keeping(token, in: keyFile) {}
        } else if target == .claudeCode {
            guard isLost || Self.mayReplaceKey(entry?.token, isKnown: isKnown, of: target, via: "mcp") else { return false }
            guard entry?.isAsAereWroteIt != false else {
                throw AgentError(code: .invalidArguments, message: "Its aere entry was changed since Aere wrote it, so Aere left it alone.")
            }
            try await keeping(token, in: keyFile) { try await addToClaude(token: token, keyFile: keyFile, home: home, replacing: entry != nil) }
        } else {
            guard Self.mayReplaceKey(entry?.token, isKnown: isKnown, of: target, via: "mcp"), let old = entry?.token,
                  let file = Self.file(for: target, home: home) else { return false }
            try await keeping(token, in: keyFile) {
                try await Self.replaceKey(old, with: reference, in: file, of: target, home: home)
            }
            if AgentKeyFile.path(in: old) == nil { await Self.scrubBackup(of: file, token: old) }
        }
        AgentClientTokens.shared.renew(with: token, name: target.displayName, target: target.rawValue, via: "mcp", file: keyFile)
        return true
    }

    /// A key Aere knows that stands in the settings itself, or the place of a key file in another home folder (the person moved
    /// to a new Mac or account): the two values Aere replaces.
    nonisolated static func mayReplaceKey(_ value: String?, isKnown: Bool, of target: AgentConnectTarget, via: String) -> Bool {
        guard let value else { return false }
        if let path = AgentKeyFile.path(in: value) {
            return !isKnown && path.hasSuffix("/\(AgentSocketPath.folderName)/keys/\(target.rawValue)-\(via)")
        }
        return isKnown && AgentClientTokens.validated(value) != nil
    }

    private func renewSkillKeyNow(for target: AgentConnectTarget) async throws -> String? {
        guard !AgentConnectFlow.disconnected.contains(target) else { throw AgentConnectFlow.isDisconnected(target) }
        guard let relative = Self.skillFolder(for: target) else { return nil }
        let folder = home.appendingPathComponent(relative, isDirectory: true)
        let keyFile = keyFile(for: target, via: "cli")
        let reference = AgentKeyFile.value(for: keyFile)
        guard AgentConnectRepair.wrapperCommand(folder) == helperPath, let old = Self.wrapperToken(folder) else { return nil }
        let owner = Self.wrapperEntry(folder)
        let home = self.home, token = AgentClientTokens.newToken()
        if old == reference {
            if owner != nil { return nil }
            try await keeping(token, in: keyFile) {}
        } else {
            guard owner == nil || owner?.target == target.rawValue,
                  Self.mayReplaceKey(old, isKnown: owner != nil, of: target, via: "cli") else { return nil }
            try await keeping(token, in: keyFile) { try await Self.replaceKey(old, with: reference, inWrapperOf: folder, home: home) }
        }
        AgentClientTokens.shared.renew(with: token, name: "\(target.displayName) (aere command line)", target: target.rawValue, via: "cli",
                                       file: keyFile)
        return folder.path
    }

    /// Set while Claude Code's entry is taken out to be added again, and left set when it couldn't be: the next launch adds it.
    static var claudeLostItsEntry: Bool {
        get { AereSettings.shared.defaults.bool(forKey: "aere.agents.claudeLostItsEntry") }
        set {
            if newValue {
                AereSettings.shared.defaults.set(true, forKey: "aere.agents.claudeLostItsEntry")
            } else {
                AereSettings.shared.defaults.removeObject(forKey: "aere.agents.claudeLostItsEntry")
            }
        }
    }

    @concurrent
    private nonisolated static func entry(_ target: AgentConnectTarget, home: URL) async -> AgentConnectRepair.FoundEntry? {
        AgentConnectRepair.entry(target, home: home)
    }

    /// Writes `reference` where `file` has the key `old`; every other byte stays.
    @concurrent
    private nonisolated static func replaceKey(_ old: String, with reference: String, in file: URL, of target: AgentConnectTarget,
                                               home: URL) async throws {
        guard let data = try AgentConnectFiles.read(file) else { throw AgentConnectFiles.changedJustNow(file) }
        var text = String(decoding: data, as: UTF8.self)
        guard Data(text.utf8) == data else { throw refused(file, "it isn't UTF-8 text") }
        let before = AgentConnectRepair.entry(target, in: data)
        if target == .codex {
            for spelled in [AgentConnectTOML.quoted(old), "'\(old)'"] {
                text = text.replacingOccurrences(of: spelled, with: AgentConnectTOML.quoted(reference))
            }
        } else {
            text = text.replacingOccurrences(of: AgentConnectJSON.quoted(old), with: AgentConnectJSON.quoted(reference))
        }
        let new = Data(text.utf8)
        guard let after = AgentConnectRepair.entry(target, in: new), after.token == reference, after.command == before?.command,
              after.args == before?.args, !text.contains(old) else {
            throw refused(file, "its key is written in a way Aere won't guess at")
        }
        // No backup: it would be one more copy of the key.
        try AgentConnectFiles.write(new, to: file, home: home, backup: false, expecting: .bytes(data))
    }

    /// The same for the `aere` command beside a skill. One as Aere wrote it is written again in today's words.
    @concurrent
    private nonisolated static func replaceKey(_ old: String, with reference: String, inWrapperOf folder: URL, home: URL) async throws {
        let script = folder.appendingPathComponent("aere")
        guard let data = try AgentConnectFiles.read(script), let helper = AgentConnectRepair.wrapperCommand(folder) else {
            throw AgentConnectFiles.changedJustNow(script)
        }
        var text = String(decoding: data, as: UTF8.self)
        if AgentSkillVersions.isShippedCommand(text) {
            text = AgentConnectSkill.wrapper(helperPath: helper, token: reference)
        } else {
            text = text.replacingOccurrences(of: AgentConnectSkill.quoted(old), with: AgentConnectSkill.quoted(reference))
        }
        guard AgentConnectSkill.token(inWrapper: text) == reference, !text.contains(old) else {
            throw refused(script, "its key is written in a way Aere won't guess at")
        }
        try AgentConnectFiles.write(Data(text.utf8), to: script, home: home, backup: false, insideHome: true, expecting: .bytes(data))
    }

    // MARK: Disconnect

    /// (Managing things) The way back from Connect. The agent's other settings stay as they are (`AgentConnectRemoval`); its keys
    /// stop working at once, so anything it is doing in Aere ends.
    func disconnect(_ target: AgentConnectTarget) async throws -> String? {
        try checkLastingHelper()
        // After a Connect or a skill that is still being written, never in between.
        let connecting = applying[target], skill = installingSkill[target]
        let problem = OSAllocatedUnfairLock<String?>(initialState: nil)
        let task = Task {
            _ = try? await connecting?.value
            _ = try? await skill?.value
            let said = try await self.disconnectNow(target)
            problem.withLock { $0 = said }
        }
        applying[target] = task
        defer { if applying[target] == task { applying[target] = nil } }
        try await task.value
        return problem.withLock { $0 }
    }

    private func disconnectNow(_ target: AgentConnectTarget) async throws -> String? {
        let home = self.home
        let token: String?
        if await isTheirs(target), await targets().first(where: { $0.target == target })?.hasLeftovers == true {
            // The entry was replaced by one of the person's own: only what is left of Aere's goes.
            token = nil
        } else if target == .claudeCode {
            token = try await Self.removeClaudeEntry(home: home, helper: helperPath, environment: environment)
            Self.claudeLostItsEntry = false
        } else {
            token = try await Self.removeEntry(target, home: home, helper: helperPath)
        }
        previewFingerprints[target] = nil
        // A shared folder may hold another agent's key: that one's skill stays.
        let skills = Self.skills(of: target, home: home).filter { skill in
            skill.name != "aere" || Self.wrapperEntry(skill.folder).map { $0.target == target.rawValue } ?? true
        }
        let note = await Self.removeSkills(skills, home: home)
        for entry in AgentClientTokens.shared.entries where entry.target == target.rawValue {
            AgentClientTokens.shared.revoke(clientID: entry.clientID)
        }
        if let token, let file = Self.file(for: target, home: home) { await Self.scrubBackup(of: file, token: token) }
        return note
    }

    /// Whether the agent's `aere` entry is something else than an Aere app's helper: the person's own.
    private func isTheirs(_ target: AgentConnectTarget) async -> Bool {
        let home = self.home, helper = helperPath
        return await Self.isTheirs(target, home: home, helper: helper)
    }

    @concurrent
    private nonisolated static func isTheirs(_ target: AgentConnectTarget, home: URL, helper: String) async -> Bool {
        let file = target == .claudeCode ? home.appendingPathComponent(".claude.json") : file(for: target, home: home)
        guard let file, let data = try? AgentConnectFiles.read(file) else { return false }
        // (Review) The removal itself says so: an entry without a command (a server at an address) is theirs as well.
        do {
            _ = try removing(target, helper: helper, from: data)
            return false
        } catch let failure as AgentConnectTOML.Failure {
            // Written in a way the removal doesn't take apart, and the file nowhere names an Aere app: nothing in it is Aere's.
            let text = String(decoding: data, as: UTF8.self)
            return failure.reason == AgentConnectRemoval.notOurs
                || failure.reason == AgentConnectRemoval.wontGuess && !text.contains("Helpers/aere") && !text.contains(helper)
        } catch {
            return (error as? AgentConnectJSON.Failure)?.reason == AgentConnectRemoval.notOurs
        }
    }

    /// Every skill Aere puts in this agent's skills folder: browsing (Connect), projects, artifacts, memory and other Macs (a chat in Aere).
    nonisolated static func skills(of target: AgentConnectTarget, home: URL) -> [AgentConnectRemoval.Skill] {
        var found = skillFolder(for: target).map { [("aere", $0)] } ?? []
        if let kind = AereAgent(target: target)?.paneKind {
            found += ProjectSkill.relativeFolder(for: kind).map { [(ProjectSkill.folderName, $0)] } ?? []
            found += [ArtifactSkill.file, ChatMemorySkill.file, OtherMacsSkill.file].compactMap { skill in skill.relativeFolder(for: kind).map { (skill.name, $0) } }
        }
        return found.map { AgentConnectRemoval.Skill(name: $0.0, folder: home.appendingPathComponent($0.1, isDirectory: true)) }
    }

    /// Takes Aere's entry out of a settings file Aere edits itself. Returns the key it held.
    @concurrent
    private nonisolated static func removeEntry(_ target: AgentConnectTarget, home: URL, helper: String) async throws -> String? {
        guard let file = file(for: target, home: home), let data = try AgentConnectFiles.read(file),
              // (Antigravity leaves its file at 0 bytes: nothing in it.)
              !data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) else { return nil }
        let result: (data: Data, token: String?)?
        do {
            result = try removing(target, helper: helper, from: data)
        } catch let failure as AgentConnectTOML.Failure {
            throw refused(file, failure.reason)
        } catch let failure as AgentConnectJSON.Failure {
            throw refused(file, failure.reason)
        } catch let error as AgentError {
            throw error
        } catch {
            throw refused(file, "it isn't valid JSON")
        }
        guard let result else { return nil }
        // (The agent may write its file meanwhile: its change is never lost.)
        let newBackup = try AgentConnectFiles.write(result.data, to: file, home: home, backup: true, expecting: .bytes(data))
        // Read again: an agent that is running may have put its old settings back.
        func isGone() throws -> Bool {
            let now = try AgentConnectFiles.read(file) ?? Data()
            return try now == result.data || removing(target, helper: helper, from: now) == nil
        }
        guard (try? isGone()) == true else {
            throw AgentError(code: .invalidArguments, message: "Aere took its entry out of \(file.path), but something wrote to the file again right away, "
                             + "and the entry may be back.", nextStep: "Quit \(target.displayName) and try again.")
        }
        // The copy made for this edit would be the one thing left behind, with the key in it. An older one is the person's.
        if let newBackup { try? FileManager.default.removeItem(at: newBackup) }
        return result.token
    }

    private nonisolated static func removing(_ target: AgentConnectTarget, helper: String, from data: Data) throws -> (data: Data, token: String?)? {
        if target == .codex { return try AgentConnectTOML.removing(helper: helper, from: data) }
        let scan = try AgentConnectJSON.scan(data)
        _ = try AgentConnectJSON.parse(scan)
        return try AgentConnectJSON.removing(helper: helper, from: scan)
    }

    /// Claude Code keeps its own file: its own `claude mcp remove` takes the entry out, and Aere only reads whether it is gone.
    @concurrent
    private nonisolated static func removeClaudeEntry(home: URL, helper: String, environment: AgentConnectEnvironment) async throws -> String? {
        let file = home.appendingPathComponent(".claude.json")
        func entry() throws -> (command: String?, args: [String]?, raw: String, token: String?)? {
            guard let data = try AgentConnectFiles.read(file) else { return nil }
            do {
                let scan = try AgentConnectJSON.scan(data)
                _ = try AgentConnectJSON.parse(scan)
                return try AgentConnectJSON.existingEntry(in: scan)
            } catch let failure as AgentConnectJSON.Failure {
                throw refused(file, failure.reason)
            } catch {
                throw refused(file, "it isn't valid JSON")
            }
        }
        guard let old = try entry() else { return nil }
        guard AgentConnectRemoval.isOurs(old.command, helper: helper) else { throw refused(file, AgentConnectRemoval.notOurs) }
        guard let executable = environment.claudeExecutable(home), let runner = environment.claudeRunner else {
            throw AgentError(code: .unsupported, message: "Claude Code's `claude` command wasn't found, and only it can change its settings.",
                             nextStep: "Run `claude mcp remove --scope user aere` in Terminal.")
        }
        var problem: String?
        do {
            let removed = try runner(executable, ["mcp", "remove", "--scope", "user", "aere"], home)
            if removed.status != 0 { problem = "`claude mcp remove` failed: \(removed.output.prefix(200))" }
        } catch { problem = (error as? AgentError)?.message ?? error.localizedDescription }
        // Whatever the command said (or if it never finished): the file says whether the entry is gone.
        let left: String?
        do { left = try entry()?.command } catch {
            throw AgentError(code: .pageError, message: "Aere asked Claude Code to remove its entry, but can't read \(file.path) now, "
                             + "so it doesn't know whether the entry is gone.", nextStep: "Run `claude mcp list` in Terminal to see.")
        }
        if AgentConnectRemoval.isOurs(left, helper: helper) {
            throw AgentError(code: .pageError, message: "Claude Code's settings still have Aere's entry. "
                             + (problem ?? "`claude mcp remove` said it was done."),
                             nextStep: "Run `claude mcp remove --scope user aere` in Terminal.")
        }
        return old.token
    }

    /// Returns what the person should know, in whole sentences (nil: all of Aere's own files are gone).
    @concurrent
    private nonisolated static func removeSkills(_ skills: [AgentConnectRemoval.Skill], home: URL) async -> String? {
        var edited: [String] = []
        var problem: String?
        for skill in skills {
            do {
                if try AgentConnectRemoval.remove(skill, home: home) { edited.append(skill.name) }
            } catch {
                problem = problem ?? "One of Aere’s skills is still there: \((error as? AgentError)?.message ?? error.localizedDescription)"
            }
        }
        var notes: [String] = []
        if !edited.isEmpty {
            notes.append("\(edited.count == 1 ? "The skill \(edited[0]) was" : "The skills \(edited.joined(separator: ", ")) were") "
                         + "changed after Aere wrote \(edited.count == 1 ? "it, so it is" : "them, so they are") in the Trash.")
        }
        if let problem { notes.append(problem) }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    // MARK: Claude Code

    private func applyClaude(home: URL) async throws {
        let known = knownKeys()[.claudeCode] ?? []
        let state = await Self.claudeState(home: home, helper: helperPath, known: known)
        if state.connected { return }
        let token = AgentClientTokens.newToken()
        let oldToken = await Self.claudeEntryToken(home: home)
        let keyFile = keyFile(for: .claudeCode, via: "mcp")
        try await keeping(token, in: keyFile) {
            try await addToClaude(token: token, keyFile: keyFile, home: home, replacing: state.existing != nil)
        }
        AgentClientTokens.shared.register(token: token, name: AgentConnectTarget.claudeCode.displayName,
                                          target: AgentConnectTarget.claudeCode.rawValue, via: "mcp", file: keyFile)
        // Claude Code rewrites its own file (no Aere backup of it).
        await retire(replacedToken: oldToken, newToken: token, target: .claudeCode, file: nil)
    }

    /// Has `claude` add Aere with the key in `keyFile`, after taking out the entry there is (`replacing`: it changes none in place).
    private func addToClaude(token: String, keyFile: URL, home: URL, replacing: Bool) async throws {
        guard let executable = environment.claudeExecutable(home), let runner = environment.claudeRunner else {
            throw AgentError(code: .unsupported, message: "Claude Code's `claude` command wasn't found.",
                             nextStep: "Install Claude Code, or add Aere yourself with `claude mcp add`.")
        }
        let wasLost = Self.claudeLostItsEntry
        if replacing { Self.claudeLostItsEntry = true }
        do {
            try await Self.runClaude(executable: executable, runner: runner, home: home, helper: helperPath, token: token, keyFile: keyFile,
                                     replacing: replacing)
            Self.claudeLostItsEntry = false
        } catch {
            let isThere = await Self.entry(.claudeCode, home: home) != nil
            Self.claudeLostItsEntry = !isThere && (replacing || wasLost)
            throw error
        }
    }

    // MARK: Off-main work

    @concurrent
    private nonisolated static func statuses(home: URL, helper: String,
                                             known: [AgentConnectTarget: Set<String>],
                                             owned: [AgentConnectTarget: Set<String>],
                                             others: [AgentConnectTarget: Set<String>]) async -> [AgentConnectTargetStatus] {
        AgentConnectTarget.allCases.map { target in
            let installed: Bool
            let connected: Bool
            switch target {
            case .claudeCode:
                installed = AgentConnectFiles.exists(home.appendingPathComponent(".claude"))
                    || AgentConnectFiles.exists(home.appendingPathComponent(".claude.json"))
                connected = claudeStateSync(home: home, helper: helper, known: known[target] ?? []).connected
            case .codex:
                installed = AgentConnectFiles.exists(home.appendingPathComponent(".codex"))
                connected = fileConnected(target, home: home, helper: helper, known: known[target] ?? [])
            case .geminiCLI:
                installed = AgentConnectFiles.exists(home.appendingPathComponent(".gemini"))
                connected = fileConnected(target, home: home, helper: helper, known: known[target] ?? [])
            case .antigravity:
                // The app (~/.gemini/antigravity), the CLI (~/.gemini/antigravity-cli, `agy` in ~/.local/bin), their
                // shared config, or the copy Aere installed for the Agent pane.
                installed = AgentConnectFiles.exists(home.appendingPathComponent(".gemini/config"))
                    || AgentConnectFiles.exists(home.appendingPathComponent(".gemini/antigravity"))
                    || AgentConnectFiles.exists(home.appendingPathComponent(".gemini/antigravity-cli"))
                    || AgentAntigravityRuntime.knownDirectories(home: home.path).contains { folder in
                        FileManager.default.isExecutableFile(atPath: folder + "/" + AgentAntigravityRuntime.programName)
                    }
                    || AgentAntigravityRuntime.installedProgram() != nil
                connected = fileConnected(target, home: home, helper: helper, known: known[target] ?? [])
            }
            return AgentConnectTargetStatus(target: target, isInstalled: installed, isConnected: connected,
                                            hasLeftovers: !connected && hasLeftovers(target, home: home, helper: helper, owned: owned[target] ?? [],
                                                                                     others: others[target] ?? []))
        }
    }

    /// Something of Aere's is in the agent's settings though it isn't connected: an entry Aere wrote, a skill or a key.
    private nonisolated static func hasLeftovers(_ target: AgentConnectTarget, home: URL, helper: String, owned: Set<String>,
                                                 others: Set<String>) -> Bool {
        if !owned.isEmpty || AgentConnectRemoval.isOurs(AgentConnectRepair.entryCommand(target, home: home), helper: helper) { return true }
        return skills(of: target, home: home).contains { skill in
            // (A browsing skill with another agent's key is that agent's.)
            if skill.name == "aere", let id = wrapperToken(skill.folder).flatMap(AgentClientTokens.clientID(inSettings:)), others.contains(id) { return false }
            return AgentConnectRemoval.exists(skill)
        }
    }

    private nonisolated static func fileConnected(_ target: AgentConnectTarget, home: URL, helper: String,
                                                  known: Set<String>) -> Bool {
        guard let file = file(for: target, home: home), let data = try? AgentConnectFiles.read(file) else { return false }
        if target == .codex {
            guard let text = AgentConnectTOML.text(of: data)?.text else { return false }
            return AgentConnectTOML.isConnected(AgentConnectTOML.Document(text), helper: helper, knownClientIDs: known)
        }
        guard let scan = try? AgentConnectJSON.scan(data) else { return false }
        return AgentConnectJSON.isConnected(scan, helper: helper, knownClientIDs: known)
    }

    /// The config file of a file-based target.
    nonisolated static func file(for target: AgentConnectTarget, home: URL) -> URL? {
        switch target {
        case .claudeCode: nil
        case .codex: home.appendingPathComponent(".codex/config.toml")
        case .geminiCLI: home.appendingPathComponent(".gemini/settings.json")
        case .antigravity: home.appendingPathComponent(".gemini/config/mcp_config.json")
        }
    }

    struct Plan: Sendable {
        var file: URL
        var fingerprint: String
        var connected: Bool
        var newData: Data?
        var changeText: String
        /// What the file held when the plan was made (nil: there was none).
        var oldData: Data? = nil
        /// What the `aere` entry this plan replaces had as its key (nil: none).
        var oldToken: String? = nil
    }

    @concurrent
    private nonisolated static func plan(target: AgentConnectTarget, home: URL, helper: String, token: String,
                                         known: Set<String>) async throws -> Plan {
        guard let file = file(for: target, home: home) else {
            throw AgentError(code: .internalError, message: "\(target.displayName) has no config file.")
        }
        let data = try AgentConnectFiles.read(file)
        let fingerprint = AgentConnectFiles.fingerprint(data)
        var plan = if target == .codex {
            try planTOML(file: file, data: data, fingerprint: fingerprint, helper: helper, token: token, known: known)
        } else {
            try planJSON(file: file, data: data, fingerprint: fingerprint, helper: helper, token: token, known: known,
                         blankIsNew: target == .antigravity)
        }
        plan.oldData = data
        return plan
    }

    private nonisolated static func refused(_ file: URL, _ reason: String) -> AgentError {
        AgentError(code: .invalidArguments, message: "Aere can't safely edit \(file.path): \(reason). Nothing was changed.",
                   nextStep: "Fix or move the file, or add Aere by hand.")
    }

    private nonisolated static func compact(_ text: String) -> String {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }).joined(separator: " ")
    }

    private nonisolated static func planJSON(file: URL, data: Data?, fingerprint: String, helper: String, token: String,
                                             known: Set<String>, blankIsNew: Bool = false) throws -> Plan {
        let entry = "\"aere\": { \"command\": \(AgentConnectJSON.quoted(helper)), \"args\": [\"mcp\"], "
            + "\"env\": { \"\(AgentClientTokens.environmentName)\": \(AgentConnectJSON.quoted(token)) } }"
        // (Antigravity, beta 21) Antigravity itself leaves ~/.gemini/config/mcp_config.json at 0 bytes: for that file only,
        // empty or whitespace means "no servers yet" and gets the content of a new file. Every other agent's blank file
        // is still refused untouched (it may be a config cut short).
        let isBlank = blankIsNew && (data.map { String(decoding: $0, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false)
        guard let data, !isBlank else {
            return Plan(file: file, fingerprint: fingerprint, connected: false,
                        newData: AgentConnectJSON.newFile(helper: helper, token: token),
                        changeText: "\(file.path) (new file)\n+ \"mcpServers\": { \(entry) }")
        }
        let scan: AgentConnectJSON.Scan
        let locations: AgentConnectJSON.Locations
        do {
            scan = try AgentConnectJSON.scan(data)
            _ = try AgentConnectJSON.parse(scan)
            locations = try AgentConnectJSON.locate(in: scan)
        } catch let failure as AgentConnectJSON.Failure {
            throw refused(file, failure.reason)
        } catch {
            throw refused(file, "it isn't valid JSON")
        }
        let oldToken = (try? AgentConnectJSON.existingEntry(in: scan))??.token
        if AgentConnectJSON.isConnected(scan, helper: helper, knownClientIDs: known) {
            return Plan(file: file, fingerprint: fingerprint, connected: true, newData: nil,
                        changeText: "Already connected: \(file.path) runs \(helper) mcp. Nothing to change.")
        }
        let newData = try AgentConnectJSON.setting(helper: helper, token: token, in: scan)
        // Prove the edit before anyone confirms it.
        guard let check = try? AgentConnectJSON.scan(newData), (try? AgentConnectJSON.parse(check)) != nil,
              let written = try? AgentConnectJSON.existingEntry(in: check),
              written.command == helper, written.args == ["mcp"], written.token == token else {
            throw AgentError(code: .internalError, message: "Aere couldn't produce a safe edit of \(file.path).",
                             nextStep: "Add Aere by hand.")
        }
        var lines = [file.path]
        if locations.aereCount > 1 { lines.append("Note: the file has \(locations.aereCount) \"aere\" entries; the last one (the one agents use) is replaced.") }
        if let old = locations.aere {
            var oldText = compact(String(decoding: scan.bytes[old.valueRange], as: UTF8.self))
            if let oldToken = AgentClientTokens.validated(oldToken) {
                oldText = oldText.replacingOccurrences(of: oldToken, with: "(old key)")
            }
            lines.append("- \"aere\": " + oldText)
            lines.append("+ " + entry)
        } else if locations.servers != nil {
            lines.append("+ " + entry + "  (added to \"mcpServers\")")
        } else {
            lines.append("+ \"mcpServers\": { \(entry) }")
        }
        return Plan(file: file, fingerprint: fingerprint, connected: false, newData: newData, changeText: lines.joined(separator: "\n"),
                    oldToken: oldToken)
    }

    private nonisolated static func planTOML(file: URL, data: Data?, fingerprint: String, helper: String, token: String,
                                             known: Set<String>) throws -> Plan {
        let envShown = "env = { \(AgentClientTokens.environmentName) = \(AgentConnectTOML.quoted(token)) }"
        let added = ["+ [mcp_servers.aere]", "+ command = \(AgentConnectTOML.quoted(helper))", "+ args = [\"mcp\"]", "+ " + envShown]
        guard let data else {
            let text = "[mcp_servers.aere]\ncommand = \(AgentConnectTOML.quoted(helper))\nargs = [\"mcp\"]\n"
                + "env = { \(AgentClientTokens.environmentName) = \(AgentConnectTOML.quoted(token)) }\n"
            return Plan(file: file, fingerprint: fingerprint, connected: false, newData: Data(text.utf8),
                        changeText: "\(file.path) (new file)\n" + added.joined(separator: "\n"))
        }
        guard let (mark, text) = AgentConnectTOML.text(of: data) else { throw refused(file, "it isn't UTF-8 text") }
        let document = AgentConnectTOML.Document(text)
        let oldToken = AgentConnectTOML.entry(in: document)?.token
        if AgentConnectTOML.isConnected(document, helper: helper, knownClientIDs: known) {
            return Plan(file: file, fingerprint: fingerprint, connected: true, newData: nil,
                        changeText: "Already connected: \(file.path) runs \(helper) mcp. Nothing to change.")
        }
        let newText: String
        do {
            newText = try AgentConnectTOML.setting(helper: helper, token: token, in: document)
        } catch let failure as AgentConnectTOML.Failure {
            throw refused(file, failure.reason)
        }
        guard let written = AgentConnectTOML.entry(in: AgentConnectTOML.Document(newText)),
              written.command == helper, written.args == ["mcp"], written.token == token else {
            throw AgentError(code: .internalError, message: "Aere couldn't produce a safe edit of \(file.path).",
                             nextStep: "Add Aere by hand.")
        }
        var lines = [file.path]
        if let table = AgentConnectTOML.find(table: ["mcp_servers", "aere"], in: document) {
            for k in table.bodyRange {
                let key = AgentConnectTOML.keyName(of: document.lines[k])
                if key == "command" || key == "args" { lines.append("- " + document.lines[k].text.trimmingCharacters(in: .whitespaces)) }
                if key == "env" { lines.append("- env = { … }") }
            }
            lines.append("+ command = \(AgentConnectTOML.quoted(helper))")
            lines.append("+ args = [\"mcp\"]")
            lines.append("+ " + envShown)
        } else {
            lines += added
        }
        return Plan(file: file, fingerprint: fingerprint, connected: false, newData: mark + Data(newText.utf8), changeText: lines.joined(separator: "\n"),
                    oldToken: oldToken)
    }

    @concurrent
    private nonisolated static func write(_ data: Data, to file: URL, home: URL, expecting old: Data?) async throws {
        try AgentConnectFiles.write(data, to: file, home: home, backup: true, expecting: .bytes(old))
    }

    @concurrent
    private nonisolated static func writeSkill(_ text: String, wrapper: String, folder: URL, home: URL) async throws -> String {
        let script = folder.appendingPathComponent("aere")
        try AgentConnectFiles.write(Data(wrapper.utf8), to: script, home: home, backup: false, insideHome: true)
        // Only the user may read or run it.
        chmod(AgentConnectFiles.resolve(script).path, 0o700)
        let file = folder.appendingPathComponent("SKILL.md")
        try AgentConnectFiles.write(Data(text.utf8), to: file, home: home, backup: false, insideHome: true)
        return file.path
    }

    // MARK: Claude Code helpers

    /// `claude mcp add --scope user aere -e AERE_CLIENT_TOKEN=file:<path> -- <helper> mcp`.
    nonisolated static func claudeAddCommand(executable: String, helper: String, token: String) -> [String] {
        [executable, "mcp", "add", "--scope", "user", "aere", "-e", "\(AgentClientTokens.environmentName)=\(token)", "--", helper, "mcp"]
    }

    nonisolated static func shellQuoted(_ argument: String) -> String {
        let safe = argument.allSatisfy { $0.isLetter || $0.isNumber || "-_./=:@+,".contains($0) }
        if safe, !argument.isEmpty { return argument }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// What Claude Code's current `aere` entry has as its key, if any.
    @concurrent
    private nonisolated static func claudeEntryToken(home: URL) async -> String? {
        guard let data = try? AgentConnectFiles.read(home.appendingPathComponent(".claude.json")),
              let scan = try? AgentConnectJSON.scan(data) else { return nil }
        return (try? AgentConnectJSON.existingEntry(in: scan))??.token
    }

    @concurrent
    private nonisolated static func claudeState(home: URL, helper: String,
                                                known: Set<String>) async -> (connected: Bool, existing: String?) {
        claudeStateSync(home: home, helper: helper, known: known)
    }

    private nonisolated static func claudeStateSync(home: URL, helper: String,
                                                    known: Set<String>) -> (connected: Bool, existing: String?) {
        let file = home.appendingPathComponent(".claude.json")
        guard let data = try? AgentConnectFiles.read(file), let scan = try? AgentConnectJSON.scan(data),
              let entry = try? AgentConnectJSON.existingEntry(in: scan) else { return (false, nil) }
        let keyed = entry.token.flatMap(AgentClientTokens.clientID(inSettings:)).map { known.contains($0) } == true
        // The old entry is shown without its key.
        let shown = AgentClientTokens.validated(entry.token).map { compact(entry.raw).replacingOccurrences(of: $0, with: keyPlaceholder) } ?? compact(entry.raw)
        return (entry.command == helper && entry.args == ["mcp"] && keyed, shown)
    }

    @concurrent
    private nonisolated static func runClaude(executable: URL,
                                              runner: @Sendable (URL, [String], URL) throws -> AgentClaudeRunResult,
                                              home: URL, helper: String, token: String, keyFile: URL, replacing: Bool) async throws {
        if replacing {
            let removed = try runner(executable, ["mcp", "remove", "--scope", "user", "aere"], home)
            guard removed.status == 0 else {
                throw AgentError(code: .pageError, message: "`claude mcp remove` failed: \(removed.output.prefix(300))",
                                 nextStep: "Remove the old aere entry with `claude mcp remove aere`, then connect again.")
            }
        }
        let command = claudeAddCommand(executable: executable.path, helper: helper, token: AgentKeyFile.value(for: keyFile))
        var problem: Error?
        // (Review) Once the old entry is out, one failure isn't the end: Claude Code would be left without Aere.
        for _ in 0..<(replacing ? 2 : 1) {
            do {
                let added = try runner(executable, Array(command.dropFirst()), home)
                problem = added.status == 0 ? nil
                    : AgentError(code: .pageError, message: "`claude mcp add` failed: \(added.output.prefix(300))",
                                 nextStep: "Run the command from the preview in Terminal to see why.")
            } catch { problem = error }
            // Its settings say whether it worked, also after an error or a timeout.
            if claudeStateSync(home: home, helper: helper, known: [AgentClientTokens.clientID(forToken: token)]).connected { return }
        }
        throw problem ?? AgentError(code: .pageError, message: "Claude Code ran the command but its settings don't list Aere.",
                                    nextStep: "Open Claude Code and check `claude mcp list`.")
    }
}
