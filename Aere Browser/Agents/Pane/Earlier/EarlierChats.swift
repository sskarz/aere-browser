//
//  EarlierChats.swift
//  Aere Browser
//
//  (2026-12-25) A chat that goes on with another agent (Switch agent, Hand to, a coordinator's new agent, or a saved chat
//  whose agent couldn't pick it up again) starts in a new session, and a session's history stays with the harness that made
//  it. So Aere keeps what was said before for the new one: its first message is a short note, and it looks up the rest with
//  the `earlier_chat` tool (`EarlierChatTool`).
//
//  One file for each chat that carries on: `<storage>/Earlier Chats/<the new chat's projectKey>.json`, its parts oldest
//  first (Claude Code → Codex → Antigravity keeps both earlier ones). It is what was on screen at the switch, without
//  pictures and files. It goes with its chat, and an earlier chat that the person deletes goes from every file.
//

import AereAgentKit
import Foundation
import os

/// What was said in the chats that one carries on from.
nonisolated struct EarlierChatRecord: Codable, Equatable, Sendable {
    /// One message, or a line of what happened.
    struct Said: Codable, Equatable, Sendable {
        /// Who said it, as `ProjectMCPTools.sender` names them ("The person: "); empty: a line of Aere's own.
        var who: String
        var text: String
    }

    /// One earlier chat.
    struct Part: Codable, Equatable, Sendable {
        /// Its `projectKey`: it goes when that chat is deleted.
        var key: UUID
        var agent: String
        var title: String
        /// When the next agent took over.
        var until: Date
        var rows: [Said]
    }

    var parts: [Part]

    static let maxRows = 2_000
    static let maxCharacters = 3_000_000

    /// Without the oldest messages past the limits.
    func trimmed() -> EarlierChatRecord {
        var rows = 0, characters = 0
        var kept: [Part] = []
        for part in parts.reversed() {
            var part = part
            let fits = part.rows.reversed().prefix { row in
                rows += 1
                characters += row.text.count
                return rows <= Self.maxRows && characters <= Self.maxCharacters
            }
            // One with none left stays: its artifacts are still this chat's too.
            part.rows = fits.reversed()
            kept.insert(part, at: 0)
        }
        return EarlierChatRecord(parts: kept)
    }
}

@MainActor
enum EarlierChats {
    /// (Tests) Where the files go instead of the app's storage folder.
    static var folderOverride: URL? { didSet { found = nil } }

    static var folder: URL {
        folderOverride ?? AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Earlier Chats", isDirectory: true)
    }

    private nonisolated static let queue = DispatchQueue(label: "aere.earlierChats", qos: .userInitiated)
    /// Chats deleted since launch: a write that comes late doesn't bring one back.
    private nonisolated static let deleted = OSAllocatedUnfairLock(initialState: Set<UUID>())

    /// The chats that carry on from another. Read once: which tools a chat has is asked while its agent connects.
    private static var carryingOn: Set<UUID> {
        get {
            if let found { return found }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let keys = Set(names.filter { $0.hasSuffix(".json") }.compactMap { UUID(uuidString: String($0.dropLast(5))) })
            found = keys
            return keys
        }
        set { found = newValue }
    }
    private static var found: Set<UUID>?

    /// Whether the chat `key` carries on from an earlier one.
    static func has(_ key: UUID) -> Bool { carryingOn.contains(key) }

    /// Whether there is something to look up: of a chat that couldn't be read only its key is kept, for its artifacts.
    static func hasWords(_ key: UUID) -> Bool {
        guard has(key) else { return false }
        if let known = words[key] { return known }
        // Asked while an agent connects, so a whole conversation isn't read for it: a record without one is tiny.
        let file = file(of: key), size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
        guard let size else { return true }  // (still being written)
        let found = size > 4_096 || read(file)?.parts.contains { !$0.rows.isEmpty } ?? false
        words[key] = found
        return found
    }
    private static var words: [UUID: Bool] = [:]

    // MARK: Keeping

