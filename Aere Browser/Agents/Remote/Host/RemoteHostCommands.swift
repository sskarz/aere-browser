//
//  RemoteHostCommands.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) What "/" offers in a chat, for the phone that writes in it (docs/features/iphone-app.md): the agent's own commands and
//  skills, then those of its terminal that are Aere's controls here (`AgentPaneAereCommand`). The phone does these itself, so they travel with
//  what they do, and never reach the agent, which would take them for a message.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostCommands {
    /// What a list is made of. Compared with every change of a chat, so nothing is made of it before it changed.
    struct Source: Equatable {
        var kind: AgentPaneAgentKind
        /// The agent listed them.
        var sent: [AgentChatCommand]
        /// Skills that came since (`AgentPaneChat.watchedSkills`).
        var found: [AgentChatCommand] = []

        @MainActor var wire: [RemoteAgentCommand] {
            var names = Set<String>()
            let listed = (sent + found).filter { names.insert($0.name.lowercased()).inserted }
            let own = listed.prefix(RemoteAgentCommand.maxCommands).map {
                RemoteAgentCommand(name: $0.name, line: AgentAttentionCaption.singleLine($0.description, limit: 160), hint: $0.hint.map { AgentAttentionCaption.singleLine($0, limit: 80) }, inNewChat: $0.inNewChat ? true : nil)
            }
            let ours = AgentPaneAereCommand.entries(for: kind).compactMap { entry -> RemoteAgentCommand? in
                // Of its names those that would run it here: the agent's own win.
                let names = ([entry.name] + entry.aliases).filter { AgentPaneAereCommand.match("/" + $0, kind: kind, besides: listed)?.action == entry.action }
                guard let first = names.first else { return nil }
                return RemoteAgentCommand(name: first, line: entry.description, hint: entry.hint, act: act(entry.action), aliases: names.count > 1 ? Array(names.dropFirst()) : nil)
            }
            let tools = AgentToolsChatCommand.names(for: kind).filter { AgentToolsChatCommand.opensTools("/" + $0, kind: kind, agentCommands: sent) }
            return own + ours + (tools.first.map { [RemoteAgentCommand(name: $0, act: .tools, aliases: tools.count > 1 ? Array(tools.dropFirst()) : nil)] } ?? [])
        }
    }

    private static func act(_ action: AgentPaneAereCommand) -> RemoteAgentCommand.Act {
        switch action {
        case .newChat: .newChat
        case .earlierChats: .earlierChats
        case .model: .model
        case .permissions: .permissions
        case .options: .options
        case .usage: .usage
        case .rename: .rename
        case .attach: .attach
        case .copy: .copy
        case .accounts: .accounts
        case .help: .help
        case .close: .close
        case .status: .status
        }
    }

    /// Codex' own commands take only typed words, as in the box here: a file that comes with one is never dropped unsaid.
    static func problem(with message: AgentPaneAfar, for kind: AgentPaneAgentKind) -> String? {
        guard kind == .codex, !message.files.isEmpty, let slash = CodexAppServerClient.slash(message.text),
              CodexAppServerClient.builtinCommands.contains(where: { $0.name == slash.name }) else { return nil }
        return "Codex\u{2019}s /\(slash.name) takes only typed words. Send it without files."
    }
}

/// The commands an agent listed last in a chat without a folder, for the phone's next chat with it: a folder can have skills of its own, which
/// another chat doesn't have.
@MainActor
enum AgentPaneCommandsMemory {
    private struct Stored: Codable { var name: String, description: String, hint: String? }
    private static func key(_ kind: AgentPaneAgentKind) -> String { "aere.agentPane.lastCommands.\(kind.rawValue)" }
    private static var read: [AgentPaneAgentKind: [AgentChatCommand]] = [:]

    static func remember(_ commands: [AgentChatCommand], for kind: AgentPaneAgentKind) {
        let kept = commands.prefix(RemoteAgentCommand.maxCommands).map { AgentChatCommand(name: $0.name, description: String($0.description.prefix(200)), hint: $0.hint.map { String($0.prefix(80)) }) }
        guard !kept.isEmpty, kept != last(for: kind), let data = try? JSONEncoder().encode(kept.map { Stored(name: $0.name, description: $0.description, hint: $0.hint) }) else { return }
        read[kind] = kept
        AereSettings.shared.defaults.set(data, forKey: key(kind))
    }

    static func last(for kind: AgentPaneAgentKind) -> [AgentChatCommand] {
        if let read = read[kind] { return read }
        let stored = AereSettings.shared.defaults.data(forKey: key(kind)).flatMap { try? JSONDecoder().decode([Stored].self, from: $0) } ?? []
        let commands = stored.map { AgentChatCommand(name: $0.name, description: $0.description, hint: $0.hint) }
        read[kind] = commands
        return commands
    }

    /// Forgets every agent's list (tests).
    static func clear() {
        read = [:]
        for kind in AgentPaneAgentKind.allCases { AereSettings.shared.defaults.removeObject(forKey: key(kind)) }
    }
}
