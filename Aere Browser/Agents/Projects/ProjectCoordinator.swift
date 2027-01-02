//
//  ProjectCoordinator.swift
//  Aere Browser
//
//  (Agents redesign PR 4, 2026-12-14) A project's coordinator: one continuous agent chat per project (it replaces the
//  Lead), started on the first message with the project's coordinator agent and the same chat from then on. This file
//  holds what isn't a view:
//
//  - the cards Aere puts in the coordinator chat (`AgentPaneCard`): a thread started, a report, a permission question
//    of a thread ("Needs you · <thread>"), and a plan of threads to start. Cards are Aere's own rows: never sent to
//    the agent;
//  - `ProjectChatStore`: the coordinator's and every thread's transcript and session, kept on disk, so both survive a
//    quit (reopened with the agent's own session/load or Codex resume; otherwise the history shows and the agent
//    starts again with a summary as its first message);
//  - `ProjectCoordinator`: the things threads may do
//    without asking (per project and tool kind), permission cards kept in step with the threads' questions, and the
//    summaries;
//  - `ProjectMessageGuard`: limits on agents messaging each other.
//
//  Rules (owner): the coordinator never answers a permission question and a thread's message never counts as the
//  person's OK. Nothing here changes how a harness runs: Aere adds MCP tools and a skill only.
//

import AereAgentKit
import Foundation

// MARK: - Cards

/// One of Aere's cards in the coordinator chat.
nonisolated struct AgentPaneCard: Equatable, Codable, Sendable {
    struct PlanItem: Equatable, Codable, Sendable {
        var agent: AgentPaneAgentKind
        var title: String
        var task: String
        /// The thread it became ("t3"), once started.
        var started: String?
    }

    enum Kind: Equatable, Codable, Sendable {
        /// A thread started (by the coordinator, the person or a plan): a chip that opens it.
        case threadStarted(thread: UUID, label: String, agent: AgentPaneAgentKind, title: String)
        /// (2026-12-16) The coordinator wrote to a thread (message_thread): a quiet line in its own chat, never sent on.
        case asked(thread: UUID, name: String, text: String)
        /// (2026-12-17) The coordinator forwarded the person's own message to a thread: "Forwarded your message to t3 · …".
        case forwarded(thread: UUID, name: String)
        /// (2026-12-16) In a thread's own chat: it reported, at this time. A quiet line, never sent on.
        case reportedBack(at: Date)
        /// A thread's report.
        case report(thread: UUID?, from: String, text: String)
        /// A thread waits for the person: Allow once / Always allow in this project / Deny / View thread. `answer`
        /// says how it ended (nil: it still waits).
        case permission(thread: UUID, threadTitle: String, requestID: String, tool: String, toolKind: String,
                        offersAlways: Bool, answer: String?)
        /// The coordinator's plan (`propose_threads`): Start per thread, Start all.
        case plan(items: [PlanItem])
        /// (Coordinator inbox) A thread's turn ended without a `report` while the person wasn't watching it: its last
        /// words, so nothing a thread finished goes unseen. `how`: "Finished", "Failed", "Hit its limit" or
        /// `ProjectNoteLine.planDeclined`.
        case ended(thread: UUID?, from: String, text: String, how: String)
        /// (Away mode, 2026-12-22) What the project's threads worked on while Aere was in the background, in one line.
        case away(AwaySummary)
        /// (Away mode before 2026-12-22, in saved chats) The same as a list, one line for each event.
        case catchUp(lines: [String], away: String)
        /// (Decision cards) A thread's own question to the person ("Needs you · <thread>"): a button per choice and
        /// Skip when one choice answers it, else "Answer in thread"; View thread. `answer` says how it ended (nil: it
        /// still waits).
        case question(thread: UUID, threadTitle: String, requestID: String, question: AgentChatQuestion, answer: String?)
        /// (Agent experience PR C) An artifact this chat made or changed, or (in the coordinator chat) one of a thread's.
        case artifact(ArtifactCard)
        /// (PR MCP servers & skills) A Claude Code chat's folder has `.mcp.json` servers the person hasn't answered for:
        /// "Use these servers" / "Don't", asked before the agent starts, as Claude Code asks in Terminal. `answer`:
        /// "used" / "declined" (nil: it still waits).
        case projectServers(folder: String, servers: [ClaudeProjectServer], answer: String?)
        /// (Question card) In the chat that asked: what the person answered to `agent`'s questions, once all were asked.
        case answered(agent: String, answers: [Answered])
        /// (Agents set up their project, 2026-12-29) What this chat's agent changed about its project: a quiet line, with Undo while it is
        /// done. `record`: `ProjectChanges.Record` (nil: it is being made, or couldn't be).
        case projectChange(project: UUID, record: UUID?, words: String, state: AgentProjectChange.State)
    }

    /// One question and its answer, as the "You answered" card shows it.
    struct Answered: Equatable, Codable, Sendable {
        var topic: String
        /// What was picked or typed. Empty and not skipped: an answer that is never shown (a secret, an MCP server's form).
        var words: [String]
        var isSkipped: Bool

        var line: String { isSkipped ? "Skipped" : words.isEmpty ? "Answered (not shown)" : words.joined(separator: " · ") }
    }

    var id = UUID()
    var kind: Kind

    /// The thread it is about (an artifact's card and a plan stay when their thread is deleted).
    var thread: UUID? {
        switch kind {
        case .threadStarted(let thread, _, _, _), .asked(let thread, _, _), .forwarded(let thread, _),
             .permission(let thread, _, _, _, _, _, _),
             .question(let thread, _, _, _, _): thread
        case .report(let thread, _, _), .ended(let thread, _, _, _): thread
        case .reportedBack, .plan, .away, .catchUp, .artifact, .projectServers, .answered, .projectChange: nil
        }
    }

    /// The card once `key` was deleted for good; nil: nothing of it is left.
    func without(thread key: UUID) -> AgentPaneCard? {
        guard thread != key else { return nil }
        guard case .away(var summary) = kind else { return self }
        summary.parts.removeAll { $0.thread == key }
        var card = self
        card.kind = .away(summary)
        return summary.parts.isEmpty ? nil : card
    }

    var isWaiting: Bool {
        if case .permission(_, _, _, _, _, _, nil) = kind { return true }
        if case .question(_, _, _, _, nil) = kind { return true }
        if case .projectServers(_, _, nil) = kind { return true }
        return false
    }
}

// MARK: - Saved chats

/// A project chat kept on disk: the coordinator or a thread, its session and its transcript.
nonisolated struct ProjectChatRecord: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case coordinator, thread }

    struct Entry: Codable, Equatable, Sendable {
        /// user, agent, notice, activity, card
        var type: String
        var text: String
        var from: String?
        var problem: Bool?
        var card: AgentPaneCard?
        /// (2026-12-17, review) The coordinator's note with a forwarded message (agent-only; kept so a restarted thread
        /// keeps its task and its trust: a forward with a note isn't the person's word).
        var note: String?
        /// (Nightly SEC-G3) A user message's `AgentPaneEntry.typed`: what the person typed, when it holds pasted text.
        var typed: String?
        /// `AgentPaneEntry.foldsAnswer`.
        var folds: Bool?
        /// Optional reference to an earlier message in the same chat (`a6` Option A).
        var replyTo: AgentMessageReply?
    }

    /// The chat's `projectKey`.
    var key: UUID
    var projectID: UUID
    var role: Role
    var kind: AgentPaneAgentKind
    var sessionID: String?
    var cwd: String?
    var title: String?
    var number: Int?
    var startedByCoordinator = false
    /// (Review) Who started the thread; nil in records saved before (then `startedByCoordinator` says it).
    var origin: ProjectThreadOrigin?
    /// The person ended it, or (2026-12-16) it marked itself done or its pull request merged (a thread): listed under
    /// Resolved. A message to it reopens it.
    var resolved = false
    /// (2026-12-16) Why it is resolved, as its row says it ("Marked done", "PR #158 merged"); nil: the person resolved it.
    var resolvedNote: String?
    /// (2026-12-16, review) Pull requests (their URLs) that already resolved it once: reopened, it isn't resolved for
    /// them again.
    var settledPulls: [String]?
    /// (2026-12-22) A thread that finished while the person looked elsewhere, and that they haven't opened since: under Ready
    /// for review, also after a relaunch. Nil: seen (so is every thread saved before this was kept).
    var isUnseen: Bool?
    /// Pinned to the top of its project's thread list (optional for backwards compatibility with older saved records).
    var isPinned: Bool?
    /// Sessions this chat had before this one (its coordinator's agent was switched, or an agent couldn't reopen its own):
    /// they are deleted with it. Optional: chats saved before this was kept have none.
    var earlierSessions: [Session]?
    /// (Project models) The model the person picked in this thread's own box; nil: the project's model for threads.
    var pickedModel: String?
    /// Per-thread effort override (from `start_thread` or the thread's own effort chip); nil: the project's default.
    var pickedEffort: String?
    /// Exact model ID that `pickedEffort` is bound to (prevents applying across models sharing effort IDs).
    var pickedEffortModel: String?
    /// The branch of its own copy, on its row in Threads while that copy is there.
    var branch: String?
    /// The folders added to it (`AgentPaneChat.addedFolders`).
    var folders: [AgentChatFolder]?
    /// The folders behind the workbench of a thread that has several (`AgentChatWorkplace.realFolders`; nil in records saved before).
    var realFolders: [URL]?
    /// Cumulative normalized token totals for this chat (optional, backwards-compatible).
    var tokens: RemoteUsage.TokenTotals?
    /// Monotonic token ledger preserving session ID baseline so resuming never double-counts.
    var tokenLedger: AgentChatTokenLedger?
    /// Saved state of an in-progress `openForms` question run (Codex `request_user_input_async`).
    /// Sensitive answers (`question.hidesAnswer`) are always scrubbed before persistence.
    struct SavedOpenForm: Codable, Equatable, Sendable {
        var id: String
        var text: String
        var questions: [AgentChatQuestion]
        var answers: [[String]?]
        var askedIndices: [Int]
        var index: Int
        /// Index into `record.entries` of the agent message row marked `isOnCard` (nil if trimmed or unavailable).
        var entryIndex: Int?
    }

    /// Waiting `ask_person` questions still unanswered when the chat was saved (nil when none or resolved).
    var waitingQuestions: [AgentChatQuestion]? = nil
    /// Waiting `openForms` question runs still unanswered when the chat was saved (nil when none or resolved).
    var waitingForms: [SavedOpenForm]? = nil
    /// Exact queue order of waiting cards (`"q:<idx>"` for `waitingQuestions`, `"f:<idx>"` for `waitingForms`).
    var waitingOrder: [String]? = nil
    /// Original workbench folder layout (source paths, copy modes, subpaths, entry names) so reopening a finished multi-folder
    /// thread after its workbench is removed never substitutes the project's current folders, copy modes, or entry names.
    var workbenchLayout: [AgentChatWorkplace.Part]? = nil
    var updatedAt: Date
    var entries: [Entry] = []

    struct Session: Codable, Equatable, Sendable {
        var kind: AgentPaneAgentKind
        var id: String
    }

    /// This chat's sessions so far, oldest first.
    var allSessions: [Session] { (earlierSessions ?? []) + (sessionID.map { [Session(kind: kind, id: $0)] } ?? []) }

    static let maxEarlierSessions = 50
    static let maxEntries = 400
    static let maxEntryCharacters = 20_000
}

