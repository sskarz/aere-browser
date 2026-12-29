//
//  AgentPluginsBoard.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) What Settings ▸ Plugins & Skills shows of each agent, and every change the person
//  makes there. Reading: the plugins, skills and switches first, then the state of its servers, which takes longer (some agents
//  start each one to say how it is). Nothing is read or started while Agents are off, and nothing before the page is looked at.
//
//  A switch moves at once and goes back when the agent says no. An agent's changes run one after another: two of its commands
//  at once could write the same settings file. Nothing waits for the state of the servers, nor for a sign-in, which takes as long
//  as the person does.
//

import AppKit
import Foundation

/// One row of the page.
nonisolated enum AgentPluginItem: Sendable, Equatable, Identifiable {
    case plugin(AgentPlugin)
    case server(AgentToolsServer)
    case skill(AgentToolsSkill)
    case extra(AgentExtra)

    var id: String {
        switch self {
        case .plugin(let plugin): "plugin/" + plugin.id
        case .server(let server): "server/" + server.name
        case .skill(let skill): "skill/" + skill.id
        case .extra(let extra): "extra/" + extra.id
        }
    }

    var name: String {
        switch self {
        case .plugin(let plugin): plugin.name
        // (Claude Code's name for a connector of the person's account.)
        case .server(let server): server.name.hasPrefix(Self.account) ? String(server.name.dropFirst(Self.account.count)) : server.name
        case .skill(let skill): skill.name
        case .extra(let extra): extra.name
        }
    }

    static let account = "claude.ai "
}

@MainActor
final class AgentPluginsBoard {
    static let shared = AgentPluginsBoard()

    enum Phase: Equatable {
        case idle, loading, ready
        /// The agent isn't on this Mac.
        case missing
        case failed(String)
    }

    struct Look: Equatable {
        var phase = Phase.idle
        var setup = AgentPluginSetup()
        /// Its own servers and its account's; a plugin's are its plugin's.
        var servers: [AgentToolsServer] = []
        /// Its settings could be read, so a server that isn't in `servers` isn't there.
        var knowsServers = false
        /// The names in its settings, when they were last read.
        var ownServers: Set<String> = []
        /// The names of servers that came with a plugin, with what each says ("plugin:github:github").
        var pluginServers: [AgentToolsServer] = []
        var skills: [AgentToolsSkill] = []
        /// How many changes of an item are still to come, by its ID.
        var busy: [String: Int] = [:]
        /// The items the person is signing in to.
        var signingIn: Set<String> = []
        /// Where a switch was put, until the agent has done it.
        var wanted: [String: Bool] = [:]
    }

    private(set) var looks: [AgentPaneAgentKind: Look] = [:]
    /// The agent whose page is open, in Settings and in its marketplace.
    var agent = AgentPaneAgentKind.claude { didSet { if agent != oldValue { tell() } } }
    /// The plugin whose page is open.
    var detail: Detail? { didSet { if detail != oldValue { tell() } } }

    /// A plugin from a marketplace, or one that an agent has and no marketplace names.
    struct Detail: Equatable {
        var listing: ProjectPluginListing
        /// The agent that has it, and its name there.
        var own: AgentPaneAgentKind?
        var ownID: String?
    }

    /// The page's order.
    nonisolated static let kinds: [AgentPaneAgentKind] = [.claude, .codex, .antigravity, .opencode]

    let plugins: @MainActor (AgentPaneAgentKind) async -> (any AgentPluginsHarness)?
    private let tools: @MainActor (AgentPaneAgentKind) async -> (any AgentToolsHarness)?
    /// Whether an agent that wasn't on this Mac is now, and is found from here on.
    private let appeared: @MainActor (AgentPaneAgentKind) async -> Bool
    private var loads: [AgentPaneAgentKind: Task<Void, Never>] = [:]
    private var changes: [AgentPaneAgentKind: Task<Void, Never>] = [:]
    private var signIns: [AgentPaneAgentKind: Task<Void, Never>] = [:]
    /// Asking the servers how they are: once at a time, and once more when something changed meanwhile.
    private var asks: [AgentPaneAgentKind: Task<Void, Never>] = [:]
    private var asksAgain: Set<AgentPaneAgentKind> = []
    /// When each agent's plugins, skills and switches were last read.
    private var readAt: [AgentPaneAgentKind: Date] = [:]
    private var watchers: [(owner: () -> AnyObject?, changed: () -> Void)] = []

    init(plugins: @escaping @MainActor (AgentPaneAgentKind) async -> (any AgentPluginsHarness)? = AgentPluginsServices.harness,
         tools: @escaping @MainActor (AgentPaneAgentKind) async -> (any AgentToolsHarness)? = AgentToolsServices.harness,
         appeared: @escaping @MainActor (AgentPaneAgentKind) async -> Bool = AgentPluginsServices.appeared) {
        self.plugins = plugins
        self.tools = tools
        self.appeared = appeared
    }

