//
//  BrowserWindowController+SidebarMenus.swift
//  Aere Browser
//
//  The right-click menu of everything in the sidebar: a tab, a pinned tab, a favorite, a folder, a note, a Sketchbook, the
//  agent chat's row, a Space's dot. (Managing things) Each is an `ItemMenu`, so they all have the same order. (Lend a tab)
//  A web tab can be handed to a running agent and taken back.
//

import AppKit

extension BrowserWindowController {
    /// The context menu for a sidebar row, tile, folder or Space dot. Items carry `aere.menu.*` identifiers.
    func menu(for target: SidebarMenuTarget) -> NSMenu? {
        if case .extensionAction(let id) = target { return extensionMenu(for: id) }
        return itemMenu(for: target)?.build()
    }

    /// What can be done with it, before it is a menu. nil: nothing.
    func itemMenu(for target: SidebarMenuTarget) -> ItemMenu? {
        switch target {
        case .extensionAction, .moreChats: return nil
        case .project(let id): return projectItemMenu(id)
        case .chat(let key):
            let section = rootView.sidebar.projectSection
            return section.chat(key).map { sidebarChatItemMenu($0, anchor: section.row(for: target)) }
        case .space(let id): return workspace.space(id).flatMap(spaceItemMenu)
        case .item(let id):
            if id == agentChatRowID { return agentChatTabItemMenu() }
            if id == learn.rowID { return learnTabItemMenu() }
            guard let item = workspace.items[id] else { return nil }
            return switch item.kind {
            case .tab: tabItemMenu(item)
            case .easel: easelItemMenu(item)
            case .note: noteItemMenu(item)
            case .folder: folderItemMenu(item)
            }
        }
    }

    /// What the keys and a double-click do on it: the same as its menu. Open presses it, as a click does. Delete is the menu's last entry (for a folder, with
    /// the tabs in it; for a Today tab, which only closes, Close).
    func rowKeys(for target: SidebarMenuTarget) -> ItemRowKeys {
        if target == .moreChats { return ItemRowKeys(open: { [weak self] in self?.showMoreChatsByKey() }) }
        let menu = itemMenu(for: target)
        var delete = menu?.delete.last
        if case .item(let id) = target, workspace.items[id]?.section == .today || id == learn.rowID { delete = delete ?? menu?.close }
        return ItemRowKeys(open: { [weak self] in self?.rootView.sidebar.press(target) }, rename: menu?.rename?.handler,
                           delete: delete?.handler)
    }

    /// The keys go on from the first chat that came, not from below all of them.
    private func showMoreChatsByKey() {
        let sidebar = rootView.sidebar, section = sidebar.projectSection
        sidebar.press(.moreChats)
        if let model = section.model, model.showsAllChats, model.chats.indices.contains(ProjectSectionModel.fewChats) {
            sidebar.keyboard.focus(on: .chat(model.chats[ProjectSectionModel.fewChats].key))
        }
    }

    // MARK: Spaces

    /// Builds the Space dot context menu (strictly 3 items: Edit Space…, Share Space…, and separated Delete Space…
    /// when more than one Space exists). Exposed for unit testing.
    static func buildSpaceItemMenu(visibleSpaceCount: Int, isIncognito: Bool,
                                   onEdit: @escaping () -> Void,
                                   onShare: @escaping () -> Void,
                                   onDelete: @escaping () -> Void) -> ItemMenu? {
        guard !isIncognito else { return nil }
        var menu = ItemMenu()
        menu.own = [
            .action(.init("Edit Space…", "aere.menu.editSpace", onEdit)),
            .action(.init("Share Space…", "aere.menu.shareSpace", onShare)),
        ]
        if visibleSpaceCount > 1 {
            menu.delete = [.init("Delete Space…", "aere.menu.deleteSpace", onDelete)]
        }
        return menu
    }

    private func spaceItemMenu(_ space: Space) -> ItemMenu? {
        let id = space.id
        return Self.buildSpaceItemMenu(
            visibleSpaceCount: workspace.visibleSpaces.count,
            isIncognito: isIncognito,
            onEdit: { [weak self] in self?.showSpaceEditor(editing: id) },
            onShare: { [weak self] in self?.showShareSpace(spaceID: id) },
            onDelete: { [weak self] in self?.confirmDeleteSpace(id) }
        )
    }

