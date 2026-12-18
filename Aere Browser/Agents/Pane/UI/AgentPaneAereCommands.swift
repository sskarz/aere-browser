//
//  AgentPaneAereCommands.swift
//  Aere Browser
//
//  (PR 2, agent commands) The commands of each agent's own terminal that it doesn't send over ACP / the app-server
//  because they're its terminal's own window controls (a new chat, the chat picker, the model picker…). In Aere they
//  are Aere's controls: typed or picked in "/", they do what that terminal's command does, here. The rule: someone
//  used to a harness's commands uses them the same way; only the window differs. So each agent gets only the commands
//  its own terminal has (Codex `/new`, OpenCode `/sessions`, Antigravity `/quota`…), with the names (and aliases) it
//  uses, and only when the agent didn't send one of that name itself (then the agent's own runs: it wins on a clash).
//  Pure terminal cosmetics (themes, vim, key maps, status lines, voice, editors) are not listed. The full table per
//  agent is in docs/features/m18-agent-pane.md ("Agent commands, as in each terminal").
//

import AereAgentKit
import Foundation

enum AgentPaneAereCommand: Equatable {
    /// A new chat with the same agent in the same place (`/new`, `/clear`).
    case newChat
    /// The chat picker (`/resume`, `/sessions`).
    case earlierChats
    /// The model chip's menu; with an argument, that model.
    case model
    /// The permission chip's menu; with an argument, that mode.
    case permissions
    /// The other settings (thinking, effort).
    case options
    /// The usage meter.
    case usage
    /// Renames the chat (`/rename <name>`).
    case rename
    /// Adds files (`/mention`).
    case attach
    /// Copies the last answer.
    case copy
    /// Settings ▸ AI Agents, where the agent signs in or out.
    case accounts
    /// Lists the commands ("/" menu).
    case help
    /// Closes the chat (`/exit`).
    case close
    /// The model, permissions, folder and context, as the agent's own `/status` shows them.
    case status

    struct Entry {
        var name: String
        var aliases: [String] = []
        var description: String
        var hint: String? = nil
        var action: AgentPaneAereCommand
        /// Aliases that stay Aere's even when the agent sends the main name itself: commands of the terminal's own that
        /// Aere maps on purpose (Claude Code's /cost and /stats are the usage meter here). Any other alias follows its
        /// name: when the agent sends the name, the alias is the agent's too.
        var keptAliases: [String] = []
    }

    /// Each agent's terminal commands that are Aere's controls here (checked against each terminal's command list: Claude
    /// Code 2.1.345 docs, Codex 0.178 `slash_command.rs`, OpenCode 2.6.1 TUI source, Antigravity CLI 1.5 reference).
    static func entries(for kind: AgentPaneAgentKind) -> [Entry] {
        let new = Entry(name: "new", description: "Start a new chat here", action: .newChat)
        let clear = Entry(name: "clear", description: "Start a new chat here, with an empty context", action: .newChat)
        let copy = Entry(name: "copy", description: "Copy the last answer", action: .copy)
        let help = Entry(name: "help", description: "List the commands", action: .help)
        let exit = Entry(name: "exit", aliases: ["quit"], description: "Close this chat", action: .close)
        let rename = Entry(name: "rename", description: "Rename this chat", hint: "<name>", action: .rename)
        let status = Entry(name: "status", description: "Show the model, permissions, folder and context", action: .status)
        switch kind {
        case .claude:
            return [
                Entry(name: "clear", aliases: ["reset", "new"], description: "Start a new chat here, with an empty context", action: .newChat),
                Entry(name: "resume", aliases: ["continue"], description: "Open an earlier chat", action: .earlierChats),
                // Claude Code's adapter sends its own /model, /usage and /rename (they win); /cost and /stats are the meter.
                Entry(name: "model", description: "Choose the model", hint: "[model]", action: .model),
                rename,
                Entry(name: "usage", aliases: ["cost", "stats"], description: "Show your plan's usage", action: .usage,
                      keptAliases: ["cost", "stats"]),
                Entry(name: "permissions", aliases: ["allowed-tools"], description: "Choose what Claude may do without asking",
                      action: .permissions),
                status, copy, help, exit,
                Entry(name: "login", description: "Sign in (Settings ▸ AI Agents)", action: .accounts),
                Entry(name: "logout", description: "Sign out (Settings ▸ AI Agents)", action: .accounts),
            ]
        case .codex:
            return [
                new, clear,
                Entry(name: "resume", description: "Open an earlier chat", action: .earlierChats),
                Entry(name: "model", description: "Choose the model and reasoning effort", hint: "[model]", action: .model),
                Entry(name: "permissions", description: "Choose what Codex may do", action: .permissions),
                Entry(name: "usage", description: "Show your plan's usage", action: .usage),
                rename,
                Entry(name: "mention", description: "Add a file to the message", action: .attach),
                copy,
                Entry(name: "logout", description: "Sign out (Settings ▸ AI Agents)", action: .accounts),
            ]
        case .opencode:
            return [
                new, clear,
                Entry(name: "sessions", aliases: ["resume", "continue"], description: "Open an earlier chat", action: .earlierChats),
                Entry(name: "models", description: "Choose the model", hint: "[model]", action: .model),
                Entry(name: "variants", aliases: ["thinking", "effort"], description: "Choose how hard the model thinks",
                      action: .options),
                rename, copy, status,
                Entry(name: "usage", aliases: ["stats"], description: "Show the usage", action: .usage),
                Entry(name: "connect", aliases: ["login", "auth"], description: "Sign in to a provider (Settings ▸ AI Agents)",
                      action: .accounts),
                help,
                Entry(name: "exit", aliases: ["quit", "q"], description: "Close this chat", action: .close),
            ]
        case .antigravity:
            return [
                Entry(name: "clear", aliases: ["new"], description: "Start a new chat here, with an empty context", action: .newChat),
                Entry(name: "resume", aliases: ["switch", "conversation"], description: "Open an earlier chat", action: .earlierChats),
                rename,
                Entry(name: "model", description: "Choose the model", hint: "[model]", action: .model),
                Entry(name: "effort", aliases: ["thinking"], description: "Choose how hard the model thinks", action: .options),
                Entry(name: "permissions", description: "Choose what Antigravity may do", action: .permissions),
                Entry(name: "usage", aliases: ["quota"], description: "Show your quota", action: .usage),
                // (Play-test) Its terminal has none; sent, it reached the model as a message.
                status,
                copy,
                Entry(name: "logout", description: "Sign out (Settings ▸ AI Agents)", action: .accounts),
                help, exit,
            ]
        case .copilot:
            return [clear, status, copy, help, exit]
        }
    }

