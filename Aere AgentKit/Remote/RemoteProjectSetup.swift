//
//  RemoteProjectSetup.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-25) How a project is set up on its Mac, for a phone to see and change (docs/features/iphone-app.md): what the Mac's
//  Context tab has. What brings something new onto that Mac (a plugin, a sign-in, "always allow") stays there; a tool an agent asks for is
//  the exception: its card is on the phone too (docs/features/project-changes.md).
//

import Foundation

nonisolated public struct RemoteProjectSettings: Codable, Equatable, Sendable {
    /// One of the folders its agents work in.
    public struct Folder: Codable, Equatable, Sendable, Identifiable {
        /// The whole path. What it is known by.
        public var path: String
        public var name: String
        /// Where it is, "~/code".
        public var line: String
        /// Each thread has its own copy of it. Nil: it is no git project, and threads always share it.
        public var ownCopy: Bool?
        public var isMissing: Bool?
        public var id: String { path }
        public init(path: String, name: String, line: String, ownCopy: Bool? = nil, isMissing: Bool? = nil) {
            self.path = path
            self.name = name
            self.line = line
            self.ownCopy = ownCopy
            self.isMissing = isMissing
        }
    }

    /// Something only this project's chats load.
    public struct Part: Codable, Equatable, Sendable, Identifiable {
        /// "tool.…", "skill.…", "plugin.…".
        public var id: String
        /// "plugin", "tool" or "skill".
        public var kind: String
        public var name: String
        /// What it is, or why it doesn't work.
        public var line: String
        public var isOn: Bool
        public var isProblem: Bool?
        /// Nil: an Aere from before it said that.
        public var picture: RemoteKitPicture?
        public init(id: String, kind: String, name: String, line: String, isOn: Bool = true, isProblem: Bool? = nil, picture: RemoteKitPicture? = nil) {
            self.picture = picture
            self.id = id
            self.kind = kind
            self.name = name
            self.line = line
            self.isOn = isOn
            self.isProblem = isProblem
        }
    }

    /// Something its agents have for every chat ("From your agents"), once for all that have it.
    public struct AgentItem: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var group: RemoteKitGroup
        public var name: String
        public var picture: RemoteKitPicture
        /// `RemoteAgent.kind` of each that has it.
        public var agents: [String]
        /// Of these, the ones that go without it in this project.
        public var without: [String]
        /// Nil: none of them can leave it out of one project.
        public var isOn: Bool?
        public init(id: String, group: RemoteKitGroup, name: String, picture: RemoteKitPicture, agents: [String], without: [String] = [], isOn: Bool? = true) {
            self.id = id
            self.group = group
            self.name = name
            self.picture = picture
            self.agents = agents
            self.without = without
            self.isOn = isOn
        }
    }

    /// What its threads do without asking.
    public struct Allowed: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// "Edit files".
        public var name: String
        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    /// What its agents may change about it.
    public enum AgentsMay: String, Codable, CaseIterable, Sendable {
        case ask, alone, never
        public var name: String {
            switch self {
            case .ask: "Ask me"
            case .alone: "By themselves"
            case .never: "Never"
            }
        }
    }

    /// Something an agent changed about it.
    public struct AgentChange: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        /// "Parcels, a tool".
        public var title: String
        /// Who, "Claude Code in t3".
        public var by: String
        public var date: Date
        public var isUndone: Bool
        public init(id: UUID, title: String, by: String, date: Date, isUndone: Bool) {
            self.id = id
            self.title = title
            self.by = by
            self.date = date
            self.isUndone = isUndone
        }
    }

    /// "": none.
    public var instructions: String
    /// The longest they can be.
    public var most: Int
    /// The model its coordinator uses, and the one its threads start with, for each agent there. The value "" is what it uses by itself.
    public var models: [RemoteOption]
    /// Nil: an Aere from before `RemoteProjects.setsUpProjects`. So for the next two.
    public var folders: [Folder]?
    public var parts: [Part]?
    public var allowed: [Allowed]?
    /// An `AgentsMay`. Nil: an Aere from before agents could. So for the next.
    public var agentsMay: String?
    /// The newest first.
    public var changes: [AgentChange]?
    /// Nil: an Aere from before it said them.
    public var agentItems: [AgentItem]?
    /// True when this project has custom per-project model overrides; false when inheriting AI Agents defaults.
    /// Nil: an older Mac from before global project defaults were mirrored.
    public var usesCustomModels: Bool?
    /// Live effort options for the currently selected model of each `models` entry (`["coordinator.codex": RemoteOption]`).
    /// Omitted for any model whose harness does not advertise effort choices.
    public var modelEfforts: [String: RemoteOption]?
    /// Some of its agents are still being asked, so there may be more.
    public var isReadingAgentItems: Bool?
    public init(instructions: String = "", most: Int, models: [RemoteOption] = [], folders: [Folder]? = nil, parts: [Part]? = nil, allowed: [Allowed]? = nil, agentItems: [AgentItem]? = nil, usesCustomModels: Bool? = nil, modelEfforts: [String: RemoteOption]? = nil) {
        self.agentItems = agentItems
        self.usesCustomModels = usesCustomModels
        self.modelEfforts = modelEfforts
        self.instructions = instructions
        self.most = most
        self.models = models
        self.folders = folders
        self.parts = parts
        self.allowed = allowed
    }
}

/// What the person does with one of a project's folders. The folder itself is never touched.
nonisolated public enum RemoteFolderChange: Codable, Equatable, Sendable {
    /// One that a phone is shown (`RemoteFolderLook.isOffered`).
    case add
    case remove
    /// Each thread has its own copy of it, or all share it.
    case ownCopy(Bool)
}

nonisolated public enum RemotePartChange: Codable, Equatable, Sendable {
    case turn(on: Bool)
    case remove
}