    /// `changed` is called for every change while `owner` is there.
    func watch(_ owner: AnyObject, _ changed: @escaping () -> Void) {
        watchers.removeAll { $0.owner() == nil || $0.owner() === owner }
        watchers.append(({ [weak owner] in owner }, changed))
    }

    /// Goes up with every change.
    private(set) var revision = 0

    private func tell() {
        revision += 1
        watchers.removeAll { $0.owner() == nil }
        watchers.forEach { $0.changed() }
    }

    func look(_ kind: AgentPaneAgentKind) -> Look { looks[kind] ?? Look() }

    private func change(_ kind: AgentPaneAgentKind, _ edit: (inout Look) -> Void) {
        var look = look(kind)
        edit(&look)
        guard look != looks[kind] else { return }
        looks[kind] = look
        tell()
    }

    func resetForTests() {
        [loads, changes, signIns, asks].flatMap(\.values).forEach { $0.cancel() }
        (looks, loads, changes, signIns, asks, asksAgain) = ([:], [:], [:], [:], [:], [])
        (readAt, watchers, detail, agent) = ([:], [], nil, .claude)
        revision += 1
    }

    // MARK: Reading

    /// Reads `kind` again; what is known stays on the page meanwhile.
    func load(_ kind: AgentPaneAgentKind) { load(kind, asksServers: true) }

    private func load(_ kind: AgentPaneAgentKind, asksServers: Bool) {
        guard AereSettings.shared.agentsEnabled else { return }
        loads[kind]?.cancel()
        change(kind) { if $0.phase != .ready { $0.phase = .loading } }
        loads[kind] = Task { @MainActor [weak self] in
            if await self?.read(kind) == true, asksServers { self?.askServers(kind) }
        }
    }

    /// Where what the agents have is one thing among others (a project's page): reads each that wasn't read in the last
    /// `seconds`, without starting its servers to ask how they are. Only Claude Code is asked, the first time: nothing else
    /// names the connectors of the person's account.
    func glance(_ kinds: [AgentPaneAgentKind] = AgentPluginsBoard.kinds, after seconds: TimeInterval = 60) {
        for kind in kinds where look(kind).phase != .loading {
            if let read = readAt[kind], Date().timeIntervalSince(read) < seconds { continue }
            load(kind, asksServers: kind == .claude && readAt[kind] == nil)
        }
    }

    /// The first time its page is looked at.
    func loadOnce(_ kind: AgentPaneAgentKind) {
        if look(kind).phase == .idle { load(kind) }
    }

    /// Waits for what is being read and changed.
    func ready(_ kind: AgentPaneAgentKind) async {
        await changes[kind]?.value
        await loads[kind]?.value
    }

    /// (Tests) The person's sign-ins and the servers' answers too.
    func settled(_ kind: AgentPaneAgentKind) async {
        await signIns[kind]?.value
        await ready(kind)
        await asks[kind]?.value
    }

    /// Whether it is there, and could be read.
    private func read(_ kind: AgentPaneAgentKind) async -> Bool {
        defer { if !Task.isCancelled { readAt[kind] = Date() } }
        var found = (await plugins(kind), await tools(kind))
        // (It may have been installed since Aere last looked for the agents.)
        if found.0 == nil || found.1 == nil, !Task.isCancelled, await appeared(kind) { found = (await plugins(kind), await tools(kind)) }
        guard let harness = found.0, let tools = found.1 else {
            guard !Task.isCancelled else { return false }
            change(kind) { $0 = Look(phase: .missing, busy: $0.busy) }
            return false
        }
        let home = AgentToolsServices.home, claudeDir = await AgentToolsServices.claudeDir()
        let skills = await AgentToolsFiles.offMain { AgentToolsSkills.list(kind, home: home, project: nil, claudeDir: claudeDir) }.filter { !$0.isAeres }
        do {
            async let own = tools.ownServers()
            let setup = try await harness.setup(skills: skills)
            // (Its file can't be read: then the agent's own list, below, says what there is.)
            let known = (try? await own)?.map(\.server), servers = known ?? []
            guard !Task.isCancelled else { return false }
            change(kind) { look in
                // (What it said before is still so, but not of one that was in its settings and isn't any more.)
                let names = Set(servers.map(\.name)), gone = known == nil ? [] : look.ownServers.subtracting(names)
                look.phase = .ready
                look.knowsServers = known != nil
                if known != nil { look.ownServers = names }
                look.setup = setup
                look.skills = skills
                look.servers = Self.servers(servers, said: look.servers.filter { $0.scope != .everywhere || !gone.contains($0.name) }, off: setup.serversOff)
            }
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            change(kind) { look in look.phase = .failed(error.localizedDescription) }
            return false
        }
    }

