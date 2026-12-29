//
//  RemoteSettings.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-29) How the agents on a Mac work, as its Settings say it, for the phone that shows and changes it
//  (docs/features/iphone-app.md). Models and modes are the agents' own.
//

import Foundation

nonisolated public struct RemoteSettings: Codable, Equatable, Sendable {
    /// One agent, as its new chats begin at that Mac.
    public struct Agent: Codable, Equatable, Sendable, Identifiable {
        /// `RemoteAgent.kind`.
        public var kind: String
        public var name: String
        /// Its model, thinking and mode. Empty: it hasn't said there yet what it offers.
        public var options: [RemoteOption]
        /// The mode is left to the agent's own settings.
        public var keepsOwnMode: Bool?
        public var id: String { kind }
        public init(kind: String, name: String, options: [RemoteOption], keepsOwnMode: Bool? = nil) {
            self.kind = kind
            self.name = name
            self.options = options
            self.keepsOwnMode = keepsOwnMode
        }
    }
    public var agents: [Agent]
    /// Projects may answer each other without asking the person.
    public var answersProjects: Bool
    /// How many agents work there at once. Nil: as many as the Mac has memory for (`automatic`).
    public var atOnce: Int?
    public var automatic: Int
    public static let mostAtOnce = 8
    public var limit: Int { atOnce ?? automatic }

    public init(agents: [Agent], answersProjects: Bool, atOnce: Int?, automatic: Int) {
        self.agents = agents
        self.answersProjects = answersProjects
        self.atOnce = atOnce
        self.automatic = automatic
    }

    public func agent(_ kind: String) -> Agent? { agents.first { $0.kind == kind } }

    /// As it is once `change` is made.
    public func with(_ change: RemoteSettingChange) -> RemoteSettings {
        var new = self
        switch change {
        case .answersProjects(let on): new.answersProjects = on
        case .atOnce(let most): new.atOnce = most
        case .usual(let agent, let id, let value, _):
            guard let at = new.agents.firstIndex(where: { $0.kind == agent }), let index = new.agents[at].options.firstIndex(where: { $0.id == id }) else { break }
            if new.agents[at].options[index].kind == "mode" { new.agents[at].keepsOwnMode = value == nil ? true : nil }
            if let value, new.agents[at].options[index].takes(value) { new.agents[at].options[index].value = value }
        }
        return new
    }
}

nonisolated public enum RemoteSettingChange: Codable, Equatable, Sendable {
    /// How new chats with `agent` begin: `RemoteOption.id` and one of its choices. `value` nil, only of the mode: as the agent's own settings
    /// say. `isSure`: as `RemoteChatSetup.isSure`.
    case usual(agent: String, option: String, value: String?, isSure: Bool? = nil)
    case answersProjects(Bool)
    /// Nil: automatic.
    case atOnce(Int?)

    /// Both are about the same thing: the later one counts.
    public func isAbout(_ other: RemoteSettingChange) -> Bool {
        switch (self, other) {
        case (.usual(let agent, let option, _, _), .usual(let otherAgent, let otherOption, _, _)): agent == otherAgent && option == otherOption
        case (.answersProjects, .answersProjects), (.atOnce, .atOnce): true
        default: false
        }
    }
}
