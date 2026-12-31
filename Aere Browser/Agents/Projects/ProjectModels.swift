//
//  ProjectModels.swift
//  Aere Browser
//
//  (Project models, owner request 2026-12-22) Which model a project's coordinator and its threads use, set per project in
//  the project's settings ▸ General (`ProjectModelsView`).
//
//    - Automatic (nothing stored): the agent's biggest model coordinates, a smaller one runs the threads, worked out from
//      the agent's own list each time a chat starts (`AgentModelPairing`), so newer models are used as the agent lists
//      them. Only for agents that list one maker's models in order: OpenCode and Copilot list many makers' (and can bill
//      each differently), so with them a project uses what any other chat with that agent uses until the person picks.
//    - Picked: kept per agent, since a project's threads can use any agent. It stays until the person changes it; if the
//      agent stops offering it, Automatic takes over.
//
//  Threads can use any agent, so their setting is an agent and its model together (`threadAgent`): a pick in the Threads menu
//  sets both, and that is what a new thread starts with (the coordinator's, + in the panel, the phone's). Until the person
//  picks, it is the coordinator's agent. What was picked for the other agents counts when a thread is asked for with one.
//
//  When it counts: the coordinator takes a change at once. A thread takes the project's model when it starts or wakes,
//  unless the person picked one in that thread's own box (`AgentPaneChat.pickedModel`). The coordinator's own model chip
//  is this setting too. None of it touches the model remembered for chats outside projects.
//

import AereAgentKit
import Foundation

enum ProjectModelRole: String, CaseIterable {
    case coordinator, thread

    /// Its row's name in the settings.
    var title: String { self == .coordinator ? "Coordinator" : "Threads" }
}

@MainActor
enum ProjectModels {
    /// Posted on the main actor when global AI Agents project defaults change.
    static let defaultsDidChange = Notification.Name("aere.projects.defaultsDidChange")

    /// [project id: ["coordinator.codex": the model's value]]; an agent that isn't there uses AI Agents defaults (or Automatic).
    /// And the threads' agent ("threadAgent": "opencode").
    static let key = "aere.projects.models"
    /// Global per-harness defaults set in Settings ▸ AI Agents (`["coordinator.claude": "opus", "thread.opencode": "opencode-go/deepseek"]`).
    static let defaultModelsKey = "aere.projects.defaultModels"
    /// Global default project pairing set in Settings ▸ AI Agents.
    static let defaultCoordinatorAgentKey = "aere.projects.defaults.coordinatorAgent"
    static let defaultThreadAgentKey = "aere.projects.defaults.threadAgent"

    /// Whether Aere can tell this agent's bigger models from its smaller ones.
    static func hasAutomatic(_ kind: AgentPaneAgentKind) -> Bool {
        switch kind {
        case .claude, .codex, .antigravity: true
        case .copilot, .opencode: false
        }
    }

    private static func slot(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind) -> String { "\(role.rawValue).\(kind.rawValue)" }

    // MARK: Global AI Agents defaults

    private static func defaultAgentKey(for role: ProjectModelRole) -> String {
        role == .coordinator ? defaultCoordinatorAgentKey : defaultThreadAgentKey
    }

    /// Global default harness for `role` set in Settings ▸ AI Agents (nil: follows the usual fallback).
    static func defaultAgent(for role: ProjectModelRole) -> AgentPaneAgentKind? {
        AereSettings.shared.defaults.string(forKey: defaultAgentKey(for: role)).flatMap(AgentPaneAgentKind.init(rawValue:))
    }

    static func setDefaultAgent(_ kind: AgentPaneAgentKind?, for role: ProjectModelRole) {
        guard defaultAgent(for: role) != kind else { return }
        if let kind {
            AereSettings.shared.defaults.set(kind.rawValue, forKey: defaultAgentKey(for: role))
        } else {
            AereSettings.shared.defaults.removeObject(forKey: defaultAgentKey(for: role))
        }
        defaultsChanged()
    }

    /// All global per-harness role model picks (`["coordinator.claude": "opus"]`).
    static func allDefaultPicks() -> [String: String] {
        (AereSettings.shared.defaults.dictionary(forKey: defaultModelsKey) as? [String: String]) ?? [:]
    }

    /// The global AI Agents default model pick for `role` and `kind` (nil: Automatic / agent's own).
    static func defaultPicked(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind) -> String? {
        allDefaultPicks()[slot(role, kind)]
    }

