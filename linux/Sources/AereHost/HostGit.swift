//
//  HostGit.swift
//
//  (Linux host, 2026-12-23) A thread's own copy of the project: a git worktree on a branch of its own, so threads that work at the
//  same time don't write over each other. A copy with work in it that isn't committed is never removed.
//

import AereAgentKit
import Foundation
#if canImport(Musl)
import Musl
#else
import Glibc
#endif

@MainActor
enum HostGit {
    enum Failure: Error { case because(String) }
    struct Copy: Equatable {
        /// The worktree.
        var top: String
        /// The project's folder in it (a project may be a part of a repository).
        var folder: String
        var branch: String
    }

    /// The person's login environment once it is known: a hook of theirs may need its PATH.
    static var environment = ProcessInfo.processInfo.environment

    private static func git(_ arguments: [String], in folder: String, timeout: TimeInterval = 60) async -> HostRun.Answer? {
        guard let program = HostAgents.program("git", in: environment) else { return nil }
        var environment = environment
        // Never a question nobody sees.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        return await HostRun.run(program, arguments, in: folder, environment: environment, timeout: timeout)
    }

    private static func words(_ answer: HostRun.Answer?) -> String? {
        guard let answer, answer.status == 0 else { return nil }
        return answer.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// In a repository that has a commit to start from.
    static func isRepository(_ folder: String) async -> Bool { words(await git(["rev-parse", "--verify", "HEAD"], in: folder)) != nil }

    /// The branch it is on. Nil: none (a commit was checked out), or it isn't a copy.
    private static func branch(of copy: String) async -> String? { words(await git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: copy)) }

    /// A worktree of its own that git can use.
    private static func isCopy(_ place: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: place + "/.git"), let top = words(await git(["rev-parse", "--show-toplevel"], in: place)) else { return false }
        return HostCenter.path(top) == HostCenter.path(place)
    }

    private static func hasBranch(_ name: String, _ folder: String) async -> Bool { words(await git(["rev-parse", "--verify", "refs/heads/\(name)"], in: folder)) != nil }

    /// `existing`: the branch it was on before.
    static func copy(of project: HostProject, number: Int, title: String, existing: String?) async throws -> Copy {
        let place = HostFiles.copies.appendingPathComponent(project.id.uuidString.prefix(8).lowercased(), isDirectory: true)
            .appendingPathComponent("t\(number)", isDirectory: true).path
        let prefix = words(await git(["rev-parse", "--show-prefix"], in: project.folder)) ?? ""
        let folder = prefix.isEmpty ? place : place + "/" + prefix
        if await isCopy(place) { return Copy(top: place, folder: folder, branch: await branch(of: place) ?? existing ?? "") }
        guard (try? HostFiles.prepare(URL(fileURLWithPath: place).deletingLastPathComponent())) != nil else {
            throw Failure.because("Aere couldn't make this thread's copy of the project.")
        }
        // Something is there that git doesn't know: out of the way, not thrown away.
        if FileManager.default.fileExists(atPath: place) { rename(place, place + ".old-" + UUID().uuidString.prefix(8).lowercased()) }
        var name = existing ?? ""
        if name.isEmpty {
            let slug = title.lowercased().unicodeScalars.map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? String($0) : "-" }.joined()
                .split(separator: "-").prefix(5).joined(separator: "-").prefix(40)
            name = "aere/t\(number)" + (slug.isEmpty ? "" : "-\(slug)")
            // One of that name may be left from a project that was here before.
            if await hasBranch(name, project.folder) { name += "-" + UUID().uuidString.prefix(4).lowercased() }
        }
        // Its branch may have been deleted once its work was merged: it goes on from where the project is.
        let isThere = await hasBranch(name, project.folder)
        _ = await git(["worktree", "prune"], in: project.folder)
        let made = await git(["worktree", "add"] + (isThere ? [place, name] : ["-b", name, place, "HEAD"]), in: project.folder, timeout: 300)
        // A hook of the project's that failed (git-lfs that isn't installed) leaves a copy that is complete.
        var isMade = made?.status == 0
        if !isMade, let made, made.status > 0 { isMade = await isCopy(place) }
        guard isMade else {
            throw Failure.because("Aere couldn't make this thread's copy of the project: \(HostText.line(made?.errors ?? "git isn't there.", limit: 200))")
        }
        return Copy(top: place, folder: folder, branch: name)
    }

    /// Something in the copy isn't committed. Also true when git can't say.
    static func hasUncommittedWork(_ copy: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: copy) else { return false }
        return words(await git(["status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none"], in: copy)) != ""
    }

    /// Nothing in the copy is only there, as the Mac app looks at it (`AgentCopyContents`): files git ignores (a `.env`), commits
    /// on no branch, a merge under way, a repository inside. False also when git can't say.
    private static func isSafeToRemove(_ copy: String) async -> Bool {
        guard await isCopy(copy), !(await hasUncommittedWork(copy)), await branch(of: copy) != nil,
              words(await git(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "--no-empty-directory"], in: copy)) == "",
              let index = await git(["ls-files", "--stage"], in: copy), index.status == 0, !index.output.split(separator: "\n").contains(where: { $0.hasPrefix("160000 ") }),
              let own = words(await git(["rev-parse", "--absolute-git-dir"], in: copy)) else { return false }
        return !["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "BISECT_LOG", "modules"]
            .contains { FileManager.default.fileExists(atPath: own + "/" + $0) }
    }

    /// Takes the copy away, when nothing is only in it. The branch stays, unless nothing was added to it. `isWanted`: someone needs
    /// the copy after all.
    static func remove(_ copy: String, branch: String?, of project: String, unless isWanted: () -> Bool = { false }) async -> Bool {
        guard FileManager.default.fileExists(atPath: copy) else { return true }
        guard await isSafeToRemove(copy), !isWanted(), await git(["worktree", "remove", copy], in: project)?.status == 0 else { return false }
        // Only one that is merged goes with -d.
        if let branch, branch.hasPrefix("aere/") { _ = await git(["branch", "-d", branch], in: project) }
        return true
    }
}
