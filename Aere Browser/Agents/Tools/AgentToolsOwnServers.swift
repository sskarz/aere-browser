//
//  AgentToolsOwnServers.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22, part 3 of "Build all three") The MCP servers in an agent's own user-wide settings, each with
//  everything needed to run it somewhere else: what a project's Context tab turns off for the project ("From your agents' own
//  settings") and moves into it ("Move Here").
//
//  Read from the agent's own files, without starting any server (`claude mcp list` and `agy mcp list` try each one):
//
//    Claude Code  ~/.claude.json `mcpServers`
//    Codex        `codex mcp list --json`, which only reads; ~/.codex/config.toml says which settings each server has
//    Antigravity  ~/.gemini/config/mcp_config.json `mcpServers`
//    OpenCode     its config files, `mcp.servers.<name>` or `mcp.<name>`
//
//  A server with a setting Aere doesn't know keeps it only where it is, so it isn't moved: `obstacle` says why. Keys are in
//  memory only while the card is open; they are never logged or shown.
//

import Foundation

/// A server of an agent's own, ready to be run by someone else.
nonisolated struct AgentToolsOwnServer: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    var server: AgentToolsServer
    /// Off in the agent's settings: no chat has it.
    var isOn = true
    /// The program and its arguments; empty for a web address.
    var command: [String] = []
    var url: String?
    /// Environment variables (a program) or headers (a web address).
    var keys: [String: String] = [:]
    /// Why it only works where it is, in a sentence (nil: it can run elsewhere).
    var obstacle: String?

    var name: String { server.name }
    /// What to type for it: the command line as a terminal needs it, or the address.
    var line: String { url ?? command.map(AgentToolsDraft.shellQuoted).joined(separator: " ") }

    func runsTheSame(as other: AgentToolsOwnServer) -> Bool {
        command == other.command && url == other.url && keys == other.keys
    }

    /// Never the keys.
    var description: String { "AgentToolsOwnServer(\(name), keys: \(keys.keys.sorted()))" }
    var debugDescription: String { description }
}

nonisolated extension AgentToolsHarness {
    /// An agent that has no such list.
    func ownServers() async throws -> [AgentToolsOwnServer] { [] }
}

