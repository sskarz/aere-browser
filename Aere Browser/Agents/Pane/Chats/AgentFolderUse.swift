//
//  AgentFolderUse.swift
//  Aere Browser
//
//  (Managing things, part 5; review) Who needs one of Aere's copies or workbenches: the one answer everything that removes or
//  moves such a folder asks for (a chat that ends, a project's or thread's final delete, Saved copies). A chat that was just
//  deleted is in no window, but its Undo brings it back into its folder, so it counts as much as an open one.
//

import Foundation

@MainActor
enum AgentFolderUse {
    enum Need: Equatable, Sendable {
        /// A chat in a window works in it.
        case open
        /// A chat, thread or project that was just deleted works in it: Undo brings it back.
        case undo
    }

    /// Who needs the copy at `folder` now, `chat` itself left out (nil: nobody). `chats`: instead of those in the windows.
    static func need(of folder: URL, besides chat: AgentPaneChat? = nil, chats: [AgentPaneChat]? = nil) -> Need? {
        func isNeeded(by chats: [AgentPaneChat]) -> Bool { chats.contains { $0 !== chat && works($0, in: folder) } }
        if isNeeded(by: chats ?? ProjectSpaces.allChats) { return .open }
        return ProjectDeletion.isKeptForUndo(folder) || isNeeded(by: chatsAside) ? .undo : nil
    }

    /// Chats in no window whose Undo is still offered.
    static var chatsAside: [AgentPaneChat] {
        AgentChatRemoval.chatsAside + ProjectDeletion.pending.values.flatMap(\.chats) + ProjectDeletion.pendingThreads.values.flatMap(\.chats)
    }

    private static func works(_ chat: AgentPaneChat, in folder: URL) -> Bool {
        let place = chat.workplace
        // (A chat that works right in a folder above the copies folder doesn't use every copy in it.)
        let own = [place.copy, place.workbench, place.workingFolder, chat.sessionWorkingFolder.map { URL(fileURLWithPath: $0) }] + chat.addedFolders.map(\.part.entry)
        return own.contains { $0.map { isAeres($0) && covers($0, folder) } ?? false }
    }

    /// Inside the copies folder or the one for kept copies.
    static func isAeres(_ url: URL) -> Bool {
        AgentWorktrees.isAereCopy(url) || url.standardizedFileURL.path.hasPrefix(ProjectDeletion.keptRoot.standardizedFileURL.path + "/")
    }

    /// One is the other, or holds it.
    static func covers(_ folder: URL, _ copy: URL) -> Bool {
        let path = copy.standardizedFileURL.path, other = folder.standardizedFileURL.path
        return other == path || other.hasPrefix(path + "/") || path.hasPrefix(other + "/")
    }
}
