//
//  AgentCopyEnd.swift
//  Aere Browser
//
//  What becomes of a chat's own copy (a git worktree, or a thread's workbench of several) once the chat has ended: one with no
//  work in it goes, its branch too unless it has commits; one that holds work stays, unless the person says to delete it. One
//  that another chat needs stays, also when only that chat's Undo does (`AgentFolderUse`). What is said about it is what
//  happened: commits are "kept on a branch" only when a branch has them. (Moved out of AgentPaneController in review.)
//

import Foundation

@MainActor
enum AgentCopyEnd {
    enum Why: Equatable {
        /// Uncommitted changes.
        case changes
        /// On no branch, or a merge or rebase in it isn't finished: commits made in it may be nowhere else.
        case offBranch
        /// Files right in the workbench that are in none of its copies.
        case looseFiles
        /// Its copies are gone, but something came into the workbench meanwhile.
        case leftFolder
        /// It isn't as the question said any more.
        case changedSince
        /// Another chat works in it, or comes back to it with Undo. `asked`: the person had said to delete it.
        case needed(asked: Bool)
        /// The person said so.
        case answer
        /// git wouldn't remove it.
        case refused
    }

    enum Outcome: Equatable {
        /// It has none (any more).
        case nothing
        /// `branches`: the chat's own, when they have commits. `others`: where its copies had been switched to instead.
        case removed(branches: [String], others: [String] = [])
        case kept(Why)
    }

    /// The chat's own folder: its copy or its workbench.
    static func folder(of place: AgentChatWorkplace) -> URL? {
        switch place.mode {
        case .ownCopy: place.copy
        case .workbench: place.workbench
        case .none, .sameFolder: nil
        }
    }

    /// `ask`: whether to delete a copy that holds work, which is in the text (nil: nobody is asked and it stays).
    static func end(_ place: AgentChatWorkplace, of chat: AgentPaneChat?, ask: ((String) async -> Bool)?) async -> Outcome {
        guard let folder = folder(of: place) else { return .nothing }
        guard AgentFolderUse.need(of: folder, besides: chat) == nil else { return .kept(.needed(asked: false)) }
        let state = await state(of: place)
        guard state.exists else { return .nothing }
        let held = why(state, place)
        if let held {
            guard let ask else { return .kept(held) }
            let shown = await contents(of: place), loose = await looseStamps(of: place)
            guard await ask(question(place, contents: shown)) else { return .kept(.answer) }
            guard await contents(of: place) == shown, await looseStamps(of: place) == loose else { return .kept(.changedSince) }
        }
        // (A chat may have been opened in it, or deleted with Undo, while git or the person answered.)
        guard AgentFolderUse.need(of: folder, besides: chat) == nil else { return .kept(.needed(asked: held != nil)) }
        do {
            if place.mode == .workbench {
                let removal = try await AgentWorkbench.remove(place, discardChanges: held != nil)
                if removal.removed { return .removed(branches: removal.branchesWithCommits, others: removal.otherBranches) }
                if removal.keptCopies.isEmpty { return .kept(.leftFolder) }
                return .kept(held == nil ? why(await self.state(of: place), place) ?? .refused : .refused)
            }
            guard try await AgentWorktrees.removeCopy(place, discardChanges: held != nil) else {
                return .kept(why(await self.state(of: place), place) ?? .refused)
            }
            return .removed(branches: state.branches, others: [state.otherBranch].compactMap { $0 })
        } catch {
            return .kept(.refused)
        }
    }

    /// What would be lost with it (nil: nothing).
    private static func why(_ state: AgentWorktrees.CopyState, _ place: AgentChatWorkplace) -> Why? {
        if state.hasUncommittedChanges { return .changes }
        if state.isOffBranch { return .offBranch }
        return AgentWorkbench.looseFiles(in: place).isEmpty ? nil : .looseFiles
    }

    /// The workbench's loose files with all that is in them, to notice a change while the person was asked.
    @concurrent
    nonisolated private static func looseStamps(of place: AgentChatWorkplace) async -> [String] {
        AgentWorkbench.looseFiles(in: place).flatMap { item in
            [item] + (FileManager.default.subpaths(atPath: item.path) ?? []).map { item.appendingPathComponent($0) }
        }.map { "\($0.path) \(AgentCopyContents.stamp($0))" }
    }

    /// Its git copies.
    private static func copies(of place: AgentChatWorkplace) -> [AgentChatWorkplace] {
        (place.mode == .workbench ? AgentWorkbench.copies(of: place) : [place]).filter { $0.copy != nil }
    }

    private static func state(of place: AgentChatWorkplace) async -> AgentWorktrees.CopyState {
        guard place.mode == .workbench else { return await AgentWorktrees.state(of: place) }
        var all = AgentWorktrees.CopyState(hasUncommittedChanges: false, hasCommits: false, exists: true)
        for copy in copies(of: place) {
            let one = await AgentWorktrees.state(of: copy)
            all.hasUncommittedChanges = all.hasUncommittedChanges || one.hasUncommittedChanges
            all.isOffBranch = all.isOffBranch || one.isOffBranch
        }
        return all
    }

    // MARK: Words

    private static func contents(of place: AgentChatWorkplace) async -> [AgentCopyContents] {
        var found: [AgentCopyContents] = []
        for copy in copies(of: place) {
            guard let folder = copy.copy else { continue }
            found.append(await AgentCopyContents.check(folder))
        }
        return found
    }

