//
//  AgentPaneOptionsMemory.swift
//  Aere Browser
//
//  (Instant agent switch, owner request 2026-12-16) Switching agents in the chat box used to leave the model, permission
//  and thinking chips empty ("Default model", nothing else) for the second or two the agent takes to start and list its
//  settings, then they popped in. Aere still never has its own list of an agent's models or modes: it keeps the list the
//  agent itself sent last time (per agent, in Aere's settings) and shows it straight away, with the person's remembered
//  picks and Settings' permission default already applied, exactly as the chat will look once the agent answers. The
//  agent's live list replaces it the moment it arrives. An agent never seen before still starts with "Default model".
//

import AereAgentKit
import Foundation

enum AgentPaneOptionsMemory {
    /// Posted on the main actor when an agent's cached options list changes or is cleared.
    static let didChange = Notification.Name("aere.agentPane.optionsMemory.didChange")

    static func key(_ kind: AgentPaneAgentKind) -> String { "aere.agentPane.lastOptions.\(kind.rawValue)" }

    /// A bound on what is kept per agent (an agent listing hundreds of models still fits; anything past it isn't kept).
    static let maxBytes = 64 * 1024

    private struct Stored: Codable {
        struct Choice: Codable { var value: String; var name: String; var description: String?; var group: String? }
        var id: String
        var name: String
        var category: String?
        var description: String?
        var currentValue: String
        var choices: [Choice]
        var isBoolean: Bool
    }

    /// Keeps `options` as the list `kind` last sent (nothing for an empty list). `asDefaults`: its current values are the
    /// agent's own defaults (a fresh session's first list); otherwise (a chat's picks, a reopened session) the values
    /// kept earlier stay, so one chat's mode or model never shows as the next chat's. Such a list can leave out the modes at
    /// first (they stay as they were), and a mode that never asks is never taken for the agent's default.
    static func remember(_ options: [AgentChatConfigOption], for kind: AgentPaneAgentKind, asDefaults: Bool = true) {
        guard !options.isEmpty else { return }
        let paid = options.first(where: \.isModel)?.choices.compactMap { choice in choice.pay.map { (choice.value, $0) } } ?? []
        // (Codex says it with its list, or it isn't known.)
        if !paid.isEmpty || !saysPayLater(kind) { pays[kind] = Dictionary(paid, uniquingKeysWith: { first, _ in first }) }
        _ = followsSignIns
        var options = options
        if !asDefaults {
            let before = last(for: kind), mode = AgentPanePermissionDefault.option(in: options)
            let earlier = Dictionary(before.map { ($0.id, $0.currentValue) }, uniquingKeysWith: { first, _ in first })
            options = options.map { option in
                var kept = option
                if let value = earlier[option.id], isValid(value, for: option) {
                    kept.currentValue = value
                } else if option.id == mode?.id, AgentPanePermissionDefault.reopened(option.currentValue, in: option) == nil {
                    kept.currentValue = AgentPanePermissionDefault.ask.match(option) ?? option.currentValue
                }
                return kept
            }
            if mode == nil, let known = AgentPanePermissionDefault.option(in: before) { options.append(known) }
        }
        let stored = options.map { option in
            Stored(id: option.id, name: option.name, category: option.category, description: option.description,
                   currentValue: option.currentValue,
                   choices: option.choices.map { .init(value: $0.value, name: $0.name, description: $0.description, group: $0.group) },
                   isBoolean: option.isBoolean)
        }
        guard let data = try? JSONEncoder().encode(stored), data.count <= maxBytes else { return }
        let defaults = AereSettings.shared.defaults
        if defaults.data(forKey: key(kind)) != data {
            defaults.set(data, forKey: key(kind))
            read[kind] = (data, options)
            NotificationCenter.default.post(name: didChange, object: kind.rawValue)
        }
    }

    /// What paid for each model when a chat last heard it. Kept only while Aere runs: whose turn it is to pay may change meanwhile.
    private static var pays: [AgentPaneAgentKind: [String: AgentPay]] = [:]

    /// Who says it a moment after the list.
    static func saysPayLater(_ kind: AgentPaneAgentKind) -> Bool { [.claude, .opencode].contains(kind) }

    /// It doesn't hold any more, and nobody knows yet what does.
    static func forgetPay(of kind: AgentPaneAgentKind) { pays[kind] = nil }

    /// Clears both the pay tags and the cached option/model list for `kind` so the next probe fetches live models
    /// (for example after signing in to or out of OpenCode Go).
    static func forget(of kind: AgentPaneAgentKind) {
        forgetPay(of: kind)
        read[kind] = nil
        let defaults = AereSettings.shared.defaults
        let hadData = defaults.data(forKey: key(kind)) != nil
        defaults.removeObject(forKey: key(kind))
        if hadData { NotificationCenter.default.post(name: didChange, object: kind.rawValue) }
    }

