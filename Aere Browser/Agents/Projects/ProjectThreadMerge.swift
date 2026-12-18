//
//  ProjectThreadMerge.swift
//  Aere Browser
//
//  (2026-12-18, thread safety PR 2) Bringing a thread's work back, and knowing before that whether it fits:
//    • Check. When a thread with its own copy reports, Aere asks git, read only (`git merge-tree --write-tree`, which
//      changes no file and no branch), whether its branch merges into the branch the project's folder is on, and into each
//      other open thread's branch. Its row and `list_threads` say "Merges cleanly into main", "Conflicts with main in
//      README.md" or "Merges cleanly into main; conflicts with t2 in README.md"; the coordinator is told when it changes.
//    • Bring In. The person's thread menu: "Bring In…" merges the thread's branch into the folder's branch (`git merge
//      --no-ff`) after they confirm, only when the folder has no uncommitted changes to tracked files and git expects no
//      conflict. With a conflict the item is "Ask tN to Fix Conflicts": the person's message asks the thread to merge the
//      folder's branch into its own and fix them. The coordinator gets no merge tool: what is merged is the person's call.
//    • Tidy. At launch, `aere/…` branches that no copy is on and that are merged into the folder's branch are deleted
//      (`git branch -d`, which refuses anything not merged).
//

import AppKit
import Foundation

@MainActor
enum ProjectThreadMerge {
    /// What git expects from merging a thread's branch.
    struct Check: Equatable, Sendable {
        /// The branch the project's folder is on ("main").
        var target: String
        /// Commits on the thread's branch that `target` doesn't have.
        var ahead: Int
        /// Files that conflict with `target` (empty: it merges cleanly).
        var conflicts: [String]
        /// Other threads whose branches conflict with it ("t2": files).
        var others: [(thread: String, files: [String])] = []

        var line: String {
            var line = conflicts.isEmpty ? "Merges cleanly into \(target)" : "Conflicts with \(target) in \(names(conflicts))"
            if !others.isEmpty {
                line += "; conflicts with " + others.map { "\($0.thread) in \(names($0.files))" }.joined(separator: ", ")
            }
            return line
        }

        private func names(_ files: [String]) -> String {
            files.prefix(3).joined(separator: ", ") + (files.count > 3 ? ", …" : "")
        }

        static func == (a: Check, b: Check) -> Bool {
            a.target == b.target && a.ahead == b.ahead && a.conflicts == b.conflicts
                && a.others.map(\.thread) == b.others.map(\.thread) && a.others.map(\.files) == b.others.map(\.files)
        }
    }

    /// The last check of each thread (thread key).
    private static var checks: [UUID: Check] = [:]

    static func check(of key: UUID) -> Check? { checks[key] }

    /// Its work was brought in (or there's none): no line, no menu item, until it reports again.
    static func forget(_ key: UUID) { checks[key] = nil }

    // MARK: Git

    /// Runs git in `folder` and gives its exit status and output as they came (nil: no git).
    nonisolated static func gitStatus(_ arguments: [String], in folder: URL, timeout: TimeInterval = 20) async -> AgentDetector.RunResult? {
        guard let git = await AgentWorktrees.gitPath() else { return nil }
        return await AgentDetector.run(git, ["-C", folder.path] + arguments, environment: AgentWorktrees.environment, timeout: timeout,
                                       includeErrors: false)
    }

    /// The files merging `theirs` into `ours` would conflict in (empty: clean), without touching anything. Nil: git
    /// couldn't say (too old for `merge-tree --write-tree`, a missing branch).
    nonisolated static func conflicts(merging theirs: String, into ours: String, in root: URL) async -> [String]? {
        guard let result = await gitStatus(["merge-tree", "--write-tree", "--name-only", "--no-messages", ours, theirs], in: root),
              !result.timedOut else { return nil }
        switch result.status {
        case 0: return []
        case 1:
            // The tree's id, then one conflicted file per line.
            let lines = result.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            var files: [String] = []
            for line in lines.dropFirst() where !files.contains(line) { files.append(line) }
            return files
        default: return nil
        }
    }

