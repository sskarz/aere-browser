//
//  RemoteHostPlugins.swift
//  Aere Browser
//
//  (Plugins & Skills, 2026-12-29) What each agent here has for all of its chats, for a phone: the rows of Settings ▸ Plugins & Skills, from
//  the same board, and the same switches, updates and Remove. Nothing is added from there. An update that would do more by itself than the
//  version that is here (a script, a server, a program) says so first, and is only done once the person was told exactly that.
//

import AereAgentKit
import CryptoKit
import Foundation

@MainActor
enum RemoteHostPlugins {
    private static var board: AgentPluginsBoard { .shared }

    static let agents = AgentPluginsBoard.kinds.map { RemoteAgent(kind: $0.rawValue, name: AereAgent(kind: $0).displayName) }
    static func kind(_ agent: String) -> AgentPaneAgentKind? { AgentPluginsBoard.kinds.first { $0.rawValue == agent } }

    // MARK: Reading

    /// (A test never starts the agents of the Mac it runs on.)
    private static var mayRead: Bool { AereSettings.shared.agentsEnabled && (!AereLaunchOptions.current.isXCTestHost || AgentPluginsServices.testHarness != nil) }

    /// A phone looks at the agent's page: as when it is opened here. `changed`: npm has said which of OpenCode's plugins are older.
    static func read(_ kind: AgentPaneAgentKind, changed: @escaping () -> Void) {
        guard mayRead else { return }
        if board.look(kind).phase != .loading { board.load(kind) }
        readMarkets()
        guard kind == .opencode, !AereLaunchOptions.current.isXCTestHost || AgentNpmPackages.testAnswer != nil else { return }
        Task {
            await board.ready(kind)
            let modules = board.look(kind).setup.plugins.filter { $0.marketplace == "npm" && $0.version != nil }.map(\.slug)
            if await AgentNpmPackages.shared.check(modules) { changed() }
        }
    }

    /// A phone looks at a project, where what the agents have is one thing among others.
    static func glance() {
        guard mayRead else { return }
        board.glance()
        readMarkets()
    }

    /// (For what is newer, the plugins' pictures and the way their names are written.)
    private static func readMarkets() {
        if !AereLaunchOptions.current.isXCTestHost || ProjectMarketplace.testLists != nil { ProjectMarketplace.shared.load() }
    }

    static func look(at kind: AgentPaneAgentKind) -> RemotePlugins {
        let agent = kind.rawValue, name = AereAgent(kind: kind).displayName
        switch board.look(kind).phase {
        case .idle, .loading: return RemotePlugins(agent: agent, isLoading: true)
        case .missing: return RemotePlugins(agent: agent, problem: "\(name) isn\u{2019}t on that Mac.")
        case .failed(let why): return RemotePlugins(agent: agent, problem: why)
        case .ready: break
        }
        let groups: [(RemoteKitGroup, [AgentPluginItem])] = [(.plugin, board.pluginItems(kind)), (.skill, board.skillItems(kind)), (.helper, board.helperItems(kind))]
        return RemotePlugins(agent: agent, items: groups.flatMap { group, items in items.map { row($0, in: kind, group) } })
    }

    private static func row(_ item: AgentPluginItem, in kind: AgentPaneAgentKind, _ group: RemoteKitGroup) -> RemotePlugins.Item {
        let look = AgentPluginRowWords.look(item, in: kind, board)
        var row = RemotePlugins.Item(id: key(of: item), group: group, name: look.name, line: AgentAttentionCaption.singleLine(look.line, limit: 160), picture: picture(look.picture), isOn: look.isOn)
        if look.isProblem { row.isProblem = true }
        if look.isBusy { row.isBusy = true }
        if look.action == .signIn { row.needsSignIn = true }
        if case .plugin(let plugin) = item { row.newer = newer(plugin, in: kind) }
        if board.canRemove(item) {
            let others = if case .skill(let skill) = item { skill.sharedWith } else { [String]() }
            row.removal = .init(isToTrash: AgentPluginsBoard.files(of: item) != nil, others: others)
        }
        return row
    }

    /// What a phone knows a row by. (Some items go by where they are on this Mac, which is nobody else's business.)
    static func key(of item: AgentPluginItem) -> String { short(item.id) }
    private static func short(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }

    private static func newer(_ plugin: AgentPlugin, in kind: AgentPaneAgentKind) -> String? {
        board.update(for: plugin, in: kind)?.version ?? board.newerModule(plugin, in: kind)
    }

    // MARK: Pictures

    /// A picture's place, by what the phone knows it as. (Some are files here: where they are is nobody else's business.)
    private static var logos: [String: String] = [:]

    static func picture(_ face: ProjectItemPictureView.Face) -> RemoteKitPicture {
        switch face {
        case .plugin(_, let logo): picture(.letter, logo: logo)
        case .remote(_, let key, _, _): .init(.letter, key: key)
        case .glyph(.reader): .init(.skill)
        case .glyph(.terminal): .init(.command)
        case .glyph(.agent): .init(.helper)
        case .glyph: .init(.plug)
        }
    }

    static func picture(_ drawing: RemoteKitPicture.Drawing, logo: String?) -> RemoteKitPicture {
        guard let logo else { return .init(drawing) }
        if let known = keys[logo] { return .init(drawing, key: known) }
        let key = short(logo)
        (keys[logo], logos[key]) = (key, logo)
        return .init(drawing, key: key)
    }
    private static var keys: [String: String] = [:]

