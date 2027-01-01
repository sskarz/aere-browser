//
//  AgentPanePermissions.swift
//  Aere Browser
//
//  (Permission picker, owner request 2026-12-11) Which permission mode new agent chats start in: Auto, or what the person picked
//  for each agent (2026-12-27: `aere.agents.usualMode.<agent>`, from the pane's permission menu or Settings ▸ AI Agents ▸ "New
//  chats start in"; before that one choice for all of them, `aere.agents.defaultPermissionMode`, which still counts for an agent
//  without one). Changed per chat with the pane's permission pill. Aere never has its own list of an agent's modes: it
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
            option.choices.first { !$0.value.hasPrefix(AgentModeLook.ownProfile) && test(($0.value + " " + $0.name).lowercased()) }?.value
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

    // MARK: Per agent

    static let usualKeyPrefix = "aere.agents.usualMode."
    static func usualKey(_ kind: AgentPaneAgentKind) -> String { usualKeyPrefix + kind.rawValue }

    /// (2026-12-27) New chats with this agent start in `mode`, one of its own (nil: whatever its own settings say).
    static func setUsual(_ mode: String?, for kind: AgentPaneAgentKind) {
        AereSettings.shared.defaults.set(mode ?? agentDefault.rawValue, forKey: usualKey(kind))
        NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
    }

    /// Its new chats start as its own settings say.
    static func keepsOwn(_ kind: AgentPaneAgentKind) -> Bool {
        (AereSettings.shared.defaults.string(forKey: usualKey(kind)) ?? current.rawValue) == agentDefault.rawValue
    }

    /// The mode new chats with this agent start in: the person's pick for it while it still offers that, else what fits `current`.
    /// Nil: its own. `mustAsk`: the chat wasn't begun by the person at this Mac, so not in a mode that may ask nothing.
    static func usual(for kind: AgentPaneAgentKind, in option: AgentChatConfigOption, mustAsk: Bool = false) -> String? {
        let picked = AereSettings.shared.defaults.string(forKey: usualKey(kind))
        if let picked, let choice = option.choices.first(where: { $0.value == picked }), !mustAsk || mayBePickedFromAfar(choice, usual: nil) {
            return picked
        }
        if let picked, isGone(picked, in: option) { return ask.match(option) }
        // A person whose own config names a profile of theirs, and who picked nothing here: that is their Auto.
        if picked == nil, current == .auto, !mustAsk, option.currentValue.hasPrefix(AgentModeLook.ownProfile) { return nil }
        return picked == agentDefault.rawValue ? nil : current.match(option)
    }

    /// A profile the person picked that isn't there now (Codex lists a project's only in that project): what it held back nobody knows,
    /// so the agent asks.
    private static func isGone(_ mode: String, in option: AgentChatConfigOption) -> Bool {
        mode.hasPrefix(AgentModeLook.ownProfile) && !option.choices.contains { $0.value == mode }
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
        if isGone(last, in: option) { return ask.match(option) }
        guard let choice = option.choices.first(where: { $0.value == last }), !neverAsks((choice.value + " " + choice.name).lowercased()) else { return nil }
        return last == CodexAppServerClient.ownPermissionsID || last.hasPrefix(AgentModeLook.ownProfile) || Self.auto.match(option) == nil || allCases.contains { $0.match(option) == last }
            || mayBePickedFromAfar(choice, usual: nil) ? last : nil
    }

    /// Whether a mode may be picked from a phone: one that is known to ask, or `usual`, which new chats of this agent start in anyway (OpenCode
    /// lists its agents there). One Aere doesn't know may be one that never asks, and so may what the person's own Codex settings say.
    static func mayBePickedFromAfar(_ choice: AgentChatConfigOption.Choice, usual: String?) -> Bool {
        let text = (choice.value + " " + choice.name).lowercased()
        func has(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        guard choice.value != CodexAppServerClient.ownPermissionsID, !choice.value.hasPrefix(AgentModeLook.ownProfile),
              !neverAsks(text), !has(["full", "never", "allow", "dont", "don't", "don\u{2019}t", "danger", "skip", "unrestricted"]) else { return false }
        return choice.value == usual || has(["auto", "accept", "edit", "default", "ask", "manual", "read", "plan"])
    }

    /// An agent's permission setting: the one in the `mode` category.
    static func option(in options: [AgentChatConfigOption]) -> AgentChatConfigOption? {
        options.first { $0.category == "mode" && !$0.isBoolean && !$0.choices.isEmpty }
    }
}