/// Project chats on disk: one JSON file each in `<storage>/Project Chats/`. Read once (off the main thread at launch);
/// written off the main thread.
@MainActor
enum ProjectChatStore {
    private(set) static var records: [UUID: ProjectChatRecord] = [:]
    private(set) static var isLoaded = false
    /// (Tests) Where the files go instead of the app's storage folder.
    static var folderOverride: URL?
    private static let queue = DispatchQueue(label: "aere.projectChats", qos: .utility)

    static var folder: URL {
        folderOverride ?? AereLaunchOptions.current.isolatedStorageRoot.appendingPathComponent("Project Chats", isDirectory: true)
    }

    /// Reads every file (off the main thread), then redraws.
    static func load() {
        guard !isLoaded, loading == nil else { return }
        let folder = folder
        loading = Task { @MainActor in
            let found = await Task.detached(priority: .userInitiated) { readAll(in: folder) }.value
            loading = nil
            guard !isLoaded else { return }
            for record in found where records[record.key] == nil && !removedProjects.contains(record.projectID)
                && !removedThreads.contains(record.key) {
                records[record.key] = record
            }
            isLoaded = true
            ProjectSpaces.changed()
        }
    }

    private static var loading: Task<Void, Never>?

    /// (PR 97 review) Waits for the launch-time read (off the main thread): a project opened right away must find its
    /// coordinator chat, not start a second one.
    static func waitUntilLoaded() async {
        guard !isLoaded else { return }
        load()
        await loading?.value
    }

    /// (Tests) Reads every file now.
    static func loadNow() {
        loading?.cancel()
        loading = nil
        records = [:]
        for record in readAll(in: folder) { records[record.key] = record }
        isLoaded = true
    }

