//
//  ProjectSharedTools.swift
//  Aere Browser
//
//  (Project tools, 2026-12-22, part 3 of "Build all three") The MCP servers the person's agents have everywhere, seen from one
//  project:
//
//    - Off here (`turn(_:_:in:)`): the project's chats are started without it (`AgentChatSessionOptions.hiddenServers`). The
//      agent's settings aren't touched, and its other chats have it. Kept as names in the project's `shared.json`.
//      Antigravity has no way to leave one out for a single chat.
//    - Moved here (`move(_:to:)`): it becomes a tool of the project's own and is taken out of the agents' settings, each with
//      that agent's own command. This is the only thing in a project's Context tab that changes an agent's settings, and it
//      only happens when the person presses Move Here. It is tried first, and saved here before it is taken out there, so it
//      is never in neither place. `moveBack` puts it back the same way.
//

import AereAgentKit
import Foundation

/// A server that one or more agents have in their own settings.
nonisolated struct ProjectSharedTool: Equatable, Sendable, Identifiable {
    var name: String
    /// The agents that have it, in the roster's order, each with its own copy of it.
    var owners: [Owner]

    struct Owner: Equatable, Sendable {
        var kind: AgentPaneAgentKind
        var server: AgentToolsOwnServer
    }

    var id: String { name + "/" + owners.map(\.kind.rawValue).joined(separator: ",") }
    var agents: [AgentPaneAgentKind] { owners.map(\.kind) }
    /// Why it can't move, in a sentence (nil: it can).
    var obstacle: String? { owners.lazy.compactMap(\.server.obstacle).first }

    /// As it would be typed in the card.
    var draft: ProjectToolDraft? {
        owners.first.map { owner in
            ProjectToolDraft(name: name, target: owner.server.line,
                             keys: owner.server.keys.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) })
        }
    }
}

@MainActor
enum ProjectSharedTools {
    /// The agents that can leave a server out of one chat.
    nonisolated static func canTurnOff(_ kind: AgentPaneAgentKind) -> Bool { [.claude, .codex, .opencode].contains(kind) }

    /// "Claude Code and Codex"
    static func names(_ kinds: [AgentPaneAgentKind]) -> String {
        let names = kinds.map { AereAgent(kind: $0).displayName }
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
    }

    // MARK: The list

    struct Found: Equatable, Sendable {
        var tools: [ProjectSharedTool] = []
        /// Agents whose settings couldn't be read.
        var unread: [AgentPaneAgentKind] = []
    }

    /// What every agent on this Mac has in its own settings, read now. Aere's own server isn't one of them.
    static func find() async -> Found {
        var found = Found(), all: [ProjectSharedTool.Owner] = []
        for kind in AgentToolsServices.kinds {
            guard let harness = await AgentToolsServices.harness(for: kind) else { continue }
            do {
                all += try await harness.ownServers().filter { $0.isOn && $0.name != "aere" }.map { .init(kind: kind, server: $0) }
            } catch {
                found.unread.append(kind)
            }
        }
        found.tools = grouped(all)
        return found
    }

