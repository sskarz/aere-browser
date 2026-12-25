//
//  BrowserWindowController+Chats.swift
//  Aere Browser
//
//  (Managing things) The chats outside projects: the Agents side's Chats, the pane's Recent and its History, and the chat
//  shown as a tab. Wherever one is listed it is the same item (`ProjectSectionModel.ChatRow`) with the same menu: Open,
//  Rename…, Close, Delete. The name the person gives one is kept (`AgentChatNames`) and shown in every list.
//

import AereAgentKit
import AppKit
import Foundation

extension BrowserWindowController {
    /// "+ New chat": a chat that belongs to no project.
    func newPlainChat() {
        guard projectSide != nil else {
            agentPaneController.openForNewChat(animated: true)
            return
        }
        MachineFolds.unfold(MachineFolds.thisMac)
        openProjectPage(nil)
    }

    /// A row of the Agents side's "Chats": an open chat shows; a recent one reopens.
    func openSidebarChat(_ row: ProjectSectionModel.ChatRow) {
        leaveRemoteProject()
        if projectSide == .tabs { ProjectSides.set(.agents, for: currentSpace.id) }
        AereProjects.setOpenProject(nil, in: currentSpace.id)
        switch row.id {
        case .open(let key):
            openProjectThread(key)
        case .recent(let saved):
            let pane = agentPaneController
            pane.openAsDesk()
            pane.recentPicked(AgentPaneRecentItem(kind: saved.kind, title: row.title, state: "", target: .saved(saved)))
        }
        reloadSidebar()
    }

    // MARK: The menu

    /// What can be done with a chat, wherever it is listed. `open`, `rename` and `anchor` (where a question is asked) are the
    /// list's own.
    func chatItemMenu(_ row: ProjectSectionModel.ChatRow, anchor: NSView?, open: @escaping () -> Void,
                      rename: @escaping () -> Void) -> ItemMenu {
        ItemMenu(
            open: [.init("Open Chat", "aere.menu.chat.open", open)],
            own: showFiles(row),
            rename: .init("Rename Chat…", "aere.menu.chat.rename", rename),
            close: .init("Close Chat", "aere.menu.chat.close") { [weak self] in self?.closeSidebarChat(row) },
            delete: [.init(chatDeleteTitle(row), "aere.menu.chat.delete") { [weak self, weak anchor] in
                self?.deleteSidebarChat(row, anchor: anchor)
            }])
    }

    /// What the agent of a chat without a folder made: the chat has no folder line to get there.
    private func showFiles(_ row: ProjectSectionModel.ChatRow) -> [ItemMenu.Entry] {
        let cwd: String?
        switch row.id {
        case .open(let key): cwd = ProjectSpaces.chat(key).flatMap { $0.sessionWorkingFolder ?? $0.resume?.cwd }
        case .recent(let saved): cwd = saved.cwd
        }
        guard let folder = AgentChatFolders.withFiles(cwd) else { return [] }
        return [.action(.init("Show Files in Finder", "aere.menu.chat.files") {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
        })]
    }

    /// With "…" only when it will ask.
    private func chatDeleteTitle(_ row: ProjectSectionModel.ChatRow) -> String {
        workLost(row) == nil ? "Delete Chat" : "Delete Chat…"
    }

    /// The same on the Agents side, where a chat is renamed in its row.
    func sidebarChatItemMenu(_ row: ProjectSectionModel.ChatRow, anchor: NSView?) -> ItemMenu {
        chatItemMenu(row, anchor: anchor, open: { [weak self] in self?.openSidebarChat(row) }, rename: { [weak self] in
            self?.renameSidebarChat(row)
        })
    }

    func sidebarChatMenu(_ row: ProjectSectionModel.ChatRow, anchor: NSView?) -> NSMenu {
        let menu = sidebarChatItemMenu(row, anchor: anchor).build() ?? NSMenu()
        Self.lastProjectMenu = menu
        return menu
    }

