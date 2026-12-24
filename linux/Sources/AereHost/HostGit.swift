//
//  HostGit.swift
//
//  (Linux host, 2026-12-23) A thread's own copy of the project: a git worktree on a branch of its own, so threads that work at the
//  same time don't write over each other. A copy with work in it that isn't committed is never removed.
//

import AereAgentKit
import Foundation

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

    private static func git(_ arguments: [String], in folder: String, timeout: TimeInterval = 60) async -> HostRun.Answer? {
        guard let program = HostAgents.program("git", in: ProcessInfo.processInfo.environment) else { return nil }
        var environment = ProcessInfo.processInfo.environment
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

    static func copy(of project: HostProject, number: Int, title: String, existing: String?) async throws -> Copy {
        let place = HostFiles.copies.appendingPathComponent(project.id.uuidString.prefix(8).lowercased(), isDirectory: true)
            .appendingPathComponent("t\(number)", isDirectory: true).path
        let prefix = words(await git(["rev-parse", "--show-prefix"], in: project.folder)) ?? ""
        let folder = prefix.isEmpty ? place : place + "/" + prefix
        if let existing, FileManager.default.fileExists(atPath: place + "/.git") { return Copy(top: place, folder: folder, branch: existing) }
        guard (try? HostFiles.prepare(URL(fileURLWithPath: place).deletingLastPathComponent())) != nil else {
            throw Failure.because("Aere couldn't make this thread's copy of the project.")
        }
        let branch: String
        if let existing {
            branch = existing
        } else {
            let slug = title.lowercased().unicodeScalars.map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? String($0) : "-" }.joined()
                .split(separator: "-").prefix(5).joined(separator: "-").prefix(40)
            let name = "aere/t\(number)" + (slug.isEmpty ? "" : "-\(slug)")
            // One of that name may be left from a project that was here before.
            branch = words(await git(["rev-parse", "--verify", "refs/heads/\(name)"], in: project.folder)) == nil ? name : "\(name)-\(UUID().uuidString.prefix(4).lowercased())"
        }
        _ = await git(["worktree", "prune"], in: project.folder)
        let made = await git(["worktree", "add"] + (existing == nil ? ["-b", branch, place, "HEAD"] : [place, branch]), in: project.folder, timeout: 300)
        guard made?.status == 0 else {
            throw Failure.because("Aere couldn't make this thread's copy of the project: \(HostText.line(made?.errors ?? "git isn't there.", limit: 200))")
        }
        return Copy(top: place, folder: folder, branch: branch)
    }

    /// Something in the copy isn't committed. Also true when git can't say.
    static func hasUncommittedWork(_ copy: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: copy) else { return false }
        return words(await git(["status", "--porcelain"], in: copy)) != ""
    }

    /// Takes the copy away, when all of its work is committed. The branch stays, unless nothing was added to it.
    static func remove(_ copy: String, branch: String?, of project: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: copy) else { return true }
        guard !(await hasUncommittedWork(copy)), await git(["worktree", "remove", copy], in: project)?.status == 0 else { return false }
        // Only one that is merged goes with -d.
        if let branch, branch.hasPrefix("aere/") { _ = await git(["branch", "-d", branch], in: project) }
        return true
    }
}
