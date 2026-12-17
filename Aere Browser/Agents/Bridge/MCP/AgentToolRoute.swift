//
//  AgentToolRoute.swift
//  Aere Browser
//
//  (Lean agent tools, step 3, 2026-12-17) How an Aere chat's agent drives the browser: the `aere` command with its
//  skill, or Aere's two MCP browser tools. One route per chat, never both, so the browser isn't described twice in its
//  prompt. The graded A/B (tools/context-budget/graded-ab.mjs, PR 183) is the gate: on Claude Code the command line
//  passed as many tasks as the old 21 tools with 15% fewer tokens, the two MCP tools with 19% fewer.
//
//  The answer depends only on the chat's agent and whether that agent's `aere` skill is installed when the chat's MCP
//  server starts, so a chat's tool list stays the same all session (prompt caching).
//

import Foundation

@MainActor
enum AgentToolRoute {
    /// The agents whose Aere chats use the command line once their `aere` skill is there. Codex stays on MCP: its
    /// sandbox blocks the command line's socket. OpenCode and Copilot have no skill of Aere's yet.
    nonisolated static let commandLineKinds: Set<AgentPaneAgentKind> = [.claude, .antigravity]

    /// Tests: replaces the skill check.
    static var hasSkillOverride: ((AgentConnectTarget) -> Bool)?

    /// Whether the chat with this session drives the browser through the command line, so its MCP server leaves the
    /// browser tools out. False for anything that isn't an Aere chat.
    static func usesCommandLine(_ paneSession: AgentSessionID?) -> Bool {
        guard let paneSession, let chat = ProjectSpaces.chat(withSession: paneSession) else { return false }
        return usesCommandLine(kind: chat.choice.kind)
    }

    static func usesCommandLine(kind: AgentPaneAgentKind) -> Bool {
        guard commandLineKinds.contains(kind), let target = AereAgent(kind: kind).connectTarget else { return false }
        if let hasSkillOverride { return hasSkillOverride(target) }
        guard let connector = AgentServices.shared.connectors as? AgentConnector, connector.hasSkillNow(for: target),
              let relative = AgentConnector.skillFolder(for: target) else { return false }
        // Only a wrapper that runs this very app's helper reaches this app (a Dev build, a copy elsewhere or a wrapper
        // an older copy left would talk to another Aere, or to none): otherwise the chat keeps the MCP browser tools.
        let folder = connector.home.appendingPathComponent(relative, isDirectory: true)
        return AgentConnectRepair.wrapperCommand(folder) == connector.helperPath
    }

    /// The MCP instructions of a chat on the command line: no browser text (the skill has it), only what the server
    /// still offers.
    static let commandLineInstructions = """
    Aere Browser. Drive the browser with the `aere` command (your aere skill), not with this server. This server has \
    Aere's own tools for this chat.
    """
}