    /// The right-click menu of the chat opened as a tab. Close is its ×: the chat goes on and opens where it was next time.
    /// Rename and Delete are only there for a plain chat that was talked in: a project's threads have theirs on its page.
    func agentChatTabItemMenu() -> ItemMenu? {
        guard agentChatTabOpen, hasAgentPaneController else { return nil }
        let id = agentChatRowID
        var menu = ItemMenu(open: [.init("Open Chat", "aere.menu.chat.open") { [weak self] in self?.selectTab(id: id) }],
                            close: .init("Close Chat", "aere.menu.chat.close") { [weak self] in self?.closeTab(id: id) })
        if let chat = agentPaneController.chat, chat.projectSpaceID == nil, !chat.isNewChat, !chat.isDisposableWhenEmpty {
            let row = ProjectSpaces.chatRow(of: chat, isSelected: true)
            menu.own = showFiles(row)
            menu.rename = .init("Rename Chat…", "aere.menu.chat.rename") { [weak self] in
                guard let self else { return }
                self.renameChat(row, in: self.rootView.sidebar.row(for: id) as? InlineRenamableRow, backTo: .item(id))
            }
            menu.delete = [.init(chatDeleteTitle(row), "aere.menu.chat.delete") { [weak self] in
                guard let self else { return }
                self.deleteSidebarChat(row, anchor: self.rootView.sidebar.row(for: id))
            }]
        }
        return menu
    }

    /// The menu of a row of the pane's Recent: a chat's, or its thread's when it belongs to a project.
    func recentChatMenu(_ item: AgentPaneRecentItem, in row: NSView, open: @escaping () -> Void) -> ItemMenu? {
        let chat: ProjectSectionModel.ChatRow
        switch item.target {
        case .open(let key):
            guard let live = ProjectSpaces.chat(key) else { return nil }
            guard live.projectSpaceID == nil else { return live.isCoordinator ? nil : threadItemMenu(.live(live.projectKey), anchor: row) }
            chat = ProjectSpaces.chatRow(of: live)
        case .saved(let saved):
            if let record = ProjectChatStore.records.values.first(where: { $0.sessionID == saved.sessionID && $0.kind == saved.kind }) {
                return record.role == .thread ? threadItemMenu(.saved(record.key), anchor: row) : nil
            }
            chat = .init(id: .recent(saved), kind: saved.kind, title: item.title, at: saved.savedAt ?? .distantPast, needsYou: false,
                         isSelected: false)
        }
        var menu = chatItemMenu(chat, anchor: row, open: open, rename: { [weak self, weak row] in
            self?.renameChat(chat, in: nil, beside: row)
        })
        // Closed already: Recent is where it can be found again.
        if case .saved(let saved) = item.target, AgentPaneClosedChats.contains(saved.sessionID) { menu.close = nil }
        return menu
    }

    /// The menu of a row of the pane's History (the agent's own list).
    func historyChatMenu(_ session: AgentChatSessionSummary, title: String, kind: AgentPaneAgentKind, profileID: UUID?, in row: NSView,
                         open: @escaping () -> Void) -> ItemMenu? {
        let live = ProjectSpaces.allChats.first { $0.choice.kind == kind && $0.phase != .closed && $0.listedSessionID == session.id }
        // A project's chat is in that list too: there it can only be opened.
        guard live?.projectSpaceID == nil, !AgentChatRemoval.belongsToProject(session.id, kind: kind) else {
            return ItemMenu(open: [.init("Open Chat", "aere.menu.chat.open", open)])
        }
        let chat: ProjectSectionModel.ChatRow
        if let live {
            chat = ProjectSpaces.chatRow(of: live)
        } else {
            var saved = AgentPaneLastChat(kind: kind, sessionID: session.id, cwd: session.cwd, title: session.title)
            saved.profileID = profileID
            saved.savedAt = session.updatedAt
            chat = .init(id: .recent(saved), kind: kind, title: title, at: session.updatedAt ?? .distantPast, needsYou: false, isSelected: false)
        }
        var menu = chatItemMenu(chat, anchor: row, open: open, rename: { [weak self, weak row] in
            self?.renameChat(chat, in: nil, beside: row)
        })
        // Closing is for what is open: every chat the agent ever had is in this list.
        if live == nil { menu.close = nil }
        return menu
    }

    // MARK: Rename

