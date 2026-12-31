//
//  RemoteSettings.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-29) How the agents on a Mac work, as its Settings say it, for the phone that shows and changes it
//  (docs/features/iphone-app.md). Models and modes are the agents' own.
//

import Foundation

nonisolated public struct RemoteAgentSettings: Codable, Equatable, Sendable {
    /// One agent, as its new chats begin at that Mac.
    public struct Agent: Codable, Equatable, Sendable, Identifiable {
        /// `RemoteAgent.kind`.
        public var kind: String
        public var name: String
        /// Its model, thinking and mode. Empty: it hasn't said there yet what it offers.
        public var options: [RemoteOption]
        /// The mode is left to the agent's own settings.
        public var keepsOwnMode: Bool?
        /// The person's own keys it gets there. Nil: it can't have any, or that Mac doesn't know yet.
        public var keys: RemoteKeys?
        public var id: String { kind }
        public init(kind: String, name: String, options: [RemoteOption], keepsOwnMode: Bool? = nil, keys: RemoteKeys? = nil) {
            self.kind = kind
            self.name = name
            self.options = options
            self.keepsOwnMode = keepsOwnMode
            self.keys = keys
        }
    }
    /// Global default Coordinator / Threads pairing and per-harness role models (`a2` Option A).
    /// Nil: an older Mac from before global project defaults were mirrored.
    public struct ProjectDefaults: Codable, Equatable, Sendable {
        /// `RemoteAgent.kind`. Nil: follows the Mac's default.
        public var coordinatorAgent: String?
        public var threadAgent: String?
        /// Host-resolved automatic Coordinator (`AgentPaneLastAgent` when ready, else first ready agent).
        /// Nil on older Macs that predate this field.
        public var resolvedCoordinatorAgent: String?
        /// Keys are `"<role>.<kind>"` (e.g. `"coordinator.claude"`, `"thread.opencode"`). Absent = Automatic / agent's own.
        public var models: [String: String]
        /// Per-role, per-harness, per-model effort defaults: `["coordinator.codex": ["gpt-6": "high"]]`.
        /// Nil on older Macs that predate per-model effort defaults.
        public var efforts: [String: [String: String]]?
        /// Host-resolved effective model ID for each `"<role>.<kind>"` slot (handles Automatic per-role pairing
        /// and unavailable saved-pick fallback). Nil on older Macs.
        public var resolvedModels: [String: String]?
        /// Host-resolved live effort option for each `"<role>.<kind>"` slot, with `line` set to the exact
        /// resolved model ID. Omitted when unsupported. Nil on older Macs.
        public var roleEfforts: [String: RemoteOption]?

        public init(coordinatorAgent: String? = nil, threadAgent: String? = nil, resolvedCoordinatorAgent: String? = nil,
                    models: [String: String] = [:], efforts: [String: [String: String]]? = nil,
                    resolvedModels: [String: String]? = nil, roleEfforts: [String: RemoteOption]? = nil) {
            self.coordinatorAgent = coordinatorAgent
            self.threadAgent = threadAgent
            self.resolvedCoordinatorAgent = resolvedCoordinatorAgent
            self.models = models
            self.efforts = efforts
            self.resolvedModels = resolvedModels
            self.roleEfforts = roleEfforts
        }

        public func agent(for role: String) -> String? {
            role == "coordinator" ? coordinatorAgent : role == "thread" ? threadAgent : nil
        }

        /// Resolves the effective harness for `role`, inheriting the Coordinator's resolved harness when
        /// Threads is set to "Same as Coordinator" (using the host's resolved automatic Coordinator when available).
        public func resolvedAgent(for role: String, fallback: String?) -> String? {
            let coordinator = coordinatorAgent ?? resolvedCoordinatorAgent ?? fallback
            return role == "thread" ? (threadAgent ?? coordinator) : coordinator
        }

        public func model(for role: String, agent kind: String) -> String? {
            models["\(role).\(kind)"]
        }

        public func effort(for role: String, agent kind: String, model: String) -> String? {
            efforts?["\(role).\(kind)"]?[model]
        }
    }

    public var agents: [Agent]
    /// Projects may answer each other without asking the person.
    public var answersProjects: Bool
    /// Global Coordinator/Threads pairing and per-harness model defaults.
    public var projectDefaults: ProjectDefaults?

    public init(agents: [Agent], answersProjects: Bool, projectDefaults: ProjectDefaults? = nil) {
        self.agents = agents
        self.answersProjects = answersProjects
        self.projectDefaults = projectDefaults
    }

    public func agent(_ kind: String) -> Agent? { agents.first { $0.kind == kind } }

    /// As it is once `change` is made.
    public func with(_ change: RemoteSettingChange) -> RemoteAgentSettings {
        var new = self
        switch change {
        case .answersProjects(let on): new.answersProjects = on
        case .usual(let agent, let id, let value, _):
            guard let at = new.agents.firstIndex(where: { $0.kind == agent }), let index = new.agents[at].options.firstIndex(where: { $0.id == id }) else { break }
            if new.agents[at].options[index].kind == "mode" { new.agents[at].keepsOwnMode = value == nil ? true : nil }
            if let value, new.agents[at].options[index].takes(value) { new.agents[at].options[index].value = value }
        case .defaultAgent(let role, let agent):
            var defaults = new.projectDefaults ?? ProjectDefaults()
            if role == "coordinator" { defaults.coordinatorAgent = agent }
            else if role == "thread" { defaults.threadAgent = agent }
            new.projectDefaults = defaults
        case .defaultModel(let role, let agent, let value):
            var defaults = new.projectDefaults ?? ProjectDefaults()
            let slot = "\(role).\(agent)"
            defaults.models[slot] = value
            if defaults.resolvedModels != nil {
                defaults.resolvedModels?[slot] = value
            }
            // Clear the previous model's live effort option until the host sends the matching snapshot.
            defaults.roleEfforts?[slot] = nil
            new.projectDefaults = defaults
        case .defaultEffort(let role, let agent, let model, let value):
            guard !model.isEmpty else { break }
            var defaults = new.projectDefaults ?? ProjectDefaults()
            let slot = "\(role).\(agent)"
            var all = defaults.efforts ?? [:]
            var byModel = all[slot] ?? [:]
            byModel[model] = value
            all[slot] = byModel.isEmpty ? nil : byModel
            defaults.efforts = all
            if defaults.roleEfforts?[slot]?.line == model {
                defaults.roleEfforts?[slot]?.value = value ?? ""
            }
            new.projectDefaults = defaults
        }
        return new
    }
}

