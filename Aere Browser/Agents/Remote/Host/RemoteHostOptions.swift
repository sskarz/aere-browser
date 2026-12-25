//
//  RemoteHostOptions.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) Model, mode and thinking of a chat, for the phone that picks them (docs/features/iphone-app.md). The lists are the
//  agent's own: for a new chat the one it sent last (`AgentPaneOptionsMemory`), for one that is there what its chips show here.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostOptions {
    static func wire(_ options: [AgentChatConfigOption]) -> [RemoteOption] {
        let permission = AgentPanePermissionDefault.option(in: options)?.id
        return options.filter { $0.isBoolean || !$0.choices.isEmpty }.map { option in
            var choices = option.choices.prefix(RemoteOption.maxChoices).map { choice in
                // The modes a reopened chat isn't put back in either.
                let onlyHere = option.id == permission && AgentPanePermissionDefault.reopened(choice.value, in: option) == nil
                return RemoteOption.Choice(value: choice.value, name: choice.name, line: choice.description.map { AgentAttentionCaption.singleLine($0, limit: 160) }, group: choice.group,
                                           onlyThere: onlyHere ? true : nil)
            }
            // What it is on is never the one that was left out.
            if !option.isBoolean, !choices.contains(where: { $0.value == option.currentValue }) {
                choices.insert(RemoteOption.Choice(value: option.currentValue, name: option.currentName), at: 0)
            }
            return RemoteOption(id: option.id, name: option.name, kind: option.isModel ? "model" : option.category, value: option.currentValue, choices: choices,
                                isSwitch: option.isBoolean ? true : nil)
        }
    }

    /// As picked in the chat's own chips. Answered once the agent has taken it, so that a message sent right after it goes with it.
    static func pick(_ value: String, for id: String, in chat: AgentPaneChat, isPhone: Bool) async -> String? {
        guard let option = wire(chat.shownOptions).first(where: { $0.id == id }), option.takes(value) else { return "This chat doesn\u{2019}t offer that any more." }
        guard !isPhone || RemotePhoneLimits.mayPick(value, for: option) else { return RemotePhoneLimits.onlyOnTheMac }
        let end = Date().addingTimeInterval(15)
        func now() -> String? { chat.shownOptions.first { $0.id == id }?.currentValue }
        // One change at a time.
        while chat.changingOption != nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        guard now() != value else { return nil }
        chat.setOption(id, value: value)
        while chat.changingOption != nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        RemoteHost.shared.connections.filter { $0.watches(chat.projectKey) }.forEach { $0.sayOptions(of: chat.projectKey) }
        // The next chat with this agent may start with it too.
        RemoteHost.shared.projectsChanged()
        return now() == value ? nil : "\(option.name) couldn\u{2019}t be changed right now."
    }
}