    /// One row for a server that agents have under the same name and run the same way.
    nonisolated static func grouped(_ owners: [ProjectSharedTool.Owner]) -> [ProjectSharedTool] {
        var tools: [ProjectSharedTool] = []
        for owner in owners {
            if let index = tools.firstIndex(where: { $0.name == owner.server.name && $0.owners[0].server.runsTheSame(as: owner.server) }) {
                tools[index].owners.append(owner)
            } else {
                tools.append(ProjectSharedTool(name: owner.server.name, owners: [owner]))
            }
        }
        return tools.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    // MARK: Off in a project

    private struct File: Codable {
        /// The names that are off, by agent.
        var off: [String: [String]] = [:]
    }

    private static func file(for project: UUID) -> URL { ProjectKit.folder(for: project).appendingPathComponent("shared.json") }

    private static func read(_ project: UUID) -> File {
        (try? Data(contentsOf: file(for: project))).flatMap { try? JSONDecoder().decode(File.self, from: $0) } ?? File()
    }

    private static func write(_ file: File, in project: UUID) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: ProjectKit.folder(for: project), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(file).write(to: self.file(for: project), options: .atomic)
        } catch {
            return false
        }
        ProjectSpaces.changed()
        return true
    }

    /// The names of `kind`'s own servers that this project's chats go without.
    static func off(for kind: AgentPaneAgentKind, in project: UUID) -> [String] { off(in: project)[kind.rawValue] ?? [] }

    /// The names that are off in the project, by agent (its raw value).
    static func off(in project: UUID) -> [String: [String]] { read(project).off }

    nonisolated static func isOn(_ tool: ProjectSharedTool, off: [String: [String]]) -> Bool {
        !tool.agents.contains { off[$0.rawValue]?.contains(tool.name) == true }
    }

    /// False when it couldn't be saved.
    static func turn(_ isOn: Bool, _ tool: ProjectSharedTool, in project: UUID) -> Bool {
        var file = read(project)
        for kind in tool.agents where canTurnOff(kind) {
            let names = Set(file.off[kind.rawValue] ?? [])
            let now = isOn ? names.subtracting([tool.name]) : names.union([tool.name])
            file.off[kind.rawValue] = now.isEmpty ? nil : now.sorted()
        }
        return write(file, in: project)
    }

    // MARK: Moving

    /// Moves `tool` into the project. Throws, in a sentence, when it can't be: then nothing has changed. Otherwise the agents
    /// that still have it, each with why (usually none).
    static func move(_ tool: ProjectSharedTool, to project: UUID) async throws -> (moved: ProjectTool, left: [String]) {
        if let obstacle = tool.obstacle { throw AgentToolsFailure(obstacle) }
        guard let draft = tool.draft else { throw AgentToolsFailure("Aere can’t read what it runs.") }
        if let problem = draft.problem(others: ProjectKit.tools(in: project)) { throw AgentToolsFailure(problem) }
        var made = ProjectTool(name: draft.trimmedName, target: draft.trimmedTarget, keyNames: draft.filledKeys.map(\.name))
        made.origin = .init(name: tool.name, agents: tool.agents)
        let keys = tool.owners[0].server.keys
        let checked = await ProjectToolStarter.check(made, keys: keys)
        if let problem = checked.problem { throw AgentToolsFailure("It didn’t start from here, so it stays where it is: \(problem)") }
        made.toolCount = checked.tools.count
        // (That took a while: only what was tried is taken out.)
        guard await find().tools.contains(tool) else { throw AgentToolsFailure("Its settings changed just now. Try again.") }
        if let problem = await ProjectKit.save(made, keys: keys, in: project) { throw AgentToolsFailure(problem) }

        var left: [String] = [], gone: [AgentPaneAgentKind] = []
        for owner in tool.owners {
            do {
                guard let harness = await AgentToolsServices.harness(for: owner.kind) else { throw AgentToolsFailure("Aere can’t find \(names([owner.kind])).") }
                try await harness.remove(owner.server.server, project: nil)
                gone.append(owner.kind)
            } catch {
                left.append(error.localizedDescription)
            }
        }
        guard !gone.isEmpty else {
            _ = ProjectKit.remove(made.id, in: project)
            _ = await ProjectKit.takeKeys(of: made.id, in: project)
            throw AgentToolsFailure(left.first ?? "It couldn’t be taken out of the agents’ settings.")
        }
        if gone != tool.agents { ProjectKit.setOrigin(.init(name: tool.name, agents: gone), of: made.id, in: project) }
        return (ProjectKit.tool(made.id, in: project) ?? made, left)
    }

    /// Puts a moved tool, as it is now, back into the settings of the agents it came from, then takes it out of the project.
    /// Throws, in a sentence, when it can't be; the project then still has it.
    static func moveBack(_ id: UUID, from project: UUID) async throws -> ProjectTool {
        guard let tool = ProjectKit.tool(id, in: project), let origin = tool.origin else { throw AgentToolsFailure("This tool isn’t in the project any more.") }
        guard let keys = await ProjectKit.keys.keys(of: id, project: project) else { throw AgentToolsFailure("Aere couldn’t read its key from your Keychain.") }
        if let missing = tool.keyNames.first(where: { (keys[$0] ?? "").isEmpty }) { throw AgentToolsFailure("Its key \(missing) is missing.") }
        let draft = AgentToolsDraft(name: origin.name, commandOrURL: tool.target, scope: .everywhere, keys: keys.filter { tool.keyNames.contains($0.key) })
        var harnesses: [any AgentToolsHarness] = []
        for kind in origin.agents {
            guard let harness = await AgentToolsServices.harness(for: kind) else { throw AgentToolsFailure("\(names([kind])) isn’t on this Mac any more.") }
            // Codex keeps no header of its own command's, and some agents replace a server of the same name without a word.
            if kind == .codex, draft.isURL, !draft.keys.isEmpty { throw AgentToolsFailure("Codex can’t be given a web address with a key from here.") }
            if try await harness.ownServers().contains(where: { $0.name == origin.name }) {
                throw AgentToolsFailure("\(names([kind])) already has another \(origin.name).")
            }
            harnesses.append(harness)
        }
        var added: [any AgentToolsHarness] = []
        do {
            for harness in harnesses {
                try await harness.add(draft, project: nil)
                added.append(harness)
            }
        } catch {
            // All or nothing.
            for harness in added {
                guard let own = try? await harness.ownServers().first(where: { $0.name == origin.name }) else { continue }
                try? await harness.remove(own.server, project: nil)
            }
            throw error
        }
        guard ProjectKit.remove(id, in: project) != nil else { return tool }
        _ = await ProjectKit.takeKeys(of: id, in: project)
        return tool
    }
}
