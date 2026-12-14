//
//  AgentWorkbench.swift
//  Aere Browser
//
//  (Agents redesign PR 3, 2026-12-14) A thread of a project with several folders works in a workbench: a folder of its
//  own under the copies folder (`<copies>/workbench/<project>/<agent>-xxxx/`) holding, per project folder, either its
//  own copy (a git worktree on its own `aere/…` branch) or a link to the folder itself ("Work right in it"). The agent
//  starts in the workbench, as it would in Terminal; agents that take extra roots (ACP `additionalDirectories`) are
//  also told the real folders. No launch flags, no injected prompt (owner rule).
//
//  Removal never follows a link and never touches anything outside the workbench: copies go through
//  `AgentWorktrees.removeCopy` (kept while they hold uncommitted changes), links are unlinked.
//

import Foundation

nonisolated enum AgentWorkbench {
    static let folderName = "workbench"

    static var root: URL { AgentWorktrees.root.appendingPathComponent(folderName, isDirectory: true) }

    /// Makes the workbench of `workplace` (a `.workbench` not made yet) for an agent named `agent`.
    static func make(_ workplace: AgentChatWorkplace, agent: String) async throws -> AgentChatWorkplace {
        guard workplace.mode == .workbench, var parts = workplace.parts, !parts.isEmpty else { return workplace }
        let fm = FileManager.default
        let project = AgentWorktrees.slug(workplace.projectName ?? "project", fallback: "project")
        let holder = root.appendingPathComponent(project, isDirectory: true)
        try fm.createDirectory(at: holder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var bench = holder
        for _ in 0..<8 {
            bench = holder.appendingPathComponent("\(AgentWorktrees.slug(agent, fallback: "agent"))-"
                + String(format: "%04x", UInt16.random(in: 0...UInt16.max)), isDirectory: true)
            if !fm.fileExists(atPath: bench.path) { break }
        }
        try fm.createDirectory(at: bench, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var made = workplace
        made.workbench = bench.standardizedFileURL
        var used = Set<String>()
        do {
            for index in parts.indices {
                let folder = parts[index].folder
                // Two folders with the same name: "app", "app-2".
                var name = AgentWorktrees.slug(folder.lastPathComponent, fallback: "folder")
                if folder.lastPathComponent.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil {
                    name = folder.lastPathComponent
                }
                // (PR 3 review) Never a hidden name (".git", ".."): the entry must be an ordinary folder name.
                while name.hasPrefix(".") { name.removeFirst() }
                if name.isEmpty { name = "folder" }
                var unique = name
                var n = 2
                while used.contains(unique.lowercased()) {
                    unique = "\(name)-\(n)"
                    n += 1
                }
                used.insert(unique.lowercased())
                let entry = bench.appendingPathComponent(unique, isDirectory: true)
                if parts[index].ownCopy, case .project(let top) = await AgentWorktrees.kind(of: folder),
                   !(await AgentWorktrees.hasNoCommitsYet(top)) {
                    let copy = try await AgentWorktrees.makeCopy(of: top, agent: agent, in: bench, named: unique)
                    // A folder inside a bigger git project: the copy is of the whole project; the folder is inside it.
                    let topPath = top.standardizedFileURL.resolvingSymlinksInPath().path
                    let folderPath = folder.standardizedFileURL.resolvingSymlinksInPath().path
                    if folderPath.hasPrefix(topPath + "/") { parts[index].subpath = String(folderPath.dropFirst(topPath.count + 1)) }
                    parts[index].folder = top.standardizedFileURL
                    parts[index].entry = copy.copy
                    parts[index].branch = copy.branch
                    parts[index].baseCommit = copy.baseCommit
                    if let copy = copy.copy { await MainActor.run { AgentWorkplaceMemory.rememberCopy(copy, of: top) } }
                } else {
                    if parts[index].ownCopy { parts[index].copyFellBack = true }
                    parts[index].ownCopy = false
                    try fm.createSymbolicLink(at: entry, withDestinationURL: folder)
                    parts[index].entry = entry
                }
                made.parts = parts
            }
        } catch {
            _ = try? await remove(made, discardChanges: false)
            throw error
        }
        made.parts = parts
        return made
    }

    /// What `remove` found: the workbench went, or was kept because a copy in it holds changes.
    struct Removal: Equatable, Sendable {
        var removed: Bool
        var keptCopies: [URL] = []
        var branchesWithCommits: [String] = []
    }

    /// Removes the workbench: each clean copy (its branch too when it has no commits), each link, then the folder.
    /// A copy with uncommitted changes is kept (unless `discardChanges`), and so is the workbench around it.
    @discardableResult
    static func remove(_ workplace: AgentChatWorkplace, discardChanges: Bool) async throws -> Removal {
        guard workplace.mode == .workbench, let bench = workplace.workbench, AgentWorktrees.isAereCopy(bench) else {
            return Removal(removed: false)
        }
        var result = Removal(removed: true)
        for part in workplace.parts ?? [] where part.ownCopy {
            guard let entry = part.entry else { continue }
            var copy = AgentChatWorkplace.ownCopy(of: part.folder)
            copy.copy = entry
            copy.branch = part.branch
            copy.baseCommit = part.baseCommit
            let state = await AgentWorktrees.state(of: copy)
            if state.hasCommits, let branch = part.branch { result.branchesWithCommits.append(branch) }
            if (try? await AgentWorktrees.removeCopy(copy, discardChanges: discardChanges)) != true, state.exists {
                result.keptCopies.append(entry)
            }
        }
        let fm = FileManager.default
        // (Review) Links go only when the workbench goes: a kept workbench still reaches its folders.
        if result.keptCopies.isEmpty { removeLinks(in: bench) }
        // Removing the last copy may already have taken the (then empty) workbench with it.
        // (PR 3 review) `rmdir` only removes an empty folder: nothing put there meanwhile can go with it.
        if !fm.fileExists(atPath: bench.path) || Darwin.rmdir(bench.path) == 0 {
            _ = Darwin.rmdir(bench.deletingLastPathComponent().path)
        } else {
            result.removed = false
        }
        return result
    }

    /// Unlinks the links right inside `bench` (never what they point at, never anything else).
    static func removeLinks(in bench: URL) {
        guard AgentWorktrees.isAereCopy(bench) else { return }
        let fm = FileManager.default
        for entry in (try? fm.contentsOfDirectory(at: bench, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? [] {
            if (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                try? fm.removeItem(at: entry)  // removes the link itself
            }
        }
    }

    /// What the chat says about how its folders were set up (nil: nothing to say).
    static func notes(for workplace: AgentChatWorkplace) -> String? {
        var lines: [String] = []
        for part in workplace.parts ?? [] {
            let name = part.folder.lastPathComponent
            if part.copyFellBack == true {
                lines.append("\(name) has no saved versions (git) to copy now, so this thread works right in it.")
            } else if part.ownCopy, let subpath = part.subpath, let entry = part.entry {
                lines.append("\(name) is part of a bigger git project: the thread's copy holds all of it, with \(name) at "
                    + "\(entry.lastPathComponent)/\(subpath).")
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Any uncommitted changes in the workbench's copies.
    static func hasUncommittedChanges(_ workplace: AgentChatWorkplace) async -> Bool {
        for part in workplace.parts ?? [] where part.ownCopy {
            guard let entry = part.entry else { continue }
            var copy = AgentChatWorkplace.ownCopy(of: part.folder)
            copy.copy = entry
            if await AgentWorktrees.state(of: copy).hasUncommittedChanges { return true }
        }
        return false
    }
}
