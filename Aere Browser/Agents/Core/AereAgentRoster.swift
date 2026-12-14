//
//  AereAgentRoster.swift
//  Aere Browser
//
//  (2026-12-13, agent lists) The ONE list of coding agents Aere knows: their order, names, logos, the words people type
//  after "@", and what each can't do in a given place. Every list of agents reads it: Settings ▸ AI Agents ▸ "Your
//  agents", the Agent pane's chooser, the onboarding agents step, "@agent" in the Command Bar, "Hand to" and "Add a
//  Lead".
//
//  Why (Sanskar's report, beta): Settings and the Agent pane listed different agents, because Settings drew
//  `AgentConnectTarget.allCases` (the agents Aere can connect for browsing, i.e. write its MCP entry into) and the pane
//  `AgentPaneAgentKind.allCases` (the agents whose chats Aere can host over ACP / codex app-server), each with its own
//  names ("GitHub Copilot CLI", "GitHub Copilot").
//  (Agents redesign PR 1, 2026-12-14) Cursor is gone from the roster: Aere could only write its browsing entry, never run
//  its chats, and it is now "Grok Build". Its command line (`agent acp`) could come back later as an ACP chat agent.
//  Every agent here chats in the Agent pane (`paneKind`); some can't be connected for browsing (`connectTarget` nil).
//
//  The state is merged here too (`AereAgentRoster.merge`), from both detections at once, so the two places can't say
//  different things about the same agent:
//    • on this Mac or not: the chat detection (`AgentPaneLaunching.choices()`, the program on the login PATH or Aere's own
//      copy), the connector's config-folder check where the chat detection can't be trusted (the test host);
//    • connected or not: the connector (`AgentConnecting.targets()`), for agents Aere can connect.
//  Nothing here starts a process or changes an agent: it only reads what the two detections found.
//

import Foundation

/// A coding agent Aere knows. Raw values are the Settings identifiers (`aere.settings.agents.connectStatus.<raw>`).
nonisolated enum AereAgent: String, CaseIterable, Sendable {
    case claudeCode, codex, antigravity, copilot, opencode

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .copilot: "GitHub Copilot"
        case .opencode: "OpenCode"
        }
    }

    /// How Aere connects it for browsing (its MCP entry), nil when Aere can't.
    var connectTarget: AgentConnectTarget? {
        switch self {
        case .claudeCode: .claudeCode
        case .codex: .codex
        case .antigravity: .antigravity
        case .copilot, .opencode: nil
        }
    }

    /// How the Agent pane runs its chats.
    var paneKind: AgentPaneAgentKind {
        switch self {
        case .claudeCode: .claude
        case .codex: .codex
        case .antigravity: .antigravity
        case .copilot: .copilot
        case .opencode: .opencode
        }
    }

    init?(target: AgentConnectTarget) {
        guard let agent = Self.allCases.first(where: { $0.connectTarget == target }) else { return nil }
        self = agent
    }

    init(kind: AgentPaneAgentKind) {
        self = Self.allCases.first { $0.paneKind == kind } ?? .claudeCode
    }

    var logo: AgentBrandLogo? { AgentBrandLogo.forAgent(rawValue) }

    /// What people type after "@" (the first is the one hints suggest). Never model names.
    var words: [String] {
        switch self {
        case .claudeCode: ["claude", "claudecode", "claude-code", "cc"]
        case .codex: ["codex"]
        case .antigravity: ["antigravity", "agy", "gemini"]
        case .copilot: ["copilot", "github-copilot"]
        case .opencode: ["opencode", "open-code"]
        }
    }

    /// Said where people connect agents for browsing (Settings), nil when Aere can connect it.
    var browseLimitation: String? {
        connectTarget == nil ? "\(displayName) chats in the Agent pane, but Aere can't connect it for browsing outside Aere yet." : nil
    }

    /// Its own app (not only its command line program) can use Aere: connected without the program still counts as here.
    fileprivate var browsesWithoutItsProgram: Bool { self == .antigravity }
}

/// One agent's state, as every list shows it.
nonisolated struct AereAgentState: Equatable, Sendable {
    enum Presence: String, Sendable {
        /// Not looked for yet (or nothing could look).
        case unknown
        case notOnMac
        /// On this Mac; its chat needs a one-time setup (a missing part, or the program itself when only its app is here).
        case needsSetup
        case onMac
    }

    var presence: Presence
    /// Connected for browsing; nil when Aere can't connect this agent or doesn't know yet.
    var connected: Bool?
    /// One press of Set up installs it (Aere's own folder, no password).
    var canInstall: Bool

    /// The same word in every list (tests compare them).
    var value: String {
        switch presence {
        case .unknown: "checking"
        case .notOnMac: "notOnMac"
        case .needsSetup: connected == true ? "connectedNeedsSetup" : "needsSetup"
        case .onMac: connected.map { $0 ? "connected" : "notConnected" } ?? "ready"
        }
    }

    /// The status line, the same in every list.
    var line: String {
        switch presence {
        case .unknown: "Checking…"
        case .notOnMac: "Not on this Mac yet"
        case .needsSetup: connected == true ? "✓ Connected · chat needs setup" : "On this Mac · chat needs a one-time setup"
        case .onMac: connected.map { $0 ? "✓ Connected" : "Not connected" } ?? "✓ On this Mac"
        }
    }

    var isHere: Bool { presence == .onMac || presence == .needsSetup }
}

