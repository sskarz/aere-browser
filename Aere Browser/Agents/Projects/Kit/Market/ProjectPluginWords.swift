//
//  ProjectPluginWords.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) What Aere says about a plugin, from what is really in its files: what it brings, what each
//  agent has of it, what it runs, and where its keys go.
//

import Foundation

nonisolated enum ProjectPluginWords {
    private static func count(_ number: Int, _ one: String, _ many: String? = nil) -> String { "\(number) \(number == 1 ? one : many ?? one + "s")" }

    private static func list(_ parts: [String]) -> String { parts.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }

    /// What only Claude Code has a use for.
    private static func extras(_ contents: ProjectPluginContents) -> [String] {
        var parts: [String] = []
        if !contents.commands.isEmpty { parts.append(count(contents.commands.count, "command")) }
        if !contents.agents.isEmpty { parts.append(count(contents.agents.count, "helper agent")) }
        if contents.hasLanguageServers { parts.append("code checking") }
        return parts
    }

    /// "Tools, 4 skills and 6 commands"
    static func brings(_ contents: ProjectPluginContents) -> String {
        var parts = contents.servers.isEmpty ? [] : ["tools"]
        if !contents.skills.isEmpty { parts.append(count(contents.skills.count, "skill")) }
        parts += extras(contents)
        if parts.isEmpty, !contents.hooks.isEmpty { parts.append(count(contents.hooks.count, "script")) }
        let words = list(parts)
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Each agent, and what it has of the plugin in this project.
    static func agents(_ contents: ProjectPluginContents) -> [(name: String, has: String)] {
        let shared = [contents.servers.isEmpty ? nil : "tools", contents.skills.isEmpty ? nil : "skills"].compactMap { $0 }
        let hasMore = !extras(contents).isEmpty || !contents.hooks.isEmpty
        func words(_ parts: [String]) -> String {
            let text = parts.isEmpty ? "nothing: it is made for Claude Code" : list(parts)
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        let others = words(shared)
        return [("Claude Code", hasMore ? "Everything" : others), ("Codex", others), ("Antigravity", others), ("OpenCode", others)]
    }

    /// Where its tools are: "Connects to mcp.notion.com", "Runs npx on this Mac".
    static func places(_ contents: ProjectPluginContents, on mac: String = "this Mac") -> String {
        var hosts: [String] = [], programs: [String] = []
        for server in contents.servers {
            if server.recipe.isWeb {
                let host = server.recipe.host ?? "the address you give it"
                if !hosts.contains(host) { hosts.append(host) }
            } else {
                let program = server.recipe.command ?? ""
                let words = program.contains("/") || program.contains("$") ? "a program of its own" : program
                if !programs.contains(words) { programs.append(words) }
            }
        }
        var parts: [String] = []
        if !hosts.isEmpty { parts.append("connects to \(list(hosts))") }
        if !programs.isEmpty { parts.append("runs \(list(programs)) on \(mac)") }
        let words = parts.joined(separator: ", ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// The servers only the agent itself can start: "Also starts maps and search."
    static func others(_ contents: ProjectPluginContents) -> String? {
        contents.unusable.isEmpty ? nil : "Also starts \(list(contents.unusable.keys.sorted()))"
    }

    /// "Uses github and slack from ChatGPT"
    static func apps(_ contents: ProjectPluginContents) -> String? {
        contents.apps.map { "Uses \(list($0)) from ChatGPT" }
    }

    /// When its scripts run by themselves: "Each time a chat starts and before a tool is used."
    static func scripts(_ contents: ProjectPluginContents) -> String? {
        times(contents).map { "In Claude Code chats of this project, \($0)." }
    }

    /// All of it in a few words: "connects to mcp.notion.com, runs a script by itself when a chat starts"
    static func byItself(_ contents: ProjectPluginContents) -> String {
        let places = places(contents)
        return [places.isEmpty ? nil : places.prefix(1).lowercased() + places.dropFirst(),
                contents.unusable.isEmpty ? nil : "starts \(list(contents.unusable.keys.sorted()))",
                times(contents).map { "runs a script by itself \($0)" }].compactMap { $0 }.joined(separator: ", ")
    }

    /// "when a chat starts and before the agent does something"
    static func times(_ contents: ProjectPluginContents) -> String? {
        guard !contents.hooks.isEmpty else { return nil }
        let known = ["SessionStart": "when a chat starts", "SessionEnd": "when a chat ends", "UserPromptSubmit": "when you send a message",
                     "PreToolUse": "before the agent does something", "PostToolUse": "after the agent does something", "Stop": "when the agent finishes",
                     "SubagentStop": "when a helper agent finishes", "PreCompact": "before a long chat is shortened", "Notification": "when the agent needs you",
                     ProjectPluginContents.Hook.monitor: "all the time a chat is open", ProjectPluginContents.Hook.module: "all the time a chat is open",
                     ProjectPluginContents.Hook.languageServer: "when the agent works on code",
                     ProjectPluginContents.Hook.inUse: "while one of its skills or helper agents is used",
                     ProjectPluginContents.Hook.programs: "when the agent runs a command by one of its names",
                     ProjectPluginContents.Hook.fetched: "when Antigravity fetches programs for it",
                     ProjectPluginContents.Hook.connecting: "when its tools are connected to",
                     ProjectPluginContents.Hook.statusLine: "while a helper agent works"]
        var times: [String] = []
        for hook in contents.hooks {
            let time = known[hook.event] ?? "at other times"
            if !times.contains(time) { times.append(time) }
        }
        return list(times)
    }

    /// All of it, a line each: "SessionStart: node start.js".
    static func runs(_ contents: ProjectPluginContents) -> String {
        contents.hooks.map { hook in
            let when = switch hook.event {
            case ProjectPluginContents.Hook.monitor: "Beside every chat"
            case ProjectPluginContents.Hook.module: "Inside Claude Code"
            case ProjectPluginContents.Hook.languageServer: "Code checking"
            case ProjectPluginContents.Hook.inUse: "Scripts of its own, in"
            case ProjectPluginContents.Hook.programs: "A command called"
            case ProjectPluginContents.Hook.fetched: "Programs Antigravity fetches"
            case ProjectPluginContents.Hook.connecting: "To connect"
            case ProjectPluginContents.Hook.statusLine: "Beside a helper agent"
            default: hook.event
            }
            return "\(when): \(hook.command)"
        }.joined(separator: "\n")
    }

    /// What the person is asked for: its maker's word for it, or its name.
    static func ask(_ name: String, in contents: ProjectPluginContents) -> String {
        contents.asks?[name].flatMap { $0.title.isEmpty ? nil : $0.title } ?? name
    }

    /// Its maker's words about it, then what Aere knows: "Create one in Settings. Only api.example.com gets it."
    static func help(_ name: String, in contents: ProjectPluginContents) -> String {
        [contents.asks?[name]?.help ?? "", isAddress(name, in: contents) ? "Its tools are there." : use(of: name, in: contents),
         isOptional(name, in: contents) ? "You can leave it empty." : ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Whether it is where its server is, and nothing else: not a key.
    static func isAddress(_ name: String, in contents: ProjectPluginContents) -> Bool {
        let users = contents.servers.map(\.recipe).filter { $0.uses(of: name) > 0 }
        return !users.isEmpty && users.allSatisfy { $0.addressName == name && $0.uses(of: name) == 1 }
    }

    /// Whether everything that would be given it can do without.
    static func isOptional(_ name: String, in contents: ProjectPluginContents) -> Bool {
        contents.servers.map(\.recipe).filter { $0.uses(of: name) > 0 }.allSatisfy { $0.optional?.contains(name) == true }
    }

    /// Where the key called `name` goes: "Only api.githubcopilot.com gets it."
    static func use(of name: String, in contents: ProjectPluginContents) -> String {
        let users = contents.servers.filter { $0.recipe.keyNames.contains(name) }.map { server in
            server.recipe.isWeb ? server.recipe.host ?? "the address you give it"
                : ((server.recipe.command ?? "its program") as NSString).lastPathComponent
        }
        return users.isEmpty ? "" : "Only \(list(Array(Set(users)).sorted())) gets it."
    }

    // MARK: In the Context tab

    /// Its row's two lines, and whether something is wrong.
    static func row(_ plugin: ProjectPlugin, tools: [ProjectTool], hasUpdate: Bool, isSigningIn: Bool = false) -> (line: String, detail: String, hasProblem: Bool) {
        let detail = "From \(plugin.market.name) · this project only" + (tools.contains { $0.signIn?.isDone == true } ? " · signed in" : "")
        guard plugin.isOn else { return ("Off · chats don’t load it", detail, false) }
        if isSigningIn { return ("Waiting for you to sign in…", detail, false) }
        if tools.contains(where: { $0.signIn?.isWanted == true }) { return ("Sign in to use \(tools.count == 1 ? "it" : "all of it")", detail, true) }
        if let tool = tools.first(where: { $0.problem != nil }), let problem = tool.problem {
            return ("Its tools couldn’t start: \(problem)", detail, true)
        }
        var line = brings(plugin.contents)
        let counts = tools.compactMap(\.toolCount)
        if !counts.isEmpty, counts.count == tools.count, line.hasPrefix("Tools") {
            line = count(counts.reduce(0, +), "tool") + line.dropFirst("Tools".count)
        }
        return (hasUpdate ? "\(line) · update available" : line, detail, false)
    }
}
