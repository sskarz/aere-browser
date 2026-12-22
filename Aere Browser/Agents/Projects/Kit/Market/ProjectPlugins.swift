//
//  ProjectPlugins.swift
//  Aere Browser
//
//  (Project marketplace, 2026-12-22, Sanskar's pick "Add once, for every agent") The plugins the person added to one project.
//  Added once, every agent in the project uses what it can of them, and no other project hears of them.
//
//    - The files are in `<storage folder>/Project Kits/<project>/plugins/<id>`, what they are in `plugins.json` beside it.
//      Each agent is given a read-only copy (`ProjectSkillCopies`):
//
//        its MCP servers   tools of the project (`ProjectTool.plugin`), through Aere's helper for every agent, so its keys are
//                          asked for once and stay in the Keychain
//        its skills        Claude Code: in the whole plugin. Codex, Antigravity, OpenCode: beside the project's own skills
//        the rest          (commands, agents, hooks, language servers) Claude Code only, in the whole plugin: ACP
//                          `_meta.claudeCode.options.plugins`, told to leave the servers in it alone
//
//    - Nothing is installed in an agent: its own settings and plugins stay as they are.
//    - What a plugin's program saves for itself goes in `~/.aere/plugin-data/<project>/<id>`, and goes with the plugin.
//

import AereAgentKit
import Foundation

nonisolated struct ProjectPlugin: Codable, Equatable, Identifiable, Sendable {
    /// Its folder's name.
    var id: String
    var name: String
    var summary = ""
    /// Its card in the marketplace, and which one its files came from.
    var listing: String
    var market: ProjectMarket
    var source: ProjectPluginSource
    var version: String?
    var contents: ProjectPluginContents
    var isOn = true

    /// Whether Claude Code has a use for the whole plugin (its servers are tools of the project).
    var hasFiles: Bool {
        !contents.skills.isEmpty || !contents.commands.isEmpty || !contents.agents.isEmpty || !contents.hooks.isEmpty || contents.hasLanguageServers
    }

    /// Whether `offer` is another version of it than this one. A marketplace that says neither which commit nor which version
    /// can't be told: then no.
    func isOlder(than offer: ProjectPluginListing.Offer) -> Bool {
        if offer.source.isFixed, source.isFixed { return offer.source.ref != source.ref }
        if let new = offer.version, let own = version { return new != own }
        return false
    }
}

@MainActor
enum ProjectPlugins {
    static let maxPlugins = 20

    private struct File: Codable { var plugins: [ProjectPlugin] }
    private static var loaded: [UUID: [ProjectPlugin]] = [:]

    static func folder(for project: UUID) -> URL { ProjectKit.folder(for: project).appendingPathComponent("plugins", isDirectory: true) }

    private static func file(for project: UUID) -> URL { ProjectKit.folder(for: project).appendingPathComponent("plugins.json") }

    /// Where a plugin's program may keep files: `~/.aere/plugin-data/<project>/<id>` (not in the copy, which is read-only).
    private static func dataHome(of project: UUID) -> URL {
        ProjectSkills.copies.deletingLastPathComponent().appendingPathComponent("plugin-data", isDirectory: true)
            .appendingPathComponent(project.uuidString, isDirectory: true)
    }

    // MARK: The list

    static func plugins(in project: UUID) -> [ProjectPlugin] {
        if let plugins = loaded[project] { return plugins }
        let plugins = (try? Data(contentsOf: file(for: project))).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.plugins ?? []
        loaded[project] = plugins
        return plugins
    }

    static func plugin(_ id: String, in project: UUID) -> ProjectPlugin? { plugins(in: project).first { $0.id == id } }

    /// The one that came from card `listing` of the marketplace.
    static func plugin(listing: String, in project: UUID) -> ProjectPlugin? { plugins(in: project).first { $0.listing == listing } }

    static func tools(of id: String, in project: UUID) -> [ProjectTool] { ProjectKit.tools(in: project).filter { $0.plugin?.id == id } }

