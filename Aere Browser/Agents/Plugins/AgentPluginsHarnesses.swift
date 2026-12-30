//
//  AgentPluginsHarnesses.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) Claude Code, Antigravity and OpenCode behind `AgentPluginsHarness`; Codex is in
//  `CodexPluginsHarness`. What an agent has a command for goes through that command. The rest is one line in its settings file,
//  the line its own documentation gives, with everything else in the file left as it is (`AgentToolsConfigEdit`).
//

import Foundation

// MARK: - Claude Code

nonisolated struct ClaudePluginsHarness: AgentPluginsHarness {
    let tools: ClaudeToolsHarness
    var kind: AgentPaneAgentKind { .claude }

    var settingsFile: URL {
        (tools.program.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? tools.program.home.appendingPathComponent(".claude", isDirectory: true)).appendingPathComponent("settings.json")
    }

    func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup {
        let answer = try await run(["list", "--json"], "list its plugins", timeout: AgentToolsCLI.listTimeout)
        let file = settingsFile
        return try await AgentToolsFiles.offMain {
            let settings = try AgentToolsFiles.ownObject(at: file)
            let off = settings["skillOverrides"] as? [String: Any] ?? [:]
            let folder = file.deletingLastPathComponent()
            return AgentPluginSetup(plugins: try Self.plugins(answer),
                                    serversOff: Set((settings["deniedMcpServers"] as? [[String: Any]] ?? []).compactMap { $0["serverName"] as? String }),
                                    skillsOff: Set(skills.filter { skill in Self.names(of: skill).contains { off[$0] as? String == "off" } }.map(\.folder.path)),
                                    extras: AgentPluginFiles.texts(in: folder.appendingPathComponent("commands", isDirectory: true), kind: .command)
                                        + AgentPluginFiles.texts(in: folder.appendingPathComponent("agents", isDirectory: true), kind: .helper)
                                        + [AgentPluginFiles.instructions(folder.appendingPathComponent("CLAUDE.md"))])
        }
    }

    func allPlugins() async throws -> [AgentPlugin] {
        try Self.plugins(try await run(["list", "--json"], "list its plugins", timeout: AgentToolsCLI.listTimeout), withProjects: true)
    }

    /// The person's own, for every folder: a project's are the project's, and "…@builtin" are parts of Claude Code itself.
    static func plugins(_ text: String, withProjects: Bool = false) throws -> [AgentPlugin] {
        guard let start = text.firstIndex(of: "["), let list = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [[String: Any]] else {
            throw AgentToolsFailure("Aere can’t read Claude Code’s list of plugins.")
        }
        return list.compactMap { item in
            guard withProjects || item["scope"] as? String == "user", let id = item["id"] as? String else { return nil }
            let folder = (item["installPath"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
            var plugin = AgentPlugin(id: id, version: item["version"] as? String, isOn: item["enabled"] as? Bool ?? true, folder: folder)
            guard plugin.marketplace != "builtin" else { return nil }
            plugin.summary = AgentPluginFiles.summary(in: folder)
            return plugin
        }
    }

    private func run(_ words: [String], _ what: String, timeout: TimeInterval = AgentToolsCLI.installTimeout) async throws -> String {
        let answer = await tools.run(tools.program, ["plugin"] + words, tools.program.workFolder, timeout)
        guard answer.succeeded else { throw AgentToolsFailure("Claude Code couldn’t \(what): \(answer.reason).") }
        return answer.output
    }

    func offer(of id: String) async -> ProjectPluginListing.Offer? {
        guard let mark = id.lastIndex(of: "@"), let known = try? await run(["marketplace", "list", "--json"], "list its marketplaces", timeout: AgentToolsCLI.listTimeout)
        else { return nil }
        let market = String(id[id.index(after: mark)...]), slug = String(id[..<mark])
        return await AgentToolsFiles.offMain { ProjectPluginCatalog.claudeOwn(Data(known.utf8), only: market)[market]?.map { $0.offers[0] }.first { $0.slug == slug } }
    }

    func install(_ pick: AgentPluginPick) async throws {
        let id = try AgentPluginRules.checked(pick.id)
        // (Its own marketplace is there once someone opened it in Claude Code; here it is added the first time.)
        if id.hasSuffix("@" + AgentPluginRules.claudeMarket) {
            let known = try await run(["marketplace", "list", "--json"], "list its marketplaces", timeout: AgentToolsCLI.listTimeout)
            if !known.contains("\"\(AgentPluginRules.claudeMarket)\"") { try await addMarketplace(ProjectPluginCatalog.claudeRepo) }
        }
        _ = try await run(["install", "--scope", "user", id], "add \(AgentPlugin(id: id).name)")
    }

    func turn(_ isOn: Bool, plugin: AgentPlugin) async throws {
        _ = try await run([isOn ? "enable" : "disable", "--scope", "user", try AgentPluginRules.checked(plugin.id)], "turn \(plugin.name) \(isOn ? "on" : "off")")
    }

    func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws {
        let id = try AgentPluginRules.checked(plugin.id)
        // (Its own copy of the marketplace first: it says which version is the newest.)
        if let market = plugin.marketplace { _ = try? await run(["marketplace", "update", try AgentPluginRules.checked(market)], "read the marketplace again") }
        _ = try await run(["update", "--scope", "user", id], "update \(plugin.name)")
    }

    func remove(_ plugin: AgentPlugin) async throws {
        _ = try await run(["uninstall", "--scope", "user", try AgentPluginRules.checked(plugin.id)], "remove \(plugin.name)")
    }

    func turn(_ isOn: Bool, server: AgentToolsServer) async throws {
        let name = server.name
        try await AgentPluginFiles.change(settingsFile) { data in
            // (Asked for twice, it is there once.)
            let without = try AgentToolsConfigEdit.removing(fromListAt: ["deniedMcpServers"], in: data) { ($0 as? [String: Any])?["serverName"] as? String == name }
            return isOn ? without : try AgentToolsConfigEdit.appending(["serverName": name], toListAt: ["deniedMcpServers"], in: without ?? data)
        }
    }

    /// A skill goes by its folder's name; one with another name in it answers to that too.
    static func names(of skill: AgentToolsSkill) -> [String] {
        let folder = skill.folder.lastPathComponent
        return folder == skill.name ? [folder] : [folder, skill.name]
    }

    func turn(_ isOn: Bool, skill: AgentToolsSkill) async throws {
        try await AgentPluginFiles.change(settingsFile) { data in
            try Self.names(of: skill).reduce(data) { data, name in
                isOn ? try AgentToolsConfigEdit.removing(["skillOverrides", name], from: data) ?? data
                    : try AgentToolsConfigEdit.setting("off", at: ["skillOverrides", name], in: data)
            }
        }
    }

    func addMarketplace(_ source: String) async throws {
        _ = try await run(["marketplace", "add", try AgentPluginRules.checked(source)], "add the marketplace")
    }
}

// MARK: - Antigravity

nonisolated struct AntigravityPluginsHarness: AgentPluginsHarness {
    let program: AgentToolsProgram
    let run: AgentToolsRunner
    var kind: AgentPaneAgentKind { .antigravity }
    var canSwitchSkills: Bool { false }

    func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup {
        let answer = try await run(["plugin", "list", "--json"], "list its plugins", timeout: AgentToolsCLI.listTimeout)
        let home = program.home.appendingPathComponent(".gemini", isDirectory: true)
        return try await AgentToolsFiles.offMain {
            var setup = AgentPluginSetup(plugins: try Self.plugins(answer))
            let servers = try AgentToolsFiles.ownObject(at: home.appendingPathComponent("config/mcp_config.json"))["mcpServers"] as? [String: Any] ?? [:]
            setup.serversOff = Set(servers.filter { ($0.value as? [String: Any]).map(AgentToolsOwnServers.isOff) == true }.keys)
            setup.extras = AgentPluginFiles.texts(in: home.appendingPathComponent("config/agents", isDirectory: true), file: "agent.md", kind: .helper)
                + [AgentPluginFiles.instructions(home.appendingPathComponent("GEMINI.md"))]
            return setup
        }
    }

    static func plugins(_ text: String) throws -> [AgentPlugin] {
        if text.contains("No plugins installed") { return [] }
        guard let start = text.firstIndex(of: "["), let list = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [[String: Any]] else {
            throw AgentToolsFailure("Aere can’t read Antigravity’s list of plugins.")
        }
        return list.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let folder = (item["path"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
            var plugin = AgentPlugin(id: name, version: item["version"] as? String, isOn: item["enabled"] as? Bool ?? true, folder: folder)
            plugin.summary = AgentPluginFiles.summary(in: folder)
            return plugin
        }
    }

    private func run(_ words: [String], _ what: String, timeout: TimeInterval = AgentToolsCLI.installTimeout) async throws -> String {
        let answer = await run(program, words, program.workFolder, timeout)
        guard answer.succeeded else { throw AgentToolsFailure("Antigravity couldn’t \(what): \(answer.reason).") }
        return answer.output
    }

    /// Its program knows its marketplace's names only inside a chat, so it is given the files the person was shown.
    func install(_ pick: AgentPluginPick) async throws {
        guard let folder = pick.folder else { throw AgentToolsFailure("Aere has no files to give Antigravity.") }
        _ = try await run(["plugin", "install", folder.path], "add \(AgentPlugin(id: pick.id).name)")
    }

    func turn(_ isOn: Bool, plugin: AgentPlugin) async throws {
        _ = try await run(["plugin", isOn ? "enable" : "disable", try AgentPluginRules.checked(plugin.id)], "turn \(plugin.name) \(isOn ? "on" : "off")")
    }

    func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws {
        try await install(pick)
        // (Installing turns it on.)
        if !plugin.isOn { try await turn(false, plugin: plugin) }
    }

    func remove(_ plugin: AgentPlugin) async throws {
        _ = try await run(["plugin", "uninstall", try AgentPluginRules.checked(plugin.id)], "remove \(plugin.name)")
    }

    func turn(_ isOn: Bool, server: AgentToolsServer) async throws {
        _ = try await run(["mcp", isOn ? "enable" : "disable", try AgentPluginRules.checked(server.name)], "turn \(server.name) \(isOn ? "on" : "off")")
    }

    /// "Bring Over from Claude Code": every plugin Claude Code has. How many came.
    func bringOverFromClaude() async throws -> Int {
        let before = try Self.plugins(try await run(["plugin", "list", "--json"], "list its plugins", timeout: AgentToolsCLI.listTimeout))
        _ = try await run(["plugin", "import", "claude"], "bring them over")
        let after = try Self.plugins(try await run(["plugin", "list", "--json"], "list its plugins", timeout: AgentToolsCLI.listTimeout))
        return Set(after.map(\.id)).subtracting(before.map(\.id)).count
    }
}

// MARK: - OpenCode

/// OpenCode has no word for a plugin that is off in every chat (its `-name` wants an ID that only the running plugin knows). One
/// that is off is taken out of its settings, and Aere remembers what stood there.
nonisolated struct OpenCodePluginsHarness: AgentPluginsHarness {
    /// An entry that was taken out: the file, the list's name in it, and the entry as JSON.
    struct Off: Codable, Equatable, Sendable {
        var file: String
        var list: String
        var entry: String
    }

    /// Where the ones that are off are kept: a file for the person alone, as an entry may have a key in it. Never in what a
    /// backup of Aere's takes along.
    struct Kept: Sendable {
        var read: @Sendable () -> [Off]
        /// Throws when it can't be kept: then nothing is taken out.
        var write: @Sendable ([Off]) throws -> Void

        static func file(_ file: URL) -> Kept {
            Kept(read: { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Off].self, from: $0) } ?? [] },
                 write: { all in
                     let manager = FileManager.default
                     guard !all.isEmpty else {
                         if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
                         return
                     }
                     let new = file.appendingPathExtension("new")
                     try? manager.removeItem(at: new)
                     try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                     guard manager.createFile(atPath: new.path, contents: try JSONEncoder().encode(all), attributes: [.posixPermissions: 0o600]) else {
                         throw AgentToolsFailure("Aere couldn’t keep what is off, so it’s still on.")
                     }
                     guard rename(new.path, file.path) == 0 else { throw AgentToolsFailure("Aere couldn’t keep what is off, so it’s still on.") }
                 })
        }

        @MainActor static var shared: Kept { file(AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Agent Plugins/opencode-off.json")) }
    }

    let tools: OpenCodeToolsHarness
    let kept: Kept
    var kind: AgentPaneAgentKind { .opencode }

    private var files: [URL] { tools.files(for: .everywhere, project: nil) }

    func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup {
        let files = files, folder = tools.configFolder, off = kept.read()
        return try await AgentToolsFiles.offMain {
            var setup = AgentPluginSetup(), denied: [String: Bool] = [:]
            for file in files {
                let settings = try AgentToolsFiles.ownObject(at: file)
                for list in Self.lists {
                    for entry in settings[list] as? [Any] ?? [] {
                        guard let module = Self.module(entry), !module.hasPrefix("-"), !module.contains("*"), !setup.plugins.contains(where: { $0.id == module }) else { continue }
                        setup.plugins.append(Self.plugin(module, isOn: true))
                    }
                }
                for server in OpenCodeToolsHarness.servers(in: settings, scope: .everywhere) where server.status == .disabled { setup.serversOff.insert(server.name) }
                for (name, isDenied) in Self.deniedSkills(settings) { denied[name] = isDenied }
            }
            for entry in off {
                guard let module = Self.object(entry.entry).flatMap(Self.module), !setup.plugins.contains(where: { $0.id == module }) else { continue }
                setup.plugins.append(Self.plugin(module, isOn: false))
            }
            setup.plugins.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            setup.skillsOff = Set(skills.filter { denied[$0.name] == true }.map(\.folder.path))
            // (The older name of each folder, too.)
            for name in ["agents", "agent"] { setup.extras += AgentPluginFiles.texts(in: folder.appendingPathComponent(name, isDirectory: true), kind: .helper) }
            for name in ["commands", "command"] { setup.extras += AgentPluginFiles.texts(in: folder.appendingPathComponent(name, isDirectory: true), kind: .command) }
            setup.extras.append(AgentPluginFiles.instructions(folder.appendingPathComponent("AGENTS.md")))
            return setup
        }
    }

    /// OpenCode 2's name for the list, and 1's.
    private static let lists = ["plugins", "plugin"]

    /// "name@version", `{"package": …}` or, in OpenCode 1, `["name", {…}]`.
    static func module(_ entry: Any) -> String? {
        entry as? String ?? (entry as? [String: Any])?["package"] as? String ?? (entry as? [Any])?.first as? String
    }

    private static func object(_ text: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) }

    private static func plugin(_ module: String, isOn: Bool) -> AgentPlugin {
        let isFile = module.hasPrefix(".") || module.hasPrefix("/") || module.hasPrefix("file:"), name = isFile ? module : AgentPluginRules.npmName(module)
        var plugin = AgentPlugin(id: module, version: name == module ? nil : String(module.dropFirst(name.count + 1)), isOn: isOn)
        plugin.slug = name
        plugin.marketplace = isFile ? nil : "npm"
        plugin.title = isFile ? (module as NSString).lastPathComponent : name
        return plugin
    }

    /// OpenCode 2's rules (the last one that names it counts), and 1's.
    static func deniedSkills(_ settings: [String: Any]) -> [String: Bool] {
        var denied: [String: Bool] = [:]
        for (name, effect) in (settings["permission"] as? [String: Any])?["skill"] as? [String: Any] ?? [:] { denied[name] = effect as? String == "deny" }
        for rule in settings["permissions"] as? [[String: Any]] ?? [] where rule["action"] as? String == "skill" {
            if let name = rule["resource"] as? String { denied[name] = rule["effect"] as? String == "deny" }
        }
        return denied
    }

    // MARK: Changing

    /// Whether it is OpenCode 2 or newer.
    private func isNew() async throws -> Bool {
        let answer = await tools.run(tools.program, ["--version"], tools.program.workFolder, AgentToolsCLI.listTimeout)
        let version = answer.output.split(whereSeparator: \.isNewline).last.map { String($0.drop { !$0.isNumber }) }
        guard answer.succeeded, let isOld = AgentAntigravityRuntime.isOlder(version, than: "2.0.0") else { throw AgentToolsFailure("Aere can’t tell which OpenCode this is.") }
        return !isOld
    }

    private func run(_ words: [String], _ what: String) async throws {
        let answer = await tools.run(tools.program, ["plugin"] + words, tools.program.workFolder, AgentToolsCLI.installTimeout)
        guard answer.succeeded else { throw AgentToolsFailure("OpenCode couldn’t \(what): \(answer.reason).") }
    }

    func install(_ pick: AgentPluginPick) async throws {
        if let problem = AgentPluginRules.problem(npm: pick.id) { throw AgentToolsFailure(problem) }
        try await run(try await isNew() ? ["add", pick.id] : [pick.id, "--global"], "add \(pick.id)")
    }

    func turn(_ isOn: Bool, plugin: AgentPlugin) async throws {
        isOn ? try await putBack(plugin) : try await takeOut(plugin, keeps: true)
    }

    private func takeOut(_ plugin: AgentPlugin, keeps: Bool) async throws {
        let kept = kept
        try kept.write(kept.read().filter { Self.object($0.entry).flatMap(Self.module) != plugin.id })
        for file in files {
            for list in Self.lists {
                try await AgentPluginFiles.change(file, makes: false) { data in
                    let entries = (AgentToolsFiles.jsonObject(from: data)?[list] as? [Any] ?? []).filter { Self.module($0) == plugin.id }
                    guard let entry = entries.last else { return nil }
                    let edited = try AgentToolsConfigEdit.removing(fromListAt: [list], in: data) { Self.module($0) == plugin.id }
                    let words = try JSONSerialization.data(withJSONObject: entry, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
                    // (Before the file is written: it is never in neither place.)
                    if keeps {
                        try kept.write(kept.read() + [.init(file: file.path, list: list, entry: String(decoding: words, as: UTF8.self))])
                    }
                    return edited
                }
            }
        }
    }

    private func putBack(_ plugin: AgentPlugin) async throws {
        let all = kept.read()
        for off in all {
            guard let entry = Self.object(off.entry), Self.module(entry) == plugin.id else { continue }
            try await AgentPluginFiles.change(URL(fileURLWithPath: off.file)) { data in
                let isThere = (AgentToolsFiles.jsonObject(from: data)?[off.list] as? [Any] ?? []).contains { Self.module($0) == plugin.id }
                return isThere ? nil : try AgentToolsConfigEdit.appending(entry, toListAt: [off.list], in: data)
            }
        }
        try kept.write(all.filter { Self.object($0.entry).flatMap(Self.module) != plugin.id })
    }

    /// `entry` with another version, and whatever else is in it.
    static func renamed(_ entry: Any, to module: String) -> Any {
        if var object = entry as? [String: Any] {
            object["package"] = module
            return object
        }
        if let list = entry as? [Any] { return [module] + list.dropFirst() }
        return module
    }

    func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws {
        // (Its settings name the version: OpenCode fetches another one when they name that.)
        if pick.id != plugin.id {
            let kept = kept
            try kept.write(kept.read().map { off in
                guard let entry = Self.object(off.entry), Self.module(entry) == plugin.id,
                      let data = try? JSONSerialization.data(withJSONObject: Self.renamed(entry, to: pick.id), options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) else { return off }
                return .init(file: off.file, list: off.list, entry: String(decoding: data, as: UTF8.self))
            })
            for file in files {
                for list in Self.lists {
                    try await AgentPluginFiles.change(file, makes: false) { data in
                        let entries = (AgentToolsFiles.jsonObject(from: data)?[list] as? [Any] ?? []).filter { Self.module($0) == plugin.id }
                        guard let entry = entries.last, let without = try AgentToolsConfigEdit.removing(fromListAt: [list], in: data, where: { Self.module($0) == plugin.id }) else { return nil }
                        return try AgentToolsConfigEdit.appending(Self.renamed(entry, to: pick.id), toListAt: [list], in: without)
                    }
                }
            }
            return
        }
        try await run(try await isNew() ? ["update", plugin.id] : [plugin.id, "--global", "--force"], "update \(plugin.name)")
    }

    func remove(_ plugin: AgentPlugin) async throws { try await takeOut(plugin, keeps: false) }

    func turn(_ isOn: Bool, server: AgentToolsServer) async throws {
        for file in server.sourceFile.map({ [$0] }) ?? files {
            let isDone = try await AgentPluginFiles.change(file, makes: false) { data in
                guard let settings = AgentToolsFiles.jsonObject(from: data), let path = OpenCodeToolsHarness.path(of: server.name, in: settings) else { return nil }
                // (`mcp.servers.<name>`, OpenCode 2: `disabled`; `mcp.<name>`, before it: `enabled`.)
                return try path.count == 3 ? AgentToolsConfigEdit.setting(!isOn, at: path + ["disabled"], in: data) : AgentToolsConfigEdit.setting(isOn, at: path + ["enabled"], in: data)
            }
            if isDone { return }
        }
        throw AgentToolsFailure("OpenCode’s settings don’t list \(server.name) any more.")
    }

    func turn(_ isOn: Bool, skill: AgentToolsSkill) async throws {
        let isNew = try await isNew(), name = skill.name
        let file = files.first { FileManager.default.fileExists(atPath: $0.path) } ?? files[0]
        for other in files where other != file || isOn {
            try await AgentPluginFiles.change(other, makes: false) { data in try Self.without(name, in: data) }
        }
        guard !isOn else { return }
        try await AgentPluginFiles.change(file) { data in
            let data = try Self.without(name, in: data) ?? data
            return isNew ? try AgentToolsConfigEdit.appending(["action": "skill", "resource": name, "effect": "deny"], toListAt: ["permissions"], in: data)
                : try AgentToolsConfigEdit.setting("deny", at: ["permission", "skill", name], in: data)
        }
    }

    /// Without the rules that say no to exactly this skill; nil when there are none.
    private static func without(_ name: String, in data: Data) throws -> Data? {
        let rules = try AgentToolsConfigEdit.removing(fromListAt: ["permissions"], in: data) { rule in
            guard let rule = rule as? [String: Any] else { return false }
            return rule["action"] as? String == "skill" && rule["resource"] as? String == name && rule["effect"] as? String == "deny"
        }
        let now = rules ?? data, older = (AgentToolsFiles.jsonObject(from: now)?["permission"] as? [String: Any])?["skill"] as? [String: Any]
        guard older?[name] as? String == "deny" else { return rules }
        return try AgentToolsConfigEdit.removing(["permission", "skill", name], from: now) ?? rules
    }
}

// MARK: - Files

nonisolated enum AgentPluginFiles {
    /// Changes one settings file in one step. `edit`: its new bytes, or nil to leave it. `makes`: a file that isn't there is made.
    /// False when `edit` had nothing to change.
    @concurrent
    @discardableResult
    static func change(_ file: URL, makes: Bool = true, _ edit: @Sendable (Data) throws -> Data?) async throws -> Bool {
        let manager = FileManager.default, isThere = manager.fileExists(atPath: file.path)
        guard isThere || makes else { return false }
        guard let data = isThere ? try? Data(contentsOf: file) : Data() else { throw AgentToolsFailure("Aere can’t open \(file.lastPathComponent).") }
        do {
            guard let new = try edit(data) else { return false }
            guard new != data else { return true }
            // (Never written unless it can be read back.)
            guard AgentToolsFiles.jsonObject(from: new) != nil else { throw AgentToolsFailure("Aere couldn’t change \(file.lastPathComponent) safely, so it left it as it is.") }
            if !isThere {
                try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw AgentToolsFailure("Aere couldn’t make \(file.lastPathComponent).")
                }
            }
            try AgentToolsFiles.replace(file, with: new, unchangedFrom: data)
            return true
        } catch let failure as AgentConnectJSON.Failure {
            throw AgentToolsFailure("Aere can’t change \(file.lastPathComponent): \(failure.reason).")
        }
    }

    /// What a plugin's manifest says it does.
    static func summary(in folder: URL?) -> String {
        guard let folder else { return "" }
        return ProjectPluginContents.manifests.lazy.compactMap { AgentToolsFiles.jsonObject(at: folder.appendingPathComponent($0))?["description"] as? String }.first ?? ""
    }

    /// The names of the servers a plugin's lists have. It only looks: the folder is the agent's, or the person's own marketplace
    /// (`ProjectPluginContents` writes what it read, so it is for copies).
    static func servers(in folder: URL) -> Set<String> {
        func list(_ path: String) -> [String: Any]? {
            ProjectToolRecipe.path(path, in: folder.path).flatMap { AgentToolsFiles.jsonObject(at: URL(fileURLWithPath: $0)) }
        }
        let said = ProjectPluginContents.manifests.compactMap { list($0)?["mcpServers"] }.flatMap { $0 as? [Any] ?? [$0] }
        let lists = [".mcp.json", "mcp.json"].compactMap(list) + said.compactMap { value in (value as? String).flatMap(list) ?? value as? [String: Any] }
        return Set(lists.flatMap { list in (list["mcpServers"] as? [String: Any] ?? list).filter { $0.value is [String: Any] }.keys })
    }

    /// The agent's instructions for every chat, there or not yet.
    static func instructions(_ file: URL) -> AgentExtra {
        AgentExtra(kind: .instructions, key: file.path, name: "Instructions", line: firstWords(in: file) ?? "", file: file)
    }

    /// The first line of a text that says something; nil: there is no such file, or nothing in it.
    static func firstWords(in file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let text = String(decoding: (try? handle.read(upToCount: 4096)) ?? Data(), as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).lazy.map { $0.drop { $0 == "#" || $0 == "-" || $0 == ">" || $0.isWhitespace } }.first { !$0.isEmpty }.map { String($0.prefix(200)) }
    }

    /// The Markdown files in `folder`, one each; `file`: the one in a folder of its own.
    static func texts(in folder: URL, file: String? = nil, kind: AgentExtra.Kind) -> [AgentExtra] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        return names.compactMap { name in
            let own = file.map { folder.appendingPathComponent(name).appendingPathComponent($0) }
            let place = own.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? folder.appendingPathComponent(name)
            guard place.pathExtension == "md" else { return nil }
            let front = AgentToolsSkills.frontMatter(place), plain = (name as NSString).deletingPathExtension
            return AgentExtra(kind: kind, key: place.path, name: kind == .command ? "/" + plain : front.name ?? plain, line: front.description ?? "", file: place)
        }
    }
}
