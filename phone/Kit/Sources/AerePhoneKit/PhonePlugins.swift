//
//  PhonePlugins.swift
//  AerePhoneKit
//
//  (Plugins & Skills, 2026-12-29) What each agent on a Mac has for all of its chats, on the phone (docs/features/agent-plugins.md): switched,
//  updated and removed from here, and never added. All of it stays on that Mac.
//

import AereAgentKit
import Foundation

/// A small picture of a plugin's.
public struct PhoneKitPicture: Equatable, Sendable {
    public let data: Data
    /// It has a ground of its own out to its edges. The others stand on a white tile.
    public let isWhole: Bool
}

/// What came of an update.
public enum PhonePluginUpdate: Equatable, Sendable {
    case done
    /// The new version does this by itself, and the one that is there doesn't: `updatePlugin` again with it, once the person said so.
    case asks(String)
    case failed(String)
}

/// Pressed here, and that Mac hasn't done it yet.
struct PhonePluginEdit: Equatable {
    enum What: Equatable { case turn(Bool), update, remove }
    let agent: String
    let item: String
    let what: What
    let number: Int
}

extension PhoneLink {
    /// Shown while the person looks at that agent's page. Until the task is cancelled.
    public func followPlugins(of agent: String) async {
        // (Another page may still be going away: the last one that came is the one on screen.)
        followedPlugins.append(agent)
        askForPlugins()
        defer {
            if let index = followedPlugins.lastIndex(of: agent) { followedPlugins.remove(at: index) }
            if pluginAgents != nil, followedPlugins.isEmpty { ask(.plugins(agent: nil)) }
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    func askForPlugins() { if pluginAgents != nil, let agent = followedPlugins.last { ask(.plugins(agent: agent)) } }

    /// As it is there, with what was just done here. Nil: that Mac hasn't said yet.
    public func plugins(of agent: String) -> RemotePlugins? {
        plugins[agent].map { said in
            var said = said
            for edit in pluginEdits where edit.agent == agent {
                guard let index = said.items.firstIndex(where: { $0.id == edit.item }) else { continue }
                switch edit.what {
                case .turn(let isOn): said.items[index].isOn = isOn
                case .update: said.items[index].isBusy = true
                case .remove: said.items.remove(at: index)
                }
            }
            return said
        }
    }

    /// Here at once, and back if that Mac couldn't. Returns why.
    public func turnPlugin(_ isOn: Bool, _ item: String, of agent: String) async -> String? {
        await change(.turn(isOn), item, of: agent) { .turn(on: isOn) }
    }

    public func removePlugin(_ item: String, of agent: String) async -> String? { await change(.remove, item, of: agent) { .remove } }

    /// `knows`: what the person was told it does by itself.
    public func updatePlugin(_ item: String, of agent: String, to version: String, knows: String? = nil) async -> PhonePluginUpdate {
        let problem = await change(.update, item, of: agent) { .update(to: version, knows: knows) }
        if let asked = RemotePluginChange.asked(in: problem) { return .asks(asked) }
        return problem.map(PhonePluginUpdate.failed) ?? .done
    }

    private func change(_ what: PhonePluginEdit.What, _ item: String, of agent: String, _ change: () -> RemotePluginChange) async -> String? {
        pluginEditCount += 1
        let edit = PhonePluginEdit(agent: agent, item: item, what: what, number: pluginEditCount), asked = change()
        // (Of a switch that is pressed again only the last press counts.)
        pluginEdits.append(edit)
        let problem = await press { .changePlugin(id: $0, agent: agent, item: item, asked) }
        pluginEdits.removeAll { $0 == edit }
        return problem == unsure ? "The connection dropped, so it may not have been done." : problem
    }

    /// What its agents bring to a project, on or off in it.
    public func turn(agentItem: String, _ isOn: Bool, in project: UUID) async -> String? { await press { .project(id: $0, .agentItem(project: project, item: agentItem, on: isOn)) } }
}