    nonisolated private static func readAll(in folder: URL) -> [ProjectChatRecord] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard var record = (try? Data(contentsOf: file)).flatMap({ try? decoder.decode(ProjectChatRecord.self, from: $0) }) else { return nil }
            record.entries = mended(record.entries)
            return record
        }
    }

    static func record(_ key: UUID) -> ProjectChatRecord? { records[key] }

    static var keys: Set<UUID> { Set(records.keys) }

    static func records(in projectID: UUID) -> [ProjectChatRecord] {
        records.values.filter { $0.projectID == projectID }.sorted { ($0.number ?? 0, $0.updatedAt) < ($1.number ?? 0, $1.updatedAt) }
    }

    static func coordinatorRecord(in projectID: UUID) -> ProjectChatRecord? {
        records.values.filter { $0.projectID == projectID && $0.role == .coordinator && !ProjectDeletion.isHidden(thread: $0.key) }
            .max { $0.updatedAt < $1.updatedAt }
    }

    /// The highest thread number a saved thread of the project has (numbers are never reused).
    static func maxNumber(in projectID: UUID) -> Int {
        records.values.filter { $0.projectID == projectID }.compactMap(\.number).max() ?? 0
    }

    static func save(_ record: ProjectChatRecord) {
        // (a deleted project's chat, or a deleted thread, closing)
        guard !removedProjects.contains(record.projectID), !removedThreads.contains(record.key) else { return }
        records[record.key] = record
        let file = folder.appendingPathComponent("\(record.key.uuidString).json")
        let folder = folder
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(record) else { return }
            // (Nightly SEC-C7) Whole transcripts: only the person's account may read them, as other agent stores.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    static func remove(_ key: UUID) {
        records[key] = nil
        let file = folder.appendingPathComponent("\(key.uuidString).json")
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// (Agent experience PR B) A thread the person deleted: its saved chat goes, and nothing saves it again.
    static func removeThread(_ key: UUID) {
        removedThreads.insert(key)
        remove(key)
        AgentPaneMediaDesk.forget([key])
        EarlierChats.forget([key])
    }

    /// Threads deleted while Aere runs.
    private static var removedThreads: Set<UUID> = []

    /// Every saved chat of a project (the project was deleted).
    /// (PR 97 review) Also the files not read yet (a delete during the launch read), and nothing of it is saved again.
    static func removeAll(in projectID: UUID) {
        removedProjects.insert(projectID)
        let keys = records.values.filter { $0.projectID == projectID }.map(\.key)
        AgentPaneMediaDesk.forget(keys)
        MacTerminals.shared.closeAll(in: [], project: projectID)
        EarlierChats.forget(keys)
        for record in records.values where record.projectID == projectID { remove(record.key) }
        let folder = folder, media = AgentPaneMediaDesk.rootFolder, earlier = EarlierChats.folder
        queue.async {
            let unread = readAll(in: folder).filter { $0.projectID == projectID }.map(\.key)
            for key in unread {
                try? FileManager.default.removeItem(at: media.appendingPathComponent(key.uuidString))
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(key.uuidString).json"))
            }
            if !unread.isEmpty { EarlierChats.erase(Set(unread), in: earlier) }
        }
    }

    /// Projects deleted while Aere runs.
    private static var removedProjects: Set<UUID> = []

    /// (Tests) Waits for the writes so far.
    nonisolated static func flush() async {
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    /// Waits, blocking, for the writes queued so far (at quit, so a delete is really done; and for tests' teardown).
    nonisolated static func flushNow() {
        queue.sync {}
    }

    static func resetForTests() {
        records = [:]
        isLoaded = true
    }

    // MARK: Entries

    private static let trimmedStart = "Earlier messages aren't kept: "
    static let trimmedNotice = trimmedStart + "Aere keeps the last \(ProjectChatRecord.maxEntries) of a project chat."

    /// Also one saved when it kept fewer.
    static func isTrimmedNotice(_ text: String) -> Bool { text.hasPrefix(trimmedStart) }

    /// Maps an in-memory entry ID to its saved index in `stored(entries, limit:)`, or nil if trimmed out.
    static func storedEntryIndex(for entryID: Int, in entries: [AgentPaneEntry], limit: Int = ProjectChatRecord.maxEntries) -> Int? {
        let isTrimmed = entries.count > limit || entries.contains { if case .notice(let text, _) = $0.kind { isTrimmedNotice(text) } else { false } }
        let headCount = isTrimmed ? 1 : 0
        let kept = entries.suffix(limit - headCount).filter { entry in
            if case .notice(let text, _) = entry.kind { !isTrimmedNotice(text) } else { true }
        }
        guard let offset = kept.firstIndex(where: { $0.id == entryID }) else { return nil }
        return headCount + offset
    }

    static func stored(_ entries: [AgentPaneEntry], limit: Int = ProjectChatRecord.maxEntries) -> [ProjectChatRecord.Entry] {
        // (PR 97 review) Past the cap, the oldest go, and the chat says so where they were.
        let isTrimmed = entries.count > limit || entries.contains { if case .notice(let text, _) = $0.kind { isTrimmedNotice(text) } else { false } }
        let head: [ProjectChatRecord.Entry] = isTrimmed ? [.init(type: "notice", text: trimmedNotice, problem: false)] : []
        let kept = entries.suffix(limit - head.count).filter { entry in
            if case .notice(let text, _) = entry.kind { !isTrimmedNotice(text) } else { true }
        }
        // Remap surviving reply target IDs to their new stored indices; mark discarded targets non-navigable.
        let idMap = Dictionary(uniqueKeysWithValues: kept.enumerated().map { ($0.element.id, head.count + $0.offset) })
        return head + kept.map { entry in
            func clip(_ text: String) -> String { String(text.prefix(ProjectChatRecord.maxEntryCharacters)) }
            switch entry.kind {
            case .user(let text, _):
                let remappedReply: AgentMessageReply? = entry.replyTo.map { reply in
                    var safe = reply.sanitized()
                    safe.messageID = idMap[safe.messageID] ?? AgentMessageReply.discardedMessageID
                    return safe
                }
                return .init(type: "user", text: clip(text), from: entry.from, note: entry.note.map(clip),
                             typed: entry.typed.map(clip), folds: entry.foldsAnswer ? true : nil, replyTo: remappedReply)
            case .agent(let text): return .init(type: "agent", text: clip(text))
            case .notice(let text, let problem): return .init(type: "notice", text: clip(text), problem: problem)
            case .activity(let activity):
                if activity.isRunning {
                    var stopped = activity
                    stopped.stop(interrupted: true)
                    return .init(type: "activity", text: stopped.summary)
                }
                return .init(type: "activity", text: activity.summary)
            case .card(let card): return .init(type: "card", text: "", card: card)
            }
        }
    }

    /// What the line of a saved tool trail starts with.
    nonisolated static let savedStepsPrefix = "Earlier: "

    /// An answer that was saved in pieces is one again (`AgentChatPieces`).
    nonisolated static func mended(_ stored: [ProjectChatRecord.Entry]) -> [ProjectChatRecord.Entry] {
        let rows = stored.map { entry -> AgentChatPieces.Row in
            switch entry.type {
            case "agent": .answer(entry.text)
            case "user": .message
            default: isOnlyAThought(entry) ? .thought : .other
            }
        }
        let groups = AgentChatPieces.joined(rows, most: ProjectChatRecord.maxEntryCharacters)
        var idMap: [Int: Int] = [:]
        idMap.reserveCapacity(stored.count)
        for (newIndex, pieces) in groups.enumerated() {
            for oldIndex in pieces { idMap[oldIndex] = newIndex }
        }
        return groups.map { pieces in
            var entry = stored[pieces[0]]
            if pieces.count > 1 { entry.text = pieces.map { stored[$0].text }.joined() }
            if var reply = entry.replyTo?.sanitized() {
                reply.messageID = idMap[reply.messageID] ?? AgentMessageReply.discardedMessageID
                entry.replyTo = reply
            }
            return entry
        }
    }

    /// "Thought 1 s", as it was saved, or saved again since.
    private nonisolated static func isOnlyAThought(_ entry: ProjectChatRecord.Entry) -> Bool {
        guard entry.type == "activity" || entry.type == "notice" else { return false }
        let line = entry.text.hasPrefix(savedStepsPrefix) ? entry.text.dropFirst(savedStepsPrefix.count) : entry.text[...]
        guard line.hasPrefix("Thought "), line.hasSuffix(" s") else { return false }
        return Int(line.dropFirst(8).dropLast(2)) != nil
    }

    /// Saved entries as transcript rows (a tool trail comes back as its one-line summary).
    static func kinds(_ stored: [ProjectChatRecord.Entry]) -> [(kind: AgentPaneEntry.Kind, from: String?, note: String?, typed: String?, folds: Bool, replyTo: AgentMessageReply?)] {
        typealias RestoredRow = (kind: AgentPaneEntry.Kind, from: String?, note: String?, typed: String?, folds: Bool, replyTo: AgentMessageReply?)
        var kept: [(oldIndex: Int, row: RestoredRow)] = []
        kept.reserveCapacity(stored.count)
        for (oldIndex, entry) in stored.enumerated() {
            switch entry.type {
            case "user":
                kept.append((oldIndex, (.user(text: entry.text, context: nil), entry.from, entry.note, entry.typed, entry.folds == true, entry.replyTo)))
            case "agent":
                kept.append((oldIndex, (.agent(text: entry.text), nil, nil, nil, false, nil)))
            case "notice":
                kept.append((oldIndex, (.notice(text: entry.text, isProblem: entry.problem ?? false), nil, nil, nil, false, nil)))
            case "activity":
                if !entry.text.isEmpty {
                    let text = entry.text == "Working…" ? "Stopped" : entry.text
                    kept.append((oldIndex, (.notice(text: "\(savedStepsPrefix)\(text)", isProblem: false), nil, nil, nil, false, nil)))
                }
            case "card":
                if let card = entry.card {
                    kept.append((oldIndex, (.card(card), nil, nil, nil, false, nil)))
                }
            default:
                break
            }
        }
        var idMap: [Int: Int] = [:]
        idMap.reserveCapacity(kept.count)
        for (newIndex, item) in kept.enumerated() {
            idMap[item.oldIndex] = newIndex
        }
        return kept.map { item in
            var row = item.row
            if var reply = row.replyTo?.sanitized() {
                reply.messageID = idMap[reply.messageID] ?? AgentMessageReply.discardedMessageID
                row.replyTo = reply
            }
            return row
        }
    }
}

// MARK: - The coordinator

@MainActor
enum ProjectCoordinator {
    static let allowedKey = "aere.projects.allowedWithoutAsking"
    /// Rules granted from a phone/remote device that must recheck resolved project/thread roots on every reuse.
    static let phoneScopedAllowedKey = "aere.projects.phoneScopedAllowed"

    /// A deleted project's settings: its "without asking" rules and its models.
    static func forget(_ projectID: UUID) {
        for key in [allowedKey, phoneScopedAllowedKey, ProjectModels.key, ProjectModels.effortsKey] {
            guard var all = AereSettings.shared.defaults.dictionary(forKey: key), all[projectID.uuidString] != nil else { continue }
            all[projectID.uuidString] = nil
            AereSettings.shared.defaults.set(all, forKey: key)
        }
    }

    static func phoneScopedRules(in projectID: UUID) -> Set<String> {
        Set((AereSettings.shared.defaults.dictionary(forKey: phoneScopedAllowedKey)?[projectID.uuidString] as? [String]) ?? [])
    }

    private static func setPhoneScopedRules(_ set: Set<String>, in projectID: UUID) {
        var all = AereSettings.shared.defaults.dictionary(forKey: phoneScopedAllowedKey) ?? [:]
        all[projectID.uuidString] = set.isEmpty ? nil : Array(set)
        AereSettings.shared.defaults.set(all, forKey: phoneScopedAllowedKey)
    }

    // MARK: Allowed without asking (the project's settings)

    /// What threads of `projectID` may do without asking (the person picked "Always allow in this project"): rules,
    /// each a low-risk tool kind (`read`, `search`, `edit`) or one exact command (`execute:<command>`). Kept by Aere
    /// only: the agent is always answered "allow once", so taking a rule back works at once.
    static func allowedKinds(in projectID: UUID) -> [String] {
        (AereSettings.shared.defaults.dictionary(forKey: allowedKey)?[projectID.uuidString] as? [String]) ?? []
    }

    /// (PR 97 review) The kinds a project-wide rule may name. Never `fetch`, `delete`, `move`, `switch_mode`, `think`,
    /// `other` or MCP tools; `execute` only as one exact command.
    static let lowRiskKinds: Set<String> = ["read", "search", "edit"]

    /// Separates a command rule's command from the folder it runs in ("execute:<command><sep><cwd>").
    static let folderSeparator = "\u{1F}"

    /// (Project memory, 2026-12-17) Aere's own `memory` tool: an agent that asks before every MCP call (Antigravity)
    /// would ask for each note. It only reads and writes the project's memory, so the person may let threads use it
    /// without asking, even after another agent's message (a background tidy can't save without it there).
    static let memoryRule = "aere:memory"
    /// Aere's own project coordination tools (never `project_setup`, never browser tools, never cross-project
    /// `message_thread(project:)`, never external MCP servers). Allowed in both coordinator and threads when granted.
    static let projectToolsRule = "aere:project"
    static let ownToolRules: Set<String> = [memoryRule, projectToolsRule]
    static let safeProjectTools: Set<String> = [
        "list_threads", "read_thread", "read_reports",
        "start_thread", "message_thread", "propose_threads", "resolve_thread",
        "ask_coordinator", "report", "ask_person", ProjectMCPTools.notifyTool,
        "create_artifact", "update_artifact", "edit_artifact", "read_artifact", "list_artifacts",
        EarlierChatTool.name,
    ]

    static func isValidRule(_ rule: String) -> Bool {
        if lowRiskKinds.contains(rule) || ownToolRules.contains(rule) { return true }
        guard rule.hasPrefix("execute:") else { return false }
        let command = rule.dropFirst("execute:".count)
        return !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && command.count <= 1000
    }

    /// The input fields a command rule may be made from: anything else (sandbox switches, escalation, background runs)
    /// means no rule, so the person is asked each time. Antigravity's benign metadata fields are allowed; `BypassSandbox`
    /// is checked separately and only passes when it is explicitly JSON boolean `false`. `IsDaemon` is never allowed.
    private static let plainCommandFields: Set<String> = [
        "command", "cmd", "CommandLine", "cwd", "description", "timeout",
        "WaitMsBeforeAsync", "toolSummary", "NotificationTimeoutSeconds", "BypassSandbox",
    ]

    /// (PR 97 review) The exact command an `execute` call runs, with the folder it runs in when the harness says, as
    /// one rule key; nil when the harness's input doesn't give it as a structured field (a free-text reason is never
    /// taken for the command).
    static func command(of call: AgentChatToolCall) -> String? {
        guard !call.detailIsReason, let detail = call.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty,
              let data = detail.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: plainCommandFields) else { return nil }
        func isJSONBool(_ value: Any) -> Bool { CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() }
        func isJSONNumber(_ value: Any) -> Bool {
            let id = CFGetTypeID(value as CFTypeRef)
            return id == CFNumberGetTypeID() && id != CFBooleanGetTypeID()
        }
        if let bypass = object["BypassSandbox"] {
            guard isJSONBool(bypass), (bypass as? Bool) == false else { return nil }
        }
        for key in ["cwd", "description", "toolSummary"] {
            if let value = object[key], !(value is String) { return nil }
        }
        for key in ["timeout", "WaitMsBeforeAsync", "NotificationTimeoutSeconds"] {
            if let value = object[key], !isJSONNumber(value) { return nil }
        }
        var found: [String] = []
        for key in ["command", "cmd", "CommandLine"] {
            guard let raw = object[key] else { continue }
            if let text = raw as? String {
                found.append(text)
            } else if let parts = raw as? [String],
                      let json = try? JSONSerialization.data(withJSONObject: parts), let text = String(data: json, encoding: .utf8) {
                found.append(text)  // an argument list stays a list: ["ls","a b"] isn't ["ls","a","b"]
            } else {
                return nil
            }
        }
        guard let command = found.first, found.allSatisfy({ $0 == command }),
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.contains(folderSeparator) else { return nil }
        if let cwd = object["cwd"] as? String, !cwd.isEmpty { return command + folderSeparator + cwd }
        return command
    }

    /// Whether `path` resolves inside one of `project`'s folders or `chat`'s own working folder.
    static func isFolderInProject(_ path: String, chat: AgentPaneChat, project: UUID) -> Bool {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return false }
        var folders = (AereProjects.project(project)?.folders ?? []).map(\.path)
        if let own = chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path { folders.append(own) }
        let roots = projectRoots(folders)
        guard !roots.isEmpty else { return false }
        return isCovered(resolved(path), by: roots, protectingConfig: false)
    }

    /// Whether `call`'s effective command folder (structured `cwd`, leading `cd <abs>` named folder, or `chat`'s
    /// working folder) resolves inside `project`'s folders or `chat`'s own working folder.
    static func isCommandInProject(_ call: AgentChatToolCall, in chat: AgentPaneChat, project: UUID) -> Bool {
        guard let command = command(of: call) else { return false }
        if let cut = command.range(of: folderSeparator) {
            let cmdText = String(command[..<cut.lowerBound])
            let cwd = String(command[cut.upperBound...])
            guard isFolderInProject(cwd, chat: chat, project: project) else { return false }
            if let named = ProjectShellPlace.startFolder(of: cmdText),
               !isFolderInProject(named, chat: chat, project: project) { return false }
            return true
        }
        if let named = ProjectShellPlace.startFolder(of: command) {
            return isFolderInProject(named, chat: chat, project: project)
        }
        guard let folder = chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path else { return false }
        return isFolderInProject(folder, chat: chat, project: project)
    }

    /// Whether `call` is one of Aere's own safe project tools (never `project_setup`, never cross-project
    /// `message_thread(project:)`, never `resolve_thread(stop: true)`, never spoofed shell commands or external MCP servers).
    private static func isSafeProjectTool(_ call: AgentChatToolCall) -> Bool {
        guard let parsed = AgentPanePermissionText.aereToolCall(call), safeProjectTools.contains(parsed.tool) else { return false }
        if call.kind.lowercased() == "execute", AgentPanePermissionText.mcpEnvelope(call) == nil { return false }
        if parsed.tool == "message_thread" {
            // Fail closed on any `project` key (including null/empty) or unparsed arguments in the title.
            if parsed.arguments.keys.contains("project") { return false }
        }
        if parsed.tool == "resolve_thread", let stop = parsed.arguments["stop"] {
            guard CFGetTypeID(stop as CFTypeRef) == CFBooleanGetTypeID(), (stop as? Bool) == false else { return false }
        }
        return true
    }

    /// The rule "Always allow in this project" would add for `request`, or nil when none may be added for it.
    /// (SEC-C6, Sanskar 2026-12-15) With `chat`, a command whose input names no folder (Claude Code's never does) is
    /// tied to the folder the thread works in, so the rule holds only there; with no folder known there is no rule.
    /// Rules saved before this (a command with no folder) no longer match, so those commands are asked again.
    /// (2026-12-29) Such a command only while the agent's shell is known to be in that folder (`ProjectShellPlace`), and no
    /// helper's: that one may have a folder of its own.
    static func rule(for request: AgentChatPermissionRequest, in chat: AgentPaneChat? = nil) -> String? {
        // More than the person would see in the rule — checked first so nothing bypasses it.
        if request.toolCall.goesFurther { return nil }
        if AgentPanePermissionText.aereTool(request.toolCall) == ProjectMemoryTool.name { return memoryRule }
        if isSafeProjectTool(request.toolCall) { return projectToolsRule }
        let kind = request.toolCall.kind
        if lowRiskKinds.contains(kind) { return kind }
        if kind == "execute", var command = command(of: request.toolCall) {
            if let chat {
                // A folder named relatively (".", "src") would hold in every thread's folder: no rule, so it is asked.
                if let cut = command.range(of: folderSeparator) {
                    guard command[cut.upperBound...].hasPrefix("/") else { return nil }
                    return isValidRule("execute:" + command) ? "execute:" + command : nil
                }
                guard let folder = chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path, !folder.isEmpty,
                      !folder.contains(folderSeparator), request.toolCall.helper == nil,
                      !chat.shellPlace.mayHaveLeft(besides: request.toolCall.id) || ProjectShellPlace.namesItsFolder(command) else { return nil }
                command += folderSeparator + folder
            }
            let rule = "execute:" + command
            return isValidRule(rule) ? rule : nil
        }
        return nil
    }

    /// `place`: where it was in the list (Undo). `phoneScoped`: records that the rule must recheck resolved project/thread roots on reuse.
    static func allow(_ kind: String, in projectID: UUID, at place: Int? = nil, phoneScoped: Bool = false) {
        guard isValidRule(kind) else { return }
        if phoneScoped {
            var scoped = phoneScopedRules(in: projectID)
            scoped.insert(kind)
            setPhoneScopedRules(scoped, in: projectID)
        }
        var list = allowedKinds(in: projectID)
        guard !list.contains(kind) else { return }
        list.insert(kind, at: min(place ?? list.count, list.count))
        setAllowed(list, in: projectID)
    }

    static func revoke(_ kind: String, in projectID: UUID) {
        var scoped = phoneScopedRules(in: projectID)
        if scoped.remove(kind) != nil { setPhoneScopedRules(scoped, in: projectID) }
        setAllowed(allowedKinds(in: projectID).filter { $0 != kind }, in: projectID)
    }

    private static func setAllowed(_ list: [String], in projectID: UUID) {
        var all = AereSettings.shared.defaults.dictionary(forKey: allowedKey) ?? [:]
        all[projectID.uuidString] = list.isEmpty ? nil : list
        AereSettings.shared.defaults.set(all, forKey: allowedKey)
        ProjectSpaces.changed()
    }

    /// "Edit files", "Run commands"… (a tool kind in plain words).
    static func kindName(_ kind: String) -> String {
        if kind.hasPrefix("execute:") {
            let parts = kind.dropFirst(8).components(separatedBy: folderSeparator)
            let run = "Run `\(AgentAttentionCaption.singleLine(parts[0], limit: 80))`"
            return parts.count > 1 ? run + " in \(AgentAttentionCaption.singleLine(parts[1], limit: 60))" : run
        }
        return switch kind {
        case "edit": "Edit files"
        case "delete": "Delete files"
        case "move": "Move files"
        case "execute": "Run commands"
        case "read": "Read files"
        case "search": "Search files"
        case "fetch": "Fetch from the web"
        case "mcp": "Use tools"
        case RemoteHostCard.planKind: "Approve its plan"
        case RemoteHostCard.heldKind: "Held back"
        case RemoteHostCard.machineKind: "Another Mac"
        case memoryRule: "Use the project’s memory"
        case projectToolsRule: "Use this project’s Aere tools"
        case "", "other": "Other actions"
        default: kind.prefix(1).uppercased() + kind.dropFirst()
        }
    }

    /// The option a chat's question is answered with on its own, when the person said this project may do that without
    /// asking. (Review) Always the agent's allow-once option, so Aere stays the one gate and taking it back (in
    /// the project's settings ▸ Allowed) works at once. Nil: the person is asked. Applies to both coordinators and threads.
    static func standingAnswer(for request: AgentChatPermissionRequest, in chat: AgentPaneChat) -> String? {
        guard !request.isHeld, request.machine == nil, let project = chat.projectSpaceID, let rule = rule(for: request, in: chat),
              allowedKinds(in: project).contains(rule), holds(rule, in: chat) else { return nil }
        // (Project memory & project tools) These apply in both coordinator and thread turns — even when woken by an
        // Aere thread-update note or a coordinator-assigned task — once the person explicitly grants them, because
        // otherwise every Antigravity coordination call asks. Destructive/cross-boundary calls (`project_setup`,
        // `resolve_thread(stop: true)`, cross-project `message_thread(project:)`, external MCP servers, `goesFurther`)
        // are excluded in `rule(for:)`; file and command rules require `latestMessageIsThePersons` in both coordinators
        // and threads.
        if ownToolRules.contains(rule) { return request.options.first { $0.kind == "allow_once" }?.id }
        // (PR 97 review) A rule holds only while the chat works on the person's own words (its latest message is
        // theirs, not an agent's). (SEC-C6) Command rules too, not only kind rules.
        guard chat.latestMessageIsThePersons else { return nil }
        if rule.hasPrefix("execute:") {
            // Phone-created command rules retain the original path spelling and recheck resolved project/thread roots on every reuse.
            if phoneScopedRules(in: project).contains(rule) {
                guard isCommandInProject(request.toolCall, in: chat, project: project) else { return nil }
            }
        } else {
            // A kind rule also only for files inside the project's folders or the thread's own.
            guard touchesOnlyProjectFiles(request.toolCall, chat: chat, project: project) else { return nil }
        }
        return request.options.first { $0.kind == "allow_once" }?.id
    }

    /// (2026-12-29) A thread that the person set to only read or plan gets no yes to a change or a command from a rule made
    /// in another one.
    private static func holds(_ rule: String, in chat: AgentPaneChat) -> Bool {
        !chat.onlyReads || ["read", "search", memoryRule].contains(rule)
    }

    /// Shared eligibility check for offering "Always allow in this project" across Mac local, Mac remote, and iPhone.
    /// Retains genuine safety guards only: refuses truncated payloads (`isInputCut` / `areChangesCut`) where the person
    /// cannot inspect the full command or diff being permanently allowed, plans, questions, reviewer-held actions,
    /// cross-machine grants, and reserved option ID collisions.
    static func offersAlwaysInProject(_ request: AgentChatPermissionRequest, in chat: AgentPaneChat) -> Bool {
        guard request.question == nil,
              request.toolCall.plan == nil,
              !request.toolCall.isInputCut,
              !request.toolCall.areChangesCut,
              !request.isHeld,
              request.machine == nil,
              !request.options.contains(where: { $0.id == RemoteAsk.alwaysInProjectID }),
              chat.projectSpaceID != nil else { return false }
        return wouldHold(request, in: chat)
    }

    /// (PR 97 review) Whether "Always allow in this project" would hold for `request` once its rule is saved: the
    /// card offers it only then.
    /// `whoeverWroteLast`: as if the person had written last (why a card has no Always allow).
    static func wouldHold(_ request: AgentChatPermissionRequest, in chat: AgentPaneChat, whoeverWroteLast: Bool = false) -> Bool {
        // (What the agent's own reviewer refused is allowed one by one.)
        guard !request.isHeld, request.machine == nil, let project = chat.projectSpaceID, let rule = rule(for: request, in: chat),
              request.options.contains(where: { $0.kind == "allow_once" }), holds(rule, in: chat) else { return false }
        if ownToolRules.contains(rule) { return true }
        guard whoeverWroteLast || chat.latestMessageIsThePersons else { return false }
        if rule.hasPrefix("execute:") {
            // One that leaves the folder itself would be asked about again the next time.
            guard let command = command(of: request.toolCall), !command.contains(folderSeparator) else { return true }
            return ProjectShellPlace.namesItsFolder(command)
                || !ProjectShellPlace.leaves(request.toolCall, folder: chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path)
        }
        return touchesOnlyProjectFiles(request.toolCall, chat: chat, project: project)
    }

    /// (2026-12-17) Why a thread's waiting permission card offers no "Always allow in this project" when it would if the
    /// person had written last (another agent's message came after theirs); nil otherwise.
    static func alwaysWithheld(thread key: UUID, requestID: String) -> String? {
        guard let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }),
              !chat.latestMessageIsThePersons,
              let request = chat.permissionQueue.first(where: { $0.id == requestID }), request.question == nil,
              wouldHold(request, in: chat, whoeverWroteLast: true) else { return nil }
        let last = chat.newestMessage
        if last?.from == AgentPaneChat.forwardedSource {
            return "Your message came with a note from the coordinator, so there's no Always allow."
        }
        return last?.from == "the coordinator"
            ? "Asked after a message from the coordinator, not you, so there's no Always allow."
            : "Asked after a message that wasn't yours, so there's no Always allow."
    }

    /// The input fields that name the files a read, search or edit works on.
    private static let pathFields = ["path", "file_path", "filePath", "notebook_path", "directory", "dir"]

    /// Whether every file the call works on is inside the thread's working folder or one of the project's folders,
    /// links followed. A call that names no file (the harness gives no locations and its input no path) is asked.
    static func touchesOnlyProjectFiles(_ call: AgentChatToolCall, chat: AgentPaneChat, project: UUID) -> Bool {
        var folders = (AereProjects.project(project)?.folders ?? []).map(\.path)
        if let own = chat.sessionWorkingFolder ?? chat.workplace.workingFolder?.path { folders.append(own) }
        let roots = projectRoots(folders)
        guard !roots.isEmpty else { return false }
        let readOnly = call.kind == "read" || call.kind == "search"
        var paths = call.paths + call.diffs.map(\.path)
        if paths.isEmpty, !call.detailIsReason, let detail = call.detail, let data = detail.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            paths = pathFields.compactMap { object[$0] as? String } + ((object["paths"] as? [String]) ?? [])
        }
        guard !paths.isEmpty else { return false }
        return paths.allSatisfy { path in
            guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return false }
            return isCovered(resolved(path), by: roots, protectingConfig: !readOnly)
        }
    }

    /// (Nightly SEC-C1) The folders a project-wide rule may cover, links followed. Only real, absolute folders count
    /// (an empty or relative one would match anything), and never /, the home folder or a folder holding it (its
    /// shell, harness and login settings are there).
    static func projectRoots(_ folders: [String], home: String = NSHomeDirectory()) -> [String] {
        let home = resolved(home)
        // Compared without case: macOS disks usually ignore it, so /users/me is the home folder too.
        let homeKey = home.lowercased()
        return folders.filter { $0.hasPrefix("/") }.map(resolved).filter { root in
            let key = root.lowercased()
            return !root.isEmpty && root != "/" && key != homeKey && !homeKey.hasPrefix(key + "/")
        }
    }

    /// Agent instruction and config files a project-wide rule never covers (they change how an agent works).
    /// Compared without case (macOS folders usually ignore it).
    static let protectedFileNames: Set<String> = ["claude.md", "claude.local.md", "agents.md", "agent.md", "gemini.md",
                                                  "opencode.json", "opencode.jsonc", "agents.override.md"]

    /// (Nightly SEC-C1) Whether `full` (a resolved path) is inside one of `roots` and, for a change
    /// (`protectingConfig`), isn't a protected file: nothing under a folder or file whose name starts with "." (.git,
    /// .claude, .codex, .mcp.json, .vscode…: they run code or change how an agent works), and no known agent config
    /// file. Changes to those are asked each time.
    static func isCovered(_ full: String, by roots: [String], protectingConfig: Bool = true) -> Bool {
        guard !full.isEmpty else { return false }
        let fullKey = full.lowercased()
        return roots.contains { root in
            let rootKey = root.lowercased()
            guard fullKey == rootKey || fullKey.hasPrefix(rootKey + "/") else { return false }
            guard protectingConfig else { return true }
            let rest = fullKey.dropFirst(rootKey.count).split(separator: "/").map(String.init)
            if rest.contains(where: { $0.hasPrefix(".") }) { return false }
            return !protectedFileNames.contains(rest.last?.lowercased() ?? "")
        }
    }

    /// The path with every link followed; for a file that doesn't exist yet, its deepest existing folder's real path
    /// plus the rest (`..` in the rest makes it unresolvable: nothing then matches).
    static func resolved(_ path: String) -> String {
        var url = URL(fileURLWithPath: path)
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            // (Nightly review) A link whose target doesn't exist yet: writing through it would create a file anywhere.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { return "" }
            rest.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        if rest.contains("..") { return "" }
        var real = url.resolvingSymlinksInPath().path
        if real.hasSuffix("/"), real != "/" { real.removeLast() }
        return rest.isEmpty ? real : (real == "/" ? "" : real) + "/" + rest.joined(separator: "/")
    }

    // MARK: Permission cards

    /// "<thread key>|<request id>" → the card showing it in the coordinator chat.
    private static var permissionCards: [String: (coordinator: UUID, card: UUID)] = [:]
    /// How a question ended, as the card says it ("Allowed once"…), by the same key.
    private static var answers: [String: String] = [:]

    private static func cardKey(_ chat: AgentPaneChat, _ requestID: String) -> String { "\(chat.projectKey.uuidString)|\(requestID)" }

    /// A thread's questions changed: the coordinator chat gets a card for each new one; cards of questions that were
    /// answered (anywhere: the thread, the card, the Tabs side) or dropped say how they ended.
    static func permissionsChanged(_ thread: AgentPaneChat) {
        guard let project = thread.projectSpaceID, !thread.isCoordinator else { return }
        let waiting = Set(thread.permissionQueue.map { cardKey(thread, $0.id) })
        let prefix = thread.projectKey.uuidString + "|"
        // (Away mode) A new question notifies at once while Aere is in the background; an answered one's goes.
        for request in thread.permissionQueue {
            ProjectInbox.questionWaiting(thread, request)
        }
        for key in ProjectInbox.notifiedQuestions(of: thread) where !waiting.contains(key) {
            ProjectInbox.questionDone(thread, requestID: String(key.dropFirst(prefix.count)))
        }
        for (key, ref) in permissionCards where key.hasPrefix(prefix) && !waiting.contains(key) {
            permissionCards[key] = nil
            let answer = answers.removeValue(forKey: key) ?? "Answered"
            // (Review) After a coordinator agent switch the card lives on in the new coordinator chat.
            guard let coordinator = ProjectSpaces.allChats.first(where: { $0.projectKey == ref.coordinator && $0.phase != .closed })
                    ?? ProjectSpaces.coordinator(in: project).flatMap({ $0.card(ref.card) == nil ? nil : $0 }) else { continue }
            coordinator.updateCard(ref.card) { card in
                if case .permission(let t, let title, let request, let tool, let kind, let always, nil) = card.kind {
                    card.kind = .permission(thread: t, threadTitle: title, requestID: request, tool: tool, toolKind: kind,
                                            offersAlways: always, answer: answer)
                }
                if case .question(let t, let title, let request, let question, nil) = card.kind {
                    card.kind = .question(thread: t, threadTitle: title, requestID: request, question: question, answer: answer)
                }
            }
        }
        // (Coordinator inbox) No coordinator chat to show it in yet: the threads panel's Needs you shows the question,
        // and its card is made once the coordinator chat is there (`ProjectInbox.coordinatorReady`).
        guard let coordinator = ProjectInbox.liveCoordinator(in: project) else { return }
        for request in thread.permissionQueue where permissionCards[cardKey(thread, request.id)] == nil {
            if let question = request.question {
                // (Decision cards) The agent's own question: its choices, never its secret.
                let card = AgentPaneCard(kind: .question(thread: thread.projectKey, threadTitle: threadLabel(thread), requestID: request.id,
                                                         question: question, answer: nil))
                permissionCards[cardKey(thread, request.id)] = (coordinator.projectKey, card.id)
                coordinator.appendCard(card)
                continue
            }
            let card = AgentPaneCard(kind: .permission(
                thread: thread.projectKey, threadTitle: threadLabel(thread), requestID: request.id,
                tool: needsYouTool(request.toolCall),
                toolKind: request.machine != nil ? RemoteHostCard.machineKind : request.isHeld ? RemoteHostCard.heldKind : request.toolCall.plan == nil ? request.toolCall.kind : RemoteHostCard.planKind,
                offersAlways: RemoteHostActions.mayOfferAlwaysInProject(request, in: thread), answer: nil))
            permissionCards[cardKey(thread, request.id)] = (coordinator.projectKey, card.id)
            coordinator.appendCard(card)
        }
    }

    /// What a thread's permission card in the coordinator chat says it wants (one line). (2026-12-14) Aere's own tools
    /// (a thread's Antigravity asks before ask_person) in words, not raw JSON. (Review R3-3) Only those read as a
    /// sentence on the card: a raw title that starts the same way is quoted, so the card still names its kind
    /// ("Run commands: “Wants to …”").
    static func needsYouTool(_ call: AgentChatToolCall) -> String {
        if let summary = AgentPanePermissionText.aereSummary(call) { return AgentAttentionCaption.singleLine(summary, limit: 200) }
        // (Plan card) The plan itself is on the thread's own card.
        if let plan = call.plan, AgentPanePlanText.title(plan) == nil { return "Wants to show you its plan" }
        let raw = AgentAttentionCaption.singleLine(call.plan.flatMap { AgentPanePlanText.title($0, limit: 160) } ?? call.title, limit: 196)
        return raw.lowercased().hasPrefix("wants to") ? "“\(raw)”" : raw
    }

    /// The person answered a thread's question somewhere: remembered for its card.
    static func noteAnswer(_ thread: AgentPaneChat, requestID: String, optionKind: String?, said: String? = nil, isForChat: Bool = false) {
        let key = cardKey(thread, requestID)
        // (Review) Only questions with a card, and a card's own wording ("Always allowed in this project") stays.
        guard permissionCards[key] != nil, answers[key] == nil else { return }
        answers[key] = switch optionKind {
        case "answer": said.map { "Answered: \(AgentAttentionCaption.singleLine($0, limit: 80))" } ?? "Answered"
        case "skipped": "Skipped"
        case "back": "Went back a question"
        case "allow_once": isForChat ? "Allowed in that chat" : "Allowed once"
        case "allow_always": "Allowed"
        case "reject_once", "reject_always": "Denied"
        case "cancelled": "No longer asked (its turn ended)"
        case "ended": "No longer asked (the thread ended)"
        case "held": "No longer asked"
        default: "Answered"
        }
    }

    /// Whether a permission card still stands for a question that waits (one restored from disk never does).
    static func isLive(card: UUID) -> Bool { permissionCards.values.contains { $0.card == card } }

    enum Answer { case allowOnce, alwaysInProject, deny }

    /// (Decision cards) A question card's choice (`choice.<n>`) or Skip: answers the thread's question (only while it
    /// is the one the thread waits on).
    @discardableResult
    static func answerQuestion(thread key: UUID, requestID: String, optionID: String) -> Bool {
        guard let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == key }),
              let request = thread.permissionQueue.first, request.id == requestID, request.question != nil,
              request.options.contains(where: { $0.id == optionID }),
              // (Only the card that shows all of a change of the project can say yes to it.)
              request.question?.change == nil || optionID == AgentChatQuestion.skipID else { return false }
        thread.answerPermission(requestID: requestID, optionID: optionID)
        return true
    }

    /// (2026-12-14) A question card's own-answer field: answers the thread's question in the person's words (only while
    /// it is the one the thread waits on, and only a question that takes words).
    @discardableResult
    static func answerQuestion(thread key: UUID, requestID: String, words: [String]) -> Bool {
        guard let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == key }),
              let request = thread.permissionQueue.first, request.id == requestID,
              let question = request.question, question.allowsOther, !question.isSecret,
              !words.isEmpty else { return false }
        thread.answerQuestion(requestID: requestID, words: words)
        return true
    }

    /// Saves the project rule (if it still holds) and answers `allow_once` on `chat`'s waiting request.
    /// `phoneScoped`: marks the rule so `standingAnswer` rechecks resolved project/thread roots on every reuse.
    @discardableResult
    static func allowInProject(requestID: String, in chat: AgentPaneChat, phoneScoped: Bool = false) -> Bool {
        guard let request = chat.permissionQueue.first(where: { $0.id == requestID }),
              chat.pendingPermission?.id == requestID,
              request.toolCall.plan == nil, !request.isHeld, request.machine == nil,
              let project = chat.projectSpaceID,
              let option = request.options.first(where: { $0.kind == "allow_once" }) else { return false }
        if let rule = rule(for: request, in: chat), wouldHold(request, in: chat) {
            allow(rule, in: project, phoneScoped: phoneScoped)
            answers[cardKey(chat, requestID)] = "Always allowed in this project"
        }
        chat.answerPermission(requestID: requestID, optionID: option.id)
        return true
    }

    /// A permission card's button: answers the thread's question (only while it still waits).
    @discardableResult
    static func answer(_ answer: Answer, thread key: UUID, requestID: String) -> Bool {
        guard let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == key }) else { return false }
        if answer == .alwaysInProject { return allowInProject(requestID: requestID, in: thread) }
        guard let request = thread.permissionQueue.first(where: { $0.id == requestID }),
              thread.pendingPermission?.id == requestID, request.toolCall.plan == nil || answer == .deny else { return false }
        // (Review) Exactly what was pressed: Allow once never picks the agent's allow-always.
        let wanted: [String] = switch answer {
        case .allowOnce, .alwaysInProject: ["allow_once"]
        case .deny: ["reject_once", "reject_always"]
        }
        guard let option = wanted.lazy.compactMap({ kind in request.options.first { $0.kind == kind } }).first else { return false }
        thread.answerPermission(requestID: requestID, optionID: option.id)
        return true
    }

    // MARK: Other cards

    /// "t3 · Fix the export button".
    static func threadLabel(_ chat: AgentPaneChat) -> String {
        let title = ProjectSpaces.title(of: chat)
        return ProjectSpaces.threadID(of: chat).map { "\($0) · \(title)" } ?? title
    }

    /// A thread got its number (its first message went): a chip in the coordinator chat.
    static func threadStarted(_ thread: AgentPaneChat) {
        guard let project = thread.projectSpaceID, !thread.isCoordinator else { return }
        // Its title comes after its first turn: until then, its first message names it.
        let firstMessage = thread.entries.lazy.compactMap { if case .user(let text, _) = $0.kind { text } else { nil } }.first
        let first = firstMessage ?? thread.queuedMessages.first?.text ?? thread.personQueue.items.first?.text
        let title = thread.title ?? first.map { AgentAttentionCaption.singleLine(EarlierChats.title(in: $0) ?? $0, limit: 80) } ?? ProjectSpaces.title(of: thread)
        // (Coordinator inbox) Never dropped: kept until the coordinator chat is there.
        ProjectInbox.post(AgentPaneCard(kind: .threadStarted(thread: thread.projectKey, label: ProjectSpaces.threadID(of: thread) ?? "",
                                                             agent: thread.choice.kind, title: title)), in: project)
        ProjectInbox.noteAway(project, .started, thread: thread)
    }

    /// A thread reported: a report card in the coordinator chat, and a short note for the coordinator agent. `isStuck`: it can't go
    /// on without help, which nobody should wait to hear.
    static func reported(_ thread: AgentPaneChat, text: String, isStuck: Bool = false, reportID: UUID? = nil) {
        guard let project = thread.projectSpaceID, !thread.isCoordinator else { return }
        let from = threadLabel(thread)
        ProjectInbox.post(AgentPaneCard(kind: isStuck ? .ended(thread: thread.projectKey, from: from, text: text, how: ProjectNoteLine.stuck)
                                            : .report(thread: thread.projectKey, from: from, text: text)), in: project)
        ProjectInbox.tellCoordinator(about: thread, what: isStuck ? "is stuck" : "reported", text: text, isProblem: isStuck, reportID: reportID)
        thread.appendCard(AgentPaneCard(kind: .reportedBack(at: Date())))
        ProjectInbox.noteAway(project, isStuck ? .failed : .reported, thread: thread, words: text)
    }

    // MARK: Saving

    /// Saves `chat`'s session and transcript (soon, once per burst), of one outside projects a copy (`ChatCopies`). Only one
    /// that was talked in (a new chat box isn't kept).
    static func persist(_ chat: AgentPaneChat) {
        guard chat.hasBeenTalkedIn, chat.phase != .closed, !chat.isBehind else { return }
        guard !chat.waitsToBeSaved else { return }
        chat.waitsToBeSaved = true
        Task { @MainActor [weak chat] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let chat else { return }
            chat.waitsToBeSaved = false
            // (Review) A chat closed meanwhile (its record may have been removed) isn't written back.
            if chat.phase != .closed { saveNow(chat) }
        }
    }

    /// Aere quits: what was said in the chats outside projects since their copies were written.
    static func saveCopiesAtQuit() {
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == nil && (chat.isBusy || chat.waitsToBeSaved) { saveNow(chat) }
    }

    static func saveNow(_ chat: AgentPaneChat) {
        guard chat.hasBeenTalkedIn, !chat.isBehind else { return }
        guard let project = chat.projectSpaceID else { return ChatCopies.save(chat) }
        if chat.hasOnlyFailedToStart, ProjectChatStore.record(chat.projectKey) != nil { return }
        let old = ProjectChatStore.record(chat.projectKey)
        // (Another agent was picked and has nothing yet: opened again, the chat is still the one before's.)
        let kept = chat.keptAs
        var record = ProjectChatRecord(key: chat.projectKey, projectID: project, role: chat.isCoordinator ? .coordinator : .thread,
                                       kind: kept.choice.kind, sessionID: kept.agentSessionID ?? old?.sessionID,
                                       cwd: kept.sessionWorkingFolder ?? old?.cwd, title: ProjectSpaces.title(of: chat),
                                       number: chat.projectThreadNumber, startedByCoordinator: chat.startedByCoordinator,
                                       resolved: old?.resolved ?? false, updatedAt: Date())
        record.resolvedNote = old?.resolvedNote
        record.settledPulls = old?.settledPulls
        record.isPinned = old?.isPinned
        record.isUnseen = !chat.isCoordinator && !record.resolved && chat.hasUnseenFinish ? true : nil
        record.pickedModel = kept.pickedModel
        record.pickedEffort = kept.pickedEffort
        record.pickedEffortModel = kept.pickedEffortModel
        record.branch = chat.workplace.branch ?? old?.branch
        record.folders = kept.addedFolders.isEmpty ? nil : kept.addedFolders
        record.realFolders = kept.workplace.realFolders.isEmpty ? nil : kept.workplace.realFolders
        if kept.workplace.mode == .workbench, let parts = kept.workplace.parts, !parts.isEmpty {
            record.workbenchLayout = parts.map {
                AgentChatWorkplace.Part(folder: $0.folder.standardizedFileURL, ownCopy: $0.ownCopy,
                                        entryName: $0.entryName ?? $0.entry?.lastPathComponent,
                                        subpath: $0.subpath, copyFellBack: $0.copyFellBack,
                                        requiresOwnCopy: $0.requiresOwnCopy)
            }
        } else {
            record.workbenchLayout = kept.savedWorkbenchLayout ?? old?.workbenchLayout
        }
        record.tokens = chat.tokenLedger.isEmpty ? nil : chat.tokenLedger.total
        record.tokenLedger = chat.tokenLedger.isEmpty ? nil : chat.tokenLedger
        record.origin = chat.isCoordinator ? nil : chat.threadOrigin
        var earlier: [ProjectChatRecord.Session] = []
        let current = record.sessionID.map { ProjectChatRecord.Session(kind: record.kind, id: $0) }
        for session in (old?.allSessions ?? []) + chat.earlierSessions where session != current && !earlier.contains(session) {
            earlier.append(session)
        }
        record.earlierSessions = earlier.isEmpty ? nil : Array(earlier.suffix(ProjectChatRecord.maxEarlierSessions))
        let savedEntries = chat.entriesToSave
        record.entries = ProjectChatStore.stored(savedEntries)
        if record.resolved {
            record.waitingQuestions = nil
            record.waitingForms = nil
            record.waitingOrder = nil
        } else {
            let waiting = chat.waitingState(in: savedEntries)
            record.waitingQuestions = waiting.questions.isEmpty ? nil : waiting.questions
            record.waitingForms = waiting.forms.isEmpty ? nil : waiting.forms
            record.waitingOrder = waiting.order.isEmpty ? nil : waiting.order
        }
        ProjectChatStore.save(record)
    }

    /// (2026-12-22) Whether a thread still waits to be looked at, kept in its saved chat at once. Nothing else of it changes:
    /// looking at a thread doesn't make it a newer one.
    static func keepUnseen(_ isUnseen: Bool, of key: UUID) {
        guard var record = ProjectChatStore.record(key), record.role == .thread, (record.isUnseen ?? false) != isUnseen,
              !(isUnseen && record.resolved) else { return }
        record.isUnseen = isUnseen ? true : nil
        ProjectChatStore.save(record)
    }

    /// A thread ended: it is listed under Resolved (its history stays). `note`: why, when it wasn't the person.
    static func resolve(_ chat: AgentPaneChat, note: String? = nil) {
        saveNow(chat)
        guard var record = ProjectChatStore.record(chat.projectKey) else { return }
        record.resolved = true
        record.isUnseen = nil
        record.resolvedNote = note
        record.waitingQuestions = nil
        record.waitingForms = nil
        record.waitingOrder = nil
        ProjectChatStore.save(record)
        chat.awaitingReplyFrom = []
        ProjectSpaces.forgetActivity(of: chat.projectKey)
        ProjectSpaces.changed()
    }

    /// (2026-12-16) Whether `chat` is a resolved thread (shown to be read, resting with no agent).
    static func isResolved(_ chat: AgentPaneChat) -> Bool {
        !chat.isCoordinator && chat.projectSpaceID != nil && ProjectChatStore.record(chat.projectKey)?.resolved == true
    }

    /// (2026-12-16) A message went to a resolved thread: it is open again (as in Claude Projects).
    static func reopenIfResolved(_ chat: AgentPaneChat) {
        guard isResolved(chat), var record = ProjectChatStore.record(chat.projectKey) else { return }
        record.resolved = false
        record.resolvedNote = nil
        ProjectChatStore.save(record)
        ProjectSpaces.changed()
    }

    /// (2026-12-16) Resolves a saved thread that has no chat (its pull request merged while it slept). `note`: why.
    static func resolve(record key: UUID, note: String?, pulls: [String] = []) {
        guard var record = ProjectChatStore.record(key), record.role == .thread, !record.resolved else { return }
        record.resolved = true
        record.isUnseen = nil
        record.resolvedNote = note
        record.waitingQuestions = nil
        record.waitingForms = nil
        record.waitingOrder = nil
        record.settledPulls = Array(Set((record.settledPulls ?? []) + pulls)).sorted()
        ProjectChatStore.save(record)
        ProjectSpaces.changed()
    }

    /// A saved thread that has no chat is open again.
    static func reopen(record key: UUID) {
        guard var record = ProjectChatStore.record(key), record.resolved else { return }
        record.resolved = false
        record.resolvedNote = nil
        ProjectChatStore.save(record)
        ProjectSpaces.changed()
    }

    /// The person named a saved thread that has no chat.
    static func rename(record key: UUID, to line: String) {
        guard var record = ProjectChatStore.record(key) else { return }
        record.title = line
        ProjectChatStore.save(record)
        ProjectSpaces.changed()
    }

    /// Whether a thread is pinned to the top of its project's thread list.
    static func isPinned(_ key: UUID) -> Bool {
        ProjectChatStore.record(key)?.isPinned == true
    }

    /// Pins or unpins a thread, persisting across restarts and notifying thread lists.
    static func setPinned(_ key: UUID, _ pinned: Bool) {
        if var record = ProjectChatStore.record(key) {
            let next: Bool? = pinned ? true : nil
            guard record.isPinned != next else { return }
            record.isPinned = next
            ProjectChatStore.save(record)
            ProjectSpaces.changed()
            return
        }
        guard pinned, let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key }),
              let projectID = chat.projectSpaceID else { return }
        var record = ProjectChatRecord(key: key, projectID: projectID, role: chat.isCoordinator ? .coordinator : .thread,
                                       kind: chat.choice.kind, sessionID: chat.listedSessionID,
                                       cwd: chat.workplace.workingFolder?.path, title: ProjectSpaces.title(of: chat),
                                       number: chat.projectThreadNumber, updatedAt: Date())
        record.isPinned = true
        ProjectChatStore.save(record)
        ProjectSpaces.changed()
    }

    /// (Review) Remembers the pull requests that resolved a live thread (see `settledPulls`).
    static func settle(pulls: [String], of key: UUID) {
        guard !pulls.isEmpty, var record = ProjectChatStore.record(key) else { return }
        record.settledPulls = Array(Set((record.settledPulls ?? []) + pulls)).sorted()
        ProjectChatStore.save(record)
    }

    // MARK: Summaries

    /// The first message of an agent that couldn't pick the chat up where it left off: what was said, shortened.
    static func summary(of entries: [ProjectChatRecord.Entry], project: String, role: ProjectChatRecord.Role) -> String {
        var lines: [String] = []
        var used = 0
        for entry in entries.reversed() {
            var line: String
            switch entry.type {
            case "user" where entry.from == AgentPaneChat.aereNoteSource:
                // (Review) Notes are fenced thread text; shortened, the fence would break. read_thread has them.
                line = "(Aere told you about some thread updates here; read_thread has them.)"
            case "user" where entry.from == AgentPaneChat.aereAnswerSource:
                line = AgentAttentionCaption.singleLine("(Aere passed on the person's pick on your question card: \(entry.text))", limit: 300)
            case "user" where entry.from == AgentPaneChat.codexAnswerSource:
                line = AgentAttentionCaption.singleLine("(Aere passed on the person's answers to your questions, or how a change of the project went: \(entry.text))", limit: 300)
            case "user" where entry.from == AgentPaneChat.forwardedSource:
                line = AgentAttentionCaption.singleLine("The person (forwarded by the coordinator): " + entry.text, limit: 600)
                if let note = entry.note {
                    line += "\n" + AgentAttentionCaption.singleLine("(What it means for you, in the coordinator's words, an agent's, not the person's: \(note))", limit: 600)
                }
            case "user":
                // (Nightly SEC-C3) Another agent's message keeps the label its bubble has.
                let who = entry.from.map { AgentPaneChat.isAgentSource($0) ? "From \(AgentPaneChat.plainSource($0)) (an agent, not the person): " : "From \($0): " }
                line = AgentAttentionCaption.singleLine((who ?? "The person: ") + entry.text, limit: 600)
            case "agent": line = AgentAttentionCaption.singleLine("You: " + entry.text, limit: 600)
            case "card":
                switch entry.card?.kind {
                case .threadStarted(_, let label, let agent, let title)?:
                    line = AgentAttentionCaption.singleLine("(Thread \(label) started with \(AereAgent(kind: agent).displayName): \(title))", limit: 600)
                case .report(_, let from, let text)?:
                    // (Nightly SEC-C3) A report is a thread's text (it may quote web pages): in the untrusted fence,
                    // as read_reports shows reports.
                    line = "(Report from \(AgentAttentionCaption.singleLine(from, limit: 60)), an agent, not the person:\n"
                        + AgentBridgeFormat.untrusted(AgentAttentionCaption.singleLine(text, limit: 500)) + ")"
                case .ended(_, let from, let text, let how)?:
                    let ended = how == ProjectNoteLine.planDeclined ? "waits: the person declined its plan"
                        : how == ProjectNoteLine.stuck ? "reported that it is stuck" : "\(how.lowercased()) without a report"
                    line = "(\(AgentAttentionCaption.singleLine(from, limit: 60)) \(ended); its last words, an agent's, not the person's:\n"
                        + AgentBridgeFormat.untrusted(AgentAttentionCaption.singleLine(text, limit: 300)) + ")"
                case .artifact(let card)? where card.artifact != nil && card.state != .refused:
                    // Without its title (it can be a thread's words): the id is what the tools take.
                    line = "(\(card.isFromThread ? card.by : "You") \(card.state == .updated ? "updated" : "made") artifact \(card.handle), v\(card.version); read_artifact shows it)"
                default: continue
                }
            default: continue
            }
            guard used + line.count < 5_000 else { break }
            used += line.count
            lines.insert(line, at: 0)
        }
        let who = role == .coordinator ? "the coordinator of the Aere project \"\(project)\"" : "a thread of the Aere project \"\(project)\""
        return "This continues an earlier chat (you are \(who)) that couldn't be reopened after Aere restarted. "
            + "What was said so far, shortened, oldest first:\n\n" + lines.joined(separator: "\n")
            + "\n\nCarry on from there, and don't do again what is done. \(EarlierChatTool.pointer) Ask the person if anything is unclear."
    }

    // MARK: Where the coordinator works

    /// The project's first folder that is there (the coordinator reads and plans; threads do the work), with all
    /// present folders behind it (deduplicated by resolved path) so agents that take extra roots receive every folder
    /// of the project even after a reorder on reopen, or its scratch folder when it has none. Nil: its folders are gone.
    static func workplace(for project: AereProject) -> AgentChatWorkplace? {
        if project.folders.isEmpty { return AereProjects.scratchFolder(for: project).map { .sameFolder($0) } }
        var seen = Set<String>()
        let present = project.folders.filter { folder in
            guard AgentWorkplaceMemory.isFolder(folder.path) else { return false }
            let resolved = folder.url.resolvingSymlinksInPath().standardizedFileURL.path
            return seen.insert(resolved).inserted
        }
        guard var place = present.first.map({ AgentChatWorkplace.sameFolder($0.url) }) else { return nil }
        if present.count > 1 { place.foldersBehind = present.map { $0.url.standardizedFileURL } }
        return place
    }

    /// (2026-12-24) The project whose coordinator chat `key` is, open or saved; nil: a thread's, or none.
    static func projectCoordinated(by key: UUID) -> UUID? {
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            return chat.isCoordinator ? chat.projectSpaceID : nil
        }
        return ProjectChatStore.record(key).flatMap { $0.role == .coordinator ? $0.projectID : nil }
    }

    static func resetForTests() {
        permissionCards = [:]
        answers = [:]
        AereSettings.shared.defaults.removeObject(forKey: allowedKey)
        ProjectModels.resetForTests()
        ProjectMessageGuard.resetForTests()
    }
}

