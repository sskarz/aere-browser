//
//  RemoteHostEdits.swift
//  Aere Browser
//
//  (iPhone, 2026-12-25) A thread or a chat of this Mac renamed, resolved, closed or deleted from a device
//  (docs/features/iphone-app.md). The same as its menu here does, except that nothing is asked and no Undo is offered here: the person
//  is somewhere else, so the device asks before it deletes. What nobody committed in a thread's own copy is always kept. A folder Aere
//  made for one chat goes with it, as it does here once Undo is over.
//

import AereAgentKit
import Foundation

@MainActor
enum RemoteHostEdits {
    static let coordinatorStays = "A project's own chat goes with its project."
    static let onlyThreads = "Only a project's threads can do that."

    /// Nil: done, here or before it was asked.
    static func make(_ edit: RemoteChatEdit, in key: UUID) async -> String? {
        await ProjectChatStore.waitUntilLoaded()
        guard let found = RemoteHostChats.find(key) else {
            // Closed or deleted already is what was asked. Closed isn't deleted, and neither is one of an archived project.
            return edit == .close || edit == .delete && isDeleted(key) ? nil : RemoteHostActions.gone
        }
        switch found {
        case .live(let chat): return chat.isCoordinator ? coordinatorStays : chat.projectSpaceID == nil ? make(edit, plain: chat) : await make(edit, thread: chat)
        case .saved(let record): return record.role == .coordinator ? coordinatorStays : await make(edit, saved: record.key)
        case .asleep(let chat): return make(edit, asleep: chat)
        }
    }

    /// Not while its agent starts: a new chat without its first message is none, and would be gone for whoever took it back.
    static func changesQueue(of chat: AgentPaneChat) -> Bool { ![.idle, .starting].contains(chat.phase) }

    /// The buttons of a message that waits here, above this chat's box.
    static func make(_ edit: RemoteQueueEdit, of item: Int, saying text: String, in key: UUID) -> String? {
        guard case .live(let chat) = RemoteHostChats.find(key), let message = chat.personQueue.held.first(where: { $0.id == item && RemoteWire.inLine($0.text) == text }) else {
            return "That message isn\u{2019}t waiting any more."
        }
        guard changesQueue(of: chat) else { return "The agent is still starting. Your message goes right after." }
        switch edit {
        case .sendNow: chat.sendQueuedNow(item)
        // (Never into the box here: whoever asked has the words.)
        case .takeBack where !message.context.isEmpty || (!message.files.isEmpty && !message.isFromAfar): return "What goes with that message is only on this Mac."
        case .takeBack, .remove: chat.removeQueued(item)
        }
        return nil
    }

    private static func isDeleted(_ key: UUID) -> Bool {
        if ProjectDeletion.isHidden(thread: key) { return true }
        return ProjectChatStore.record(key) == nil && !ProjectSpaces.allChats.contains { $0.projectKey == key && $0.phase != .closed }
            && !AgentPaneRecentChats.load().contains { $0.wireKey == key && !ProjectDeletion.isHidden($0) }
    }

    private static func make(_ edit: RemoteChatEdit, thread chat: AgentPaneChat) async -> String? {
        switch edit {
        case .rename(let name): return rename(name) { chat.rename($0) }
        case .resolve:
            guard !ProjectCoordinator.isResolved(chat) else { return nil }
            guard let owner = ProjectSpaces.controller(of: chat) else { return RemoteHostActions.gone }
            owner.resolveThread(chat, note: nil)
        case .reopen: ProjectCoordinator.reopenIfResolved(chat)
        case .close: return "A thread is resolved or deleted, not closed."
        case .delete: await deleteThread(chat.projectKey)
        case .bringIn(let target): return await bringIn(chat.projectKey, ProjectThreadMerge.source(of: chat), into: target, chat: chat)
        }
        return nil
    }

    private static func make(_ edit: RemoteChatEdit, saved key: UUID) async -> String? {
        switch edit {
        case .rename(let name): return rename(name) { ProjectCoordinator.rename(record: key, to: $0) }
        case .resolve: ProjectCoordinator.resolve(record: key, note: nil)
        case .reopen: ProjectCoordinator.reopen(record: key)
        case .close: return "A thread is resolved or deleted, not closed."
        case .delete: await deleteThread(key)
        case .bringIn(let target):
            let source: ProjectThreadMerge.Source? = if let record = ProjectChatStore.record(key) { await ProjectThreadMerge.source(of: record) } else { nil }
            return await bringIn(key, source, into: target, chat: nil)
        }
        return nil
    }

    /// Outside projects, and open here.
    private static func make(_ edit: RemoteChatEdit, plain chat: AgentPaneChat) -> String? {
        guard let owner = ProjectSpaces.controller(of: chat) else { return RemoteHostActions.gone }
        switch edit {
        case .rename(let name): return rename(name) { chat.rename($0) }
        case .resolve, .reopen, .bringIn: return onlyThreads
        case .close: AgentChatRemoval.close(chat, in: owner, from: owner.browser, ask: false)
        case .delete:
            AgentChatRemoval.begin(kind: chat.choice.kind, sessionID: chat.agentSessionID ?? chat.resume?.id, title: ProjectSpaces.title(of: chat),
                                   profileID: chat.profileID ?? owner.browser?.currentSpace.profileID, open: chat, in: nil)
            listsChanged()
        }
        return nil
    }

    private static func make(_ edit: RemoteChatEdit, asleep chat: AgentPaneLastChat) -> String? {
        switch edit {
        case .rename(let name): return rename(name) { AgentPaneRecentChats.rename(chat, to: $0); ProjectSpaces.changed(); listsChanged() }
        case .resolve, .reopen, .bringIn: return onlyThreads
        case .close: AgentChatRemoval.close(chat, from: nil)
        case .delete:
            AgentChatRemoval.begin(kind: chat.kind, sessionID: chat.sessionID, title: ProjectSpaces.recentTitle(chat), profileID: chat.profileID, open: nil, in: nil)
            listsChanged()
        }
        return nil
    }

    /// As "Bring In…" in the thread's menu here. The phone asked its person, with the branch it names.
    private static func bringIn(_ key: UUID, _ source: ProjectThreadMerge.Source?, into target: String, chat: AgentPaneChat?) async -> String? {
        guard let source, ProjectThreadMerge.check(of: key) != nil else { return "There\u{2019}s nothing new on that thread\u{2019}s branch to bring in." }
        guard let now = await AgentWorktrees.branch(of: source.root), now == target else {
            if let chat { await ProjectThreadMerge.recheck(chat) } else { ProjectThreadMerge.forget(key) }
            return "\(ProjectSpaces.shortPath(source.root)) isn\u{2019}t on \(target) any more. Nothing was changed."
        }
        let result = await ProjectThreadMerge.bringIn(source), said = ProjectThreadMerge.settle(result, source: source, key: key, chat: chat)
        if case .broughtIn = result { return nil }
        return said.words
    }

    private static func rename(_ name: String, _ body: (String) -> Void) -> String? {
        let line = AgentAttentionCaption.singleLine(name, limit: 80)
        guard !line.isEmpty else { return "It needs a name." }
        body(line)
        return nil
    }

    private static func deleteThread(_ key: UUID) async {
        let copies = await ProjectDeletion.uncommitted(ofThread: key)
        ProjectDeletion.beginThread(key, copies: copies, in: nil)
    }

    /// "Recent" under a new chat's box, in every window.
    private static func listsChanged() { AgentPaneController.all.forEach { $0.chatListChanged() } }
}
