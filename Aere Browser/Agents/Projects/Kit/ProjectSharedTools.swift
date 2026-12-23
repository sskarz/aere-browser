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
        /// Every name in the settings that could be read, the ones that are off there too.
        var names: [AgentPaneAgentKind: Set<String>] = [:]
    }

    /// What every agent on this Mac has in its own settings, read now. Aere's own server isn't one of them.
    static func find() async -> Found {
        var found = Found(), all: [ProjectSharedTool.Owner] = []
        for kind in AgentToolsServices.kinds {
            guard let harness = await AgentToolsServices.harness(for: kind) else { continue }
            do {
                let servers = try await harness.ownServers()
                found.names[kind] = Set(servers.map(\.name))
                all += servers.filter { $0.isOn && $0.name != "aere" }.map { .init(kind: kind, server: $0) }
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

    /// The agents that have it and go without it here.
    nonisolated static func agentsWithout(_ tool: ProjectSharedTool, off: [String: [String]]) -> [AgentPaneAgentKind] {
        tool.agents.filter { off[$0.rawValue]?.contains(tool.name) == true }
    }

    /// Off when every agent that can leave it out does.
    nonisolated static func isOn(_ tool: ProjectSharedTool, off: [String: [String]]) -> Bool {
        let able = tool.agents.filter(canTurnOff)
        return able.isEmpty || agentsWithout(tool, off: off).count < able.count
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

    private static func turnOn(_ name: String, for kinds: [AgentPaneAgentKind], in project: UUID) {
        var file = read(project)
        let before = file.off
        for kind in kinds {
            let now = (file.off[kind.rawValue] ?? []).filter { $0 != name }
            file.off[kind.rawValue] = now.isEmpty ? nil : now
        }
        if file.off != before { _ = write(file, in: project) }
    }

    /// Forgets the names that are off here and that their agent doesn't have any more, so that another server given that name
    /// later isn't off without the person knowing. An agent whose settings couldn't be read keeps its names.
    static func tidy(_ found: Found, in project: UUID) {
        for (kind, names) in found.names {
            for name in off(for: kind, in: project) where !names.contains(name) { turnOn(name, for: [kind], in: project) }
        }
    }

    // MARK: Moving

    /// One move at a time: a second one would look at settings the first is about to change.
    private static var isMoving = false

    private static func alone<T>(_ work: () async throws -> T) async throws -> T {
        guard !isMoving else { throw AgentToolsFailure("Another tool is moving right now. Try again in a moment.") }
        isMoving = true
        defer { isMoving = false }
        return try await work()
    }

    /// Moves `tool` into the project. Throws, in a sentence, when it can't be: then the agents have it as before. Otherwise what
    /// to tell about agents that may still have it (usually nothing).
    static func move(_ tool: ProjectSharedTool, to project: UUID) async throws -> (moved: ProjectTool, left: [String]) {
        try await alone { try await moveAlone(tool, to: project) }
    }

    private static func moveAlone(_ tool: ProjectSharedTool, to project: UUID) async throws -> (moved: ProjectTool, left: [String]) {
        if let obstacle = tool.obstacle { throw AgentToolsFailure(obstacle) }
        guard let draft = tool.draft else { throw AgentToolsFailure("Aere can’t read what it runs.") }
        if let problem = draft.problem(others: ProjectKit.tools(in: project)) { throw AgentToolsFailure(problem) }
        var made = ProjectTool(name: draft.trimmedName, target: draft.trimmedTarget, keyNames: draft.filledKeys.map(\.name))
        made.origin = .init(name: tool.name, agents: tool.agents)
        let keys = tool.owners[0].server.keys
        let checked = await ProjectToolStarter.check(made, keys: keys)
        // (Its agents have a sign-in of their own, which taking it out of their settings could end.)
        if checked.signIn != nil {
            throw AgentToolsFailure("It wants a sign-in, which can’t move. Its agents keep it. To have it here, use Set Up a Tool… and sign in.")
        }
        if let problem = checked.problem { throw AgentToolsFailure("It didn’t start from here, so it stays where it is: \(problem)") }
        made.toolCount = checked.tools.count
        // (That took a while: only what was tried is taken out.)
        guard await find().tools.contains(tool) else { throw AgentToolsFailure("Its settings changed just now. Try again.") }
        if let problem = await ProjectKit.save(made, keys: keys, in: project) { throw AgentToolsFailure(problem) }

        // The project has it now. From here on what an agent's settings say counts, not how its command ended: one that ran out
        // of time may have done its work.
        var left: [String] = [], gone: [AgentPaneAgentKind] = [], unsure: [AgentPaneAgentKind] = []
        for owner in tool.owners where ProjectKit.tool(made.id, in: project) != nil {
            guard let harness = await AgentToolsServices.harness(for: owner.kind) else {
                left.append("Aere can’t find \(names([owner.kind])).")
                continue
            }
            do {
                try await harness.remove(owner.server.server, project: nil)
                gone.append(owner.kind)
            } catch {
                switch await own(tool.name, of: harness) {
                case .success(nil): gone.append(owner.kind)
                case .success: left.append(line(error, keys))
                case .failure:
                    unsure.append(owner.kind)
                    left.append("Aere can’t tell whether \(names([owner.kind])) still has it.")
                }
            }
        }
        guard ProjectKit.tool(made.id, in: project) != nil else {
            // The project, or the tool in it, was deleted meanwhile: it goes back where it came from.
            var lost: [String] = []
            for kind in gone {
                do {
                    guard let harness = await AgentToolsServices.harness(for: kind) else { throw AgentToolsFailure("Aere can’t find \(names([kind])).") }
                    _ = try await add(made, named: tool.name, keys: keys, to: harness)
                } catch {
                    lost.append(error.localizedDescription)
                }
            }
            throw AgentToolsFailure(lost.isEmpty ? "It was removed from the project meanwhile, so it is back with \(names(tool.agents))."
                : "It was removed from the project meanwhile, and it couldn’t go back: \(lost[0])")
        }
        guard !gone.isEmpty || !unsure.isEmpty else {
            _ = ProjectKit.remove(made.id, in: project)
            _ = await ProjectKit.takeKeys(of: made.id, in: project)
            throw AgentToolsFailure(left.first ?? "It couldn’t be taken out of the agents’ settings.")
        }
        let origin = gone.isEmpty ? unsure : gone
        if origin != tool.agents { ProjectKit.setOrigin(.init(name: tool.name, agents: origin), of: made.id, in: project) }
        // (Off here meant this one. Moved back, or another one of that name, it starts on.)
        turnOn(tool.name, for: gone, in: project)
        return (ProjectKit.tool(made.id, in: project) ?? made, left)
    }

    /// Puts a moved tool, as it is now, back into the settings of the agents it came from, then takes it out of the project.
    /// Throws, in a sentence, when it can't be; the project then still has it.
    static func moveBack(_ id: UUID, from project: UUID) async throws -> ProjectTool {
        try await alone { try await moveBackAlone(id, from: project) }
    }

    private static func moveBackAlone(_ id: UUID, from project: UUID) async throws -> ProjectTool {
        guard let tool = ProjectKit.tool(id, in: project), let origin = tool.origin else { throw AgentToolsFailure("This tool isn’t in the project any more.") }
        guard let saved = await ProjectKit.keys.keys(of: id, project: project) else { throw AgentToolsFailure("Aere couldn’t read its key from your Keychain.") }
        if let missing = tool.keyNames.first(where: { (saved[$0] ?? "").isEmpty }) { throw AgentToolsFailure("Its key \(missing) is missing.") }
        let keys = saved.filter { tool.keyNames.contains($0.key) }
        var harnesses: [any AgentToolsHarness] = []
        for kind in origin.agents {
            guard let harness = await AgentToolsServices.harness(for: kind) else { throw AgentToolsFailure("\(names([kind])) isn’t on this Mac any more.") }
            // Codex keeps no header of its own command's, and some agents replace a server of the same name without a word.
            if kind == .codex, tool.isWeb, !keys.isEmpty { throw AgentToolsFailure("Codex can’t be given a web address with a key from here.") }
            if let other = try await own(origin.name, of: harness).get() {
                // (The very same one: an earlier try put it back.)
                guard runsTheSame(other, tool, keys) else { throw AgentToolsFailure("\(names([kind])) already has another \(origin.name).") }
                continue
            }
            harnesses.append(harness)
        }
        var added: [any AgentToolsHarness] = []
        do {
            for harness in harnesses {
                added.append(harness)
                try await add(tool, named: origin.name, keys: keys, to: harness)
            }
        } catch {
            // All or nothing: also what the one that failed may have written.
            var stuck: [AgentPaneAgentKind] = []
            for harness in added {
                if case .success(let own?) = await own(origin.name, of: harness) { try? await harness.remove(own.server, project: nil) }
                if case .success(nil) = await own(origin.name, of: harness) { continue }
                stuck.append(harness.kind)
            }
            throw AgentToolsFailure(line(error, keys) + (stuck.isEmpty ? "" : " \(names(stuck)) may have it too."))
        }
        guard ProjectKit.remove(id, in: project) != nil || ProjectKit.tool(id, in: project) == nil else {
            throw AgentToolsFailure("It is back with \(names(origin.agents)) too, but the project couldn’t be saved without it.")
        }
        _ = await ProjectKit.takeKeys(of: id, in: project)
        return tool
    }

    /// The server called `name` in the agent's settings now (nil: there is none), or why they can't be read.
    private static func own(_ name: String, of harness: any AgentToolsHarness) async -> Result<AgentToolsOwnServer?, any Error> {
        do { return .success(try await harness.ownServers().first { $0.name == name }) } catch { return .failure(error) }
    }

    /// The agent's own command adds it. One that failed, but did its work, counts as done.
    private static func add(_ tool: ProjectTool, named name: String, keys: [String: String], to harness: any AgentToolsHarness) async throws {
        // (`~/` is the home folder here; an agent's own settings take it as it is written.)
        let target = tool.isWeb ? tool.target : (ProjectToolDraft.words(tool.target) ?? []).map(AgentToolsDraft.shellQuoted).joined(separator: " ")
        do {
            try await harness.add(AgentToolsDraft(name: name, commandOrURL: target, scope: .everywhere, keys: keys), project: nil)
        } catch {
            if case .success(let now?) = await own(name, of: harness), runsTheSame(now, tool, keys) { return }
            throw AgentToolsFailure(line(error, keys))
        }
    }

    private static func runsTheSame(_ own: AgentToolsOwnServer, _ tool: ProjectTool, _ keys: [String: String]) -> Bool {
        own.keys == keys && (tool.isWeb ? own.url == tool.target : own.url == nil && own.command == ProjectToolDraft.words(tool.target))
    }

    /// An agent's command had the keys on its line, and may repeat them in what it says.
    private static func line(_ error: any Error, _ keys: [String: String]) -> String {
        ProjectToolCheck.line(error.localizedDescription, secrets: Array(keys.values))
    }
}
