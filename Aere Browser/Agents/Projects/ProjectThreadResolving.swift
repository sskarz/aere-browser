//
//  ProjectThreadResolving.swift
//  Aere Browser
//
//  (2026-12-16) Threads resolve the way Claude Projects' do (Sanskar picked "Claude Projects style"):
//    • the thread itself, once its work has a result: `report` with `done: true` resolves it when that turn ends well;
//    • its pull request merging: Aere looks, every few minutes, at the PRs a resting thread linked in its own reports and
//      last answer (and the branch of its own copy) with the person's GitHub CLI (`gh`), when it is set up. Only PRs by
//      the account `gh` is signed in to count, and a PR that resolved a thread once doesn't again after it is reopened;
//    • the person: the thread's menu (Resolve / Reopen), as before.
//  A message to a resolved thread (the person's or the coordinator's) opens it again. Resolving ends the thread's agent
//  program at once; a resolved thread the person is reading stays on screen, resting (no program, its folder kept), and
//  doesn't count against the project's running threads.
//

import AereAgentKit
import Foundation

@MainActor
enum ProjectThreadResolving {
    /// The row's line for a thread that marked itself done.
    static let markedDone = "Marked done"

    static func merged(_ numbers: [Int]) -> String {
        let list = numbers.sorted().map { "#\($0)" }
        return list.count == 1 ? "PR \(list[0]) merged" : "PRs \(list.joined(separator: ", ")) merged"
    }

    // MARK: Pull requests merging

    /// How often resting threads' pull requests are looked at (tests call `checkNow`).
    static var interval: Duration = .seconds(5 * 60)
    /// At most this many `gh` calls a round (the rest wait for the next round, which starts where this one stopped).
    static let maxCallsPerRound = 10
    /// (Tests) Answers instead of `gh`: the pull requests a query finds (nil: no answer, as when `gh` isn't set up).
    static var testState: ((PullQuery) async -> [PullState]?)?
    /// (Tests) The signed-in GitHub login instead of asking `gh` (nil: not signed in).
    static var testLogin: (() async -> String?)?

    enum PullQuery: Equatable {
        case url(URL)
        case branch(String, folder: URL)
    }

    struct PullState: Equatable {
        var number: Int
        var state: String
        /// The PR's address (its id here: two repositories' #42 aren't the same).
        var url: String
        /// Its branch and author, to tell the thread's own PR from one it only mentioned.
        var branch: String? = nil
        var author: String? = nil
    }

    private static var task: Task<Void, Never>?
    /// PRs seen merged or closed, by URL (they don't change back).
    private static var settled: [String: PullState] = [:]
    /// Where the next round starts (each round goes on from where the last one stopped).
    private static var startAt = 0
    /// (Review) Rounds skipped while `gh` isn't set up or signed in (it is asked again less and less often).
    private static var skipRounds = 0
    private static var failedRounds = 0