    /// Ensures the sign-in change observer is registered before the first `remember` call in a launch.
    static func startFollowingSignIns() { _ = followsSignIns }

    private static let followsSignIns: Void = {
        NotificationCenter.default.addObserver(forName: OpenCodePayLook.signInsDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                forget(of: .opencode)
                RemoteHostOptions.resetRetries(for: .opencode)
                RemoteHostOptions.broadcastOptions()
            }
        }
    }()

    /// `options` with that, until the agent has said it this time: the tag went and came back.
    static func paying(_ options: [AgentChatConfigOption], for kind: AgentPaneAgentKind) -> [AgentChatConfigOption] {
        guard let known = pays[kind], let at = options.firstIndex(where: \.isModel), !options[at].choices.contains(where: { $0.pay != nil }),
              !AgentPaneSignInMemory.signedOutInSettings.contains(kind) else { return options }
        var options = options
        for index in options[at].choices.indices { options[at].choices[index].pay = known[options[at].choices[index].value] }
        return options
    }

    /// Forgets every agent's list (tests).
    static func clear() {
        pays = [:]
        read = [:]
        for kind in AgentPaneAgentKind.allCases { AereSettings.shared.defaults.removeObject(forKey: key(kind)) }
    }

    /// The list `kind` last sent, as it was sent.
    static func last(for kind: AgentPaneAgentKind) -> [AgentChatConfigOption] {
        _ = followsSignIns
        guard let data = AereSettings.shared.defaults.data(forKey: key(kind)), data.count <= maxBytes else { return [] }
        if let read = read[kind], read.data == data { return read.options }
        guard let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        let options = stored.map { s in
            AgentChatConfigOption(id: s.id, name: s.name, category: s.category, description: s.description,
                                  currentValue: s.currentValue,
                                  choices: s.choices.map { .init(value: $0.value, name: $0.name, description: $0.description, group: $0.group) },
                                  isBoolean: s.isBoolean)
        }
        read[kind] = (data, options)
        return options
    }
    /// As last read: a connected phone hears of these with every change of a chat.
    private static var read: [AgentPaneAgentKind: (data: Data, options: [AgentChatConfigOption])] = [:]

    /// What a new chat with `kind` will show once the agent answers: its last list with the remembered picks (model,
    /// thinking…) and the permission mode new chats start in, then `picks` (made in this box before the agent answered).
    static func predicted(for kind: AgentPaneAgentKind, picks: [String: String] = [:], mustAsk: Bool = false) -> [AgentChatConfigOption] {
        var list = last(for: kind)
        guard !list.isEmpty else { return [] }
        let wanted = startingPicks(for: kind, in: list, mustAsk: mustAsk).merging(picks) { _, pick in pick }
        list = applying(wanted, to: list)
        return paying(list, for: kind)
    }

    /// The picks a new chat applies to the agent's first list: remembered model/thinking picks the agent still offers,
    /// and the mode this agent's new chats start in (as `AgentPaneChat` applies them).
    /// `mustAsk`: as in `AgentPanePermissionDefault.usual`.
    static func startingPicks(for kind: AgentPaneAgentKind, in options: [AgentChatConfigOption], mustAsk: Bool = false) -> [String: String] {
        let permission = AgentPanePermissionDefault.option(in: options)
        var wanted: [String: String] = [:]
        for option in options where option.id != permission?.id {
            guard let value = AereSettings.shared.defaults.string(forKey: AgentPaneChat.rememberedKey(kind, option.id)),
                  value != option.currentValue, isValid(value, for: option) else { continue }
            wanted[option.id] = value
        }
        if let permission, let value = AgentPanePermissionDefault.usual(for: kind, in: permission, mustAsk: mustAsk), value != permission.currentValue {
            wanted[permission.id] = value
        }
        return wanted
    }

    static func isValid(_ value: String, for option: AgentChatConfigOption) -> Bool {
        option.isBoolean ? (value == "true" || value == "false") : option.choices.contains { $0.value == value }
    }

    /// `options` with `values` as their current values (where the option takes them).
    static func applying(_ values: [String: String], to options: [AgentChatConfigOption]) -> [AgentChatConfigOption] {
        guard !values.isEmpty else { return options }
        return options.map { option in
            guard let value = values[option.id], isValid(value, for: option) else { return option }
            var changed = option
            changed.currentValue = value
            return changed
        }
    }
}
