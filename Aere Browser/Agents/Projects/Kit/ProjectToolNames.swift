//
//  ProjectToolNames.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22) A call to one of a project's tools, in the person's words: "Discord: send message" instead of
//  "mcp__discord_3f9a__send_message". Agents write such a call in their own ways; only a title that is nothing but the
//  server's name and a tool's is put in words. Anything with more in it is shown as the agent sent it.
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectToolNames {
    /// "Discord: send message", or nil when `call` isn't a call to one of the project tools Aere knows.
    /// A call on another Mac comes with that Mac's words.
    static func words(for call: AgentChatToolCall) -> String? { call.words ?? words(for: call, among: ProjectKit.known) }

    static func words(for call: AgentChatToolCall, among tools: [ProjectTool]) -> String? {
        guard !tools.isEmpty else { return nil }
        var title = call.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Antigravity: "MCP Tool send_message", with the server's name in the input.
        if title.lowercased().hasPrefix("mcp tool ") {
            let name = String(title.dropFirst("mcp tool ".count))
            guard let object = AgentPanePermissionText.strictJSONObject(call.detail ?? ""), object["ToolName"] as? String == name,
                  let server = object["ServerName"] as? String, let tool = tools.first(where: { $0.serverName == server }) else { return nil }
            return words(tool, name)
        }
        // A shell command is never one, whatever it looks like.
        guard ["", "other", "mcp", "read", "fetch", "search"].contains(call.kind.lowercased()) else { return nil }
        // Claude Code "mcp__discord_3f9a__send_message", Codex "discord_3f9a.send_message", OpenCode "discord_3f9a_send_message".
        if title.hasPrefix("mcp__") { title.removeFirst(5) }
        for tool in tools where title.hasPrefix(tool.serverName) {
            let rest = title.dropFirst(tool.serverName.count)
            for mark in ["__", "_", ".", "/", ": ", ":"] where rest.hasPrefix(mark) {
                return words(tool, String(rest.dropFirst(mark.count)))
            }
        }
        return nil
    }

    private static func words(_ tool: ProjectTool, _ name: String) -> String? {
        guard name.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$", options: .regularExpression) != nil else { return nil }
        return "\(tool.name): \(name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))"
    }
}
