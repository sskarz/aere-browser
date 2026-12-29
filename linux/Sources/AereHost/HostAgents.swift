//
//  HostAgents.swift
//
//  (Linux host, 2026-12-23) Which agents this machine has and how each is started: the same programs, arguments and rules as on
//  the Mac (AgentPaneLauncher.swift). An agent runs as it would in the person's own terminal: with their whole login
//  environment and its own sign-in. Claude Code needs a small adapter to be talked to; where that is missing it is put into
//  `aere`'s own folder with npm, never into the system.
//

import AereAgentKit
import Foundation

nonisolated public enum HostAgentKind: String, Codable, CaseIterable, Sendable {
    // The Mac app's own names (`AgentPaneAgentKind`), in the order they are picked.
    case claude, codex, antigravity, opencode, copilot

    var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .opencode: "OpenCode"
        case .copilot: "GitHub Copilot"
        }
    }

    /// What the person types there to sign in.
    var signIn: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex login"
        case .antigravity: "agy login"
        case .opencode: "opencode auth login"
        case .copilot: "copilot login"
        }
    }
}

@MainActor
final class HostAgents {
    struct Ready: Equatable {
        var kind: HostAgentKind
        /// Nil: `claude` is here, its adapter isn't yet.
        var program: String?
        var arguments: [String]
        var protocolKind: AgentChatProtocolKind = .acp
    }

    private(set) var environment: [String: String] = ProcessInfo.processInfo.environment
    private(set) var ready: [Ready] = []
    private var looking: Task<Void, Never>?
    private var lookedAt = Date.distantPast
    private(set) var hasLooked = false
    private var installing: Task<String?, Never>?
    /// `aere`'s own copies of Claude Code's adapter.
    private static var copies: AgentAdapterCopies { AgentAdapterCopies(root: HostFiles.agents) }
    private var nextMove = Date.distantPast
    private let ownClaude = AgentOwnClaudeCode { copies }

    /// (Tests) The agents instead of the machine's own.
    var override: [Ready]?

    /// Looks at the login shell's PATH: at most once a minute, unless `now`.
    func look(now: Bool = false) async {
        if let looking { return await looking.value }
        guard now || Date().timeIntervalSince(lookedAt) > 60 else { return }
        let task = Task {
            if let override { ready = override; return }
            environment = await Self.loginEnvironment() ?? environment
            HostGit.environment = environment
            // The first look comes before the first chat: nothing runs the older copies yet.
            if !hasLooked {
                let copies = Self.copies
                await Task.detached { copies.delete(copies.leftovers()) }.value
            }
            ready = Self.found(in: environment)
            keepAdapterCurrent()
        }
        looking = task
        await task.value
        looking = nil
        lookedAt = Date()
        hasLooked = true
    }

