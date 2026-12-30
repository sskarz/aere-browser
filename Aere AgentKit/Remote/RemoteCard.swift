//
//  RemoteCard.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-23) One of Aere's cards in a chat, as far as a phone draws it (docs/features/iphone-app.md). A card travels
//  as the Mac app's own `AgentPaneCard` in JSON (`RemoteEntry.card`), and that type can't come along: it hangs on half the app.
//  This reads the kinds a phone knows. Any other, or one that changed, is `other`, and the entry's words are shown.
//
//  RemoteCardUnitTests makes real cards and reads them here, so the two can't drift apart unnoticed.
//

import Foundation

nonisolated public struct RemoteCard: Decodable, Equatable, Sendable, Identifiable {
    public struct Step: Decodable, Equatable, Sendable {
        public var title: String
        public var task: String
        /// The thread it became ("t3"; "…" while it starts).
        public var started: String?
        public init(title: String, task: String, started: String? = nil) {
            self.title = title
            self.task = task
            self.started = started
        }
    }

    public struct Answered: Decodable, Equatable, Sendable {
        public var topic: String
        /// Empty and not skipped: an answer that is never shown.
        public var words: [String]
        public var isSkipped: Bool
        public init(topic: String, words: [String], isSkipped: Bool) {
            self.topic = topic
            self.words = words
            self.isSkipped = isSkipped
        }
        public var line: String { isSkipped ? "Skipped" : words.isEmpty ? "Answered (not shown)" : words.joined(separator: ", ") }
    }

    /// Something an agent made (`RemoteArtifact`).
    public struct Artifact: Decodable, Equatable, Sendable {
        /// "making", "saved", "updated" or "refused".
        public var state: String
        /// Nil: it isn't there, or not yet.
        public var artifact: UUID?
        /// Then. It may have been renamed since.
        public var title: String
        public var kind: String?
        public var version: Int
        /// Who made it ("t3").
        public var by: String
        /// What changed.
        public var note: String
        /// The coordinator's card of something a thread made.
        public var isFromThread: Bool
        public init(state: String, artifact: UUID?, title: String, kind: String?, version: Int = 1, by: String = "", note: String = "", isFromThread: Bool = false) {
            self.state = state
            self.artifact = artifact
            self.title = title
            self.kind = kind
            self.version = version
            self.by = by
            self.note = note
            self.isFromThread = isFromThread
        }
    }

    public enum Kind: Equatable, Sendable {
        case started(thread: UUID, label: String, title: String)
        /// A thread's report, or (`how`) its last words when it ended without one.
        case report(thread: UUID?, from: String, text: String, how: String?)
        /// A thread waits for the person. The card only names what it wants; all of it is in the thread. `answer` nil: it still waits.
        /// `isHeld`: the thread's agent refused it by itself.
        case permission(thread: UUID, title: String, tool: String, answer: String?, isHeld: Bool = false)
        case question(thread: UUID, title: String, question: AgentChatQuestion, answer: String?)
        case plan([Step])
        case answered([Answered])
        case artifact(Artifact)
        /// What the threads did while Aere was in the background there.
        case away(AwaySummary)
        /// The coordinator wrote to a thread (`text`), or sent the person's own message on (nil). `name`: "t3 · Fix the export".
        case wrote(thread: UUID, name: String, text: String?)
        /// In a thread's own chat: it told the coordinator.
        case reportedBack(at: Date)
        /// What the chat's agent changed about its project (docs/features/project-changes.md). Undo is there while it is `done`.
        case change(words: String, state: AgentProjectChange.State)
        case other
    }

    public var id: UUID
    public var kind: Kind

    /// Nil: not a card.
    public init?(_ entry: RemoteEntry) {
        guard let card = entry.card, let read = try? JSONDecoder().decode(RemoteCard.self, from: Data(card.utf8)) else { return nil }
        self = read
    }

    /// The `toolKind` of a card about something the thread's agent held back by itself (`AgentChatHeld`).
    static let heldKind = "held"

    /// What a press on a card sends (`RemoteRequest.card`).
    public static let startAll = "startAll"
    public static let undo = "undo"
    public static func start(_ step: Int) -> String { "start.\(step)" }

    private enum CodingKeys: String, CodingKey { case id, kind }
    private struct Name: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ name: String) { stringValue = name }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = (try? Self.kind(in: values.nestedContainer(keyedBy: Name.self, forKey: .kind))) ?? .other
    }

    private static func kind(in values: KeyedDecodingContainer<Name>) throws -> Kind {
        guard let key = values.allKeys.first else { return .other }
        let parts = try values.nestedContainer(keyedBy: Name.self, forKey: key)
        func part<T: Decodable>(_ name: String) throws -> T { try parts.decode(T.self, forKey: Name(name)) }
        func maybe<T: Decodable>(_ name: String) throws -> T? { try parts.decodeIfPresent(T.self, forKey: Name(name)) }
        switch key.stringValue {
        case "threadStarted": return .started(thread: try part("thread"), label: try part("label"), title: try part("title"))
        case "report": return .report(thread: try maybe("thread"), from: try part("from"), text: try part("text"), how: nil)
        case "ended": return .report(thread: try maybe("thread"), from: try part("from"), text: try part("text"), how: try part("how"))
        case "permission":
            return .permission(thread: try part("thread"), title: try part("threadTitle"), tool: try part("tool"), answer: try maybe("answer"),
                               isHeld: try maybe("toolKind") == heldKind)
        case "question":
            return .question(thread: try part("thread"), title: try part("threadTitle"), question: try part("question"), answer: try maybe("answer"))
        case "plan": return .plan(try part("items"))
        case "answered": return .answered(try part("answers"))
        case "artifact": return .artifact(try part("_0"))
        case "away": return .away(try part("_0"))
        case "asked": return .wrote(thread: try part("thread"), name: try part("name"), text: try part("text"))
        case "forwarded": return .wrote(thread: try part("thread"), name: try part("name"), text: nil)
        case "reportedBack": return .reportedBack(at: try part("at"))
        case "projectChange": return .change(words: try part("words"), state: try part("state"))
        default: return .other
        }
    }
}
