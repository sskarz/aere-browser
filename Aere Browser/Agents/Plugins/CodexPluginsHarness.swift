//
//  CodexPluginsHarness.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) Codex's plugins, ChatGPT apps and switches, through its own app-server: one
//  short run for each look or change, with no chat in it. Codex writes its own config.toml (`config/value/write`,
//  `skills/config/write`), which keeps what else is in it.
//

import AereAgentKit
import Foundation

/// A running `codex app-server`, to be asked and then closed.
nonisolated struct CodexSettingsLine: Sendable {
    var ask: @Sendable (_ method: String, _ params: AgentJSON, _ timeout: TimeInterval) async throws -> AgentJSON?
    var close: @Sendable () -> Void

    static let open: @Sendable (AgentToolsProgram) async throws -> CodexSettingsLine = { program in
        let channel = AgentRPCChannel(sendsVersionMember: true)
        try channel.start(AgentChatLaunch(protocolKind: .codexAppServer, executable: program.executable, arguments: program.prefix + ["app-server"],
                                          environment: program.environment, workingDirectory: program.workFolder))
        let reader = Task.detached {
            for await message in channel.messages {
                switch message {
                case .response(let id, let result, let error): channel.complete(id: id, result: result, error: error)
                case .request(let id, _, _): channel.replyError(to: id, code: -32601, message: "Not available while Aere reads the settings.")
                case .exited: channel.failAll(AgentChatError.closed)
                case .notification, .invalid, .oversize: break
                }
            }
            channel.failAll(AgentChatError.closed)
        }
        let line = CodexSettingsLine(ask: { try await channel.request($0, $1.object ?? [:], timeout: $2) }, close: {
            reader.cancel()
            Task.detached { await channel.close() }
        })
        do {
            _ = try await channel.request("initialize", ["clientInfo": ["name": "aere", "title": "Aere Browser", "version": "1"],
                                                         "capabilities": ["experimentalApi": true]], timeout: 30)
        } catch {
            line.close()
            throw error
        }
        channel.notify("initialized", nil)
        return line
    }
}

