//
//  AgentSavedCopies.swift
//  Aere Browser
//
//  (Managing things, part 5) The copies Aere made for agents and still has: `~/.aere/copies` (a chat's own copy, a thread's
//  workbench) and `~/.aere/kept` (copies of deleted projects and threads with files nobody committed). Settings ▸ AI Agents ▸
//  Saved copies lists them (`AgentsCopiesSection`).
//    - One that a chat is open in, or that a delete still works on, can't be removed.
//    - Removing moves the one folder to the Trash, never more. Git's record of it stays in the project, so a copy put back from
//      the Trash works again; git forgets the record by itself when the folder stays away.
//

import Darwin
import Foundation

struct AgentSavedCopy: Equatable, Identifiable, Sendable {
    enum Place: Equatable, Sendable { case working, kept }

    var url: URL
    var place: Place
    /// The project it is a copy of, as its folder is named.
    var project: String
    var date: Date?

    nonisolated var id: String { url.path }
    var title: String { "\(project) · \(url.lastPathComponent)" }
}

enum AgentSavedCopies {
    /// (Tests) What moves a folder to the Trash.
    static var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Tests only ever see folders of their own, never the ones in the home folder.
    private static var mayLook: Bool {
        let options = AereLaunchOptions.current
        guard options.isXCTestHost || options.isUITesting else { return true }
        return AgentWorktrees.rootOverride != nil && ProjectDeletion.keptRootOverride != nil
    }

    // MARK: The list

    static func load() async -> [AgentSavedCopy] {
        guard mayLook else { return [] }
        return await find(copies: AgentWorktrees.root, kept: ProjectDeletion.keptRoot)
    }

