//
//  PhoneDemoPlugins.swift
//  AerePhoneKit
//
//  (Plugins & Skills, 2026-12-29) What the agents of the pretend Mac have for all of their chats (`PhoneDemo`), and what a press does to it.
//

import AereAgentKit
import Foundation

struct PhoneDemoPlugins {
    static let agents = [RemoteAgent(kind: "claude", name: "Claude Code"), RemoteAgent(kind: "codex", name: "Codex"), RemoteAgent(kind: "antigravity", name: "Antigravity"), RemoteAgent(kind: "opencode", name: "OpenCode")]

    private var all: [String: RemotePlugins]
    /// Off in a project, by the item's id.
    private var without: [UUID: Set<String>] = [:]

    init() {
        func plugin(_ name: String, _ line: String, isOn: Bool = true, newer: String? = nil) -> RemotePlugins.Item {
            .init(id: "plugin/" + name.lowercased(), group: .plugin, name: name, line: line, picture: .init(.letter), isOn: isOn, newer: newer, removal: .init())
        }
        func tool(_ name: String, _ line: String, needsSignIn: Bool = false) -> RemotePlugins.Item {
            .init(id: "server/" + name.lowercased(), group: .plugin, name: name, line: line, picture: .init(.plug), isOn: true, needsSignIn: needsSignIn ? true : nil, removal: line == "Added by you" ? .init() : nil)
        }
        func skill(_ name: String, _ line: String, isOn: Bool? = true, others: [String] = []) -> RemotePlugins.Item {
            .init(id: "skill/" + name, group: .skill, name: name, line: line, picture: .init(.skill), isOn: isOn, removal: .init(isToTrash: true, others: others))
        }
        all = Dictionary(uniqueKeysWithValues: [
            RemotePlugins(agent: "claude", items: [
                plugin("Superpowers", "Plans, tests and reviews its own work", newer: "5.2.0"), plugin("Context7", "Looks up the docs of a library", newer: "1.4.1"),
                plugin("Frontend Design", "Draws pages that don\u{2019}t look like a template", isOn: false), tool("Home Library", "Added by you"), tool("Gmail", "From your Claude account", needsSignIn: true),
                skill("photo-grid", "Lays photos out in a grid that loads fast", others: ["OpenCode"]), skill("release-notes", "Writes what is new for the people who use it", others: ["Codex"]),
                .init(id: "extra/helper/proofreader", group: .helper, name: "proofreader", line: "Reads a text for mistakes and changes none", picture: .init(.helper), removal: .init(isToTrash: true)),
            ]),
            RemotePlugins(agent: "codex", items: [plugin("Superpowers", "Plans, tests and reviews its own work"), plugin("Figma", "Reads designs and their sizes"), skill("release-notes", "Writes what is new for the people who use it", others: ["Claude Code"])]),
            RemotePlugins(agent: "antigravity", items: [plugin("Context7", "Looks up the docs of a library"), skill("maps", "Plans a route and checks the times", isOn: nil)]),
            RemotePlugins(agent: "opencode", items: [tool("Home Library", "Added by you"), skill("photo-grid", "Lays photos out in a grid that loads fast", others: ["Claude Code"])]),
        ].map { ($0.agent, $0) })
    }

    func look(at agent: String) -> RemotePlugins { all[agent] ?? RemotePlugins(agent: agent) }

    /// Why not, or what is asked first.
    mutating func change(_ change: RemotePluginChange, of item: String, agent: String) -> String? {
        guard let index = all[agent]?.items.firstIndex(where: { $0.id == item }) else { return nil }
        switch change {
        case .turn(let isOn): all[agent]?.items[index].isOn = isOn
        case .update(_, let knows):
            let more = "Runs a script by itself when a chat starts"
            if item == "plugin/superpowers", knows != more { return RemotePluginChange.asks(more) }
            all[agent]?.items[index].newer = nil
        case .remove: all[agent]?.items.remove(at: index)
        }
        return nil
    }

    // MARK: In a project

    /// Each once, with the agents that have it.
    func items(in project: UUID) -> [RemoteProjectSettings.AgentItem] {
        var found: [RemoteProjectSettings.AgentItem] = []
        for agent in Self.agents.map(\.kind) {
            for item in look(at: agent).items where item.group != .helper && item.isOn != false {
                let id = item.group.rawValue + "/" + item.name.lowercased(), canTurn = agent != "antigravity"
                if let index = found.firstIndex(where: { $0.id == id }) {
                    found[index].agents.append(agent)
                    if canTurn { found[index].isOn = true }
                } else { found.append(.init(id: id, group: item.group, name: item.name, picture: item.picture, agents: [agent], isOn: canTurn ? true : nil)) }
            }
        }
        for index in found.indices where without[project]?.contains(found[index].id) == true && found[index].isOn != nil {
            found[index].isOn = false
            found[index].without = found[index].agents.filter { $0 != "antigravity" }
        }
        return found.filter { $0.group == .plugin } + found.filter { $0.group == .skill }
    }

    mutating func turn(_ item: String, _ isOn: Bool, in project: UUID) {
        if isOn { without[project]?.remove(item) } else { without[project, default: []].insert(item) }
    }
}
