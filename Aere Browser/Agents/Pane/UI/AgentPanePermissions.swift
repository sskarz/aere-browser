//
//  AgentPanePermissions.swift
//  Aere Browser
//
//  (Permission picker, owner request 2026-12-11) Which permission mode new agent chats start in, for every agent:
//  Settings ▸ AI Agents ▸ Agent chat pane ▸ "New chats start in" (`aere.agents.defaultPermissionMode`, Auto by
//  default), and changed per chat with the pane's permission pill. Aere never has its own list of an agent's modes: it
//  matches this choice against the modes the agent itself lists (ACP `mode` settings or the older `modes`, Codex's
//  approval presets). When an agent lists nothing that fits, the agent's own default stays and the pill shows it.
//

import AereAgentKit
import Foundation

enum AgentPanePermissionDefault: String, CaseIterable {
    case auto, acceptEdits, ask, plan, agentDefault

    static let key = "aere.agents.defaultPermissionMode"

    static var current: AgentPanePermissionDefault {
        get { AereSettings.shared.defaults.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .auto }
        set { AereSettings.shared.defaults.set(newValue.rawValue, forKey: key) }
    }

    var title: String {
        switch self {
        // (Demo feedback 2026-12-12) The words agents themselves use for these modes, so Settings and the pane's
        // permission pill read the same.
        case .auto: "Auto"
        case .acceptEdits: "Accept edits"
        case .ask: "Manual"
        case .plan: "Plan"
        case .agentDefault: "The agent's own default"
        }
    }

    var detail: String {
        switch self {
        case .auto: "Works on its own, asks only when something is risky"
        case .acceptEdits: "Edits files on its own, asks before anything else"
        case .ask: "Asks before it changes or runs anything"
        case .plan: "Plans and reads, changes nothing"
        case .agentDefault: "Whatever the agent's own settings say"
        }
    }

    /// The value of the agent's mode that fits, nil when none does (or for `.agentDefault`).
    func match(_ option: AgentChatConfigOption) -> String? {
        guard !option.isBoolean else { return nil }
        func find(_ test: (String) -> Bool) -> String? {
            option.choices.first { test(($0.value + " " + $0.name).lowercased()) }?.value
        }
        let editWords = { (t: String) in t.contains("accept") || t.contains("edit") }
        switch self {
        case .agentDefault: return nil
        case .auto:
            return find { $0.contains("auto") && !editWords($0) && !Self.neverAsks($0) } ?? AgentPanePermissionDefault.acceptEdits.match(option)
        case .acceptEdits: return find { editWords($0) && !$0.contains("plan") }
        case .ask: return find { $0.contains("default") || $0.contains("ask") || $0.contains("manual") || $0.contains("read") }
        case .plan: return find { $0.contains("plan") }
        }
    }

    /// The words (value and name) of a mode that asks nothing. Copilot's "autopilot" isn't an Auto that asks when something is risky.
    private static func neverAsks(_ words: String) -> Bool { ["bypass", "autopilot", "yolo"].contains { words.contains($0) } }

    /// The permission menu's last line: the mode this agent's new chats really start in, by the agent's own name for it.
    func newChatsLine(_ option: AgentChatConfigOption, agent: String) -> String {
        let settings = "(Settings ▸ AI Agents)"
        if let value = match(option), let choice = option.choices.first(where: { $0.value == value }) {
            return "New chats start in \(choice.name) \(settings)."
        }
        return "New chats start as \(agent)'s own settings say."
    }

    /// The mode a reopened chat goes back to: `last`, the one it was in (`AgentChatModes`), or without one the agent's own
    /// value when it says that the chat is planning. Nil: it starts as a new chat does. So does one that was in a mode that
    /// fits none of these, such as one that never asks, also when the agent itself went back to it (Claude Code does): only the
    /// person puts a chat in it, each time it is opened. An agent without an Auto mode (OpenCode lists its agents there,
    /// "build" and "plan") has no such mode to keep out.
    static func reopened(_ last: String?, in option: AgentChatConfigOption) -> String? {
        guard let last else {
            return option.currentValue == Self.plan.match(option) ? option.currentValue : nil
        }
        guard let choice = option.choices.first(where: { $0.value == last }), !neverAsks((choice.value + " " + choice.name).lowercased()) else { return nil }
        return last == CodexAppServerClient.ownPermissionsID || Self.auto.match(option) == nil || allCases.contains { $0.match(option) == last } ? last : nil
    }

    /// Whether a mode may be picked from a phone: one that is known to ask, or `usual`, which new chats of this agent start in anyway (OpenCode
    /// lists its agents there). One Aere doesn't know may be one that never asks, and so may what the person's own Codex settings say.
    static func mayBePickedFromAfar(_ choice: AgentChatConfigOption.Choice, usual: String?) -> Bool {
        let text = (choice.value + " " + choice.name).lowercased()
        func has(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        guard choice.value != CodexAppServerClient.ownPermissionsID,
              !neverAsks(text), !has(["full", "never", "allow", "dont", "don't", "don\u{2019}t", "danger", "skip", "unrestricted"]) else { return false }
        return choice.value == usual || has(["auto", "accept", "edit", "default", "ask", "manual", "read", "plan"])
    }

    /// An agent's permission setting: the one in the `mode` category.
    static func option(in options: [AgentChatConfigOption]) -> AgentChatConfigOption? {
        options.first { $0.category == "mode" && !$0.isBoolean && !$0.choices.isEmpty }
    }
}
