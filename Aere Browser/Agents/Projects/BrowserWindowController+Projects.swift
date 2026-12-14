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
        section.offersLead = true
        section.onAddLead = { [weak self] button in self?.showLeadMenu(from: button) }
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
        section.onOpenProject = { [weak self] id in
            guard let self else { return }
            // The open project's row again: back to the plain chats.
            self.openProjectPage(self.openProjectID == id && self.showsProjectDesk ? nil : id)
        }
        section.projectMenu = { [weak self] id in self?.projectMenu(id) }
        section.onProjectMore = { [weak self] id, button in
            guard let self, let menu = self.projectMenu(id) else { return }
            self.popUpProjectMenu(menu, from: button)
        }
        section.onOpenChat = { [weak self] row in self?.openSidebarChat(row) }
        section.onArchived = { [weak self] button in
            guard let self else { return }
            self.popUpProjectMenu(self.archivedProjectsMenu(), from: button)
        }
        commandBar.agentThreadsInProjectProvider = { [weak self] in self?.openProjectID != nil }
        projectObserver = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil,
                                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow, !self.isIncognito else { return }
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
                if self.hasAgentPaneController { self.agentPaneController.projectContextChanged() }
            }
        }
    }

    private func popUpProjectMenu(_ menu: NSMenu, from view: NSView) {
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

    // MARK: The project's ··· menu (PR 3)

    func projectMenu(_ id: UUID) -> NSMenu? {
        guard let project = AereProjects.project(id) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addAction("Rename and change icon…", "aere.menu.project.rename") { [weak self] in self?.editProject(id, focus: .name) }
        menu.addAction("Folders…", "aere.menu.project.folders") { [weak self] in self?.editProject(id, focus: .folders) }
        let agents = NSMenu()
        agents.autoenablesItems = false
        let fill: (Set<AgentPaneAgentKind>?) -> Void = { [weak agents] kinds in
            guard let agents else { return }
            agents.removeAllItems()
            for agent in AgentThreadCommand.aliases where kinds?.contains(agent.kind) ?? true {
                let item = agents.addAction(agent.name, "aere.menu.project.coordinator.\(agent.kind.rawValue)") {
                    AereProjects.edit(id) { $0.coordinator = agent.kind }
                }
                item.state = AereProjects.project(id)?.coordinator == agent.kind ? .on : .off
            }
            if agents.items.isEmpty {
                let none = NSMenuItem(title: "No agent is ready yet. Add one in Settings ▸ AI Agents.", action: nil, keyEquivalent: "")
                none.isEnabled = false
                agents.addItem(none)
            }
        }
        fill(ProjectSpaces.availableKinds)
        menu.addSubmenu("Change coordinator agent…", "aere.menu.project.coordinator", agents)
        let seen = ProjectSpaces.availableKinds
        Task { @MainActor in
            _ = await ProjectSpaces.availableChoice(AgentThreadCommand.aliases.first?.kind ?? .claude)
            if let now = ProjectSpaces.availableKinds, now != seen { fill(now) }
        }
        let finished = menu.addAction("Show threads that finished", "aere.menu.project.showFinished") {
            AereProjects.edit(id) { $0.showsFinished.toggle() }
        }
        finished.state = project.showsFinished ? .on : .off
        let muted = ProjectSpaces.isMuted(id)
        menu.addAction(muted ? "Unmute this project" : "Mute this project (no notifications)", "aere.menu.muteProject") {
            ProjectSpaces.setMuted(id, !muted)
        }
        menu.addItem(.separator())
        menu.addAction("Archive project", "aere.menu.project.archive") { [weak self] in self?.archiveProject(id) }
        Self.lastProjectMenu = menu
        return menu
    }

    /// Edits a project in the project sheet ("Rename and change icon…", "Folders…").
    func editProject(_ id: UUID, focus: ProjectSheetController.Focus) {
        guard let project = AereProjects.project(id) else { return }
        let sheet = ProjectSheetController(mode: .edit(project), focus: focus)
        Self.lastProjectSheet = sheet
        let finish: (ProjectSheetResult?) -> Void = { result in
            guard let result else { return }
            AereProjects.edit(id) { project in
                project.name = result.name
                project.icon = result.icon
                project.folders = result.folders
                project.coordinator = result.coordinator
            }
        }
        if let answer = Self.testNewProjectAnswer {
            finish(answer(project.folders.map(\.url)))
            return
        }
        guard !isTesting, let window else { return }
        sheet.begin(in: window, done: finish)
    }

    /// Archives a project: it leaves the list (its threads keep working until they end); "Archived" brings it back.
    func archiveProject(_ id: UUID) {
        guard let project = AereProjects.project(id) else { return }
        AereProjects.edit(id) { $0.isArchived = true }
        for space in workspace.spaces where AereProjects.openProject(in: space.id) == id {
            AereProjects.setOpenProject(nil, in: space.id)
        }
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
        openProjectPage(openProjectID)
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
        menu.addAction(chat.isLead ? "Open the Lead" : "Open Thread", "aere.menu.openThread") { [weak self] in
            self?.openProjectThread(key)
        }
        if let folder = chat.workplace.workingFolder {
            menu.addAction("Show Its Folder in Finder", "aere.menu.threadFolder") {
                if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
        }
        if !chat.isLead {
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
        menu.addAction(chat.isLead ? "End the Lead" : "End Thread", "aere.menu.endThread") { [weak owner, weak chat] in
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
                pane.replaceEmptyNewChat()
                if pane.startChat(choice, workplace: place, project: AgentProjectStart(spaceID: project.id, firstMessage: first)) != nil,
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
                let chat = pane.startChat(choice, workplace: pane.workplacePickerIsChecking ? .none : pane.nextWorkplace)
                if let first { chat?.deliver(first.text, from: nil) }
            }
        }
    }

    // MARK: The Lead (step 3)

    /// "Add a Lead…": the agents set up on this Mac.
    func showLeadMenu(from view: NSView) {
        guard let project = openProject, ProjectSpaces.lead(in: project.id) == nil else { return }
        Task { [weak self] in
            var available: [AgentPaneAgentChoice] = []
            for agent in AgentThreadCommand.aliases {
                if let choice = await ProjectSpaces.availableChoice(agent.kind) { available.append(choice) }
            }
            guard let self else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let heading = NSMenuItem(title: available.isEmpty ? "No agent is ready yet. Add one in Settings ▸ AI Agents."
                                                              : "Which agent leads this project?", action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            for choice in available {
                menu.addAction(choice.displayName, "aere.menu.lead.\(choice.kind.rawValue)") { [weak self] in
                    self?.addLead(choice, to: project.id)
                }
            }
            self.popUpProjectMenu(menu, from: view)
        }
    }

    /// Starts `choice` as the Lead of project `spaceID` (its id): an ordinary chat that also gets the project tools,
    /// with the "Aere projects" skill in its skills folder. It works right in the project's folder (several: the first;
    /// none: the project's scratch folder). (PR 3) Its agent becomes the project's coordinator.
    @discardableResult
    func addLead(_ choice: AgentPaneAgentChoice, to spaceID: UUID) -> AgentPaneChat? {
        guard !isIncognito, AereSettings.shared.agentsEnabled, let project = AereProjects.project(spaceID) else { return nil }
        let place: AgentChatWorkplace
        if project.folders.isEmpty {
            guard let scratch = AereProjects.scratchFolder(for: project) else { return nil }
            place = .sameFolder(scratch)
        } else if let folder = project.folders.first(where: { AgentWorkplaceMemory.isFolder($0.path) }) {
            place = .sameFolder(folder.url)
        } else {
            rootView.pageNotice.show("The project's folders aren't there any more. Change them in the project's Folders….", kind: .problem)
            return nil
        }
        if let lead = ProjectSpaces.lead(in: spaceID) {
            openProjectThread(ObjectIdentifier(lead))
            return lead
        }
        ProjectSkill.install(for: choice.kind)
        if project.coordinator != choice.kind { AereProjects.edit(spaceID) { $0.coordinator = choice.kind } }
        let pane = agentPaneController
        let shown = openProjectID == spaceID
        if shown, projectSide == .tabs { setProjectSide(.agents) }
        if shown { openAgentPaneForProject() } else if !pane.isOpen { pane.open(animated: true) }
        pane.replaceEmptyNewChat()
        let lead = pane.startChat(choice, workplace: place, project: AgentProjectStart(spaceID: spaceID, isLead: true))
        if lead != nil {
            // Short enough for the notice bar (a longer one is cut in the middle); the Lead's row and docs say the rest.
            rootView.pageNotice.show("\(choice.displayName) now leads this project.", kind: .saved)
        }
        return lead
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