    /// `$SHELL -l -i -c`, as the person's terminal has it, without the shell's own bookkeeping.
    private static func loginEnvironment() async -> [String: String]? {
        let own = ProcessInfo.processInfo.environment
        let shell = own["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/sh"
        let mark = "aere-\(UUID().uuidString)"
        // An interactive shell may print things of its own first, and one without a terminal may complain: only what stands between the marks counts.
        guard let answer = await HostRun.run(shell, ["-l", "-i", "-c", "printf '%s\\0' \(mark); env -0; printf '%s\\0' \(mark)"], in: HostFiles.home.path, environment: own, timeout: 15) else { return nil }
        let parts = answer.output.components(separatedBy: mark + "\0")
        guard parts.count >= 3 else { return nil }
        var found: [String: String] = [:]
        for line in parts[1].split(separator: "\0") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            found[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        for name in ["PWD", "OLDPWD", "SHLVL", "_"] { found[name] = nil }
        return found["PATH"] == nil ? nil : found
    }

    nonisolated private static func folders(_ environment: [String: String]) -> [String] {
        let home = HostFiles.home.path
        return (environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin").split(separator: ":").map(String.init)
            + [home + "/.local/bin", home + "/.opencode/bin", "/usr/local/bin"]
    }

    nonisolated static func program(_ name: String, in environment: [String: String]) -> String? {
        folders(environment).filter { $0.hasPrefix("/") }.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated private static var ownAdapter: String? {
        AgentAdapterCopies(root: HostFiles.agents).current?.program
    }

    static func found(in environment: [String: String]) -> [Ready] {
        HostAgentKind.allCases.compactMap { kind in
            func at(_ name: String) -> String? { program(name, in: environment) }
            switch kind {
            case .claude:
                if let adapter = at(AgentAdapterCopies.program) ?? ownAdapter { return Ready(kind: kind, program: adapter, arguments: []) }
                return at("claude") == nil ? nil : Ready(kind: kind, program: nil, arguments: [])
            case .codex:
                if let adapter = at("codex-acp") { return Ready(kind: kind, program: adapter, arguments: []) }
                return at("codex").map { Ready(kind: kind, program: $0, arguments: ["app-server"], protocolKind: .codexAppServer) }
            case .antigravity: return at("agy").map { Ready(kind: kind, program: $0, arguments: ["acp"]) }
            case .opencode: return at("opencode").map { Ready(kind: kind, program: $0, arguments: ["acp"]) }
            case .copilot: return at("copilot").map { Ready(kind: kind, program: $0, arguments: ["--acp", "--stdio"]) }
            }
        }
    }

    enum Failure: Error { case because(String) }

    func client(for kind: HostAgentKind, in folder: String) async throws -> any AgentChatClient {
        await look()
        if !ready.contains(where: { $0.kind == kind }) { await look(now: true) }
        guard var agent = ready.first(where: { $0.kind == kind }) else { throw Failure.because("\(kind.name) isn't installed on this machine any more.") }
        if agent.program == nil {
            if let problem = await installAdapter() { throw Failure.because(problem) }
            await look(now: true)
            guard let now = ready.first(where: { $0.kind == kind && $0.program != nil }) else { throw Failure.because("Claude Code couldn't be set up for Aere.") }
            agent = now
        }
        var environment = environment
        if kind == .claude, let own = await ownClaudeCode(for: agent) { environment[AgentOwnClaudeCode.variable] = own }
        let launch = AgentChatLaunch(protocolKind: agent.protocolKind, executable: URL(fileURLWithPath: agent.program ?? ""), arguments: agent.arguments,
                                     environment: environment, workingDirectory: URL(fileURLWithPath: folder, isDirectory: true))
        let place = URL(fileURLWithPath: folder, isDirectory: true)
        return switch agent.protocolKind {
        case .acp: ACPClient(launch: launch, projectFolder: place)
        case .codexAppServer: CodexAppServerClient(launch: launch, projectFolder: place)
        }
    }

    /// The person's own Claude Code when `aere`'s adapter is to run it: newer than the copy, and it has opened a chat.
    private func ownClaudeCode(for agent: Ready) async -> String? {
        let environment = environment
        guard let adapter = agent.program, adapter == Self.ownAdapter, environment[AgentOwnClaudeCode.variable] == nil,
              let program = Self.program("claude", in: environment) else { return nil }
        _ = await ownClaude.look(at: program) { await HostRun.run($0, ["--version"], environment: environment, timeout: 10)?.output } launch: { program, folder in
            AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: adapter), arguments: [],
                            environment: environment.merging([AgentOwnClaudeCode.variable: program]) { _, own in own }, workingDirectory: folder)
        }
        return ownClaude.used(program)
    }

    /// A chat with it didn't start.
    func forgetOwnClaudeCode() { ownClaude.forget() }

    /// The copy decides which models a chat can pick, so it follows the version Aere has checked. Chats that run keep theirs.
    private func keepAdapterCurrent() {
        guard Date() > nextMove else { return }
        nextMove = Date(timeIntervalSinceNow: 3600)
        guard Self.program(AgentAdapterCopies.program, in: environment) == nil, Self.copies.isBehind else { return }
        Task {
            if let problem = await installAdapter(timeout: 3600) {
                nextMove = Date(timeIntervalSinceNow: 86400)   // Not 160 MB every hour on a line that can't carry it.
                return HostFiles.note("Claude Code stays on its older copy: \(problem)")
            }
            await look(now: true)
        }
    }

    /// Nil: it is there now.
    private func installAdapter(timeout: TimeInterval = 300) async -> String? {
        if let installing { return await installing.value }
        let environment = environment
        let task = Task<String?, Never> {
            guard let npm = Self.program("npm", in: environment), let node = Self.program("node", in: environment) else {
                return "Claude Code needs Node.js 22 or newer on this machine to work with Aere. Install Node.js there, then write again."
            }
            let version = await HostRun.run(node, ["--version"], environment: environment, timeout: 10)?.output ?? ""
            let major = Int(version.drop { $0 == "v" }.prefix { $0.isNumber }) ?? 0
            guard major >= 22 else { return "Claude Code needs Node.js 22 or newer on this machine to work with Aere. It has \(version.trimmingCharacters(in: .whitespacesAndNewlines))." }
            guard (try? HostFiles.prepare(HostFiles.agents)) != nil, let staging = try? Self.copies.staging() else { return "Aere couldn't write to its folder on this machine." }
            defer { try? FileManager.default.removeItem(at: staging) }
            let answer = await HostRun.run(npm, Self.copies.npmArguments(into: staging), in: staging.path, environment: environment, timeout: timeout)
            guard let answer, answer.status == 0 else {
                return "Setting up Claude Code for Aere didn't finish: \(HostText.line(answer?.errors ?? "npm didn't start.", limit: 200))"
            }
            // The Claude Code that came with it, not one the person points the adapter to.
            let plain = environment.filter { $0.key != "CLAUDE_CODE_EXECUTABLE" }
            guard let new = AgentAdapterCopies.program(inStaging: staging),
                  await HostRun.run(new, AgentAdapterCopies.checkArguments, environment: plain, timeout: 60)?.status == 0,
                  (try? Self.copies.keep(staging)) != nil else { return "Claude Code arrived for Aere, but it didn't start. Write again to retry." }
            return nil
        }
        installing = task
        defer { installing = nil }
        return await task.value
    }

    /// The mode in which an agent works on its own and asks when something is risky, as new chats on the Mac start. Nil: the agent
    /// lists none, and keeps its own default. Copilot's "autopilot" asks nothing, so it isn't one.
    static func autoMode(in option: AgentChatConfigOption) -> String? {
        func edits(_ text: String) -> Bool { text.contains("accept") || text.contains("edit") }
        let choices = option.choices.filter { !$0.value.hasPrefix(AgentModeLook.ownProfile) }
        return (choices.first { words($0).contains("auto") && !words($0).contains("autopilot") && !edits(words($0)) } ?? choices.first { edits(words($0)) && !words($0).contains("plan") })?.value
    }

    /// The mode in which it only plans.
    static func planMode(in option: AgentChatConfigOption) -> String? { option.choices.first { !$0.value.hasPrefix(AgentModeLook.ownProfile) && words($0).contains("plan") }?.value }

    static func modes(in options: [AgentChatConfigOption]) -> AgentChatConfigOption? {
        options.first { $0.category == "mode" && !$0.isBoolean && !$0.choices.isEmpty }
    }

    private static func words(_ choice: AgentChatConfigOption.Choice) -> String { (choice.value + " " + choice.name).lowercased() }
}
