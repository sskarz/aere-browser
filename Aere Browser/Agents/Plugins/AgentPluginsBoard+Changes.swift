//
//  AgentPluginsBoard+Changes.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) Adding, removing and moving what an agent has. All of it is a press of the
//  person's in Settings; no agent can reach it. What a plugin has in it, and what it runs by itself, is on its page before Add
//  can be pressed (`AgentPluginInside`).
//

import AppKit
import Foundation

/// The files of the plugin whose page is open, for each agent that it is for: agents may take it from different places.
@MainActor
final class AgentPluginInside {
    enum State: Equatable {
        case loading
        case ready(ProjectPluginDownload)
        /// Its files can't be read, or it runs something Aere can't show: a sentence.
        case failed(String)
    }

    let detail: AgentPluginsBoard.Detail
    /// The agents whose newer version it is about.
    let updates: Set<AgentPaneAgentKind>
    private(set) var states: [AgentPaneAgentKind: State] = [:]
    /// Where each agent's own copy was when it was last looked at.
    private var places: [AgentPaneAgentKind: URL] = [:]
    /// Every copy that was made: they go together.
    private var copies: [ProjectPluginDownload] = []
    var onChange: (() -> Void)?
    private var tasks: [Task<Void, Never>] = []
    private var isGone = false
    /// Agents that are taking the files right now.
    private var users = 0

    /// (Tests) Instead of fetching.
    static var testFetch: ((ProjectPluginListing.Offer) async throws -> ProjectPluginDownload)?

    /// `has`: the plugin as the agent has it. Without an update its own files are looked at, not the marketplace's.
    init(_ detail: AgentPluginsBoard.Detail, has: [AgentPaneAgentKind: AgentPlugin], updates: Set<AgentPaneAgentKind>) {
        self.detail = detail
        self.updates = updates
        var kinds: [ProjectPluginListing.Offer: [AgentPaneAgentKind]] = [:]
        for kind in AgentPluginsBoard.kinds {
            places[kind] = has[kind]?.folder
            guard let offer = offer(for: kind, has: updates.contains(kind) ? nil : has[kind]) else { continue }
            kinds[offer, default: []].append(kind)
        }
        for (offer, kinds) in kinds {
            kinds.forEach { states[$0] = .loading }
            look(at: offer, for: kinds)
        }
    }

    /// The agent's own copy, or what its marketplace has.
    private func offer(for kind: AgentPaneAgentKind, has plugin: AgentPlugin?) -> ProjectPluginListing.Offer? {
        let offered = AgentPluginRules.offer(detail.listing, for: kind)
        return plugin?.folder.map { Self.own($0, of: kind, manifest: offered?.manifest) } ?? offered
    }

    private func look(at offer: ProjectPluginListing.Offer, for kinds: [AgentPaneAgentKind]) {
        let asked = places
        tasks.append(Task { @MainActor [weak self] in
            let state: State
            do {
                let found = try await Self.fetch(offer)
                guard let self, !self.isGone else { return found.erase() }
                self.copies.append(found)
                state = .ready(found)
            } catch {
                state = .failed(error.localizedDescription)
            }
            guard let self, !self.isGone else { return }
            for kind in kinds where self.places[kind] == asked[kind] { self.states[kind] = state }
            self.onChange?()
        })
    }

    /// The agent got the plugin, another version of it, or lost it: what it has now counts. The old words stay until it is read.
    func look(again kind: AgentPaneAgentKind, has plugin: AgentPlugin?) {
        guard places[kind] != plugin?.folder else { return }
        places[kind] = plugin?.folder
        // (What is there to be added is only what was looked at.)
        if plugin == nil { states[kind] = .loading }
        if let offer = offer(for: kind, has: plugin) { look(at: offer, for: [kind]) } else { states[kind] = nil }
    }

    /// The files an agent has already, as if a marketplace offered them. `manifest`: what the marketplace says of them.
    static func own(_ folder: URL, of kind: AgentPaneAgentKind, manifest: String? = nil) -> ProjectPluginListing.Offer {
        var offer = ProjectPluginListing.Offer(market: kind == .antigravity ? .antigravity : .own(kind.rawValue, ""), source: .init(path: folder.path))
        offer.manifest = manifest
        return offer
    }