    /// Commits on `branch` that `target` doesn't have (nil: git couldn't say).
    nonisolated static func ahead(_ branch: String, of target: String, in root: URL) async -> Int? {
        guard let result = await gitStatus(["rev-list", "--count", "\(target)..\(branch)"], in: root, timeout: 10), result.status == 0 else { return nil }
        return Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether the folder has uncommitted changes to files git tracks (which a merge could overwrite).
    nonisolated static func hasTrackedChanges(in root: URL) async -> Bool {
        guard let result = await gitStatus(["status", "--porcelain", "--untracked-files=no"], in: root, timeout: 10), result.status == 0
        else { return true }
        return !result.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: A thread's branch

    /// Where a thread's work is: the project's top folder and the thread's branch.
    struct Source: Equatable {
        var root: URL
        var branch: String
        /// "t3".
        var label: String
    }

    static func source(of chat: AgentPaneChat) -> Source? {
        let place = chat.workplace
        guard place.mode == .ownCopy, let root = place.folder, let branch = place.branch else { return nil }
        return Source(root: root, branch: branch, label: ProjectSpaces.threadID(of: chat) ?? "the thread")
    }

    /// A saved thread (asleep or resolved): its copy's branch is `aere/<its folder's name>` (`AgentWorktrees.makeCopy`), in
    /// the project's git folder.
    static func source(of record: ProjectChatRecord) async -> Source? {
        guard let cwd = record.cwd.map({ URL(fileURLWithPath: $0, isDirectory: true) }), AgentWorktrees.isAereCopy(cwd),
              let folder = AereProjects.project(record.projectID)?.folders.first(where: \.isGit),
              case .project(let root) = await AgentWorktrees.kind(of: folder.url) else { return nil }
        let branch = "aere/" + AgentWorktrees.slug(cwd.lastPathComponent, fallback: "copy")
        guard await gitStatus(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: root, timeout: 10)?.status == 0 else { return nil }
        return Source(root: root, branch: branch, label: record.number.map { "t\($0)" } ?? "the thread")
    }

    /// Checks `source` against the folder's branch and the other open threads' branches (nil: nothing to bring in, or git
    /// couldn't say).
    static func check(_ source: Source, besides key: UUID?, in space: UUID?) async -> Check? {
        guard let target = await AgentWorktrees.branch(of: source.root), target != source.branch,
              let count = await ahead(source.branch, of: target, in: source.root), count > 0,
              let files = await conflicts(merging: source.branch, into: target, in: source.root) else { return nil }
        var check = Check(target: target, ahead: count, conflicts: files)
        if let space {
            for other in ProjectSpaces.activeThreads(in: space) where other.projectKey != key {
                guard let theirs = Self.source(of: other), theirs.root.standardizedFileURL == source.root.standardizedFileURL,
                      (await ahead(theirs.branch, of: target, in: source.root) ?? 0) > 0,
                      let clash = await conflicts(merging: source.branch, into: theirs.branch, in: source.root), !clash.isEmpty else { continue }
                check.others.append((theirs.label, clash))
            }
        }
        return check
    }

    /// After a thread reported: its check again; the row, list_threads and (when it changed) the coordinator get it.
    static func recheck(_ chat: AgentPaneChat) async {
        guard let source = source(of: chat), let space = chat.projectSpaceID else { return }
        let found = await check(source, besides: chat.projectKey, in: space)
        guard found != checks[chat.projectKey] else { return }
        checks[chat.projectKey] = found
        ProjectSpaces.changed()
        if let found {
            ProjectInbox.tellCoordinator(about: chat, what: "has its branch \(source.branch) checked", text: found.line + ".")
        }
    }

    // MARK: Bringing it in

    enum BringResult: Equatable {
        case broughtIn(commits: Int, target: String)
        case nothingToBring
        case folderHasChanges
        case conflicts([String])
        case failed(String)
    }

    /// Merges `source` into the branch its folder is on, when that is safe (see the file's header).
    static func bringIn(_ source: Source) async -> BringResult {
        guard let target = await AgentWorktrees.branch(of: source.root) else { return .failed("the folder isn't on a branch") }
        guard let count = await ahead(source.branch, of: target, in: source.root), count > 0 else { return .nothingToBring }
        if await hasTrackedChanges(in: source.root) { return .folderHasChanges }
        guard let files = await conflicts(merging: source.branch, into: target, in: source.root) else {
            return .failed("git couldn't check it for conflicts")
        }
        guard files.isEmpty else { return .conflicts(files) }
        let message = "Bring in \(source.label)'s work from \(source.branch)"
        guard let result = await gitStatus(["merge", "--no-ff", "--no-edit", "-m", message, source.branch], in: source.root, timeout: 120),
              result.status == 0 else {
            // Nothing half-done is left in the person's folder.
            _ = await gitStatus(["merge", "--abort"], in: source.root)
            return .failed("git couldn't merge it")
        }
        return .broughtIn(commits: count, target: target)
    }

    /// What the person's message asks a thread whose branch conflicts.
    static func fixRequest(_ source: Source, target: String, files: [String]) -> String {
        "Your branch \(source.branch) conflicts with \(target) in \(files.prefix(5).joined(separator: ", ")). Merge \(target) "
            + "into your branch, fix the conflicts, commit, and report when it merges cleanly."
    }

    // MARK: Tidy

    /// At launch: `aere/…` branches no copy is on and that are merged into the folder's branch go (`git branch -d`).
    static func tidyMergedBranches() async -> [String] {
        var removed: [String] = []
        var roots: [URL] = []
        for project in AereProjects.allOpen() {
            for folder in project.folders where folder.isGit {
                guard case .project(let root) = await AgentWorktrees.kind(of: folder.url), !roots.contains(root) else { continue }
                roots.append(root)
            }
        }
        for root in roots {
            guard let head = await AgentWorktrees.branch(of: root),
                  let merged = await gitStatus(["for-each-ref", "--format=%(refname:short)", "--merged", head, "refs/heads/aere/"], in: root),
                  merged.status == 0,
                  let worktrees = await gitStatus(["worktree", "list", "--porcelain"], in: root), worktrees.status == 0 else { continue }
            let inUse = Set(worktrees.output.split(separator: "\n").compactMap { line -> String? in
                line.hasPrefix("branch refs/heads/") ? String(line.dropFirst("branch refs/heads/".count)) : nil
            })
            for branch in merged.output.split(separator: "\n").map(String.init) where branch.hasPrefix("aere/") && branch != head && !inUse.contains(branch) {
                if await gitStatus(["branch", "-d", branch], in: root, timeout: 10)?.status == 0 { removed.append(branch) }
            }
        }
        return removed
    }

    /// (Tests) Forgets the checks.
    static func resetForTests() { checks = [:] }
}
