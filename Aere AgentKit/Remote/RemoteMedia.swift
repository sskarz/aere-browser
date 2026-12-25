//
//  RemoteMedia.swift
//  AereAgentKit
//
//  (Media in chats, 2026-12-25) The pictures, videos and sounds of a chat, on their way to a phone that shows it (docs/features/
//  chat-media.md, "On the iPhone"). A chat's lines only name them; the phone asks for each, when it is about to be seen. What may load
//  without a press is that Mac's to say, by the same rules as on its own screen: the phone never asks a website for a picture itself.
//
//  The bytes come in parts, the next one asked for when the last is there, so that a video doesn't hold up what is said.
//

import Foundation

extension RemoteWire {
    /// Of one part, before it is written as text for the line.
    nonisolated public static let maxPartBytes = 256 * 1024
    /// Bigger files stay on their Mac.
    nonisolated public static let maxFileBytes = 200 * 1024 * 1024
    /// Those of one step or message that travel by name.
    nonisolated public static let maxMedia = 40
    /// An address longer than this isn't asked for (a `data:` one has the picture in it).
    nonisolated public static let maxTargetBytes = 256 * 1024
}

/// One that a step or a message has. (Those in an agent's answer stand in its text.)
nonisolated public struct RemoteMediaName: Codable, Hashable, Sendable {
    /// Before the id of a file that went with the person's message.
    public static let sentScheme = "aere-file:"
    /// What to ask for it by. For what that Mac keeps itself no path, only a name.
    public var target: String
    public var words: String
    public init(target: String, words: String) {
        self.target = target
        self.words = words
    }
}

nonisolated public struct RemoteMediaAsk: Codable, Equatable, Sendable {
    public enum Press: String, Codable, Sendable {
        /// The person pressed one that waited: it, and what waits of the same site, may be asked for. For a video or sound: play it.
        case show
        /// Look once more: it couldn't be reached.
        case again
    }
    public enum Size: String, Codable, Sendable {
        /// A still picture, large enough for a phone's page.
        case small
        /// The file.
        case whole
    }
    public struct Part: Codable, Equatable, Sendable {
        public var of: Size
        /// The first byte that is wanted.
        public var from: Int
        public init(of: Size, from: Int = 0) {
            self.of = of
            self.from = from
        }
    }
    public var target: String
    public var press: Press?
    /// Nil: only what it is.
    public var part: Part?

    public init(_ target: String, press: Press? = nil, part: Part? = nil) {
        self.target = target
        self.press = press
        self.part = part
    }
}

/// What came of it.
nonisolated public struct RemoteMedia: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// That Mac has it, and gives it.
        case here
        /// A video or sound on the web. Its `address` only after a press.
        case web
        /// A press shows it.
        case asks
        /// Nothing to show: a press opens its address.
        case link
        /// It couldn't be reached, or took too long: a press tries again.
        case offline
        /// There is no such thing, or it is broken.
        case missing
        /// Only to be seen at that Mac.
        case there
    }

    public struct Part: Codable, Equatable, Sendable {
        public var from: Int
        /// Of the whole of it.
        public var total: Int
        /// Another one when the file is another by now: what came before doesn't belong to this.
        public var mark: String
        /// `AgentMediaType`: a small picture is a jpeg, or a png when one can see through it.
        public var type: String
        public var data: Data
        public init(from: Int, total: Int, mark: String, type: AgentMediaType, data: Data) {
            self.from = from
            self.total = total
            self.mark = mark
            self.type = type.rawValue
            self.data = data
        }
    }

    public var state: State
    /// `AgentMediaType`; nil also for one this version doesn't know.
    public var type: String?
    /// Its own size, upright. Nil: a sound, or a video no picture can be made of.
    public var width: Double?
    public var height: Double?
    /// The file's.
    public var bytes: Int?
    /// Which version of the file it is: another one is another picture.
    public var mark: String?
    /// It has more than one frame.
    public var moves: Bool?
    public var address: String?
    public var part: Part?

    public init(_ state: State, type: AgentMediaType? = nil) {
        self.state = state
        self.type = type?.rawValue
    }

    public var mediaType: AgentMediaType? { type.flatMap(AgentMediaType.init(rawValue:)) }
}