// MARK: - Agents messaging each other

/// Deterministic stuck-loop and flood fuse shared by `ProjectInbox` (thread-to-coordinator updates)
/// and `ProjectMessageGuard` (agent-to-agent messages). Healthy multi-thread work runs without an
/// arbitrary session cap; only rapid bouncing, consecutive nearly-identical loops, or abnormal bursts pause.
@MainActor
enum ProjectLoopFuse {
    /// Updates from the same thread or messages between the same agent pair allowed inside `pairWindow`
    /// before tripping the rapid-bounce fuse (the Nth event trips).
    static var maxPairBounces = 10
    static var pairWindow: TimeInterval = 300

    /// Consecutive nearly identical outcomes/errors from the same thread (or messages from the same pair)
    /// before tripping (the Nth consecutive match trips).
    static var maxRepeatedOutcomes = 6

    /// Project-wide coordinator update deliveries allowed inside `burstWindow` before tripping (the Nth trips).
    static var maxDeliveriesInBurst = 20
    static var burstWindow: TimeInterval = 180

    /// Maximum causal depth of threads spawned serially one after another without the person writing.
    /// Parallel siblings started in the same turn share the same depth and never advance this counter.
    static var maxCausalThreadDepth = 10

    enum Reason: Equatable, Hashable, Sendable {
        case rapidThreadBounce(label: String, count: Int, windowSeconds: Int)
        case rapidPairBounce(count: Int, windowSeconds: Int)
        case repeatedOutcome(label: String, count: Int)
        case repeatedMessages(count: Int)
        case burstFlood(count: Int, windowSeconds: Int)
        case freshThreadLoop(depth: Int)