nonisolated struct CodexPluginsHarness: AgentPluginsHarness {
    let program: AgentToolsProgram
    let connect: @Sendable (AgentToolsProgram) async throws -> CodexSettingsLine
    var kind: AgentPaneAgentKind { .codex }

    /// Runs `work` with Codex there. What goes wrong is said in a sentence that starts with `what`.
    private func with<T: Sendable>(_ what: String, _ work: @Sendable (CodexSettingsLine) async throws -> T) async throws -> T {
        do {
            let line = try await connect(program)
            defer { line.close() }
            return try await work(line)
        } catch let failure as AgentToolsFailure {
            throw failure
        } catch let error as AgentRPCError {
            // (Codex's own words: the error has no description of its own.)
            throw AgentToolsFailure("Codex couldn’t \(what): \(error.message.prefix(300))")
        } catch {
            throw AgentToolsFailure("Codex couldn’t \(what): \(error.localizedDescription)")
        }
    }

    func setup(skills: [AgentToolsSkill]) async throws -> AgentPluginSetup {
        let folder = program.workFolder.path
        let home = program.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? program.home.appendingPathComponent(".codex", isDirectory: true)
        let instructions = home.appendingPathComponent("AGENTS.md")
        return try await with("list its plugins") { line in
            // (Without "local" Codex asks OpenAI's server for its own marketplace, which can take minutes.)
            async let plugins = line.ask("plugin/list", AgentJSON(["marketplaceKinds": ["local"]]), 30)
            async let config = line.ask("config/read", AgentJSON([String: Any]()), 30)
            async let owned = line.ask("skills/list", AgentJSON(["cwds": [folder]]), 30)
            // (Only with a ChatGPT account, and not in every Codex: the page does without them.)
            async let apps = try? line.ask("app/list", AgentJSON([String: Any]()), 20)
            let settings = try await config?.object?["config"] as? [String: Any] ?? [:]
            var setup = AgentPluginSetup(plugins: Self.plugins(try await plugins?.object ?? [:], settings: settings).map { Self.withServers(Self.placed($0, home: home)) })
            let servers = settings["mcp_servers"] as? [String: Any] ?? [:]
            setup.serversOff = Set(servers.filter { ($0.value as? [String: Any]).map(AgentToolsOwnServers.isOff) == true }.keys)
            setup.skillsOff = Self.skillsOff(try await owned?.object ?? [:], skills)
            setup.extras = Self.apps(await apps?.object ?? [:], settings: settings) + [AgentPluginFiles.instructions(instructions)]
            return setup
        }
    }

    // MARK: Reading

    private static func words(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } }

    /// The ones that are installed: from the marketplaces on this Mac, and any other its settings name.
    static func plugins(_ answer: [String: Any], settings: [String: Any]) -> [AgentPlugin] {
        var found: [AgentPlugin] = []
        for item in (answer["marketplaces"] as? [[String: Any]] ?? []).flatMap({ $0["plugins"] as? [[String: Any]] ?? [] }) {
            guard item["installed"] as? Bool == true, let id = item["id"] as? String, !found.contains(where: { $0.id == id }) else { continue }
            let look = item["interface"] as? [String: Any] ?? [:]
            var plugin = AgentPlugin(id: id, version: words(item["localVersion"]) ?? words(item["version"]), isOn: item["enabled"] as? Bool ?? true)
            plugin.title = words(look["displayName"])
            plugin.summary = words(look["shortDescription"]) ?? ""
            if let place = item["source"] as? [String: Any], place["type"] as? String == "local", let path = place["path"] as? String {
                plugin.folder = URL(fileURLWithPath: path, isDirectory: true)
                plugin.isMarketplaceFolder = true
                if plugin.summary.isEmpty { plugin.summary = AgentPluginFiles.summary(in: plugin.folder) }
            }
            found.append(plugin)
        }
        for (id, entry) in (settings["plugins"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) where !found.contains(where: { $0.id == id }) {
            found.append(AgentPlugin(id: id, isOn: (entry as? [String: Any])?["enabled"] as? Bool ?? true))
        }
        return found
    }

    /// With the files Codex runs: it keeps a copy of its own of each plugin (`plugins/cache/<marketplace>/<name>/<version>`).
    static func placed(_ plugin: AgentPlugin, home: URL) -> AgentPlugin {
        guard let market = plugin.marketplace, ![market, plugin.slug].contains(where: { $0.contains("/") || $0.hasPrefix(".") }) else { return plugin }
        let place = home.appendingPathComponent("plugins/cache/\(market)/\(plugin.slug)", isDirectory: true)
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).filter { !$0.hasPrefix(".") }
        // (Of several, only the one it says it has. "local": from a marketplace that is a folder here.)
        guard let version = versions.count == 1 ? versions.first : versions.first(where: { $0 == plugin.version }) ?? versions.first(where: { $0 == "local" }) else { return plugin }
        var plugin = plugin
        plugin.folder = place.appendingPathComponent(version, isDirectory: true)
        plugin.isMarketplaceFolder = false
        return plugin
    }

    /// Codex lists a plugin's servers by their own names, without the plugin's.
    static func withServers(_ plugin: AgentPlugin) -> AgentPlugin {
        guard let folder = plugin.folder, let contents = try? ProjectPluginContents.read(folder, isWhole: true) else { return plugin }
        var plugin = plugin
        plugin.servers = Set(contents.servers.map(\.name))
        return plugin
    }

    static func skillsOff(_ answer: [String: Any], _ skills: [AgentToolsSkill]) -> Set<String> {
        let off = (answer["data"] as? [[String: Any]] ?? []).flatMap { $0["skills"] as? [[String: Any]] ?? [] }
            .filter { $0["enabled"] as? Bool == false }.compactMap { $0["path"] as? String }.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        return Set(skills.filter { off.contains(Self.file(of: $0).resolvingSymlinksInPath().path) }.map(\.folder.path))
    }

    static func file(of skill: AgentToolsSkill) -> URL { skill.folder.appendingPathComponent("SKILL.md") }

    /// The apps the person connected in ChatGPT.
    static func apps(_ answer: [String: Any], settings: [String: Any]) -> [AgentExtra] {
        let own = settings["apps"] as? [String: Any] ?? [:]
        return (answer["data"] as? [[String: Any]] ?? []).compactMap { app in
            guard let id = app["id"] as? String, app["isAccessible"] as? Bool == true else { return nil }
            let isOn = app["isEnabled"] as? Bool ?? (own[id] as? [String: Any])?["enabled"] as? Bool ?? true
            return AgentExtra(kind: .app, key: id, name: words(app["name"]) ?? id, line: words(app["description"]) ?? "", isOn: isOn)
        }
    }

    // MARK: Changing

    /// A name as one step of a path into its settings, whatever is in it.
    static func quoted(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func write(_ isOn: Bool, at path: String, _ what: String) async throws {
        _ = try await with(what) { line in
            try await line.ask("config/value/write", AgentJSON(["keyPath": path, "value": isOn, "mergeStrategy": "upsert"] as [String: Any]), AgentToolsCLI.changeTimeout)
        }
    }

    func install(_ pick: AgentPluginPick) async throws {
        let plugin = AgentPlugin(id: try AgentPluginRules.checked(pick.id))
        _ = try await with("add \(plugin.name)") { line in
            await Self.refresh(plugin, line)
            try await Self.install(plugin, line)
        }
    }

    /// Codex installs from its own copy of a marketplace, which may be older than what the person was shown. (OpenAI's own Codex
    /// keeps up by itself, and one that isn't a repository has nothing to fetch.)
    private static func refresh(_ plugin: AgentPlugin, _ line: CodexSettingsLine) async {
        guard let market = plugin.marketplace, market != AgentPluginRules.codexMarket else { return }
        _ = try? await line.ask("marketplace/upgrade", AgentJSON(["marketplaceName": market]), AgentToolsCLI.installTimeout)
    }

    private static func install(_ plugin: AgentPlugin, _ line: CodexSettingsLine) async throws {
        let markets = try await line.ask("plugin/list", AgentJSON(["marketplaceKinds": ["local"]]), 30)?.object?["marketplaces"] as? [[String: Any]] ?? []
        // (OpenAI's own comes to this Mac by itself, the first time Codex runs signed in.)
        guard let place = markets.first(where: { $0["name"] as? String == plugin.marketplace })?["path"] as? String else {
            throw AgentToolsFailure(plugin.marketplace == AgentPluginRules.codexMarket ? "Codex hasn’t fetched its marketplace yet. Sign in to Codex and start a chat once, then try again."
                : "Codex doesn’t have the marketplace \(plugin.marketplace ?? "") any more.")
        }
        _ = try await line.ask("plugin/install", AgentJSON(["pluginName": plugin.slug, "marketplacePath": place]), AgentToolsCLI.installTimeout)
    }

    func turn(_ isOn: Bool, plugin: AgentPlugin) async throws {
        try await write(isOn, at: "plugins.\(Self.quoted(plugin.id)).enabled", "turn \(plugin.name) \(isOn ? "on" : "off")")
    }

    func update(_ plugin: AgentPlugin, to pick: AgentPluginPick) async throws {
        try await with("update \(plugin.name)") { line in
            await Self.refresh(plugin, line)
            try await Self.install(plugin, line)
        }
        if !plugin.isOn { try await turn(false, plugin: plugin) }
    }

    func remove(_ plugin: AgentPlugin) async throws {
        _ = try await with("remove \(plugin.name)") { line in try await line.ask("plugin/uninstall", AgentJSON(["pluginId": plugin.id]), AgentToolsCLI.changeTimeout) }
    }

    func turn(_ isOn: Bool, server: AgentToolsServer) async throws {
        try await write(isOn, at: "mcp_servers.\(Self.quoted(server.name)).enabled", "turn \(server.name) \(isOn ? "on" : "off")")
    }

    func turn(_ isOn: Bool, skill: AgentToolsSkill) async throws {
        let path = Self.file(of: skill).path
        _ = try await with("turn \(skill.name) \(isOn ? "on" : "off")") { line in
            try await line.ask("skills/config/write", AgentJSON(["path": path, "enabled": isOn] as [String: Any]), AgentToolsCLI.changeTimeout)
        }
    }

    func turn(_ isOn: Bool, extra: AgentExtra) async throws {
        guard extra.kind == .app else { throw AgentToolsFailure("Codex can’t turn that off.") }
        try await write(isOn, at: "apps.\(Self.quoted(extra.key)).enabled", "turn \(extra.name) \(isOn ? "on" : "off")")
    }

    func addMarketplace(_ source: String) async throws {
        let source = try AgentPluginRules.checked(source)
        _ = try await with("add the marketplace") { line in try await line.ask("marketplace/add", AgentJSON(["source": source]), AgentToolsCLI.installTimeout) }
    }
}
