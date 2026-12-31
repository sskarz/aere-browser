//
//  AgentChatWorkplace.swift
//  Aere Browser
//
//  (Project Spaces, step 1, 2026-12-13) Where one agent chat works: no folder (an empty one of its own,
//  `AgentChatFolders`), a folder the person picked (the agent works right in it, as it would in Terminal), or its own copy of a
//  git project (a git worktree on a new `aere/…` branch, so chats running side by side never edit the same files).
//
//  The workplace only decides the agent's working folder (the process's current directory and the folder sent with
//  ACP `session/new` / codex `thread/start`). Aere offers no file-system capability for it: the agent reads and writes
//  with its own tools, exactly as in Terminal (owner rule: Aere provides UI, skill and MCP; it never changes how a
//  harness behaves).
//
//  Step 2 (Project Spaces) attaches a folder to a Space; a thread there is a chat whose workplace comes from its
//  Space. Nothing here knows about windows, so it can move there unchanged.
//

import Foundation

nonisolated struct AgentChatWorkplace: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable, CaseIterable {
        /// No folder: an empty one of its own, kept as long as the chat (`AgentChatFolders`).
        case none
        /// Right in the picked folder (chats in the same folder share its files).
        case sameFolder
        /// Its own copy: a git worktree of the picked folder's project, on its own branch.
        case ownCopy
        /// (Agents redesign PR 3) A project with several folders: a workbench folder of its own, holding a copy (git
        /// worktree) or a link per folder (`AgentWorkbench`).
        case workbench
    }

    /// (Agents redesign PR 3) One folder of a workbench.
    struct Part: Codable, Equatable, Sendable {
        /// The project's folder (for an own copy: the git project's top folder).
        var folder: URL
        var ownCopy: Bool
        /// Its entry in the workbench (a worktree, or a link to `folder`), once made.
        var entry: URL?
        /// Original entry directory name inside the workbench (preserved so rebuilding a nested-folder worktree reuses
        /// the same relative path instead of renaming it after the Git root).
        var entryName: String?
        var branch: String?
        var baseCommit: String?
        /// (PR 3 review) The folder is inside a bigger git project: its copy holds the whole project, and the folder is
        /// at this path inside it.
        var subpath: String?
        /// (PR 3 review) Its own copy was wanted but couldn't be made (no longer a git project, or no commits yet):
        /// threads work right in the folder, and the chat says so.
        var copyFellBack: Bool?
        /// True when the project locks this folder to its own copy: materialization must fail instead of
        /// symlinking the real folder if git fails or HEAD is unborn.
        var requiresOwnCopy: Bool? = nil

        /// Where the agent's files really are (the folder inside the copy, or the folder itself).
        var realFolder: URL? {
            guard ownCopy else { return folder }
            guard let subpath, !subpath.isEmpty else { return entry }
            return entry?.appendingPathComponent(subpath, isDirectory: true)
        }
    }

    var mode: Mode
    /// The folder the person picked (nil for `.none`). For `.ownCopy` this is the project's top folder.
    var folder: URL?
    /// `.ownCopy`: the copy (worktree) Aere made, once made.
    var copy: URL?
    /// `.ownCopy`: the copy's branch (`aere/claude-3f2a`).
    var branch: String?
    /// `.ownCopy`: the commit the copy started from (tells whether its branch has work of its own).
    var baseCommit: String?
    /// (Playtest) `.ownCopy` of a reopened chat whose copy was removed: the copy is made again at this path (the agent
    /// keeps the session under the folder it ran in, so it reopens only there).
    var remakeCopyAt: URL?
    /// `.workbench` of a reopened multi-folder thread whose workbench was removed: made again at this path so the
    /// agent reopens the session under its original working folder.
    var remakeWorkbenchAt: URL?
    /// (PR 2 review) `.ownCopy` not made yet: the branch its copy starts from (nil: the project's HEAD).
    var copyStartPoint: String?
    /// `.workbench`: its folders, and the workbench itself once made (under the copies folder).
    var parts: [Part]?
    var workbench: URL?
    /// `.workbench`: the project's name (the workbench's folder is named after it).
    var projectName: String?
    /// `.sameFolder` that is the workbench of a thread from before a relaunch: the folders behind it. (Only to tell the agent. What a
    /// closed chat takes away goes by what Aere knows of a workbench it made, and that is gone.)
    var foldersBehind: [URL]?

    static let none = AgentChatWorkplace(mode: .none)

    static func sameFolder(_ folder: URL) -> AgentChatWorkplace {
        AgentChatWorkplace(mode: .sameFolder, folder: folder.standardizedFileURL)
    }

    static func ownCopy(of folder: URL) -> AgentChatWorkplace {
        AgentChatWorkplace(mode: .ownCopy, folder: folder.standardizedFileURL)
    }

    /// The agent's working folder (nil: one of its own). An own copy that isn't made yet has none.
    var workingFolder: URL? {
        switch mode {
        case .none: nil
        case .sameFolder: folder
        case .ownCopy: copy
        case .workbench: workbench
        }
    }

    /// The copy still has to be made before the agent can start.
    var needsCopy: Bool { mode == .ownCopy && copy == nil }

    /// (PR 3) The workbench still has to be made before the agent can start.
    var needsWorkbench: Bool { mode == .workbench && workbench == nil }

    static func workbench(_ parts: [Part], project: String) -> AgentChatWorkplace {
        var place = AgentChatWorkplace(mode: .workbench)
        place.parts = parts
        place.projectName = project
        return place
    }

    /// (PR 3) The real folders of a workbench (copies and linked folders), for agents that take extra roots.
    var realFolders: [URL] { mode == .workbench ? (parts ?? []).compactMap(\.realFolder) : foldersBehind ?? [] }

    /// Those of them an agent is told: a copy lies where the agent works, and is one only as long as it is the folder Aere made.
    var foldersToTell: [URL] { realFolders.filter(AgentWorktrees.isInItsPlace) }

    /// The folder's name as people see it ("aere-browser"; a workbench: "3 folders").
    var folderName: String? {
        if mode == .workbench { return "\((parts ?? []).count) folders" }
        return folder.map { FileManager.default.displayName(atPath: $0.path) }
    }

    /// The whole line, for the folder's tooltip and VoiceOver: "aere-browser · own copy · aere/claude-3f2a", "aere-browser · same folder",
    /// nil without a folder.
    var line: String? {
        guard let name = folderName else { return nil }
        switch mode {
        case .none: return nil
        case .sameFolder: return "\(name) · in this folder"
        case .ownCopy: return branch.map { "\(name) · own copy · \($0)" } ?? "\(name) · own copy"
        case .workbench: return (projectName.map { "\($0) · " } ?? "") + name
        }
    }
}