    /// The menu rows for this agent: its terminal's controls it didn't send itself.
    static func menuCommands(for kind: AgentPaneAgentKind, besides sent: [AgentChatCommand]) -> [AgentChatCommand] {
        let taken = Set(sent.map { $0.name.lowercased() })
        return entries(for: kind).filter { !taken.contains($0.name) }
            .map { AgentChatCommand(name: $0.name, description: $0.description, hint: $0.hint) }
    }

    /// Whether the command uses what follows its name ("/model haiku", "/permissions plan", "/rename Notes").
    static func takesArgument(_ action: AgentPaneAereCommand) -> Bool { [.model, .permissions, .rename, .help].contains(action) }

    /// The Aere control `text` runs ("/name" or "/name argument", by a name or alias), with its argument; nil when it's
    /// none, or when the agent sent a command of that name itself.
    static func match(_ text: String, kind: AgentPaneAgentKind, besides sent: [AgentChatCommand]) -> (action: AgentPaneAereCommand, name: String, argument: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let word = String(trimmed.dropFirst().prefix { !$0.isWhitespace }).lowercased()
        guard !word.isEmpty, !sent.contains(where: { $0.name.lowercased() == word }) else { return nil }
        guard let entry = entries(for: kind).first(where: { $0.name == word || $0.aliases.contains(word) }) else { return nil }
        if word != entry.name, sent.contains(where: { $0.name.lowercased() == entry.name }), !entry.keptAliases.contains(word) { return nil }
        let argument = trimmed.dropFirst(1 + word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (entry.action, word, argument)
    }

    /// (Second review) An alias whose command the agent sends itself goes to the agent by that command's own name
    /// ("/continue" → "/resume"): the agent knows its command, not Aere's alias for it. Nil when `text` isn't one.
    static func agentSpelling(_ text: String, kind: AgentPaneAgentKind, besides sent: [AgentChatCommand]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let word = String(trimmed.dropFirst().prefix { !$0.isWhitespace }).lowercased()
        guard !word.isEmpty, !sent.contains(where: { $0.name.lowercased() == word }),
              let entry = entries(for: kind).first(where: { $0.aliases.contains(word) && $0.name != word }),
              !entry.keptAliases.contains(word),
              let command = sent.first(where: { $0.name.lowercased() == entry.name }) else { return nil }
        let rest = trimmed.dropFirst(1 + word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return "/" + command.name + (rest.isEmpty ? "" : " " + rest)
    }
}
