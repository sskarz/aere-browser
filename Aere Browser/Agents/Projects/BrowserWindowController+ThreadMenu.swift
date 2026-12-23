//
//  BrowserWindowController+ThreadMenu.swift
//  Aere Browser
//
//  (Managing things) The one menu of a project's thread, wherever it is listed: its row in the threads panel, the ⋯ of an open
//  thread, the pane's Recent. And its one rename: the name in the thread's header, typed over in place.
//

import AppKit
import Foundation

extension BrowserWindowController {
    func threadRowMenu(_ id: ProjectThreadsModel.RowID, anchor: NSView? = nil) -> NSMenu? {
        let menu = threadItemMenu(id, anchor: anchor)?.build()
        if menu != nil { Self.lastProjectMenu = menu }
        return menu
    }

    /// `anchor`: where deleting asks, when it does (nil: at the thread's row).
    func threadItemMenu(_ id: ProjectThreadsModel.RowID, anchor: NSView? = nil) -> ItemMenu? {
        var menu = ItemMenu()
        switch id {
        case .live(let key):
            guard let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) else { return nil }
            let ref = ObjectIdentifier(chat)
            menu.open = [.init("Open", "aere.menu.thread.open") { [weak self] in self?.openProjectThread(ref) }]
            // (2026-12-22) Not for one nobody wrote in: an empty box on the Tabs side becomes a plain chat.
            if !chat.isNewChat {
                menu.open.append(.init("Open in a Tab", "aere.menu.thread.openInTab") { [weak self] in self?.openThreadInTab(ref) })
            }
            if ProjectCoordinator.isResolved(chat) {
                // (2026-12-16) A resolved thread shown to be read: back among the project's threads (no agent starts
                // until it's written to).
                menu.own.append(.action(.init("Reopen", "aere.menu.thread.reopen") { [weak chat] in
                    guard let chat else { return }
                    ProjectCoordinator.reopenIfResolved(chat)
                }))
            } else {
                menu.own.append(.action(.init("Resolve", "aere.menu.thread.resolve") { [weak chat] in
                    guard let chat, let owner = ProjectSpaces.controller(of: chat) else { return }
                    owner.closeChat(chat, ask: true)
                }))
            }
            menu.own += folderEntries(chat.workplace.workingFolder)
            menu.own += mergeEntries(id, chat: chat, anchor: anchor)
            menu.own.append(.submenu(title: "Hand to", identifier: "aere.menu.handTo", handToMenu(chat)))
            menu.rename = .init("Rename…", "aere.menu.thread.rename") { [weak self] in self?.renameThread(ref) }
            if projectPageThread === chat {
                menu.close = .init("Close Thread", "aere.menu.thread.close") { [weak self] in self?.leavePanelThread() }
            }
        case .saved(let key):
            guard let record = ProjectChatStore.record(key), !ProjectDeletion.isHidden(thread: key) else { return nil }
            menu.open = [.init("Open", "aere.menu.thread.open") { [weak self] in self?.openThreadsPanelRow(id) }]
            menu.own.append(.action(.init(record.resolved ? "Reopen" : "Resolve",
                                          record.resolved ? "aere.menu.thread.reopen" : "aere.menu.thread.resolve") {
                guard var record = ProjectChatStore.record(key) else { return }
                record.resolved.toggle()
                record.isUnseen = nil
                record.resolvedNote = nil
                ProjectChatStore.save(record)
                ProjectSpaces.changed()
            }))
            menu.own += folderEntries(record.cwd.map { URL(fileURLWithPath: $0, isDirectory: true) })
            menu.own += mergeEntries(id, chat: nil, anchor: anchor)
            menu.rename = .init("Rename…", "aere.menu.thread.rename") { [weak self] in self?.renameSavedThread(key) }
        }
        let key = id.key
        let title = ProjectDeletion.loss(ofThread: key) == nil ? "Delete Thread" : "Delete Thread…"
        menu.delete = [.init(title, "aere.menu.thread.delete") { [weak self, weak anchor] in
            self?.deleteThread(key, anchor: anchor ?? self?.projectDeskStorage?.threadsPanel.rowView(for: id))
        }]
        return menu
    }

    /// Return, ⌫ and the rest on a thread's row.
    func threadRowKeys(_ id: ProjectThreadsModel.RowID) -> ItemRowKeys {
        let menu = threadItemMenu(id)
        return ItemRowKeys(open: menu?.open.first?.handler, rename: menu?.rename?.handler, delete: menu?.delete.last?.handler)
    }

    private func folderEntries(_ folder: URL?) -> [ItemMenu.Entry] {
        guard let folder, AgentWorkplaceMemory.isFolder(folder.path) else { return [] }
        return [.action(.init("Show Its Folder in Finder", "aere.menu.threadFolder") {
            if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        })]
    }

    // MARK: Bringing a thread's work in (thread safety PR 2)

    /// "Bring In…" when its branch's last check merges cleanly into the folder's branch; "Ask tN to Fix Conflicts" when it
    /// doesn't (an open thread only: the words go in its box for the person to send). Nothing before a thread with its own
    /// copy has reported.
    private func mergeEntries(_ id: ProjectThreadsModel.RowID, chat: AgentPaneChat?, anchor: NSView?) -> [ItemMenu.Entry] {
        guard let check = ProjectThreadMerge.check(of: id.key) else { return [] }
        let label = chat.flatMap { ProjectSpaces.threadID(of: $0) }
            ?? ProjectChatStore.record(id.key)?.number.map { "t\($0)" } ?? "the Thread"
        if check.conflicts.isEmpty {
            return [.action(.init("Bring In…", "aere.menu.thread.bringIn") { [weak self, weak anchor] in
                self?.askBringIn(id, chat: chat, anchor: anchor)
            })]
        }
        guard let chat else { return [] }
        let ref = ObjectIdentifier(chat)
        return [.action(.init("Ask \(label) to Fix Conflicts", "aere.menu.thread.fixConflicts") { [weak self, weak chat] in
            guard let self, let chat, let source = ProjectThreadMerge.source(of: chat) else { return }
            if ProjectCoordinator.isResolved(chat) { ProjectCoordinator.reopenIfResolved(chat) }
            chat.suggestInBox(ProjectThreadMerge.fixRequest(source, target: check.target, files: check.conflicts))
            self.openProjectThread(ref)
        })]
    }

    private func askBringIn(_ id: ProjectThreadsModel.RowID, chat: AgentPaneChat?, anchor: NSView?) {
        Task { @MainActor [weak self] in
            var found: ProjectThreadMerge.Source?
            if let chat {
                found = ProjectThreadMerge.source(of: chat)
            } else if let record = ProjectChatStore.record(id.key) {
                found = await ProjectThreadMerge.source(of: record)
            }
            guard let self else { return }
            guard let source = found, let target = await AgentWorktrees.branch(of: source.root),
                  let ahead = await ProjectThreadMerge.ahead(source.branch, of: target, in: source.root), ahead > 0 else {
                ProjectThreadMerge.forget(id.key)
                return self.rootView.pageNotice.show("There's nothing new on that thread's branch to bring in.", kind: .info)
            }
            let place = anchor ?? self.projectDeskStorage?.threadsPanel.rowView(for: id) ?? self.rootView.sidebar
            let commits = "\(ahead) commit\(ahead == 1 ? "" : "s")"
            let question = "Bring \(source.label)'s work into \(target)? Its branch \(source.branch) (\(commits)) is merged into \(target) "
                + "in \(ProjectSpaces.shortPath(source.root)) with a merge commit. Nothing is pushed."
            ItemDeleteConfirm.ask(question, identifier: "aere.thread.bringIn", deleteTitle: "Bring In", destructive: false, at: place) { [weak self] in
                Task { @MainActor [weak self] in
                    let result = await ProjectThreadMerge.bringIn(source)
                    self?.saidBringIn(result, source: source, key: id.key, chat: chat)
                }
            }
        }
    }

    private func saidBringIn(_ result: ProjectThreadMerge.BringResult, source: ProjectThreadMerge.Source, key: UUID, chat: AgentPaneChat?) {
        let where_ = ProjectSpaces.shortPath(source.root)
        switch result {
        case .broughtIn(let commits, let target):
            ProjectThreadMerge.forget(key)
            rootView.pageNotice.show("Brought \(source.label)'s \(commits) commit\(commits == 1 ? "" : "s") into \(target) in \(where_).", kind: .saved)
            if let chat { ProjectInbox.tellCoordinator(about: chat, what: "had its work brought into \(target) by the person", text: source.branch) }
            // (Play-test, PR 235) The folder's branch moved: the other threads' lines are checked against it again.
            if let space = chat?.projectSpaceID ?? ProjectChatStore.record(key)?.projectID {
                Task { await ProjectThreadMerge.recheckThreads(in: space, except: key) }
            }
        case .nothingToBring:
            ProjectThreadMerge.forget(key)
            rootView.pageNotice.show("There's nothing new on \(source.branch) to bring in.", kind: .info)
        case .folderHasChanges:
            rootView.pageNotice.show("\(where_) has uncommitted changes. Commit or put them aside, then bring \(source.label)'s work in.", kind: .problem)
        case .conflicts(let files):
            if let chat { Task { await ProjectThreadMerge.recheck(chat) } } else {
                ProjectThreadMerge.found(files, target: ProjectThreadMerge.check(of: key)?.target ?? "its branch", for: key)
            }
            rootView.pageNotice.show("\(source.label)'s branch now conflicts in \(files.prefix(3).joined(separator: ", ")). Nothing was changed.", kind: .problem)
        case .failed(let why):
            rootView.pageNotice.show("Couldn't bring \(source.label)'s work in: \(why). Nothing was changed.", kind: .problem)
        case .needsLook(let why):
            rootView.pageNotice.show("Bringing \(source.label)'s work in stopped partway (\(why)). Look at \(where_) before going on.", kind: .problem)
        }
        ProjectSpaces.changed()
    }

    /// (Play-test, beta 25) Only agents that are set up: what was last seen at once, then checked again while the menu is open
    /// (the list changes in place).
    private func handToMenu(_ chat: AgentPaneChat) -> NSMenu {
        let handTo = NSMenu()
        handTo.autoenablesItems = false
        let fill: (Set<AgentPaneAgentKind>?) -> Void = { [weak self, weak chat, weak handTo] kinds in
            guard let handTo else { return }
            handTo.removeAllItems()
            for agent in AgentThreadCommand.aliases where kinds?.contains(agent.kind) ?? true {
                handTo.addAction(agent.name, "aere.menu.handTo.\(agent.kind.rawValue)") { [weak self, weak chat] in
                    guard let self, let chat else { return }
                    self.handOff(chat, to: agent.kind)
                }
            }
            if handTo.items.isEmpty {
                let none = NSMenuItem(title: "No agent is ready yet. Add one in Settings ▸ AI Agents.", action: nil, keyEquivalent: "")
                none.isEnabled = false
                none.identifier = NSUserInterfaceItemIdentifier("aere.menu.handTo.none")
                handTo.addItem(none)
            }
        }
        let seen = ProjectSpaces.availableKinds
        fill(seen)
        Task { @MainActor in
            _ = await ProjectSpaces.availableChoice(AgentThreadCommand.aliases.first?.kind ?? .claude)
            if let now = ProjectSpaces.availableKinds, now != seen { fill(now) }
        }
        return handTo
    }

    /// "Open in a Tab": the thread's chat as a tab on the Tabs side.
    func openThreadInTab(_ key: ObjectIdentifier) {
        guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat), owner.browser === self else {
            return openProjectThread(key)
        }
        setProjectSide(.tabs)
        owner.show(chat)
        owner.openAsTab()
    }

    // MARK: Rename

    /// Rename… on a thread: opened in the panel, its name in the header typed over.
    func renameThread(_ key: ObjectIdentifier) {
        openProjectThread(key)
        guard let desk = projectDeskStorage, projectPageThread.map(ObjectIdentifier.init) == key else { return }
        desk.layoutSubtreeIfNeeded()
        desk.threadsPanel.threadBar.beginRename()
    }

    /// The same for one asleep since a restart: it opens to be read (its agent doesn't start). When it can't (its agent is
    /// gone, the window is full), a card asks for the name.
    func renameSavedThread(_ key: UUID) {
        guard let record = ProjectChatStore.record(key) else { return }
        if readyToOpen(record) { openThreadsPanelRow(.saved(key)) }
        if let chat = projectPageThread, chat.projectKey == key { return renameThread(ObjectIdentifier(chat)) }
        let place = projectDeskStorage?.threadsPanel.rowView(for: .saved(key)) ?? rootView.sidebar
        showRename("Rename Thread", name: record.title ?? "", besides: place) { name in
            let line = AgentAttentionCaption.singleLine(name, limit: 80)
            guard !line.isEmpty else { throw WorkspaceError.emptyName }
            guard var record = ProjectChatStore.record(key) else { return }
            record.title = line
            ProjectChatStore.save(record)
            ProjectSpaces.changed()
        }
    }

    private func readyToOpen(_ record: ProjectChatRecord) -> Bool {
        showsProjectPage && openProjectID == record.projectID
            && agentPaneController.chats.count < AgentPaneController.maxChats && agentPaneController.canOpen(record.kind)
    }
}