    /// All that the agent would run is in it, what only the agent can use too.
    static func fetch(_ offer: ProjectPluginListing.Offer) async throws -> ProjectPluginDownload {
        if let testFetch { return try await testFetch(offer) }
        return try await ProjectPluginDownload.fetch(offer, isWhole: true)
    }

    var isLoading: Bool { states.values.contains(.loading) }

    /// What is in it, once for each different set of files, and the agents that have those.
    var contents: [(contents: ProjectPluginContents, kinds: [AgentPaneAgentKind])] {
        var found: [(contents: ProjectPluginContents, kinds: [AgentPaneAgentKind])] = []
        for kind in AgentPluginsBoard.kinds {
            guard case .ready(let download)? = states[kind] else { continue }
            if let index = found.firstIndex(where: { $0.contents == download.contents }) { found[index].kinds.append(kind) } else { found.append((download.contents, [kind])) }
        }
        return found
    }

    func download(for kind: AgentPaneAgentKind) -> ProjectPluginDownload? {
        if case .ready(let download)? = states[kind] { return download }
        return nil
    }

    /// The files stay until `task` is done, even when the page is left.
    func hold(for task: Task<Void, Never>) {
        users += 1
        Task { @MainActor in
            await task.value
            self.users -= 1
            if self.isGone, self.users == 0 { self.erase() }
        }
    }

    /// The page shows another plugin, or none.
    func close() {
        guard !isGone else { return }
        isGone = true
        onChange = nil
        tasks.forEach { $0.cancel() }
        if users == 0 { erase() }
    }

    private func erase() {
        copies.forEach { $0.erase() }
        (copies, states) = ([], [:])
    }
}

extension AgentPluginsBoard {
    // MARK: One plugin

    /// The open plugin as `kind` has it.
    func plugin(of detail: Detail, in kind: AgentPaneAgentKind) -> AgentPlugin? {
        if detail.own == kind, let id = detail.ownID, let plugin = look(kind).setup.plugins.first(where: { $0.id == id }) { return plugin }
        return plugin(of: detail.listing, in: kind)
    }

    /// Opens the page of a plugin that `kind` has.
    func open(_ plugin: AgentPlugin, of kind: AgentPaneAgentKind) {
        let known = listing(of: plugin, in: kind)
        detail = Detail(listing: known ?? ProjectPluginListing(id: plugin.id, name: plugin.name, summary: plugin.summary, offers: []), own: kind, ownID: plugin.id)
    }

    /// The busy mark of a plugin that is being added.
    nonisolated static func adding(_ listing: ProjectPluginListing) -> String { "add/" + listing.id }

    func isAdding(_ listing: ProjectPluginListing, to kind: AgentPaneAgentKind) -> Bool { look(kind).busy[Self.adding(listing)] != nil }

    /// Adds the open plugin to `kind`. Its files must have been read: only then does the page say what they do.
    func add(_ inside: AgentPluginInside, to kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void) {
        let listing = inside.detail.listing
        guard let offer = AgentPluginRules.offer(listing, for: kind), let id = AgentPluginRules.id(of: offer, in: kind),
              let download = inside.download(for: kind), !isAdding(listing, to: kind) else { return }
        inside.hold(for: perform(kind, on: Self.adding(listing), onProblem: onProblem) { harness, _ in
            try await harness.install(.init(id: id, folder: download.folder))
            try await Self.check(id, is: download, in: harness)
        })
    }

