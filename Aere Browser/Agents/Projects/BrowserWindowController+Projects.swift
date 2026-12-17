//
//  BrowserWindowController+Projects.swift
//  Aere Browser
//
//  (Project Spaces, step 2, 2026-12-13) A window's side of Project Spaces: the Space menu's "Make This a Project…",
//  the project section's buttons (a thread opens in the pane, its tabs select, + starts a thread, "Needs you" lists the
//  inbox), the thread menu, and "@agent" from the Command Bar. (Step 3) "Add a Lead…" and the thread menu's "Hand to".
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// (Tests) The last menu the project section popped up (it isn't shown under tests).
    static var lastProjectMenu: NSMenu?
    /// (Tests) The hand-off sheet's answer: gets the note Aere wrote and returns the note to send (nil = Cancel).
    static var testHandOffAnswer: ((String) -> String?)?
    /// (Tests) The privacy line the last hand-off sheet showed (nil: it didn't).
    static var lastHandOffPrivacyLine: String?

    // MARK: Wiring

    func installProjectSection() {
        let section = rootView.sidebar.projectSection
        section.onOpenThread = { [weak self] key in self?.openProjectThread(key) }
        section.onSelectTab = { [weak self] id in self?.selectTab(id: id) }
        section.onCloseTab = { [weak self] id in self?.requestCloseTab(id: id) }
        section.onNewThread = { [weak self] _ in self?.newProjectThread() }
        section.onInbox = { [weak self] button in
            guard let self, let project = self.openProjectID else { return }
            self.popUpProjectMenu(self.projectInboxMenu(for: project), from: button)
        }
        section.onFolder = { [weak self] in self?.revealProjectFolder() }
        section.threadMenu = { [weak self] key in self?.projectThreadMenu(key) }
        // (Flip side) The switch, the Tabs side's answer card; (Front door) the first-run card's agents.
        section.onPickSide = { [weak self] side in self?.setProjectSide(side) }
        section.onAnswer = { [weak self] key in
            guard let self else { return }
            self.setProjectSide(.agents)
            self.openProjectThread(key)
        }
        section.onStartAgent = { [weak self] kind in self?.startAgentThread(kind, task: "") }
        section.onSetUpAgent = { AgentPaneController.openAgentSettings() }
        // (Agents redesign PR 3) The Agents side's lists.
        section.onNewChat = { [weak self] in self?.newPlainChat() }
        section.onNewProject = { [weak self] in self?.newProject() }
        // (2026-12-16) A project's row always opens its page (its one coordinator chat), like a project in Claude:
        // pressing it again no longer drops back to the last plain chat ("New chat" and Chats are for those).
        section.onOpenProject = { [weak self] id in self?.openProjectPage(id) }
        section.projectMenu = { [weak self] id in self?.projectMenu(id) }
        section.onProjectMore = { [weak self] id, button in
            guard let self, let menu = self.projectMenu(id) else { return }
            self.popUpProjectMenu(menu, from: button)
        }
        section.onOpenChat = { [weak self] row in self?.openSidebarChat(row) }
        section.chatMenu = { [weak self] row, view in self?.sidebarChatMenu(row, anchor: view) }
        section.onArchived = { [weak self] button in
            guard let self else { return }
            self.popUpProjectMenu(self.archivedProjectsMenu(), from: button)
        }
        commandBar.agentThreadsInProjectProvider = { [weak self] in self?.openProjectID != nil }
        projectObserver = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil,
                                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow, !self.isIncognito else { return }
                // (2026-12-16) The projects were read: a window that opened on a project's Agents side shows its page.
                if !self.showedFirstProjectPage, AereProjects.isLoaded {
                    self.showedFirstProjectPage = true
                    self.showProjectPageSoon()
                }
                // (Review) Another window flipped this Space to Tabs: the chat filling this one goes too.
                if self.hasAgentPaneController, self.agentPaneController.isDesk, !self.showsProjectDesk {
                    self.agentPaneController.leaveDesk()
                }
                self.reloadSidebar()
                self.refreshProjectDesk()
                // (Front door) The first-run card lists the agents set up here: look once if nobody has yet.
                let checked = ProjectSpaces.availableKindsCheckedAt.map { Date().timeIntervalSince($0) < 60 } ?? false
                if !checked, self.openProjectID != nil, self.rootView.sidebar.projectSection.model?.threads.isEmpty ?? false {
                    self.lookForAvailableAgents()
                }
                // A chat box on screen follows a project opened, changed or archived here.
                if self.hasAgentPaneController {
                    self.agentPaneController.projectContextChanged()
                    self.agentPaneController.followCoordinatorElsewhere()
                }
            }
        }
    }

    /// (2026-12-16) A window opened once the projects are known: no change tells it to look.
    func showFirstProjectPageIfKnown() {
        guard !showedFirstProjectPage, AereProjects.isLoaded else { return }
        showedFirstProjectPage = true
        showProjectPageSoon()
    }

    func popUpProjectMenu(_ menu: NSMenu, from view: NSView) {
        Self.lastProjectMenu = menu
        guard !isTesting else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: Making a project (PR 3)

    /// (Tests) What the New project sheet answers (it isn't shown): gets the folders it was opened with.
    static var testNewProjectAnswer: (([URL]) -> ProjectSheetResult?)?
    /// (Tests) The sheet the last "New project" / "Rename and change icon…" opened (shown or not).
    static var lastProjectSheet: ProjectSheetController?

    /// "New project" (the + by Projects, the Command Bar, the + menu, File ▸ New Project…, folders dropped on the
    /// sidebar): the New project sheet; the project made opens. `then` gets it once it is open.
    func newProject(folders: [URL] = [], then: ((UUID) -> Void)? = nil) {
        guard !isIncognito else {
            rootView.pageNotice.show("Projects aren't available in private windows.", kind: .problem)
            return
        }
        guard AereSettings.shared.agentsEnabled else {
            rootView.pageNotice.show("Agents are switched off. Turn them on in Settings ▸ AI Agents.", kind: .problem)
            return
        }
        let sheet = ProjectSheetController(mode: .new, folders: folders.map(\.standardizedFileURL),
                                           coordinator: AgentPaneLastAgent.load())
        Self.lastProjectSheet = sheet
        let finish: (ProjectSheetResult?) -> Void = { [weak self] result in
            guard let self, let result else { return }
            let project = self.createProject(result)
            then?(project.id)
        }
        if let answer = Self.testNewProjectAnswer {
            finish(answer(folders))
            return
        }
        guard !isTesting, let window else { return }
        sheet.begin(in: window, done: finish)
    }

    /// Makes the project of `result` in this profile and opens its page.
    @discardableResult
    func createProject(_ result: ProjectSheetResult) -> AereProject {
        let project = AereProjects.create(name: result.name, icon: result.icon, folders: result.folders,
                                          coordinator: result.coordinator, profileID: currentSpace.profileID)
        openProjectPage(project.id)
        rootView.pageNotice.show("\(project.name) is ready. Start a thread to put an agent to work.", kind: .saved)
        if ProjectSpaces.availableKinds == nil { lookForAvailableAgents() }
        Task { for folder in project.folders { _ = await ProjectSpaces.kind(of: folder.url) } }
        return project
    }

    /// A folder dropped on the sidebar: the New project sheet with it (a folder that already has its project opens
    /// that project instead).
    func dropProjectFolder(_ folder: URL, on spaceID: UUID?) -> Bool {
        guard !isIncognito, AereSettings.shared.agentsEnabled else { return false }
        if let spaceID, spaceID != currentSpaceID { switchToSpace(spaceID, animated: true) }
        if let existing = AereProjects.project(with: folder, profileID: currentSpace.profileID) {
            openProjectPage(existing.id)
            rootView.pageNotice.show("\(existing.name) already works in \(ProjectSpaces.name(of: folder)).", kind: .saved)
            return true
        }
        newProject(folders: [folder])
        return true
    }

    /// The open project's folder in Finder (several folders, or none: Folders…).
    func revealProjectFolder() {
        guard let project = openProject else { return }
        guard let folder = project.singleFolder, AgentWorkplaceMemory.isFolder(folder.path) else {
            editProject(project.id, focus: .folders)
            return
        }
        if AgentPaneController.testRevealsInFinder, !isTesting { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
    }

    // MARK: The project menu (PR 3; Agent experience PR A)

    /// The project menu (▾ in the page header, ··· on the sidebar row, a right-click on it): Rename…, Change icon…,
    /// Folders…, Mute notifications, Archive. (PR A) Changing the coordinator's agent is its composer chip; what threads
    /// may do without asking is in the Context tab.
    func projectMenu(_ id: UUID) -> NSMenu? {
        guard let project = AereProjects.project(id) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Rename…", "aere.menu.project.rename") { [weak self] in self?.renameProjectInPlace(id) }
        menu.addAction("Change Icon…", "aere.menu.project.icon") { [weak self] in self?.changeProjectIcon(id) }
        menu.addAction("Folders…", "aere.menu.project.folders") { [weak self] in self?.showProjectFolders(id) }
        let muted = ProjectSpaces.isMuted(id)
        let mute = menu.addAction("Mute Notifications", "aere.menu.muteProject") { ProjectSpaces.setMuted(id, !muted) }
        mute.state = muted ? .on : .off
        menu.addItem(.separator())
        if project.isArchived {
            menu.addAction("Unarchive", "aere.menu.project.unarchive") { [weak self] in
                AereProjects.edit(id) { $0.isArchived = false }
                self?.refreshProjectDesk()
            }
        } else {
            menu.addAction("Archive", "aere.menu.project.archive") { [weak self] in self?.archiveProject(id) }
        }
        // (Agent experience PR B) Its sheet lists what goes; then 8 s to undo.
        menu.addAction("Delete Project…", "aere.menu.project.delete") { [weak self] in self?.deleteProject(id) }
        Self.lastProjectMenu = menu
        return menu
    }

    /// "Folders…": the project's page with its Context tab.
    func showProjectFolders(_ id: UUID) {
        if openProjectID != id || !showsProjectPage { openProjectPage(id) }
        showProjectContext()
    }

    /// "Change Icon…": the icon popover (as in New project), under the page header's stamp or the sidebar row.
    func changeProjectIcon(_ id: UUID) {
        guard let project = AereProjects.project(id) else { return }
        if openProjectID != id || !showsProjectPage { openProjectPage(id) }
        let picker = ProjectIconPicker(icon: project.icon)
        picker.onChange = { icon in AereProjects.edit(id) { $0.icon = icon } }
        Self.lastIconPicker = picker
        guard !isTesting, let desk = projectDeskStorage, showsProjectPage else { return }
        desk.layoutSubtreeIfNeeded()
        picker.show(relativeTo: desk.header.stamp)
    }

    /// (Tests) The icon picker "Change Icon…" opened last (shown or not).
    static var lastIconPicker: ProjectIconPicker?

    /// Edits a project in the project sheet ("Rename and change icon…", "Folders…").
    func editProject(_ id: UUID, focus: ProjectSheetController.Focus) {
        guard let project = AereProjects.project(id) else { return }
        let sheet = ProjectSheetController(mode: .edit(project), focus: focus)
        Self.lastProjectSheet = sheet
        let finish: (ProjectSheetResult?) -> Void = { result in
            guard let result else { return }
            // (Review L4) Only what was changed in the sheet is written: a change made elsewhere meanwhile (a folder
            // added in Context, the coordinator's agent picked in the chat) isn't reverted. The sheet no longer
            // edits the coordinator.
            AereProjects.edit(id) { now in
                if result.name != project.name { now.name = result.name }
                if result.icon != project.icon { now.icon = result.icon }
                if result.folders != project.folders { now.folders = result.folders }
            }
        }
        if let answer = Self.testNewProjectAnswer {
            finish(answer(project.folders.map(\.url)))
            return
        }
        guard !isTesting, let window else { return }
        sheet.begin(in: window, done: finish)
    }

    /// Archives a project: it leaves the list (its threads keep working until they end); "Archived" or the page's
    /// Unarchive brings it back.
    func archiveProject(_ id: UUID) {
        guard let project = AereProjects.project(id) else { return }
        AereProjects.edit(id) { $0.isArchived = true }
        // (Agent experience PR A) The page on screen here stays, readable, with "Archived · Unarchive"; other Spaces
        // showing it go back to their plain chats.
        let here = showsProjectPage && openProjectID == id
        for space in workspace.spaces where AereProjects.openProject(in: space.id) == id && !(here && space.id == currentSpace.id) {
            AereProjects.setOpenProject(nil, in: space.id)
        }
        if hasAgentPaneController { agentPaneController.projectContextChanged() }
        refreshProjectDesk()
        rootView.pageNotice.show("\(project.name) is archived. Find it under Archived at the end of Projects.", kind: .saved)
    }

    func archivedProjectsMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for project in AereProjects.list(profileID: currentSpace.profileID, archived: true) {
            menu.addAction("Bring back \(project.name)", "aere.menu.project.unarchive.\(project.id.uuidString)") { [weak self] in
                AereProjects.edit(project.id) { $0.isArchived = false }
                self?.openProjectPage(project.id)
            }
            // (Agent experience PR B) The same sheet, from the archived list.
            menu.addAction("Delete \(project.name)…", "aere.menu.project.delete.\(project.id.uuidString)") { [weak self] in
                self?.deleteProject(project.id)
            }
        }
        Self.lastProjectMenu = menu
        return menu
    }

    // MARK: Chats outside projects (PR 3)

    /// "+ New chat": a chat that belongs to no project.
    func newPlainChat() {
        guard projectSide != nil else {
            agentPaneController.openForNewChat(animated: true)
            return
        }
        openProjectPage(nil)
    }

    /// A row of the Agents side's "Chats": an open chat shows; a recent one reopens.
    func openSidebarChat(_ row: ProjectSectionModel.ChatRow) {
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

    /// (2026-12-16) A Chats row's right-click menu: open it, close it (it leaves the list; nothing is deleted), or delete it
    /// (from Aere, and from the agent's own history where the agent can).
    func sidebarChatMenu(_ row: ProjectSectionModel.ChatRow, anchor: NSView?) -> NSMenu {
        let menu = ItemMenu(
            open: [.init("Open Chat", "aere.menu.chat.open") { [weak self] in self?.openSidebarChat(row) }],
            close: .init("Close Chat", "aere.menu.chat.close") { [weak self] in self?.closeSidebarChat(row) },
            delete: [.init("Delete Chat…", "aere.menu.chat.delete") { [weak self, weak anchor] in
                self?.deleteSidebarChat(row, anchor: anchor)
            }]
        ).build() ?? NSMenu()
        Self.lastProjectMenu = menu
        return menu
    }

    /// (Managing things) The right-click menu of the chat opened as a tab. Close is its ×: the chat goes on and opens where it
    /// was next time. Delete is only there for a plain chat that was talked in: a project's threads are deleted on its page.
    func agentChatTabItemMenu() -> ItemMenu? {
        guard agentChatTabOpen, hasAgentPaneController else { return nil }
        let id = agentChatRowID
        var menu = ItemMenu(open: [.init("Open Chat", "aere.menu.chat.open") { [weak self] in self?.selectTab(id: id) }],
                            close: .init("Close Chat", "aere.menu.chat.close") { [weak self] in self?.closeTab(id: id) })
        if let chat = agentPaneController.chat, chat.projectSpaceID == nil, !chat.isNewChat, !chat.isDisposableWhenEmpty {
            let row = ProjectSectionModel.ChatRow(id: .open(ObjectIdentifier(chat)), kind: chat.choice.kind, title: ProjectSpaces.title(of: chat),
                                                  at: chat.lastTurnEndedAt ?? Date(), needsYou: false, isSelected: true)
            menu.delete = [.init("Delete Chat…", "aere.menu.chat.delete") { [weak self] in
                guard let self else { return }
                self.deleteSidebarChat(row, anchor: self.rootView.sidebar.row(for: id))
            }]
        }
        return menu
    }

    /// "Close Chat" on a row: an open chat ends; either way it leaves the list (Recent, History and ⇧⌘T still have it).
    func closeSidebarChat(_ row: ProjectSectionModel.ChatRow) {
        switch row.id {
        case .open(let key):
            guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat) else { return }
            AgentChatRemoval.close(chat, in: owner, from: self)
        case .recent(let saved):
            AgentPaneClosedChats.add(saved.sessionID)
            noteClosedAgentChat(saved)
            ProjectSpaces.changed()
        }
    }

    /// (Tests) Answers the delete confirm instead of showing it; the confirm shown last.
    static var testChatDeleteAnswer: Bool?
    static var lastChatDeleteConfirm: ProjectThreadDeleteConfirm?

    /// "Delete Chat…": the in-place confirm on the row, then the row goes with 8 s to undo; then Aere forgets the chat and
    /// its agent deletes it from its own history (AgentChatRemoval).
    func deleteSidebarChat(_ row: ProjectSectionModel.ChatRow, anchor: NSView?) {
        var open: AgentPaneChat?
        let sessionID: String?
        let profile: UUID?
        switch row.id {
        case .open(let key):
            guard let chat = ProjectSpaces.chat(key) else { return }
            open = chat
            sessionID = chat.agentSessionID
            profile = chat.profileID ?? currentSpace.profileID
        case .recent(let saved):
            sessionID = saved.sessionID
            profile = saved.profileID
        }
        let kind = row.kind, title = row.title
        let confirm = ProjectThreadDeleteConfirm(question: AgentChatRemoval.question(title: title, kind: kind),
                                                 identifier: "aere.chatDelete")
        Self.lastChatDeleteConfirm = confirm
        let go = { [weak self, weak open] in
            guard let self else { return }
            // (Review) A chat the agent can't reopen (no saved record) can't come back: no Undo is offered for it, and it
            // goes at once.
            let undoable = AgentChatRemoval.canBringBack(sessionID: sessionID, kind: kind)
            guard let key = AgentChatRemoval.begin(kind: kind, sessionID: sessionID, title: title, profileID: profile,
                                                   open: open, in: self) else { return }
            let shown = AgentAttentionCaption.singleLine(title, limit: 48)
            let message = shown.isEmpty ? "Deleted the chat" : "Deleted “\(shown)”"
            guard undoable else {
                AgentChatRemoval.finish(key, askAgent: true)
                self.rootView.pageNotice.show(message, kind: .saved)
                return
            }
            self.showDeletedToast(message, copies: []) { AgentChatRemoval.undo(key) }
        }
        if let answer = Self.testChatDeleteAnswer {
            if answer { go() }
            return
        }
        confirm.onDelete = go
        // (Review) The row may have been made again while the menu was up: the Chats section stands in.
        let section = rootView.sidebar.projectSection
        guard !isTesting, let place = anchor?.window != nil ? anchor : (section.window != nil ? section : nil) else { return }
        confirm.show(relativeTo: place)
    }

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
        // Deleted since, or already open again: dropped. Another profile's chats stay for its own Spaces.
        closedAgentChats.removeAll { saved in
            AgentChatRemoval.wasDeleted(saved.sessionID)
                || ProjectSpaces.allChats.contains { $0.agentSessionID == saved.sessionID && $0.phase != .closed }
        }
        if let index = closedAgentChats.lastIndex(where: { $0.profileID == profile }) {
            let saved = closedAgentChats.remove(at: index)
            AgentPaneClosedChats.remove(saved.sessionID)
            openSidebarChat(.init(id: .recent(saved), kind: saved.kind, title: recentTitleForReopen(saved), at: saved.savedAt ?? Date(),
                                  needsYou: false, isSelected: false))
            return true
        }
        return false
    }

    private func recentTitleForReopen(_ saved: AgentPaneLastChat) -> String {
        saved.title.map { AgentAttentionCaption.singleLine($0, limit: 80) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? AereAgent(kind: saved.kind).displayName
    }

    // MARK: Threads

    /// Shows a thread (or the Lead) in the pane of the window that holds it. (Flip side) On the project's Agents side
    /// its chat fills the window, with the pages its agent opened beside it.
    func openProjectThread(_ key: ObjectIdentifier) {
        guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat) else { return }
        if let space = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: space, of: key) }
        if let other = owner.browser, other !== self, !isTesting {
            other.window?.makeKeyAndOrderFront(nil)
        }
        // (PR 3) The Agents side of the window that holds it opens the thread's project (or no project) under it.
        if let browser = owner.browser, browser.projectSide == .agents {
            AereProjects.setOpenProject(chat.projectSpaceID, in: browser.currentSpace.id)
            owner.openAsDesk()
        }
        owner.show(chat)
    }

    /// + in the project's header: the pane's agent picker, for a new thread of this project. (Flip side) From the Tabs
    /// side it flips to Agents, where threads live.
    func newProjectThread() {
        guard openProjectID != nil, projectSide != nil else { return openProjectPage(openProjectID) }
        if projectSide == .tabs { ProjectSides.set(.agents, for: currentSpace.id) }
        // (PR 4) The page is the coordinator chat: + asks for a thread's own box instead.
        let pane = agentPaneController
        pane.openAsDesk()
        pane.threadBoxRequested = true
        pane.openForNewChat(animated: false)
        pane.focusComposer()
        reloadSidebar()
        refreshSelection()
    }

    /// (Front door) Asks which agents are set up (the first-run card lists them), then redraws.
    func lookForAvailableAgents() {
        ProjectSpaces.availableKindsCheckedAt = Date()  // one look at a time
        Task { @MainActor in
            _ = await ProjectSpaces.availableChoice(AgentThreadCommand.aliases.first?.kind ?? .claude)
            ProjectSpaces.changed()
        }
    }

    /// A thread's right-click menu.
    func projectThreadMenu(_ key: ObjectIdentifier) -> NSMenu? {
        guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction(chat.isCoordinator ? "Open the Coordinator" : "Open Thread", "aere.menu.openThread") { [weak self] in
            self?.openProjectThread(key)
        }
        if let folder = chat.workplace.workingFolder {
            menu.addAction("Show Its Folder in Finder", "aere.menu.threadFolder") {
                if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
        }
        if !chat.isCoordinator {
            let handTo = NSMenu()
            handTo.autoenablesItems = false
            // (Play-test, beta 25) Only agents that are set up: what was last seen at once, then checked again while the
            // menu is open (the list changes in place).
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
            fill(ProjectSpaces.availableKinds)
            menu.addSubmenu("Hand to", "aere.menu.handTo", handTo)
            let seen = ProjectSpaces.availableKinds
            Task { @MainActor in
                _ = await ProjectSpaces.availableChoice(AgentThreadCommand.aliases.first?.kind ?? .claude)
                if let now = ProjectSpaces.availableKinds, now != seen { fill(now) }
            }
        }
        menu.addItem(.separator())
        menu.addAction(chat.isCoordinator ? "End the Coordinator Chat" : "End Thread", "aere.menu.endThread") { [weak owner, weak chat] in
            guard let owner, let chat else { return }
            owner.closeChat(chat, ask: true)
        }
        Self.lastProjectMenu = menu
        return menu
    }

    // MARK: Inbox

    /// "Needs you": every thread waiting on the person, failed, finished but not looked at, and reports, newest first;
    /// then muting.
    func projectInboxMenu(for spaceID: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let items = ProjectSpaces.inbox(in: spaceID)
        let heading = NSMenuItem(title: items.isEmpty ? "Nothing needs you right now." : "What needs you", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        heading.identifier = NSUserInterfaceItemIdentifier("aere.menu.inbox.heading")
        menu.addItem(heading)
        for (index, item) in items.enumerated() {
            let word: String = switch item.kind {
            case .needsYou: "Needs you"
            case .review: "Ready to review"
            case .failed: "Stopped"
            case .report: "Report"
            }
            // The row's status line starts with the same word ("Needs you · ls -la"): say it once.
            var detail = AgentAttentionCaption.singleLine(item.line, limit: 60)
            if detail.hasPrefix("\(word) · ") { detail.removeFirst(word.count + 3) }
            let line = item.kind == .review || detail.isEmpty || detail == word ? item.title : "\(item.title) · \(detail)"
            menu.addAction("\(word): \(line)", "aere.menu.inbox.\(index)") { [weak self] in
                guard let self else { return }
                if let report = item.reportID { ProjectSpaces.markReportsRead(in: spaceID, report: report) }
                if let key = item.chat, ProjectSpaces.chat(key) != nil { self.openProjectThread(key) }
            }
        }
        menu.addItem(.separator())
        let muted = ProjectSpaces.isMuted(spaceID)
        menu.addAction(muted ? "Unmute this project" : "Mute this project (no notifications)", "aere.menu.muteProject") {
            ProjectSpaces.setMuted(spaceID, !muted)
        }
        return menu
    }

    // MARK: "@agent" from the Command Bar

    /// Starts a thread (in a project Space) or a chat with `kind`; `task` is its first message (empty: the composer waits).
    func startAgentThread(_ kind: AgentPaneAgentKind, task: String) {
        guard !isIncognito else {
            rootView.pageNotice.show("Agents aren't available in private windows.", kind: .problem)
            return
        }
        guard AereSettings.shared.agentsEnabled else {
            rootView.pageNotice.show("Agents are switched off. Turn them on in Settings ▸ AI Agents.", kind: .problem)
            return
        }
        let pane = agentPaneController
        let project = openProject
        let space = currentSpace
        // (Agents redesign PR 2) The pane opens for this thread: no new chat box of its own meanwhile.
        pane.holdNewChatBox()
        Task { [weak self] in
            defer { pane.releaseNewChatBox() }
            let found = await ProjectSpaces.availableChoice(kind)
            guard let self else { return }
            guard let choice = found else {
                let name = AgentThreadCommand.aliases.first { $0.kind == kind }?.name ?? "That agent"
                // (Agents redesign PR 2) Setting agents up happens in Settings ▸ AI Agents, never in the pane.
                self.rootView.pageNotice.show("\(name) isn't ready yet. Add it in Settings ▸ AI Agents.", kind: .problem)
                return
            }
            let first: (text: String, from: String?)? = task.isEmpty ? nil : (task, nil)
            if let project, let current = AereProjects.project(project.id), !current.isArchived {
                // (Flip side) A thread lives on the Agents side: there its chat fills the window.
                // (Review) Only while that project is still on screen (the person may have moved on during the wait).
                if self.currentSpace.id == space.id, self.openProjectID == project.id {
                    if self.projectSide == .tabs { self.setProjectSide(.agents) }
                    self.openAgentPaneForProject()
                }
                let (place, notice) = await ProjectSpaces.workplaceSaying(for: current)
                // (2026-12-16, review) Out of sight if the person moved on: it never opens its project in another Space.
                let isStillHere = self.currentSpace.id == space.id && self.openProjectID == project.id
                if isStillHere { pane.replaceEmptyNewChat() }
                if pane.startChat(choice, workplace: place, project: AgentProjectStart(spaceID: project.id, firstMessage: first),
                                  shows: isStillHere) != nil,
                   let notice {
                    self.rootView.pageNotice.show(notice, kind: .info)
                }
            } else {
                if !pane.isOpen { pane.open(animated: true) }
                // (Review) The picker's folder, once it knows whether it's a git project (else an own copy could
                // start right in the folder).
                pane.leaveProjectFolderOutsideProjects()
                for _ in 0..<100 where pane.workplacePickerIsChecking { try? await Task.sleep(for: .milliseconds(100)) }
                pane.replaceEmptyNewChat()
                // (2026-12-16) The message goes in with the start (before the chat shows), so it never shows as an empty box.
                pane.startChat(choice, workplace: pane.workplacePickerIsChecking ? .none : pane.nextWorkplace,
                               firstMessage: first)
            }
        }
    }

    // MARK: Hand to (step 3)

    /// The note a hand-off starts with: what the thread was asked, where it works and where it got to.
    static func handOffNote(for chat: AgentPaneChat) -> String {
        var parts = ["Picking up from \"\(ProjectSpaces.title(of: chat))\" (\(chat.choice.displayName))."]
        if let folder = chat.workplace.workingFolder {
            parts.append("Work in \(folder.path)" + (chat.workplace.branch.map { " (branch \($0))" } ?? "") + ".")
        }
        func clip(_ text: String, _ limit: Int) -> String {
            text.count > limit ? String(text.prefix(limit)) + "…" : text
        }
        if let asked = chat.entries.lazy.compactMap({ entry -> String? in
            if case .user(let text, _) = entry.kind { return text } else { return nil }
        }).first {
            parts.append("What it was asked:\n" + clip(asked, 800))
        }
        if let answer = chat.entries.reversed().lazy.compactMap({ entry -> String? in
            if case .agent(let text) = entry.kind, !text.isEmpty { return text } else { return nil }
        }).first {
            parts.append("Where it got to:\n" + clip(answer, 1_500))
        }
        parts.append("Please carry on from here.")
        return parts.joined(separator: "\n\n")
    }

    /// "Hand to ▸ <agent>": starts `kind` on the thread's work, in the same folder (or copy), with an editable note as
    /// its first message. The first hand-off in a project says once that the note goes to that agent's provider.
    func handOff(_ chat: AgentPaneChat, to kind: AgentPaneAgentKind) {
        guard !isIncognito, AereSettings.shared.agentsEnabled else { return }
        guard let spaceID = chat.projectSpaceID, ProjectSpaces.controller(of: chat) != nil else { return }
        let title = ProjectSpaces.title(of: chat)
        let source = chat.workplace
        Task { [weak self] in
            guard let self else { return }
            guard let choice = await ProjectSpaces.availableChoice(kind) else {
                let name = AgentThreadCommand.aliases.first { $0.kind == kind }?.name ?? "That agent"
                self.rootView.pageNotice.show("\(name) isn't ready yet. Add it in Settings ▸ AI Agents.", kind: .problem)
                return
            }
            let privacy = ProjectSpaces.hasToldAboutHandOff(spaceID) ? nil
                : "The note goes to \(choice.displayName), and so to its provider, like anything you send it."
            Self.lastHandOffPrivacyLine = privacy
            guard let note = await self.askForHandOffNote(Self.handOffNote(for: chat), to: choice, privacy: privacy) else { return }
            ProjectSpaces.noteToldAboutHandOff(spaceID)
            var place: AgentChatWorkplace
            var notice: String?
            // (Review) A thread that ended meanwhile may be having its copy (or, nightly review B2, its workbench)
            // removed: start from the project instead.
            let sourceLives = ProjectSpaces.controller(of: chat) != nil
            let sourceIsCopy = source.mode == .ownCopy || source.mode == .workbench
            if let folder = source.workingFolder, AgentWorkplaceMemory.isFolder(folder.path), sourceLives || !sourceIsCopy {
                place = .sameFolder(folder)
            } else if let project = AereProjects.project(spaceID) {
                let found = await ProjectSpaces.workplaceSaying(for: project)
                place = found.place
                notice = found.notice
            } else {
                place = .none
            }
            if source.mode == .ownCopy, place.mode == .sameFolder { place.branch = source.branch }
            // (PR 3) A workbench is shared as it is (the last chat in it to end cleans it up).
            if source.mode == .workbench, source.workbench != nil, sourceLives { place = source }
            let start = AgentProjectStart(spaceID: spaceID, firstMessage: (note, "\(title) (hand-off)"))
            // (Nightly review) Resolved after the note sheet: the source's window may have closed meanwhile, and a chat
            // must never start in a pane that's gone. This window's pane takes it then.
            guard !self.isClosingWindow else { return }
            let owner = ProjectSpaces.controller(of: chat).flatMap { $0.browser.map { !$0.isClosingWindow } == true ? $0 : nil }
                ?? self.agentPaneController
            if owner.startChat(choice, workplace: place, project: start, shows: true) != nil, let notice {
                owner.browser?.rootView.pageNotice.show(notice, kind: .info)  // in the window the thread starts in
            }
        }
    }

    /// The editable note sheet of Hand to, and (PR 2 review) of the agent chip's "Switch agent" (`switching`).
    func askForHandOffNote(_ note: String, to choice: AgentPaneAgentChoice, privacy: String?, switching: Bool = false) async -> String? {
        if let answer = Self.testHandOffAnswer { return answer(note) }
        if isTesting { return note }
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = switching ? "Continue in a new chat with \(choice.displayName)" : "Hand to \(choice.displayName)"
        var info = switching
            ? "\(choice.displayName) starts a new chat with this short summary as its first message, in the same folder. Edit it as you like. This chat stays."
            : "\(choice.displayName) starts with this note as its first message, in the same folder. Edit it as you like."
        if let privacy { info += "\n\n" + privacy }
        alert.informativeText = info
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 200))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.isRichText = false
        text.font = AereTheme.nsBodyFont(size: 12)
        text.string = note
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityIdentifier("aere.handOff.note")
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: switching ? "Start New Chat" : "Hand Off")
        alert.addButton(withTitle: "Cancel")
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        guard response == .alertFirstButtonReturn else { return nil }
        let edited = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return edited.isEmpty ? nil : edited
    }
}
