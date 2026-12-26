//
//  RemoteNotes.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-25) What the agents on a Mac remember, across chats outside projects and in each project, for the phone to read and change
//  (docs/features/earlier-chat-and-memory.md). The notes stay on that Mac; the phone keeps none.
//

import Foundation

/// All of them, without their text.
nonisolated public struct RemoteNotes: Codable, Equatable, Sendable {
    /// One profile's.
    public struct Group: Codable, Equatable, Sendable, Identifiable {
        /// The profile's id, or the project's.
        public var id: UUID
        /// Nil: that Mac has only one profile.
        public var name: String?
        /// The one changed last first.
        public var notes: [RemoteNote]
        public init(id: UUID, name: String? = nil, notes: [RemoteNote]) {
            self.id = id
            self.name = name
            self.notes = notes
        }
    }

    /// Chats there are offered them ("Remember across chats").
    public var isOn: Bool
    /// The profile whose chats a phone starts comes first.
    public var groups: [Group]
    /// Each open project's own. Its chats always have them. Nil: an Aere that doesn't say them to a phone yet.
    public var projects: [Group]?
    public init(isOn: Bool, groups: [Group], projects: [Group]? = nil) {
        self.isOn = isOn
        self.groups = groups
        self.projects = projects
    }

    /// Outside projects.
    public var count: Int { groups.reduce(0) { $0 + $1.notes.count } }
}

nonisolated public struct RemoteNote: Codable, Equatable, Sendable, Identifiable {
    /// Its name in the profile's memory, "writing-style.md".
    public var file: String
    public var name: String
    /// The one line that says what it is about.
    public var line: String
    /// "Saved by Codex", "Changed outside Aere".
    public var by: String
    /// Nil: it was changed outside Aere, or nothing is known.
    public var changed: Date?
    /// The person's own rule: agents don't change it.
    public var isRule: Bool?
    public var id: String { file }
    public init(file: String, name: String, line: String, by: String, changed: Date? = nil, isRule: Bool? = nil) {
        self.isRule = isRule
        self.file = file
        self.name = name
        self.line = line
        self.by = by
        self.changed = changed
    }
}

/// What the person does with them from a phone.
nonisolated public enum RemoteNoteChange: Codable, Equatable, Sendable {
    /// `file` nil: a new one. One that was deleted there meanwhile is made again, so that nothing written is lost.
    /// `was`: its text as the phone read it. When it isn't that any more it is not saved, and the person asked. Nil: whatever is there.
    case save(owner: UUID, file: String?, name: String, text: String, was: String? = nil)
    case delete(owner: UUID, file: String)
    /// The one that was just deleted, as it was.
    case putBack(owner: UUID, file: String)
    /// Whether chats there remember.
    case remember(Bool)

    /// Why one with `was` isn't saved. The phone knows it by these words: never change them.
    public static let changedMeanwhile = "It was changed meanwhile."
}