    static func setDefaultPick(_ value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind) {
        guard defaultPicked(role, kind) != value else { return }
        var all = allDefaultPicks()
        all[slot(role, kind)] = value
        if all.isEmpty {
            AereSettings.shared.defaults.removeObject(forKey: defaultModelsKey)
        } else {
            AereSettings.shared.defaults.set(all, forKey: defaultModelsKey)
        }
        defaultsChanged()
    }

    private static func defaultsChanged() {
        NotificationCenter.default.post(name: defaultsDidChange, object: nil)
        ProjectSpaces.changed()
        RemoteHostOptions.broadcastOptions()
    }

    /// Whether this project stores any custom per-project override (models or threadAgent).
    static func hasCustomModels(in project: UUID) -> Bool {
        let all = AereSettings.shared.defaults.dictionary(forKey: key)
        guard let mine = all?[project.uuidString] as? [String: String] else { return false }
        return !mine.isEmpty
    }

    /// Removes all per-project model/agent overrides so the project goes back to using AI Agents defaults.
    static func clearCustomModels(in project: UUID) {
        guard var all = AereSettings.shared.defaults.dictionary(forKey: key), all[project.uuidString] != nil else { return }
        all[project.uuidString] = nil
        AereSettings.shared.defaults.set(all, forKey: key)
        ProjectSpaces.changed()
        if let chat = ProjectSpaces.coordinator(in: project) { chat.takeProjectModel() }
    }

    /// The person's per-project pick (nil: inherits global default / Automatic).
    static func picked(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) -> String? {
        let all = AereSettings.shared.defaults.dictionary(forKey: key)
        return (all?[project.uuidString] as? [String: String])?[slot(role, kind)]
    }

    /// Keeps the person's pick; nil goes back to Automatic.
    static func pick(_ value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) {
        guard picked(role, kind, in: project) != value else { return }
        keep(value, at: slot(role, kind), in: project)
    }

    private static func keep(_ value: String?, at slot: String, in project: UUID) {
        var all = AereSettings.shared.defaults.dictionary(forKey: key) ?? [:]
        var mine = all[project.uuidString] as? [String: String] ?? [:]
        mine[slot] = value
        all[project.uuidString] = mine.isEmpty ? nil : mine
        AereSettings.shared.defaults.set(all, forKey: key)
        ProjectSpaces.changed()
    }

    /// The same, and a coordinator that is there takes it at once; threads when they start or wake. For threads `kind` is
    /// from now on their agent too.
    static func use(_ value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) {
        let before = picked(role, kind, in: project)
        pick(value, for: role, kind, in: project)
        // (Automatic with the coordinator's agent is how it was at first: it follows the coordinator again.)
        if role == .thread { setThreadAgent(value == nil && AereProjects.project(project).flatMap({ agent(of: $0) }) == kind ? nil : kind, in: project) }
        guard role == .coordinator, let chat = ProjectSpaces.coordinator(in: project), chat.choice.kind == kind else { return }
        chat.takeProjectModel { putBack(before, insteadOf: value, for: role, kind, in: project) }
    }

    // MARK: The threads' agent

    /// Beside the models' slots ("thread.codex").
    private static let threadAgentSlot = "threadAgent"

    /// The one the person picked for threads (nil: the coordinator's).
    static func pickedThreadAgent(in project: UUID) -> AgentPaneAgentKind? {
        let all = AereSettings.shared.defaults.dictionary(forKey: key)
        return (all?[project.uuidString] as? [String: String])?[threadAgentSlot].flatMap(AgentPaneAgentKind.init(rawValue:))
    }

    /// Only for an Undo besides `use`.
    static func setThreadAgent(_ kind: AgentPaneAgentKind?, in project: UUID) {
        guard pickedThreadAgent(in: project) != kind else { return }
        keep(kind?.rawValue, at: threadAgentSlot, in: project)
    }

    /// What a new thread starts with unless another agent is asked for. A picked one that isn't set up any more stays:
    /// starting says so, rather than another agent doing the work unasked.
    static func threadAgent(of project: AereProject) -> AgentPaneAgentKind? {
        pickedThreadAgent(in: project.id) ?? defaultAgent(for: .thread) ?? agent(of: project)
    }

    /// The agent `role`'s row is about.
    static func agent(for role: ProjectModelRole, of project: AereProject) -> AgentPaneAgentKind? {
        role == .thread ? threadAgent(of: project) : agent(of: project)
    }

    /// The coordinator's agent.
    static func agent(of project: AereProject) -> AgentPaneAgentKind? {
        ProjectSpaces.coordinator(in: project.id)?.choice.kind ?? project.coordinator ?? defaultAgent(for: .coordinator) ?? AgentPaneLastAgent.load()
            ?? AgentPaneAgentKind.allCases.first { ProjectSpaces.availableKinds?.contains($0) ?? false }
    }

