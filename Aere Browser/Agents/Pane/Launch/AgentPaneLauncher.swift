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
//    gemini   `gemini --acp`                              ACP; ONLY with `GEMINI_API_KEY` from Settings ▸ Agents ▸ Accounts
//    copilot  `copilot --acp --stdio`                     ACP; the sign-in of its own command line tool
//
//  The child's environment is built from nothing (HOME, PATH, USER, LOGNAME, LANG, TMPDIR, SHELL, TERM): the user's
//  other variables, and any API key they hold, never reach an agent. A key Aere delivers goes in the environment of the
//  direct child only (`AgentCredentialLaunch.plan`), never in the arguments. The working directory is the chat's project
//  folder, else a fresh empty temporary folder removed when the chat closes.
//

import AereAgentKit
import Foundation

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
    /// How many times detection ran (tests: nothing runs before the picker opens, and only once).
    private(set) var detectionRuns = 0

    private init() {}

    func resetForTests() {
        detection = nil
        detectionRuns = 0
    }

    // MARK: Choices

    static let displayNames: [AgentPaneAgentKind: String] = [
        .claude: "Claude Code", .codex: "Codex", .gemini: "Gemini CLI", .copilot: "GitHub Copilot",
    ]

    func choices() async -> [AgentPaneAgentChoice] {
        if let override = AgentPaneServices.testChoicesOverride { return override }
        let found = await cachedDetection()
        let geminiKey = await hasGeminiKey()
        return AgentPaneAgentKind.allCases.map { kind in
            let name = Self.displayNames[kind] ?? kind.rawValue
            switch kind {
            case .claude:
                return Self.claudeChoice(found, name: name)
            case .codex:
                let ready = found.program("codex-acp")?.isFound == true || found.program("codex")?.isFound == true
                return AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: ready,
                                            unavailableReason: ready ? nil : "Codex isn't on this Mac", models: [])
            case .gemini:
                let installed = found.program("gemini")?.isFound == true
                let reason = !installed ? "Gemini CLI isn't on this Mac" : (geminiKey ? nil : "Add a Gemini API key in Settings ▸ AI Agents")
                return AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: installed && geminiKey,
                                            unavailableReason: reason, models: [])
            case .copilot:
                let ready = found.program("copilot")?.isFound == true
                return AgentPaneAgentChoice(kind: kind, displayName: name, isAvailable: ready,
                                            unavailableReason: ready ? nil : "GitHub Copilot CLI isn't on this Mac", models: [])
            }
        }
    }

    /// Claude Code: ready with its chat adapter (on PATH or Aere's own copy); with Claude Code but no adapter, one press
    /// sets it up; without Claude Code, nothing to set up.
    nonisolated static func claudeChoice(_ found: AgentDetection, name: String = "Claude Code") -> AgentPaneAgentChoice {
        if AgentAdapterInstaller.claudeAdapterPath(found) != nil {
            return AgentPaneAgentChoice(kind: .claude, displayName: name, isAvailable: true, unavailableReason: nil, models: [])
        }
        if found.program("claude")?.isFound == true {
            return AgentPaneAgentChoice(kind: .claude, displayName: name, isAvailable: false,
                                        unavailableReason: "Press to finish setting up (one time, about a minute)", models: [],
                                        needsSetup: true)
        }
        return AgentPaneAgentChoice(kind: .claude, displayName: name, isAvailable: false,
                                    unavailableReason: "Claude Code isn't on this Mac", models: [])
    }

    func setUp(_ kind: AgentPaneAgentKind) async throws {
        if let override = AgentPaneServices.testSetUpOverride {
            try await override(kind)
        } else {
            guard kind == .claude else { return }
            let loginPath = await cachedDetection().loginPath
            _ = try await AgentAdapterInstaller.installClaude(loginPath: loginPath)
        }
        detection = nil   // Read again: the next `choices()` sees the adapter.
    }

    private func cachedDetection() async -> AgentDetection {
        if let detection { return detection }
        detectionRuns += 1
        let result = await AgentDetector.detect(AgentSettingsHooks.resolvedDetectorEnvironment)
        detection = result
        return result
    }

    /// Whether a Gemini key is stored for the front profile (the list never reads a secret).
    private func hasGeminiKey() async -> Bool {
        guard let target = AgentCredentials.shared.target() else { return false }
        let accounts = await AgentCredentials.shared.accounts(profileID: target.id)
        return accounts.contains { $0.provider == .gemini }
    }

    // MARK: Clients

    /// What to run for `kind`, from the cached detection (nil when the program wasn't found).
    struct Plan: Sendable, Equatable {
        var kind: AgentPaneAgentKind
        var protocolKind: AgentChatProtocolKind
        var executable: URL
        var arguments: [String]
        /// The environment variable a stored key is delivered in (Gemini), or nil.
        var keyVariable: String?
        var loginPath: String?
    }

    func plan(for kind: AgentPaneAgentKind) -> Plan? {
        guard let detection else { return nil }
        func path(_ name: String) -> URL? { detection.program(name)?.path.map { URL(fileURLWithPath: $0) } }
        switch kind {
        case .claude:
            return AgentAdapterInstaller.claudeAdapterPath(detection).map { URL(fileURLWithPath: $0) }.map { Plan(kind: kind, protocolKind: .acp, executable: $0, arguments: [], keyVariable: nil, loginPath: detection.loginPath) }
        case .codex:
            if let adapter = path("codex-acp") {
                return Plan(kind: kind, protocolKind: .acp, executable: adapter, arguments: [], keyVariable: nil, loginPath: detection.loginPath)
            }
            return path("codex").map { Plan(kind: kind, protocolKind: .codexAppServer, executable: $0, arguments: ["app-server"], keyVariable: nil, loginPath: detection.loginPath) }
        case .gemini:
            return path("gemini").map { Plan(kind: kind, protocolKind: .acp, executable: $0, arguments: ["--acp"], keyVariable: "GEMINI_API_KEY", loginPath: detection.loginPath) }
        case .copilot:
            return path("copilot").map { Plan(kind: kind, protocolKind: .acp, executable: $0, arguments: ["--acp", "--stdio"], keyVariable: nil, loginPath: detection.loginPath) }
        }
    }

    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?) throws -> any AgentChatClient {
        if let launch = AgentPaneServices.testLaunchOverride?(kind) {
            return track(Self.client(for: launch, projectFolder: projectFolder))
        }
        guard let plan = plan(for: kind) else {
            let name = Self.displayNames[kind] ?? kind.rawValue
            throw AgentChatError.launchFailed("\(name) isn't installed (or the agent list hasn't been read yet).")
        }
        return track(AgentPaneDeferredClient {
            var credential: String?
            if plan.keyVariable != nil {
                let (store, profile) = await MainActor.run { (AgentCredentials.shared.store, AgentCredentials.shared.target()?.id) }
                if let profile {
                    credential = await store.credential(provider: .gemini, account: AgentAccountCatalog.defaultAccount, profileID: profile)?.secret
                }
                guard let credential, !credential.isEmpty else {
                    throw AgentChatError.notSignedIn("Add a Gemini API key in Settings ▸ Agents ▸ Accounts.")
                }
            }
            let (folder, isTemporary) = try Self.workingFolder(projectFolder)
            let launch = try Self.launch(plan: plan, credential: credential, workingDirectory: folder)
            let client = Self.client(for: launch, projectFolder: projectFolder)
            return AgentPaneDeferredClient.Resolved(client: client) {
                if isTemporary { try? FileManager.default.removeItem(at: folder) }
            }
        })
    }

    nonisolated static func client(for launch: AgentChatLaunch, projectFolder: URL?) -> any AgentChatClient {
        switch launch.protocolKind {
        case .acp: ACPClient(launch: launch, projectFolder: projectFolder)
        case .codexAppServer: CodexAppServerClient(launch: launch, projectFolder: projectFolder)
        }
    }

    /// The agent's working folder: the project folder, else a new empty temporary one (private, removed on close).
    nonisolated static func workingFolder(_ projectFolder: URL?) throws -> (URL, isTemporary: Bool) {
        if let projectFolder { return (projectFolder, false) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aere-agent-chat-\(UUID().uuidString.lowercased())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw AgentChatError.launchFailed("A temporary folder for the agent couldn't be made.")
        }
        return (folder, true)
    }

    /// The launch of `plan` with its environment: built from nothing, plus the key (when the plan delivers one) through
    /// `AgentCredentialLaunch` (the key goes in the environment of the direct child, the other credential-looking
    /// variables are removed, the arguments never hold it).
    nonisolated static func launch(plan: Plan, credential: String?, workingDirectory: URL) throws -> AgentChatLaunch {
        let base = baseEnvironment(loginPath: plan.loginPath)
        let delivery: AgentCredentialDelivery = plan.keyVariable.map { .environment($0) } ?? .ownLogin
        let launchPlan: AgentLaunchPlan
        do {
            launchPlan = try AgentCredentialLaunch.plan(executable: plan.executable, arguments: plan.arguments,
                                                        inheritedEnvironment: base, credential: credential, delivery: delivery)
        } catch {
            throw AgentChatError.launchFailed("The credential couldn't be passed to the agent.")
        }
        return AgentChatLaunch(protocolKind: plan.protocolKind, executable: launchPlan.executable, arguments: launchPlan.arguments,
                               environment: launchPlan.environment, workingDirectory: workingDirectory)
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

    func mcpServer(for sessionID: AgentSessionID) throws -> AgentChatMCPServer {
        guard let keys = AgentPaneServices.keys else { throw AgentChatError.launchFailed("Aere's chat keys aren't available.") }
        let helper = AgentBridgePeerRule.embeddedHelperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw AgentChatError.launchFailed("Aere's helper isn't available in this build.")
        }
        let key = keys.issueKey(for: sessionID)
        return AgentChatMCPServer(command: helper.path, arguments: ["mcp"], environment: [
            AgentClientTokens.environmentName: key,
            // This app's own socket, and never start another Aere from the chat.
            "AERE_SOCKET": AereAppController.shared.launchOptions.agentSocketPath,
            "AERE_HELPER_NO_LAUNCH": "1",
        ])
    }
}