/// What the folder menu offers: a few recent folders, and how chats work in one (in Aere's defaults; only
/// paths, never file contents).
@MainActor
enum AgentWorkplaceMemory {
    /// (2026-12-25) No longer kept: a new chat has no folder until one is picked for it.
    private static let oldFolderKey = "aere.agentPane.workFolder"
    static let modeKey = "aere.agentPane.workMode"
    static let recentKey = "aere.agentPane.recentFolders"
    static let maxRecent = 5

    /// How new chats in a folder work: the person's last pick, else "own copy" in a git project.
    static var mode: AgentChatWorkplace.Mode {
        AereSettings.shared.defaults.string(forKey: modeKey).flatMap(AgentChatWorkplace.Mode.init(rawValue:)) ?? .ownCopy
    }

    static func remember(folder: URL, mode: AgentChatWorkplace.Mode?) {
        let defaults = AereSettings.shared.defaults
        defaults.removeObject(forKey: oldFolderKey)
        noteRecent(folder)
        if let mode, mode != .none { defaults.set(mode.rawValue, forKey: modeKey) }
    }

    /// Picked for a chat (here, or from another machine): one of the menu's recent folders.
    static func noteRecent(_ folder: URL) {
        let path = folder.standardizedFileURL.path
        AereSettings.shared.defaults.set(Array(([path] + recentFolders.map(\.path).filter { $0 != path }).prefix(maxRecent)), forKey: recentKey)
    }

    /// Folders picked before, newest first (gone ones left out).
    static var recentFolders: [URL] {
        let list = AereSettings.shared.defaults.stringArray(forKey: recentKey) ?? []
        return list.prefix(maxRecent).filter(isFolder).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func resetForTests() {
        for key in [oldFolderKey, modeKey, recentKey, copyProjectsKey] { AereSettings.shared.defaults.removeObject(forKey: key) }
    }

    // MARK: Copies' projects (Playtest)

    static let copyProjectsKey = "aere.agentPane.copyProjects"
    static let maxCopyProjects = 50

    /// Notes which project a copy was made of (paths only, the newest 50), so a chat reopened after its copy was removed
    /// can have it made again.
    static func rememberCopy(_ copy: URL, of project: URL) {
        let defaults = AereSettings.shared.defaults
        let path = copy.standardizedFileURL.path
        var list = (defaults.array(forKey: copyProjectsKey) as? [[String]] ?? []).filter { $0.count == 2 && $0[0] != path }
        list.insert([path, project.standardizedFileURL.path], at: 0)
        defaults.set(Array(list.prefix(maxCopyProjects)), forKey: copyProjectsKey)
    }

    /// The project `copy` was made of, when it is known and still there.
    static func project(ofCopy copy: URL) -> URL? {
        let path = copy.standardizedFileURL.path
        let list = AereSettings.shared.defaults.array(forKey: copyProjectsKey) as? [[String]] ?? []
        guard let project = list.first(where: { $0.count == 2 && $0[0] == path })?[1], isFolder(project) else { return nil }
        return URL(fileURLWithPath: project, isDirectory: true).standardizedFileURL
    }

    nonisolated static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
