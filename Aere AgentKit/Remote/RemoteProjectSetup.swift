//
//  RemoteProjectSetup.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-25) How a project is set up on its Mac, for a phone to see and change (docs/features/iphone-app.md): what the Mac's
//  Context tab has. What brings something new onto that Mac (a tool, a plugin, a sign-in, "always allow") stays there.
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
        public init(id: String, kind: String, name: String, line: String, isOn: Bool = true, isProblem: Bool? = nil) {
            self.id = id
            self.kind = kind
            self.name = name
            self.line = line
            self.isOn = isOn
            self.isProblem = isProblem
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
    public init(instructions: String = "", most: Int, models: [RemoteOption] = [], folders: [Folder]? = nil, parts: [Part]? = nil, allowed: [Allowed]? = nil) {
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