    /// `next` carries on from `chat` as it is now, and from what that one carried on from. Before `next` starts: its agent
    /// is told of its tools once.
    static func carry(from chat: AgentPaneChat, to next: AgentPaneChat) {
        // (Mini, 2026-12-25) Of one that couldn't be opened there is only Aere's line why.
        carry(chat.isUnread ? [] : ProjectChatStore.stored(chat.entriesToSave, limit: AgentPaneChat.maxEntries), key: chat.projectKey, kind: chat.choice.kind,
              title: ProjectSpaces.title(of: chat), isInProject: chat.projectSpaceID != nil, isUnread: chat.isUnread, to: next.projectKey)
        next.keepName(of: chat)
    }

    /// The same from a saved chat's rows. `key` and `to` are the same for a chat that goes on in a new session.
    static func carry(_ entries: [ProjectChatRecord.Entry], key: UUID, kind: AgentPaneAgentKind, title: String, isInProject: Bool,
                      isUnread: Bool = false, to: UUID) {
        var own = entries[...]
        if has(key) {
            // A project's chat shows the rows from before above the note it began with, and they are in its file already. No
            // note: its agent never started, so all of them are.
            if let note = entries.lastIndex(where: { $0.type == "user" && isNote(from: $0.from) }) {
                own = entries[note...]
            } else if isInProject, !(entries.first.map { ProjectChatStore.isTrimmedNotice($0.text) } ?? false) {
                own = []
            }
        }
        let agent = AereAgent(kind: kind).displayName
        let rows = own.compactMap { row(of: $0, agent: agent) }
        guard has(key) || !rows.isEmpty || isUnread else { return }
        words[to] = !rows.isEmpty || hasWords(key)
        carryingOn.insert(to)
        before[to] = key == to ? before[key] : key
        let part = EarlierChatRecord.Part(key: key, agent: agent, title: title, until: Date(), rows: rows)
        let old = file(of: key), new = file(of: to), folder = folder, turn = nextTurn(of: to)
        queue.async {
            done.withLock { $0[to] = turn }
            let gone = deleted.withLock { $0 }
            guard !gone.contains(to) else { return hasNone(to, turn: turn) }
            var parts = read(old)?.parts ?? []
            // The agent didn't start the last time, and this is the same chat again.
            if let last = parts.last, last.key == key, isAgain(part.rows, last.rows) { parts.removeLast() }
            if !part.rows.isEmpty || isUnread { parts.append(part) }
            parts.removeAll { gone.contains($0.key) }
            write(EarlierChatRecord(parts: parts).trimmed(), to: new, in: folder)
            if parts.isEmpty { hasNone(to, turn: turn) }
        }
    }

    /// The last write asked for each chat's record, and the last one done.
    private static var turns: [UUID: Int] = [:]
    private nonisolated static let done = OSAllocatedUnfairLock(initialState: [UUID: Int]())
    private static func nextTurn(of key: UUID) -> Int {
        turns[key, default: 0] += 1
        return turns[key, default: 0]
    }

    /// The chat before `key` was deleted before its words were written: `key` carries on from nothing, unless it does again by now.
    private nonisolated static func hasNone(_ key: UUID, turn: Int) {
        Task { @MainActor in
            guard turns[key, default: 0] == turn else { return }
            carryingOn.remove(key)
            words[key] = nil
            before[key] = nil
        }
    }

    private nonisolated static func isAgain(_ rows: [EarlierChatRecord.Said], _ earlier: [EarlierChatRecord.Said]) -> Bool {
        !earlier.isEmpty && (rows.starts(with: earlier) || rows.suffix(earlier.count).elementsEqual(earlier))
    }

    /// The same by its words, for a chat whose agent told it again (it doesn't know who wrote what).
    static func isNote(text: String) -> Bool { text.hasPrefix(noteStart) || text.contains(EarlierChatTool.pointer) }
    nonisolated static let noteStart = AgentPickUp.start

