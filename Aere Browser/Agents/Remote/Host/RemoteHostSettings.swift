//
//  RemoteHostSettings.swift
//  Aere Browser
//
//  (iPhone, 2026-12-29) What Settings ▸ AI Agents says about how agents work, for the phone that shows and changes it
//  (docs/features/iphone-app.md): how each agent's new chats begin, and whether projects may answer each other. Each change is what the person's own press there does.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostSettings {
    static func now() -> RemoteAgentSettings {
        let ready = RemoteHostProjects.agents ?? []
        // One that is signed out offers nothing, but can be given a key.
        let signedOut = AgentPaneAgentKind.allCases.filter { kind in AgentPaneSignInMemory.signedOutInSettings.contains(kind) && !ready.contains { $0.kind == kind.rawValue } }
            .map { RemoteAgent(kind: $0.rawValue, name: AereAgent(kind: $0).displayName, isSignedOut: true) }
        let readyKinds = ready.filter { $0.isSignedOut != true }.compactMap { AgentPaneAgentKind(rawValue: $0.kind) }
        let automaticCoordinator = ProjectModels.automaticCoordinator(readyKinds: readyKinds)?.rawValue
        var resolvedModels: [String: String] = [:]
        var roleEfforts: [String: RemoteOption] = [:]
        for kind in readyKinds {
            guard let modelOption = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel) else { continue }
            for role in ProjectModelRole.allCases {
                let slot = "\(role.rawValue).\(kind.rawValue)"
                guard let modelValue = ProjectModels.effectiveModelValue(for: role, kind),
                      !modelValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      AgentPaneOptionsMemory.isValid(modelValue, for: modelOption) else { continue }
                resolvedModels[slot] = modelValue
                guard let effortOpt = AgentPaneOptionsMemory.effortOption(for: kind, model: modelValue),
                      !effortOpt.choices.isEmpty else { continue }
                let pick = ProjectModels.defaultEffort(role, kind, model: modelValue)
                    .flatMap { AgentPaneOptionsMemory.isValid($0, for: effortOpt) ? $0 : nil } ?? ""
                let choices = [RemoteOption.Choice(value: "", name: "Default")] + effortOpt.choices.map {
                    RemoteOption.Choice(value: $0.value, name: $0.name,
                                        line: $0.description.map { AgentAttentionCaption.singleLine($0, limit: 160) })
                }
                roleEfforts[slot] = RemoteOption(id: slot, name: effortOpt.name, kind: "thought_level",
                                                 value: pick, choices: choices, line: modelValue)
            }
        }
        let defaults = RemoteAgentSettings.ProjectDefaults(
            coordinatorAgent: ProjectModels.defaultAgent(for: .coordinator)?.rawValue,
            threadAgent: ProjectModels.defaultAgent(for: .thread)?.rawValue,
            resolvedCoordinatorAgent: automaticCoordinator,
            models: ProjectModels.allDefaultPicks(),
            efforts: ProjectModels.allDefaultEfforts(),
            resolvedModels: resolvedModels,
            roleEfforts: roleEfforts
        )
        return RemoteAgentSettings(agents: (ready + signedOut).map { agent in
            guard let kind = AgentPaneAgentKind(rawValue: agent.kind) else { return .init(kind: agent.kind, name: agent.name, options: []) }
            return .init(kind: agent.kind, name: agent.name, options: agent.isSignedOut == true ? [] : options(of: kind), keepsOwnMode: AgentPanePermissionDefault.keepsOwn(kind) ? true : nil, keys: RemoteHostKeys.now(of: kind))
        }, answersProjects: ProjectAnswers.isAllowed, projectDefaults: defaults)
    }

    /// As the next chat begun at this Mac starts.
    private static func options(of kind: AgentPaneAgentKind) -> [RemoteOption] {
        RemoteHostOptions.wire(AgentPaneOptionsMemory.predicted(for: kind), of: kind)
    }

    /// Nil: done.
    static func change(_ change: RemoteSettingChange) -> String? {
        switch change {
        case .answersProjects(let on): ProjectAnswers.isAllowed = on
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
        case .defaultAgent(let role, let agent):
            guard let role = ProjectModelRole(rawValue: role) else { return notPossible }
            if let agent {
                guard let kind = AgentPaneAgentKind(rawValue: agent), isReady(agent) else { return notPossible }
                ProjectModels.setDefaultAgent(kind, for: role)
            } else {
                ProjectModels.setDefaultAgent(nil, for: role)
            }
        case .defaultModel(let role, let agent, let value):
            guard let role = ProjectModelRole(rawValue: role),
                  let kind = AgentPaneAgentKind(rawValue: agent) else { return notPossible }
            if let value {
                guard isReady(agent) else { return notPossible }
                guard let modelOption = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel),
                      AgentPaneOptionsMemory.isValid(value, for: modelOption) else {
                    return "\(AereAgent(kind: kind).displayName) doesn\u{2019}t offer that model any more."
                }
                ProjectModels.setDefaultPick(value, for: role, kind)
            } else {
                // Always permit clearing stale saved defaults even if the harness is no longer ready.
                ProjectModels.setDefaultPick(nil, for: role, kind)
            }
        case .defaultEffort(let role, let agent, let model, let value):
            guard let role = ProjectModelRole(rawValue: role),
                  let kind = AgentPaneAgentKind(rawValue: agent) else { return notPossible }
            if let value {
                guard isReady(agent) else { return notPossible }
                guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let modelOption = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel),
                      AgentPaneOptionsMemory.isValid(model, for: modelOption) else {
                    return "\(AereAgent(kind: kind).displayName) doesn\u{2019}t offer that model any more."
                }
                guard let effortOption = AgentPaneOptionsMemory.effortOption(for: kind, model: model),
                      AgentPaneOptionsMemory.isValid(value, for: effortOption) else {
                    return "\(AereAgent(kind: kind).displayName) doesn\u{2019}t offer that effort level for this model."
                }
                ProjectModels.setDefaultEffort(value, for: role, kind, model: model)
            } else {
                // Always permit clearing stale saved effort entries even if the model/harness is no longer offered.
                ProjectModels.setDefaultEffort(nil, for: role, kind, model: model)
            }
        }
        // Before the answer: until then the phone shows it as it wants it to be.
        for connection in RemoteHost.shared.connections {
            connection.saySettings()
            connection.sayOptionsOfNewChats()
        }
        return nil
    }

    private static func isReady(_ agent: String) -> Bool {
        RemoteHostProjects.agents?.contains(where: { $0.kind == agent && $0.isSignedOut != true }) == true
    }

    private static let notPossible = "That can\u{2019}t be set there."
}