    /// Rename… on the Agents side: in its row.
    func renameSidebarChat(_ row: ProjectSectionModel.ChatRow) {
        renameChat(row, in: rootView.sidebar.projectSection.row(for: .chat(row.key)), backTo: .chat(row.key))
    }

    /// Types the new name over the row's title when there is one, else asks on a card `beside` where the chat is listed.
    private func renameChat(_ row: ProjectSectionModel.ChatRow, in place: InlineRenamableRow?, backTo target: SidebarMenuTarget? = nil,
                            beside view: NSView? = nil) {
        commandBar.dismiss()
        if let place, place.window != nil, !place.isHiddenOrHasHiddenAncestor {
            let fromKeyboard = rootView.sidebar.keyboard.isFocused
            place.scrollToVisible(place.bounds)
            place.beginInlineRename { [weak self] typed in
                guard let self else { return }
                self.giveKeyboardBackAfterRename(to: fromKeyboard ? target : nil)
                if let typed, typed != row.title { self.nameChat(row, typed) }
            }
            return
        }
        let card = view.flatMap { $0.window == nil ? nil : $0 } ?? (hasAgentPaneController ? agentPaneController.view : nil) ?? rootView.sidebar
        showRename("Rename Chat", name: row.title, besides: card) { [weak self] name in
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw WorkspaceError.emptyName }
            self?.nameChat(row, name)
        }
    }

    /// The chat is called `name` from now on, in every list. Nothing typed keeps its name.
    func nameChat(_ row: ProjectSectionModel.ChatRow, _ name: String) {
        let line = AgentAttentionCaption.singleLine(name, limit: 80)
        guard !line.isEmpty else { return }
        switch row.id {
        case .open(let key):
            ProjectSpaces.chat(key)?.rename(line)
        case .recent(let saved):
            AgentPaneRecentChats.retitle(saved.sessionID, kind: saved.kind, to: line)
            // (For Earlier chats, the agent's own list.)
            AgentChatNames.set(line, of: saved.sessionID, kind: saved.kind)
            // Opened meanwhile: its header follows.
            for chat in ProjectSpaces.allChats where chat.choice.kind == saved.kind && chat.listedSessionID == saved.sessionID {
                chat.rename(line)
            }
        }
        ProjectSpaces.changed()
        if hasAgentPaneController { agentPaneController.chatListChanged() }
    }

    // MARK: Close

    /// "Close Chat": an open chat ends; either way it leaves the Agents side's list (Recent, History and ⇧⌘T still have it).
    func closeSidebarChat(_ row: ProjectSectionModel.ChatRow) {
        switch row.id {
        case .open(let key):
            guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat) else { return }
            AgentChatRemoval.close(chat, in: owner, from: self)
        case .recent(let saved):
            AgentPaneClosedChats.add(saved.sessionID)
            AgentPaneController.all.forEach { $0.forgetChatOnItsWay(saved.sessionID) }
            noteClosedAgentChat(saved)
            ProjectSpaces.changed()
        }
    }

    // MARK: Delete

    /// (Tests) Answers the delete question instead of showing it; the one asked last (nil: it wasn't asked).
    static var testChatDeleteAnswer: Bool?
    static var lastChatDeleteConfirm: ItemDeleteConfirm?

    private func workLost(_ row: ProjectSectionModel.ChatRow) -> AgentChatRemoval.Work? {
        switch row.id {
        case .open(let key):
            let chat = ProjectSpaces.chat(key)
            return AgentChatRemoval.work(kind: row.kind, sessionID: chat?.listedSessionID, open: chat)
        case .recent(let saved):
            return AgentChatRemoval.work(kind: saved.kind, sessionID: saved.sessionID, open: nil)
        }
    }

    /// Delete Chat: it goes at once with 8 s to undo, then Aere forgets it and its agent deletes it from its own history
    /// (`AgentChatRemoval`). It asks first only while the agent is at work in it, the background included: that ends.
    func deleteSidebarChat(_ row: ProjectSectionModel.ChatRow, anchor: NSView?) {
        var open: AgentPaneChat?
        let sessionID: String?
        let profile: UUID?
        switch row.id {
        case .open(let key):
            guard let chat = ProjectSpaces.chat(key) else { return }
            open = chat
            sessionID = chat.listedSessionID
            profile = chat.profileID ?? currentSpace.profileID
        case .recent(let saved):
            sessionID = saved.sessionID
            profile = saved.profileID
        }
        let kind = row.kind, title = row.title
        let go = { [weak self, weak open] in
            guard let self, let key = AgentChatRemoval.begin(kind: kind, sessionID: sessionID, title: title, profileID: profile,
                                                             open: open, in: self) else { return }
            if self.hasAgentPaneController { self.agentPaneController.chatListChanged() }
            self.showDeletedToast(AgentChatRemoval.deletedMessage(title: title, kind: kind), copies: []) { [weak self] in
                let isBack = AgentChatRemoval.undo(key)
                if let self, self.hasAgentPaneController { self.agentPaneController.chatListChanged() }
                return isBack
            }
        }
        Self.lastChatDeleteConfirm = nil
        guard let work = workLost(row) else { return go() }
        askToDeleteChat(row, work: work, anchor: anchor, go: go)
    }

    /// Asks, and (review) again when by the time of the answer more would be lost than the question said.
    private func askToDeleteChat(_ row: ProjectSectionModel.ChatRow, work: AgentChatRemoval.Work, anchor: NSView?, go: @escaping () -> Void) {
        let answered = { [weak self, weak anchor] in
            guard let self, let now = self.workLost(row), now.isMore(than: work) else { return go() }
            self.askToDeleteChat(row, work: now, anchor: anchor, go: go)
        }
        let confirm = ItemDeleteConfirm(question: AgentChatRemoval.question(title: row.title, kind: row.kind, work: work),
                                        identifier: "aere.chatDelete")
        Self.lastChatDeleteConfirm = confirm
        confirm.onDelete = answered
        if let answer = Self.testChatDeleteAnswer {
            if answer { answered() }
            return
        }
        // (Review) The row may have been made again while the menu was up: the Chats section stands in.
        let section = rootView.sidebar.projectSection
        guard !isTesting, let place = anchor?.window != nil ? anchor : (section.window != nil ? section : nil) else { return }
        confirm.show(relativeTo: place)
    }

    // MARK: Reopen (⇧⌘T)

    /// A chat this window closed (⇧⌘T brings it back on the Agents side).
    func noteClosedAgentChat(_ saved: AgentPaneLastChat) {
        closedAgentChats.removeAll { $0.sessionID == saved.sessionID }
        closedAgentChats.append(saved)
        if closedAgentChats.count > 20 { closedAgentChats.removeFirst(closedAgentChats.count - 20) }
    }

    /// ⇧⌘T on the Agents side: the chat this window closed last opens again where it left off. False: none (or not on
    /// the Agents side), and ⇧⌘T reopens a tab as before.
    func reopenClosedAgentChat() -> Bool {
        // (Review) Only over the plain chats: a page the agent opened, or a project's page, reopens a tab as before.
        guard projectSide == .agents, openProjectID == nil, isShowingAgentChat else { return false }
        let profile = currentSpace.profileID
        // Already open again, or deleted for good: dropped. One whose Undo still shows is passed over. Another profile's
        // chats stay for its own Spaces.
        closedAgentChats.removeAll { saved in
            AgentDeletedChats.contains(saved.sessionID, kind: saved.kind)
                || ProjectSpaces.allChats.contains { ($0.listedSessionID == saved.sessionID || $0.sessionsBefore.contains(saved.sessionID)) && $0.phase != .closed }
                // It went on in a new session since, and was closed again.
                || AgentPaneRecentChats.load().contains { $0.earlierSessions?.contains(saved.sessionID) == true && $0.wireKey == saved.wireKey }
        }
        guard let index = closedAgentChats.lastIndex(where: { $0.profileID == profile && !AgentChatRemoval.isGone($0.sessionID, kind: $0.kind) })
        else { return false }
        let saved = closedAgentChats.remove(at: index)
        AgentPaneClosedChats.remove(saved.sessionID)
        openSidebarChat(.init(id: .recent(saved), kind: saved.kind, title: ProjectSpaces.recentTitle(saved), at: saved.savedAt ?? Date(),
                              needsYou: false, isSelected: false))
        return true
    }
}
