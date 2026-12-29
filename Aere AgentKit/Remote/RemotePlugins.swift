//
//  RemotePlugins.swift
//  AereAgentKit
//
//  (Plugins & Skills, 2026-12-29) What each agent on a Mac has for all of its chats, for the phone: the list of Settings ▸ Plugins & Skills
//  there (docs/features/agent-plugins.md). A phone switches, updates and removes. What brings something new onto that Mac stays there.
//

import Foundation

/// One agent's.
nonisolated public struct RemotePlugins: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var group: RemoteKitGroup
        public var name: String
        /// What it is, or why it doesn't work.
        public var line: String
        public var picture: RemoteKitPicture
        /// Nil: the agent has no switch for it.
        public var isOn: Bool?
        public var isProblem: Bool?
        /// Something is being done with it there.
        public var isBusy: Bool?
        /// The newer version there is.
        public var newer: String?
        /// Done at that Mac.
        public var needsSignIn: Bool?
        /// Nil: it can't be taken away.
        public var removal: Removal?
        public init(id: String, group: RemoteKitGroup, name: String, line: String = "", picture: RemoteKitPicture, isOn: Bool? = nil, isProblem: Bool? = nil, isBusy: Bool? = nil,
                    newer: String? = nil, needsSignIn: Bool? = nil, removal: Removal? = nil) {
            self.id = id
            self.group = group
            self.name = name
            self.line = line
            self.picture = picture
            self.isOn = isOn
            self.isProblem = isProblem
            self.isBusy = isBusy
            self.newer = newer
            self.needsSignIn = needsSignIn
            self.removal = removal
        }
    }

    public struct Removal: Codable, Equatable, Sendable {
        /// Its files go to that Mac's Trash. Else it is only gone from the agent's settings.
        public var isToTrash: Bool
        /// Other agents that have the same one, by name: they lose it too.
        public var others: [String]
        public init(isToTrash: Bool = false, others: [String] = []) {
            self.isToTrash = isToTrash
            self.others = others
        }
    }

    /// `RemoteAgent.kind`.
    public var agent: String
    /// It is being read for the first time.
    public var isLoading: Bool?
    /// Why there is nothing to show.
    public var problem: String?
    public var items: [Item]
    public init(agent: String, isLoading: Bool? = nil, problem: String? = nil, items: [Item] = []) {
        self.agent = agent
        self.isLoading = isLoading
        self.problem = problem
        self.items = items
    }
}

/// The heading something stands under. One this version doesn't know is among the plugins.
nonisolated public enum RemoteKitGroup: String, Codable, Sendable, CaseIterable {
    case plugin, skill, helper
    public init(from decoder: any Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .plugin }
}

/// What stands before a name.
nonisolated public struct RemoteKitPicture: Codable, Equatable, Sendable {
    public enum Drawing: String, Codable, Sendable, CaseIterable {
        /// The first letter of its name.
        case letter
        case plug, skill, command, helper
        public init(from decoder: any Decoder) throws { self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .letter }
    }
    /// `RemoteEvent.kitPicture` has it, before or after. Nil: there is none.
    public var key: String?
    /// Without one, and until it is there.
    public var drawing: Drawing
    public init(_ drawing: Drawing, key: String? = nil) {
        self.drawing = drawing
        self.key = key
    }
}

/// What the person does with one of them from a phone.
nonisolated public enum RemotePluginChange: Codable, Equatable, Sendable {
    case turn(on: Bool)
    /// To `RemotePlugins.Item.newer`. `knows`: what the person was told that the new version runs, as that Mac said it (`asks`).
    case update(to: String, knows: String? = nil)
    case remove

    /// How that Mac answers an update that the person has to be asked about first: this, and what the new version does by itself that the one
    /// that is there doesn't. The phone knows it by these words: never change them.
    static let asking = "The new version does more by itself.\n"
    public static func asks(_ what: String) -> String { asking + what }
    /// Nil: `problem` is something else.
    public static func asked(in problem: String?) -> String? {
        guard let problem, problem.hasPrefix(asking) else { return nil }
        return String(problem.dropFirst(asking.count))
    }
}