    private func askServers(_ kind: AgentPaneAgentKind) {
        // (They may have been turned off while the agent was read.)
        guard AereSettings.shared.agentsEnabled else { return }
        guard asks[kind] == nil else {
            asksAgain.insert(kind)
            return
        }
        asks[kind] = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                self.asksAgain.remove(kind)
                let tools = await self.tools(kind), said = try? await tools?.servers(project: nil)
                guard !Task.isCancelled else { return }
                // (Something was changed meanwhile: what it said may be from before.)
                if self.asksAgain.contains(kind), AereSettings.shared.agentsEnabled { continue }
                self.asks[kind] = nil
                if let said { self.take(said, kind) }
                return
            }
        }
    }

    private func take(_ said: [AgentToolsServer], _ kind: AgentPaneAgentKind) {
        change(kind) { look in
            look.pluginServers = said.filter { $0.scope == .plugin }
            let own = look.servers.filter { $0.scope == .everywhere && (!look.knowsServers || look.ownServers.contains($0.name)) }
            look.servers = Self.servers(own, said: said, off: look.setup.serversOff)
        }
    }

    /// The agent's servers in its own order, with what it said of each. One that is off may be left out of its answer.
    nonisolated static func servers(_ own: [AgentToolsServer], said: [AgentToolsServer], off: Set<String>) -> [AgentToolsServer] {
        let shown = said.filter { [.everywhere, .account].contains($0.scope) && $0.name != "aere" }
        let missing = own.filter { one in one.name != "aere" && !shown.contains { $0.name == one.name } }
        // (A connector of the person's Claude account is in no file here.)
        let connectors = off.filter { name in name.hasPrefix(AgentPluginItem.account) && !shown.contains { $0.name == name } }.sorted().map {
            AgentToolsServer(name: $0, target: "", isRemote: true, scope: .account, status: .disabled)
        }
        let all = shown + missing + connectors
        return all.filter { $0.scope == .everywhere } + all.filter { $0.scope == .account }
    }

    // MARK: Rows

    /// "Plugins": the ones from a marketplace, the ones the person connected, and the ones of the agent's account.
    func pluginItems(_ kind: AgentPaneAgentKind) -> [AgentPluginItem] {
        let look = look(kind)
        return look.setup.plugins.map(AgentPluginItem.plugin) + look.servers.map(AgentPluginItem.server) + extras(look, .app)
    }

    func skillItems(_ kind: AgentPaneAgentKind) -> [AgentPluginItem] {
        let look = look(kind)
        return look.skills.map(AgentPluginItem.skill) + extras(look, .command)
    }

    func helperItems(_ kind: AgentPaneAgentKind) -> [AgentPluginItem] { extras(look(kind), .helper) }
    func instructions(_ kind: AgentPaneAgentKind) -> AgentExtra? { look(kind).setup.extras.first { $0.kind == .instructions } }

    private func extras(_ look: Look, _ kind: AgentExtra.Kind) -> [AgentPluginItem] {
        look.setup.extras.filter { $0.kind == kind }.map(AgentPluginItem.extra)
    }

    /// Whether it is on; nil: it has no switch.
    func isOn(_ item: AgentPluginItem, in kind: AgentPaneAgentKind) -> Bool? {
        let look = look(kind), setup = look.setup
        if let wanted = look.wanted[item.id] { return wanted }
        switch item {
        case .plugin(let plugin): return setup.plugins.first { $0.id == plugin.id }?.isOn ?? plugin.isOn
        case .server(let server): return !setup.serversOff.contains(server.name)
        // (Antigravity has no way to leave one skill out.)
        case .skill(let skill): return kind == .antigravity ? nil : !setup.skillsOff.contains(skill.folder.path)
        case .extra(let extra): return setup.extras.first { $0.id == extra.id }?.isOn
        }
    }

    /// The server that needs the person to sign in: the item itself, or one its plugin brought.
    func signIn(_ item: AgentPluginItem, in kind: AgentPaneAgentKind) -> AgentToolsServer? {
        guard isOn(item, in: kind) == true else { return nil }
        switch item {
        case .server(let server): return server.status == .needsSignIn ? server : nil
        case .plugin(let plugin):
            let servers = look(kind).setup.plugins.first { $0.id == plugin.id }?.servers ?? plugin.servers
            return look(kind).pluginServers.first { $0.status == .needsSignIn && ($0.name.hasPrefix("plugin:\(plugin.slug):") || servers.contains($0.name)) }
        default: return nil
        }
    }

    // MARK: Changing

    /// Runs `work` after whatever else is being changed for the agent, then reads the agent again. What goes wrong is said by
    /// `onProblem`, once the page shows how it really is.
    /// `wants`: where its switch was put. Nothing is changed while Agents are off.
    @discardableResult
    func perform(_ kind: AgentPaneAgentKind, on id: String, wants: Bool? = nil, onProblem: @escaping (String) -> Void, then done: (() -> Void)? = nil,
                 _ work: @escaping @MainActor (_ plugins: any AgentPluginsHarness, _ tools: any AgentToolsHarness) async throws -> Void) -> Task<Void, Never> {
        guard AereSettings.shared.agentsEnabled else {
            onProblem(Self.areOff)
            return Task {}
        }
        let before = changes[kind]
        change(kind) {
            $0.busy[id, default: 0] += 1
            if let wants { $0.wanted[id] = wants }
        }
        let task = Task { @MainActor [weak self] in
            await before?.value
            guard let self else { return }
            guard AereSettings.shared.agentsEnabled else {
                self.isDone(id, kind)
                return onProblem(Self.areOff)
            }
            var problem: String?
            if let harness = await self.plugins(kind), let tools = await self.tools(kind) {
                do { try await work(harness, tools) } catch { problem = error.localizedDescription }
            } else {
                problem = "\(AereAgent(kind: kind).displayName) isn’t on this Mac."
            }
            // (What is read now is from before the next change, which reads it again.)
            self.loads[kind]?.cancel()
            if await self.read(kind) { self.askServers(kind) }
            self.isDone(id, kind)
            if let problem { onProblem(problem) } else { done?() }
        }
        changes[kind] = task
        return task
    }

    nonisolated static let areOff = "Agents are off."

    private func isDone(_ id: String, _ kind: AgentPaneAgentKind) {
        change(kind) { look in
            look.busy[id] = look.busy[id].flatMap { $0 > 1 ? $0 - 1 : nil }
            if look.busy[id] == nil { look.wanted[id] = nil }
        }
    }

    /// Lets the person sign in to `server` in their browser. Other changes don't wait for it.
    func signIn(_ item: AgentPluginItem, to server: AgentToolsServer, in kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void) {
        guard AereSettings.shared.agentsEnabled else { return onProblem(Self.areOff) }
        guard !look(kind).signingIn.contains(item.id) else { return }
        let before = changes[kind], other = signIns[kind]
        change(kind) { $0.signingIn.insert(item.id) }
        signIns[kind] = Task { @MainActor [weak self] in
            await before?.value
            guard let self else { return }
            var problem: String?
            if AereSettings.shared.agentsEnabled, let tools = await self.tools(kind) {
                do {
                    guard tools.signInCommand(server, project: nil) != nil else { throw AgentToolsFailure(tools.signInHelp(server)) }
                    try await tools.signIn(server, project: nil)
                } catch { problem = error.localizedDescription }
            }
            // (Not over until the server has said so itself.)
            self.load(kind)
            await self.loads[kind]?.value
            await self.asks[kind]?.value
            self.change(kind) { $0.signingIn.remove(item.id) }
            if let problem { onProblem(problem) }
            await other?.value
        }
    }

    @discardableResult
    func turn(_ isOn: Bool, _ item: AgentPluginItem, in kind: AgentPaneAgentKind, onProblem: @escaping (String) -> Void) -> Task<Void, Never> {
        perform(kind, on: item.id, wants: isOn, onProblem: onProblem) { harness, _ in
            switch item {
            case .plugin(let plugin): try await harness.turn(isOn, plugin: plugin)
            case .server(let server): try await harness.turn(isOn, server: server)
            case .skill(let skill): try await harness.turn(isOn, skill: skill)
            case .extra(let extra): try await harness.turn(isOn, extra: extra)
            }
        }
    }

    // MARK: Marketplace

    /// The plugin of `listing` that the agent has.
    func plugin(of listing: ProjectPluginListing, in kind: AgentPaneAgentKind) -> AgentPlugin? {
        let ids = Set(listing.offers.compactMap { AgentPluginRules.id(of: $0, in: kind) })
        return look(kind).setup.plugins.first { ids.contains($0.id) }
    }

    /// The newer version its marketplace has.
    func update(for plugin: AgentPlugin, in kind: AgentPaneAgentKind, from market: ProjectMarketplace? = nil) -> ProjectPluginListing.Offer? {
        let offer = (market ?? .shared).listings.lazy.flatMap(\.offers).first { AgentPluginRules.id(of: $0, in: kind) == plugin.id }
        return AgentPluginRules.hasUpdate(plugin, offer) ? offer : nil
    }

    func listing(of plugin: AgentPlugin, in kind: AgentPaneAgentKind, from market: ProjectMarketplace? = nil) -> ProjectPluginListing? {
        (market ?? .shared).listings.first { $0.offers.contains { AgentPluginRules.id(of: $0, in: kind) == plugin.id } }.flatMap { AgentPluginRules.said($0, for: kind) }
    }
}