    func pinFromMenu(_ id: UUID) {
        noteMove(.pin)
        workspace.pin(id)
    }

    // MARK: Sketchbooks and notes

    /// Pin and archive, or unpin: a note and a Sketchbook have the same ones as a tab (the same ids, so the same tests and
    /// habits work).
    private func placeEntries(for item: SidebarItem, called kind: String) -> [ItemMenu.Entry] {
        let id = item.id
        guard item.section == .today else {
            return [.action(.init("Unpin \(kind)", "aere.menu.unpin") { [weak self] in
                guard let self else { return }
                self.workspace.unpin(id, to: self.currentSpace)
            })]
        }
        var entries: [ItemMenu.Entry] = [.action(.init("Pin \(kind)", "aere.menu.pin") { [weak self] in self?.pinFromMenu(id) })]
        if workspace.store != nil, !isIncognito {
            entries.append(.action(.init("Archive \(kind)", "aere.menu.archive") { [weak self] in self?.closeTab(id: id) }))
        }
        return entries
    }

    private func closeAction(for item: SidebarItem, called kind: String) -> ItemMenu.Action {
        let id = item.id
        return .init(item.section == .today ? "Close \(kind)" : "Unload \(kind)", "aere.menu.close") { [weak self] in
            self?.requestCloseTab(id: id)
        }
    }

    private func easelItemMenu(_ item: SidebarItem) -> ItemMenu {
        let id = item.id
        return ItemMenu(own: placeEntries(for: item, called: "Sketchbook"),
                        rename: .init("Rename Sketchbook…", "aere.menu.renameEasel") { [weak self] in self?.beginRenaming(id) },
                        close: closeAction(for: item, called: "Sketchbook"),
                        delete: [.init("Delete Sketchbook", "aere.menu.deleteEasel") { [weak self] in self?.deleteItem(id) }])
    }

    /// No Rename: a note's name is the first line of its text.
    private func noteItemMenu(_ item: SidebarItem) -> ItemMenu {
        let id = item.id
        return ItemMenu(own: placeEntries(for: item, called: "Note"),
                        close: closeAction(for: item, called: "Note"),
                        delete: [.init("Delete Note", "aere.menu.deleteNote") { [weak self] in self?.deleteItem(id) }])
    }

    // MARK: Folders

    /// (Tidy Tabs) A Today folder has no folders inside and no feed.
    private func folderItemMenu(_ item: SidebarItem) -> ItemMenu {
        let id = item.id
        let isPinned = item.section != .today, isLive = workspace.liveFolders.isLiveFolder(id)
        var menu = ItemMenu()
        if isPinned { menu.own = liveFolderMenuEntries(id) }
        if !isIncognito, !isLive {
            menu.own.append(.action(.init("Share Folder…", "aere.menu.shareFolder") { [weak self] in self?.showShareFolder(folderID: id) }))
        }
        if isPinned, !isLive {
            menu.own.append(.action(.init("New Folder Inside", "aere.menu.newSubfolder") { [weak self] in
                self?.newFolderNamingIt(parentID: id)
            }))
        }
        menu.rename = .init("Rename Folder…", "aere.menu.renameFolder") { [weak self] in self?.beginRenaming(id) }
        if !isLive {
            menu.delete.append(.init("Remove Folder, Keep Tabs", "aere.menu.ungroupFolder") { [weak self] in
                self?.workspace.ungroupFolder(id)
            })
        }
        menu.delete.append(.init("Delete Folder", "aere.menu.deleteFolder") { [weak self] in self?.deleteItem(id) })
        return menu
    }

    // MARK: Tabs

