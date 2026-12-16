//
//  ProjectThreadResolving.swift
//  Aere Browser
//
//  (2026-12-16) Threads resolve the way Claude Projects' do (Sanskar picked "Claude Projects style"):
//    • the thread itself, once its work has a result: `report` with `done: true` resolves it when that turn ends well;
//    • its pull request merging: Aere looks, every few minutes, at the PRs a resting thread linked in its own reports and
//      last answer (and the branch of its own copy) with the person's GitHub CLI (`gh`), when it is set up;
//    • the person: the thread's menu (Resolve / Reopen), as before.
//  A message to a resolved thread (the person's or the coordinator's) opens it again. Resolving ends the thread's agent
//  program at once; a resolved thread the person is reading stays on screen, resting (no program), and doesn't count
//  against the project's running threads.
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

    /// How often resting threads' pull requests are looked at (tests shorten it or call `checkNow`).
    static var interval: Duration = .seconds(5 * 60)
    /// At most this many `gh` calls a round (the rest wait for the next round).
    static let maxCallsPerRound = 10
    /// (Tests) Answers instead of `gh`: the PR's state ("OPEN", "MERGED", "CLOSED") for a URL, or a branch's PRs'
    /// states and numbers. Nil: no answer (as when `gh` isn't set up).
    static var testState: ((PullQuery) async -> [PullState]?)?

    enum PullQuery: Equatable {
        case url(URL)
        case branch(String, folder: URL)
    }

    struct PullState: Equatable {
        var number: Int
        var state: String
    }

    private static var task: Task<Void, Never>?
    /// PRs already seen merged or closed (they don't change back).
    private static var settled: [String: PullState] = [:]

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
        testState = nil
        interval = .seconds(5 * 60)
    }

    /// One round: every project's threads that rest (or sleep since a relaunch) with a pull request of their own.
    static func checkNow() async {
        guard AereSettings.shared.agentsEnabled else { return }
        var calls = 0
        for project in AereProjects.allOpen() {
            for candidate in candidates(in: project.id) {
                guard calls < maxCallsPerRound else { return }
                var states: [PullState] = []
                var known = true
                for query in candidate.queries {
                    if let done = settled[key(query)] {
                        states.append(done)
                        continue
                    }
                    calls += 1
                    guard let found = await state(of: query) else { known = false; break }
                    for one in found where one.state != "OPEN" { settled[key(query)] = one }
                    states += found
                }
                // Merged: every PR it has is merged or closed, and at least one merged.
                guard known, !states.isEmpty, states.allSatisfy({ $0.state != "OPEN" }),
                      states.contains(where: { $0.state == "MERGED" }) else { continue }
                let note = merged(states.filter { $0.state == "MERGED" }.map(\.number))
                resolve(candidate.key, note: note)
            }
        }
    }

    private struct Candidate {
        var key: UUID
        var queries: [PullQuery]
    }

    /// A thread's own pull requests: links in what it reported or last said, and its own copy's branch.
    private static func candidates(in project: UUID) -> [Candidate] {
        var list: [Candidate] = []
        let reports = ProjectSpaces.allReports(in: project)
        func links(_ texts: [String]) -> [PullQuery] {
            ProjectThreadsModel.pullRequests(in: texts).compactMap { $0.url.map(PullQuery.url) }
        }
        let live = ProjectSpaces.threads(in: project)
        for chat in live where !ProjectCoordinator.isResolved(chat) {
            // Only a thread at rest: one working, or waiting for the person, isn't done whatever its PR says.
            let status = ProjectSpaces.status(of: chat)
            guard status.kind == .ready || status.kind == .resting, chat.pendingPermission == nil, !chat.isWorkingInBackground else { continue }
            let own = reports.filter { $0.chatKey == chat.projectKey }.map(\.text)
            var queries = links(own + (ProjectThreadsModel.lastAgentMessage(of: chat).map { [$0] } ?? []))
            if let branch = chat.workplace.branch, let folder = chat.workplace.workingFolder ?? chat.workplace.folder {
                queries.append(.branch(branch, folder: folder))
            }
            if !queries.isEmpty { list.append(Candidate(key: chat.projectKey, queries: queries)) }
        }
        let liveKeys = Set(live.map(\.projectKey))
        for record in ProjectChatStore.records(in: project)
            where record.role == .thread && !record.resolved && !liveKeys.contains(record.key) && !ProjectDeletion.isHidden(thread: record.key) {
            let own = reports.filter { $0.chatKey == record.key }.map(\.text)
            let last = record.entries.last { $0.type == "agent" && !$0.text.isEmpty }?.text
            let queries = links(own + (last.map { [$0] } ?? []))
            if !queries.isEmpty { list.append(Candidate(key: record.key, queries: queries)) }
        }
        return list
    }

    private static func key(_ query: PullQuery) -> String {
        switch query {
        case .url(let url): url.absoluteString
        case .branch(let branch, let folder): "\(folder.path)#\(branch)"
        }
    }

    /// Asks `gh` (nil: no `gh`, not signed in, no network, or an answer it couldn't read).
    private static func state(of query: PullQuery) async -> [PullState]? {
        if let testState { return await testState(query) }
        let env = AgentWorktrees.environment
        guard let gh = AgentDetector.resolve("gh", inPath: env["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin") else { return nil }
        var environment = env
        environment["GH_PROMPT_DISABLED"] = "1"
        environment["GH_NO_UPDATE_NOTIFIER"] = "1"
        let result: AgentDetector.RunResult
        switch query {
        case .url(let url):
            result = await AgentDetector.run(gh, ["pr", "view", url.absoluteString, "--json", "number,state"],
                                             environment: environment, timeout: 20)
        case .branch(let branch, let folder):
            guard AgentWorkplaceMemory.isFolder(folder.path) else { return nil }
            // `gh` finds the repository from the folder's git remote and has no "-C": it runs in that folder (the
            // folder, `gh` and the branch go as arguments, never into the script's text).
            result = await AgentDetector.run("/bin/sh", ["-c", "cd -- \"$1\" && exec \"$2\" pr list --head \"$3\" --state all --json number,state",
                                                         "sh", folder.path, gh, branch],
                                             environment: environment, timeout: 20)
        }
        guard result.status == 0, let data = result.output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let objects = (json as? [[String: Any]]) ?? ((json as? [String: Any]).map { [$0] } ?? [])
        return objects.compactMap { object in
            guard let number = object["number"] as? Int, let state = object["state"] as? String else { return nil }
            return PullState(number: number, state: state.uppercased())
        }
    }

    /// Resolves thread `key`: a live one through its window, a saved one in its record.
    private static func resolve(_ key: UUID, note: String) {
        if let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
            guard let owner = ProjectSpaces.controller(of: chat) else { return }
            owner.resolveThread(chat, note: note)
        } else {
            ProjectCoordinator.resolve(record: key, note: note)
        }
    }
}

extension AgentPaneController {
    /// (2026-12-16) Resolves a thread that marked itself done or whose PR merged: its agent program ends now and it is
    /// listed under Resolved. One the person is reading stays on screen to read (resting, with no program). Its own copy
    /// is kept when it has changes nobody committed.
    func resolveThread(_ chat: AgentPaneChat, note: String?) {
        guard chats.contains(where: { $0 === chat }), chat.projectSpaceID != nil, !chat.isCoordinator else { return }
        let shown = chat === self.chat && isOpen
        ProjectCoordinator.resolve(chat, note: note)
        let key = chat.projectKey
        closeChat(chat, ask: false, reselect: !shown)
        if shown, let record = ProjectChatStore.record(key) {
            if reopenProjectChat(record, shows: true) == nil, let project = browser?.openProject { returnToCoordinator(of: project) }
        }
        ProjectSpaces.changed()
    }
}
