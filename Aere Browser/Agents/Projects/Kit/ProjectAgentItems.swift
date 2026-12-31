//
//  ProjectAgentItems.swift
//  Aere Browser
//
//  (Plugins & Skills in Settings, 2026-12-29) What a project's chats have from their agents: the plugins, servers, apps and
//  skills that are on in Settings ▸ Plugins & Skills (`AgentPluginsBoard`), each once with the agents that have it. The project's
//  Context tab and its settings show them under "From your agents", and the person turns one off for this project's chats
//  (`ProjectSharedTools.turn`):
//
//                 a plugin        a server             a skill            an app
//    Claude Code  enabledPlugins  deniedMcpServers     skillOverrides     -        in the settings of the one session
//    Codex        plugins         mcp_servers          skills.config      apps     in the thread's config
//    OpenCode     -               mcp.servers          permissions        -        in its inline config
//    Antigravity  -               -                    -                  -        it has no settings for one chat
//
//  Commands, helper agents and instructions aren't here: they are the person's own words, and only Settings lists them.
//

import AereAgentKit
import Foundation

/// Something one or more agents have for every chat.
struct ProjectAgentItem: Equatable, Identifiable {
    enum Group: String { case plugin, skill }

    struct Owner: Equatable {
        var kind: AgentPaneAgentKind
        /// What this agent is told to leave out; nil: it can't.
        var leftOut: AgentChatLeftOut?
    }

    var group: Group
    var name: String
    var picture: ProjectItemPictureView.Face
    /// The agents that have it, in the page's order.
    var owners: [Owner]

    var id: String { group.rawValue + "/" + name.lowercased() }
    var agents: [AgentPaneAgentKind] { owners.map(\.kind) }

    /// Whether `kind` has it in the project's chats.
    func isOn(for kind: AgentPaneAgentKind, _ off: [String: AgentChatLeftOut]) -> Bool {
        guard let part = owners.first(where: { $0.kind == kind })?.leftOut else { return true }
        return off[kind.rawValue]?.contains(part) != true
    }

    /// The agents that go without it here.
    func agentsWithout(_ off: [String: AgentChatLeftOut]) -> [AgentPaneAgentKind] { agents.filter { !isOn(for: $0, off) } }

    /// Off when every agent that can leave it out does.
    func isOn(_ off: [String: AgentChatLeftOut]) -> Bool {
        let able = owners.count { $0.leftOut != nil }
        return able == 0 || agentsWithout(off).count < able
    }

    /// Whether no agent has it here any more: then it looks off. One that can't leave it out still has it.
    func isGone(_ off: [String: AgentChatLeftOut]) -> Bool { agentsWithout(off).count == owners.count }

    /// What is turned on or off with it: for `kind`, or for every agent that can.
    func parts(for kind: AgentPaneAgentKind? = nil) -> [AgentPaneAgentKind: AgentChatLeftOut] {
        Dictionary(owners.compactMap { owner in
            owner.leftOut.flatMap { kind == nil || kind == owner.kind ? (owner.kind, $0) : nil }
        }, uniquingKeysWith: { first, _ in first })
    }
}

enum ProjectAgentItems {
    /// What the agents bring, as far as it is known.
    struct Look: Equatable {
        var items: [ProjectAgentItem] = []
        /// An agent is still being read for the first time.
        var isLoading = false
        /// Agents that couldn't be read.
        var unread: [AgentPaneAgentKind] = []
    }

    /// What `kind` is told to leave out for `item`; nil: it has no way to, for one chat.
    static func leftOut(_ item: AgentPluginItem, for kind: AgentPaneAgentKind) -> AgentChatLeftOut? {
        switch (item, kind) {
        case (.plugin(let plugin), .claude), (.plugin(let plugin), .codex): .init(plugins: [plugin.id])
        case (.server(let server), .claude), (.server(let server), .codex), (.server(let server), .opencode): .init(servers: [server.name])
        case (.skill(let skill), .claude): .init(skills: ClaudePluginsHarness.names(of: skill))
        case (.skill(let skill), .codex): .init(skills: [CodexPluginsHarness.file(of: skill).path])
        case (.skill(let skill), .opencode): .init(skills: [skill.name])
        case (.extra(let extra), .codex) where extra.kind == .app: .init(apps: [extra.key])
        default: nil
        }
    }

