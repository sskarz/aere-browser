//
//  RemoteUpdates.swift
//  Aere AgentKit
//
//  (Update from the phone, 2026-12-26) What a phone sees and may do about a newer Aere on a Mac. The Mac finds, downloads and checks it
//  (Sparkle); a phone only says when the one it was shown goes in. It never names an address or a file.
//

import Foundation

/// Said to a phone by a Mac whose Aere updates itself, and again whenever it changed. An older one never says it.
nonisolated public struct RemoteUpdate: Codable, Equatable, Sendable {
    public struct Version: Codable, Equatable, Sendable {
        /// "Beta 54". Nil: only its number is known.
        public var name: String?
        /// Every build has another one, unlike the version.
        public var build: String

        public init(name: String?, build: String) {
            self.name = name
            self.build = build
        }
    }

    public struct Chat: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var title: String
        public var agent: String

        public init(id: UUID, title: String, agent: String) {
            self.id = id
            self.title = title
            self.agent = agent
        }
    }

    /// What else a restart would end.
    public enum Other: String, CaseIterable, Sendable {
        case page, draft, download, window, sound, guest
        /// Something has to be closed at the Mac first.
        case sheet
        /// Somebody uses the Mac. Only an update that waits minds.
        case person
    }

    /// One of its coding agents: the person's own program, which has a newer version, or was just updated from a phone.
    public struct Agent: Codable, Equatable, Identifiable, Sendable {
        /// `RemoteAgent.kind`.
        public var id: String
        public var name: String
        public var version: String
        /// Nil: it was updated, or nothing more can be done from here.
        public var newer: String?
        public var isUpdating: Bool?
        public var problem: String?

        public init(id: String, name: String, version: String, newer: String? = nil, isUpdating: Bool? = nil, problem: String? = nil) {
            self.id = id
            self.name = name
            self.version = version
            self.newer = newer
            self.isUpdating = isUpdating
            self.problem = problem
        }
    }

    public var running: Version
    /// The newer one. Nil: none, as far as that Mac knows.
    public var offer: Version?
    /// It is going in: 0 to 1.
    public var progress: Double?
    /// A phone asked for it, for when nothing is in the way any more.
    public var waits: Bool?
    /// The agents at work, and those that wait for an answer.
    public var working: [Chat]?
    public var asking: [Chat]?
    /// `Other`, in words, so that a phone from before a new one still knows that there is something.
    public var others: [String]?
    /// Why the last try didn't end well.
    public var problem: String?
    public var agents: [Agent]?

    public init(running: Version, offer: Version? = nil, progress: Double? = nil, waits: Bool? = nil, working: [Chat]? = nil, asking: [Chat]? = nil, others: [String]? = nil, problem: String? = nil, agents: [Agent]? = nil) {
        self.running = running
        self.offer = offer
        self.progress = progress
        self.waits = waits
        self.working = working
        self.asking = asking
        self.others = others
        self.problem = problem
        self.agents = agents
    }

    /// The chats a restart would stop.
    public var stops: [Chat] { (working ?? []) + (asking ?? []) }
}

nonisolated public enum RemoteUpdateAsk: Codable, Equatable, Sendable {
    /// The person looks at that Mac's card: is there a newer one? Asked there at most every few minutes.
    case look
    /// Once nothing is in the way.
    case whenDone(build: String)
    /// Now. `stopping`, `others`: what the person was told that it ends. Anything more there, and it isn't done.
    case now(build: String, stopping: [UUID], others: [String])
    /// No longer when nothing is in the way.
    case cancel
    /// One of its agents (`RemoteUpdate.Agent.id`), with that agent's own updater. Answered as it begins.
    case agent(String)
}