    /// The name of the chat that `note` is about: the chat that goes on from it keeps it. Nil for anything else, and for a chat that had no name.
    nonisolated static func title(in note: String) -> String? {
        var line = note.prefix { !$0.isNewline }
        guard line.hasPrefix(noteStart) else { return nil }
        // (Mini, 2026-12-25) Every switch put the last note's own first line in the name.
        var notes = 0
        while line.hasPrefix(noteStart) { (line, notes) = (line.dropFirst(noteStart.count), notes + 1) }
        // (Review) The name can have quotes and brackets too: "Fix "Save" (toolbar)".
        let end = (notes == 1 ? line.range(of: #"" \((?=[^()"]*\)\.)"#, options: .regularExpression) : nil) ?? line.range(of: "\" (")
        let title = line[..<(end?.lowerBound ?? line.endIndex)].trimmingCharacters(in: .whitespaces)
        if let end, line[end.upperBound...].hasPrefix(title + ")") { return nil }
        return title.isEmpty ? nil : title
    }

    /// Where the note that a chat goes on with ends in what its agent tells (the message that went with it comes right after), and
    /// whether that is all of it.
    nonisolated static func endOfOpeningNote(in text: String) -> String.Index? { AgentPickUp.end(in: text) }
    nonisolated static func isWholeOpeningNote(_ text: String) -> Bool { endOfOpeningNote(in: text) == text.endIndex }

    /// Whether a message from `from` is the note a chat that carries on begins with.
    static func isNote(from: String?) -> Bool {
        guard let from else { return false }
        return from.hasPrefix(switchSource) || from.hasSuffix(handOffSource) || from == AgentPaneChat.summarySource || from == coordinatorSource
    }

    static let switchSource = "your chat with "
    static let handOffSource = " (hand-off)"
    static let coordinatorSource = "Aere · a summary of the chat so far"

    /// The chat goes on under another key (a chat outside projects gets its own with its session).
    static func move(from old: UUID, to new: UUID) {
        guard old != new, has(old) else { return }
        carryingOn.remove(old)
        carryingOn.insert(new)
        before[new] = before.removeValue(forKey: old)
        words[new] = words.removeValue(forKey: old)
        let from = file(of: old), to = file(of: new), turn = nextTurn(of: new)
        queue.async {
            done.withLock { $0[new] = turn }
            try? FileManager.default.removeItem(at: to)
            try? FileManager.default.moveItem(at: from, to: to)
            if !FileManager.default.fileExists(atPath: to.path) { hasNone(new, turn: turn) }
        }
    }

    /// The chat was to go on in a new session (`carry` to itself), and didn't: its own session has all of it.
    static func dropOwnPart(of key: UUID) async {
        guard var parts = await record(key)?.parts, parts.last?.key == key else { return }
        parts.removeLast()
        words[key] = nil
        if parts.isEmpty { return drop(key) }
        let file = file(of: key), folder = folder, kept = parts
        queue.async {
            // (Review) Deleted since it was read, or a chat in it.
            let gone = deleted.withLock { $0 }
            guard !gone.contains(key) else { return }
            write(EarlierChatRecord(parts: kept.filter { !gone.contains($0.key) }), to: file, in: folder)
        }
    }

    /// Another chat has taken this one's place and has all of it (a coordinator with a new agent).
    static func drop(_ key: UUID) {
        guard carryingOn.remove(key) != nil else { return }
        let file = file(of: key)
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// The chats were deleted for good: what they carried on from goes, and what others kept of them.
    static func forget(_ keys: some Sequence<UUID>) {
        let gone = Set(keys)
        guard !gone.isEmpty else { return }
        let hasFiles = !carryingOn.isEmpty
        carryingOn.subtract(gone)
        erase(gone, in: hasFiles ? folder : nil)
    }

    /// `forget` from any thread, done by the next `flushNow` also while the main thread is busy (quitting). `folder`: nil
    /// when no chat has a record.
    nonisolated static func erase(_ gone: Set<UUID>, in folder: URL?) {
        deleted.withLock { $0.formUnion(gone) }
        guard let folder else { return }
        queue.async {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                guard name.hasSuffix(".json"), let key = UUID(uuidString: String(name.dropLast(5))) else { continue }
                let file = folder.appendingPathComponent(name)
                if gone.contains(key) {
                    try? FileManager.default.removeItem(at: file)
                } else if let record = read(file) {
                    let kept = EarlierChatRecord(parts: record.parts.filter { !gone.contains($0.key) })
                    guard kept != record else { continue }
                    write(kept, to: file, in: folder)
                    if kept.parts.isEmpty { hasNone(key, turn: done.withLock { $0[key, default: 0] }) }
                }
            }
            Task { @MainActor in
                carryingOn.subtract(gone)
                words = [:]
            }
        }
    }

    // MARK: Reading

    /// The chat that `key` carries on from. Nil also while its record is still being read: `ProjectSpaces.changed` follows.
    static func chat(before key: UUID) -> UUID? {
        guard has(key) else { return nil }
        if let known = before[key] { return known }
        before[key] = .some(nil)
        Task {
            guard let last = await record(key)?.parts.last(where: { $0.key != key })?.key, before[key] == .some(nil) else { return }
            before[key] = last
            ProjectSpaces.changed()
        }
        return nil
    }
    /// Inner nil: looked at, and there is none.
    private static var before: [UUID: UUID?] = [:]

    static func record(_ key: UUID) async -> EarlierChatRecord? {
        guard has(key) else { return nil }
        let file = file(of: key)
        return await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: read(file)) } }
    }

    /// The chats that `key` carries on from.
    static func keys(before key: UUID) async -> Set<UUID> {
        Set((await record(key)?.parts ?? []).map(\.key)).subtracting([key])
    }

    /// Waits, blocking, for what is being written (at quit, so a delete is really done; and for tests).
    nonisolated static func flushNow() { queue.sync {} }

    static func resetForTests() {
        flushNow()
        found = nil
        before = [:]
        words = [:]
        turns = [:]
        done.withLock { $0 = [:] }
        deleted.withLock { $0 = [] }
    }

    nonisolated static let keptFor: TimeInterval = 90 * 24 * 60 * 60

    /// Once a launch: files of chats Aere doesn't list any more go after a while.
    static func tidy(listed: Set<UUID>, now: Date = Date()) {
        let unlisted = carryingOn.subtracting(listed).map(file(of:))
        guard !unlisted.isEmpty else { return }
        queue.async {
            for file in unlisted {
                let date = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                if let date, now.timeIntervalSince(date) > keptFor { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    // MARK: Files

    private static func file(of key: UUID) -> URL { folder.appendingPathComponent("\(key.uuidString).json") }

    private nonisolated static func read(_ file: URL) -> EarlierChatRecord? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(EarlierChatRecord.self, from: $0) }
    }

    /// Whole conversations: only the person's account may read them, as `ProjectChatStore`'s.
    private nonisolated static func write(_ record: EarlierChatRecord, to file: URL, in folder: URL) {
        let files = FileManager.default
        guard !record.parts.isEmpty else {
            try? files.removeItem(at: file)
            return
        }
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Rows

    private static func row(of entry: ProjectChatRecord.Entry, agent: String) -> EarlierChatRecord.Said? {
        switch entry.type {
        case "user":
            let note = entry.note.map { "\n" + ProjectMCPTools.forwardNoteLine($0) } ?? ""
            return .init(who: ProjectMCPTools.sender(entry.from), text: entry.text + note)
        case "agent": return entry.text.isEmpty ? nil : .init(who: "\(agent): ", text: entry.text)
        case "card": return entry.card.flatMap(line).map { .init(who: "", text: $0) }
        default: return entry.text.isEmpty ? nil : .init(who: "", text: entry.text)
        }
    }

    /// What a card says, for one that is part of what was said or done.
    private static func line(_ card: AgentPaneCard) -> String? {
        switch card.kind {
        case .threadStarted(_, let label, let agent, let title): "Thread \(label) started with \(AereAgent(kind: agent).displayName): \(title)"
        case .asked(_, let name, let text): "Message to \(name): \(text)"
        case .forwarded(_, let name): "The person's message was forwarded to \(name)."
        case .report(_, let from, let text): "Report from \(from) (an agent, not the person): \(text)"
        case .ended(_, let from, let text, let how): "\(from) (an agent, not the person), \(how.lowercased()): \(text)"
        case .plan(let items): "Proposed threads: " + items.map { "\($0.title)\($0.started.map { " (started as \($0))" } ?? "")" }.joined(separator: "; ")
        case .artifact(let card):
            card.artifact == nil || card.state == .refused ? nil : "\(card.state == .updated ? "Updated" : "Made") artifact \(card.handle) · \(card.title), v\(card.version)"
        case .answered(_, let answers): "The person answered: " + answers.map { "\($0.topic): \($0.line)" }.joined(separator: "; ")
        case .projectChange(_, _, let words, let state): state == .working ? nil : words + "."
        case .reportedBack, .permission, .away, .catchUp, .question, .projectServers: nil
        }
    }
}