    /// Picks the stronger picture when two agents share an item:
    /// local file logos > remote marketplace web logos > allowlisted live favicons > monograms.
    static func preferredPicture(_ current: ProjectItemPictureView.Face, over incoming: ProjectItemPictureView.Face) -> ProjectItemPictureView.Face {
        func rank(_ logo: String?) -> Int {
            guard let logo else { return 0 }
            if ProjectPluginIcons.isFile(logo) { return 3 }
            if ProjectPluginIcons.isWeb(logo) { return 2 }
            if ProjectPluginIcons.isFaviconWeb(logo) { return 1 }
            return 0
        }
        return rank(incoming.logo) > rank(current.logo) ? incoming : current
    }

    private static var last: (board: ObjectIdentifier, revision: [Int], look: Look)?

    /// (Made again only when an agent or the marketplace said something new: a project's page asks at every change in a chat.)
    static func look(_ board: AgentPluginsBoard? = nil) -> Look {
        let board = board ?? .shared, id = ObjectIdentifier(board), revision = [board.revision, ProjectMarketplace.shared.revision]
        if let last, last.board == id, last.revision == revision { return last.look }
        let look = make(board)
        last = (id, revision, look)
        return look
    }

    private static func make(_ board: AgentPluginsBoard) -> Look {
        var look = Look()
        for kind in AgentPluginsBoard.kinds {
            switch board.look(kind).phase {
            case .loading: look.isLoading = true
            case .failed: look.unread.append(kind)
            case .idle, .missing, .ready: break
            }
        }
        for group in [ProjectAgentItem.Group.plugin, .skill] {
            var found: [ProjectAgentItem] = []
            for kind in AgentPluginsBoard.kinds where board.look(kind).phase == .ready {
                let items = group == .plugin ? board.pluginItems(kind) : board.look(kind).skills.map(AgentPluginItem.skill)
                // (One that is off in Settings doesn't come along.)
                for item in items where board.isOn(item, in: kind) != false {
                    let words = AgentPluginRowWords.look(item, in: kind, board), part = leftOut(item, for: kind)
                    guard let index = found.firstIndex(where: { $0.name.caseInsensitiveCompare(words.name) == .orderedSame }) else {
                        found.append(.init(group: group, name: words.name, picture: words.picture, owners: [.init(kind: kind, leftOut: part)]))
                        continue
                    }
                    found[index].picture = preferredPicture(found[index].picture, over: words.picture)
                    // (An agent may have a plugin and a server of the same name: they go together.)
                    if let owner = found[index].owners.firstIndex(where: { $0.kind == kind }) {
                        let old = found[index].owners[owner].leftOut
                        found[index].owners[owner].leftOut = old.flatMap { old in part.map(old.adding) }
                    } else {
                        found[index].owners.append(.init(kind: kind, leftOut: part))
                    }
                }
            }
            look.items += found
        }
        return look
    }

    /// Forgets the servers and skills that are off in `project` and that their agent doesn't have any more, so that another one
    /// given that name later isn't off without the person knowing. (A plugin's and an app's name is its alone.) An agent that
    /// wasn't read keeps its names, and so does a connector of the person's account, which not every reading lists.
    static func tidy(_ project: UUID, _ board: AgentPluginsBoard? = nil) {
        let board = board ?? .shared
        var gone: [AgentPaneAgentKind: AgentChatLeftOut] = [:]
        for (raw, off) in ProjectSharedTools.leftOut(in: project) {
            guard let kind = AgentPaneAgentKind(rawValue: raw) else { continue }
            let look = board.look(kind)
            guard look.phase == .ready else { continue }
            let servers = Set(look.servers.map(\.name)).union(look.setup.serversOff)
            let skills = Set(look.skills.flatMap { leftOut(.skill($0), for: kind)?.skills ?? [] })
            let part = AgentChatLeftOut(servers: look.knowsServers ? off.servers.filter { !servers.contains($0) && !$0.hasPrefix(AgentPluginItem.account) } : [],
                                        skills: off.skills.filter { !skills.contains($0) })
            if !part.isEmpty { gone[kind] = part }
        }
        if !gone.isEmpty { ProjectSharedTools.turn(true, gone, in: project) }
    }
}
