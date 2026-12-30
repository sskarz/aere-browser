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

    /// Rows of the copy, or of what the agent told.
    enum Part: Equatable { case copy(Range<Int>), told(Range<Int>) }

    /// How the copy and what the agent told of the chat (`told`) fit together. Nil: the agent told all of it.
    /// `isWhole`: it got to the end. `wentOn`: the chat went on in a new session, so its agent has only what came after that.
    func join(_ told: [AgentPaneEntry], isWhole: Bool, wentOn: Bool) -> [Part]? {
        let copyOnly = [Part.copy(0..<entries.count)]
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
               let begins = entries.lastIndex(where: { $0.type == "user" && Self.plain($0.text) == Self.plain(text) }) {
                let since = said.filter { $0.index > note }
                guard !since.isEmpty || !mine.contains(where: { $0.index > begins }) else { return copyOnly }
                return [.copy(0..<begins)] + (filled(told, from: note, since, after: begins) ?? [.told(note..<told.count)])
            }
            return joinAtLastCommon(mine, said.filter { !Self.isAnAgents(told[$0.index].from) }, told) ?? copyOnly + [.told(0..<told.count)]
        }
        // (Commands: agents tell them in their own ways, or not at all.)
        // (2026-12-29) Nor what other agents wrote here: `mine` hasn't it either.
        let asked = mine.filter { !$0.isCommand }, answered = said.filter { !$0.isCommand && !Self.isAnAgents(told[$0.index].from) }
        guard let first = asked.first else { return told.isEmpty ? copyOnly : nil }
        guard let start = answered.first else { return copyOnly }
        // An agent that summed the chat up has only the end of it.
        let beginsAt = Self.message(told: start.words, among: asked), isShorter = answered.count < asked.count
        // (It may tell older ones, which the copy doesn't have any more.)
        let hasAll = beginsAt?.index == first.index
            || (answered.contains { Self.message(told: $0.words, among: asked)?.index == first.index } ? !isShorter : beginsAt == nil && !isShorter)
        // (Of a chat that began with the same words as a later message, the end can look like all of it.)
        if hasAll, !isShorter || !asked.dropFirst().contains(where: { $0.words == start.words }) || Self.isSame(Self.answer(told, to: start), answer(to: first)) {
            return filled(told, from: 0, said, after: -1)
        }
        return joinAtLastCommon(asked, answered, told) ?? copyOnly
    }

    /// (2026-12-29) Another project's coordinator wrote it, not the person.
    private static func isAnAgents(_ from: String?) -> Bool { from.flatMap(ProjectOutsider.init) != nil }

    /// At the last message that both have: what was said to it is told in the agent's own words, if it has them.
    private func joinAtLastCommon(_ mine: [Message], _ said: [Message], _ told: [AgentPaneEntry]) -> [Part]? {
        for message in mine.reversed() {
            guard let same = said.last(where: { $0.words == message.words }) ?? said.last(where: { $0.isSame(as: message) }) else { continue }
            let next = said.first { $0.index > same.index }?.index ?? told.count
            let its = Self.answer(told, to: same), ours = answer(to: message)
            return !its.words.isEmpty && !Self.isLess(its, than: ours) && message.index == mine.last?.index
                ? [.copy(0..<message.index + 1), .told(same.index + 1..<told.count)] : [.copy(0..<entries.count), .told(next..<told.count)]
        }
        return nil
    }

    // MARK: Gaps

    /// The agent has the chat, but not all that was said in it: some keep nothing of an answer that Stop or Aere's end cut off, or not
    /// even the message. What was told stays as it is; only what is missing comes from the copy. Nil: nothing is.
    /// `begins`: the row of the copy after which this session's begin.
    private func filled(_ told: [AgentPaneEntry], from start: Int, _ said: [Message], after begins: Int) -> [Part]? {
        let heard = Set(said.map(\.words))
        let rows = entries.indices.filter { entries[$0].type == "user" && $0 > begins }.filter { $0 + 1 == entries.count || entries[$0 + 1].text != AgentPaneChat.stoppedBeforeItStarted }
        // Commands, and what came from elsewhere (an answer on a card), only where the agent has them in the same words. What another
        // project's coordinator wrote is a message like the person's: the agent has it, or it is missing.
        let mine = rows.compactMap { Message($0, entries[$0].text) }.filter {
            heard.contains($0.words) || Self.isAnAgents(entries[$0.index].from) || entries[$0.index].from == nil && !$0.isCommand
        }
        let known = Set(mine.map(\.words)), said = said.filter { !$0.isCommand || known.contains($0.words) }
        var parts: [Part] = [], at = start
        /// The copy's `rows`, after what was told up to `end`, and on with what was told from `next`.
        func fill(_ rows: Range<Int>, after end: Int, next: Int) {
            parts += [.told(at..<end), .copy(rows)]
            at = next
        }
        let pairs = Self.pairs(mine, said)
        for (place, pair) in pairs.enumerated() {
            let (message, same) = (mine[pair.mine], said[pair.said])
            let its = Self.answer(told, to: same), ours = answer(to: message)
            // Of an answer that messages were written into, the agent can tell all before or after them.
            func isElsewhere() -> Bool {
                pair.said > 0 && Self.answer(told, to: said[pair.said - 1]).ends(with: ours)
                    || said[(pair.said + 1)...].lazy.map { Self.answer(told, to: $0) }.first { $0.isThere }?.has(ours) == true
            }
            if Self.isLess(its, than: ours), !isElsewhere() {
                if let rest = rest(of: message, ours, after: its) {
                    // The steps that the agent tells say more than the copy's line about them.
                    for row in rest { fill(row..<row + 1, after: max(at, its.end), next: max(at, its.end)) }
                } else {
                    fill(message.index + 1..<ours.end, after: same.index + 1, next: its.end)
                }
            }

            // Messages that only the copy has, up to the next one that both have. Not where the agent tells one the copy doesn't know: that can be it.
            let next = place + 1 < pairs.count ? pairs[place + 1] : (mine: mine.count, said: said.count)
            guard next.said == pair.said + 1, next.mine > pair.mine + 1 else { continue }
            let missing = mine[pair.mine + 1], end = next.mine < mine.count ? mine[next.mine].index : entries.count
            func times(_ all: [Message]) -> Int { all.filter { $0.words == missing.words }.count }
            guard times(mine) > times(said), !same.holds(missing, after: message), !its.ends(with: answer(to: missing)) else { continue }
            fill(missing.index..<end, after: max(at, its.end), next: max(at, its.end))
        }
        return parts.isEmpty ? nil : (parts + [.told(at..<told.count)]).filter { $0 != .told(at..<at) }
    }

    /// The rows of an answer that are missing where the agent tells its steps, and whole pieces of its words or none. Nil: it doesn't.
    private func rest(of message: Message, _ ours: Answer, after its: Answer) -> [Int]? {
        guard its.hasSteps else { return nil }
        let rows = (message.index + 1..<ours.end).filter { !Self.isSteps(entries[$0]) }, told = Self.plain(its.words)
        guard !told.isEmpty else { return rows }
        var words = ""
        for (place, row) in rows.enumerated() where entries[row].type == "agent" {
            words += (words.isEmpty ? "" : " ") + entries[row].text
            if Self.plain(words) == told { return Array(rows[(place + 1)...]) }
        }
        return nil
    }

    /// (Steps come back from the copy as a line of Aere's.)
    private static func isSteps(_ entry: ProjectChatRecord.Entry) -> Bool {
        entry.type == "activity" || entry.type == "notice" && entry.text.hasPrefix(ProjectChatStore.savedStepsPrefix)
    }

    /// The messages that both have, in their order: as many as there can be, rather those in the same words, and each as early as it can be.
    private static func pairs(_ mine: [Message], _ said: [Message]) -> [(mine: Int, said: Int)] {
        func fit(_ row: Int, _ column: Int) -> Int { mine[row].words == said[column].words ? 3 : said[column].isSame(as: mine[row]) ? 2 : 0 }
        var best = Array(repeating: Array(repeating: 0, count: said.count + 1), count: mine.count + 1)
        for row in mine.indices.reversed() {
            for column in said.indices.reversed() {
                let fit = fit(row, column)
                best[row][column] = max(best[row + 1][column], best[row][column + 1], fit > 0 ? fit + best[row + 1][column + 1] : 0)
            }
        }
        var pairs: [(mine: Int, said: Int)] = [], row = 0, column = 0
        while row < mine.count, column < said.count {
            let fit = fit(row, column)
            if fit > 0, best[row][column] == fit + best[row + 1][column + 1] {
                pairs.append((row, column))
                (row, column) = (row + 1, column + 1)
            } else if best[row][column + 1] == best[row][column] { column += 1 } else { row += 1 }
        }
        return pairs
    }

    /// What came after a message, up to the next one.
    private struct Answer {
        var words = ""
        /// Something was said or done.
        var isThere = false
        var hasSteps = false
        var end: Int

        /// All that `other` says is in here too.
        func has(_ other: Answer) -> Bool { !other.words.isEmpty && ChatCopy.plain(words).contains(ChatCopy.plain(other.words)) }
        func ends(with other: Answer) -> Bool { !other.words.isEmpty && ChatCopy.plain(words).hasSuffix(ChatCopy.plain(other.words)) }
    }

    private func answer(to message: Message) -> Answer {
        let rows = entries[(message.index + 1)...].prefix { $0.type != "user" }
        return Answer(words: rows.filter { $0.type == "agent" }.map(\.text).joined(separator: " "),
                      isThere: rows.contains { $0.type == "agent" || Self.isSteps($0) }, end: rows.endIndex)
    }

    private static func answer(_ told: [AgentPaneEntry], to message: Message) -> Answer {
        let rows = told[(message.index + 1)...].prefix { if case .user = $0.kind { false } else { true } }
        return Answer(words: rows.compactMap { if case .agent(let text) = $0.kind { text } else { nil } }.joined(separator: " "),
                      isThere: rows.contains { if case .notice = $0.kind { false } else { true } },
                      hasSteps: rows.contains { if case .activity = $0.kind { true } else { false } }, end: rows.endIndex)
    }

    /// Both can be the same answer: one of them may have only its beginning.
    private static func isSame(_ one: Answer, _ other: Answer) -> Bool {
        let (one, other) = (plain(one.words), plain(other.words))
        return one.hasPrefix(other) || other.hasPrefix(one)
    }

    /// `its` is only the beginning of `ours`, or nothing.
    private static func isLess(_ its: Answer, than ours: Answer) -> Bool {
        guard its.isThere else { return ours.isThere }
        // (Two long answers that differ do so early, as a rule.)
        guard ours.words.utf8.count > its.words.utf8.count, plain(ours.words, first: 2000).hasPrefix(plain(its.words, first: 200).dropLast(2)) else { return false }
        let (its, ours) = (plain(its.words), plain(ours.words))
        return ours.count > its.count && ours.hasPrefix(its)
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

        /// It is `message` and, in the same words, `other` too.
        func holds(_ other: Message, after message: Message) -> Bool { words.dropFirst(message.words.count).contains(other.words) }
    }

    private static func message(told words: String, among all: [Message]) -> Message? {
        guard let told = Message(0, words) else { return nil }
        return all.first { $0.words == words } ?? all.filter { told.isSame(as: $0) }.max { $0.words.count < $1.words.count }
    }

    private static func plain(_ text: String, first: Int) -> String { plain(text.prefix(first)) }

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
                continuation.resume(returning: copy.flatMap { $0.entries.isEmpty ? nil : ChatCopy(entries: ProjectChatStore.mended($0.entries)) })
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
