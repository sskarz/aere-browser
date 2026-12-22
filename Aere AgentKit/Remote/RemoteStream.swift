//
//  RemoteStream.swift
//  AereAgentKit
//
//  (Your Machines, step 2, 2026-12-22) What the host said about one chat, for every device that looks at it. Each change is
//  worked out once and numbered, whoever gets it, so two devices always show the same; and the last ones are kept, so a
//  device whose connection dropped asks for what it missed instead of the whole chat.
//

import Foundation

/// How far a device is with a chat it has: all up to `revision` of that stream.
nonisolated public struct RemoteMark: Codable, Equatable, Sendable {
    public var stream: String
    public var revision: Int
    public init(stream: String, revision: Int) {
        self.stream = stream
        self.revision = revision
    }
}

extension RemoteChat {
    nonisolated public var mark: RemoteMark { RemoteMark(stream: stream, revision: revision) }
}

nonisolated public struct RemoteStream: Sendable {
    /// The chat as every device that follows it has it.
    public private(set) var chat: RemoteChat
    private var changes: [(change: RemoteChatChange, bytes: Int)] = []
    private var bytes = 0
    private let maxBytes: Int

    /// `maxBytes`: about how much of what was said is kept. Past that a device is better off with the whole chat.
    public init(_ chat: RemoteChat, maxBytes: Int = 512 * 1024) {
        self.chat = chat
        self.chat.stream = UUID().uuidString
        self.chat.revision = 1
        self.maxBytes = maxBytes
    }

    /// The chat is `next` now. Returns what to tell those who follow it; nil: nothing they would see.
    public mutating func update(to next: RemoteChat) -> RemoteChatChange? {
        var next = next
        // The turn's clock runs on the device by itself: only a new turn, or its end, is news.
        if next.state.turn == chat.state.turn { next.state.turnSeconds = chat.state.turnSeconds }
        guard let change = chat.change(to: next), chat.apply(change) else { return nil }
        let size = change.roughBytes
        changes.append((change, size))
        bytes += size
        while bytes > maxBytes, !changes.isEmpty { bytes -= changes.removeFirst().bytes }
        return change
    }

    /// What a device at `mark` missed, oldest first. Nil: it needs the whole chat.
    public func missed(since mark: RemoteMark) -> [RemoteChatChange]? {
        guard mark.stream == chat.stream, mark.revision <= chat.revision else { return nil }
        let missed = changes.map(\.change).filter { $0.revision > mark.revision }
        return missed.count == chat.revision - mark.revision ? missed : nil
    }
}

extension RemoteChatChange {
    /// About how much of a line it takes.
    nonisolated var roughBytes: Int {
        var bytes = 120 + (grew?.utf8.count ?? 0)
        for entry in entries ?? [] { bytes += entry.roughBytes }
        if let state {
            bytes += 200 + (state.ask?.tool.roughBytes ?? 0)
            for text in state.waiting { bytes += text.utf8.count }
        }
        return bytes
    }
}
