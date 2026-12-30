//
//  ProjectPluginContents.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) What a plugin's folder really has in it, read from its files. A marketplace's words
//  about a plugin are its maker's; what Aere says it brings, and what it hands to agents, comes from here.
//
//  The three agents' plugins have one shape: a manifest (`.claude-plugin/plugin.json`, `.codex-plugin/plugin.json`, or
//  Antigravity's `plugin.json`), skills in `skills/`, MCP servers in `.mcp.json` (Antigravity: `mcp_config.json`), and what
//  only Claude Code reads: commands, agents, hooks, language servers. Nothing in the folder is run to read it. (What only
//  Antigravity reads, such as its rules and its own `hooks.json`, no agent is given.)
//

import AereAgentKit
import Foundation

nonisolated struct ProjectPluginContents: Codable, Equatable, Sendable {
    struct Skill: Codable, Equatable, Sendable {
        /// What its folder is called for an agent that is given the skill by itself.
        var id: String
        var name: String
        var summary: String
        /// From the plugin's folder ("" for a plugin that is one skill).
        var path: String
    }

    struct Server: Codable, Equatable, Sendable {
        var name: String
        var recipe: ProjectToolRecipe
    }

    /// What a plugin says about something the person has to give it.
    struct Ask: Codable, Equatable, Sendable {
        var title: String
        var help: String
    }

    /// Something that runs without anyone asking for it.
    struct Hook: Codable, Equatable, Sendable {
        /// Claude Code's name for when ("SessionStart"), or one of these.
        var event: String
        /// A program that runs along with every chat (a monitor).
        static let monitor = "Monitor"
        /// Code of its own inside Claude Code (a mod).
        static let module = "Module"
        static let languageServer = "LanguageServer"
        /// A skill, command or helper agent with scripts of its own.
        static let inUse = "InUse"
        /// Programs an agent's commands find before the Mac's own of that name (`bin`).
        static let programs = "Programs"
        /// Programs that Antigravity fetches and signs in by itself (`binaries.json`).
        static let fetched = "Fetched"
        /// A command that makes what a server asks for when it is connected to (Claude Code's `headersHelper`).
        static let connecting = "Connecting"
        /// What draws the line under a helper agent (`subagentStatusLine` in the plugin's `settings.json`).
        static let statusLine = "SubagentStatusLine"
        var command: String
    }

    var name: String?
    var version: String?
    var skills: [Skill] = []
    var servers: [Server] = []
    /// Servers Aere can't start, and why.
    var unusable: [String: String] = [:]
    /// By the name of what is asked for, where its maker has words for it.
    var asks: [String: Ask]?
    var commands: [String] = []
    var agents: [String] = []
    var hooks: [Hook] = []
    var hasLanguageServers = false
    /// The ChatGPT apps it uses (Codex, and only where the agent itself gets the plugin).
    var apps: [String]?

    var isEmpty: Bool { skills.isEmpty && servers.isEmpty && commands.isEmpty && agents.isEmpty && hooks.isEmpty && !hasLanguageServers }

    /// The keys all of its servers need, once each.
    var keyNames: [String] {
        var seen: Set<String> = []
        return servers.flatMap(\.recipe.keyNames).filter { seen.insert($0).inserted }
    }

    /// What it runs or reaches by itself and `old` doesn't (all of it without an `old`); nil: nothing. Both read in the same way.
    func more(than old: ProjectPluginContents?) -> ProjectPluginContents? {
        var more = ProjectPluginContents()
        more.servers = servers.filter { server in old?.servers.contains { $0.recipe == server.recipe } != true }
        more.unusable = unusable.filter { old?.unusable[$0.key] != $0.value }
        more.hooks = hooks.filter { old?.hooks.contains($0) != true }
        let new = (apps ?? []).filter { old?.apps?.contains($0) != true }
        more.apps = new.isEmpty ? nil : new
        return more == ProjectPluginContents() ? nil : more
    }

    /// Whether the servers that are at what was typed for `name` have an address with it.
    func isAddress(filledWith keys: [String: String], for name: String) -> Bool {
        servers.filter { $0.recipe.addressName == name }.allSatisfy { server in
            let others = Dictionary(uniqueKeysWithValues: server.recipe.keyNames.map { ($0, keys[$0] ?? "x") })
            return server.recipe.launch(keys: others, places: nil, searchPath: nil) != nil
        }
    }

    static let maxServers = 10

    // MARK: Reading

    /// Everything in `folder` an agent would load or run. Throws, in a sentence, when there is a list of it that Aere can't
    /// read: the person is to see all that would run before they add it. Each list is written again as Aere understood it, so
    /// that an agent can't read another meaning in it (a name that is there twice, say).
    /// `isAntigravity`: from its marketplace, whose plugins have files of their own that mean something to it only.
    /// `isWhole`: the agent itself gets the plugin, not a project. Then what only the agent can use is in it too: `unusable` has
    /// the servers Aere can't start, each as it is written. An agent has its own order of the plugin's manifests, and of two servers
    /// with one name: what any of them says is in it. `entry`: what the marketplace says of a plugin that has a manifest too; Claude
    /// Code adds these lists of it to the plugin's.
    static func read(_ folder: URL, isAntigravity: Bool = false, isWhole: Bool = false, entry: [String: Any] = [:]) throws -> ProjectPluginContents {
        let reader = Reader(root: folder, isAntigravity: isAntigravity, isWhole: isWhole)
        // (Google's own for its services: Antigravity fetches their programs and signs them in.)
        let fetched = isAntigravity ? reader.list("binaries.json") : nil
        if fetched != nil, !isWhole {
            throw AgentToolsFailure("It works only in Antigravity, which has programs and a sign-in of its own for it.")
        }
        var said = isWhole ? manifests.compactMap { reader.object($0) } : Array(manifests.lazy.compactMap { reader.object($0) }.prefix(1))
        if isWhole, !said.isEmpty { said.append(entry.filter { ["skills", "commands", "agents", "hooks"].contains($0.key) }) }
        let manifest = said.first ?? [:]
        func all(_ find: ([String: Any]) -> Any?) -> [Any] { said.compactMap(find).flatMap { $0 as? [Any] ?? [$0] } }
        func paths(_ key: String) -> [String] { all { $0[key] }.compactMap { $0 as? String } }
        var contents = ProjectPluginContents()
        contents.name = (manifest["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        contents.version = (manifest["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        contents.skills = reader.skills(["skills"] + paths("skills"))
        contents.commands = reader.texts(["commands"] + paths("commands"))
        for one in said {
            for name in (one["commands"] as? [String: Any] ?? [:]).keys.sorted() where !contents.commands.contains(name) { contents.commands.append(name) }
        }
        contents.agents = reader.texts(["agents"] + paths("agents"))
        let languages = reader.languageServers(all { $0["lspServers"] })
        let monitors = all { ($0["experimental"] as? [String: Any])?["monitors"] ?? $0["monitors"] }
        contents.hooks = reader.hooks(all { $0["hooks"] })
        contents.hooks += reader.monitors(monitors)
        contents.hooks += languages
        contents.hooks += reader.ownScripts()
        contents.hooks += reader.programs()
        contents.hooks += reader.statusLine()
        if let fetched { contents.hooks.append(Hook(event: Hook.fetched, command: Reader.text(fetched))) }
        contents.hasLanguageServers = !languages.isEmpty
        reader.servers(all { $0["mcpServers"] }, into: &contents)
        if isWhole { contents.apps = reader.apps(all { $0["apps"] }) }
        if let name = reader.unreadable.first {
            throw AgentToolsFailure("Aere can’t read \(name) in it, so it can’t show you everything it would run. It wasn’t added.")
        }
        try reader.writeAgain()
        return contents
    }

    static let manifests = [".claude-plugin/plugin.json", ".codex-plugin/plugin.json", "plugin.json"]

    /// "a" or ["a", "b"].
    fileprivate static func words(_ value: Any?) -> [String] { (value as? String).map { [$0] } ?? value as? [String] ?? [] }

    private final class Reader {
        let root: URL
        let isAntigravity: Bool, isWhole: Bool
        private var manager: FileManager { .default }
        /// Lists that are there and can't be read.
        private(set) var unreadable: [String] = []
        private var lists: [URL: Any] = [:]

        init(root: URL, isAntigravity: Bool, isWhole: Bool) {
            self.root = root
            self.isAntigravity = isAntigravity
            self.isWhole = isWhole
        }

        /// As it is written, on one line.
        static func text(_ value: Any) -> String {
            (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "?"
        }

        /// A place in the plugin; nil for one outside it.
        func place(_ path: String) -> URL? {
            ProjectToolRecipe.path(path, in: root.path).map { URL(fileURLWithPath: $0) }
        }

        /// What is in a list at `path`; nil when there is none.
        func list(_ path: String) -> Any? {
            guard let file = place(path), manager.fileExists(atPath: file.path) else { return nil }
            if let list = lists[file] { return list }
            guard let data = try? Data(contentsOf: file), let list = try? JSONSerialization.jsonObject(with: data) else {
                if !unreadable.contains(path) { unreadable.append(path) }
                return nil
            }
            lists[file] = list
            return list
        }

        func object(_ path: String) -> [String: Any]? { list(path) as? [String: Any] }

        func writeAgain() throws {
            for (file, list) in lists {
                try JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: file)
            }
        }

        /// The objects in `values` (themselves, or files with one), after those in `files`.
        private func objects(_ files: [String], _ values: [Any]) -> [[String: Any]] {
            var found = files.compactMap(object)
            for value in values {
                if let path = value as? String { object(path).map { found.append($0) } }
                if let object = value as? [String: Any] { found.append(object) }
            }
            return found
        }

        private func isFolder(_ url: URL) -> Bool {
            var isFolder: ObjCBool = false
            return manager.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
        }

        private func names(in folder: URL) -> [String] {
            ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }

        private func path(of url: URL) -> String {
            String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }

        // MARK: Skills

        func skills(_ places: [String]) -> [Skill] {
            var folders: [URL] = []
            for place in places.compactMap(place) {
                if manager.fileExists(atPath: place.appendingPathComponent("SKILL.md").path) { folders.append(place) } else {
                    folders += names(in: place).map { place.appendingPathComponent($0, isDirectory: true) }
                }
            }
            // A plugin that is one skill.
            if folders.isEmpty { folders = [root] }
            var skills: [Skill] = []
            for folder in folders {
                let words = AgentToolsSkills.frontMatter(folder.appendingPathComponent("SKILL.md")), path = path(of: folder)
                guard let summary = words.description, !skills.contains(where: { $0.path == path }) else { continue }
                let name = words.name ?? folder.lastPathComponent, id = ProjectSkills.folderName(name)
                guard !skills.contains(where: { $0.id == id }) else { continue }
                skills.append(Skill(id: id, name: name, summary: summary, path: path))
            }
            return skills
        }

        /// The names of the Markdown files in `places` (commands and agents).
        func texts(_ places: [String]) -> [String] {
            var found: [String] = []
            for place in places.compactMap(place) {
                let files = isFolder(place) ? (manager.enumerator(atPath: place.path)?.compactMap { $0 as? String }.sorted() ?? []) : [place.lastPathComponent]
                for file in files where file.lowercased().hasSuffix(".md") && !file.lowercased().hasSuffix("readme.md") {
                    let name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
                    if !found.contains(name) { found.append(name) }
                }
            }
            return found
        }

        // MARK: Hooks

        func hooks(_ manifest: [Any]) -> [Hook] {
            var found: [Hook] = []
            func add(_ hook: Hook) { if !found.contains(hook) { found.append(hook) } }
            // (Antigravity has its own at the top, which only it runs.)
            for source in objects(isAntigravity ? ["hooks/hooks.json"] : ["hooks/hooks.json", "hooks.json"], manifest) {
                for path in ProjectPluginContents.words(source["modules"]) { add(Hook(event: Hook.module, command: path)) }
                let events = source["hooks"] as? [String: Any] ?? source
                for (event, groups) in events.sorted(by: { $0.key < $1.key }) {
                    for group in groups as? [[String: Any]] ?? [] {
                        for hook in group["hooks"] as? [[String: Any]] ?? [group] { add(Hook(event: event, command: line(hook))) }
                    }
                }
            }
            if isAntigravity, isWhole, let own = list("hooks.json") { named(own, event: "Hook").forEach(add) }
            return found
        }

        /// Antigravity's own: groups with a name of their maker's, and in each what runs at which event. What is in a shape Aere
        /// doesn't know is as it is written, also beside what it knows.
        private func named(_ value: Any, event: String) -> [Hook] {
            if let list = value as? [Any] {
                return list.flatMap { one in one is [Any] || one is [String: Any] ? named(one, event: event) : [Hook(event: event, command: one as? String ?? Self.text(one))] }
            }
            guard let object = value as? [String: Any], !object.isEmpty else { return [] }
            if object["command"] != nil || object["prompt"] != nil || object["url"] != nil { return [Hook(event: event, command: line(object))] }
            let inside = object.sorted { $0.key < $1.key }.filter { $0.value is [Any] || $0.value is [String: Any] }
            // (One with nothing but words: "matcher", or something of its own.)
            guard !inside.isEmpty else { return [Hook(event: event, command: Self.text(object))] }
            return inside.flatMap { key, value in named(value, event: key == "hooks" ? event : key) }
        }

        /// Claude Code takes one thing that runs from a plugin's own settings.
        func statusLine() -> [Hook] {
            // (Any program may have a file of that name: one that isn't a list of settings is nothing to Claude Code either.)
            guard let file = place("settings.json"), let data = try? Data(contentsOf: file), let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let line = settings["subagentStatusLine"] else { return [] }
            lists[file] = settings
            return [Hook(event: Hook.statusLine, command: (line as? [String: Any]).map(self.line) ?? Self.text(line))]
        }

        /// The names of the ChatGPT apps in Codex's `.app.json`.
        func apps(_ manifest: [Any]) -> [String]? {
            let names = Set(objects([".app.json"], manifest).flatMap { (($0["apps"] as? [String: Any]) ?? $0).keys })
            return names.isEmpty ? nil : names.sorted()
        }

        /// What it runs, as in Terminal; one Aere has no words for, as it is written.
        private func line(_ hook: [String: Any]) -> String {
            guard let runs = (hook["command"] ?? hook["prompt"] ?? hook["url"]) as? String else { return Self.text(hook) }
            return ([runs] + (hook["args"] as? [Any] ?? []).map { AgentToolsDraft.shellQuoted("\($0)") }).joined(separator: " ")
        }

        /// Programs that run beside every chat.
        func monitors(_ manifest: [Any]) -> [Hook] {
            var entries = list("monitors/monitors.json") as? [Any] ?? []
            for value in manifest {
                if let path = value as? String { entries += list(path) as? [Any] ?? [] } else { entries.append(value) }
            }
            var found: [Hook] = []
            for entry in entries.compactMap({ $0 as? [String: Any] }) {
                let hook = Hook(event: Hook.monitor, command: line(entry))
                if !found.contains(hook) { found.append(hook) }
            }
            return found
        }

        func languageServers(_ manifest: [Any]) -> [Hook] {
            var found: [Hook] = []
            for source in objects([".lsp.json"], manifest) {
                for (_, entry) in ((source["lspServers"] as? [String: Any]) ?? source).sorted(by: { $0.key < $1.key }) {
                    guard let entry = entry as? [String: Any] else { continue }
                    let hook = Hook(event: Hook.languageServer, command: line(entry))
                    if !found.contains(hook) { found.append(hook) }
                }
            }
            return found
        }

        /// Skills, commands and helper agents that say, above their text, that scripts run while they are used.
        func ownScripts() -> [Hook] {
            let files = (manager.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []).filter { $0.lowercased().hasSuffix(".md") }.sorted()
            return files.compactMap { path in
                guard let data = try? Data(contentsOf: root.appendingPathComponent(path)) else { return nil }
                let lines = String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                guard lines.first?.trimmingCharacters(in: .whitespaces).hasSuffix("---") == true else { return nil }
                let top = lines.dropFirst().prefix { !$0.hasPrefix("---") }
                guard top.contains(where: { $0.range(of: "(^|[{,\\s\"'])hooks[\"']?\\s*:", options: .regularExpression) != nil }) else { return nil }
                return Hook(event: Hook.inUse, command: path)
            }
        }

        func programs() -> [Hook] {
            guard let bin = place("bin"), isFolder(bin) else { return [] }
            return names(in: bin).map { Hook(event: Hook.programs, command: $0) }
        }

        // MARK: Servers

        /// Words of an entry that Aere shows, or that change nothing about what runs or where it goes.
        private static let known: Set<String> = [
            "type", "url", "serverUrl", "httpUrl", "command", "args", "env", "cwd", "headers", "http_headers", "bearer_token_env_var", "authProviderType", "headersHelper",
            "variables", "name", "title", "description", "note", "timeout", "startup_timeout_sec", "tool_timeout_sec", "enabled", "disabled", "required", "oauth", "scopes",
            "enabled_tools", "disabled_tools", "alwaysLoad",
        ]

        /// Whether all that `entry` says is in its recipe.
        private static func isKnown(_ entry: [String: Any]) -> Bool {
            entry.keys.allSatisfy(known.contains) && (entry["args"] == nil || entry["args"] is [String])
        }

        func servers(_ manifest: [Any], into contents: inout ProjectPluginContents) {
            let bundles = manifest.compactMap { $0 as? String }.filter { !$0.lowercased().hasSuffix(".json") }
            for bundle in bundles { contents.unusable[(bundle as NSString).lastPathComponent] = isWhole ? bundle : "It’s a bundle, which Aere can’t open." }
            let others = manifest.filter { ($0 as? String).map { !bundles.contains($0) } ?? true }
            var sources = objects([".mcp.json", "mcp_config.json"], others)
            // (Another name for it, which Antigravity takes too, and Codex beside a `plugin.json` at the top.)
            if isAntigravity ? sources.isEmpty : isWhole && object("plugin.json") != nil { sources += objects(["mcp.json"], []) }
            func leaveOut(_ name: String, _ entry: [String: Any]) {
                let text = Self.text(entry)
                var free = name, count = 1
                while let there = contents.unusable[free], there != text {
                    count += 1
                    free = "\(name) (\(count))"
                }
                contents.unusable[free] = text
            }
            for source in sources {
                for (name, entry) in ((source["mcpServers"] as? [String: Any]) ?? source).sorted(by: { $0.key < $1.key }) {
                    // (Agents don't agree on which of two with one name counts: whole, both are there.)
                    guard let entry = entry as? [String: Any], isWhole || !contents.servers.contains(where: { $0.name == name }) else { continue }
                    guard isWhole || contents.servers.count < ProjectPluginContents.maxServers else {
                        contents.unusable[name] = "It has more than \(ProjectPluginContents.maxServers) servers."
                        continue
                    }
                    if isWhole, let helper = entry["headersHelper"] {
                        let hook = Hook(event: Hook.connecting, command: helper as? String ?? Self.text(helper))
                        if !contents.hooks.contains(hook) { contents.hooks.append(hook) }
                    }
                    if isWhole, !Self.isKnown(entry) {
                        leaveOut(name, entry)
                        continue
                    }
                    switch recipe(entry) {
                    case .success(var recipe):
                        var asks = asks(entry)
                        if isAntigravity, let why = signIn(of: name, in: &recipe, asks: &asks) {
                            if isWhole { leaveOut(name, entry) } else { contents.unusable[name] = why }
                            continue
                        }
                        // "Log level (default: info)."
                        let optional = asks.filter { ask in
                            ask.value.help.lowercased().contains("default: ") && recipe.uses(of: ask.key) > 0
                                && recipe.uses(of: ask.key) == ProjectToolRecipe(environment: recipe.environment).uses(of: ask.key)
                        }.keys.sorted()
                        if !optional.isEmpty { recipe.optional = optional }
                        guard !contents.servers.contains(where: { $0.name == name && $0.recipe == recipe }) else { continue }
                        contents.servers.append(Server(name: name, recipe: recipe))
                        if !asks.isEmpty { contents.asks = (contents.asks ?? [:]).merging(asks) { first, _ in first } }
                    case .failure(let why): if isWhole { leaveOut(name, entry) } else { contents.unusable[name] = why.message }
                    }
                }
            }
        }

        /// Antigravity's `auth.json`: how it signs in to things. One that gives the server a key of the person's is a key to ask
        /// for; one with a sign-in made for Antigravity is a reason why the server can't be used.
        private func signIn(of server: String, in recipe: inout ProjectToolRecipe, asks: inout [String: Ask]) -> String? {
            let providers = object("auth.json")?["providers"] as? [String: Any] ?? [:]
            for (_, provider) in providers.sorted(by: { $0.key < $1.key }) {
                guard let provider = provider as? [String: Any], (provider["mcpServers"] as? [String] ?? []).contains(server) else { continue }
                let given = (provider["env"] as? [String: String] ?? [:]).filter { $0.value == "{key}" && !$0.key.hasPrefix("AERE_") }.keys
                    .filter { !ProjectToolRecipe.blanks(in: "${\($0)}").allSatisfy(\.isPlace) }.sorted()
                guard provider["type"] as? String == "api_key", !recipe.isWeb, !given.isEmpty else { return "It works only in Antigravity, with a sign-in of its own." }
                for name in given where recipe.environment[name] == nil {
                    recipe.environment[name] = "${\(name)}"
                    asks[name] = Ask(title: "", help: Self.line(provider["setupInstructions"], 300))
                }
            }
            return nil
        }

        private static func line(_ value: Any?, _ limit: Int) -> String {
            let text = (value as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return text.count > limit ? text.prefix(limit - 1) + "…" : text
        }

        /// Antigravity's `variables`: [{"name": "N8N_URL", "title": "n8n address", "description": "Copy it from…"}].
        private func asks(_ entry: [String: Any]) -> [String: Ask] {
            (entry["variables"] as? [[String: Any]] ?? []).reduce(into: [:]) { asks, ask in
                guard let name = ask["name"] as? String else { return }
                asks[name] = Ask(title: Self.line(ask["title"], 60), help: Self.line(ask["description"], 300))
            }
        }

        private func recipe(_ entry: [String: Any]) -> Result<ProjectToolRecipe, AgentToolsFailure> {
            func texts(_ value: Any?) -> [String: String] {
                (value as? [String: Any] ?? [:]).compactMapValues { $0 as? String ?? ($0 as? NSNumber)?.stringValue }
            }
            var recipe = ProjectToolRecipe()
            let type = (entry["type"] as? String)?.lowercased()
            if let url = (entry["url"] ?? entry["serverUrl"] ?? entry["httpUrl"]) as? String, entry["command"] == nil {
                if type == "sse" || type == "ws" { return .failure(.init("It uses a kind of connection Aere can’t make.")) }
                recipe.url = url
                recipe.headers = texts(entry["headers"] ?? entry["http_headers"])
                // (Codex: the name of the variable the key is in.)
                if let variable = entry["bearer_token_env_var"] as? String { recipe.headers["Authorization"] = "Bearer ${\(variable)}" }
                // One with a key in its address or its headers can't also be anywhere on the plain web.
                // (A blank it starts with is a whole address.)
                var fill = Dictionary(uniqueKeysWithValues: Set(recipe.keyNames).map { ($0, "x") })
                if url.hasPrefix("${"), let first = ProjectToolRecipe.blanks(in: url).first, first.fallback == nil, !first.isPlace { fill[first.name] = "https://x.example" }
                let bare = ProjectToolRecipe.filled(url, keys: fill, places: nil)
                guard let address = URL(string: bare), ProjectToolLaunch.isWebAddress(address), ProjectToolLaunch.mayReach(address), !recipe.hasLogin else {
                    return .failure(.init("Its address isn’t one Aere can use."))
                }
                // ("https://not-setup/mcp")
                if isAntigravity, let host = address.host(), !host.contains("."), !host.contains(":"), host.lowercased() != "localhost", recipe.addressName == nil {
                    return .failure(.init("It works only in Antigravity, which sets up its address."))
                }
                if entry["authProviderType"] != nil { return .failure(.init("It works only in Antigravity, with its sign-in to Google.")) }
                return .success(recipe)
            }
            guard let command = entry["command"] as? String, !command.isEmpty else { return .failure(.init("It doesn’t say what it runs.")) }
            if command == "agy-node" { return .failure(.init("It runs on a program that only Antigravity has.")) }
            recipe.command = command
            recipe.arguments = entry["args"] as? [String] ?? []
            recipe.environment = texts(entry["env"]).filter { !$0.key.hasPrefix("AERE_") }
            recipe.folder = entry["cwd"] as? String
            if let folder = recipe.folder {
                // From the plugin's own folder; one from the chat's is left out (see `HelperProjectTool`).
                recipe.folder = ProjectToolRecipe.inPlugin(folder)
                if recipe.folder == nil, !folder.hasPrefix("${") { return .failure(.init("It starts in a folder Aere can’t find.")) }
            } else if recipe.arguments.contains(where: { $0.contains("/") && !$0.hasPrefix("/") && place($0).map { manager.fileExists(atPath: $0.path) && !isFolder($0) } == true }) {
                // ("node dist/server.js": a file of its own.)
                recipe.folder = ""
            }
            return .success(recipe)
        }
    }
}
