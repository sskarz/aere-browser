//
//  ChatCopies.swift
//  Aere Browser
//
//  (2026-12-25) What was said in a chat outside projects is with its agent, which brings it back when the chat is opened
//  again. An agent that can't (signed out, taken off this Mac, or it cleaned the session up) used to take the chat with it.
//  So Aere keeps a copy of its own, as it does of a project's chats (`ProjectChatStore`). The agent's own stays the one that
//  shows; the copy stands in for it only when the agent can't bring it back (`AgentPaneChat.showCopy`), or not all of it
//  (`ChatCopy.join`).
//
//  One file a chat, without pictures and files: `<storage>/Chat Copies/<profile>/<the chat's projectKey>.json`. A profile
//  reads only from its own folder, which goes with it. A copy goes with its chat. Private windows have no agents, so no copies.
//

import Foundation
import os

nonisolated struct ChatCopy: Codable, Equatable, Sendable {
    var entries: [ProjectChatRecord.Entry]

    static let maxCharacters = 2_000_000

    /// Without the oldest rows past the limit (the chat itself keeps the last `AgentPaneChat.maxEntries`).
    func trimmed() -> ChatCopy {
        var characters = 0
        let kept = entries.reversed().prefix { entry in
            characters += entry.text.count + (entry.typed?.count ?? 0) + (entry.note?.count ?? 0)
            return characters <= Self.maxCharacters
        }
        return ChatCopy(entries: kept.reversed())
    }

    /// How the copy and what the agent told of the chat (`told`) fit together: the copy's first `rows`, then what was told from
    /// `from` on. Nil: the agent told all of it.
    /// `isWhole`: it got to the end. `wentOn`: the chat went on in a new session, so its agent has only what came after that.
    func join(_ told: [AgentPaneEntry], isWhole: Bool, wentOn: Bool) -> (rows: Int, from: Int)? {
        let copyOnly = (rows: entries.count, from: told.count)
        guard isWhole else { return copyOnly }
        let said = told.indices.compactMap { index -> Message? in
            guard case .user(let text, _) = told[index].kind else { return nil }
            return Message(index, text)
        }
        let mine = entries.indices.compactMap { index -> Message? in
            guard entries[index].type == "user", entries[index].from == nil else { return nil }
            // One that was stopped while it waited never got to the agent.
            if index + 1 < entries.count, entries[index + 1].text == AgentPaneChat.stoppedBeforeItStarted { return nil }
            return Message(index, entries[index].text)
        }
        if wentOn {
            // The new session begins with Aere's note.
            if let note = told.firstIndex(where: { if case .user(let text, _) = $0.kind { EarlierChats.isWholeOpeningNote(text) } else { false } }),
               case .user(let text, _) = told[note].kind,
               let begins = entries.lastIndex(where: { $0.type == "user" && Self.plain($0.text) == Self.plain(text) }) { return (begins, note) }
            return joinAtLastCommon(mine, said, told) ?? (entries.count, 0)
        }
        // (Commands: agents tell them in their own ways, or not at all.)
        let asked = mine.filter { !$0.isCommand }, answered = said.filter { !$0.isCommand }
        guard let first = asked.first else { return told.isEmpty ? copyOnly : nil }
        guard let start = answered.first else { return copyOnly }
        // An agent that summed the chat up has only the end of it.
        let beginsAt = Self.message(told: start.words, among: asked), isShorter = answered.count < asked.count
        if beginsAt?.index == first.index { return nil }
        // (It may tell older ones, which the copy doesn't have any more.)
        if answered.contains(where: { Self.message(told: $0.words, among: asked)?.index == first.index }) ? !isShorter : beginsAt == nil && !isShorter { return nil }
        return joinAtLastCommon(asked, answered, told) ?? copyOnly
    }

    /// At the last message that both have: what was said to it is told in the agent's own words, if it has them.
    private func joinAtLastCommon(_ mine: [Message], _ said: [Message], _ told: [AgentPaneEntry]) -> (rows: Int, from: Int)? {
        for message in mine.reversed() {
            guard let same = said.last(where: { $0.words == message.words }) ?? said.last(where: { $0.isSame(as: message) }) else { continue }
            let next = said.first { $0.index > same.index }?.index ?? told.count
            let isAnswered = told[same.index..<next].contains { if case .agent = $0.kind { true } else { false } }
            return isAnswered && message.index == mine.last?.index ? (message.index + 1, same.index + 1) : (entries.count, next)
        }
        return nil
    }

    /// How a message of the person's begins, to know it again.
    private struct Message {
        var index: Int
        var words: String
        var isCommand: Bool { words.hasPrefix("/") }

        init?(_ index: Int, _ text: String) {
            words = ChatCopy.plain(EarlierChats.endOfOpeningNote(in: text).map { text[$0...] } ?? text[...], limit: 400)
            guard !words.isEmpty else { return nil }
            self.index = index
        }

        /// It is `message` as the agent tells it: the files and pages that went with it may stand right after it.
        func isSame(as message: Message) -> Bool {
            guard words != message.words else { return true }
            guard words.hasPrefix(message.words), let after = words.dropFirst(message.words.count).first else { return false }
            return !after.isLetter && !after.isNumber
        }
    }

    private static func message(told words: String, among all: [Message]) -> Message? {
        guard let told = Message(0, words) else { return nil }
        return all.first { $0.words == words } ?? all.filter { told.isSame(as: $0) }.max { $0.words.count < $1.words.count }
    }

    /// Without what a transcript leaves out or changes: marks that don't show, and how it is spaced.
    private static func plain(_ text: some StringProtocol, limit: Int = .max) -> String {
        var shown = String.UnicodeScalarView()
        shown.append(contentsOf: text.unicodeScalars.lazy.filter { $0.properties.isWhitespace || ![.format, .control].contains($0.properties.generalCategory) })
        return String(String(shown).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(limit))
    }
}