    /// The newer version of an npm module, or of a plugin whose files the person was shown (`shown`; they stay until it is done).
    /// An agent that installs from a folder is given those; the others fetch them themselves.
    @discardableResult
    func update(_ plugin: AgentPlugin, in kind: AgentPaneAgentKind, to shown: ProjectPluginDownload? = nil, onProblem: @escaping (String) -> Void) -> Task<Void, Never>? {
        let newer = newerModule(plugin, in: kind)
        guard shown != nil || newer != nil else { return nil }
        return perform(kind, on: AgentPluginItem.plugin(plugin).id, onProblem: onProblem) { [weak self] harness, _ in
            // (As it is now: its switch may have been moved since, and an update leaves it where it is.)
            let look = self?.look(kind), now = look?.phase == .ready ? look?.setup.plugins.first { $0.id == plugin.id } : plugin
            guard let now else { throw AgentToolsFailure("\(plugin.name) isn’t there any more.") }
            guard let shown else { return try await harness.update(now, to: .init(id: newer.map { "\(plugin.slug)@\($0)" } ?? plugin.id)) }
            try await harness.update(now, to: .init(id: plugin.id, folder: shown.folder))
            try await Self.check(plugin.id, is: shown, in: harness)
        }
    }

    /// Claude Code and Codex fetch a plugin themselves, a moment after the person was shown what is in it. One that does more by
    /// itself than that is turned off again, and so is one that can't be looked at, or isn't where the agent runs it.
    private static func check(_ id: String, is shown: ProjectPluginDownload, in harness: any AgentPluginsHarness) async throws {
        // (Antigravity was given the very files.)
        guard harness.kind != .antigravity else { return }
        let found = try? await harness.setup(skills: []).plugins.first { $0.id == id }, plugin = found ?? AgentPlugin(id: id)
        var why = "Aere can’t see what is in it"
        if let folder = plugin.folder, !plugin.isMarketplaceFolder, let has = try? await AgentPluginInside.fetch(AgentPluginInside.own(folder, of: harness.kind, manifest: shown.manifest)) {
            defer { has.erase() }
            if has.contents.more(than: shown.contents) == nil { return }
            why = "it does more by itself than its page said"
        }
        if plugin.isOn {
            do { try await harness.turn(false, plugin: plugin) } catch { throw AgentToolsFailure("\(plugin.name) couldn’t be turned off, and \(why).") }
        }
        throw AgentToolsFailure("\(plugin.name) is off: \(why). Look at its page before you turn it on.")
    }

    func hasUpdate(_ plugin: AgentPlugin, in kind: AgentPaneAgentKind) -> Bool { update(for: plugin, in: kind) != nil || newerModule(plugin, in: kind) != nil }

    // MARK: npm

    /// OpenCode's: the newer version npm has, when the settings name an older one. (One without a version is always the newest.)
    func newerModule(_ plugin: AgentPlugin, in kind: AgentPaneAgentKind) -> String? {
        guard kind == .opencode, plugin.marketplace == "npm", let have = plugin.version, let newest = AgentNpmPackages.shared.known[plugin.slug]?.version,
              have.contains("."), AgentAntigravityRuntime.isOlder(have, than: newest) == true else { return nil }
        return newest
    }

    func add(npm module: AgentNpmPackage, onProblem: @escaping (String) -> Void, then done: @escaping () -> Void) {
        perform(.opencode, on: "add/" + module.name, onProblem: onProblem, then: done) { harness, _ in try await harness.install(.init(id: module.id)) }
    }

    // MARK: Removing

    /// Why it goes only after a question: the agent's own settings hold it, and Aere can't put back what was in them.
    @discardableResult
    func remove(_ item: AgentPluginItem, from kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void) -> Task<Void, Never> {
        perform(kind, on: item.id, onProblem: onProblem) { harness, tools in
            switch item {
            case .plugin(let plugin): try await harness.remove(plugin)
            case .server(let server): try await tools.remove(server, project: nil)
            case .skill, .extra: break
            }
        }
    }

    /// Whether it can be taken away here at all.
    func canRemove(_ item: AgentPluginItem) -> Bool {
        switch item {
        case .plugin, .skill: true
        case .server(let server): server.isRemovable && server.scope == .everywhere
        case .extra(let extra): extra.file != nil && extra.kind != .instructions
        }
    }

    /// A skill's folder, or the file of a command or helper agent.
    nonisolated static func files(of item: AgentPluginItem) -> URL? {
        switch item {
        case .skill(let skill): skill.folder
        case .extra(let extra): extra.file
        case .plugin, .server: nil
        }
    }

