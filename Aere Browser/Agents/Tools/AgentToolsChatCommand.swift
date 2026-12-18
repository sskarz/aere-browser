//
//  AgentToolsChatCommand.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) "/mcp" in a chat opens the agent's "Tools & skills" (`AgentToolsSheetController`)
//  with the chat's folder, as the agent's own /mcp does in its terminal. Only when the agent didn't list a /mcp of its
//  own (then its own one runs, as in Terminal), and only the bare word: "/mcp add …" goes to the agent like any message.
//  OpenCode's terminal calls it "/mcps", so that works too for OpenCode.
//
//  Kept apart from the "/" menu (AgentPaneController, "Slash commands") so a table of Aere's own commands can take it over.
//

import AereAgentKit
import Foundation

nonisolated enum AgentToolsChatCommand {
    /// The words that open Tools & skills for `kind`.
    static func names(for kind: AgentPaneAgentKind) -> [String] {
        guard AgentToolsServices.kinds.contains(kind) else { return [] }
        return kind == .opencode ? ["mcp", "mcps"] : ["mcp"]
    }

    /// Whether sending `text` opens Tools & skills instead of going to the agent.
    static func opensTools(_ text: String, kind: AgentPaneAgentKind, agentCommands: [AgentChatCommand]) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("/") else { return false }
        let word = String(trimmed.dropFirst())
        guard names(for: kind).contains(word) else { return false }
        return !agentCommands.contains { $0.name.lowercased() == word }
    }
}
