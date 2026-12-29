//
//  RemoteHostSettings.swift
//  Aere Browser
//
//  (iPhone, 2026-12-29) What Settings ▸ AI Agents says about how agents work, for the phone that shows and changes it
//  (docs/features/iphone-app.md): how each agent's new chats begin, whether projects may answer each other, and how many agents work at once.
//  Each change is what the person's own press there does.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostSettings {
    static func now() -> RemoteAgentSettings {
        let slots = AgentRunSlots.shared, ready = RemoteHostProjects.agents ?? []
        // One that is signed out offers nothing, but can be given a key.
        let signedOut = AgentPaneAgentKind.allCases.filter { kind in AgentPaneSignInMemory.signedOutInSettings.contains(kind) && !ready.contains { $0.kind == kind.rawValue } }
            .map { RemoteAgent(kind: $0.rawValue, name: AereAgent(kind: $0).displayName, isSignedOut: true) }
        return RemoteAgentSettings(agents: (ready + signedOut).map { agent in
            guard let kind = AgentPaneAgentKind(rawValue: agent.kind) else { return .init(kind: agent.kind, name: agent.name, options: []) }
            return .init(kind: agent.kind, name: agent.name, options: agent.isSignedOut == true ? [] : options(of: kind), keepsOwnMode: AgentPanePermissionDefault.keepsOwn(kind) ? true : nil, keys: RemoteHostKeys.now(of: kind))
        }, answersProjects: ProjectAnswers.isAllowed, atOnce: slots.chosenLimit, automatic: slots.automaticLimit)
    }

    /// As the next chat begun at this Mac starts.
    private static func options(of kind: AgentPaneAgentKind) -> [RemoteOption] {
        RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: kind), of: kind)
    }

    /// Nil: done.
    static func change(_ change: RemoteSettingChange) -> String? {
        switch change {
        case .answersProjects(let on): ProjectAnswers.isAllowed = on
        case .atOnce(let most):
            guard most.map({ (1...RemoteAgentSettings.mostAtOnce).contains($0) }) ?? true else { return notPossible }
            AgentRunSlots.shared.chosenLimit = most
            // (Settings may be open here.)
            NotificationCenter.default.post(name: AereSettings.didChangeNotification, object: AereSettings.shared)
        case .usual(let agent, let id, let value, let isSure):
            guard let kind = AgentPaneAgentKind(rawValue: agent), RemoteHostProjects.agents?.contains(where: { $0.kind == agent }) == true,
                  let option = options(of: kind).first(where: { $0.id == id }) else { return notPossible }
            guard let value else {
                guard option.kind == "mode" else { return notPossible }
                AgentPanePermissionDefault.setUsual(nil, for: kind)
                break
            }
            guard option.takes(value) else { return "\(AereAgent(kind: kind).displayName) doesn\u{2019}t offer that any more." }
            guard RemotePhoneLimits.mayPick(value, for: option, isSure: isSure == true) else { return RemotePhoneLimits.onlyOnTheMac }
            if option.kind == "mode" { AgentPanePermissionDefault.setUsual(value, for: kind) }
            else { AereSettings.shared.defaults.set(value, forKey: AgentPaneChat.rememberedKey(kind, id)) }
        }
        // Before the answer: until then the phone shows it as it wants it to be.
        for connection in RemoteHost.shared.connections {
            connection.saySettings()
            connection.sayOptionsOfNewChats()
        }
        return nil
    }

    private static let notPossible = "That can\u{2019}t be set there."
}