nonisolated struct AereAgentListing: Equatable, Sendable {
    var agent: AereAgent
    var state: AereAgentState
}

enum AereAgentRoster {
    /// Every agent with its state, in the roster's order. `choices`: the chat detection (nil: not read); `statuses`: the
    /// connector's (nil: not read, or no connector in this build). `trustsChoices` false: the chat detection can't see
    /// this Mac's programs (the test host's real launcher, which detects with an empty environment), so an agent the
    /// connector knows takes its presence from the connector; a missing part (`needsSetup`) still counts.
    nonisolated static func merge(choices: [AgentPaneAgentChoice]?, statuses: [AgentConnectTargetStatus]?,
                                  trustsChoices: Bool = true) -> [AereAgentListing] {
        AereAgent.allCases.map { agent in
            let choice = choices?.first { $0.kind == agent.paneKind }
            let status = agent.connectTarget.flatMap { target in statuses?.first { $0.target == target } }
            let connected = status?.isConnected
            var state = AereAgentState(presence: .unknown, connected: connected, canInstall: false)
            if let choice, trustsChoices || status == nil || (choice.needsSetup && !choice.setupInstallsAgent) {
                if choice.isAvailable {
                    state.presence = .onMac
                } else if choice.needsSetup && !choice.setupInstallsAgent {
                    state.presence = .needsSetup
                } else {
                    state.canInstall = choice.needsSetup && choice.setupInstallsAgent
                    // Its app is here (Antigravity without its `agy` program): here, the chat needs setup.
                    let appHere = connected == true || status?.isInstalled == true
                    state.presence = appHere && agent.browsesWithoutItsProgram ? .needsSetup : .notOnMac
                }
            } else if let status {
                state.presence = status.isInstalled ? .onMac : .notOnMac
                // (Agents redesign PR 1) Its presence came from the connector, but Aere can still install it: every agent
                // that isn't here offers the same "Set it up" (Antigravity's row had none in that case).
                if state.presence == .notOnMac, let choice { state.canInstall = choice.needsSetup && choice.setupInstallsAgent }
            }
            return AereAgentListing(agent: agent, state: state)
        }
    }

    /// The last merged list any place read (menus built at once show what was last seen).
    @MainActor static var lastSeen: [AereAgentListing]?
    /// The connector's statuses as last read (a list drawn before its own read uses them, so its words don't flip).
    @MainActor static var lastStatuses: [AgentConnectTargetStatus]?

    /// Whether the chat detection `launcher` gives can be trusted for presence (see `merge`).
    @MainActor static func trustsChoices(from launcher: (any AgentPaneLaunching)?) -> Bool {
        let options = AereLaunchOptions.current
        guard options.isXCTestHost || options.isUITesting else { return true }
        return trustsRealLauncherInTests || AgentPaneServices.testChoicesOverride != nil || !(launcher is AgentPaneLauncher)
    }

    /// Tests: take the real launcher's detection as true (it was given a fake PATH).
    @MainActor static var trustsRealLauncherInTests = false

    /// `list` merged with the connector's statuses as last read (no new read).
    @MainActor static func mergeWithLastStatuses(_ list: [AgentPaneAgentChoice]) -> [AereAgentListing] {
        merge(choices: list, statuses: AgentServices.shared.connectors == nil ? nil : lastStatuses)
    }

    /// Reads both detections (the chat one only when `choices` isn't given) and merges them. Runs nothing while Agents
    /// are off.
    @MainActor static func load(choices given: [AgentPaneAgentChoice]? = nil) async -> [AereAgentListing] {
        guard AereSettings.shared.agentsEnabled else { return merge(choices: nil, statuses: nil) }
        let launcher = AgentPaneServices.launcher
        var choices = given
        if choices == nil {
            if let override = AgentPaneServices.testChoicesOverride {
                choices = override
            } else {
                choices = await launcher?.choices()
            }
        }
        let statuses = await AgentServices.shared.connectors?.targets()
        if let statuses { lastStatuses = statuses }
        // The caller keeps it as `lastSeen` once it knows the answer isn't stale.
        return merge(choices: choices, statuses: statuses, trustsChoices: given != nil || trustsChoices(from: launcher))
    }
}
