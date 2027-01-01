//
//  ProjectThreadsModel.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15) What the threads panel shows, and how it is searched (design.md "Threads
//  panel"). A row is one thread of the open project: its id ("t3"), title, agent, group (Needs you, Ready for review,
//  Working, Idle, Resolved), the time of its last change, its status line, and the chips under it (PR numbers and the branch found in
//  its reports and messages).
//
//  The status line for an active/working thread prefers live tool activity, then its active phase fallback
//  ("Starting…", "Working in the background…", "Working…"), before any earlier report or reply. Idle rows prefer the
//  latest report, then activity, the first line of the last message, or fallback ("Starting…"). A thread that needs
//  the person shows the question instead ("Needs you · Run `ls` in the project").
//
//  Search: every word of the query must appear (case- and accent-insensitive) in the thread's title or id, its status
//  line and latest report, its first task, its agent's name, or a PR number / branch in its reports. The index is one
//  folded string per row, built when the rows change; matching runs off the main thread (`ProjectThreadsSearch`).
//

import AereAgentKit
import AppKit
import Foundation

struct ProjectThreadsModel: Equatable {
    enum Group: Int, CaseIterable, Sendable {
        case needsYou, review, working, idle, resolved
        var name: String {
            switch self {
            case .needsYou: "Needs you"
            case .review: "Ready for review"
            case .working: "Working"
            case .idle: "Idle"
            case .resolved: "Resolved"
            }
        }
        var key: String {
            switch self {
            case .needsYou: "needsYou"
            case .review: "review"
            case .working: "working"
            case .idle: "idle"
            case .resolved: "resolved"
            }
        }
    }

    enum RowID: Hashable, Sendable {
        case live(UUID)
        case saved(UUID)
        var key: UUID { switch self { case .live(let key), .saved(let key): key } }
    }

    struct Row: Equatable {
        var id: RowID
        var kind: AgentPaneAgentKind
        /// "t3" (nil: not numbered yet).
        var threadID: String?
        /// The thread's own title ("Fix export").
        var name: String
        var agentName: String
        /// The status line (see the file's header).
        var line: String
        /// When it last changed (its turn started or ended, its record was saved).
        var since: Date?
        var group: Group
        /// The question it waits on (the ink ring plays once per question).
        var question: String?
        var isSelected: Bool
        /// Its first task (what it was asked), for search.
        var firstTask = ""
        /// Its latest report, for search.
        var latestReport = ""
        /// PR numbers found in its reports and messages ("#110"), newest first, with their links when known.
        var pullRequests: [PullRequest] = []
        /// The branch it works on ("aere/claude-3f2a"), when it has its own copy.
        var branch: String?
        /// (PR C) How many artifacts it made (the "▤ 2" chip).
        var artifacts = 0
        /// (Roomier project page) It finished since the person last looked at it (the blue dot).
        var isUnread = false
        /// Pinned to the top of its group in the threads list.
        var isPinned = false
        /// The newest artifacts it made that have a picture (shown small under it).
        var pictures: [Picture] = []

        /// "t3 · Fix export".
        var title: String { threadID.map { "\($0) · \(name)" } ?? name }

        /// What search looks through, folded (lowercase, no accents).
        var searchText: String {
            ProjectThreadsSearch.fold([title, agentName, line, latestReport, firstTask, branch ?? "",
                                       pullRequests.map(\.label).joined(separator: " ")].joined(separator: "\n"))
        }

        /// What VoiceOver reads: "t3, Fix export, Codex, working, Running npm test, 6 minutes ago".
        var spoken: String {
            var parts = [threadID, name, agentName, group.name.lowercased(), line].compactMap { $0 }.filter { !$0.isEmpty }
            if isUnread { parts.append("new since you looked") }
            if let since { parts.append(ProjectThreadsModel.spokenAgo(since)) }
            return parts.joined(separator: ", ")
        }
    }

    /// An artifact's small picture under its thread.
    struct Picture: Equatable, Hashable, Sendable {
        var id: UUID
        var title: String
        /// Changes with the picture, so the row draws the new one.
        var stamp = 0
    }

    /// What the list is narrowed to (the button beside the search field).
    enum Filter: Equatable {
        case everything, unread, withPullRequest, withArtifact
        case agent(AgentPaneAgentKind)

