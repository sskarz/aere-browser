//
//  ProjectThreadMerge.swift
//  Aere Browser
//
//  (2026-12-18, thread safety PR 2) Bringing a thread's work back, and knowing before that whether it fits:
//    • Check. When a thread with its own copy reports, Aere asks git, read only (`git merge-tree --write-tree`, which
//      changes no working file, branch or index: it only adds objects git keeps anyway), whether its branch merges into the branch the project's folder is on, and into each
//      other open thread's branch. Its row and `list_threads` say "Merges cleanly into main", "Conflicts with main in
//      README.md" or "Merges cleanly into main; conflicts with t2 in README.md"; the coordinator is told when it changes.
//    • Bring In. The person's thread menu: "Bring In…" merges the thread's branch into the folder's branch (`git merge
//      --no-ff`) after they confirm, only when the folder has no uncommitted changes to tracked files and git expects no
//      conflict. With a conflict the item is "Ask tN to Fix Conflicts": the person's message asks the thread to merge the
//      folder's branch into its own and fix them. The coordinator gets no merge tool: what is merged is the person's call.
//    • Tidy. At launch, `aere/…` branches that no copy is on and that are merged into the folder's branch are deleted
//      (`git branch -d`, which refuses anything not merged).
//

import AereAgentKit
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
        /// The last of them (its hash).
        var tip = ""
        /// Files that conflict with `target` (empty: it merges cleanly).
        var conflicts: [String]
        /// Other threads whose branches conflict with it ("t2": files).
        var others: [(thread: String, files: [String])] = []

        var line: String {
            var line = conflicts.isEmpty ? "Merges cleanly into \(target)" : "Conflicts with \(target) in \(names(conflicts))"
            if !others.isEmpty {
                line += "; conflicts with " + others.prefix(Self.maxNamed).map { "\($0.thread) in \(names($0.files))" }.joined(separator: ", ")
                if others.count > Self.maxNamed { line += " and \(others.count - Self.maxNamed) more threads" }
            }
            return line
        }

        /// Of many threads that clash only the first are named: the line stands in every row, note and list.
        private static let maxNamed = 6

        private func names(_ files: [String]) -> String {
            files.prefix(3).joined(separator: ", ") + (files.count > 3 ? ", …" : "")
        }

        static func == (a: Check, b: Check) -> Bool {
            a.target == b.target && a.ahead == b.ahead && a.tip == b.tip && a.conflicts == b.conflicts
                && a.others.map(\.thread) == b.others.map(\.thread) && a.others.map(\.files) == b.others.map(\.files)
        }
    }

    /// The last check of each thread (thread key).
    private static var checks: [UUID: Check] = [:]
    /// (Review) Bumped by every check started and every forget: an older check that finishes late is dropped.
    private static var generations: [UUID: Int] = [:]

    static func check(of key: UUID) -> Check? { checks[key] }

    /// Its work was brought in (or there's none): no line, no menu item, until it reports again.
    static func forget(_ key: UUID) {
        generations[key, default: 0] += 1
        checks[key] = nil
        ProjectThreadEdits.clearAlerts(of: key)
    }

    /// (Review) Bring In found conflicts the last check didn't (a saved thread can't be checked again): no Bring In now.
    static func found(_ files: [String], target: String, for key: UUID) {
        generations[key, default: 0] += 1
        var check = checks[key] ?? Check(target: target, ahead: 1, conflicts: [])
        check.target = target
        check.conflicts = files
        checks[key] = check
        ProjectSpaces.changed()
    }

    // MARK: Git

    /// Runs git in `folder` and gives its exit status and output as they came (nil: no git).
    nonisolated static func gitStatus(_ arguments: [String], in folder: URL, timeout: TimeInterval = 20, limit: Int = 65_536) async -> AgentDetector.RunResult? {
        guard let git = await AgentWorktrees.gitPath() else { return nil }
        return await AgentDetector.run(git, ["-C", folder.path] + arguments, environment: AgentWorktrees.environment, timeout: timeout,
                                       includeErrors: false, limit: limit)
    }

    /// The files merging `theirs` into `ours` would conflict in (empty: clean), without touching anything. Nil: git
    /// couldn't say (too old for `merge-tree --write-tree`, a missing branch).
    nonisolated static func conflicts(merging theirs: String, into ours: String, in root: URL) async -> [String]? {
        guard let result = await gitStatus(["-c", "core.quotePath=false", "merge-tree", "--write-tree", "--name-only", "--no-messages",
                                            ours, theirs], in: root),
              !result.timedOut else { return nil }
        switch result.status ?? -1 {
        case 0: return []
        case 1:
            // The tree's id, then one conflicted file per line.
            let lines = result.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            var files: [String] = []
            for line in lines.dropFirst() where !files.contains(line) { files.append(line) }
            // (Review) A conflict git named no file for is never "clean".
            return files.isEmpty ? nil : files
        default: return nil
        }
    }

    /// (Review, 2026-12-25) The first file in the folder that git doesn't know and that bringing `theirs` into `ours` would replace ("": none). Git
    /// itself replaces one that it ignores (a .env) without a word, whatever `--no-overwrite-ignore` says, and a merge that fails then deletes it.
    /// Nil: git couldn't say.
    nonisolated static func inTheWay(merging theirs: String, into ours: String, in root: URL) async -> String? {
        let limit = 8 * 1_024 * 1_024
        guard let merged = await gitStatus(["merge-tree", "--write-tree", "--no-messages", ours, theirs], in: root), merged.status == 0,
              let tree = merged.output.split(separator: "\n").first,
              let changes = await gitStatus(["diff", "--name-status", "--no-renames", "--diff-filter=ADT", "-z", ours, String(tree), "--"], in: root, limit: limit),
              changes.status == 0, changes.output.utf8.count < limit else { return nil }
        // "A", its path, "D", its path. (Most disks take "Readme" and "README" for one.)
        let hasCases = (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true
        let parts = changes.output.split(separator: "\0").map(String.init), pairs = stride(from: 0, to: parts.count - 1, by: 2).map { (parts[$0], parts[$0 + 1]) }
        @Sendable func plain(_ path: String) -> String { hasCases ? path : path.precomposedStringWithCanonicalMapping.lowercased() }
        let goes = Set(pairs.filter { $0.0 == "D" }.map { plain($0.1) })
        return await Task.detached(priority: .userInitiated) {
            // "T": a file that becomes a link, which is git's own, or another project in a folder that becomes a file.
            for (kind, path) in pairs where kind != "D" {
                // The file itself, or one where a folder of it has to be.
                var at = ""
                let steps = path.split(separator: "/")
                for (index, step) in steps.enumerated() {
                    at += (at.isEmpty ? "" : "/") + step
                    var info = stat()
                    guard lstat(root.path + "/" + at, &info) == 0 else { break }
                    let isFolder = info.st_mode & S_IFMT == S_IFDIR
                    if !isFolder {
                        if kind == "A", !goes.contains(plain(at)) { return at }
                        break
                    }
                    guard index == steps.count - 1 else { continue }
                    // A folder where the file has to be: nothing but what goes may be in it.
                    let inside = FileManager.default.enumerator(atPath: root.path + "/" + at)
                    while let name = inside?.nextObject() as? String {
                        if inside?.fileAttributes?[.type] as? FileAttributeType != .typeDirectory, !goes.contains(plain(at + "/" + name)) { return at + "/" + name }
                    }
                }
            }
            return ""
        }.value
    }

    /// Commits on `branch` that `target` doesn't have (nil: git couldn't say).
    nonisolated static func ahead(_ branch: String, of target: String, in root: URL) async -> Int? {
        guard let result = await gitStatus(["rev-list", "--count", "\(target)..\(branch)"], in: root, timeout: 10), result.status == 0 else { return nil }
        return Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated static func hash(_ name: String, in root: URL) async -> String? {
        guard let result = await gitStatus(["rev-parse", "--verify", "--quiet", "\(name)^{commit}"], in: root, timeout: 10), result.status == 0 else { return nil }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let root = source.root
        guard let target = await AgentWorktrees.branch(of: root), target != source.branch else { return nil }
        let others = (space.map(ProjectSpaces.activeThreads) ?? []).filter { $0.projectKey != key }.compactMap(Self.source(of:))
            .filter { $0.root.standardizedFileURL == root.standardizedFileURL }
        let tips = await tips(of: [target, source.branch] + others.map(\.branch), in: root)
        // (A tag of the same name: git then calls the branch "heads/main".)
        var ours = tips[target]
        if ours == nil { ours = await hash("HEAD", in: root) }
        guard let ours, let tip = tips[source.branch],
              let count = await knownAhead(tip, of: ours, in: root), count > 0,
              let files = await knownConflicts(merging: tip, into: ours, in: root) else { return nil }
        var check = Check(target: target, ahead: count, tip: tip, conflicts: files)
        for other in others {
            guard let theirs = tips[other.branch], (await knownAhead(theirs, of: ours, in: root) ?? 0) > 0,
                  let clash = await knownConflicts(merging: tip, into: theirs, in: root), !clash.isEmpty else { continue }
            check.others.append((other.label, clash))
        }
        return check
    }

    // (2026-12-29) Every report has every other thread's branch checked again against all the rest: with forty threads that is 1,600
    // pairs, nearly all of them the same commits as the last time. What git said about two commits stays true, so it is asked once.
    private static var counts: [String: Int] = [:]
    private static var clashes: [String: [String]] = [:]
    private static let maxKnown = 10_000

    /// The commit each of `branches` is on, in one call.
    nonisolated private static func tips(of branches: [String], in root: URL) async -> [String: String] {
        let start = "refs/heads/"
        guard let result = await gitStatus(["for-each-ref", "--format=%(objectname) %(refname)"] + Set(branches).sorted().map { start + $0 }, in: root,
                                           timeout: 10, limit: 1_024 * 1_024), result.status == 0 else { return [:] }
        var tips: [String: String] = [:]
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[1].hasPrefix(start) else { continue }
            tips[String(parts[1].dropFirst(start.count))] = String(parts[0])
        }
        return tips
    }

    private static func knownAhead(_ tip: String, of target: String, in root: URL) async -> Int? {
        let key = "\(tip) \(target)"
        if let known = counts[key] { return known }
        guard let count = await ahead(tip, of: target, in: root) else { return nil }
        if counts.count >= maxKnown { counts = [:] }
        counts[key] = count
        return count
    }

    private static func knownConflicts(merging theirs: String, into ours: String, in root: URL) async -> [String]? {
        let key = "\(theirs) \(ours)"
        if let known = clashes[key] { return known }
        guard let files = await conflicts(merging: theirs, into: ours, in: root) else { return nil }
        if clashes.count >= maxKnown { clashes = [:] }
        clashes[key] = files
        return files
    }

    /// After a thread reported: its check again, and (play-test, PR 235) every other open copy thread's of the project,
    /// whose clash with this one's new commits (or with a branch just brought in) would else stay unsaid.
    static func recheck(_ chat: AgentPaneChat, andOthers: Bool) async {
        await recheck(chat)
        guard andOthers, let space = chat.projectSpaceID else { return }
        await recheckThreads(in: space, except: chat.projectKey)
    }

    /// Every open copy thread of `space` checked again (after Bring In moved the folder's branch).
    /// One round at a time: forty reports at once would else run forty rounds of git side by side.
    static func recheckThreads(in space: UUID, except key: UUID? = nil) async {
        if let round = rounds[space] {
            looksAgain.insert(space)
            return await round.value
        }
        let round = Task { @MainActor in
            var skipped = key
            repeat {
                looksAgain.remove(space)
                for other in ProjectSpaces.activeThreads(in: space) where other.projectKey != skipped && source(of: other) != nil {
                    await recheck(other)
                }
                skipped = nil
            } while looksAgain.contains(space)
            rounds[space] = nil
        }
        rounds[space] = round
        await round.value
    }
    private static var rounds: [UUID: Task<Void, Never>] = [:]
    /// Something changed while a round ran: another one follows.
    private static var looksAgain: Set<UUID> = []

    /// One thread's check again; the row, list_threads and (when it changed) the coordinator get it.
    static func recheck(_ chat: AgentPaneChat) async {
        guard let source = source(of: chat), let space = chat.projectSpaceID else { return }
        let key = chat.projectKey
        generations[key, default: 0] += 1
        let generation = generations[key]
        let found = await check(source, besides: key, in: space)
        // (Review) A newer check, or Bring In, came while git answered: this one is old.
        guard generations[key] == generation else { return }
        let before = checks[key]
        guard found != before else { return }
        checks[key] = found
        ProjectSpaces.changed()
        // (Review) The coordinator hears only when what it says changes (a new commit alone doesn't).
        if let found, found.line != before?.line {
            ProjectInbox.tellCoordinator(about: chat, what: ProjectInbox.branchChecked(source.branch), text: found.line + ".", isBranch: true)
        }
    }

    // MARK: Bringing it in

    enum BringResult: Equatable {
        case broughtIn(commits: Int, target: String)
        case nothingToBring
        case folderHasChanges
        case conflicts([String])
        /// The folder is on another branch than the person was shown, or the thread's branch went on since.
        case folderMoved(from: String)
        case branchMoved
        /// Git refused or failed, and the folder is as it was.
        case failed(String)
        /// (Review) Git failed and the folder isn't as it was (a merge left half-done, or a merge commit made): the person
        /// looks at it.
        case needsLook(String)
    }

    /// The merge under way in each folder.
    private static var merging: [String: Task<BringResult, Never>] = [:]

    /// Merges `source` into the branch its folder is on, when that is safe (see the file's header). One at a time in a folder: the person may ask
    /// here and on a phone. `shown`: only what a phone showed, the branch it goes into and the last commit.
    static func bringIn(_ source: Source, shown: (target: String, tip: String)? = nil) async -> BringResult {
        let folder = source.root.standardizedFileURL.path, before = merging[folder]
        let mine = Task {
            _ = await before?.value
            return await merge(source, shown: shown)
        }
        merging[folder] = mine
        let result = await mine.value
        if merging[folder] == mine { merging[folder] = nil }
        return result
    }

    private static func merge(_ source: Source, shown: (target: String, tip: String)?) async -> BringResult {
        let target = await AgentWorktrees.branch(of: source.root)
        if let shown, shown.target != target { return .folderMoved(from: shown.target) }
        guard let target else { return .failed("the folder isn't on a branch") }
        guard let tip = await hash("refs/heads/\(source.branch)", in: source.root), let count = await ahead(tip, of: target, in: source.root), count > 0 else { return .nothingToBring }
        if let shown, shown.tip != tip { return .branchMoved }
        if await hasTrackedChanges(in: source.root) { return .folderHasChanges }
        guard let files = await conflicts(merging: tip, into: target, in: source.root) else {
            return .failed("git couldn't check it for conflicts")
        }
        guard files.isEmpty else { return .conflicts(files) }
        let head = await hash("HEAD", in: source.root)
        let message = "Bring in \(source.label)'s work from \(source.branch)"
        guard let lost = await inTheWay(merging: tip, into: target, in: source.root) else { return .failed("git couldn't check what it would replace") }
        guard lost.isEmpty else { return .failed("it would replace \(lost), which git doesn't keep") }
        let result = await gitRun(["merge", "--no-ff", "--no-edit", "-m", message, tip],
                                  in: source.root, timeout: 120)
        if result?.status == 0 { return .broughtIn(commits: count, target: target) }
        let why = result.map(Self.firstLine) ?? "git isn't there"
        // Nothing half-done is left in the person's folder, when git can take it back. (Another merge is the person's own.)
        if await hash("MERGE_HEAD", in: source.root) == tip { _ = await gitStatus(["merge", "--abort"], in: source.root, timeout: 30) }
        let after = await hash("HEAD", in: source.root)
        if await hash("MERGE_HEAD", in: source.root) != nil || head == nil || after != head {
            return .needsLook(why)
        }
        return .failed(why)
    }

    /// What came of it, for the person: said here (`BrowserWindowController.askBringIn`) or on the phone it was pressed on.
    static func settle(_ result: BringResult, source: Source, key: UUID, chat: AgentPaneChat?) -> (words: String, kind: PageNoticeView.Kind) {
        defer { ProjectSpaces.changed() }
        let folder = ProjectSpaces.shortPath(source.root)
        func lookAgain() { if let chat { Task { await recheck(chat) } } else { forget(key) } }
        switch result {
        case .broughtIn(let commits, let target):
            forget(key)
            if let chat { ProjectInbox.tellCoordinator(about: chat, what: "had its work brought into \(target) by the person", text: source.branch) }
            // (Play-test, PR 235) The folder's branch moved: the other threads' lines are checked against it again.
            if let space = chat?.projectSpaceID ?? ProjectChatStore.record(key)?.projectID {
                Task { await recheckThreads(in: space, except: key) }
            }
            return ("Brought \(source.label)'s \(commits) commit\(commits == 1 ? "" : "s") into \(target) in \(folder).", .saved)
        case .nothingToBring:
            forget(key)
            return ("There's nothing new on \(source.branch) to bring in.", .info)
        case .folderHasChanges:
            return ("\(folder) has uncommitted changes. Commit or put them aside, then bring \(source.label)'s work in.", .problem)
        case .conflicts(let files):
            if let chat { Task { await recheck(chat) } } else { found(files, target: check(of: key)?.target ?? "its branch", for: key) }
            return ("\(source.label)'s branch now conflicts in \(files.prefix(3).joined(separator: ", ")). Nothing was changed.", .problem)
        case .folderMoved(let from):
            lookAgain()
            return ("\(folder) isn't on \(from) any more. Nothing was changed.", .problem)
        case .branchMoved:
            lookAgain()
            return ("\(source.label) went on working since. Nothing was changed.", .problem)
        case .failed(let why):
            return ("Couldn't bring \(source.label)'s work in: \(why). Nothing was changed.", .problem)
        case .needsLook(let why):
            return ("Bringing \(source.label)'s work in stopped partway (\(why)). Look at \(folder) before going on.", .problem)
        }
    }

    /// The same offer as the thread's menu here makes, for a phone's.
    static func offer(of key: UUID) -> RemoteMerge? {
        guard let check = check(of: key) else { return nil }
        guard !check.conflicts.isEmpty else { return RemoteMerge(into: check.target, commits: check.ahead, commit: check.tip) }
        guard let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }), let source = source(of: chat) else { return nil }
        return RemoteMerge(into: check.target, commits: check.ahead, commit: check.tip, asks: fixRequest(source, target: check.target, files: check.conflicts))
    }

    /// Runs git with what it said on its error output too (for its reason).
    nonisolated private static func gitRun(_ arguments: [String], in folder: URL, timeout: TimeInterval) async -> AgentDetector.RunResult? {
        guard let git = await AgentWorktrees.gitPath() else { return nil }
        return await AgentDetector.run(git, ["-C", folder.path] + arguments, environment: AgentWorktrees.environment, timeout: timeout,
                                       includeErrors: true)
    }

    /// Git's reason, one line ("it took too long" when it did).
    nonisolated private static func firstLine(_ result: AgentDetector.RunResult) -> String {
        if result.timedOut { return "it took too long" }
        let line = result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return String((line.map(AgentWorktrees.plainLine) ?? "git stopped (exit \(result.status ?? -1))").prefix(200))
    }

    /// What the person's message asks a thread whose branch conflicts.
    static func fixRequest(_ source: Source, target: String, files: [String]) -> String {
        "Your branch \(source.branch) conflicts with \(target) in \(files.prefix(5).joined(separator: ", ")). Merge \(target) "
            + "into your branch, fix the conflicts, commit, and report when it merges cleanly."
    }

    // MARK: Tidy

    /// At launch: `aere/…` branches no copy is on and that are merged into the folder's branch go (`git branch -d`).
    /// `folders`: (tests) only these git projects (nil: every open project's).
    static func tidyMergedBranches(in folders: [URL]? = nil) async -> [String] {
        var removed: [String] = []
        var roots: [URL] = []
        for url in folders ?? AereProjects.allOpen().flatMap({ $0.folders.filter(\.isGit).map(\.url) }) {
            guard case .project(let root) = await AgentWorktrees.kind(of: url), !roots.contains(root) else { continue }
            roots.append(root)
        }
        // (Review) A branch an open chat will make its copy on again stays, merged or not.
        let wanted = Set(ProjectSpaces.allChats.flatMap { [$0.workplace.branch, $0.workplace.copyStartPoint].compactMap { $0 } })
        for root in roots {
            guard let head = await AgentWorktrees.branch(of: root),
                  let merged = await gitStatus(["for-each-ref", "--format=%(refname:short)", "--merged", head, "refs/heads/aere/"], in: root),
                  merged.status == 0,
                  let worktrees = await gitStatus(["worktree", "list", "--porcelain"], in: root), worktrees.status == 0 else { continue }
            let inUse = Set(worktrees.output.split(separator: "\n").compactMap { line -> String? in
                line.hasPrefix("branch refs/heads/") ? String(line.dropFirst("branch refs/heads/".count)) : nil
            })
            for branch in merged.output.split(separator: "\n").map(String.init)
            where branch.hasPrefix("aere/") && branch != head && !inUse.contains(branch) && !wanted.contains(branch) {
                if await gitStatus(["branch", "-d", branch], in: root, timeout: 10)?.status == 0 { removed.append(branch) }
            }
        }
        return removed
    }

    /// (Tests) Forgets the checks.
    static func resetForTests() {
        checks = [:]
        rounds.values.forEach { $0.cancel() }
        rounds = [:]
        looksAgain = []
        generations = [:]
        merging = [:]
        counts = [:]
        clashes = [:]
    }
}