    private static func write(_ plugins: [ProjectPlugin], in project: UUID) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: ProjectKit.folder(for: project), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(File(plugins: plugins)).write(to: file(for: project), options: .atomic)
        } catch {
            return false
        }
        loaded[project] = plugins
        ProjectSpaces.changed()
        return true
    }

    // MARK: Adding

    /// Adds what was downloaded from `offer` of `listing`, or puts it in the place of the version the project has. `keys`: the
    /// ones typed for it. Why it couldn't, in a sentence, or nil.
    static func add(_ download: ProjectPluginDownload, from offer: ProjectPluginListing.Offer, of listing: ProjectPluginListing, keys: [String: String],
                    to project: UUID) async -> String? {
        let old = plugin(listing: listing.id, in: project)
        guard old != nil || plugins(in: project).count < maxPlugins else { return "A project can have \(maxPlugins) plugins." }
        var plugin = ProjectPlugin(id: old?.id ?? freeID(for: listing, in: project), name: listing.name, summary: listing.summary, listing: listing.id,
                                   market: offer.market, source: download.source, version: download.contents.version ?? offer.version,
                                   contents: download.contents, isOn: old?.isOn ?? true)
        let had = tools(of: plugin.id, in: project)
        let tools = plugin.contents.servers.map { server in
            tool(server, of: plugin, keeping: had.first { $0.plugin?.server == server.name })
        }
        // Keys first: a plugin whose keys can't be saved isn't added. One key may be for several of its servers.
        var saved: [UUID] = []
        func takeBack() async { for id in saved { await ProjectKit.keys.remove(tool: id, project: project) } }
        for tool in tools where !tool.keyNames.isEmpty {
            let isNew = !had.contains { $0.id == tool.id }
            guard let kept = isNew ? [:] : await ProjectKit.keys.keys(of: tool.id, project: project) else {
                await takeBack()
                return ProjectKit.keyFailure
            }
            let all = kept.merging(keys) { _, new in new }.filter { tool.keyNames.contains($0.key) }
            guard all != kept else { continue }
            guard await ProjectKit.keys.save(all, of: tool.id, project: project) else {
                await takeBack()
                return ProjectKit.keyFailure
            }
            if isNew { saved.append(tool.id) }
        }
        // (The project may be gone, or the plugin added or removed, since the Keychain was asked.)
        guard AereProjects.project(project) != nil, self.plugin(listing: listing.id, in: project)?.id == old?.id else {
            await takeBack()
            return "This project’s plugins changed meanwhile. Try again."
        }
        plugin.isOn = self.plugin(plugin.id, in: project)?.isOn ?? true
        let place = folder(for: project).appendingPathComponent(plugin.id, isDirectory: true)
        let aside = folder(for: project).appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder(for: project), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if manager.fileExists(atPath: place.path) { try manager.moveItem(at: place, to: aside) }
            try manager.moveItem(at: download.folder, to: place)
            var plugins = plugins(in: project)
            if let index = plugins.firstIndex(where: { $0.id == plugin.id }) { plugins[index] = plugin } else { plugins.append(plugin) }
            guard write(plugins, in: project) else { throw CocoaError(.fileWriteUnknown) }
            guard ProjectKit.setTools(tools.map { tool in
                var tool = tool
                tool.isOn = plugin.isOn
                return tool
            }, ofPlugin: plugin.id, in: project) else {
                _ = write(old.map { old in plugins.map { $0.id == old.id ? old : $0 } } ?? plugins.filter { $0.id != plugin.id }, in: project)
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            // As it was.
            if manager.fileExists(atPath: aside.path) {
                try? manager.removeItem(at: place)
                try? manager.moveItem(at: aside, to: place)
            } else if old == nil {
                try? manager.removeItem(at: place)
            }
            await takeBack()
            return ProjectKit.saveFailure
        }
        try? manager.removeItem(at: aside)
        download.erase()
        for gone in had where !tools.contains(where: { $0.id == gone.id }) { await ProjectKit.keys.remove(tool: gone.id, project: project) }
        return nil
    }

    private static func freeID(for listing: ProjectPluginListing, in project: UUID) -> String {
        let base = ProjectSkills.folderName(listing.id), taken = Set(plugins(in: project).map(\.id))
        return taken.contains(base) ? (2...).lazy.map { "\(base)-\($0)" }.first { !taken.contains($0) } ?? base : base
    }

    /// One of its servers as a tool of the project: the one it was (its id, and so its name for agents and its keys, stay), or new.
    private static func tool(_ server: ProjectPluginContents.Server, of plugin: ProjectPlugin, keeping old: ProjectTool?) -> ProjectTool {
        let isOnly = plugin.contents.servers.count == 1
        var tool = old ?? ProjectTool(name: "", target: "")
        tool.name = isOnly ? plugin.name : "\(plugin.name) \(server.name)"
        tool.target = server.recipe.target
        tool.keyNames = server.recipe.keyNames
        if tool.plugin?.recipe != server.recipe {
            tool.toolCount = nil
            tool.problem = nil
            tool.startsClearProblem = nil
        }
        tool.plugin = .init(id: plugin.id, server: server.name, recipe: server.recipe)
        return tool
    }

    /// New values for some of its keys. Why they couldn't be saved, or nil.
    static func save(keys: [String: String], of id: String, in project: UUID) async -> String? {
        for tool in tools(of: id, in: project) where tool.keyNames.contains(where: { keys[$0] != nil }) {
            guard let kept = await ProjectKit.keys.keys(of: tool.id, project: project),
                  await ProjectKit.keys.save(kept.merging(keys) { _, new in new }.filter { tool.keyNames.contains($0.key) }, of: tool.id, project: project)
            else { return ProjectKit.keyFailure }
            // (Its last problem may have been the old key.)
            ProjectKit.note(count: nil, problem: nil, of: tool.id, in: project)
        }
        return nil
    }

    static func setOn(_ isOn: Bool, _ id: String, in project: UUID) {
        var plugins = plugins(in: project)
        guard let index = plugins.firstIndex(where: { $0.id == id }), plugins[index].isOn != isOn else { return }
        plugins[index].isOn = isOn
        guard write(plugins, in: project) else { return }
        for tool in tools(of: id, in: project) { ProjectKit.setOn(isOn, tool.id, in: project) }
    }

    // MARK: Removing

    /// A plugin that was taken out, for Undo. Its files wait beside the others; the next launch takes any that were left.
    struct Removed: Sendable {
        let plugin: ProjectPlugin
        let index: Int
        let tools: [ProjectTool]
        fileprivate let aside: URL
    }

    static func remove(_ id: String, in project: UUID) -> Removed? {
        var plugins = plugins(in: project)
        guard let index = plugins.firstIndex(where: { $0.id == id }) else { return nil }
        let aside = folder(for: project).appendingPathComponent(".removed-\(UUID().uuidString)", isDirectory: true)
        let removed = Removed(plugin: plugins.remove(at: index), index: index, tools: tools(of: id, in: project), aside: aside)
        guard ProjectKit.setTools([], ofPlugin: id, in: project) else { return nil }
        guard write(plugins, in: project) else {
            _ = ProjectKit.setTools(removed.tools, ofPlugin: id, in: project)
            return nil
        }
        try? FileManager.default.moveItem(at: folder(for: project).appendingPathComponent(id, isDirectory: true), to: aside)
        return removed
    }

    static func putBack(_ removed: Removed, in project: UUID) -> Bool {
        var plugins = plugins(in: project)
        let place = folder(for: project).appendingPathComponent(removed.plugin.id, isDirectory: true)
        guard AereProjects.project(project) != nil, !plugins.contains(where: { $0.id == removed.plugin.id || $0.listing == removed.plugin.listing }),
              (try? FileManager.default.moveItem(at: removed.aside, to: place)) != nil else { return false }
        plugins.insert(removed.plugin, at: min(removed.index, plugins.count))
        guard write(plugins, in: project), ProjectKit.setTools(removed.tools, ofPlugin: removed.plugin.id, in: project) else {
            _ = write(plugins.filter { $0.id != removed.plugin.id }, in: project)
            try? FileManager.default.moveItem(at: place, to: removed.aside)
            return false
        }
        return true
    }

    /// Undo is over: its files, and what its programs saved, go.
    static func finish(_ removed: Removed, in project: UUID) {
        guard FileManager.default.fileExists(atPath: removed.aside.path) else { return }
        let isBack = plugin(removed.plugin.id, in: project) != nil
        let data = dataHome(of: project).appendingPathComponent(removed.plugin.id, isDirectory: true)
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: removed.aside)
            if !isBack { try? FileManager.default.removeItem(at: data) }
        }
    }

    /// At launch: what was removed or replaced just before Aere quit.
    static func tidy() {
        let root = ProjectKit.folder(for: UUID()).deletingLastPathComponent()
        Task.detached(priority: .utility) {
            let manager = FileManager.default
            for project in (try? manager.contentsOfDirectory(atPath: root.path)) ?? [] {
                let plugins = root.appendingPathComponent(project).appendingPathComponent("plugins", isDirectory: true)
                for name in (try? manager.contentsOfDirectory(atPath: plugins.path)) ?? [] where name.hasPrefix(".removed-") || name.hasPrefix(".old-") {
                    try? manager.removeItem(at: plugins.appendingPathComponent(name))
                }
            }
        }
    }

    /// The project was deleted (`ProjectKit.forget` takes the plugins' files and keys).
    static func forget(_ project: UUID) {
        loaded[project] = []
        let data = dataHome(of: project)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: data) }
    }

    static func resetForTests() { loaded = [:] }

    // MARK: Chats

    private static func used(in project: UUID) -> [ProjectPlugin] { plugins(in: project).filter { $0.isOn && $0.hasFiles } }

    /// Whether an agent of the project has files of a plugin to load.
    static func hasFiles(in project: UUID) -> Bool { !used(in: project).isEmpty }

    /// The read-only copy of a plugin: its own folder.
    private static func copy(of plugin: ProjectPlugin, in project: UUID) async throws -> URL {
        let source = ProjectSkillCopies.Source(name: plugin.id, folder: folder(for: project).appendingPathComponent(plugin.id, isDirectory: true), limits: .plugin)
        let home = ProjectSkills.home(of: project)
        let made = try await Task.detached(priority: .userInitiated) { try ProjectSkillCopies.make([source], layout: .plugin, in: home) }.value
        guard let copy = made.copy else { throw AgentToolsFailure(made.leftOut[plugin.id] ?? "Its files are gone.") }
        return copy.root.appendingPathComponent(plugin.id, isDirectory: true)
    }

    /// The whole plugins, for Claude Code. `failed`: ones whose files can't be read, and why.
    static func folders(in project: UUID) async -> (folders: [URL], failed: [(name: String, why: String)]) {
        var folders: [URL] = [], failed: [(name: String, why: String)] = []
        for plugin in used(in: project) {
            do { folders.append(try await copy(of: plugin, in: project)) } catch { failed.append((plugin.name, error.localizedDescription)) }
        }
        return (folders, failed)
    }

    /// The skills in them, for the other agents. Of two called the same, the first plugin's.
    static func skills(in project: UUID) async throws -> [ProjectSkillCopies.Source] {
        var sources: [ProjectSkillCopies.Source] = []
        for plugin in used(in: project) where !plugin.contents.skills.isEmpty {
            // (One whose files are gone has none to give; Claude Code's chats say so.)
            guard let root = try? await copy(of: plugin, in: project) else { continue }
            let words = ["${CLAUDE_PLUGIN_ROOT}": root.path, "${PLUGIN_ROOT}": root.path, "${CLAUDE_PLUGIN_DATA}": data(of: plugin.id, in: project).path]
            for skill in plugin.contents.skills where !sources.contains(where: { $0.name == skill.id }) {
                sources.append(.init(name: skill.id, folder: skill.path.isEmpty ? root : root.appendingPathComponent(skill.path, isDirectory: true),
                                     limits: .plugin, words: words))
            }
        }
        return sources
    }

    /// Its own folder for what its programs save, made when asked for.
    private static func data(of id: String, in project: UUID) -> URL {
        let folder = dataHome(of: project).appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Where the files of the plugin `tool` came with are, for its start. Nil for a tool of the person's own.
    static func places(for tool: ProjectTool, in project: UUID) async throws -> ProjectToolRecipe.Places? {
        guard let part = tool.plugin else { return nil }
        let data = data(of: part.id, in: project).path
        guard part.recipe.usesPluginFiles else { return .init(root: folder(for: project).appendingPathComponent(part.id).path, data: data) }
        guard let plugin = plugin(part.id, in: project) else { throw AgentToolsFailure("The plugin it came with is gone.") }
        return .init(root: try await copy(of: plugin, in: project).path, data: data)
    }
}