    private func tabItemMenu(_ item: SidebarItem) -> ItemMenu {
        let id = item.id
        var own: [ItemMenu.Entry] = splitEntries(id)
        own += tabSoundAndHomeEntries(for: item)
        own += tidyTitleEntries(for: item)
        own.append(.action(.init("Duplicate Tab", "aere.menu.duplicateTab") { [weak self] in self?.duplicateTab(id: id) }))
        // (Playtest 2026-12-12) The same copy as ⇧⌘C (Edit ▸ Copy URL), for this row's tab.
        own.append(.action(.init("Copy URL", "aere.menu.copyURL") { [weak self] in self?.copyURL(ofItem: id) }))
        own += webAppMenuEntries(for: item)  // (Apps 2026-12-10) web apps
        // (2026-12-09) Clip to Easel moved here (and to the page's menu) from the address pill.
        if !isIncognito, Workspace.origin(of: item.tab?.state.url ?? item.url) != nil {
            own.append(.submenu(title: "Add to Sketchbook", identifier: "aere.menu.addToEasel", addToEaselSubmenu(itemID: id)))
        }
        own += agentLendEntries(for: item)  // (Lend a tab) hand this tab to a running agent, or take it back
        own += tabPlaceEntries(for: item)
        if item.section == .today, workspace.store != nil, !isIncognito {
            own.append(.action(.init("Archive Tab", "aere.menu.archive") { [weak self] in self?.archiveTab(id: id) }))
        }
        var menu = ItemMenu(own: own, rename: .init("Rename Tab…", "aere.menu.renameTab") { [weak self] in self?.beginRenaming(id) },
                            close: closeAction(for: item, called: "Tab"))
        // A Today tab has no Delete: Close takes it away, and ⇧⌘T brings it back.
        if item.section != .today {
            menu.delete = [.init("Delete Tab", "aere.menu.deleteTab") { [weak self] in self?.deleteItem(id) }]
        }
        return menu
    }

    // MARK: Lending a tab to an agent

    /// (Lend a tab) "Let an Agent Use This Tab ▸" (the running agent sessions) on the person's own web tab, or "Take This
    /// Tab Back" on a tab they lent. Nothing in a private window, with Agents off, on a tab an agent opened or on a page
    /// agents may never use (`AgentSessionManager.lendRefusal`).
    private func agentLendEntries(for item: SidebarItem) -> [ItemMenu.Entry] {
        guard !isIncognito, AereSettings.shared.agentsEnabled else { return [] }
        let id = item.id
        let manager = AgentSessionManager.shared
        if let control = item.tab?.state.agentControl {
            guard let session = manager.sessions[control.sessionID], session.isLent(id) else { return [] }
            return [.action(.init("Take This Tab Back", "aere.menu.takeTabBack") { [weak session] in
                _ = session?.takeBack(id)
            })]
        }
        let url: URL? = item.tab.flatMap { $0.state.currentItemURL ?? $0.state.url } ?? item.url
        guard AgentSessionManager.lendRefusal(for: url) == nil else { return [] }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        // (SEC-H2) A lent tab runs on the person's own signed-in data: nothing to choose while that switch is off.
        guard AereSettings.shared.agentsMayUseSignedInSessions else {
            let off = submenu.addAction(AgentSessionManager.lendNeedsSignedInSessions, "aere.menu.lendTab.signedInOff") {}
            off.isEnabled = false
            return [.submenu(title: "Let an Agent Use This Tab", identifier: "aere.menu.lendTab", submenu)]
        }
        let choices = manager.lendChoices()
        if choices.isEmpty {
            let none = submenu.addAction("No agent is running", "aere.menu.lendTab.none") {}
            none.isEnabled = false
        }
        for (index, choice) in choices.enumerated() {
            let session = choice.session
            submenu.addAction(choice.name, "aere.menu.lendTab.\(index + 1)") { [weak self, weak session] in
                guard let self, let session else { return }
                self.lendTab(id, to: session)
            }
        }
        return [.submenu(title: "Let an Agent Use This Tab", identifier: "aere.menu.lendTab", submenu)]
    }

    /// Hands the tab to `session`; a refusal shows as a notice (the tab stays as it was).
    private func lendTab(_ id: UUID, to session: AgentSession) {
        guard let item = workspace.items[id], let tab = workspace.tab(for: item) as? WebKitTab else { return }
        let name = AgentAttentionCaption.singleLine(session.agent.displayName, limit: 40)
        Task { @MainActor [weak self] in
            do {
                try await AgentSessionManager.shared.lend(tab, to: session)
                self?.rootView.pageNotice.show("\(name) can use this tab now. To take it back, right-click the tab.", kind: .info)
            } catch {
                let reason = (error as? AgentError)?.message ?? error.localizedDescription
                self?.rootView.pageNotice.show("Couldn't hand the tab to \(name): \(reason)", kind: .problem)
            }
        }
    }