        var shortTitle: String {
            switch self {
            case .rapidThreadBounce, .rapidPairBounce: "Loop paused"
            case .repeatedOutcome, .repeatedMessages: "Repeated loop paused"
            case .burstFlood: "Update flood paused"
            case .freshThreadLoop: "Thread loop paused"
            }
        }

        var explanation: String {
            switch self {
            case .rapidThreadBounce(let label, let count, let windowSeconds):
                let mins = max(1, Int((Double(windowSeconds) / 60).rounded()))
                return "Paused automatic thread updates: \(label) bounced \(count) times in \(mins) minute\(mins == 1 ? "" : "s"). Write to resume."
            case .rapidPairBounce(let count, let windowSeconds):
                let mins = max(1, Int((Double(windowSeconds) / 60).rounded()))
                return "Stopped agent-to-agent messages: this pair bounced \(count) times in \(mins) minute\(mins == 1 ? "" : "s"). Write to resume."
            case .repeatedOutcome(let label, let count):
                return "Paused automatic thread updates: \(label) repeated the same outcome \(count) times in a row. Write to resume."
            case .repeatedMessages(let count):
                return "Stopped agent-to-agent messages: this pair repeated the same message \(count) times in a row. Write to resume."
            case .burstFlood(let count, let windowSeconds):
                let mins = max(1, Int((Double(windowSeconds) / 60).rounded()))
                return "Paused automatic thread updates: \(count) updates arrived in \(mins) minute\(mins == 1 ? "" : "s") (rapid flood). Write to resume."
            case .freshThreadLoop(let depth):
                return "Paused automatic thread updates: \(depth) new threads spawned one after another without you writing. Write to resume."
            }
        }