        func keeps(_ row: Row) -> Bool {
            switch self {
            case .everything: true
            case .unread: row.isUnread
            case .withPullRequest: !row.pullRequests.isEmpty
            case .withArtifact: row.artifacts > 0
            case .agent(let kind): row.kind == kind
            }
        }
    }

    struct PullRequest: Equatable, Hashable, Sendable {
        var number: Int
        var url: URL?
        var label: String { "#\(number)" }
    }

    var rows: [Row] = []
    /// (PR C) The project's artifacts (the shelf and the grid).
    var artifacts = ArtifactShelfModel()

    /// The rows of `group`, the newest change first.
    func rows(in group: Group) -> [Row] {
        rows.filter { $0.group == group }.sorted(by: Self.newestFirst)
    }

    /// (Kept for older callers and tests) `group`'s rows that match `query` (all of them when it is empty).
    func rows(in group: Group, matching query: String) -> [Row] {
        let words = ProjectThreadsSearch.words(query)
        return rows(in: group).filter { ProjectThreadsSearch.matches($0.searchText, words: words) }
    }

    /// Search results: every group's rows (Resolved too) in one list, the newest change first.
    func matches(_ query: String) -> [Row] {
        let words = ProjectThreadsSearch.words(query)
        return rows.filter { ProjectThreadsSearch.matches($0.searchText, words: words) }.sorted(by: Self.newestFirst)
    }

    /// The agents that have a thread here, in the order they first show (the filter's menu).
    var agents: [(kind: AgentPaneAgentKind, name: String)] {
        rows.reduce(into: []) { found, row in
            if !found.contains(where: { $0.kind == row.kind }) { found.append((row.kind, row.agentName)) }
        }
    }

    static func newestFirst(_ a: Row, _ b: Row) -> Bool {
        if a.isPinned != b.isPinned { return a.isPinned }
        let x = a.since ?? .distantPast, y = b.since ?? .distantPast
        return x != y ? x > y : a.title < b.title
    }

    var needsYouCount: Int { rows.filter { $0.group == .needsYou }.count }

    static func spokenAgo(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { let m = Int(seconds / 60); return m == 1 ? "1 minute ago" : "\(m) minutes ago" }
        if seconds < 86_400 { let h = Int(seconds / 3600); return h == 1 ? "1 hour ago" : "\(h) hours ago" }
        let d = Int(seconds / 86_400)
        return d == 1 ? "1 day ago" : "\(d) days ago"
    }

    // MARK: Status lines