    private func splitEntries(_ id: UUID) -> [ItemMenu.Entry] {
        if let group = workspace.splitGroup(containing: id), group.spaceID == currentSpaceID {
            var entries: [ItemMenu.Entry] = [.action(.init("Remove from Split View", "aere.menu.removeFromSplit") { [weak self] in
                self?.workspace.removeFromSplit(id)
            })]
            if !isIncognito {
                entries.append(.action(.init("Share Split View…", "aere.menu.shareSplit") { [weak self] in
                    self?.showShareSplit(groupID: group.id)
                }))
            }
            return entries + [.separator]
        }
        guard let selectedItemID, selectedItemID != id, workspace.items[selectedItemID]?.kind == .tab else { return [] }
        let full = (currentSplitGroup?.itemIDs.count ?? 1) >= SplitGroup.maxPanes
        return [.action(.init("Add to Split View", "aere.menu.addToSplit", isEnabled: !full) { [weak self] in _ = self?.addToSplit(id) }),
                .separator]
    }

    /// Pinned, favorite, in a folder, in another Space.
    private func tabPlaceEntries(for item: SidebarItem) -> [ItemMenu.Entry] {
        let id = item.id, section = item.section
        if section == .favorite {
            return [.action(.init("Remove from Favorites", "aere.menu.removeFromFavorites") { [weak self] in
                guard let self else { return }
                self.workspace.removeFromFavorites(id, to: self.currentSpace)
                self.openAgentTabsFolder(ifHolding: id)
            })]
        }
        let isToday = section == .today
        var entries: [ItemMenu.Entry] = []
        if isToday {
            entries.append(.action(.init("Pin Tab", "aere.menu.pin") { [weak self] in self?.pinFromMenu(id) }))
        } else {
            entries.append(.action(.init("Unpin Tab", "aere.menu.unpin") { [weak self] in
                guard let self else { return }
                self.workspace.unpin(id, to: self.currentSpace)
                self.openAgentTabsFolder(ifHolding: id)
            }))
        }
        entries.append(.action(.init("Add to Favorites", "aere.menu.addToFavorites") { [weak self] in
            self?.noteMove(.pin)
            self?.workspace.addToFavorites(id)
        }))
        entries.append(.action(.init("New Folder with Tab", "aere.menu.newFolder") { [weak self] in self?.newFolderNamingIt(containing: id) }))
        if isToday {
            // (Tidy Tabs) Folders in Today: a new one around this tab, and a list to move it between them.
            entries.append(.action(.init("New Folder in Today with Tab", "aere.menu.newTodayFolder") { [weak self] in
                guard let self else { return }
                let folder = self.workspace.newTodayFolder(in: self.currentSpace, containing: id)
                self.beginRenaming(folder.id)
            }))
        }
        let folders = isToday ? workspace.todayFolders(in: currentSpace).filter { $0.id != item.parentID }
            : workspace.pinnedTree(in: currentSpace, visibleOnly: false).map(\.item)
                .filter { $0.kind == .folder && $0.id != item.parentID }
        if !folders.isEmpty || item.parentID != nil {
            let prefix = isToday ? "aere.menu.moveToTodayFolder" : "aere.menu.moveToFolder"
            let move: (UUID?, Int?) -> Void = { [weak self] parentID, index in
                guard let self else { return }
                self.workspace.move(id, to: section, parentID: parentID, index: index, in: self.currentSpace)
            }
            let submenu = NSMenu()
            if item.parentID != nil {
                // A Today tab goes back to the top of Today.
                submenu.addAction("Top Level", "\(prefix).top") { move(nil, isToday ? 0 : nil) }
            }
            for folder in folders {
                submenu.addAction(folder.title, "\(prefix).\(folder.title)") { move(folder.id, nil) }
            }
            entries.append(.submenu(title: "Move to Folder", identifier: prefix, submenu))
        }
        let others = workspace.visibleSpaces.filter { $0.id != currentSpaceID }
        if !others.isEmpty {
            let submenu = NSMenu()
            for space in others {
                submenu.addAction(space.name, "aere.menu.moveToSpace.\(space.name)") { [weak self] in
                    // (2026-12-14, owner's ask) The window follows the tab to its new Space, the tab selected.
                    guard let self else { return }
                    self.workspace.moveToSpace(id, spaceID: space.id)
                    if self.workspace.items[id]?.spaceID == space.id { self.jumpToTab(id: id) }
                }
            }
            entries.append(.submenu(title: "Move to Space", identifier: "aere.menu.moveToSpace", submenu))
        }
        return entries
    }
}