        var messageRefusal: String {
            switch self {
            case .rapidPairBounce(let count, let windowSeconds):
                let mins = max(1, Int((Double(windowSeconds) / 60).rounded()))
                return "Paused: these agents exchanged \(count) messages in \(mins) minute\(mins == 1 ? "" : "s") without the person writing. Use report to tell them where things stand."
            case .repeatedMessages(let count):
                return "Paused: these agents sent the same message \(count) times in a row without the person writing. Use report to tell them where things stand."
            case .rapidThreadBounce(let label, let count, let windowSeconds):
                let mins = max(1, Int((Double(windowSeconds) / 60).rounded()))
                return "Paused: \(label) bounced \(count) times in \(mins) minute\(mins == 1 ? "" : "s") without the person writing. Use report to tell them where things stand."
            case .repeatedOutcome(let label, let count):
                return "Paused: \(label) repeated the same outcome \(count) times in a row without the person writing. Use report to tell them where things stand."
            case .burstFlood(let count, let windowSeconds):
                let mins = max(1, Int((Double(windowSeconds) / 60).rounded()))
                return "Paused: \(count) updates arrived in \(mins) minute\(mins == 1 ? "" : "s") without the person writing. Use report to tell them where things stand."
            case .freshThreadLoop(let depth):
                return "Paused: \(depth) new threads spawned one after another without the person writing. Use report to tell them where things stand."
            }
        }
    }

