// PhoneFolders.swift: the folders of a chat, which come and go while it runs, as in + ▸ Folder on the Mac.

import AereAgentKit
import Foundation

/// Asked for here, and that Mac hasn't said yet that it is so.
struct PhoneFolderPress {
    let id: UUID
    let folder: RemoteChatFolder
    let change: RemoteFolderChange
}

extension PhoneLink {
    /// Of a chat on screen (`watch`), with what was just asked for here. The one it began in is first. Empty: none, or not known yet.
    public func folders(in chat: UUID) -> [RemoteChatFolder] {
        guard let state = chats[chat]?.state else { return [] }
        // (A Mac that knows only the one it began in.)
        var folders = state.folders ?? state.folder.map { [RemoteChatFolder(path: $0, name: ($0 as NSString).lastPathComponent, ownCopy: state.isOwnCopy == true ? true : nil, isFirst: true)] } ?? []
        for press in folderPresses[chat] ?? [] {
            let index = folders.firstIndex { $0.path == press.folder.path }
            switch press.change {
            case .add: if index == nil { folders.append(press.folder) }
            case .remove: if let index { folders.remove(at: index) }
            case .ownCopy(let isOwn): if let index { folders[index].ownCopy = isOwn }
            }
        }
        return folders
    }

    /// Folders can come into this chat and leave it now. Not while it is asleep, or where a Mac can't.
    public func changesFolders(in chat: UUID) -> Bool { takesFolders && chats[chat]?.state.folders != nil && nextAgent(in: chat) == nil }

    /// Shown at once. If that Mac refuses, it goes back and `pickProblem` says why. `folder`: one of `folders(in:)`, or one that comes.
    public func change(_ folder: RemoteChatFolder, _ change: RemoteFolderChange, in chat: UUID) {
        guard changesFolders(in: chat) else { return }
        let now = folders(in: chat).first { $0.path == folder.path }
        switch change {
        case .add: guard now == nil else { return }
        case .remove: guard let now, now.isFirst != true else { return }
        case .ownCopy(let isOwn): guard let now, now.isOpen == true, now.ownCopy != isOwn else { return }
        }
        var folder = folder
        if case .add = change, let state = chats[chat]?.state { folder.waits = PhoneText.canStop(state) ? true : nil }
        let mine = PhoneFolderPress(id: UUID(), folder: folder, change: change)
        clearPickProblem(in: chat)
        folderPresses[chat, default: []].append(mine)
        press({ .chatFolder(id: $0, chat: chat, path: folder.path, change) }) { [weak self] problem in
            guard let self else { return }
            if let problem {
                self.settle(mine, in: chat)
                return self.showPickProblem(problem, in: chat)
            }
            // What the chat says about it comes a moment after the answer.
            let wait = 2 * self.world.second
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.settle(mine, in: chat)
            }
        }
    }

    private func settle(_ press: PhoneFolderPress, in chat: UUID) {
        folderPresses[chat]?.removeAll { $0.id == press.id }
        if folderPresses[chat]?.isEmpty == true { folderPresses[chat] = nil }
    }
}