nonisolated public enum RemoteSettingChange: Codable, Equatable, Sendable {
    /// How new chats with `agent` begin: `RemoteOption.id` and one of its choices. `value` nil, only of the mode: as the agent's own settings
    /// say. `isSure`: as `RemoteChatSetup.isSure`.
    case usual(agent: String, option: String, value: String?, isSure: Bool? = nil)
    case answersProjects(Bool)
    /// Global default harness for projects (`role`: "coordinator" | "thread"). Nil resets to the Mac's default.
    case defaultAgent(role: String, agent: String?)
    /// Global default model for a harness role (`role`: "coordinator" | "thread", `value`: nil resets to Automatic).
    case defaultModel(role: String, agent: String, value: String?)
    /// Global default effort for a specific `(role, harness, model)`. `value` nil resets to the model's default.
    case defaultEffort(role: String, agent: String, model: String, value: String?)

    /// Both are about the same thing: the later one counts.
    public func isAbout(_ other: RemoteSettingChange) -> Bool {
        switch (self, other) {
        case (.usual(let agent, let option, _, _), .usual(let otherAgent, let otherOption, _, _)): agent == otherAgent && option == otherOption
        case (.answersProjects, .answersProjects): true
        case (.defaultAgent(let role, _), .defaultAgent(let otherRole, _)): role == otherRole
        case (.defaultModel(let role, let agent, _), .defaultModel(let otherRole, let otherAgent, _)): role == otherRole && agent == otherAgent
        case (.defaultEffort(let role, let agent, let model, _), .defaultEffort(let otherRole, let otherAgent, let otherModel, _)):
            role == otherRole && agent == otherAgent && model == otherModel
        default: false
        }
    }
}

/// The keys an agent there gets from its person. Never one of them itself: only what that Mac's own Settings show of it.
nonisolated public struct RemoteKeys: Codable, Equatable, Sendable {
    /// A service it can use, with a key or an address of the person's.
    public struct Service: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// "sk-ant-\u{2026}4f2a", or the address. Nil: there is none, one can be added.
        public var shown: String?
        /// The last time that Mac tried it, it didn't work: why, in two or three words.
        public var problem: String?
        /// The person's own server: an address, and a key only if it wants one.
        public var isAddress: Bool?
        /// It was connected on that Mac in another way, and is changed there. It can be removed from here.
        public var isOnlyThere: Bool?
        /// The account the agent is signed out of once it has a key: "ChatGPT".
        public var endsSignIn: String?

        public init(id: String, name: String, shown: String? = nil, problem: String? = nil, isAddress: Bool? = nil, isOnlyThere: Bool? = nil, endsSignIn: String? = nil) {
            self.id = id
            self.name = name
            self.shown = shown
            self.problem = problem
            self.isAddress = isAddress
            self.isOnlyThere = isOnlyThere
            self.endsSignIn = endsSignIn
        }
    }
    public var services: [Service]
    /// Whose they are, where there are several profiles there.
    public var profile: String?
    /// The agent is signed in with it: its chats are paid by that key, not by its account. Otherwise it is one service more for the agent.
    public var isSignIn: Bool?

    public init(services: [Service], profile: String? = nil, isSignIn: Bool? = nil) {
        self.services = services
        self.profile = profile
        self.isSignIn = isSignIn
    }

    public var kept: [Service] { services.filter { $0.shown != nil } }
    public var offered: [Service] { services.filter { $0.shown == nil && $0.isOnlyThere != true } }
}

/// `.put` has a key in it: it goes over the line and into that Mac's Keychain, and is written down nowhere else. It says nothing of itself in
/// a log or a test's words.
nonisolated public enum RemoteKeyChange: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// Saved once that Mac tried it. `service`: `RemoteKeys.Service.id`. `address`: only for one that `isAddress`. `isSure`: although it
    /// couldn't be tried (`RemoteKeyAnswer.mayInsist`).
    case put(agent: String, service: String, key: String?, address: String? = nil, isSure: Bool? = nil)
    case remove(agent: String, service: String)

    public var description: String {
        switch self {
        case .put(let agent, let service, _, _, _): "put(\(agent), \(service), hidden)"
        case .remove(let agent, let service): "remove(\(agent), \(service))"
        }
    }
    public var debugDescription: String { description }
}

nonisolated public struct RemoteKeyAnswer: Codable, Equatable, Sendable {
    /// Nil: done.
    public var problem: String?
    /// That Mac couldn't find out whether it works. It is saved all the same if the person wants it.
    public var mayInsist: Bool?

    public init(problem: String? = nil, mayInsist: Bool? = nil) {
        self.problem = problem
        self.mayInsist = mayInsist
    }
}