    /// Normalizes an outcome/error/message string so casing, whitespace, punctuation, timestamps,
    /// UUIDs, hex pointers, PIDs, and elapsed durations don't evade repeated-loop detection, while
    /// distinct identifiers like PR numbers ("PR 551" vs "PR 552") or step counts stay distinct.
    nonisolated static func normalize(_ raw: String) -> String {
        var text = raw.lowercased()
        text = text.replacingOccurrences(of: #"\b\d{4}-\d{2}-\d{2}[t ]\d{2}:\d{2}:\d{2}(?:\.\d+)?z?\b"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\b\d{2}:\d{2}:\d{2}(?:\.\d+)?\b"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\b0x[0-9a-f]+\b"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\bpid[:=\s]+\d+\b"#, with: "pid", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\b\d+(?:\.\d+)?\s*(?:ms|secs?|seconds?|mins?|minutes?|s)\b"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?;:,"))
        let trimmed = text.trimmingCharacters(in: trimSet)
        return trimmed.isEmpty ? "(empty)" : trimmed
    }

    static func resetForTests() {
        maxPairBounces = 10
        pairWindow = 300
        maxRepeatedOutcomes = 6
        maxDeliveriesInBurst = 20
        burstWindow = 180
        maxCausalThreadDepth = 10
    }
}

/// Limits on messages between agents of a project (message_thread, ask_coordinator), so that no two of them go on for ever:
/// at most `perMinute` from one to the same other one; an exact repeat of the last message to the same chat is dropped;
/// inside a project, `ProjectLoopFuse` pauses rapid same-pair ping-pong (`maxPairBounces` in `pairWindow`) and consecutive
/// nearly identical messages (`maxRepeatedOutcomes`); across projects, `maxAcross` / `maxAcrossInAll` keep a safety ceiling.
@MainActor
enum ProjectMessageGuard {
    static var perMinute = 3
    static var maxTrackedPairs = 200
    static var inactiveRetention: TimeInterval = 3600
    /// (2026-12-29) Between two sides that aren't one project (two projects, or a project and a chat outside projects), and
    /// for one side with all the others together: enough for work done together, and still an end to it.
    static var maxAcross = 20
    static var maxAcrossInAll = 60
    /// When each wrote to each ("sender>target").
    private static var sent: [String: [Date]] = [:]
    private static var last: [String: String] = [:]
    /// Directed keys ("sender>target") owned by each project for bounded eviction and project-deletion cleanup.
    private static var directedByProject: [UUID: Set<String>] = [:]
    private static var directedLastSeen: [UUID: [String: Date]] = [:]
    /// Symmetric pair timestamps inside `ProjectLoopFuse.pairWindow`, scoped per project.
    private static var pairBounces: [UUID: [Set<UUID>: [Date]]] = [:]
    /// Latched pair trips: stay stopped until the person writes in the project (never expire on rolling window).
    private static var trippedPairs: [UUID: [Set<UUID>: ProjectLoopFuse.Reason]] = [:]
    /// Consecutive normalized message streaks per directed "sender>target", scoped per project.
    private static var messageStreaks: [UUID: [String: (normalized: String, count: Int)]] = [:]
    /// (2026-12-24) Messages between two sides, both ways together, since the person last wrote in either. A side is a
    /// project (all its chats), or a chat outside projects (its `projectKey`).
    private static var across: [Set<UUID>: Int] = [:]

    enum Verdict: Equatable { case ok, duplicate, tooMany(String), stopped, tripped(ProjectLoopFuse.Reason) }

    static func check(from sender: AgentPaneChat, to target: UUID, text: String, project: UUID, otherProject: UUID? = nil,
                      now: Date = Date()) -> Verdict {
        let directed = "\(sender.projectKey)>\(target)"
        let pair: Set<UUID> = [sender.projectKey, target]
        if otherProject == nil, let latched = trippedPairs[project]?[pair] {
            return .tripped(latched)
        }
        if last[directed] == text { return .duplicate }
        if let otherProject {
            if exchanges(between: project, and: otherProject) >= maxAcross || exchangesAcross(project) >= maxAcrossInAll { return .stopped }
        } else {
            let recentPair = (pairBounces[project]?[pair] ?? []).filter { now.timeIntervalSince($0) < ProjectLoopFuse.pairWindow }
            if recentPair.count + 1 >= ProjectLoopFuse.maxPairBounces {
                let reason = ProjectLoopFuse.Reason.rapidPairBounce(count: recentPair.count + 1, windowSeconds: Int(ProjectLoopFuse.pairWindow))
                trippedPairs[project, default: [:]][pair] = reason
                return .tripped(reason)
            }
            let normalized = ProjectLoopFuse.normalize(text)
            if let streak = messageStreaks[project]?[directed], streak.normalized == normalized,
               streak.count + 1 >= ProjectLoopFuse.maxRepeatedOutcomes {
                let reason = ProjectLoopFuse.Reason.repeatedMessages(count: streak.count + 1)
                trippedPairs[project, default: [:]][pair] = reason
                return .tripped(reason)
            }
        }
        let recent = (sent[directed] ?? []).filter { now.timeIntervalSince($0) < 60 }
        if recent.count >= perMinute { return .tooMany("you've sent it \(perMinute) messages in the last minute") }
        return .ok
    }