@MainActor
enum ChatCopies {
    /// (Tests) Where the files go instead of the app's storage folder.
    static var folderOverride: URL?

    static var folder: URL {
        folderOverride ?? AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Chat Copies", isDirectory: true)
    }

    private nonisolated static let queue = DispatchQueue(label: "aere.chatCopies", qos: .userInitiated)
    /// Chats and profiles deleted since launch: a write that comes late doesn't bring one back.
    private nonisolated static let deleted = OSAllocatedUnfairLock(initialState: Set<UUID>())

    // MARK: Keeping

    /// Keeps `chat` as it is now. Not one with nothing of it here: what is kept of it already is more.
    static func save(_ chat: AgentPaneChat) {
        guard chat.projectSpaceID == nil, let profile = chat.profileID, chat.writtenSessionID != nil, !chat.isUnread, chat.hasBeenTalkedIn else { return }
        // One whose agent can't open it again is in no list: nobody could read or delete its copy.
        guard chat.canBeReopened || chat.notesItself else { return }
        // One that failed was opened a second time, and went on there.
        guard !ProjectSpaces.allChats.contains(where: { $0 !== chat && $0.projectKey == chat.projectKey && $0.lastUsedAt > chat.lastUsedAt }) else { return }
        save(ChatCopy(entries: ProjectChatStore.stored(chat.entriesToSave, limit: .max)), of: chat.projectKey, profile: profile)
    }

    static func save(_ copy: ChatCopy, of key: UUID, profile: UUID) {
        let file = file(of: key, profile: profile)
        queue.async {
            guard deleted.withLock({ $0.isDisjoint(with: [key, profile]) }), let data = try? JSONEncoder().encode(copy.trimmed()) else { return }
            // Whole conversations: only the person's account may read them, as `ProjectChatStore`'s.
            let files = FileManager.default
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: .atomic)
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    // MARK: Reading

    static func has(_ key: UUID, profile: UUID?) -> Bool {
        profile.map { FileManager.default.fileExists(atPath: file(of: key, profile: $0).path) } ?? false
    }

    static func copy(of key: UUID, profile: UUID?) async -> ChatCopy? {
        guard let file = profile.map({ file(of: key, profile: $0) }) else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async {
                let copy = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ChatCopy.self, from: $0) }
                continuation.resume(returning: copy.flatMap { $0.entries.isEmpty ? nil : $0 })
            }
        }
    }

    // MARK: Removing

    /// The chats were deleted for good.
    static func forget(_ keys: some Sequence<UUID>) {
        let gone = Set(keys), folder = folder
        guard !gone.isEmpty else { return }
        deleted.withLock { $0.formUnion(gone) }
        queue.async {
            for (file, _, _) in all(in: folder) where key(of: file).map(gone.contains) ?? false { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Its chats leave Aere's lists too, and their pictures and what any of them kept of an earlier one go.
    static func profileWasDeleted(_ id: UUID) {
        deleted.withLock { _ = $0.insert(id) }
        let folder = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let listed = AgentPaneRecentChats.load().filter { $0.spaceID == nil && $0.profileID == id }.map(\.wireKey)
        let open = ProjectSpaces.allChats.filter { $0.projectSpaceID == nil && $0.profileID == id }.map(\.projectKey)
        let keys = names.compactMap { key(of: URL(fileURLWithPath: $0)) } + listed + open
        EarlierChats.forget(keys)
        AgentPaneMediaDesk.forget(keys)
        AgentPaneRecentChats.forget { $0.spaceID == nil && $0.profileID == id }
        queue.async { try? FileManager.default.removeItem(at: folder) }
        ProjectSpaces.changed()
    }

    nonisolated static let keptFor: TimeInterval = 90 * 24 * 60 * 60
    nonisolated static let maxBytes = 200 * 1024 * 1024

    /// Once a launch: the copies of chats Aere doesn't list any more go after a while, and past `maxBytes` the oldest of all.
    static func tidy(listed: Set<UUID>, now: Date = Date(), maxBytes: Int = ChatCopies.maxBytes) {
        let folder = folder
        queue.async {
            var bytes = 0
            for (file, date, size) in all(in: folder).sorted(by: { $0.date > $1.date }) {
                let isListed = key(of: file).map(listed.contains) ?? false
                if isListed || now.timeIntervalSince(date) <= keptFor, bytes + size <= maxBytes {
                    bytes += size
                } else {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    /// Waits, blocking, for what is being written (at quit, so a delete is really done; and for tests).
    nonisolated static func flushNow() { queue.sync {} }

    static func resetForTests() {
        flushNow()
        deleted.withLock { $0 = [] }
        // No test reads another test's chats: the stand-in agents' sessions have the same ids.
        if AereLaunchOptions.current.isXCTestHost { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Files

    private static func file(of key: UUID, profile: UUID) -> URL {
        folder.appendingPathComponent(profile.uuidString, isDirectory: true).appendingPathComponent("\(key.uuidString).json")
    }

    private nonisolated static func key(of file: URL) -> UUID? { UUID(uuidString: file.deletingPathExtension().lastPathComponent) }

    private nonisolated static func all(in folder: URL) -> [(file: URL, date: Date, size: Int)] {
        let files = FileManager.default, wanted: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let profiles = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return profiles.flatMap { (try? files.contentsOfDirectory(at: $0, includingPropertiesForKeys: wanted)) ?? [] }
            .filter { $0.pathExtension == "json" }.map { file in
                let values = try? file.resourceValues(forKeys: Set(wanted))
                return (file, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
            }
    }
}
