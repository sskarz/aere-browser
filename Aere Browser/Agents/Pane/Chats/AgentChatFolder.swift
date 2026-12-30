//
//  AgentChatFolder.swift
//  Aere Browser
//
//  (Folders in any chat, docs/features/agent-chats-and-folders.md) The folders the person adds to one chat beside the one it began
//  in, also while it goes on. Each is worked in as the first one is: a plain folder right in its files, a git project in the chat's
//  own copy unless the person says otherwise. `AgentPaneChat` gives them to its agent between two turns (`joinFolders`), in the way
//  the agent has for that; one that has none is told where they are with the next message.
//

import AereAgentKit
import Foundation

nonisolated struct AgentChatFolder: Codable, Equatable, Sendable {
    /// The very folder the person picked.
    var url: URL
    /// It is a git project, or in one: only then a copy can be made.
    var isGit: Bool
    /// How it is worked in, with its own copy once that is made (`folder` is then the project's top folder, `subpath` the way down).
    var part: AgentChatWorkplace.Part
    /// Its agent has it. (Its own copy or the person's files: that can be changed only before.)
    var hasJoined = false
    /// The person took it out. It is kept for its copy, which ends with the chat, and until its agent has let go of it.
    var isOut = false

    init(_ url: URL, isGit: Bool, ownCopy: Bool) {
        let folder = url.standardizedFileURL
        self.url = folder
        self.isGit = isGit
        part = .init(folder: folder, ownCopy: isGit && ownCopy)
    }

    /// As the person picked it. `ownCopy`: nil: as they had it last.
    static func picked(_ url: URL, ownCopy: Bool? = nil) async -> AgentChatFolder {
        var isGit = false
        if case .project(let top) = await AgentWorktrees.kind(of: url) { isGit = !(await AgentWorktrees.hasNoCommitsYet(top)) }
        let last = await MainActor.run { AgentWorkplaceMemory.mode == .ownCopy }
        return AgentChatFolder(url, isGit: isGit, ownCopy: ownCopy ?? last)
    }

    /// The same pick for another chat, which has yet to be given it.
    var again: AgentChatFolder { .init(url, isGit: isGit, ownCopy: ownCopy) }

    var name: String { FileManager.default.displayName(atPath: url.path) }

    var ownCopy: Bool { part.ownCopy }

    /// Where its agent works, when that is there.
    var place: URL? {
        part.realFolder.flatMap { AgentWorkplaceMemory.isFolder($0.path) && AgentWorktrees.isInItsPlace($0) ? $0.standardizedFileURL : nil }
    }

    /// Its copy has to be made, or made again.
    var needsCopy: Bool { part.ownCopy && !(part.entry.map { AgentWorkplaceMemory.isFolder($0.path) } ?? false) }

    /// Its copy as a chat's own (nil: none was made).
    var copy: AgentChatWorkplace? {
        guard let entry = part.entry else { return nil }
        var copy = AgentChatWorkplace.ownCopy(of: part.folder)
        copy.copy = entry
        copy.branch = part.branch
        copy.baseCommit = part.baseCommit
        return copy
    }

    /// The same folder, however it was reached.
    func isAt(_ other: URL) -> Bool {
        url.path == other.standardizedFileURL.path || url.resolvingSymlinksInPath().path == other.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// With its own copy, for a chat with the agent named `agent`. One that is gone is made again where it was: the agent knows it there.
    func withCopy(for agent: String) async throws -> AgentChatFolder {
        guard needsCopy else { return self }
        var made = self
        if part.entry == nil {
            guard case .project(let top) = await AgentWorktrees.kind(of: url) else { throw AgentWorktrees.Failure.noCommits }
            made.part.folder = top
            made.part.subpath = AgentWorkbench.subpath(of: url, in: top)
        }
        let copy = try await AgentWorktrees.makeCopy(of: made.part.folder, agent: agent, at: part.entry)
        (made.part.entry, made.part.branch, made.part.baseCommit) = (copy.copy, copy.branch, copy.baseCommit)
        if let entry = copy.copy {
            let project = made.part.folder
            await MainActor.run { AgentWorkplaceMemory.rememberCopy(entry, of: project) }
        }
        return made
    }
}
