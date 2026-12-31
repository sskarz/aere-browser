//
//  AgentPaneLauncher.swift
//  Aere Browser
//
//  (M18 Phase 5, acp-client) Which agent programs the pane can start and how (`AgentPaneLaunching`).
//
//  Detection is `AgentDetector` (login-shell PATH, `--version`), run when `choices()` is first called and cached; nothing
//  runs before that (idle rule). Programs and arguments:
//
//    claude   `claude-agent-acp`                          ACP; the user's own Claude Code login (no key is passed). On the
//                                                         login PATH, else the copy Aere installs on Set up
//                                                         (`AgentAdapterInstaller`).
//    codex    `codex-acp` if present, else `codex app-server`   ACP / codex app-server; the user's own Codex login
//    antigravity `agy acp`                                ACP; the user's own Google sign-in to Antigravity (`agy login`).
//                                                         Google's Antigravity CLI replaced the deprecated Gemini CLI. On the
//                                                         login PATH or in its installer's ~/.local/bin, else the official
//                                                         build Aere downloads on Set up (`AgentAntigravityRuntime`).
//    copilot  `copilot --acp --stdio`                     ACP; the sign-in of its own command line tool
//    opencode `opencode acp`                              ACP; local models it finds itself, keys saved in Settings in
//                                                         the variables it reads (`AgentOpenCodeEnvironment`), or its own
//                                                         provider sign-ins (`opencode auth login`).
//
//  (Agent setup, beta 20) Each program is looked up on the login PATH first, then in Aere's own folder
//  (`AgentAdapterInstaller`). An agent that is on neither is offered as "Press to install it": one press installs it there
//  (with Aere's own Node.js when the Mac has none new enough), then the chat starts. A program Aere installed runs with
//  Aere's Node first on its PATH. (2026-12-16) An agent that isn't signed in signs in from Aere's own sheet
//  (`signInRoute`, `AgentSignInSheetController`), never in Terminal.
//
//  (Owner, 2026-12-12: "full for all agents … 1:1 parity" with the harness in a terminal.) The child gets the person's
//  whole login environment, as their Terminal has it (`AgentDetector.readLoginEnvironment`: `$SHELL -l -i -c`, read once
//  with the detection), so proxies, tool settings and keys they keep there work as they do in Terminal; only the shell's
//  own bookkeeping (PWD, OLDPWD, SHLVL, _) is left out. When the shell can't be read, the app's own environment with the
//  login PATH is used. A key Aere delivers goes in the environment of the direct child only (`AgentCredentialLaunch.plan`),
//  never in the arguments, and only that key may be used to sign the agent in. The working directory is the chat's project
//  folder, else the chat's own (`AgentChatFolders`), else a temporary one removed on close.
//

import AereAgentKit
import Foundation
import Network
import OSLog

@MainActor
final class AgentPaneLauncher: AgentPaneLaunching {
    static let shared = AgentPaneLauncher()

    /// Sets the pane's service slots (closures only; nothing runs).
    static func install() {
        AgentPaneServices.launcher = shared
        AgentPaneServices.keys = AgentPaneKeys.shared
    }

    /// (#1720) Clients handed out and not yet closed (weak: the pane owns them). Agents switched off ends them all.
    private final class WeakClient { weak var client: (any AgentChatClient)?; init(_ client: any AgentChatClient) { self.client = client } }
    private var liveClients: [WeakClient] = []

    private func track(_ client: any AgentChatClient) -> any AgentChatClient {
        liveClients.removeAll { $0.client == nil }
        liveClients.append(WeakClient(client))
        return client
    }

    /// Ends every chat's agent program (Agents turned off). Safe to call again; the pane sees `.exited`.
    func closeAllClients() {
        let clients = liveClients.compactMap(\.client)
        liveClients.removeAll()
        for client in clients { Task { await client.close() } }
    }

    var trackedClientCount: Int { liveClients.filter { $0.client != nil }.count }

    private var detection: AgentDetection?
    /// (Owner, 2026-12-12) The person's own login environment, read with the detection (nil: it couldn't be read).
    private var loginEnvironment: [String: String]?
    /// How many times detection ran (tests: nothing runs before the picker opens, and only once).
    private(set) var detectionRuns = 0

    private init() {}

    /// "Check again" in Settings: the next `choices()` runs detection again (an agent installed since is found).
    func forgetDetection() { detection = nil }

    /// (PR agent commands) The programs each agent is started with, as detection looks for them.
    nonisolated static let programNames: [AgentPaneAgentKind: [String]] = [
        .claude: ["claude-agent-acp", "claude"], .codex: ["codex-acp", "codex"], .antigravity: ["agy"],
        .copilot: ["copilot"], .opencode: ["opencode"],
    ]