    /// Moves a skill, command or helper agent to the Trash. How to put it back.
    func trash(_ item: AgentPluginItem, of kind: AgentPaneAgentKind) throws -> () -> Bool {
        guard let place = Self.files(of: item) else { throw AgentToolsFailure("It has no files of its own.") }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: place, resultingItemURL: &trashed)
        load(kind)
        return { [weak self] in
            guard let trashed = trashed as URL?, AgentToolsSkills.putBack(trashed, to: place) else { return false }
            self?.load(kind)
            return true
        }
    }

    // MARK: Adding one's own

    func add(_ draft: AgentToolsDraft, to kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void, then done: @escaping () -> Void) {
        perform(kind, on: "add/server", onProblem: onProblem, then: done) { _, tools in try await tools.add(draft, project: nil) }
    }

    func add(marketplace source: String, to kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void, then done: @escaping () -> Void) {
        perform(kind, on: "add/marketplace", onProblem: onProblem, then: { ProjectMarketplace.shared.reload(); done() }) { harness, _ in
            try await harness.addMarketplace(source)
        }
    }

    func add(skill folder: URL, to kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void) {
        perform(kind, on: "add/skill", onProblem: onProblem) { _, _ in
            let claudeDir = await AgentToolsServices.claudeDir()
            guard let place = AgentToolsSkills.destination(kind, home: AgentToolsServices.home, project: nil, scope: .everywhere, claudeDir: claudeDir) else { return }
            _ = try await AgentToolsFiles.offMain { try AgentToolsSkills.add(folder, to: place) }
        }
    }

    /// A plugin that runs or reaches something by itself. `contents`: that and nothing else; nil: Aere can't tell.
    struct Runs: Equatable {
        var name: String
        var contents: ProjectPluginContents?
    }

    /// What Antigravity would run or reach by itself once it has Claude Code's plugins.
    func runsFromClaude() async throws -> [Runs] {
        guard AereSettings.shared.agentsEnabled else { throw AgentToolsFailure(Self.areOff) }
        guard let claude = await plugins(.claude) else { throw AgentToolsFailure("Claude Code isn’t on this Mac.") }
        var found: [Runs] = []
        for plugin in try await claude.allPlugins() {
            let runs = await self.runs(plugin)
            if let runs, !found.contains(runs) { found.append(runs) }
        }
        return found
    }

    /// Its files as both agents read them: each has lists that mean something only to it. Nil: it does nothing by itself.
    private func runs(_ plugin: AgentPlugin) async -> Runs? {
        guard let folder = plugin.folder else { return Runs(name: plugin.name) }
        let offer = listing(of: plugin, in: .claude).flatMap { AgentPluginRules.offer($0, for: .claude) }
        // (Without a manifest it is what its marketplace says it is.)
        let hasManifest = ProjectPluginContents.manifests.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        guard offer != nil || hasManifest else { return Runs(name: plugin.name) }
        var all = ProjectPluginContents()
        for kind in [AgentPaneAgentKind.claude, .antigravity] {
            guard let copy = try? await AgentPluginInside.fetch(AgentPluginInside.own(folder, of: kind, manifest: offer?.manifest)) else { return Runs(name: plugin.name) }
            if let more = copy.contents.more(than: all) {
                all.servers += more.servers
                all.unusable.merge(more.unusable) { $1 }
                all.hooks += more.hooks
            }
            copy.erase()
        }
        return all == ProjectPluginContents() ? nil : Runs(name: plugin.name, contents: all)
    }

    /// What the person is asked before they come: a line for each that does something by itself, and those after the first few by name.
    static func bringOverQuestion(_ runs: [Runs]) -> String {
        let most = 8, rest = runs.dropFirst(most).map(\.name)
        var lines = runs.prefix(most).map { "\($0.name): \($0.contents.map(ProjectPluginWords.byItself) ?? "Aere can’t tell what it runs")." }
        if !rest.isEmpty { lines.append("\(rest.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))) may run something by \(rest.count == 1 ? "itself" : "themselves") too.") }
        return "Bring Claude Code’s plugins over to Antigravity? \n" + lines.joined(separator: "\n")
    }

    /// The busy mark while they come.
    nonisolated static let bringing = "add/claude"

    /// `then`: how many came.
    func bringOverFromClaude(onProblem: @escaping (String) -> Void, then done: @escaping (Int) -> Void) {
        var count = 0
        perform(.antigravity, on: Self.bringing, onProblem: onProblem, then: { done(count) }) { harness, _ in
            count = try await (harness as? AntigravityPluginsHarness)?.bringOverFromClaude() ?? 0
        }
    }

    // MARK: Only in a project

    func canMove(_ item: AgentPluginItem, of kind: AgentPaneAgentKind) -> Bool {
        switch item {
        case .plugin(let plugin): listing(of: plugin, in: kind) != nil
        case .server(let server): server.scope == .everywhere && server.isRemovable
        case .skill: true
        case .extra: false
        }
    }

    /// Whether the copy here does everything by itself that `download` would do.
    private static func isKnown(_ download: ProjectPluginDownload, from plugin: AgentPlugin, of kind: AgentPaneAgentKind) async -> Bool {
        var new = download.contents
        // (Nothing starts those in a project.)
        new.unusable = [:]
        guard new.more(than: nil) != nil else { return true }
        guard let folder = plugin.folder, !plugin.isMarketplaceFolder,
              let has = try? await AgentPluginInside.fetch(AgentPluginInside.own(folder, of: kind, manifest: download.manifest)) else { return false }
        defer { has.erase() }
        return new.more(than: has.contents) == nil
    }

    /// `project` gets it, and then `kind` goes without: it is never in neither place. `then` may have a sentence about an agent
    /// that still has it.
    func move(_ item: AgentPluginItem, of kind: AgentPaneAgentKind, to project: UUID, onProblem: @escaping (String) -> Void, then done: @escaping (String?) -> Void) {
        var left: String?
        let offer: (listing: ProjectPluginListing, offer: ProjectPluginListing.Offer)? = if case .plugin(let plugin) = item {
            listing(of: plugin, in: kind).flatMap { listing in AgentPluginRules.offer(listing, for: kind).map { (listing, $0) } }
        } else { nil }
        perform(kind, on: item.id, onProblem: onProblem, then: { done(left) }) { harness, _ in
            switch item {
            case .plugin(let plugin):
                guard let offer else { throw AgentToolsFailure("Its marketplace doesn’t have it any more.") }
                let download = try await ProjectPluginDownload.fetch(offer.offer)
                // (A project gets what the marketplace has now, which may not be what is here.)
                guard await Self.isKnown(download, from: plugin, of: kind) else {
                    download.erase()
                    throw AgentToolsFailure("Its marketplace has another version by now. Add it from the project’s Context tab, then remove it here.")
                }
                if let key = download.contents.keyNames.first(where: { !ProjectPluginWords.isOptional($0, in: download.contents) }) {
                    download.erase()
                    throw AgentToolsFailure("It needs \(ProjectPluginWords.ask(key, in: download.contents)). Add it from the project’s Context tab, then remove it here.")
                }
                if let problem = await ProjectPlugins.add(download, from: offer.offer, of: offer.listing, keys: [:], to: project) {
                    download.erase()
                    throw AgentToolsFailure(problem)
                }
                try await harness.remove(plugin)
            case .server(let server):
                let found = await ProjectSharedTools.find()
                guard var tool = found.tools.first(where: { $0.name == server.name && $0.agents.contains(kind) }) else {
                    throw AgentToolsFailure("Turn it on first, then move it.")
                }
                // (Only this agent's: the others keep theirs.)
                tool.owners.removeAll { $0.kind != kind }
                left = try await ProjectSharedTools.move(tool, to: project).left.first
            case .skill(let skill):
                _ = try await ProjectSkills.add(skill.folder, to: project)
                _ = try AgentToolsSkills.trash(skill)
            case .extra: break
            }
        }
    }
}