    /// Every copy under the two folders, kept ones first, then the newest first. Links are never followed or listed: a
    /// workbench's links point at the person's own folders.
    @concurrent
    nonisolated static func find(copies: URL, kept: URL) async -> [AgentSavedCopy] {
        func folders(in parent: URL) -> [URL] {
            let found = (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles)) ?? []
            return found.filter(isRealFolder)
        }
        func copy(_ url: URL, _ place: AgentSavedCopy.Place, _ project: String) -> AgentSavedCopy {
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            return AgentSavedCopy(url: url.standardizedFileURL, place: place, project: project,
                                  date: values?.contentModificationDate ?? values?.creationDate)
        }
        var found: [AgentSavedCopy] = []
        for holder in folders(in: kept) {
            // "Aere Site-2026-12-14"
            let project = holder.lastPathComponent.replacing(/-\d{4}-\d{2}-\d{2}$/, with: "")
            found += folders(in: holder).map { copy($0, .kept, project) }
        }
        for holder in folders(in: copies) {
            if holder.lastPathComponent == AgentWorkbench.folderName {
                for project in folders(in: holder) {
                    for bench in folders(in: project) {
                        let inner = folders(in: bench)
                        found += inner.map { copy($0, .working, project.lastPathComponent) }
                        // (Review) Its copies are gone, but files beside them made it stay.
                        if inner.isEmpty, !AgentWorkbench.looseFiles(in: bench, besides: []).isEmpty {
                            found.append(copy(bench, .working, project.lastPathComponent))
                        }
                    }
                }
            } else {
                // "aere-site-3f2a1b"
                let project = holder.lastPathComponent.replacing(/-[0-9a-f]{6}$/, with: "")
                found += folders(in: holder).map { copy($0, .working, project) }
            }
        }
        return found.sorted {
            if $0.place != $1.place { return $0.place == .kept }
            let (first, second) = ($0.date ?? .distantPast, $1.date ?? .distantPast)
            return first == second ? $0.url.path < $1.url.path : first > second
        }
    }

    nonisolated private static func isRealFolder(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    // MARK: Who uses it

    /// Why a copy can't be removed now.
    enum Use: Equatable, Sendable {
        /// A chat is open in it.
        case open
        /// Its chat, thread or project was just deleted: Undo brings it back into this folder.
        case undo
        /// A chat that is starting makes a copy, and this one is new: it may be that one. Or a delete is still moving it.
        case maybe

        /// For the row.
        var line: String {
            switch self {
            case .open: "A chat is using it"
            case .undo: "Its chat was just deleted and can still come back"
            case .maybe: "A chat may be using it"
            }
        }

        func sentence(_ title: String) -> String {
            switch self {
            case .open: "A chat is using \(title). Close the chat first."
            case .undo: "The chat that worked in \(title) was just deleted and can still come back with Undo. Try again in a moment."
            case .maybe: "A chat may be using \(title). Try again in a few minutes."
            }
        }
    }

    /// Who needs the folder now (nil: nobody, it can be removed).
    static func use(of copy: AgentSavedCopy, chats: [AgentPaneChat]? = nil) -> Use? {
        let chats = chats ?? ProjectSpaces.allChats
        switch AgentFolderUse.need(of: copy.url, chats: chats) {
        case .open: return .open
        case .undo: return .undo
        case nil: break
        }
        // A chat's copy isn't recorded before it is all there: none made lately is touched while one is being made, also for a
        // chat that was deleted as it started (Undo brings it back).
        let isNew = copy.place == .working && (copy.date.map { $0.timeIntervalSinceNow > -600 } ?? true)
        if isNew, (chats + AgentFolderUse.chatsAside).contains(where: { $0.workplace.needsCopy || $0.workplace.needsWorkbench }) { return .maybe }
        return ProjectDeletion.isSettling(copy.url) ? .maybe : nil
    }

    /// A closed chat or thread worked in it: it can't go on there once the copy is gone.
    static func hasSavedChat(_ copy: AgentSavedCopy) -> Bool {
        let folders = AgentPaneRecentChats.load().compactMap(\.cwd) + [AgentPaneLastChat.load()?.cwd].compactMap { $0 }
            + ProjectChatStore.records.values.compactMap(\.cwd)
        return folders.contains { folder in
            let url = URL(fileURLWithPath: folder)
            return AgentFolderUse.isAeres(url) && AgentFolderUse.covers(url, copy.url)
        }
    }

    // MARK: Words

    static func question(_ copy: AgentSavedCopy, contents: AgentCopyContents, hasSavedChat: Bool) -> String {
        "Remove \(copy.title)? \(contents.sentences) " + (hasSavedChat ? "The chat that worked in it can’t go on there. " : "")
            + "The folder goes to the Trash."
    }

    // MARK: Removing

    struct Refused: LocalizedError, Equatable {
        var errorDescription: String?
    }

    /// The folder isn't as the question said any more: nothing was removed.
    struct Changed: Error { var now: AgentCopyContents }

    /// Moves the copy to the Trash. Only a real folder inside one of the two folders, once links are followed, only while no
    /// chat uses it, and only when git still says what the person was told (`asShown`).
    static func remove(_ copy: AgentSavedCopy, asShown: AgentCopyContents) async throws {
        try checkCanRemove(copy)
        let now = await AgentCopyContents.check(copy.url)
        guard now == asShown else { throw Changed(now: now) }
        // (A chat may have been opened in it while git answered.)
        try checkCanRemove(copy)
        try trash(copy.url)
    }

    private static func checkCanRemove(_ copy: AgentSavedCopy) throws {
        guard isRealFolder(copy.url) else { throw Refused(errorDescription: "It isn’t there any more.") }
        let root = copy.place == .kept ? ProjectDeletion.keptRoot : AgentWorktrees.root
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let path = copy.url.standardizedFileURL.resolvingSymlinksInPath().path
        // (At least one folder down: never a whole project's folder of copies.)
        guard mayLook, path.hasPrefix(base), path.dropFirst(base.count).split(separator: "/").count >= 2 else {
            throw Refused(errorDescription: "It isn’t in Aere’s own folder.")
        }
        if let use = use(of: copy) { throw Refused(errorDescription: use.sentence("it")) }
    }
}