    /// The status line of a thread from its parts. Active/working threads prefer live tool activity and phase
    /// fallback over any earlier report or reply so stale text never hides new work; idle threads prefer the report.
    nonisolated static func statusLine(question: String?, report: String?, activity: String?,
                                       lastMessage: String?, fallback: String?, isWorking: Bool = false) -> String {
        func clean(_ text: String?, plain: Bool = true) -> String? {
            guard let text else { return nil }
            // (Perf) The first non-empty line, without cutting the rest of a long message into lines.
            let first = text.split(maxSplits: 1, whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let line = (plain ? plainText(first) : first).trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
        if let question = clean(question, plain: false) { return question.hasPrefix("Needs you") ? question : "Needs you · " + question }
        if isWorking {
            return clean(activity) ?? clean(fallback) ?? clean(report) ?? clean(lastMessage) ?? "Working…"
        }
        return clean(report) ?? clean(activity) ?? clean(lastMessage) ?? clean(fallback) ?? "Starting…"
    }

    /// (Play-test) One line of an agent's Markdown as plain words: "Created [README.md](file:///…)" reads "Created
    /// README.md"; a heading's "#", list marks, `code` ticks and **bold** stars go.
    nonisolated static func plainText(_ line: String) -> String {
        var text = line
        if let links = linkPattern {
            text = links.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
        }
        if let marks = markPattern {
            text = marks.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
        text = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
        return text
    }

    /// (Perf) Compiled once: `plainText` runs for every thread row on every refresh of the threads panel.
    private nonisolated static let linkPattern = try? NSRegularExpression(pattern: #"!?\[([^\]]*)\]\([^)]*\)"#)
    private nonisolated static let markPattern = try? NSRegularExpression(pattern: #"^\s*(#{1,6}\s+|[-*+]\s+|>\s*)"#)

    /// What a working thread does now: its running/open tool ("Running npm test") from the current turn (including
    /// tools placed above later reply text and background work). Nil during `.starting` / `.waiting` or when thinking
    /// between tools so the active phase fallback shows cleanly.
    @MainActor
    static func currentActivity(of chat: AgentPaneChat) -> String? {
        let isBackground = chat.isWorkingInBackground || chat.agentInTurn || chat.backgroundTasks > 0
        guard chat.phase == .running || isBackground else { return nil }
        for index in chat.entries.indices.reversed() {
            let entry = chat.entries[index]
            if case .user = entry.kind, AgentPaneChat.startsTurn(entry) {
                if !isBackground { return nil }
                continue
            }
            guard case .activity(let activity) = entry.kind else { continue }
            // Prefer an open/running tool only; between tools (last tool already completed/failed) return nil so
            // the live phase fallback ("Working…" / "Working in the background…") shows instead of a finished command.
            let tool: AgentChatToolCall?
            if let open = activity.currentStep, open.isOpen {
                tool = open
            } else if let open = activity.tools.last(where: \.isOpen) {
                tool = open
            } else {
                tool = nil
            }
            guard let tool, !tool.title.isEmpty else { continue }
            return AgentAttentionCaption.singleLine(AgentPanePermissionText.stepLine(tool).map { "Aere: " + $0 } ?? AgentPaneToolText.line(for: tool), limit: 90)
        }
        return nil
    }

    /// Live fallback text for a working thread: foreground prompts (Claude Code sets `agentInTurn` for ordinary
    /// prompts too) show `"Working…"` between tools; background phrasing applies only when idle/ready with background
    /// work or an active hold.
    @MainActor
    static func workingFallback(for chat: AgentPaneChat) -> String {
        (chat.isWorkingInBackground || (chat.phase != .running && (chat.backgroundTasks > 0 || chat.agentInTurn)))
            ? "Working in the background…" : "Working…"
    }

    @MainActor
    static func lastAgentMessage(of chat: AgentPaneChat) -> String? {
        for entry in chat.entries.reversed() {
            if case .agent(let text) = entry.kind, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    @MainActor
    static func firstTask(of chat: AgentPaneChat) -> String {
        for entry in chat.entries { if case .user(let text, _) = entry.kind { return text } }
        return chat.title ?? ""
    }

    // MARK: PRs and branches

    /// (2026-12-16) A resolved thread's line: why ("Resolved · PR #158 merged"), or just "Resolved" (the person did).
    nonisolated static func resolvedLine(_ note: String?) -> String {
        guard let note, !note.isEmpty else { return "Resolved" }
        return "Resolved · " + note
    }

    /// (2026-12-18, thread safety PR 2) A row's line with what Aere noticed, first (the row shows two lines): a file another
    /// thread also changed or the real folder changed, a conflict, or (once it stopped working) that its branch merges cleanly.
    @MainActor static func withSafetyMarks(_ line: String, of key: UUID, working: Bool, resolved: Bool = false) -> String {
        var line = line
        if let check = ProjectThreadMerge.check(of: key) {
            let clean = check.conflicts.isEmpty && check.others.isEmpty
            if !clean || !working { line = check.line + " · " + line }
        }
        // A resolved thread's warnings are over (its work is checked or brought in from here).
        if !resolved, let alert = ProjectThreadEdits.alert(of: key) { line = alert + " · " + line }
        return line
    }

    /// (Perf) Built once, not on every call (a regex literal is compiled again for each new instance).
    private nonisolated static let pullLinkPattern = #/https:\/\/github\.com\/[\w.\-]+\/[\w.\-]+\/pull\/(\d+)/#
    private nonisolated static let pullNumberPattern = #/(?:^|[\s(\[])(?:(?:PRs?\s*)?#|PRs?\s)(\d{1,6})\b/#

    /// PR numbers in `texts` (newest text last): GitHub pull links first (with their URL), then "PR #110" / "#110" /
    /// "PR 110" (how the aere-projects skill asks agents to write it).
    nonisolated static func pullRequests(in texts: [String], limit: Int = 3) -> [PullRequest] {
        var found: [PullRequest] = []
        func add(_ pr: PullRequest) {
            if let index = found.firstIndex(where: { $0.number == pr.number }) {
                if found[index].url == nil, pr.url != nil { found[index].url = pr.url }
            } else {
                found.append(pr)
            }
        }
        for text in texts.reversed() {
            // (Perf) A text with no link / no "#" or "PR" can't match: most last messages skip the (slow) regex scans.
            if text.contains("github.com/") {
                for match in text.matches(of: pullLinkPattern) {
                    if let number = Int(match.1) { add(PullRequest(number: number, url: URL(string: String(match.0)))) }
                }
            }
            if text.contains("#") || text.contains("PR") {
                for match in text.matches(of: pullNumberPattern) {
                    if let number = Int(match.1) { add(PullRequest(number: number, url: nil)) }
                }
            }
            if found.count >= limit { break }
        }
        return Array(found.prefix(limit))
    }

    /// (2026-12-16) "#157" with no link gets one when the thread's folders lead to one GitHub repository, so its chip
    /// opens the PR and shows its state.
    @MainActor
    static func linked(_ pulls: [PullRequest], in context: AgentPaneLinkContext) -> [PullRequest] {
        guard pulls.contains(where: { $0.url == nil }), let repo = context.repo else { return pulls }
        return pulls.map { pr in
            var pr = pr
            if pr.url == nil { pr.url = AereInlineRefs.Pull(repo: repo, number: pr.number).url }
            return pr
        }
    }

    // MARK: Building

    /// (Roomier project page) A thread at rest waits to be looked at: it finished while the person was elsewhere, or a
    /// pull request of its is still open. Nothing is asked of `gh` here (`askForPullStates` and the row's own mark ask).
    @MainActor
    static func waitsForReview(isUnread: Bool, pulls: [PullRequest]) -> Bool {
        isUnread || pulls.contains { pr in
            switch pr.url.flatMap(AereInlineRefs.pull(in:)).flatMap({ AerePullRequests.info($0)?.state }) {
            case .open, .draft: true
            case .merged, .closed, nil: false
            }
        }
    }

    /// The threads `askForPullStates` asks about, and how old an open pull request's state may get there. (The calls come
    /// out of the same small budget as the links in answers.)
    static let maxAsked = 20
    static let askAgainAfter: TimeInterval = 600

    /// Asks for the state of the resting threads' pull requests, the newest threads first: a row further down, or behind
    /// "Show more", has no mark on screen that asks.
    @MainActor
    func askForPullStates() {
        for row in rows.filter({ $0.group == .idle || $0.group == .review }).sorted(by: Self.newestFirst).prefix(Self.maxAsked) {
            for pull in row.pullRequests.compactMap({ $0.url.flatMap(AereInlineRefs.pull(in:)) }) {
                if let known = AerePullRequests.info(pull), Date().timeIntervalSince(known.checkedAt) < Self.askAgainAfter { continue }
                _ = AerePullRequests.state(of: pull)
            }
        }
    }

    /// The panel's rows for project `projectID`: its live threads and the ones saved from before a quit.
    @MainActor
    static func build(for projectID: UUID, shown: AgentPaneChat?) -> ProjectThreadsModel {
        var model = ProjectThreadsModel()
        let reports = ProjectSpaces.allReports(in: projectID)
        func reportsOf(_ key: UUID) -> [String] { reports.filter { $0.chatKey == key }.map(\.text) }
        let live = ProjectSpaces.threads(in: projectID).filter { !ProjectDeletion.isHidden(thread: $0.projectKey) }
        for chat in live {
            let status = ProjectSpaces.status(of: chat)
            var group: Group
            var since: Date?
            let resolvedRecord = ProjectCoordinator.isResolved(chat) ? ProjectChatStore.record(chat.projectKey) : nil
            switch status.kind {
            // (2026-12-16) A thread that stopped needs the person too: the project's count includes it, and it shows here.
            case .needsYou, .failed: group = .needsYou; since = chat.turnStartedAt ?? chat.lastTurnEndedAt
            // (2026-12-16) A resolved thread shown to be read stays under Resolved.
            case .resting where resolvedRecord != nil: group = .resolved; since = resolvedRecord?.updatedAt
            case .working, .starting, .waiting: group = .working; since = chat.turnStartedAt ?? (chat.isWorkingInBackground ? chat.lastTurnEndedAt : nil)
            default: group = .idle; since = chat.lastTurnEndedAt
            }
            let own = reportsOf(chat.projectKey)
            let last = lastAgentMessage(of: chat)
            let fallback: String? = switch status.kind {
            case .waiting, .failed, .resting: status.line
            case .starting: status.line.isEmpty ? "Starting…" : status.line
            case .working: workingFallback(for: chat)
            default: nil
            }
            // (Review) A stopped thread's line is its own ("The agent stopped (exit 3)."), not a question. (Play-test) Always: under Needs
            // you, its last report ("Done: …") said nothing of why it's there.
            var line = status.kind == .failed ? status.line
                : statusLine(question: status.kind == .needsYou ? status.line : nil,
                             report: own.last, activity: currentActivity(of: chat), lastMessage: last, fallback: fallback,
                             isWorking: group == .working)
            if group == .resolved { line = resolvedLine(resolvedRecord?.resolvedNote) }
            // (2026-12-18, thread safety) Its copy holds work nobody committed.
            if ProjectThreadSafety.heldWork(of: chat.projectKey) != nil {
                line = group == .resolved ? line + " · " + ProjectThreadSafety.keptLine : ProjectThreadSafety.uncommittedLine + " · " + line
            }
            // (Thread safety PR 2) A file another thread also changed, or the real folder changed: said first.
            line = Self.withSafetyMarks(line, of: chat.projectKey, working: group == .working, resolved: group == .resolved)
            let texts = own + (last.map { [$0] } ?? [])
            let pulls = linked(pullRequests(in: texts), in: AgentPaneLinkContext.of(chat))
            if group == .idle, waitsForReview(isUnread: chat.hasUnseenFinish, pulls: pulls) { group = .review }
            var row = Row(id: .live(chat.projectKey), kind: chat.choice.kind, threadID: ProjectSpaces.threadID(of: chat),
                                  name: ProjectSpaces.title(of: chat), agentName: chat.choice.displayName, line: line,
                                  since: since ?? chat.lastTurnEndedAt, group: group,
                                  question: chat.pendingPermission.map { "\(chat.projectKey.uuidString)|\($0.id)" },
                                  isSelected: chat === shown, firstTask: firstTask(of: chat), latestReport: own.last ?? "",
                                  pullRequests: pulls, branch: chat.workplace.branch)
            row.isUnread = chat.hasUnseenFinish
            row.isPinned = ProjectCoordinator.isPinned(chat.projectKey)
            model.rows.append(row)
        }
        let liveKeys = Set(live.map(\.projectKey))
        let projectContext = AgentPaneLinkContext(projectID: projectID, folders: AereProjects.project(projectID)?.folders.map(\.url) ?? [])
        for record in ProjectChatStore.records(in: projectID)
            where record.role == .thread && !liveKeys.contains(record.key) && !ProjectDeletion.isHidden(thread: record.key) {
            let own = reportsOf(record.key)
            let lastMessage = record.entries.last { $0.type == "agent" && !$0.text.isEmpty }?.text
            var line = record.resolved ? resolvedLine(record.resolvedNote)
                : statusLine(question: nil, report: own.last, activity: nil,
                             lastMessage: lastMessage, fallback: "Asleep · a message wakes it")
            if ProjectThreadSafety.heldWork(of: record.key) != nil {
                line = record.resolved ? line + " · " + ProjectThreadSafety.keptLine : ProjectThreadSafety.uncommittedLine + " · " + line
            }
            line = Self.withSafetyMarks(line, of: record.key, working: false, resolved: record.resolved)
            let texts = own + (lastMessage.map { [$0] } ?? [])
            let first = record.entries.first { $0.type == "user" }?.text ?? record.title ?? ""
            // (Its copy may be gone since.)
            let branch = record.branch.flatMap { branch in
                record.cwd.map { FileManager.default.fileExists(atPath: $0) } == true ? branch : nil
            }
            let pulls = linked(pullRequests(in: texts), in: projectContext)
            // It finished before Aere quit, and nobody has looked yet.
            let isUnread = record.isUnseen == true && !record.resolved
            var row = Row(id: .saved(record.key), kind: record.kind, threadID: record.number.map { "t\($0)" },
                          name: record.title ?? AereAgent(kind: record.kind).displayName,
                          agentName: AereAgent(kind: record.kind).displayName, line: line, since: record.updatedAt,
                          group: record.resolved ? .resolved : waitsForReview(isUnread: isUnread, pulls: pulls) ? .review : .idle,
                          question: nil, isSelected: false,
                          firstTask: first, latestReport: own.last ?? "", pullRequests: pulls, branch: branch)
            row.isUnread = isUnread
            row.isPinned = record.isPinned == true
            model.rows.append(row)
        }
        // (PR C) The artifacts are read once, and counted once for every row's chip.
        model.artifacts = ArtifactShelfModel.build(projectID: projectID)
        model.showArtifactsUnderRows()
        return model
    }

    /// How many small pictures a row has at most.
    static let maxPictures = 3

    /// Each row's artifact count and newest pictures, and which artifacts come from a thread not looked at yet.
    mutating func showArtifactsUnderRows() {
        guard !artifacts.isEmpty else { return }
        let made = Dictionary(grouping: artifacts.items, by: \.chatKey)
        for index in rows.indices {
            guard let own = made[rows[index].id.key] else { continue }
            rows[index].artifacts = own.count
            rows[index].pictures = own.lazy.filter { $0.thumbnail != 0 }.prefix(Self.maxPictures)
                .map { Picture(id: $0.id, title: $0.title, stamp: $0.thumbnail) }
        }
        artifacts.markNew(madeBy: Set(rows.lazy.filter(\.isUnread).map(\.id.key)))
    }
}

// MARK: - Search

/// Matching the panel's search (pure, thread-safe), and running it off the main thread with a 120 ms debounce.
@MainActor
final class ProjectThreadsSearch {
    /// How long typing settles before a search runs.
    static var debounce: Duration = .milliseconds(120)

    /// Lowercase, no accents ("Éxport" → "export").
    nonisolated static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    /// The query's words, folded.
    nonisolated static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Every word appears somewhere in `text` (already folded). No words: everything matches.
    nonisolated static func matches(_ text: String, words: [String]) -> Bool {
        words.allSatisfy { text.contains($0) }
    }

    /// The ids of `index`'s rows that match `query`.
    nonisolated static func match(_ index: [(ProjectThreadsModel.RowID, String)], query: String) -> Set<ProjectThreadsModel.RowID> {
        let words = words(query)
        return Set(index.lazy.filter { matches($0.1, words: words) }.map(\.0))
    }

    /// The ranges of `query`'s words in `text` (for the red underline), case- and accent-insensitive.
    nonisolated static func highlights(of query: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for word in query.split(whereSeparator: { $0.isWhitespace }).map(String.init) where !word.isEmpty {
            var start = text.startIndex
            while start < text.endIndex,
                  let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                         range: start..<text.endIndex) {
                found.append(range)
                start = range.upperBound
            }
        }
        return found
    }

    private(set) var index: [(ProjectThreadsModel.RowID, String)] = []
    private var task: Task<Void, Never>?
    /// Searches run (tests).
    private(set) var runs = 0

    /// Bumped by each rebuild: a search started on an older index never answers (review M3).
    private(set) var generation = 0

    /// The rows changed: the index is rebuilt from them, and a search still waiting on the old one is dropped.
    func rebuild(_ rows: [ProjectThreadsModel.Row]) {
        index = rows.map { ($0.id, $0.searchText) }
        generation += 1
        cancel()
    }

    /// Runs `query` after the debounce, off the main thread; `done` gets the matching ids on the main actor. A newer
    /// call cancels an older one that hasn't answered.
    func search(_ query: String, done: @escaping @MainActor (Set<ProjectThreadsModel.RowID>) -> Void) {
        task?.cancel()
        let snapshot = index
        let started = generation
        let delay = Self.debounce
        task = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { Self.match(snapshot, query: query) }.value
            guard !Task.isCancelled, let self, self.generation == started else { return }
            self.runs += 1
            done(result)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