    static func record(from sender: AgentPaneChat, to target: UUID, text: String, project: UUID, otherProject: UUID? = nil,
                       now: Date = Date()) {
        if let otherProject { across[[project, otherProject], default: 0] += 1 }
        let directed = "\(sender.projectKey)>\(target)"
        last[directed] = text
        sent[directed] = (sent[directed] ?? []).filter { now.timeIntervalSince($0) < 60 } + [now]
        directedByProject[project, default: []].insert(directed)
        directedLastSeen[project, default: [:]][directed] = now
        guard otherProject == nil else {
            pruneInactive(in: project, now: now)
            return
        }
        let pair: Set<UUID> = [sender.projectKey, target]
        var bounces = pairBounces[project] ?? [:]
        bounces[pair] = (bounces[pair] ?? []).filter { now.timeIntervalSince($0) < ProjectLoopFuse.pairWindow } + [now]
        pairBounces[project] = bounces
        let normalized = ProjectLoopFuse.normalize(text)
        var streaks = messageStreaks[project] ?? [:]
        if let current = streaks[directed], current.normalized == normalized {
            streaks[directed] = (normalized, current.count + 1)
        } else {
            streaks[directed] = (normalized, 1)
        }
        messageStreaks[project] = streaks
        pruneInactive(in: project, now: now)
    }

    static func pairBounceCount(between a: UUID, and b: UUID, in project: UUID, now: Date = Date()) -> Int {
        (pairBounces[project]?[[a, b]] ?? []).filter { now.timeIntervalSince($0) < ProjectLoopFuse.pairWindow }.count
    }

    static func trippedPairReason(between a: UUID, and b: UUID, in project: UUID) -> ProjectLoopFuse.Reason? {
        trippedPairs[project]?[[a, b]]
    }

    static func trackedCountsForTests(in project: UUID) -> (pairBounces: Int, messageStreaks: Int, trippedPairs: Int, directed: Int) {
        (pairBounces[project]?.count ?? 0, messageStreaks[project]?.count ?? 0, trippedPairs[project]?.count ?? 0, directedByProject[project]?.count ?? 0)
    }

    private static func pruneInactive(in project: UUID, now: Date) {
        if var bounces = pairBounces[project] {
            for (pair, stamps) in bounces {
                let kept = stamps.filter { now.timeIntervalSince($0) < ProjectLoopFuse.pairWindow }
                if kept.isEmpty { bounces.removeValue(forKey: pair) } else { bounces[pair] = kept }
            }
            pairBounces[project] = bounces.isEmpty ? nil : bounces
        }
        for (key, stamps) in sent {
            let kept = stamps.filter { now.timeIntervalSince($0) < 60 }
            if kept.isEmpty { sent.removeValue(forKey: key) } else { sent[key] = kept }
        }
        for (key, stamps) in reports {
            let kept = stamps.filter { now.timeIntervalSince($0) < 60 }
            if kept.isEmpty { reports.removeValue(forKey: key) } else { reports[key] = kept }
        }
        for (key, entry) in lastReport where now.timeIntervalSince(entry.at) >= 600 {
            lastReport.removeValue(forKey: key)
        }
        guard var seen = directedLastSeen[project] else { return }
        let liveKeys = Set(ProjectSpaces.allChats.filter { $0.projectSpaceID == project && $0.phase != .closed }.map { $0.projectKey.uuidString })
        func isLiveDirected(_ directed: String) -> Bool {
            let parts = directed.split(separator: ">", maxSplits: 1)
            return parts.count == 2 && liveKeys.contains(String(parts[0])) && liveKeys.contains(String(parts[1]))
        }
        // Evict stale inactive directed keys (retaining live active pairs and latched trips).
        let stale = seen.keys.filter { key in
            !isLiveDirected(key) && now.timeIntervalSince(seen[key] ?? .distantPast) >= inactiveRetention
        }
        for key in stale {
            seen.removeValue(forKey: key)
            directedByProject[project]?.remove(key)
            last.removeValue(forKey: key)
            sent.removeValue(forKey: key)
            messageStreaks[project]?.removeValue(forKey: key)
        }
        if seen.count > maxTrackedPairs {
            let overflow = seen.sorted { $0.value < $1.value }.filter { !isLiveDirected($0.key) }.prefix(seen.count - maxTrackedPairs)
            for (key, _) in overflow {
                seen.removeValue(forKey: key)
                directedByProject[project]?.remove(key)
                last.removeValue(forKey: key)
                sent.removeValue(forKey: key)
                messageStreaks[project]?.removeValue(forKey: key)
            }
        }
        directedLastSeen[project] = seen.isEmpty ? nil : seen
        if messageStreaks[project]?.isEmpty == true { messageStreaks[project] = nil }
        if directedByProject[project]?.isEmpty == true { directedByProject[project] = nil }
    }

    /// Removes all history for a permanently deleted thread inside `project`.
    static func forget(thread key: UUID, in project: UUID) {
        let token = key.uuidString
        let matchesKey: (String) -> Bool = { $0.hasPrefix(token + ">") || $0.hasSuffix(">" + token) }
        if let keys = directedByProject[project]?.filter(matchesKey) {
            for directed in keys {
                directedByProject[project]?.remove(directed)
                directedLastSeen[project]?.removeValue(forKey: directed)
                last.removeValue(forKey: directed)
                sent.removeValue(forKey: directed)
                messageStreaks[project]?.removeValue(forKey: directed)
            }
        }
        if directedByProject[project]?.isEmpty == true { directedByProject[project] = nil }
        if directedLastSeen[project]?.isEmpty == true { directedLastSeen[project] = nil }
        if messageStreaks[project]?.isEmpty == true { messageStreaks[project] = nil }
        if var bounces = pairBounces[project] {
            for pair in bounces.keys where pair.contains(key) { bounces.removeValue(forKey: pair) }
            pairBounces[project] = bounces.isEmpty ? nil : bounces
        }
        if var trips = trippedPairs[project] {
            for pair in trips.keys where pair.contains(key) { trips.removeValue(forKey: pair) }
            trippedPairs[project] = trips.isEmpty ? nil : trips
        }
        reports.removeValue(forKey: key)
        lastReport.removeValue(forKey: key)
    }

    /// Removes all message-guard history for a deleted project.
    static func forget(project: UUID) {
        if let keys = directedByProject.removeValue(forKey: project) {
            for directed in keys {
                last.removeValue(forKey: directed)
                sent.removeValue(forKey: directed)
            }
        }
        directedLastSeen.removeValue(forKey: project)
        pairBounces.removeValue(forKey: project)
        trippedPairs.removeValue(forKey: project)
        messageStreaks.removeValue(forKey: project)
        across = across.filter { !$0.key.contains(project) }
    }

    static func exchanges(between project: UUID, and other: UUID) -> Int { across[[project, other]] ?? 0 }
    /// Those of one side with every other.
    static func exchangesAcross(_ side: UUID) -> Int { across.reduce(0) { $1.key.contains(side) ? $0 + $1.value : $0 } }

    /// A message that didn't get through may be sent again (it still counted against the limits).
    static func forgetLast(from sender: AgentPaneChat, to target: UUID) { last["\(sender.projectKey)>\(target)"] = nil }

    /// What was sent to `target` before it had a key is known by the one it has `now`, so a repeat is still one.
    static func move(from sender: AgentPaneChat, to target: UUID, now key: UUID) {
        let old = "\(sender.projectKey)>\(target)", new = "\(sender.projectKey)>\(key)"
        last[new] = last.removeValue(forKey: old)
        sent[new, default: []] += sent.removeValue(forKey: old) ?? []
    }

    // (Nightly SEC-C5) Reports: at most `reportsPerMinute` from one thread a minute, and an exact repeat of its last
    // one is dropped (each makes a card in the coordinator chat, whose saved history keeps only the latest entries).
    // Kept apart from messages: a report doesn't count toward pair bounces.
    static var reportsPerMinute = 3
    private static var reports: [UUID: [Date]] = [:]
    private static var lastReport: [UUID: (text: String, at: Date)] = [:]

    static func checkReport(from sender: AgentPaneChat, text: String, now: Date = Date()) -> Verdict {
        // A repeat counts as one only for 10 minutes: the same report later is news again.
        if let last = lastReport[sender.projectKey], last.text == text, now.timeIntervalSince(last.at) < 600 { return .duplicate }
        let recent = (reports[sender.projectKey] ?? []).filter({ now.timeIntervalSince($0) < 60 }).count
        if recent >= reportsPerMinute { return .tooMany("you've sent \(reportsPerMinute) reports in the last minute") }
        return .ok
    }

    static func recordReport(from sender: AgentPaneChat, text: String, now: Date = Date()) {
        lastReport[sender.projectKey] = (text, now)
        reports[sender.projectKey] = (reports[sender.projectKey] ?? []).filter({ now.timeIntervalSince($0) < 60 }) + [now]
    }

    /// The person wrote in one of the project's chats: loop fuses reset and threads may talk again.
    static func personWrote(in project: UUID) {
        pairBounces[project] = nil
        trippedPairs[project] = nil
        messageStreaks[project] = nil
        across = across.filter { !$0.key.contains(project) }
        ProjectInbox.personWrote(in: project)
        ProjectChanges.personWrote(in: project)
    }

    /// The person wrote in `chat`, in a project or not.
    static func personWrote(to chat: AgentPaneChat) {
        if let project = chat.projectSpaceID {
            if chat.isCoordinator { ProjectInbox.personWroteToCoordinator(in: project) }
            return personWrote(in: project)
        }
        across = across.filter { !$0.key.contains(chat.projectKey) }
    }

    static func resetForTests() {
        sent = [:]
        last = [:]
        directedByProject = [:]
        directedLastSeen = [:]
        pairBounces = [:]
        trippedPairs = [:]
        messageStreaks = [:]
        across = [:]
        reports = [:]
        lastReport = [:]
        perMinute = 3
        maxTrackedPairs = 200
        inactiveRetention = 3600
        maxAcross = 20
        maxAcrossInAll = 60
        reportsPerMinute = 3
        ProjectLoopFuse.resetForTests()
    }
}

/// Rolls up normalized cumulative token totals across live and persisted chats without double-counting.
@MainActor
enum ProjectTokenRollup {
    /// Totals for one project (coordinator + visible threads, excluding deleted/undo-window threads and stepped-behind chats).
    static func totals(in projectID: UUID) -> RemoteUsage.TokenTotals {
        var liveKeys = Set<UUID>()
        var parts: [RemoteUsage.TokenTotals] = []
        for chat in ProjectSpaces.allChats where chat.projectSpaceID == projectID && chat.phase != .closed && !chat.isNewChat && !chat.isBehind && !ProjectDeletion.isHidden(thread: chat.projectKey) {
            liveKeys.insert(chat.projectKey)
            if !chat.tokenLedger.isEmpty { parts.append(chat.tokenLedger.total) }
        }
        for record in ProjectChatStore.records(in: projectID) where !liveKeys.contains(record.key) && !ProjectDeletion.isHidden(thread: record.key) {
            let stored = record.tokenLedger?.total ?? record.tokens
            if let stored, !stored.isEmpty { parts.append(stored) }
        }
        return RemoteUsage.TokenTotals.sum(parts)
    }

    /// Totals across every open (non-archived) project on this Mac.
    static func allProjectsTotals() -> RemoteUsage.TokenTotals {
        let projectIDs = AereProjects.allOpen().map(\.id)
        return RemoteUsage.TokenTotals.sum(projectIDs.map(totals(in:)))
    }
}