nonisolated enum AgentToolsOwnServers {
    /// What an entry of one agent's file calls each part.
    struct Words {
        var agent: String
        var url = "url"
        var environment = "env"
        /// Settings that say nothing Aere has to carry.
        var known: Set<String> = []
        /// `type`s that mean a program, and a web address of the kind Aere's helper reaches.
        var programTypes: Set<String> = ["stdio"]
        var webTypes: Set<String> = ["http", "streamable-http", "streamableHttp"]
    }

    static let claude = Words(agent: "Claude Code")
    static let antigravity = Words(agent: "Antigravity", url: "serverUrl")
    static let openCode = Words(agent: "OpenCode", environment: "environment", programTypes: ["local"], webTypes: ["remote"])

    /// The servers of `entries`, by name.
    static func servers(_ entries: [String: Any], _ words: Words, make: (String) -> AgentToolsServer?) -> [AgentToolsOwnServer] {
        entries.keys.sorted().compactMap { name in
            guard let entry = entries[name] as? [String: Any], let server = make(name) else { return nil }
            return read(entry, server, words)
        }
    }

    static func isOff(_ entry: [String: Any]) -> Bool {
        (entry["disabled"] as? Bool) == true || (entry["enabled"] as? Bool) == false
    }

    static func read(_ entry: [String: Any], _ server: AgentToolsServer, _ words: Words) -> AgentToolsOwnServer {
        var own = AgentToolsOwnServer(server: server, isOn: !isOff(entry))
        own.url = entry[words.url] as? String ?? entry["url"] as? String
        if let line = entry["command"] as? [String] { own.command = line } else if let program = entry["command"] as? String {
            own.command = [program] + ((entry["args"] as? [String]) ?? [])
        }
        let place = own.url == nil ? words.environment : "headers"
        let keys = entry[place] as? [String: Any] ?? [:]
        own.keys = keys.compactMapValues { $0 as? String }
        own.server.isRemote = own.url != nil
        own.server.target = own.line

        let known = words.known.union(["type", "disabled", "enabled", own.url == nil ? "command" : words.url, place, "url", "args"])
        let type = entry["type"] as? String
        if own.url == nil, own.command.isEmpty {
            own.obstacle = "Aere can’t read what it runs."
        } else if let type, !(own.url == nil ? words.programTypes : words.webTypes).contains(type) {
            own.obstacle = "It connects in a way (\(type)) that Aere’s own tools can’t."
        } else if let other = entry.keys.sorted().first(where: { !known.contains($0) && !isEmpty(entry[$0]) }) {
            own.obstacle = onlyThere(other, words.agent)
        } else if own.keys.count != keys.count || ((entry["args"] as? [Any])?.count ?? 0) > ((entry["args"] as? [String])?.count ?? 0) {
            own.obstacle = "Aere can’t read all of its settings."
        }
        return checked(own, words.agent)
    }

    static func onlyThere(_ setting: String, _ agent: String) -> String { "It has a setting (\(setting)) that only \(agent) understands." }

    /// What the agent fills in by itself wouldn't be filled in elsewhere: ${TOKEN}, {env:TOKEN}, {file:~/token}.
    static func checked(_ own: AgentToolsOwnServer, _ agent: String) -> AgentToolsOwnServer {
        guard own.obstacle == nil else { return own }
        var own = own
        let texts = own.command + [own.url ?? ""] + own.keys.values
        if texts.contains(where: { $0.range(of: #"\$\{|\{env:|\{file:"#, options: .regularExpression) != nil }) {
            own.obstacle = "\(agent) fills in part of it (like ${TOKEN}) when it starts."
        }
        return own
    }

    private static func isEmpty(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: true
        case let list as [Any]: list.isEmpty
        case let object as [String: Any]: object.isEmpty
        case let text as String: text.isEmpty
        default: false
        }
    }

    // MARK: Codex

    /// `codex mcp list --json`, with the settings each server has in config.toml (nil: that couldn't be read).
    static func codex(_ list: String, settings: [String: Set<String>]?) throws -> [AgentToolsOwnServer] {
        guard let start = list.range(of: "\n[")?.upperBound ?? (list.hasPrefix("[") ? list.index(after: list.startIndex) : nil),
              let array = (try? JSONSerialization.jsonObject(with: Data(("[" + list[start...]).utf8))) as? [[String: Any]] else {
            throw AgentToolsFailure("Aere can't read Codex's list of servers.")
        }
        return array.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let transport = item["transport"] as? [String: Any] ?? [:]
            var own = AgentToolsOwnServer(server: AgentToolsServer(name: name, target: "", isRemote: false, scope: .everywhere),
                                          isOn: (item["enabled"] as? Bool) != false)
            own.url = transport["url"] as? String
            if let program = transport["command"] as? String { own.command = [program] + ((transport["args"] as? [String]) ?? []) }
            own.keys = transport["env"] as? [String: String] ?? [:]
            own.server.isRemote = own.url != nil
            own.server.target = own.line
            if own.url == nil, own.command.isEmpty {
                own.obstacle = "Aere can’t read what it runs."
            } else if let settings {
                // (Codex's own command can't add a server with headers, so one couldn't be put back.)
                let other = (settings[name] ?? ["its place in config.toml"]).subtracting(["command", "args", "env", "url", "enabled"])
                own.obstacle = other.sorted().first.map { onlyThere($0, "Codex") }
            } else {
                own.obstacle = "Aere can’t read Codex’s config.toml."
            }
            return checked(own, "Codex")
        }.sorted { $0.name < $1.name }
    }

    /// The settings of each `[mcp_servers.<name>]`; nil: which servers there are can't be read.
    static func codexSettings(_ toml: String) -> [String: Set<String>]? {
        guard let statements = try? AgentConnectTOML.statements(toml) else { return nil }
        // `mcp_servers = { … }`: what is inside isn't looked at.
        guard !statements.contains(where: { $0.path == ["mcp_servers"] && $0.kind == .key }) else { return nil }
        var found: [String: Set<String>] = [:]
        for statement in statements where statement.path.count >= 2 && statement.path[0] == "mcp_servers" {
            let name = statement.path[1]
            found[name, default: []].formUnion(statement.path.dropFirst(2).prefix(1))
            // `mcp_servers.x = { … }`: what is inside isn't looked at.
            if statement.path.count == 2, statement.kind == .key { found[name, default: []].insert("written on one line") }
        }
        return found
    }
}