    /// The agent refused `value`: the setting goes back to what it was, unless it was changed again meanwhile.
    static func putBack(_ before: String?, insteadOf value: String?, for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) {
        if picked(role, kind, in: project) == value { pick(before, for: role, kind, in: project) }
    }

    /// What Automatic is now, from the agent's model setting. Nil: this agent has no Automatic, or lists nothing to pick.
    static func automatic(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind, from option: AgentChatConfigOption) -> String? {
        guard hasAutomatic(kind), let pair = AgentModelPairing.automatic(from: option) else { return nil }
        return role == .coordinator ? pair.coordinator : pair.thread
    }

    /// The model a chat of `role` uses: the per-project pick while offered, else the global AI Agents default while
    /// offered, else Automatic. Nil: no say (the chat uses what any chat with this agent does).
    static func model(for role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID, from option: AgentChatConfigOption) -> String? {
        if let pick = picked(role, kind, in: project), AgentPaneOptionsMemory.isValid(pick, for: option) { return pick }
        if let global = defaultPicked(role, kind), AgentPaneOptionsMemory.isValid(global, for: option) { return global }
        return automatic(role, kind, from: option)
    }

    /// The effective default model for `role` and `kind` (global pick if valid, else Automatic).
    static func defaultModel(for role: ProjectModelRole, _ kind: AgentPaneAgentKind, from option: AgentChatConfigOption) -> String? {
        if let global = defaultPicked(role, kind), AgentPaneOptionsMemory.isValid(global, for: option) { return global }
        return automatic(role, kind, from: option)
    }

    static func resetForTests() {
        let defaults = AereSettings.shared.defaults
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: defaultModelsKey)
        defaults.removeObject(forKey: defaultCoordinatorAgentKey)
        defaults.removeObject(forKey: defaultThreadAgentKey)
    }

    // MARK: What the settings show

    /// "Opus 5.6" of "Opus 5.6 (recommended)", as the chat box's model chip shortens it.
    static func name(of value: String, in option: AgentChatConfigOption) -> String {
        let name = option.choices.first { $0.value == value }?.name ?? value
        let short = name.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
        return short.isEmpty ? name : short
    }

    /// The compact summary shown in Project ▸ General (`a2` Option A).
    static func summary(for project: AereProject) -> ProjectModelsView.Summary {
        let isCustom = hasCustomModels(in: project.id)
        let coord = agent(for: .coordinator, of: project).map { AereAgent(kind: $0).displayName }
        let thread = agent(for: .thread, of: project).map { AereAgent(kind: $0).displayName }
        let detail = [coord, thread].compactMap { $0 }.joined(separator: " \u{00B7} ")
        return .init(isCustomized: isCustom, title: isCustom ? "Custom for this project" : "Using AI Agents defaults", detail: detail)
    }

    /// The row for `role`, about `kind` (`agent(for:of:)`).
    static func row(_ role: ProjectModelRole, _ kind: AgentPaneAgentKind, in project: UUID) -> ProjectModelsView.Row {
        let agent = AereAgent(kind: kind).displayName
        let pick = picked(role, kind, in: project)
        let global = defaultPicked(role, kind)
        guard let option = AgentPaneOptionsMemory.last(for: kind).first(where: \.isModel) else {
            // Never started here: the agent hasn't said which models it has.
            let shown = pick ?? global
            return .init(role: role, value: shown ?? (hasAutomatic(kind) ? "Automatic" : "\(agent)’s own"),
                         detail: "\(agent) lists its models once it has started.")
        }
        guard let value = model(for: role, kind, in: project, from: option) else {
            return .init(role: role, value: "\(agent)’s own",
                         detail: pick.map { "\(agent) doesn’t offer \($0) any more." }
                             ?? global.map { "\(agent) doesn’t offer \($0) any more." }
                             ?? "The model your other \(agent) chats use.")
        }
        let detail = if let pick, pick != value {
            "Automatic. \(agent) doesn’t offer \(pick) any more."
        } else if pick != nil {
            "Your pick for \(agent)."
        } else if let global, global == value {
            "AI Agents default for \(agent)."
        } else if role == .coordinator {
            "Automatic: \(agent)’s biggest model."
        } else {
            "Automatic: a smaller \(agent) model."
        }
        return .init(role: role, value: name(of: value, in: option), detail: detail)
    }
}
