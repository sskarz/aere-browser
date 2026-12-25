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
    static func wire(_ options: [AgentChatConfigOption], of kind: AgentPaneAgentKind) -> [RemoteOption] {
        let permission = AgentPanePermissionDefault.option(in: options)?.id
        let usual = AgentPanePermissionDefault.option(in: AgentPaneOptionsMemory.predicted(for: kind))?.currentValue
        return options.compactMap { option in
            guard !option.isBoolean, !option.choices.isEmpty else { return nil }
            let kind = option.isModel ? "model" : option.id == permission ? "mode" : option.category
            guard let kind, ["model", "mode", "thought_level"].contains(kind), kind != "mode" || option.id == permission else { return nil }
            var choices = option.choices.prefix(RemoteOption.maxChoices).map { choice in
                RemoteOption.Choice(value: choice.value, name: choice.name, line: choice.description.map { AgentAttentionCaption.singleLine($0, limit: 160) }, group: choice.group,
                                    onlyThere: kind != "mode" || AgentPanePermissionDefault.mayBePickedFromAfar(choice, usual: usual) ? nil : true)
            }
            // What it is on is never the one that was left out.
            if !choices.contains(where: { $0.value == option.currentValue }) {
                choices.insert(RemoteOption.Choice(value: option.currentValue, name: option.currentName, onlyThere: kind == "mode" ? true : nil), at: 0)
            }
            return RemoteOption(id: option.id, name: option.name, kind: kind, value: option.currentValue, choices: choices)
        }
    }

    /// Why a new chat can't be set up like that. What it offers may have changed since the phone heard it: without a model that is gone it only
    /// answers differently, but without the mode the person picked it could do more than they meant.
    static func problem(with picks: [String: String], in offered: [RemoteOption], agent: String) -> String? {
        for option in offered { if let value = picks[option.id], option.takes(value), !RemotePhoneLimits.mayPick(value, for: option) { return RemotePhoneLimits.onlyOnTheMac } }
        let isModeGone = if let mode = offered.first(where: { $0.kind == "mode" }) { picks[mode.id].map { !mode.takes($0) } ?? false }
            else { picks.keys.contains { id in !offered.contains { $0.id == id } } }
        return isModeGone ? "\(agent) doesn\u{2019}t offer that mode any more. Pick again in a new chat." : nil
    }

    // MARK: An agent nobody opened here yet

    /// Being asked what they offer.
    private(set) static var asking: Set<AgentPaneAgentKind> = []
    private static var asked: [AgentPaneAgentKind: Date] = [:]
    /// (Tests) Off there, so that no agent starts that the test didn't start.
    static var asksInTests = false

    /// Aere knows what an agent offers from its last chat here. One that never had a chat on this Mac left the phone with nothing to pick, so it
    /// is started once for its list, one after the other, and closed again with nothing said.
    static func askAgents() async {
        guard asksInTests || !AereBuildIdentity.isTestProcess else { return }
        let new = RemoteHostProjects.ready.filter { choice in
            AgentPaneOptionsMemory.last(for: choice.kind).isEmpty && !asking.contains(choice.kind) && (asked[choice.kind].map { Date().timeIntervalSince($0) > 600 } ?? true)
        }
        guard !new.isEmpty else { return }
        asking.formUnion(new.map(\.kind))
        RemoteHost.shared.projectsChanged()
        for choice in new {
            // Nobody waits for it any more: the next time a phone comes.
            if RemoteHost.shared.connections.contains(where: \.isPhone) {
                asked[choice.kind] = Date()
                await ask(choice)
            }
            asking.remove(choice.kind)
            RemoteHost.shared.projectsChanged()
        }
        // One that turned out to be signed out isn't offered any more.
        await RemoteHostProjects.lookForAgents()
    }

    private static func ask(_ choice: AgentPaneAgentChoice) async {
        guard let browser = RemoteHostActions.pane(for: nil, opensWindow: false)?.browser else { return }
        // In no window's list: nobody here sees it.
        let chat = AgentPaneChat(choice: choice, model: choice.models.first)
        chat.homeWindow = browser
        chat.profileID = browser.currentSpace.profileID
        chat.isOnlyRead = true
        Task { await chat.start() }
        var end = Date().addingTimeInterval(60)
        while [.idle, .starting].contains(chat.phase), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        // The list comes right behind, if it has one.
        end = Date().addingTimeInterval(5)
        while chat.phase == .ready, AgentPaneOptionsMemory.last(for: choice.kind).isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        chat.close()
    }

    static func resetForTests() {
        asking = []
        asked = [:]
        asksInTests = false
    }

    static func setUp(_ chat: AgentPaneChat, with picks: [String: String], from offered: [RemoteOption]) {
        for option in offered { if let value = picks[option.id], option.takes(value) { set(value, for: option, in: chat) } }
    }

    private static func set(_ value: String, for option: RemoteOption, in chat: AgentPaneChat) {
        chat.setOption(option.id, value: value)
        if option.kind == "mode" { chat.mustStart(in: value) }
    }

    /// As picked in the chat's own chips. Answered once the agent has taken it, so that a message sent right after it goes with it.
    static func pick(_ value: String, for id: String, in chat: AgentPaneChat) async -> String? {
        guard let option = wire(chat.shownOptions, of: chat.choice.kind).first(where: { $0.id == id }), option.takes(value) else { return "This chat doesn\u{2019}t offer that any more." }
        guard RemotePhoneLimits.mayPick(value, for: option) else { return RemotePhoneLimits.onlyOnTheMac }
        // As long as an agent may take for it.
        let end = Date().addingTimeInterval(35)
        func isSet() -> Bool { chat.shownOptions.first { $0.id == id }?.currentValue == value }
        // One change at a time.
        while chat.changingOption != nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        if !isSet() { set(value, for: option, in: chat) }
        while chat.changingOption != nil, Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        RemoteHost.shared.connections.filter { $0.watches(chat.projectKey) }.forEach { $0.sayOptions(of: chat.projectKey) }
        // The next chat with this agent may start with it too.
        RemoteHost.shared.projectsChanged()
        return isSet() ? nil : "\(option.name) couldn\u{2019}t be changed right now."
    }
}
