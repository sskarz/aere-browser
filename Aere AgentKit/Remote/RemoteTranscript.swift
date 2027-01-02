//
//  RemoteTranscript.swift
//  AereAgentKit
//
//  (Your Machines, step 1, 2026-12-22) Keeping a chat the same on two Macs: the host fits a chat under the wire's limits
//  and says what changed since what it last sent; the client applies that. A change only fits the revision before it: when
//  one is missing, `apply` says so and the client asks for the whole chat again.
//

import Foundation

extension RemoteChat {
    /// The newest entries that fit (`RemoteWire`'s limits), their long texts cut.
    nonisolated public func fitted(maxBytes: Int = RemoteWire.maxChatBytes) -> RemoteChat {
        var fitted = self
        fitted.state = state.fitted()
        var kept: [RemoteEntry] = []
        var bytes = 0
        for entry in entries.suffix(RemoteWire.maxEntries).reversed() {
            let entry = entry.fitted()
            bytes += entry.roughBytes
            if bytes > maxBytes, !kept.isEmpty { break }
            kept.append(entry)
        }
        fitted.entries = kept.reversed()
        fitted.isCut = isCut || kept.count < entries.count
        return fitted
    }

    /// Only the newest `most` entries, for a phone. The host's changes still fit it: `apply` knows how many are missing.
    /// Fewer where they are long; the more is asked for, the longer it may be, so that asking for more always gives more.
    nonisolated public func ending(_ most: Int) -> RemoteChat {
        // The number comes from the other device.
        let most = min(max(1, most), 10_000)
        let maxBytes = min(RemoteWire.maxChatBytes, RemoteWire.maxEndingBytes * max(1, most / RemoteWire.endingEntries))
        var count = 0, bytes = 0
        for entry in entries.suffix(most).reversed() {
            bytes += entry.roughBytes
            if bytes > maxBytes, count > 0 { break }
            count += 1
        }
        guard count < entries.count else { return self }
        var ending = self
        ending.entries = Array(entries.suffix(count))
        ending.hidden = entries.count - count
        return ending
    }

    /// What turns `self` into `next` (both fitted). Nil: nothing changed. `next.revision` is ignored: a change is always
    /// the next revision.
    nonisolated public func change(to next: RemoteChat) -> RemoteChatChange? {
        var change = RemoteChatChange(chat: id, revision: revision + 1)
        var changed = false
        if next.state != state { change.state = next.state; changed = true }
        if next.isCut != isCut { change.isCut = next.isCut; changed = true }

        // Entries leave only from the front (a long chat is trimmed); anything else is sent again from where it differs.
        let dropped = next.entries.first.map { first in entries.firstIndex { $0.id == first.id } ?? entries.count } ?? entries.count
        if dropped > 0 { change.dropped = dropped; changed = true }
        let old = entries.dropFirst(dropped)
        var same = 0
        for (a, b) in zip(old, next.entries) {
            guard a == b else { break }
            same += 1
        }
        guard same < old.count || same < next.entries.count else { return changed ? change : nil }
        if old.count == next.entries.count, same == old.count - 1, let last = old.last, let new = next.entries.last,
           let grew = last.growth(to: new) {
            change.grew = grew
        } else {
            change.from = same
            change.entries = Array(next.entries.dropFirst(same))
        }
        return change
    }

    /// False: it doesn't fit (a change is missing), and nothing was changed.
    @discardableResult
    nonisolated public mutating func apply(_ change: RemoteChatChange) -> Bool {
        guard change.chat == id, change.revision == revision + 1 else { return false }
        var entries = entries
        // The host counts from its first entry, also where this side has only the end.
        var hidden = max(0, hidden ?? 0)
        if let dropped = change.dropped {
            guard (0...hidden + entries.count).contains(dropped) else { return false }
            entries.removeFirst(max(0, dropped - hidden))
            hidden = max(0, hidden - dropped)
        }
        if let from = change.from {
            guard (0...hidden + entries.count).contains(from) else { return false }
            entries.removeSubrange(max(0, from - hidden)...)
            entries += change.entries ?? []
            hidden = min(hidden, from)
        }
        if let grew = change.grew {
            guard !entries.isEmpty else { return false }
            entries[entries.count - 1].text += grew
        }
        self.entries = entries
        if self.hidden != nil { self.hidden = hidden == 0 ? nil : hidden }
        if let state = change.state { self.state = state }
        if let isCut = change.isCut { self.isCut = isCut }
        revision = change.revision
        return true
    }
}

extension RemoteEntry {
    /// The text `next` has more than this entry, when that is all that differs.
    nonisolated func growth(to next: RemoteEntry) -> String? {
        // By bytes: a letter can join the one before it ("e" + an accent), and the whole must still come out the same.
        guard next.text.utf8.count > text.utf8.count, next.text.utf8.starts(with: text.utf8) else { return nil }
        var same = next
        same.text = text
        guard same == self else { return nil }
        return String(next.text.utf8.dropFirst(text.utf8.count))
    }