    static func question(_ place: AgentChatWorkplace, contents: [AgentCopyContents]) -> String {
        let copies = copies(of: place)
        let loose = AgentWorkbench.looseFiles(in: place).map { AgentWorktrees.plainLine($0.lastPathComponent) }
        let looseNames = loose.prefix(3).joined(separator: ", ") + (loose.count > 3 ? " and more" : "")
        let linked = (place.parts ?? []).filter { !$0.ownCopy }.map(\.folder.lastPathComponent)
        if place.mode == .workbench, copies.isEmpty {
            // (Review) Only links: no copy, and nothing of the person's folders goes. What would go is named.
            let them = loose.count == 1 ? "it" : "them"
            return "It worked in a folder with links to \(linked.formatted(.list(type: .and))). It left \(looseNames) there, which "
                + "\(loose.count == 1 ? "is" : "are") nowhere else. Keep that folder to look at \(them) later, or delete \(them). "
                + "Your folders stay as they are."
        }
        // (The branch it is on now: its agent may have switched.)
        let branch = copies.count == 1 ? contents.first?.branch.map { " on the branch \($0)" } ?? "" : ""
        var held = zip(copies, contents).filter { !$1.isSafe }.map { copy, contents in
            copies.count > 1 ? "In \(copy.copy?.lastPathComponent ?? "a folder"): \(contents.sentences)" : contents.sentences
        }
        if !loose.isEmpty {
            held.append("Beside its copies it has \(looseNames), which \(loose.count == 1 ? "is" : "are") nowhere else.")
        }
        guard place.mode == .workbench else {
            return "It worked in its own copy of \(place.folderName ?? "the project")\(branch). \(held.joined(separator: " ")) "
                + "Keep the copy to look at it later, or delete it with everything in it."
        }
        let copied = (place.parts ?? []).filter(\.ownCopy).map(\.folder.lastPathComponent)
        return "It worked in its own copy of \(copied.isEmpty ? "the project" : copied.formatted(.list(type: .and)))\(branch). "
            + "\(held.joined(separator: " ")) Keep \(copies.count == 1 ? "the copy" : "the copies") to look at later, or delete "
            + "\(copies.count == 1 ? "it" : "them")\(loose.isEmpty ? "" : " and those files") with everything in "
            + "\(copies.count == 1 && loose.isEmpty ? "it" : "them").\(linked.isEmpty ? "" : " The folders it only linked to stay as they are.")"
    }

    /// The question's title and its two buttons (keep, delete).
    static func questionWords(_ place: AgentChatWorkplace) -> (title: String, keep: String, delete: String) {
        let copies = copies(of: place).count
        if place.mode == .workbench, copies == 0 {
            let one = AgentWorkbench.looseFiles(in: place).count == 1
            return ("Keep the \(one ? "file" : "files") this chat left?", one ? "Keep the File" : "Keep the Files",
                    one ? "Delete the File" : "Delete the Files")
        }
        if copies > 1 { return ("Keep this chat's copies?", "Keep the Copies", "Delete the Copies") }
        return ("Keep this chat's copy?", "Keep the Copy", "Delete the Copy")
    }

    /// What the window says about it (nil: nothing happened that the person doesn't know).
    static func notice(_ outcome: Outcome, _ place: AgentChatWorkplace) -> (text: String, isProblem: Bool)? {
        let isBench = place.mode == .workbench
        let folder = folder(of: place).map { isBench ? ProjectSpaces.shortPath($0) : $0.path } ?? ""
        let what = isBench ? "The thread's folders" : "The chat's copy"
        let kept = isBench ? "so they're kept in \(folder)." : "so it's kept in \(folder)."
        switch outcome {
        case .nothing, .kept(.answer), .kept(.needed(asked: false)):
            return nil
        case .removed(let branches, let others):
            func names(_ list: [String]) -> String { list.count == 1 ? "the branch \(list[0])" : "the branches \(list.joined(separator: ", "))" }
            let place = isBench ? "" : " in \(place.folderName ?? "the project")"
            var lines: [String] = []
            if !branches.isEmpty { lines.append("The \(isBench ? "thread" : "chat")'s commits are kept on \(names(branches))\(place).") }
            // (Not "its commits": some or all of them may have been there before the chat.)
            if !others.isEmpty { lines.append("\(isBench ? "The thread's copies were" : "The chat's copy was") on \(names(others)), which stay\(others.count == 1 ? "s" : "") as \(others.count == 1 ? "it is" : "they are")\(branches.isEmpty ? place : "").") }
            return lines.isEmpty ? nil : (lines.joined(separator: " "), false)
        case .kept(.looseFiles):
            return ("The thread's folder has files that are nowhere else, so it's kept in \(folder).", false)
        case .kept(.leftFolder):
            return ("Something came into the thread's folder while it was removed, so the folder is kept in \(folder).", false)
        case .kept(.changes):
            return ("\(what) \(isBench ? "have" : "has") changes, \(kept)", false)
        case .kept(.offBranch):
            return (isBench ? "One of the thread's copies isn't on a branch, or a merge or rebase in it isn't finished, \(kept)"
                    : "The chat's copy isn't on a branch, or a merge or rebase in it isn't finished, \(kept)", false)
        case .kept(.changedSince):
            return ("\(what) changed while you were asked, \(kept)", false)
        case .kept(.needed(asked: true)):
            return ("Another chat needs \(isBench ? "the thread's folders" : "the chat's copy"), \(kept)", false)
        case .kept(.refused):
            return ("\(what) couldn't be removed, \(kept)", true)
        }
    }
}
