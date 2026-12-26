//
//  RemoteFile.swift
//  AereAgentKit
//
//  (iPhone, 2026-12-25) Photos and files a phone sends with a message (docs/features/chat-media.md, "From the iPhone"). They go first, in
//  parts, and the message names them when that Mac has all of each. The phone goes on from what the Mac says it has, so a line that
//  breaks costs one part, and a part that comes twice counts once.
//

import Foundation

extension RemoteWire {
    /// As in a message box on the Mac.
    nonisolated public static let maxSentFiles = 10
    nonisolated public static let maxSentFileBytes = 50 * 1024 * 1024

    /// What a message says that has only files. The person didn't write it.
    nonisolated public static func filesOnly(_ count: Int) -> String { count == 1 ? "Take a look at this file." : "Take a look at these files." }
}

nonisolated public struct RemoteFilePart: Codable, Equatable, Sendable {
    /// Made by the phone. Later it is the file's in the chat (`RemoteMediaName.sentScheme`).
    public var file: UUID
    public var name: String
    /// Of the whole of it.
    public var total: Int
    public var from: Int
    /// At most `RemoteWire.maxPartBytes`.
    public var data: Data
    public init(file: UUID, name: String, total: Int, from: Int, data: Data) {
        self.file = file
        self.name = name
        self.total = total
        self.from = from
        self.data = data
    }
}

nonisolated public struct RemoteFileState: Codable, Equatable, Sendable {
    /// So much of it is there: the next part starts here.
    public var have: Int
    /// Why it isn't taken, in plain words.
    public var problem: String?
    public init(have: Int, problem: String? = nil) {
        self.have = have
        self.problem = problem
    }
}