    /// Nil: it is on its way (`ProjectPluginIcons.didLoad`), or there is none.
    static func event(for key: String) -> RemoteEvent? {
        guard let icon = ProjectPluginIcons.icon(logos[key]), let data = CaptureImage.pngData(icon.image) else { return nil }
        return .kitPicture(key: key, data, isWhole: icon.fillsTile)
    }

    // MARK: Changing

    /// Nil: done. Otherwise why not.
    static func change(_ change: RemotePluginChange, of id: String, agent: String) async -> String? {
        guard mayRead, let kind = kind(agent) else { return "That can\u{2019}t be changed right now." }
        // (Aere there was started again since the phone read it.)
        if board.look(kind).phase == .idle { board.load(kind) }
        if board.look(kind).phase == .loading { await board.ready(kind) }
        let name = AereAgent(kind: kind).displayName
        guard let item = (board.pluginItems(kind) + board.skillItems(kind) + board.helperItems(kind)).first(where: { key(of: $0) == id }) else {
            // (Removed already is what was asked.)
            return change == .remove && board.look(kind).phase == .ready ? nil : "\(name) doesn\u{2019}t have that any more."
        }
        switch change {
        case .turn(let isOn):
            guard let now = board.isOn(item, in: kind) else { return "\(name) has no switch for that." }
            guard now != isOn else { return nil }
            return await problem { board.turn(isOn, item, in: kind, onProblem: $0) }
        case .update(let version, let knows):
            guard case .plugin(let plugin) = item, let newer = newer(plugin, in: kind) else { return nil }
            guard newer == version else { return "There is another version by now. Try again." }
            // (An npm module isn't read here either: it updates at once.)
            guard let offer = board.update(for: plugin, in: kind) else { return await problem { board.update(plugin, in: kind, onProblem: $0) } }
            do {
                // (The very files the person is told about are the ones that go in.)
                let new = try await AgentPluginInside.fetch(offer)
                defer { new.erase() }
                if let more = await more(in: new, than: plugin, of: kind), more != knows { return RemotePluginChange.asks(more) }
                return await problem { board.update(plugin, in: kind, to: new, onProblem: $0) }
            } catch { return error.localizedDescription }
        case .remove:
            guard board.canRemove(item) else { return "Remove that on the Mac itself." }
            guard AgentPluginsBoard.files(of: item) != nil else { return await problem { board.remove(item, from: kind, onProblem: $0) } }
            do { _ = try board.trash(item, of: kind) } catch { return "It couldn\u{2019}t be moved to the Trash: \(error.localizedDescription)" }
            // (Until then the phone would see it again.)
            await board.ready(kind)
            return nil
        }
    }

    /// Waits for it to be done.
    private static func problem(_ work: (@escaping (String) -> Void) -> Task<Void, Never>?) async -> String? {
        var problem: String?
        await work { problem = $0 }?.value
        return problem
    }

    /// What the version in `new` does by itself and the one that is here doesn't.
    private static func more(in new: ProjectPluginDownload, than plugin: AgentPlugin, of kind: AgentPaneAgentKind) async -> String? {
        // (Its files here are only looked at, in a copy. Where they can't be read, all of it is said.)
        guard let folder = plugin.folder, !plugin.isMarketplaceFolder,
              let old = try? await AgentPluginInside.fetch(AgentPluginInside.own(folder, of: kind, manifest: new.manifest)) else { return more(in: new.contents, than: nil) }
        defer { old.erase() }
        return more(in: new.contents, than: old.contents)
    }

    static func more(in new: ProjectPluginContents, than old: ProjectPluginContents?) -> String? {
        guard let more = new.more(than: old) else { return nil }
        let places = ProjectPluginWords.places(more, on: "the Mac")
        return [places.isEmpty ? nil : places, ProjectPluginWords.others(more), ProjectPluginWords.apps(more), ProjectPluginWords.times(more).map { "Runs a script by itself \($0)" }].compactMap { $0 }.joined(separator: "\n")
    }

    // MARK: In a project

    /// "From your agents".
    static func items(in project: UUID) -> [RemoteProjectSettings.AgentItem] {
        guard AereSettings.shared.agentsEnabled else { return [] }
        let off = ProjectSharedTools.leftOut(in: project)
        return ProjectAgentItems.look().items.map { item in
            .init(id: item.id, group: item.group == .skill ? .skill : .plugin, name: item.name, picture: picture(item.picture), agents: item.agents.map(\.rawValue),
                  without: item.agentsWithout(off).map(\.rawValue), isOn: item.owners.contains { $0.leftOut != nil } ? item.isOn(off) : nil)
        }
    }

    /// There may be more of them in a moment.
    static var isReadingItems: Bool { mayRead && ProjectAgentItems.look().isLoading }

    /// For every agent that can leave it out.
    static func turn(_ isOn: Bool, _ id: String, in project: UUID) -> String? {
        guard let item = ProjectAgentItems.look().items.first(where: { $0.id == id }) else { return "Your agents don\u{2019}t have that any more." }
        return ProjectSharedTools.turn(isOn, item.parts(), in: project) ? nil : ProjectKit.saveFailure
    }
}
