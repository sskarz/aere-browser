//
//  ProjectPluginContents.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22) What a plugin's folder really has in it, read from its files. A marketplace's words
//  about a plugin are its maker's; what Aere says it brings, and what it hands to agents, comes from here.
//
//  The three agents' plugins have one shape: a manifest (`.claude-plugin/plugin.json`, `.codex-plugin/plugin.json`, or
//  Antigravity's `plugin.json`), skills in `skills/`, MCP servers in `.mcp.json` (Antigravity: `mcp_config.json`), and what
//  only Claude Code reads: commands, agents, hooks, language servers. Nothing in the folder is run to read it.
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

    /// A script that runs without anyone asking for it.
    struct Hook: Codable, Equatable, Sendable {
        /// Claude Code's name for when: "SessionStart".
        var event: String
        var command: String
    }

    var name: String?
    var version: String?
    var skills: [Skill] = []
    var servers: [Server] = []
    /// Servers Aere can't start, and why.
    var unusable: [String: String] = [:]
    var commands: [String] = []
    var agents: [String] = []
    var hooks: [Hook] = []
    var hasLanguageServers = false

    var isEmpty: Bool { skills.isEmpty && servers.isEmpty && commands.isEmpty && agents.isEmpty && hooks.isEmpty && !hasLanguageServers }

    /// The keys all of its servers need, once each.
    var keyNames: [String] {
        var seen: Set<String> = []
        return servers.flatMap(\.recipe.keyNames).filter { seen.insert($0).inserted }
    }

    static let maxServers = 10

    // MARK: Reading

    static func read(_ folder: URL) -> ProjectPluginContents {
        let reader = Reader(root: folder)
        let manifest = manifests.lazy.compactMap { reader.object($0) }.first ?? [:]
        var contents = ProjectPluginContents()
        contents.name = (manifest["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        contents.version = (manifest["version"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        contents.skills = reader.skills(["skills"] + words(manifest["skills"]))
        contents.commands = reader.texts(["commands"] + words(manifest["commands"]))
        contents.agents = reader.texts(["agents"] + words(manifest["agents"]))
        contents.hooks = reader.hooks(manifest["hooks"])
        contents.hasLanguageServers = reader.exists(".lsp.json") || manifest["lspServers"] != nil
        reader.servers(manifest["mcpServers"], into: &contents)
        return contents
    }

    static let manifests = [".claude-plugin/plugin.json", ".codex-plugin/plugin.json", "plugin.json"]

    /// "a" or ["a", "b"].
    private static func words(_ value: Any?) -> [String] { (value as? String).map { [$0] } ?? value as? [String] ?? [] }

    private struct Reader {
        let root: URL
        private var manager: FileManager { .default }

        /// A place in the plugin; nil for one outside it.
        func place(_ path: String) -> URL? {
            ProjectToolRecipe.path(path, in: root.path).map { URL(fileURLWithPath: $0) }
        }

        func exists(_ path: String) -> Bool { place(path).map { manager.fileExists(atPath: $0.path) } ?? false }

        func object(_ path: String) -> [String: Any]? {
            guard let file = place(path), let size = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? NSNumber, size.intValue < 1_000_000,
                  let data = try? Data(contentsOf: file) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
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

        func hooks(_ manifest: Any?) -> [Hook] {
            var sources = ["hooks/hooks.json", "hooks.json"].compactMap(object)
            for value in manifest as? [Any] ?? [manifest as Any] {
                if let path = value as? String { object(path).map { sources.append($0) } }
                if let object = value as? [String: Any] { sources.append(object) }
            }
            var found: [Hook] = []
            for source in sources {
                let events = source["hooks"] as? [String: Any] ?? source
                for (event, groups) in events.sorted(by: { $0.key < $1.key }) {
                    for group in groups as? [[String: Any]] ?? [] {
                        for hook in group["hooks"] as? [[String: Any]] ?? [group] {
                            guard let runs = (hook["command"] ?? hook["prompt"] ?? hook["url"]) as? String else { continue }
                            let made = Hook(event: event, command: runs)
                            if !found.contains(made) { found.append(made) }
                        }
                    }
                }
            }
            return found
        }

        // MARK: Servers

        func servers(_ manifest: Any?, into contents: inout ProjectPluginContents) {
            var sources = [".mcp.json", "mcp_config.json"].compactMap(object)
            for value in manifest as? [Any] ?? [manifest as Any] {
                if let path = value as? String { object(path).map { sources.append($0) } }
                if let object = value as? [String: Any] { sources.append(object) }
            }
            for source in sources {
                for (name, entry) in ((source["mcpServers"] as? [String: Any]) ?? source).sorted(by: { $0.key < $1.key }) {
                    guard let entry = entry as? [String: Any], !contents.servers.contains(where: { $0.name == name }) else { continue }
                    guard contents.servers.count < ProjectPluginContents.maxServers else {
                        contents.unusable[name] = "It has more than \(ProjectPluginContents.maxServers) servers."
                        continue
                    }
                    switch recipe(entry) {
                    case .success(let recipe): contents.servers.append(Server(name: name, recipe: recipe))
                    case .failure(let why): contents.unusable[name] = why.message
                    }
                }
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
                let bare = ProjectToolRecipe.filled(url, keys: Dictionary(uniqueKeysWithValues: Set(recipe.keyNames).map { ($0, "x") }), places: nil)
                guard let address = URL(string: bare), ProjectToolLaunch.isWebAddress(address), ProjectToolLaunch.mayReach(address) else {
                    return .failure(.init("Its address isn’t one Aere can use."))
                }
                return .success(recipe)
            }
            guard let command = entry["command"] as? String, !command.isEmpty else { return .failure(.init("It doesn’t say what it runs.")) }
            recipe.command = command
            recipe.arguments = entry["args"] as? [String] ?? []
            recipe.environment = texts(entry["env"]).filter { !$0.key.hasPrefix("AERE_") }
            recipe.folder = entry["cwd"] as? String
            if recipe.folder?.hasPrefix("${CLAUDE_PLUGIN_ROOT}") == true {
                recipe.folder = String(recipe.folder?.dropFirst("${CLAUDE_PLUGIN_ROOT}".count) ?? "")
            }
            return .success(recipe)
        }
    }
}
