//
//  AgentPaneContracts.swift
//  Aere Browser
//
//  (M18 Phase 5) The seam between the two halves of the Agent pane:
//    - the launch side (`Agents/Pane/Launch/`, `Aere AgentKit/` clients, the bridge's per-chat keys): which agent
//      programs can be started, how, and how a chat's MCP connection is tied to its session;
//    - the pane side (`Agents/Pane/UI/`, `BrowserShell/`): the docked pane, the chat model, context chips, Watch
//      mode, the permission card.
//  The pane side reads only what is declared here (and `AgentChatContracts.swift` in AereAgentKit).
//
//  Idle rule: nothing here runs while `aere.agents.enabled` is off or no pane is open: no process, no timer, no
//  detector run. `AgentPaneServices` slots are set by `install()` functions at launch, which only assign closures.
//

import AereAgentKit
import Foundation

/// Agent programs the pane can start.
nonisolated enum AgentPaneAgentKind: String, Sendable, Codable, CaseIterable {
    /// `claude-agent-acp` (the user's own Claude Code login, or an Anthropic key from Settings ▸ Agents ▸ Accounts).
    case claude
    /// `codex app-server` (the user's own Codex login), or `codex-acp` when that adapter is installed.
    case codex
    /// Google's Antigravity CLI, `agy acp` (it replaced the deprecated Gemini CLI); the user's own Google sign-in.
    case antigravity
    /// `copilot --acp --stdio`.
    case copilot
    /// (2026-12-13) `opencode acp`: local models (Ollama, LM Studio) and API keys no other agent runs.
    case opencode
}

extension AgentPaneAgentKind {
    /// Reads "gemini" (the Gemini CLI row before Antigravity replaced it) as `.antigravity`.
    nonisolated init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "gemini" { self = .antigravity; return }
        guard let kind = AgentPaneAgentKind(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown agent \(raw)"))
        }
        self = kind
    }
}

/// One row of the pane's agent picker.
nonisolated struct AgentPaneAgentChoice: Sendable, Equatable, Identifiable {
    var kind: AgentPaneAgentKind
    /// For people: "Claude Code", "Codex", "Antigravity", "GitHub Copilot", "OpenCode".
    var displayName: String
    /// Ready to start (its program was found).
    var isAvailable: Bool
    /// Why not, in one line ("claude-agent-acp isn't installed", "Not on this Mac yet. Press to install it").
    var unavailableReason: String?
    /// Models the picker may offer (empty = the agent's default only).
    var models: [String]
    /// Not ready yet, but one press of its button sets it up (Claude Code without its chat adapter): the button stays
    /// enabled and runs `AgentPaneLaunching.setUp(_:)` before the chat starts.
    var needsSetup: Bool = false
    /// (Agent setup, beta 20) The setup installs the agent itself (it isn't on this Mac), not just a missing part.
    /// Onboarding only finishes setups of agents people already have; installing a new one always takes a press.
    var setupInstallsAgent: Bool = false

    var id: String { kind.rawValue }
}

/// Builds clients for the pane (implemented by `Agents/Pane/Launch/`).
@MainActor
protocol AgentPaneLaunching: AnyObject {
    /// Detection through `AgentDetector` (login-shell PATH; run when the picker opens, cached for the pane's life).
    func choices() async -> [AgentPaneAgentChoice]
    /// One-time setup for a choice with `needsSetup` (installs Claude Code's chat adapter into Aere's own folder). Throws
    /// with one sentence for people. Detection is read again afterwards, so the next `choices()` sees the result.
    func setUp(_ kind: AgentPaneAgentKind) async throws
    /// The same, with plain one-line progress ("Downloading Node.js… 40%", "Downloading Antigravity… 40%"). A setup already
    /// running for `kind` is joined, not started twice.
    func setUp(_ kind: AgentPaneAgentKind, progress: @escaping @MainActor (String) -> Void) async throws
    /// (2026-12-16) How `kind` signs in from Aere's sign-in sheet (`AgentSignInSheetController`): its own program, as its
    /// chats run it. Nil when it isn't on this Mac.
    func signInRoute(_ kind: AgentPaneAgentKind) async -> AgentSignInRoute?
    /// A new, not yet started client for `kind`. Throws `AgentChatError.launchFailed` with a one-line reason.
    /// `profileID` is the chat's own profile: saved keys are read from it only (none when it's nil), never from the
    /// front window's.
    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?) throws -> any AgentChatClient
    /// (Project skills and instructions) The same for a chat of a project with a kit of its own: OpenCode is told of it in
    /// its environment. A default leaves it out.
    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?,
                    kit: ProjectChatKit) throws -> any AgentChatClient
    /// (Project skills and instructions) Why `kind`, as it is on this Mac, can't be given a project's own skills and
    /// instructions, in a sentence (nil: it can).
    func projectKitProblem(_ kind: AgentPaneAgentKind) -> String?
    /// Aere's MCP server entry for a chat whose session is `sessionID`: the embedded `aere` helper with that chat's
    /// key (`AgentPaneSessionKeying.issueKey`) in `AERE_CLIENT_TOKEN`. The key works only under `client`'s program.
    func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?) throws -> AgentChatMCPServer
    /// (Agents redesign, PR 1) Forgets the cached detection (a default does nothing).
    func forgetDetection()
    /// (PR agent commands) Whether a program of one of `kinds` (agents not found before) is on this Mac now: a cheap look
    /// at files on the login PATH, no shell. A default says no.
    func hasNewAgentPrograms(_ kinds: [AgentPaneAgentKind]) async -> Bool
    /// The person has a program of their own for `kind`, which "Update" updates. A default says no.
    func hasOwnProgram(_ kind: AgentPaneAgentKind) -> Bool
    /// The files a chat with `kind` would be started from now. Nil when that isn't known; a default never knows.
    func programStamp(for kind: AgentPaneAgentKind) -> AgentProgramStamp?
}