    nonisolated func fitted() -> RemoteEntry {
        var entry = self
        entry.text = RemoteWire.clipped(text, to: RemoteWire.maxTextCharacters)
        if var activity = entry.activity {
            activity.thought = RemoteWire.clipped(activity.thought, to: RemoteWire.maxToolCharacters)
            activity.tools = activity.tools.map { $0.fitted() }
            entry.activity = activity
        }
        entry.media = media.map(RemoteMediaName.fitted)
        entry.replyTo = replyTo?.fitted()
        // A card is JSON: half of one is none. The words in `text` stay.
        if let card, card.utf8.count > RemoteWire.maxTextCharacters { entry.card = nil }
        return entry
    }

    /// About how much of a line it takes.
    nonisolated public var roughBytes: Int {
        var bytes = 80
        for part in [text, card, context, activity?.thought] { bytes += part?.utf8.count ?? 0 }
        bytes += replyTo?.roughBytes ?? 0
        for file in files ?? [] { bytes += file.utf8.count + 4 }
        for one in media ?? [] { bytes += one.roughBytes }
        for tool in activity?.tools ?? [] { bytes += tool.roughBytes }
        return bytes
    }
}

extension RemoteTool {
    nonisolated func fitted() -> RemoteTool {
        var tool = self
        let limit = RemoteWire.maxToolCharacters
        tool.title = RemoteWire.clipped(title, to: 1_000)
        tool.words = words.map { RemoteWire.clipped($0, to: 300) }
        tool.said = said.map { RemoteWire.clipped($0, to: 300) }
        tool.helper = helper.map { RemoteWire.clipped($0, to: 200) }
        tool.line = line.map { RemoteWire.clipped($0, to: 300) }
        tool.detail = detail.map { RemoteWire.clipped($0, to: limit) }
        tool.output = output.map { RemoteWire.clipped($0, to: limit) }
        tool.plan = plan.map { RemoteWire.clipped($0, to: RemoteWire.maxTextCharacters) }
        tool.paths = paths.map { Array($0.prefix(20)) }
        tool.media = media.map(RemoteMediaName.fitted)
        tool.changes = changes.map { changes in
            changes.prefix(8).map { change in
                Change(path: change.path, old: change.old.map { RemoteWire.clipped($0, to: limit) }, new: RemoteWire.clipped(change.new, to: limit), isPatch: change.isPatch)
            }
        }
        return tool
    }

    nonisolated public var roughBytes: Int {
        var bytes = 120
        for part in [title, words, said, line, detail, output, summary, input, plan, helper] { bytes += part?.utf8.count ?? 0 }
        for path in paths ?? [] { bytes += path.utf8.count + 4 }
        for one in media ?? [] { bytes += one.roughBytes }
        for change in changes ?? [] {
            for part in [change.path, change.old, change.new] { bytes += 20 + (part?.utf8.count ?? 0) }
        }
        return bytes
    }
}

extension RemoteMediaName {
    /// (Half an address leads nowhere.)
    nonisolated static func fitted(_ all: [RemoteMediaName]) -> [RemoteMediaName] {
        all.filter { $0.target.utf8.count <= 4_096 }.prefix(RemoteWire.maxMedia).map { RemoteMediaName(target: $0.target, words: String($0.words.prefix(300))) }
    }
    nonisolated public var roughBytes: Int { 30 + target.utf8.count + words.utf8.count }
}

extension RemoteChatState {
    nonisolated func fitted() -> RemoteChatState {
        var state = self
        state.waiting = waiting.prefix(20).map(RemoteWire.inLine)
        state.tasks = state.tasks.flatMap(AgentTaskItem.fitted)
        state.held = held.map { held in
            zip(waiting, held).prefix(20).map { text, one in one.map { RemoteHeld(id: $0.id, hasMore: $0.hasMore == true || RemoteWire.inLine(text) != text ? true : nil, files: $0.files) } }
        }
        state.waitingReplies = waitingReplies.flatMap { replies in
            let fitted = zip(waiting, replies).prefix(20).map { _, reply in reply?.fitted() }
            return fitted.contains(where: { $0 != nil }) ? fitted : nil
        }
        // What is asked is never cut: a permission is answered on what it shows. Its long output isn't part of the question.
        state.ask?.tool.output = ask?.tool.output.map { RemoteWire.clipped($0, to: RemoteWire.maxToolCharacters) }
        // Too long to send whole: then it can only be answered where all of it can be read.
        if let ask = state.ask, ask.tool.roughBytes > RemoteWire.maxAskBytes {
            state.ask?.tool.title = RemoteWire.clipped(ask.tool.title, to: 1_000)
            state.ask?.tool.changes = nil
            state.ask?.tool.input = nil
            state.ask?.tool.plan = nil
            state.ask?.tool.isCut = true
            state.ask?.tool.detail = "This is too long to show here. Read and answer it on that Mac."
            state.ask?.options = []
        }
        return state
    }
}

/// Which presses were already done, so one sent twice (the connection dropped before the answer) is done once.
nonisolated public struct RemotePresses: Sendable {
    private var answers: [String: String?] = [:]
    private var order: [String] = []
    private var limit: Int

    public init(limit: Int = 500) { self.limit = max(1, limit) }

    /// Outer nil: not done yet. Inner: the problem it was answered with (nil: it went well).
    public func answer(to id: String) -> String?? { answers[id] }

    public mutating func note(_ id: String, problem: String?) {
        if answers.updateValue(problem, forKey: id) == nil { order.append(id) }
        while order.count > limit { answers.removeValue(forKey: order.removeFirst()) }
    }
}
