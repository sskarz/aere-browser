//
//  ClaudeProjectServers.swift
//  Aere Browser
//
//  (PR MCP servers & skills, 2026-12-17) A folder's `.mcp.json` names MCP servers for everyone who works in it. Claude
//  Code in Terminal asks before it starts any the person hasn't answered for ("Use these servers?"), and only then
//  connects. A Claude Code chat in Aere asks the same with a card ("Use these servers" / "Don't") before the agent
//  starts, and records the answer where Claude Code itself does, so the agent then behaves exactly as in Terminal.
//
//  Where the answer lives (checked with Claude Code 2.1.345 on the Mac mini): the folder's own `.claude/settings.local.json`,
//  `enabledMcpjsonServers` / `disabledMcpjsonServers`. Older versions kept the same two lists in ~/.claude.json
//  `projects[<folder>]`, and 2.1.345 moves them from there into settings.local.json the next time it runs: so both are
//  read, and only settings.local.json is written. `enableAllProjectMcpServers: true` in any of Claude Code's settings files
//  answers yes for every server. The file is read, changed and written back whole in one step (a temporary file, then a
//  rename); every other key stays as it was.
//

import Foundation

nonisolated struct ClaudeProjectServer: Sendable, Equatable, Codable {
    var name: String
    /// "Runs npx -y foo" / "Connects to https://…".
    var line: String
}

nonisolated enum ClaudeProjectServers {
    /// The servers the folder's `.mcp.json` names.
    static func servers(in folder: URL) -> [ClaudeProjectServer] {
        guard let object = AgentToolsFiles.jsonObject(at: folder.appendingPathComponent(".mcp.json")),
              let servers = object["mcpServers"] as? [String: Any] else { return [] }
        return servers.keys.sorted().map { name in
            let entry = servers[name] as? [String: Any] ?? [:]
            if let url = entry["url"] as? String { return ClaudeProjectServer(name: name, line: "Connects to \(url)") }
            let words = [(entry["command"] as? String) ?? ""] + ((entry["args"] as? [String]) ?? [])
            return ClaudeProjectServer(name: name, line: "Runs " + words.filter { !$0.isEmpty }.map(AgentToolsDraft.shellQuoted).joined(separator: " "))
        }
    }

    static func localSettings(_ folder: URL) -> URL { folder.appendingPathComponent(".claude/settings.local.json") }

    /// The settings files Claude Code reads for this folder, and the old place in ~/.claude.json.
    /// `claudeDir`: Claude Code's config folder when CLAUDE_CONFIG_DIR moves it (its settings.json and .claude.json are
    /// there); else ~/.claude and ~/.claude.json.
    private static func answerSources(_ folder: URL, home: URL, claudeConfig: URL?, claudeDir: URL?) -> [[String: Any]] {
        var sources: [[String: Any]] = []
        let userSettings = (claudeDir ?? home.appendingPathComponent(".claude", isDirectory: true)).appendingPathComponent("settings.json")
        for file in [localSettings(folder), folder.appendingPathComponent(".claude/settings.json"), userSettings] {
            if let object = AgentToolsFiles.jsonObject(at: file) { sources.append(object) }
        }
        let config = claudeConfig ?? claudeDir?.appendingPathComponent(".claude.json") ?? home.appendingPathComponent(".claude.json")
        if let object = AgentToolsFiles.jsonObject(at: config), let projects = object["projects"] as? [String: Any] {
            for key in ClaudeToolsHarness.keys(for: folder) {
                if let entry = projects[key] as? [String: Any] { sources.append(entry) }
            }
        }
        return sources
    }

    /// The servers the person hasn't said yes or no to yet (empty: nothing to ask).
    static func unanswered(in folder: URL, home: URL, claudeConfig: URL? = nil, claudeDir: URL? = nil) -> [ClaudeProjectServer] {
        let servers = servers(in: folder)
        guard !servers.isEmpty else { return [] }
        let sources = answerSources(folder, home: home, claudeConfig: claudeConfig, claudeDir: claudeDir)
        if sources.contains(where: { ($0["enableAllProjectMcpServers"] as? Bool) == true }) { return [] }
        var answered: Set<String> = []
        for source in sources {
            answered.formUnion((source["enabledMcpjsonServers"] as? [String]) ?? [])
            answered.formUnion((source["disabledMcpjsonServers"] as? [String]) ?? [])
        }
        return servers.filter { !answered.contains($0.name) }
    }

    /// Records yes (`use`) or no for `names`, as Claude Code does.
    static func record(_ names: [String], use: Bool, in folder: URL) throws {
        let file = localSettings(folder)
        var object: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: file.path) {
            guard let read = AgentToolsFiles.jsonObject(at: file) else {
                throw AgentToolsFailure("Claude Code's settings in this folder (.claude/settings.local.json) aren't readable, so Aere left them alone.")
            }
            object = read
        }
        let add = use ? "enabledMcpjsonServers" : "disabledMcpjsonServers"
        let other = use ? "disabledMcpjsonServers" : "enabledMcpjsonServers"
        var list = (object[add] as? [String]) ?? []
        for name in names where !list.contains(name) { list.append(name) }
        object[add] = list
        if let others = object[other] as? [String] { object[other] = others.filter { !names.contains($0) } }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path) {
            try AgentToolsFiles.replace(file, with: data + Data("\n".utf8))
        } else {
            try (data + Data("\n".utf8)).write(to: file, options: .atomic)
        }
    }
}