extension AgentPaneLaunching {
    /// Aere's MCP server entry named for `kind` (Antigravity uses `"aere_chat"` so it doesn't collide with global `"aere"`).
    func mcpServer(for sessionID: AgentSessionID, of client: (any AgentChatClient)?, kind: AgentPaneAgentKind) throws -> AgentChatMCPServer {
        var server = try mcpServer(for: sessionID, of: client)
        server.name = AgentPaneLauncher.mcpServerName(for: kind)
        return server
    }
    func makeClient(for kind: AgentPaneAgentKind, model: String?, projectFolder: URL?, profileID: UUID?,
                    kit: ProjectChatKit) throws -> any AgentChatClient {
        try makeClient(for: kind, model: model, projectFolder: projectFolder, profileID: profileID)
    }
    func projectKitProblem(_ kind: AgentPaneAgentKind) -> String? {
        kind == .copilot ? "\(AereAgent(kind: kind).displayName) can't load a project's own skills and instructions yet." : nil
    }

    func setUp(_ kind: AgentPaneAgentKind, progress: @escaping @MainActor (String) -> Void) async throws {
        try await setUp(kind)
    }
    /// (Agents redesign, PR 1) Settings ▸ AI Agents ▸ "Check again": the next `choices()` looks for the agents again.
    func forgetDetection() {}
    func hasNewAgentPrograms(_ kinds: [AgentPaneAgentKind]) async -> Bool { false }
    func hasOwnProgram(_ kind: AgentPaneAgentKind) -> Bool { false }
    func programStamp(for kind: AgentPaneAgentKind) -> AgentProgramStamp? { nil }

    func signInRoute(_ kind: AgentPaneAgentKind) async -> AgentSignInRoute? { AgentPaneServices.testSignInRoute?(kind) }

    /// (Agent setup, onboarding) Finishes, in the background, the setup of every agent this Mac already has that isn't
    /// fully set up (Claude Code without its chat adapter, and Node.js when it's missing). Never installs a new agent.
    func setUpAgentsAlreadyHere() async {
        for choice in await choices() where choice.needsSetup && !choice.isAvailable && !choice.setupInstallsAgent {
            try? await setUp(choice.kind)
        }
    }
}

/// Per-chat MCP keys (implemented next to `AgentClientTokens` in `Agents/Bridge/Consent/`). A helper whose hello
/// carries a pane key is attached to that chat's already open `AgentSession`: no consent card (the user started the
/// chat), the session's grants, safety and audit apply exactly as for any MCP client. Keys live in memory only
/// (never in defaults or on disk), are single-session, and are revoked (open connections ended) when the chat closes.
@MainActor
protocol AgentPaneSessionKeying: AnyObject {
    /// A fresh key for `session` (replaces an earlier one of the same session).
    func issueKey(for session: AgentSessionID) -> String
    /// Whose program may use the session's key.
    func noteAgent(_ client: (any AgentChatClient)?, of session: AgentSessionID)
    /// Drops the session's key and ends MCP connections that came in with it.
    func revokeKey(for session: AgentSessionID)
}

@MainActor
enum AgentPaneServices {
    static var launcher: (any AgentPaneLaunching)?
    static var keys: (any AgentPaneSessionKeying)?
    /// (Tests) When set, every `makeClient` starts this launch instead (the fake ACP agent script in the test bundle),
    /// whatever kind was picked. Reset in `tearDown`.
    static var testLaunchOverride: (@MainActor (AgentPaneAgentKind) -> AgentChatLaunch?)?
    /// (Tests) Picker rows returned instead of running the detector.
    static var testChoicesOverride: [AgentPaneAgentChoice]?
    /// (Tests) Runs instead of a real setup (no npm); throw to test the failure path.
    static var testSetUpOverride: (@MainActor (AgentPaneAgentKind) async throws -> Void)?
    /// (Tests) How the sign-in sheet reaches an agent (the fake sign-in agent), instead of the real program.
    static var testSignInRoute: (@MainActor (AgentPaneAgentKind) -> AgentSignInRoute?)?

    static func resetForTests() {
        testLaunchOverride = nil
        testChoicesOverride = nil
        testSetUpOverride = nil
        testSignInRoute = nil
        AgentNewVersions.resetForTests()
        AereAgentRoster.lastSeen = nil
        // (Session history) No test reopens another test's chat.
        AgentPaneLastChat.clear()
        // (Agents redesign PR 2) Nor sees another test's Recent, agent used last or signed-out agents.
        AgentPaneRecentChats.clear()
        // (2026-12-16) Nor another test's closed or deleted chats.
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneClosedChats.defaultsKey)
        AgentChatRemoval.resetForTests()
        ChatCopies.resetForTests()
        AgentChatNames.clear()
        AgentChatModes.clear()
        AgentChatProfiles.clear()
        AgentChatMacs.clear()
        AereSettings.shared.defaults.removeObject(forKey: AgentPaneLastAgent.defaultsKey)
        AgentPaneSignInMemory.clear()
    }
}