    /// (PR agent commands) Whether one of `kinds`' programs is now in a folder of the login PATH detection read (or the
    /// folders their installers use). Only file lookups: cheap enough for every time the picker opens.
    func hasNewAgentPrograms(_ kinds: [AgentPaneAgentKind]) async -> Bool {
        guard let detection else { return false }
        let home = NSHomeDirectory()
        let folders = (detection.loginPath ?? "").split(separator: ":").map(String.init)
            + [home + "/.local/bin", home + "/.opencode/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let names = kinds.flatMap { Self.programNames[$0] ?? [] }
        return await Task.detached(priority: .utility) {
            names.contains { name in folders.contains { FileManager.default.isExecutableFile(atPath: $0 + "/" + name) } }
        }.value
    }

    func resetForTests() {
        detection = nil
        loginEnvironment = nil
        AgentWorktrees.loginEnvironment = nil
        detectionRuns = 0
        didClearClaudeCopies = false
        nextClaudeLook = .distantPast
    }

    // MARK: Choices

    /// The roster's names (`AereAgent`), the same Settings shows.
    static let displayNames: [AgentPaneAgentKind: String] = Dictionary(uniqueKeysWithValues: AgentPaneAgentKind.allCases.map {
        ($0, AereAgent(kind: $0).displayName)
    })

    func choices() async -> [AgentPaneAgentChoice] {
        if let override = AgentPaneServices.testChoicesOverride { return override }
        let found = await cachedDetection()
        Task { await ownClaudeCode() }
        return AgentPaneAgentKind.allCases.map { kind in
            let name = Self.displayNames[kind] ?? kind.rawValue
            switch kind {
            case .claude:
                return Self.claudeChoice(found, name: name)
            case .codex:
                let ready = found.program("codex-acp")?.isFound == true || AgentAdapterInstaller.programPath("codex", found) != nil
                return ready ? Self.ready(kind, name) : Self.installChoice(kind, name)
            case .antigravity:
                return AgentAntigravityRuntime.programPath(found) != nil ? Self.ready(kind, name) : Self.installChoice(kind, name)
            case .copilot:
                return AgentAdapterInstaller.programPath("copilot", found) != nil ? Self.ready(kind, name) : Self.installChoice(kind, name)
            case .opencode:
                return AgentOpenCodeRuntime.programPath(found) != nil ? Self.ready(kind, name) : Self.installChoice(kind, name)
            }
        }
    }

    nonisolated private static func ready(_ kind: AgentPaneAgentKind, _ name: String) -> AgentPaneAgentChoice {
        AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: true, unavailableReason: nil, models: [])
    }

