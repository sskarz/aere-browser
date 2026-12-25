//
//  ChatCopies.swift
//  Aere Browser
//
//  (2026-12-25) What was said in a chat outside projects is with its agent, which brings it back when the chat is opened
//  again. An agent that can't (signed out, taken off this Mac, or it cleaned the session up) used to take the chat with it.
//  So Aere keeps a copy of its own, as it does of a project's chats (`ProjectChatStore`). The agent's own stays the one that
//  shows; the copy stands in for it only when the agent can't bring it back (`AgentPaneChat.showCopy`).
//
//  One file a chat, without pictures and files: `<storage>/Chat Copies/<profile>/<the chat's projectKey>.json`. A profile
//  reads only from its own folder, which goes with it. A copy goes with its chat. Private windows have no agents, so no copies.
//

import Foundation
import os

nonisolated struct ChatCopy: Codable, Equatable, Sendable {
    var entries: [ProjectChatRecord.Entry]
    /// The chat went on in a new session once, so its agent has only the end of it.
    var startsEarlier: Bool?

    static let maxCharacters = 2_000_000

    /// Without the oldest rows past the limit (the chat itself keeps the last `AgentPaneChat.maxEntries`).
    func trimmed() -> ChatCopy {
        var characters = 0
        let kept = entries.reversed().prefix { entry in
            characters += entry.text.count
            return characters <= Self.maxCharacters
        }
        return ChatCopy(entries: kept.reversed(), startsEarlier: startsEarlier)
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
        let copy = ChatCopy(entries: ProjectChatStore.stored(chat.entriesToSave, limit: .max), startsEarlier: chat.startsBeforeSession ? true : nil)
        save(copy, of: chat.projectKey, profile: profile)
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

    static func profileWasDeleted(_ id: UUID) {
        deleted.withLock { _ = $0.insert(id) }
        let folder = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        queue.async { try? FileManager.default.removeItem(at: folder) }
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
