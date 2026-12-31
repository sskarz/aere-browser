//
//  AgentWorktrees.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) A chat's own copy of a git project: `git worktree add -b aere/<name>` into
//  Aere's copies folder (`~/.aere/copies/<project>-<hash>/<name>`, `~/.aere-dev/…` for Dev builds: outside the project
//  and without spaces in the path, which some build tools trip on), and what happens to it when the chat closes:
//    - nothing changed: the copy and its branch go;
//    - only commits: the copy goes, the branch (with its commits) stays in the project;
//    - changes not committed: the person is asked (from the pane), else the copy is kept.
//  Git runs as `/usr/bin/git` (Apple's), or Homebrew's when there is one, with no prompts (`GIT_TERMINAL_PROMPT=0`).
//  Without Apple's developer tools there is no git: `installDeveloperTools()` opens Apple's own installer (no
//  password, nothing global changed by Aere).
//

import Foundation
import os

nonisolated enum AgentWorktrees {
    enum Failure: Error, LocalizedError, Equatable {
        case needsDeveloperTools
        case noCommits
        case git(String)
        /// (Beta 26 review) A reopened chat's copy whose old place isn't one Aere can make it again in.
        case cannotRemakeHere
        /// (Beta 26 review) Another chat is making the same copy again right now.
        case remakeInProgress

        var errorDescription: String? {
            switch self {
            case .needsDeveloperTools: "Making a copy needs Apple's developer tools, which aren't on this Mac yet."
            case .noCommits: "This project has no commits yet, so there's nothing to copy. Work in the folder itself instead."
            case .git(let why): "Git couldn't make the copy: \(why)"
            case .cannotRemakeHere: "This chat's own copy can't go back where it was."
            case .remakeInProgress: "Another chat is making this chat's own copy again right now."
            }
        }
    }

    private static let log = Logger(subsystem: "com.sanskarthapa.Aere-Browser", category: "agent-copies")

    /// (Beta 26 review) The pane's one plain sentence when a reopened chat's own copy can't be made again (the chat
    /// then starts without it). Never git's own words: what git said goes to the log only.
    static func remakeFailureMessage(_ error: Error) -> String {
        let message: String
        switch error as? Failure {
        case .needsDeveloperTools?:
            message = "This chat's own copy needs Apple's developer tools to be made again, so the chat starts without it."
        case .noCommits?:
            message = "This chat's project folder is gone or has nothing to copy yet, so the chat starts without its own copy."
        case .cannotRemakeHere?:
            message = "This chat's own copy can't go back where it was, so the chat starts without it."
        case .remakeInProgress?:
            message = "Another chat is making this chat's own copy again right now, so this one starts without it."
        case .git?, nil:
            message = "Aere couldn't make this chat's own copy again, so the chat starts without it."
        }
        log.error("Remaking a chat's copy failed: \(String(describing: error), privacy: .private)")
        return message
    }

    /// What a folder is, for the "Work in" picker.
    enum FolderKind: Equatable, Sendable {
        /// A git project; `root` is its top folder.
        case project(root: URL)
        case plainFolder
        /// No git on this Mac (Apple's developer tools aren't installed).
        case noGit
    }

    /// What a closing copy holds.
    struct CopyState: Equatable, Sendable {
        var hasUncommittedChanges: Bool
        var hasCommits: Bool
        var exists: Bool
        /// On no branch, or in the middle of a merge or rebase: commits made in it may be on no branch of the project.
        var isOffBranch = false
        /// The copy's own branch, when it has commits.
        var branches: [String] = []
        /// Another branch the copy is on now, with commits its own didn't start from: the chat's, or there before it.
        var otherBranch: String?

        /// It may hold work that would be gone with it.
        var holdsWork: Bool { hasUncommittedChanges || isOffBranch }
    }

    // MARK: Where

    /// (Tests) Copies go here instead.
    nonisolated(unsafe) static var rootOverride: URL?

    static var root: URL {
        if let rootOverride { return rootOverride }
        let name = AereBuildIdentity.current.isDev ? ".aere-dev" : ".aere"
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent(name, isDirectory: true).appendingPathComponent("copies", isDirectory: true)
    }

    /// Whether `url` is one of Aere's copies (only those are ever removed).
    static func isAereCopy(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path + "/"
        return path.hasPrefix(base) && path.count > base.count && !path.contains("/../")
    }

    // MARK: Git

    /// (Tests) Pretends git is missing.
    nonisolated(unsafe) static var pretendNoGit = false

    /// Homebrew's git when there is one, else Apple's (which needs the developer tools: without them `/usr/bin/git` is
    /// a stub that pops Apple's install dialog, so it's only used once `xcode-select -p` finds the tools).
    static func gitPath() async -> String? {
        if pretendNoGit { return nil }
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git"] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { return nil }
        // (Nightly review) Once the developer tools are found, don't ask `xcode-select` again before every git call. Not
        // remembered while they're missing, so installing them is noticed.
        if appleGitReady.withLock({ $0 }) { return "/usr/bin/git" }
        let tools = await AgentDetector.run("/usr/bin/xcode-select", ["-p"], environment: environment, timeout: 5)
        guard tools.status == 0 else { return nil }
        appleGitReady.withLock { $0 = true }
        return "/usr/bin/git"
    }

    private static let appleGitReady = OSAllocatedUnfairLock(initialState: false)

    /// Opens Apple's installer for its developer tools (git comes with them). Returns false when it couldn't open.
    @discardableResult
    static func installDeveloperTools() async -> Bool {
        let result = await AgentDetector.run("/usr/bin/xcode-select", ["--install"], environment: environment, timeout: 15,
                                             includeErrors: true)
        // Exit 1 with "already installed" counts too: there's nothing to install.
        return result.status == 0 || result.output.lowercased().contains("already installed")
    }

    /// (Nightly review) The person's login environment, as the agent launcher read it (nil until then). Git runs the
    /// repo's own hooks and filters (husky, lefthook, git-lfs) when it makes a copy; they need the person's PATH and
    /// settings, as in their Terminal.
    static var loginEnvironment: [String: String]? {
        get { login.withLock { $0 } }
        set { login.withLock { $0 = newValue } }
    }
    private static let login = OSAllocatedUnfairLock<[String: String]?>(initialState: nil)

    static var environment: [String: String] {
        if var env = loginEnvironment {
            // Never inherit a git repo/index override, and never wait for a password prompt nobody sees.
            for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"] { env[name] = nil }
            env["GIT_TERMINAL_PROMPT"] = "0"
            if env["HOME"] == nil { env["HOME"] = NSHomeDirectory() }
            return env
        }
        let process = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "HOME": NSHomeDirectory(),
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": process["LANG"] ?? "en_US.UTF-8",
            "GIT_TERMINAL_PROMPT": "0",
        ]
        for name in ["USER", "LOGNAME", "TMPDIR"] { if let value = process[name] { env[name] = value } }
        return env
    }

    /// Runs git in `folder`; nil output when it failed (the first line of what it said goes in `error`).
    /// `includeErrors`: what it said on its error output too (a warning there would count as a changed file).
    /// `limit`: how much of its answer is read (bytes, from the start).
    static func git(_ arguments: [String], in folder: URL, timeout: TimeInterval = 20, includeErrors: Bool = true,
                    limit: Int = 65_536) async throws -> String {
        try await gitRun(arguments, in: folder, timeout: timeout, includeErrors: includeErrors, limit: limit).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The same, with what git said as it came (`output` at most `limit` bytes, `bytes` all of them).
    static func gitRun(_ arguments: [String], in folder: URL, timeout: TimeInterval = 20, includeErrors: Bool = true,
                       limit: Int = 65_536) async throws -> AgentDetector.RunResult {
        guard let git = await gitPath() else { throw Failure.needsDeveloperTools }
        let result = await AgentDetector.run(git, ["-C", folder.path] + arguments, environment: environment, timeout: timeout,
                                             includeErrors: includeErrors, limit: limit)
        guard result.status == 0 else {
            if result.timedOut { throw Failure.git("it took too long.") }
            let line = result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }.map(plainLine) ?? (result.launchError ?? "exit \(result.status ?? -1)")
            throw Failure.git(String(line.prefix(200)))
        }
        return result
    }

    /// Copies on their way out: one is moved here in one step, then deleted. Nothing else is ever put here, so what a quit
    /// left here is finished at the next launch (`finishRemovals`), and no list shows it.
    static var removingFolder: URL { root.appendingPathComponent(".removing", isDirectory: true) }

    /// Moves `copy` (inside the copies folder) to `removingFolder`. Nil: it stays where it is.
    static func setAside(_ copy: URL) -> URL? {
        guard isInsideCopies(copy) else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: removingFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let going = removingFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (try? fm.moveItem(at: copy, to: going)) == nil ? nil : going
    }

    /// Deletes what removals cut short by a quit left in `removingFolder` (the person chose to delete each of them).
    @concurrent
    static func finishRemovals() async {
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(at: removingFolder, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: item) }
    }

    /// One line of git's output with control characters (colour codes, bidi marks) taken out.
    static func plainLine(_ text: String) -> String {
        let plain = text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        let scalars = plain.unicodeScalars.filter { scalar in
            let category = scalar.properties.generalCategory
            return !(category == .control || category == .format || category == .lineSeparator || category == .paragraphSeparator)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    // MARK: Folders

    static func kind(of folder: URL) async -> FolderKind {
        guard await gitPath() != nil else {
            // Without git a folder can still be worked in; a project just can't be copied.
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) ? .noGit : .plainFolder
        }
        guard let top = try? await git(["rev-parse", "--show-toplevel"], in: folder, timeout: 10), top.hasPrefix("/") else {
            // (Hand check of PR 364) Git had to wait for macOS's question about the Documents folder, and the project counted as a
            // plain folder: a chat meant to have its own copy would have worked in the project itself. It stays a project;
            // when git still can't read it, making the copy fails where the person sees it.
            return await projectTop(of: folder).map { .project(root: $0) } ?? .plainFolder
        }
        return .project(root: URL(fileURLWithPath: top, isDirectory: true).standardizedFileURL)
    }

    /// Synchronous fast check for the top folder of the git project that `folder` is or is in: the nearest ancestor
    /// with a `.git` file (worktree/submodule) or a `.git` directory containing a `HEAD` file.
    nonisolated static func projectTopSync(of folder: URL) -> URL? {
        let fm = FileManager.default
        var top = folder.resolvingSymlinksInPath().standardizedFileURL
        while true {
            let dot = top.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: dot.path, isDirectory: &isDirectory),
               !isDirectory.boolValue || fm.fileExists(atPath: dot.appendingPathComponent("HEAD").path) { return top }
            guard top.path != "/" else { return nil }
            top = top.deletingLastPathComponent().standardizedFileURL
        }
    }

    /// The top folder of the project that `folder` is or is in, without asking git: the nearest one with a `.git` file (a worktree
    /// or a submodule), or a `.git` folder with a HEAD in it (git passes over any other).
    @concurrent
    nonisolated static func projectTop(of folder: URL) async -> URL? {
        projectTopSync(of: folder)
    }

    /// Whether the git project at `root` has no commit at all yet (a fresh `git init`). Any git failure answers false,
    /// so making the copy then fails where the person sees it (an agent never lands in the real folder by accident).
    static func hasNoCommitsYet(_ root: URL) async -> Bool {
        guard let out = try? await git(["rev-list", "-n", "1", "--all"], in: root, timeout: 10) else { return false }
        return out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Making a copy

    /// Copies being made again right now (paths).
    private static let remaking = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// Makes the copy of `project` (a git project's top folder) for a chat with `agent`: a new branch `aere/<agent>-<4
    /// hex>` from the project's current commit, checked out in `root/<project>-<hash>/<agent>-<4 hex>`.
    /// (Playtest) `at`: a removed copy of a reopened chat, made again at the same path (one of Aere's copies that isn't
    /// there): on its old branch `aere/<folder name>` when that is still in the project (its commits with it), else on a
    /// new branch of that name from the project's current commit.
    /// `startPoint`: (PR 2 review) a branch the copy starts from instead of the project's HEAD (Switch agent: the
    /// earlier chat's branch).
    /// `holder`/`named`: (PR 3) the copy goes to `holder/named` (a workbench's entry, named after its folder) on a new
    /// `aere/<agent>-xxxx` branch.
    static func makeCopy(of project: URL, agent: String, at remake: URL? = nil, startPoint: String? = nil,
                         in givenHolder: URL? = nil, named givenName: String? = nil) async throws -> AgentChatWorkplace {
        let head: String
        do {
            head = try await git(["rev-parse", "--verify", (startPoint.map { "refs/heads/\($0)" } ?? "HEAD") + "^{commit}"],
                                 in: project, timeout: 10)
        } catch Failure.git(let why) {
            // (A project git can't read may well have commits: "work in the folder itself" would be the wrong advice.)
            guard AgentWorkplaceMemory.isFolder(project.path) else { throw Failure.noCommits }
            if await hasNoCommitsYet(project) { throw Failure.noCommits }
            throw Failure.git(startPoint.map { "it can't find the branch \($0)." } ?? why)
        }
        var name = ""
        var branch = ""
        var reusesBranch = false
        let holder: URL
        if let remake {
            let copy = remake.standardizedFileURL
            guard isAereCopy(copy), isAereCopy(copy.deletingLastPathComponent()), !FileManager.default.fileExists(atPath: copy.path)
            else { throw Failure.cannotRemakeHere }
            // (Review) One remake per folder at a time: a second reopen of the same chat never cleans up the first's copy.
            guard remaking.withLock({ $0.insert(copy.path).inserted }) else {
                throw Failure.remakeInProgress
            }
        }
        defer { if let remake { _ = remaking.withLock { $0.remove(remake.standardizedFileURL.path) } } }
        if let remake {
            let copy = remake.standardizedFileURL
            // (Review) A copy folder deleted by hand is still listed by git: forget that one entry (only that path).
            _ = try? await git(["worktree", "remove", "--force", copy.path], in: project, timeout: 30)
            holder = copy.deletingLastPathComponent()
            name = copy.lastPathComponent
            branch = "aere/\(slug(name, fallback: "copy"))"
            reusesBranch = (try? await git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: project, timeout: 10)) != nil
        } else if let givenHolder, let givenName, isAereCopy(givenHolder) {
            holder = givenHolder
            name = givenName
        } else {
            let projectName = slug(project.lastPathComponent, fallback: "project")
            holder = root.appendingPathComponent("\(projectName)-\(shortHash(project.standardizedFileURL.path))", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let base = slug(agent, fallback: "agent")
        let placed = givenHolder != nil && givenName != nil && remake == nil
        for _ in 0..<8 where remake == nil {
            let unique = "\(base)-\(String(format: "%04x", UInt16.random(in: 0...UInt16.max)))"
            if !placed { name = unique }
            branch = "aere/\(unique)"
            let taken = (try? await git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: project, timeout: 10)) != nil
            if !taken, placed || !FileManager.default.fileExists(atPath: holder.appendingPathComponent(name).path) { break }
        }
        if placed, FileManager.default.fileExists(atPath: holder.appendingPathComponent(name).path) { throw Failure.cannotRemakeHere }
        let copy = holder.appendingPathComponent(name, isDirectory: true)
        // A big project takes a while to check out (aere-browser: a few seconds).
        do {
            let arguments = reusesBranch ? ["worktree", "add", copy.path, branch] : ["worktree", "add", "-b", branch, copy.path, head]
            _ = try await git(arguments, in: project, timeout: 180)
        } catch {
            // (Review) A failed or timed-out checkout leaves nothing behind: its folder, its worktree entry, and the
            // branch (which can't have commits of its own yet).
            if isAereCopy(copy) {
                _ = try? await git(["worktree", "remove", "--force", copy.path], in: project, timeout: 30)
                try? FileManager.default.removeItem(at: copy)
                await forgetEntry(of: copy, in: project)
            }
            if !reusesBranch,
               let tip = try? await git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: project, timeout: 10),
               tip == head {
                _ = try? await git(["branch", "-D", branch], in: project, timeout: 10)
            }
            throw error
        }
        var workplace = AgentChatWorkplace.ownCopy(of: project)
        workplace.copy = copy.standardizedFileURL
        workplace.branch = branch
        workplace.baseCommit = head
        return workplace
    }

    /// Lowercase letters, digits and dashes (≤ 40), or `fallback`.
    static func slug(_ text: String, fallback: String) -> String {
        var out = ""
        var dash = false
        for scalar in text.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                out.unicodeScalars.append(scalar)
                dash = false
            } else if !dash, !out.isEmpty {
                out.append("-")
                dash = true
            }
            if out.count >= 40 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? fallback : out
    }

    /// A short, stable hash of `text` (FNV-1a, 6 hex digits), so two projects with the same name don't share a folder.
    static func shortHash(_ text: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(format: "%06x", hash & 0xFFFFFF)
    }

    // MARK: When the chat closes

    /// `git status --porcelain` without Claude Code's own per-folder answers (`.claude/settings.local.json`, which Aere's
    /// .mcp.json card writes there as Claude Code would): they aren't work, so a copy holding only them is still clean.
    nonisolated static func workStatus(_ status: String, in copy: URL) -> String {
        status.split(separator: "\n", omittingEmptySubsequences: true).filter { line in
            let path = line.dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard line.hasPrefix("?? ") else { return true }
            if path == ".claude/settings.local.json" { return false }
            if path == ".claude/" {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: copy.appendingPathComponent(".claude").path)) ?? []
                return names.filter { $0 != ".DS_Store" } != ["settings.local.json"]
            }
            return true
        }.joined(separator: "\n")
    }

    static func state(of workplace: AgentChatWorkplace) async -> CopyState {
        guard workplace.mode == .ownCopy, let copy = workplace.copy, FileManager.default.fileExists(atPath: copy.path) else {
            return CopyState(hasUncommittedChanges: false, hasCommits: false, exists: false)
        }
        // Unknown means "keep it": a copy is only removed when git says it's clean.
        let status = (try? await git(["status", "--porcelain", "--untracked-files=normal"], in: copy)).map { workStatus($0, in: copy) }
        let current = await branch(of: copy)
        // Commits on the copy's own branch or wherever the copy is now (the agent may have switched branches).
        var commits = true
        var branches: [String] = []
        var other: String?
        if let base = workplace.baseCommit {
            let onHead = await commitCount(base: base, tip: "HEAD", in: copy)
            var onOwnBranch: Int? = 0
            if let branch = workplace.branch {
                onOwnBranch = await commitCount(base: base, tip: "refs/heads/\(branch)", in: copy)
                if let onOwnBranch, onOwnBranch > 0 { branches.append(branch) }
            }
            if let onHead, onHead > 0, current != workplace.branch { other = current }
            commits = (onHead ?? 1) > 0 || (onOwnBranch ?? 1) > 0
        }
        return CopyState(hasUncommittedChanges: status.map { !$0.isEmpty } ?? true, hasCommits: commits, exists: true,
                         isOffBranch: current == nil, branches: branches, otherBranch: other)
    }

    /// The branch `copy` is on, with no merge or rebase left half-done in it. Nil: commits made in it may be on no branch of
    /// the project (or git couldn't say), so they would go with the copy.
    static func branch(of copy: URL) async -> String? {
        guard let branch = try? await git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: copy, timeout: 10, includeErrors: false),
              !branch.isEmpty,
              let gitFolder = try? await git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy, timeout: 10, includeErrors: false),
              gitFolder.hasPrefix("/"), !isHalfDone(URL(fileURLWithPath: gitFolder, isDirectory: true)) else { return nil }
        return branch
    }

    /// Whether a merge, a rebase, a cherry-pick, a revert or a bisect isn't finished in the copy with this git folder.
    nonisolated private static func isHalfDone(_ gitFolder: URL) -> Bool {
        ["rebase-merge", "rebase-apply", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"].contains {
            FileManager.default.fileExists(atPath: gitFolder.appendingPathComponent($0).path)
        }
    }

    /// Commits in `base..tip` (nil: git couldn't say).
    private static func commitCount(base: String, tip: String, in folder: URL) async -> Int? {
        guard let count = try? await git(["rev-list", "--count", "\(base)..\(tip)"], in: folder) else { return nil }
        return Int(count)
    }

    /// Removes the copy (with `discardChanges`, even when it holds work: `CopyState.holdsWork`) and, when it has no commits
    /// of its own, its branch. Never touches a folder outside Aere's copies folder. Returns false when the copy was kept (it
    /// holds work now and `discardChanges` is off).
    @discardableResult
    static func removeCopy(_ workplace: AgentChatWorkplace, discardChanges: Bool) async throws -> Bool {
        guard workplace.mode == .ownCopy, let copy = workplace.copy, let project = workplace.folder, isAereCopy(copy) else { return false }
        let state = await state(of: workplace)
        // `git worktree prune` would drop every missing worktree's entry (the person's own too, e.g. on a volume that
        // isn't mounted), so only this copy's own entry goes, and only when its folder is gone.
        var prune = !state.exists
        if state.exists {
            guard discardChanges || !state.holdsWork else { return false }
            var arguments = ["worktree", "remove", copy.path]
            if discardChanges { arguments.insert("--force", at: 2) }
            do {
                _ = try await git(arguments, in: project, timeout: 60)
            } catch {
                // The project moved or was deleted: the copy is ours, remove it directly. (Review) Also when git won't because of
                // a submodule, as long as it was never fetched here and nothing else is in the copy.
                var isEmptied = false
                if "\(error)".contains("submodules") {
                    let now = await AgentCopyContents.check(copy)
                    isEmptied = now.isOnlyFiles && now.files == 0
                }
                guard !FileManager.default.fileExists(atPath: project.path) || discardChanges || isEmptied else { throw error }
                try? FileManager.default.removeItem(at: copy)
                prune = true
            }
        }
        if prune { await forgetEntry(of: copy, in: project) }
        if let branch = workplace.branch, branch.hasPrefix("aere/"), !state.hasCommits {
            // (Of a copy that is gone nobody could count the commits: git takes that branch only when nothing is lost with it.)
            _ = try? await git(["branch", state.exists ? "-D" : "-d", branch], in: project, timeout: 10)
        }
        // The project's holder folder (a workbench, for a workbench's part) goes once it is empty. (Nightly review B9)
        // `rmdir` only: it removes an empty folder and nothing else, so nothing put there meanwhile can go with it.
        let holder = copy.deletingLastPathComponent()
        if isAereCopy(holder) { _ = Darwin.rmdir(holder.path) }
        return true
    }

    /// Removes git's record of the copy at `copy` (its folder is already gone): the one `<common dir>/worktrees/<id>`
    /// whose `gitdir` file points into it. Never any other worktree's entry. (Nightly review)
    private static func forgetEntry(of copy: URL, in project: URL) async {
        guard let common = try? await git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: project, timeout: 10),
              !common.isEmpty else { return }
        let entries = URL(fileURLWithPath: common, isDirectory: true).appendingPathComponent("worktrees", isDirectory: true)
        let fm = FileManager.default
        // (The folder is gone, and Foundation resolves no links in the path of one: the folder it was in is still there.)
        func real(_ folder: URL) -> String {
            let folder = folder.standardizedFileURL
            return folder.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(folder.lastPathComponent).path
        }
        let target = real(copy)
        guard let ids = try? fm.contentsOfDirectory(at: entries, includingPropertiesForKeys: nil) else { return }
        for entry in ids {
            guard let pointer = try? String(contentsOf: entry.appendingPathComponent("gitdir"), encoding: .utf8) else { continue }
            let gitFile = URL(fileURLWithPath: pointer.trimmingCharacters(in: .whitespacesAndNewlines))
            if real(gitFile.deletingLastPathComponent()) == target, !fm.fileExists(atPath: gitFile.path) {
                try? fm.removeItem(at: entry)
            }
        }
    }

    // MARK: Deleting a project (Agent experience PR B)

    /// A worktree has a `.git` file; a repository has a folder (and a link is neither).
    nonisolated static func isWorktreeFolder(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appendingPathComponent(".git").path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Whether `url` is really inside the copies folder once links are followed (a link put in the way leads elsewhere).
    static func isInsideCopies(_ url: URL) -> Bool {
        guard isAereCopy(url) else { return false }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(base)
    }

    /// Whether a folder among the copies is where Aere made it, with no link in its place or on the way to it. (Of a folder elsewhere: yes.)
    static func isInItsPlace(_ url: URL) -> Bool {
        guard isAereCopy(url) else { return true }
        let below = url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count)
        return url.standardizedFileURL.resolvingSymlinksInPath().path == root.standardizedFileURL.resolvingSymlinksInPath().path + below
    }

    /// The `.git` folder shared by the worktrees of the project that holds `folder` (it or a folder above it), read from
    /// the project itself.
    nonisolated static func commonGitFolder(of folder: URL) -> URL? {
        let fm = FileManager.default
        var top = folder.standardizedFileURL
        while true {
            let dot = top.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: dot.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return dot }
                // The project is itself a worktree (or a submodule): its git folder names the shared one.
                guard let own = path(in: dot, after: "gitdir:", from: top) else { return nil }
                return path(in: own.appendingPathComponent("commondir"), after: "", from: own) ?? own
            }
            guard top.path != "/" else { return nil }
            top = top.deletingLastPathComponent().standardizedFileURL
        }
    }

    /// The path on the first line of a git pointer file (after `prefix`), taken from `base` when it is relative.
    nonisolated private static func path(in file: URL, after prefix: String, from base: URL) -> URL? {
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix(prefix) else { return nil }
        let path = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        return (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
    }

    /// (Review H1) git's record of the copy at `copy`: the one `<shared .git>/worktrees/<id>` of a project in `projects`
    /// whose `gitdir` file points back at it. Found from the project's side only: the copy's own `.git` file can be
    /// rewritten by the agent that works there, so what it says is never used.
    nonisolated static func entry(of copy: URL, in projects: [URL]) -> URL? {
        let fm = FileManager.default
        let target = copy.standardizedFileURL.resolvingSymlinksInPath().path
        for project in projects {
            guard let common = commonGitFolder(of: project) else { continue }
            let entries = common.appendingPathComponent("worktrees", isDirectory: true)
            for id in (try? fm.contentsOfDirectory(at: entries, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? [] {
                guard (try? id.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
                      let gitFile = path(in: id.appendingPathComponent("gitdir"), after: "", from: id),
                      gitFile.lastPathComponent == ".git",
                      gitFile.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path == target else { continue }
                return id
            }
        }
        return nil
    }

    /// A copy moved to `moved`, whose record is `entry` (found before the move): each points at the other again, as
    /// `git worktree repair` would do.
    nonisolated static func connect(_ moved: URL, to entry: URL) {
        let gitFile = moved.appendingPathComponent(".git")
        try? "gitdir: \(entry.path)\n".write(to: gitFile, atomically: true, encoding: .utf8)
        try? "\(gitFile.path)\n".write(to: entry.appendingPathComponent("gitdir"), atomically: true, encoding: .utf8)
    }

    // MARK: Leftovers (Project Spaces, step 1 follow-up)

    /// What the launch sweep did.
    struct SweepResult: Equatable, Sendable {
        var removed: [URL] = []
        var kept: [URL] = []
    }

    /// At launch no chat holds a copy yet, so copies left behind (Aere quit or crashed with chats open) are tidied: a
    /// copy with nothing uncommitted is removed, and its branch too unless it holds commits that aren't in the project
    /// (`git branch -d` refuses those, so work is never lost). A copy with uncommitted changes is kept, and so is any
    /// copy under `keeping` (the saved last chat works there). Only folders inside the copies folder are touched.
    static func sweepLeftoverCopies(keeping: Set<String> = [], madeBefore: Date? = nil,
                                    inUse: @escaping @Sendable (String) async -> Bool = { _ in false }) async -> SweepResult {
        var result = SweepResult()
        let fm = FileManager.default
        await finishRemovals()
        guard await gitPath() != nil,
              let holders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return result }
        let kept = Set(keeping.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path })
        // (Agents redesign PR 3) A workbench (`workbench/<project>/<thread>`) is swept like a holder of copies; its links
        // to folders go with it (only the links, never what they point at).
        var all = holders.filter { $0.lastPathComponent != AgentWorkbench.folderName && !$0.lastPathComponent.hasPrefix(".") }
        var workbenches: [URL] = []
        for project in (try? fm.contentsOfDirectory(at: AgentWorkbench.root, includingPropertiesForKeys: nil)) ?? [] {
            workbenches += (try? fm.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? []
        }
        all += workbenches
        for holder in all where isAereCopy(holder) {
            let isWorkbench = workbenches.contains(holder)
            let holderPath = holder.standardizedFileURL.path
            if isWorkbench {
                let made = (try? holder.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                let fresh = madeBefore.map { limit in made.map { $0 >= limit } ?? true } ?? false
                if fresh || kept.contains(where: { $0 == holderPath || $0.hasPrefix(holderPath + "/") }) {
                    result.kept.append(holder)
                    continue
                }
            }
            let keptBefore = result.kept.count
            guard let copies = try? fm.contentsOfDirectory(at: holder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            else { continue }
            for copy in copies where isAereCopy(copy) {
                // (Review) Never follow a link: a workbench's links point at the person's own folders.
                if (try? copy.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
                let path = copy.standardizedFileURL.path
                if kept.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) {
                    result.kept.append(copy)
                    continue
                }
                // (Review) A copy made since launch belongs to a chat that is starting (its copy isn't recorded yet).
                if let madeBefore {
                    let made = (try? copy.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                    if made.map({ $0 >= madeBefore }) ?? true {
                        result.kept.append(copy)
                        continue
                    }
                }
                // A worktree has a `.git` file (not a folder) that points back at its project.
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: copy.appendingPathComponent(".git").path, isDirectory: &isDirectory), !isDirectory.boolValue,
                      let common = try? await git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: copy, timeout: 10),
                      common.hasPrefix("/") else {
                    result.kept.append(copy)
                    continue
                }
                let project = URL(fileURLWithPath: common, isDirectory: true).deletingLastPathComponent()
                guard let status = try? await git(["status", "--porcelain", "--untracked-files=normal"], in: copy),
                      workStatus(status, in: copy).isEmpty else {
                    result.kept.append(copy)
                    continue
                }
                // (Review) Only a copy on its own branch, with no rebase or merge left half-done: a detached HEAD's
                // commits would go with the copy.
                guard let branch = await branch(of: copy) else {
                    result.kept.append(copy)
                    continue
                }
                // (Nightly review) A chat may have been reopened in this copy (or, PR 3, its workbench) while git
                // answered: look again just before.
                let benchInUse = isWorkbench ? await inUse(holderPath) : false
                if await inUse(path) || benchInUse {
                    result.kept.append(copy)
                    continue
                }
                do {
                    _ = try await git(["worktree", "remove", copy.path], in: project, timeout: 60)
                } catch {
                    result.kept.append(copy)
                    continue
                }
                if branch.hasPrefix("aere/") {
                    // Safe delete: refused (and the branch kept) when it has commits the project doesn't.
                    _ = try? await git(["branch", "-d", branch], in: project, timeout: 10)
                }
                result.removed.append(copy)
            }
            // A workbench's links go only once nothing in it was kept and no chat works there (only the links, never
            // what they point at).
            if isWorkbench, result.kept.count == keptBefore {
                let benchInUse = await inUse(holderPath)
                if !benchInUse { AgentWorkbench.removeLinks(in: holder) }
            }
            // (PR 3 review) `rmdir` removes only an empty folder (no race with something made in it meanwhile).
            if Darwin.rmdir(holder.path) == 0, isWorkbench {
                result.removed.append(holder)
                _ = Darwin.rmdir(holder.deletingLastPathComponent().path)
            }
        }
        return result
    }
}
