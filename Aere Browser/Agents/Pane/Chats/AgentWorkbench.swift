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

    /// Whether `folder` is a workbench.
    static func holds(_ folder: URL) -> Bool {
        folder.standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent().path == root.standardizedFileURL.path
    }

    struct RequiredCopyError: LocalizedError, Equatable, Sendable {
        var message: String
        var errorDescription: String? { message }
    }

    /// Makes the workbench of `workplace` (a `.workbench` not made yet) for an agent named `agent`.
    static func make(_ workplace: AgentChatWorkplace, agent: String) async throws -> AgentChatWorkplace {
        guard workplace.mode == .workbench, var parts = workplace.parts, !parts.isEmpty else { return workplace }
        let fm = FileManager.default
        let bench: URL
        if let remake = workplace.remakeWorkbenchAt?.standardizedFileURL {
            guard holds(remake), AgentWorktrees.isAereCopy(remake), !fm.fileExists(atPath: remake.path) else {
                throw AgentWorktrees.Failure.cannotRemakeHere
            }
            let holder = remake.deletingLastPathComponent()
            try fm.createDirectory(at: holder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            bench = remake
        } else {
            let project = AgentWorktrees.slug(workplace.projectName ?? "project", fallback: "project")
            let holder = root.appendingPathComponent(project, isDirectory: true)
            try fm.createDirectory(at: holder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var candidate = holder
            for _ in 0..<8 {
                candidate = holder.appendingPathComponent("\(AgentWorktrees.slug(agent, fallback: "agent"))-"
                    + String(format: "%04x", UInt16.random(in: 0...UInt16.max)), isDirectory: true)
                if !fm.fileExists(atPath: candidate.path) { break }
            }
            bench = candidate
        }
        try fm.createDirectory(at: bench, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var made = workplace
        made.workbench = bench.standardizedFileURL
        var used = Set<String>()
        do {
            for index in parts.indices {
                let folder = parts[index].folder
                // Reuse the saved entry name when valid and unused (so a rebuilt nested-folder worktree keeps the exact
                // same directory name instead of switching to the Git root's name).
                var name: String
                if let saved = parts[index].entryName,
                   !saved.isEmpty,
                   !saved.hasPrefix("."),
                   !saved.contains("/"),
                   saved != "..",
                   saved.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil {
                    name = saved
                } else {
                    name = AgentWorktrees.slug(folder.lastPathComponent, fallback: "folder")
                    if folder.lastPathComponent.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil {
                        name = folder.lastPathComponent
                    }
                    // (PR 3 review) Never a hidden name (".git", ".."): the entry must be an ordinary folder name.
                    while name.hasPrefix(".") { name.removeFirst() }
                    if name.isEmpty { name = "folder" }
                }
                var unique = name
                var n = 2
                while used.contains(unique.lowercased()) {
                    unique = "\(name)-\(n)"
                    n += 1
                }
                used.insert(unique.lowercased())
                parts[index].entryName = unique
                let entry = bench.appendingPathComponent(unique, isDirectory: true)
                if parts[index].ownCopy {
                    if case .project(let top) = await AgentWorktrees.kind(of: folder),
                       !(await AgentWorktrees.hasNoCommitsYet(top)) {
                        let copy = try await AgentWorktrees.makeCopy(of: top, agent: agent, in: bench, named: unique)
                        // A folder inside a bigger git project: the copy is of the whole project; the folder is inside it.
                        parts[index].subpath = subpath(of: folder, in: top) ?? parts[index].subpath
                        parts[index].folder = top.standardizedFileURL
                        parts[index].entry = copy.copy
                        parts[index].branch = copy.branch
                        parts[index].baseCommit = copy.baseCommit
                        if let copy = copy.copy { await MainActor.run { AgentWorkplaceMemory.rememberCopy(copy, of: top) } }
                    } else if parts[index].requiresOwnCopy == true {
                        throw RequiredCopyError(
                            message: "\(folder.lastPathComponent) requires its own copy, but Aere couldn't create one (git couldn't open it or it has no commits yet)."
                        )
                    } else {
                        parts[index].copyFellBack = true
                        parts[index].ownCopy = false
                        try fm.createSymbolicLink(at: entry, withDestinationURL: folder)
                        parts[index].entry = entry
                    }
                } else {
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

    /// The way from a git project's top folder down to `folder` (nil: it is that folder).
    static func subpath(of folder: URL, in top: URL) -> String? {
        let topPath = top.standardizedFileURL.resolvingSymlinksInPath().path
        let folderPath = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return folderPath.hasPrefix(topPath + "/") ? String(folderPath.dropFirst(topPath.count + 1)) : nil
    }

    /// What `remove` found: the workbench went, or was kept because a copy in it holds changes.
    struct Removal: Equatable, Sendable {
        var removed: Bool
        var keptCopies: [URL] = []
        var branchesWithCommits: [String] = []
        /// Other branches its copies were on (`CopyState.otherBranch`).
        var otherBranches: [String] = []
    }

    /// Removes the workbench: each clean copy (its branch too when it has no commits), each link, then the folder.
    /// With a copy that holds work, or files of its own, all of it is kept (unless `discardChanges`): it is looked through
    /// before anything goes.
    @discardableResult
    static func remove(_ workplace: AgentChatWorkplace, discardChanges: Bool) async throws -> Removal {
        guard workplace.mode == .workbench, let bench = workplace.workbench, AgentWorktrees.isAereCopy(bench) else {
            return Removal(removed: false)
        }
        var result = Removal(removed: true)
        var states: [(copy: AgentChatWorkplace, state: AgentWorktrees.CopyState)] = []
        for copy in copies(of: workplace) { states.append((copy, await AgentWorktrees.state(of: copy))) }
        if !discardChanges, states.contains(where: \.state.holdsWork) || !looseFiles(in: workplace).isEmpty {
            return Removal(removed: false, keptCopies: states.filter(\.state.exists).compactMap(\.copy.copy))
        }
        for (copy, state) in states {
            guard let entry = copy.copy else { continue }
            result.branchesWithCommits += state.branches
            result.otherBranches += [state.otherBranch].compactMap { $0 }
            if (try? await AgentWorktrees.removeCopy(copy, discardChanges: discardChanges)) != true, state.exists {
                result.keptCopies.append(entry)
            }
        }
        let fm = FileManager.default
        // (Review) Links go only when the workbench goes: a kept workbench still reaches its folders.
        if result.keptCopies.isEmpty {
            removeLinks(in: bench)
            if discardChanges { looseFiles(in: workplace).forEach { try? fm.removeItem(at: $0) } }
            removeAgentsOwn(in: bench)
        }
        // Removing the last copy may already have taken the (then empty) workbench with it.
        // (PR 3 review) `rmdir` only removes an empty folder: nothing put there meanwhile can go with it.
        if !fm.fileExists(atPath: bench.path) || Darwin.rmdir(bench.path) == 0 {
            _ = Darwin.rmdir(bench.deletingLastPathComponent().path)
        } else {
            result.removed = false
        }
        return result
    }

    /// Files and folders right in the workbench that Aere didn't put there.
    static func looseFiles(in workplace: AgentChatWorkplace) -> [URL] {
        workplace.workbench.map { looseFiles(in: $0, besides: copies(of: workplace).compactMap(\.copy)) } ?? []
    }

    /// What is in `bench` besides its links and `copies`. Finder's `.DS_Store` is nobody's work, and neither is an agent's
    /// settings folder that holds only its settings (`isAgentsOwn`): Claude Code writes `.claude/settings.local.json` where
    /// it starts when a tool is allowed for good.
    static func looseFiles(in bench: URL, besides copies: [URL]) -> [URL] {
        let own = Set(copies.map(\.standardizedFileURL.path))
        let found = (try? FileManager.default.contentsOfDirectory(at: bench, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
        return found.filter {
            $0.lastPathComponent != ".DS_Store" && !isAgentsOwn($0) && !own.contains($0.standardizedFileURL.path)
                && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        }.sorted { $0.path < $1.path }
    }

    /// The folders agents keep their settings in, in the folder they start in, and the files that are only settings.
    static let agentsOwn: Set<String> = [".claude", ".codex", ".gemini"]
    static let settingsFiles: Set<String> = ["settings.json", "settings.local.json", ".DS_Store"]

    /// An agent's settings folder with nothing in it but settings (a plan, a command or anything else in it is the
    /// person's: then all of it is asked about).
    static func isAgentsOwn(_ item: URL) -> Bool {
        guard agentsOwn.contains(item.lastPathComponent),
              (try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])).map({ $0.isSymbolicLink == false && $0.isDirectory == true }) == true,
              let found = FileManager.default.enumerator(at: item, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        for case let inside as URL in found {
            let values = try? inside.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { return false }
            if values?.isDirectory == true { continue }
            if !settingsFiles.contains(inside.lastPathComponent) { return false }
        }
        return true
    }

    /// Takes the agents' settings folders (`isAgentsOwn`) and Finder's file out of a workbench that goes.
    private static func removeAgentsOwn(in bench: URL) {
        let fm = FileManager.default
        for name in agentsOwn where isAgentsOwn(bench.appendingPathComponent(name)) {
            try? fm.removeItem(at: bench.appendingPathComponent(name))
        }
        let finder = bench.appendingPathComponent(".DS_Store")
        if (try? finder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false { try? fm.removeItem(at: finder) }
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

    /// The workbench's git copies, each as a chat's own copy.
    static func copies(of workplace: AgentChatWorkplace) -> [AgentChatWorkplace] {
        (workplace.parts ?? []).filter(\.ownCopy).compactMap { part in
            guard let entry = part.entry else { return nil }
            var copy = AgentChatWorkplace.ownCopy(of: part.folder)
            copy.copy = entry
            copy.branch = part.branch
            copy.baseCommit = part.baseCommit
            return copy
        }
    }
}