    /// (Agent setup, beta 20) An agent that isn't on this Mac: one press installs it into Aere's own folder.
    nonisolated static func installChoice(_ kind: AgentPaneAgentKind, _ name: String) -> AgentPaneAgentChoice {
        AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: false,
                             unavailableReason: "Not on this Mac yet. Press to install it (one time, a few minutes)", models: [],
                             needsSetup: true, setupInstallsAgent: true)
    }

    /// Claude Code: ready with its chat adapter (on PATH or Aere's own copy); with Claude Code but no adapter, one press
    /// finishes the setup; without Claude Code, one press installs the adapter, which brings Claude Code with it.
    nonisolated static func claudeChoice(_ found: AgentDetection, name: String = "Claude Code") -> AgentPaneAgentChoice {
        if AgentAdapterInstaller.claudeAdapterPath(found) != nil {
            return AgentPaneAgentChoice(kind: .claude, displayName: name, isAvailable: true, unavailableReason: nil, models: [])
        }
        if found.program("claude")?.isFound == true {
            return AgentPaneAgentChoice(kind: .claude, displayName: name, isAvailable: false,
                                        unavailableReason: "Press to finish setting up (one time, about a minute)", models: [],
                                        needsSetup: true)
        }
        return installChoice(.claude, name)
    }

    /// Setups running now, one per agent: a second press (or Settings, or onboarding) joins the running one.
    private var setUpTasks: [AgentPaneAgentKind: Task<Void, Error>] = [:]
    /// Watchers of each running setup's progress line.
    private var progressWatchers: [AgentPaneAgentKind: [UUID: @MainActor (String) -> Void]] = [:]
    /// The last progress line of each running setup (for a watcher that joins late).
    private(set) var setUpProgress: [AgentPaneAgentKind: String] = [:]

    func setUp(_ kind: AgentPaneAgentKind) async throws {
        try await setUp(kind, progress: { _ in })
    }

    func setUp(_ kind: AgentPaneAgentKind, progress: @escaping @MainActor (String) -> Void) async throws {
        try await setUp(kind, isMove: false, progress: progress)
    }

    /// `isMove`: Aere's copy moves to another version by itself. Nobody waits, so it may take an hour, and what was detected stays: Aere's
    /// own programs aren't part of it, and a chat can't start while it is read again.
    private func setUp(_ kind: AgentPaneAgentKind, isMove: Bool, progress: @escaping @MainActor (String) -> Void) async throws {
        let watcher = UUID()
        progressWatchers[kind, default: [:]][watcher] = progress
        if let line = setUpProgress[kind] { progress(line) }
        defer { progressWatchers[kind]?[watcher] = nil }
        if let running = setUpTasks[kind] {
            try await running.value
            return
        }
        let reportLine: @MainActor (String) -> Void = { [weak self] line in self?.report(kind, line) }
        let task = Task { @MainActor [weak self] in
            defer {
                self?.setUpTasks[kind] = nil
                self?.setUpProgress[kind] = nil
            }
            let report: @Sendable (String) -> Void = { line in
                Task { @MainActor in reportLine(line) }
            }
            if let override = AgentPaneServices.testSetUpOverride {
                try await override(kind)
            } else {
                let loginPath = await self?.cachedDetection().loginPath
                await self?.clearing?.value
                _ = try await AgentAdapterInstaller.install(kind, loginPath: loginPath, timeout: isMove ? 3600 : 600, progress: report)
            }
            if !isMove { self?.detection = nil }   // Read again: the next `choices()` sees the new program.
        }
        setUpTasks[kind] = task
        try await task.value
    }

    private func report(_ kind: AgentPaneAgentKind, _ line: String) {
        guard setUpTasks[kind] != nil else { return }
        setUpProgress[kind] = line
        for watcher in (progressWatchers[kind] ?? [:]).values { watcher(line) }
    }

    /// (2026-12-16) How the sign-in sheet reaches `kind`: the program its chats run, with the same full login
    /// environment, in the home folder. Codex signs in through `codex app-server`'s account calls, OpenCode through its
    /// own local server (`OpenCodeSignInServer`), every other agent through ACP (`AgentACPSignIn`). Nil when the agent
    /// isn't on this Mac.
    func signInRoute(_ kind: AgentPaneAgentKind) async -> AgentSignInRoute? {
        if let override = AgentPaneServices.testSignInRoute { return override(kind) }
        let detection = await cachedDetection()
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        switch kind {
        case .codex:
            return await codexAccountLaunch().map { .codex($0) }
        case .opencode:
            guard let path = AgentOpenCodeRuntime.programPath(detection) else { return nil }
            let plan = Plan(kind: kind, protocolKind: .acp, executable: URL(fileURLWithPath: path), arguments: [],
                            keyVariable: nil, loginPath: detection.loginPath,
                            environment: Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath))
            guard let launch = try? Self.launch(plan: plan, credential: nil, workingDirectory: home) else { return nil }
            return .openCode(program: launch.executable, environment: launch.environment, workingDirectory: home)
        case .claude, .antigravity, .copilot:
            guard var plan = programPlan(for: kind, detection) else { return nil }
            plan.environment = Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath)
            return (try? Self.launch(plan: plan, credential: nil, workingDirectory: home)).map { .acp($0) }
        }
    }

    /// (PR MCP servers & skills) The agent's own command line program (`claude`, `codex`, `agy`, `opencode`, `copilot`),
    /// for "Tools & skills" (`AgentToolsServices.kinds`) and its own updater (`AgentUpdater`, Copilot too), with the
    /// same full login environment its chats get. Nil when it isn't on this Mac.
    func toolsProgram(_ kind: AgentPaneAgentKind) async -> AgentToolsProgram? {
        let detection = await cachedDetection()
        let path: String? = switch kind {
        case .claude: AgentAdapterInstaller.programPath("claude", detection)
        case .codex: AgentAdapterInstaller.programPath("codex", detection)
        case .antigravity: AgentAntigravityRuntime.programPath(detection)
        case .opencode: AgentOpenCodeRuntime.programPath(detection)
        // (2026-12-19, agent updates) Copilot has no "Tools & skills" (`AgentToolsServices.kinds`), only its own updater.
        case .copilot: AgentAdapterInstaller.programPath("copilot", detection)
        }
        guard let path else { return nil }
        let plan = Plan(kind: kind, protocolKind: .acp, executable: URL(fileURLWithPath: path), arguments: [], keyVariable: nil,
                        loginPath: detection.loginPath,
                        environment: Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath))
        guard let launch = try? Self.launch(plan: plan, credential: nil, workingDirectory: URL(fileURLWithPath: NSHomeDirectory())) else {
            return nil
        }
        return AgentToolsProgram(executable: launch.executable, environment: launch.environment)
    }

    /// (Project tools, 2026-12-22) The login environment a project's tools are checked in, and whose PATH they are found on.
    func toolEnvironment() async -> [String: String] {
        let detection = await cachedDetection()
        return Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath)
    }

    /// (2026-12-13) `codex app-server` for Codex's own account calls (Settings' "ChatGPT plan" line): the `codex` program
    /// the chat would run (on the login PATH, else the copy Aere installed) with the same full login environment, in the
    /// home folder. Nil when Codex isn't set up.
    func codexAccountLaunch() async -> AgentChatLaunch? {
        let detection = await cachedDetection()
        guard let codex = AgentAdapterInstaller.programPath("codex", detection) else { return nil }
        let plan = Plan(kind: .codex, protocolKind: .codexAppServer, executable: URL(fileURLWithPath: codex),
                        arguments: ["app-server"], keyVariable: nil, loginPath: detection.loginPath,
                        environment: Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath))
        return try? Self.launch(plan: plan, credential: nil, workingDirectory: URL(fileURLWithPath: NSHomeDirectory()))
    }

    private func cachedDetection() async -> AgentDetection {
        if let detection {
            keepClaudeCodeCurrent(detection)
            return detection
        }
        detectionRuns += 1
        let environment = AgentSettingsHooks.resolvedDetectorEnvironment
        // Both read the login shell; they run side by side, once per pane life (and again after a setup).
        async let login = AgentDetector.readLoginEnvironment(environment)
        let result = await AgentDetector.detect(environment)
        loginEnvironment = await login
        AgentWorktrees.loginEnvironment = loginEnvironment
        clearOldClaudeCopies()
        detection = result
        keepClaudeCodeCurrent(result)
        return result
    }

    // MARK: Aere's own copy of Claude Code

    /// (Tests) Off there, so that no test downloads anything it didn't ask for.
    static var movesClaudeCodeInTests = false
    private static var movesClaudeCode: Bool { movesClaudeCodeInTests || !AereBuildIdentity.isTestProcess }
    private var didClearClaudeCopies = false
    /// npm installs into the folder it clears, so an install waits for it.
    private var clearing: Task<Void, Never>?
    private var nextClaudeLook = Date.distantPast

    /// A little after Aere started, so that an update of Aere brings the new models without an agent being opened first.
    func moveClaudeCodeOn() async {
        guard AereSettings.shared.agentsEnabled, AgentAdapterInstaller.claudeCopies.isBehind else { return }
        _ = await cachedDetection()
    }

    private let ownClaude = AgentOwnClaudeCode { AgentAdapterInstaller.claudeCopies }

    /// The person's own Claude Code when Aere's adapter is to run it: newer than Aere's copy, and it has opened a chat. A new version of it
    /// opens its first one here.
    @discardableResult
    func ownClaudeCode() async -> String? {
        guard Self.movesClaudeCode else { return nil }
        let found = await cachedDetection(), environment = Self.agentEnvironment(login: loginEnvironment, loginPath: found.loginPath)
        guard let program = ownClaudeProgram(found, environment) else { return nil }
        let options = await ownClaude.look(at: program) { program in
            await AgentDetector.run(program, ["--version"], environment: environment, timeout: 10).output
        } launch: { [weak self] program, folder in
            guard var plan = self?.programPlan(for: .claude, found) else { return nil }
            plan.environment = environment.merging([AgentOwnClaudeCode.variable: program]) { _, own in own }
            return try? Self.launch(plan: plan, credential: nil, workingDirectory: folder)
        }
        if let options {
            AgentPaneOptionsMemory.remember(options, for: .claude, asDefaults: false)
            RemoteHost.shared.projectsChanged()
        }
        return ownClaude.used(program)
    }

    /// Their own adapter, or another Claude Code they chose for it, stays as it is.
    private func ownClaudeProgram(_ found: AgentDetection, _ environment: [String: String]) -> String? {
        guard Self.movesClaudeCode, found.program(AgentAdapterInstaller.claudeProgram)?.path == nil,
              environment[AgentOwnClaudeCode.variable] == nil else { return nil }
        return found.program("claude")?.path
    }

    func programStamp(for kind: AgentPaneAgentKind) -> AgentProgramStamp? {
        guard AgentPaneServices.testLaunchOverride == nil, let detection, let plan = programPlan(for: kind, detection) else { return nil }
        var programs = [plan.executable.path]
        // One that nobody has tried yet counts too: a chat sees that there is something new, and `AgentNewVersions` has it tried.
        if kind == .claude, let own = ownClaudeProgram(detection, Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath)),
           ownClaude.used(own) != nil || !ownClaude.isKnown(own) { programs.append(own) }
        return AgentProgramStamp(programs)
    }

    /// The person's own Claude Code couldn't open a chat. New chats run Aere's copy then, but nobody updated to that: open ones stay.
    var ownClaudeCodeIsBroken: Bool {
        detection.flatMap { ownClaudeProgram($0, Self.agentEnvironment(login: loginEnvironment, loginPath: $0.loginPath)) }.map(ownClaude.isBroken) ?? false
    }

    /// A chat with it didn't start, or it was updated.
    func forgetOwnClaudeCode() { if Self.movesClaudeCode { ownClaude.forget() } }

    /// The person has a program of their own for `kind`, which "Update" updates and its chats run (not another adapter of theirs).
    func hasOwnProgram(_ kind: AgentPaneAgentKind) -> Bool { detection.map { Self.hasOwnProgram(kind, $0) } ?? false }

    nonisolated static func hasOwnProgram(_ kind: AgentPaneAgentKind, _ found: AgentDetection) -> Bool {
        programNames[kind]?.first { found.program($0)?.isFound == true }.map { $0 == programNames[kind]?.last } ?? false
    }

    /// The copy Aere installed for Claude Code's chats decides which models they can pick, so it follows the version Aere has checked. The
    /// person's own Claude Code and their own adapter are never touched. A chat that runs moves to it when it is idle (`AgentNewVersions`).
    private func keepClaudeCodeCurrent(_ found: AgentDetection) {
        guard Self.movesClaudeCode, Date() > nextClaudeLook else { return }
        nextClaudeLook = Date(timeIntervalSinceNow: 3600)
        guard found.program(AgentAdapterInstaller.claudeProgram)?.path == nil, AgentAdapterInstaller.claudeCopies.isBehind else { return }
        Task {
            // 160 MB nobody asked for: not over a phone's connection.
            guard await Self.isOnAnOpenConnection() else { return }
            do {
                try await setUp(.claude, isMove: true) { _ in }
                await RemoteHostOptions.askAgain(.claude)
            } catch {
                nextClaudeLook = Date(timeIntervalSinceNow: 86400)   // Not 160 MB every hour on a line that can't carry it.
                Self.log.error("Claude Code stays on its older copy: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Online, and not over a phone or in Low Data Mode.
    private static func isOnAnOpenConnection() async -> Bool {
        if movesClaudeCodeInTests { return true }
        for await path in NWPathMonitor() { return path.status == .satisfied && !path.isExpensive && !path.isConstrained }
        return false
    }

    /// Once, before this Aere's first chat can start: nothing runs the older copies then.
    private func clearOldClaudeCopies() {
        guard Self.movesClaudeCode, !didClearClaudeCopies else { return }
        didClearClaudeCopies = true
        let copies = AgentAdapterInstaller.claudeCopies, old = copies.leftovers()
        guard !old.isEmpty else { return }
        clearing = Task.detached(priority: .utility) { copies.delete(old) }
    }

    private static let log = Logger(subsystem: "com.aere.browser", category: "agent-setup")

    /// What an agent runs with: the person's own login environment (as their Terminal has it), else, when that
    /// couldn't be read, this app's own environment with the login PATH. Never trimmed (owner: "1:1 parity" with the
    /// harness in a terminal).
    nonisolated static func agentEnvironment(login: [String: String]?, loginPath: String?) -> [String: String] {
        var env: [String: String]
        if let login {
            env = login
        } else {
            env = AgentDetector.appEnvironment()
            for name in AgentDetector.sessionOnlyVariables { env[name] = nil }
            if let loginPath { env["PATH"] = loginPath }
            if env["HOME"] == nil { env["HOME"] = NSHomeDirectory() }
        }
        return playtestHome(env)
    }

    /// (Debug builds only, play-tests of the sign-in sheet) `AERE_PLAYTEST_AGENT_HOME` in Aere's own environment gives
    /// every agent that folder as its home (and Claude Code / Codex their config folders in it), so a real sign-in can
    /// be tested end to end without touching the Mac's own agent accounts. Release builds never read it.
    nonisolated static func playtestHome(_ env: [String: String]) -> [String: String] {
        #if DEBUG
        guard let home = ProcessInfo.processInfo.environment["AERE_PLAYTEST_AGENT_HOME"], home.hasPrefix("/tmp/") else { return env }
        var env = env
        env["HOME"] = home
        env["CLAUDE_CONFIG_DIR"] = home + "/.claude"
        env["CODEX_HOME"] = home + "/.codex"
        env["XDG_CONFIG_HOME"] = nil
        env["XDG_DATA_HOME"] = nil
        env["XDG_STATE_HOME"] = nil
        env["XDG_CACHE_HOME"] = nil
        return env
        #else
        return env
        #endif
    }

    // MARK: Clients

    /// What to run for `kind`, from the cached detection (nil when the program wasn't found).
    struct Plan: Sendable, Equatable {
        var kind: AgentPaneAgentKind
        var protocolKind: AgentChatProtocolKind
        var executable: URL
        var arguments: [String]
        /// The environment variable a stored key is delivered in, or nil (every agent today signs in on its own).
        var keyVariable: String?
        var loginPath: String?
        /// The person's whole environment (`agentEnvironment`); nil only in tests that build a plan by hand, which then
        /// get the minimal one (`baseEnvironment`).
        var environment: [String: String]? = nil
        /// The variables in it that hold a key saved in Aere.
        var savedKeys: Set<String> = []
    }

    func plan(for kind: AgentPaneAgentKind) -> Plan? {
        guard let detection else { return nil }
        guard var plan = programPlan(for: kind, detection) else { return nil }
        plan.environment = Self.agentEnvironment(login: loginEnvironment, loginPath: detection.loginPath)
        return plan
    }

    private func programPlan(for kind: AgentPaneAgentKind, _ detection: AgentDetection) -> Plan? {
        func path(_ name: String) -> URL? { detection.program(name)?.path.map { URL(fileURLWithPath: $0) } }
        /// On the login PATH, else the copy Aere installed.
        func aere(_ name: String) -> URL? { AgentAdapterInstaller.programPath(name, detection).map { URL(fileURLWithPath: $0) } }
        switch kind {
        case .claude:
            return AgentAdapterInstaller.claudeAdapterPath(detection).map { URL(fileURLWithPath: $0) }.map { Plan(kind: kind, protocolKind: .acp, executable: $0, arguments: [], keyVariable: nil, loginPath: detection.loginPath) }
        case .codex:
            if let adapter = path("codex-acp") {
                return Plan(kind: kind, protocolKind: .acp, executable: adapter, arguments: [], keyVariable: nil, loginPath: detection.loginPath)
            }
            return aere("codex").map { Plan(kind: kind, protocolKind: .codexAppServer, executable: $0, arguments: ["app-server"], keyVariable: nil, loginPath: detection.loginPath) }
        case .antigravity:
            return AgentAntigravityRuntime.programPath(detection).map { Plan(kind: kind, protocolKind: .acp, executable: URL(fileURLWithPath: $0), arguments: AgentAntigravityRuntime.acpArguments, keyVariable: nil, loginPath: detection.loginPath) }
        case .copilot:
            return aere("copilot").map { Plan(kind: kind, protocolKind: .acp, executable: $0, arguments: ["--acp", "--stdio"], keyVariable: nil, loginPath: detection.loginPath) }
        case .opencode:
            return AgentOpenCodeRuntime.programPath(detection).map { Plan(kind: kind, protocolKind: .acp, executable: URL(fileURLWithPath: $0), arguments: AgentOpenCodeRuntime.acpArguments, keyVariable: nil, loginPath: detection.loginPath) }
        }
    }

    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient {
        try makeClient(for: kind, model: model, projectFolder: projectFolder, profileID: profileID, kit: ProjectChatKit())
    }

    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?,
                    kit: ProjectChatKit) throws -> any AgentChatClient {
        if var launch = AgentPaneServices.testLaunchOverride?(kind) {
            if let projectFolder { launch.workingDirectory = projectFolder }
            if kind == .opencode { launch.environment = Self.adding(kit, to: launch.environment) }
            return track(Self.client(for: launch, projectFolder: nil))
        }
        guard let plan = plan(for: kind) else {
            let name = Self.displayNames[kind] ?? kind.rawValue
            throw AgentChatError.launchFailed("\(name) isn't installed (or the agent list hasn't been read yet).")
        }
        return track(AgentPaneDeferredClient {
            var plan = plan
            if plan.kind == .claude, let own = await self.ownClaudeCode() { plan.environment?[AgentOwnClaudeCode.variable] = own }
            let own = try await Self.ownKey(for: plan)
            plan = Self.handing(own, to: plan)
            if plan.kind == .opencode {
                // (OpenCode) The keys and local model saved in Settings, in the variables OpenCode reads itself.
                let inherited = plan.environment ?? Self.baseEnvironment(loginPath: plan.loginPath)
                let added = await Self.openCodeAdditions(inherited: inherited, profileID: profileID)
                if !added.isEmpty { plan.environment = inherited.merging(added) { own, _ in own } }
                plan.savedKeys = Set(added.keys)
                // (Project skills and instructions) After those, so that all of it fits in the one variable.
                plan.environment = Self.adding(kit, to: plan.environment ?? inherited)
            }
            var credential: String?
            if let variable = plan.keyVariable {
                // (No plan names one today: an agent's own key goes the agent's own way, `ownKey`. Kept for a plan that does.)
                let provider = AgentProvider.allCases.first { $0.apiKeyEnvironmentVariable == variable }
                // (Nightly security review) The chat's own profile, never the front window's.
                let store = await MainActor.run { AgentCredentials.shared.store }
                if let provider, let profile = profileID {
                    credential = await store.credential(provider: provider, account: AgentAccountCatalog.defaultAccount, profileID: profile)?.secret
                }
                guard let credential, !credential.isEmpty else {
                    throw AgentChatError.notSignedIn("Add a \(provider?.displayName ?? "provider") API key in Settings ▸ AI Agents ▸ Accounts.")
                }
            }
            let (folder, isTemporary) = try Self.workingFolder(projectFolder)
            var launch = try Self.launch(plan: plan, credential: credential, workingDirectory: folder)
            launch.signInKey = AgentOwnKey.variable(of: plan.kind) == nil ? own : nil
            // (Project Spaces, step 1) The chat's folder is only the agent's working folder: no file-system capability
            // is offered, so the agent reads and writes with its own tools, exactly as in Terminal.
            let client = Self.client(for: launch, projectFolder: nil)
            return AgentPaneDeferredClient.Resolved(client: client) {
                if isTemporary { try? FileManager.default.removeItem(at: folder) }
            }
        })
    }

    func projectKitProblem(_ kind: AgentPaneAgentKind) -> String? {
        if AgentPaneServices.testLaunchOverride?(kind) != nil { return nil }
        return detection.flatMap { Self.projectKitProblem(kind, $0) }
    }

    static func projectKitProblem(_ kind: AgentPaneAgentKind, _ detection: AgentDetection) -> String? {
        let name = AereAgent(kind: kind).displayName
        switch kind {
        case .claude, .antigravity:
            return nil
        case .codex:
            // The adapter has no call for more skills folders or for instructions.
            return detection.program("codex-acp")?.isFound == true ? "\(name) can't load the project's skills and instructions through codex-acp." : nil
        case .opencode:
            // OpenCode 1 has `skills` in another shape, and doesn't start at all with a setting it can't read. (The person's
            // own runs before Aere's copy, which is newer.)
            guard let own = detection.program(AgentOpenCodeRuntime.programName), own.isFound else { return nil }
            let version = own.version.map { String($0.drop { !$0.isNumber }) }
            return AgentAntigravityRuntime.isOlder(version, than: "2.0.0") == false ? nil : "The project's skills and instructions need OpenCode 2 or newer."
        case .copilot:
            return "\(name) can't load a project's own skills and instructions yet."
        }
    }

    /// (Project skills and instructions, 2026-12-22) OpenCode's environment with what the project has of its own. As it was
    /// when there is nothing, or the person's own inline config can't be read.
    nonisolated static func adding(_ kit: ProjectChatKit, to environment: [String: String]) -> [String: String] {
        let name = AgentOpenCodeEnvironment.inlineConfigVariable
        guard kit.skills != nil || kit.instructionsFile != nil || !kit.leftOut.isEmpty,
              let config = AgentOpenCodeEnvironment.adding(skills: kit.skills?.skills, instructions: kit.instructionsFile,
                                                           hiding: kit.leftOut.servers, skills: kit.leftOut.skills, to: environment[name]) else { return environment }
        return environment.merging([name: config]) { _, new in new }
    }

    /// (Own keys, 2026-12-29) The key the person gave this agent, when it is to be handed over at its start (`AgentOwnKey`). Nil where the
    /// person's own environment decides already, as in Terminal. One that is listed and can't be read isn't passed over: the chat would go on
    /// with another account, and somebody else would pay.
    nonisolated static func ownKey(for plan: Plan) async throws -> String? {
        guard AgentOwnKey.isHandedOver(to: plan.kind), !AgentOwnKey.isDecided(for: plan.kind, by: plan.environment ?? [:]),
              await AgentCredentials.shared.ownKeyInfo(of: plan.kind) != nil else { return nil }
        guard let key = await AgentCredentials.shared.ownKey(of: plan.kind) else {
            throw AgentChatError.launchFailed("Its API key couldn't be read from your Keychain. Paste it again in Settings ▸ AI Agents ▸ Your own keys.")
        }
        return key
    }

    /// `plan` with `own` in the variable its agent reads it from. (One without a variable gets it once it runs, `AgentChatLaunch.signInKey`.)
    nonisolated static func handing(_ own: String?, to plan: Plan) -> Plan {
        guard let own, let name = AgentOwnKey.variable(of: plan.kind) else { return plan }
        var plan = plan
        plan.environment = (plan.environment ?? baseEnvironment(loginPath: plan.loginPath)).merging([name: own]) { _, new in new }
        plan.savedKeys.insert(name)
        return plan
    }

    /// (OpenCode) What `AgentOpenCodeEnvironment` adds from the chat's profile's "Other AI services" (`profileID`; nothing
    /// when it's nil: never the front window's profile, which may be another one): a saved key only for
    /// a variable `inherited` (the person's own environment) doesn't set, read from the Keychain only then (reading one
    /// asks the person to confirm; one cancel stops the other reads, so a chat asks at most once), skipping a key that
    /// has expired, and the local model's address when OpenCode wouldn't find it by itself.
    nonisolated static func openCodeAdditions(inherited: [String: String], profileID: UUID?) async -> [String: String] {
        guard let profile = profileID else { return [:] }
        let store = await MainActor.run { AgentCredentials.shared.store }
        let accounts = await store.accounts(profileID: profile)
        var keys: [AgentProvider: String] = [:]
        reading: for (provider, names) in savedKeys(in: accounts, inherited: inherited) {
            for account in names {
                // Listed but not readable: the person cancelled the confirmation (or the Keychain refused). Ask no more.
                guard let credential = await store.credential(provider: provider, account: account, profileID: profile) else {
                    break reading
                }
                if !credential.secret.isEmpty {
                    keys[provider] = credential.secret
                    break
                }
            }
        }
        let localInfo = accounts.first { $0.provider == .localModel }
        let local = localInfo?.metadata["baseURL"].flatMap { AgentAccountCatalog.normalizedLocalURL($0) }
        // (Agents redesign PR 1) The address's own key, read only when one was saved with it (an address saved before
        // has none, so nothing more is read and OpenCode gets what it got before).
        var localKey: String?
        if let localInfo, localInfo.metadata["hasKey"] == "1" {
            localKey = await store.credential(provider: .localModel, account: localInfo.account, profileID: profile)?.secret
        }
        return AgentOpenCodeEnvironment.additions(inherited: inherited, keys: keys, localModel: local, localModelKey: localKey)
    }

    /// The saved keys OpenCode gets, in the order they are tried: none for a variable that is set already, and none that has expired.
    nonisolated private static func savedKeys(in accounts: [AgentAccountInfo], inherited: [String: String]) -> [(AgentProvider, [String])] {
        let now = Date()
        return AgentOpenCodeEnvironment.missingKeyProviders(inherited: inherited).compactMap { provider in
            let names = AgentAccountCatalog.keyAccounts(for: provider).filter { name in
                accounts.contains { $0.provider == provider && $0.account == name && ($0.expiresAt.map { $0 > now } ?? true) }
            }
            return names.isEmpty ? nil : (provider, names)
        }
    }

    /// Whether starting OpenCode reads a saved key (`openCodeAdditions`), which asks the person to confirm it. Finding out asks nothing. Once
    /// the agents have been looked for: before that the person's own environment isn't known.
    static func readsSavedKeys(profileID: UUID) async -> Bool {
        let inherited = agentEnvironment(login: shared.loginEnvironment, loginPath: shared.detection?.loginPath)
        let accounts = await AgentCredentials.shared.store.accounts(profileID: profileID)
        return !savedKeys(in: accounts, inherited: inherited).isEmpty || accounts.first { $0.provider == .localModel }?.metadata["hasKey"] == "1"
    }

    nonisolated static func client(for launch: AgentChatLaunch, projectFolder: URL?) -> any AgentChatClient {
        switch launch.protocolKind {
        case .acp: ACPClient(launch: launch, projectFolder: projectFolder)
        case .codexAppServer: CodexAppServerClient(launch: launch, projectFolder: projectFolder)
        }
    }

    /// The agent's working folder: the project folder (a chat without one has its own, `AgentChatFolders`), else a new empty
    /// temporary one (private, removed on close: an agent started to delete or to sum up something).
    nonisolated static func workingFolder(_ projectFolder: URL?) throws -> (URL, isTemporary: Bool) {
        if let projectFolder {
            guard AgentWorkplaceMemory.isFolder(projectFolder.path) else {
                throw AgentChatError.launchFailed("the folder \(projectFolder.lastPathComponent) isn't there any more.")
            }
            return (projectFolder, false)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agent-chat-\(UUID().uuidString.lowercased())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw AgentChatError.launchFailed("A temporary folder for the agent couldn't be made.")
        }
        return (folder, true)
    }

    /// The launch of `plan` with its environment: the person's own (`plan.environment`, as in Terminal), plus the key
    /// (when the plan delivers one) through `AgentCredentialLaunch` (the key goes in the environment of the direct child,
    /// the other credential-looking variables are removed, the arguments never hold it).
    nonisolated static func launch(plan: Plan, credential: String?, workingDirectory: URL) throws -> AgentChatLaunch {
        var base = plan.environment ?? baseEnvironment(loginPath: plan.loginPath)
        // The agent works in its chat's folder, not the folder the login shell printed from.
        for name in AgentDetector.sessionOnlyVariables { base[name] = nil }
        if base["PATH"] == nil { base["PATH"] = AgentAdapterInstaller.searchPath(plan.loginPath) }
        // (Agent setup) A program Aere installed runs with Aere's Node first on PATH (its `#!/usr/bin/env node`).
        if AgentAdapterInstaller.isAereProgram(plan.executable.path) {
            base["PATH"] = AgentAdapterInstaller.pathForAereProgram(loginPath: base["PATH"])
        }
        let delivery: AgentCredentialDelivery = plan.keyVariable.map { .environment($0) } ?? .ownLogin
        let launchPlan: AgentLaunchPlan
        do {
            launchPlan = try AgentCredentialLaunch.plan(executable: plan.executable, arguments: plan.arguments,
                                                        inheritedEnvironment: base, credential: credential, delivery: delivery)
        } catch {
            throw AgentChatError.launchFailed("The credential couldn't be passed to the agent.")
        }
        // (2026-12-29) The project's tools, which inherit the agent's environment, don't get the person's keys (`HelperProjectTool.become`).
        var environment = launchPlan.environment
        if !plan.savedKeys.isEmpty { environment["AERE_SAVED_KEYS"] = plan.savedKeys.sorted().joined(separator: ",") }
        return AgentChatLaunch(protocolKind: plan.protocolKind, executable: launchPlan.executable, arguments: launchPlan.arguments,
                               environment: environment, workingDirectory: workingDirectory,
                               deliveredKeyVariable: launchPlan.delivery == .ownLogin ? nil : plan.keyVariable, savedKeyVariables: plan.savedKeys)
    }

    nonisolated static func baseEnvironment(loginPath: String?) -> [String: String] {
        let process = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        var env: [String: String] = [
            "HOME": home,
            "PATH": loginPath ?? "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "TERM": "dumb",
            "LANG": process["LANG"] ?? "en_US.UTF-8",
        ]
        for name in ["USER", "LOGNAME", "TMPDIR", "SHELL"] { if let value = process[name] { env[name] = value } }
        return env
    }

    // MARK: MCP

    /// The per-chat MCP server name. Antigravity deduplicates a collision with the global Connect `"aere"` entry by
    /// appending a random `_<8hex>` suffix on every session/restart (probed on `agy acp` 1.6.5); other harnesses shadow
    /// or merge by name and keep `"aere"` so their browser tools aren't duplicated and saved approvals stay valid.
    nonisolated static func mcpServerName(for kind: AgentPaneAgentKind) -> String {
        kind == .antigravity ? "aere_chat" : "aere"
    }

    func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer {
        guard let keys = AgentPaneServices.keys else { throw AgentChatError.launchFailed("Aere's chat keys aren't available.") }
        let helper = AgentBridgePeerRule.embeddedHelperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw AgentChatError.launchFailed("Aere's helper isn't available in this build.")
        }
        let key = keys.issueKey(for: sessionID)
        keys.noteAgent(client, of: sessionID)
        return AgentChatMCPServer(command: helper.path, arguments: ["mcp"], environment: [
            AgentClientTokens.environmentName: key,
            // This app's own socket, and never start another Aere from the chat.
            "AERE_SOCKET": AereAppController.shared.launchOptions.agentSocketPath,
            "AERE_HELPER_NO_LAUNCH": "1",
        ])
    }
}