    static func install() {
        guard task == nil else { return }
        task = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if Task.isCancelled { return }
                await checkNow()
            }
        }
    }

    static func resetForTests() {
        task?.cancel()
        task = nil
        settled = [:]
        startAt = 0
        skipRounds = 0
        failedRounds = 0
        testState = nil
        testLogin = nil
        interval = .seconds(5 * 60)
    }

    /// One round: the threads of every project that rest (or sleep since a relaunch) with a pull request of their own.
    /// A thread is resolved when every one of its own PRs is merged or closed, and at least one merged.
    static func checkNow() async {
        guard AereSettings.shared.agentsEnabled else { return }
        if skipRounds > 0 {
            skipRounds -= 1
            return
        }
        let all = AereProjects.allOpen().flatMap { candidates(in: $0.id) }
        guard !all.isEmpty else { return }
        // Only PRs by the person's own GitHub account count (a thread that cites someone else's PR isn't done by it).
        guard let me = await login() else {
            failedRounds += 1
            skipRounds = min(12, 1 << min(failedRounds, 4))  // about an hour at most
            return
        }
        failedRounds = 0
        var calls = 0
        let first = startAt % all.count
        for offset in 0..<all.count {
            let candidate = all[(first + offset) % all.count]
            var states: [PullState] = []
            for query in candidate.queries {
                if case .url(let url) = query, let done = settled[url.absoluteString] {
                    states.append(done)
                    continue
                }
                guard calls < maxCallsPerRound else {
                    startAt = (first + offset) % all.count
                    return
                }
                calls += 1
                // (Review) A query that fails (no GitHub remote, a repository gh can't pick) counts as no PR.
                let found = await state(of: query) ?? []
                for one in found where one.state != "OPEN" { settled[one.url] = one }
                states += found
            }
            let own = Dictionary(states.filter { pr in
                pr.author.map { $0.caseInsensitiveCompare(me) == .orderedSame } ?? false
                    && !candidate.settledPulls.contains(pr.url)
            }.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a }).values
            guard !own.isEmpty, own.allSatisfy({ $0.state != "OPEN" }), own.contains(where: { $0.state == "MERGED" }) else { continue }
            let merged = own.filter { $0.state == "MERGED" }
            resolve(candidate.key, note: Self.merged(merged.map(\.number)), pulls: own.map(\.url), checkedAt: candidate.updatedAt)
        }
        startAt = first
    }

    private struct Candidate {
        var key: UUID
        var queries: [PullQuery]
        var settledPulls: Set<String>
        /// The record as it was when the round began (nil: not saved yet).
        var updatedAt: Date?
    }

    /// Full pull request links in `texts` (any number of them, by address).
    static func pullLinks(in texts: [String]) -> [URL] {
        var seen: Set<String> = []
        var found: [URL] = []
        for text in texts where text.contains("github.com/") {
            for match in text.matches(of: #/https:\/\/github\.com\/[\w.\-]+\/[\w.\-]+\/pull\/\d+/#) {
                let link = String(match.0)
                if seen.insert(link).inserted, let url = URL(string: link) { found.append(url) }
            }
        }
        return found
    }

    /// Whether a live thread is at rest, with nothing on its way or waiting (only such a thread is resolved by Aere).
    static func isAtRest(_ chat: AgentPaneChat) -> Bool {
        (chat.phase == .ready || chat.phase == .resting) && !chat.isBusy && chat.pendingPermission == nil
            && !chat.isWorkingInBackground && chat.backgroundTasks == 0 && !chat.hasMessageWaiting
    }

    /// A thread's PRs: links in what it reported or last said, and the PRs of its own copy's branch.
    private static func candidates(in project: UUID) -> [Candidate] {
        var list: [Candidate] = []
        let reports = ProjectSpaces.allReports(in: project)
        let live = ProjectSpaces.threads(in: project)
        for chat in live where !ProjectCoordinator.isResolved(chat) && isAtRest(chat) {
            let record = ProjectChatStore.record(chat.projectKey)
            let own = reports.filter { $0.chatKey == chat.projectKey }.map(\.text)
            var queries = pullLinks(in: own + (ProjectThreadsModel.lastAgentMessage(of: chat).map { [$0] } ?? [])).map(PullQuery.url)
            if let branch = chat.workplace.branch, let folder = chat.workplace.workingFolder ?? chat.workplace.folder {
                queries.append(.branch(branch, folder: folder))
            }
            if !queries.isEmpty {
                list.append(Candidate(key: chat.projectKey, queries: queries, settledPulls: Set(record?.settledPulls ?? []),
                                      updatedAt: record?.updatedAt))
            }
        }
        let liveKeys = Set(live.map(\.projectKey))
        for record in ProjectChatStore.records(in: project)
            where record.role == .thread && !record.resolved && !liveKeys.contains(record.key) && !ProjectDeletion.isHidden(thread: record.key) {
            let own = reports.filter { $0.chatKey == record.key }.map(\.text)
            let last = record.entries.last { $0.type == "agent" && !$0.text.isEmpty }?.text
            let queries = pullLinks(in: own + (last.map { [$0] } ?? [])).map(PullQuery.url)
            if !queries.isEmpty {
                list.append(Candidate(key: record.key, queries: queries, settledPulls: Set(record.settledPulls ?? []),
                                      updatedAt: record.updatedAt))
            }
        }
        return list
    }

    // MARK: Asking gh

    private static func gh() -> (path: String, environment: [String: String])? {
        var environment = AgentWorktrees.environment
        guard let path = AgentDetector.resolve("gh", inPath: environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin") else {
            return nil
        }
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        return (path, environment)
    }

    /// The GitHub account `gh` is signed in to (nil: no `gh`, or not signed in).
    private static func login() async -> String? {
        if let testLogin { return await testLogin() }
        guard let gh = gh() else { return nil }
        let result = await AgentDetector.run(gh.path, ["api", "user", "--jq", ".login"], environment: gh.environment, timeout: 20)
        let login = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.status == 0 && !login.isEmpty ? login : nil
    }

    /// Asks `gh` (nil: no answer, or one it couldn't read).
    private static func state(of query: PullQuery) async -> [PullState]? {
        if let testState { return await testState(query) }
        guard let gh = gh() else { return nil }
        let fields = "number,state,url,headRefName,author"
        let result: AgentDetector.RunResult
        switch query {
        case .url(let url):
            result = await AgentDetector.run(gh.path, ["pr", "view", url.absoluteString, "--json", fields],
                                             environment: gh.environment, timeout: 20)
        case .branch(let branch, let folder):
            guard AgentWorkplaceMemory.isFolder(folder.path) else { return nil }
            // `gh` finds the repository from the folder's git remote and has no "-C": it runs in that folder (the
            // folder, `gh` and the branch go as arguments, never into the script's text).
            result = await AgentDetector.run("/bin/sh", ["-c", "cd -- \"$1\" && exec \"$2\" pr list --head \"$3\" --state all --json \"$4\"",
                                                         "sh", folder.path, gh.path, branch, fields],
                                             environment: gh.environment, timeout: 20)
        }
        guard result.status == 0, let data = result.output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let objects = (json as? [[String: Any]]) ?? ((json as? [String: Any]).map { [$0] } ?? [])
        return objects.compactMap { object in
            guard let number = object["number"] as? Int, let state = object["state"] as? String,
                  let url = object["url"] as? String else { return nil }
            return PullState(number: number, state: state.uppercased(), url: url, branch: object["headRefName"] as? String,
                             author: (object["author"] as? [String: Any])?["login"] as? String)
        }
    }

    /// Resolves thread `key` (a live one through its window, a saved one in its record), only if nothing changed while
    /// `gh` was asked: still unresolved, the record not written since, and a live chat still at rest.
    private static func resolve(_ key: UUID, note: String, pulls: [String], checkedAt: Date?) {
        if let record = ProjectChatStore.record(key), record.resolved || (checkedAt != nil && record.updatedAt != checkedAt) { return }
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            guard isAtRest(chat), !ProjectCoordinator.isResolved(chat), let owner = ProjectSpaces.controller(of: chat) else { return }
            owner.resolveThread(chat, note: note)
            ProjectCoordinator.settle(pulls: pulls, of: key)
        } else {
            ProjectCoordinator.resolve(record: key, note: note, pulls: pulls)
        }
    }
}

extension AgentPaneController {
    /// (2026-12-16) Resolves a thread that marked itself done or whose PR merged: its agent program ends now and it is
    /// listed under Resolved. One the person is reading stays on screen to read (resting, with no program). Its own copy
    /// is kept when it has changes nobody committed.
    func resolveThread(_ chat: AgentPaneChat, note: String?) {
        guard chats.contains(where: { $0 === chat }), chat.projectSpaceID != nil, !chat.isCoordinator else { return }
        ProjectCoordinator.resolve(chat, note: note)
        // A chat that already rests has no program: it only moves to Resolved.
        if chat.phase == .resting {
            ProjectSpaces.changed()
            return
        }
        // (Review) One the person is reading stays on screen as it is: its program closes (it rests, its folder and its
        // own copy kept), and a message wakes it in the same place. Out of sight it ends, as the person's Resolve does.
        // On a project's page it is read in the panel, beside the coordinator.
        if chat === self.chat || chat === panelThread, isOpen, chat.rest() {
            ProjectSpaces.changed()
            return
        }
        closeChat(chat, ask: false)
        ProjectSpaces.changed()
    }
}
