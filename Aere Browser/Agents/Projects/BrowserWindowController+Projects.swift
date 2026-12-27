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
        // (Flip side) The switch, the Tabs side's answer card.
        section.onPickSide = { [weak self] side in self?.setProjectSide(side) }
        section.onAnswer = { [weak self] key in
            guard let self else { return }
            self.setProjectSide(.agents)
            self.openProjectThread(key)
        }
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
        section.keys = { [weak self] target in self?.rowKeys(for: target) ?? ItemRowKeys() }
        section.onArchived = { [weak self] button in
            guard let self else { return }
            self.popUpProjectMenu(self.archivedProjectsMenu(), from: button)
        }
        commandBar.agentThreadsInProjectProvider = { [weak self] in self?.projectInFront != nil }
        // (Roomier project page) A pull request that opened or merged moves its thread between Ready for review and Idle.
        pullStateObserver = NotificationCenter.default.addObserver(forName: AgentPaneInlineLinks.didChangeNotification, object: nil,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow, self.showsProjectPage else { return }
                self.refreshProjectDesk()
            }
        }
        projectObserver = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil,
                                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow, !self.isIncognito else { return }
                // (2026-12-16) The projects were read: a window that opened on a project's Agents side shows its page.
                if !self.showedFirstProjectPage, AereProjects.isLoaded {
                    self.showedFirstProjectPage = true
                    self.showAgentsPageSoon()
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
        showAgentsPageSoon()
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
    /// `on`: another machine that is picked at first (Your Machines).
    func newProject(folders: [URL] = [], on machine: UUID? = nil, then: ((UUID) -> Void)? = nil) {
        guard !isIncognito else {
            rootView.pageNotice.show("Projects aren't available in private windows.", kind: .problem)
            return
        }
        guard AereSettings.shared.agentsEnabled else {
            rootView.pageNotice.show("Agents are switched off. Turn them on in Settings ▸ AI Agents.", kind: .problem)
            return
        }
        let sheet = ProjectSheetController(mode: .new, folders: folders.map(\.standardizedFileURL),
                                           coordinator: AgentPaneLastAgent.load(),
                                           // A folder dropped here is on this Mac, and so is what goes on with it.
                                           asksWhere: folders.isEmpty && then == nil, machine: machine)
        sheet.makeThere = { [weak self] result, done in self?.makeRemoteProject(result, done: done) }
        Self.lastProjectSheet = sheet
        let finish: (ProjectSheetResult?) -> Void = { [weak self] result in
            // One on another machine opens once that machine has it.
            guard let self, let result, result.machine == nil else { return }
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
        noteMove(.project)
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

    // MARK: The project menu (PR 3; Agent experience PR A)

    /// The project menu (▾ in the page header, ··· on the sidebar row, a right-click on it). Changing the coordinator's agent
    /// is its composer chip; what threads may do without asking is in its settings.
    func projectMenu(_ id: UUID) -> NSMenu? {
        let menu = projectItemMenu(id)?.build()
        if menu != nil { Self.lastProjectMenu = menu }
        return menu
    }

    func projectItemMenu(_ id: UUID) -> ItemMenu? {
        guard let project = AereProjects.project(id) else { return nil }
        var menu = ItemMenu(open: [.init("Open Project", "aere.menu.project.open") { [weak self] in self?.openProjectPage(id) }])
        if !project.isArchived {
            // It asks only when something is lost for good, as every delete does.
            let asks = coordinatorLoss(of: id) != nil
            menu.own.append(.action(.init("Start a New Coordinator Chat" + (asks ? "…" : ""), "aere.menu.project.newCoordinator",
                                          isEnabled: hasCoordinatorChat(in: id)) { [weak self] in self?.startNewCoordinatorChat(in: id) }))
        }
        menu.own.append(.action(.init("Project Settings…", "aere.menu.project.settings") { [weak self] in self?.showProjectSettings(id) }))
        menu.own.append(.action(.init("Change Icon…", "aere.menu.project.icon") { [weak self] in self?.changeProjectIcon(id) }))
        menu.own.append(.action(.init("Folders…", "aere.menu.project.folders") { [weak self] in self?.showProjectSettings(id, at: .folders) }))
        let muted = ProjectSpaces.isMuted(id)
        menu.own.append(.action(.init("Mute Notifications", "aere.menu.muteProject", isOn: muted) { ProjectSpaces.setMuted(id, !muted) }))
        if project.isArchived {
            menu.own.append(.action(.init("Unarchive", "aere.menu.project.unarchive") { [weak self] in
                AereProjects.edit(id) { $0.isArchived = false }
                self?.refreshProjectDesk()
            }))
        } else {
            menu.own.append(.action(.init("Archive", "aere.menu.project.archive") { [weak self] in self?.archiveProject(id) }))
        }
        menu.rename = .init("Rename…", "aere.menu.project.rename") { [weak self] in self?.renameProjectInPlace(id) }
        if openProjectID == id, showsProjectPage {
            menu.close = .init("Close Project", "aere.menu.project.close") { [weak self] in self?.openProjectPage(nil) }
        }
        menu.delete = [.init("Delete Project…", "aere.menu.project.delete") { [weak self] in self?.deleteProject(id) }]
        return menu
    }

    /// "Project Settings…" and "Folders…": the project's page with its settings over it.
    func showProjectSettings(_ id: UUID, at section: ProjectSettingsCard.Section = .general) {
        if openProjectID != id || !showsProjectPage { openProjectPage(id) }
        showProjectSettings(at: .init(section: section))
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

    // MARK: Threads

    /// Shows a thread (or the Lead) in the pane of the window that holds it. (Flip side) On the project's Agents side
    /// its chat fills the window, with the pages its agent opened beside it.
    func openProjectThread(_ key: ObjectIdentifier) {
        guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat) else { return }
        if let space = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: space, of: key) }
        if let other = owner.browser, other !== self, !isTesting {
            other.window?.makeKeyAndOrderFront(nil)
        }
        owner.browser?.leaveRemoteProject()
        // (PR 3) The Agents side of the window that holds it opens the thread's project (or no project) under it.
        if let browser = owner.browser, browser.projectSide == .agents {
            AereProjects.setOpenProject(chat.projectSpaceID, in: browser.currentSpace.id)
            if chat.projectSpaceID != nil { MachineFolds.unfold(MachineFolds.thisMac) }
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

    // MARK: "@agent" from the Command Bar

    /// Starts a thread (on a project's page) or a plain chat (anywhere else) with `kind`; `task` is its first message
    /// (empty: the composer waits).
    func startAgentThread(_ kind: AgentPaneAgentKind, task: String) {
        guard !isIncognito else {
            rootView.pageNotice.show("Agents aren't available in private windows.", kind: .problem)
            return
        }
        guard AereSettings.shared.agentsEnabled else {
            rootView.pageNotice.show("Agents are switched off. Turn them on in Settings ▸ AI Agents.", kind: .problem)
            return
        }
        // (2026-12-22) It starts on this Mac, so this Mac's page is what is seen.
        leaveRemoteProject()
        let pane = agentPaneController
        let project = projectInFront
        if let project, project.isArchived {
            // (2026-12-22) It started a plain chat in the archived project's folder.
            rootView.pageNotice.show("\(project.name) is archived. Unarchive it to start a thread.", kind: .problem)
            return
        }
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
                // (Review) Only while that project is still on screen (the person may have moved on during the wait: to
                // another Space, or (2026-12-22) to their tabs).
                if self.currentSpace.id == space.id, self.projectInFront?.id == project.id { pane.openAsDesk() }
                let (place, notice) = await ProjectSpaces.workplaceSaying(for: current)
                let isStillHere = self.currentSpace.id == space.id && self.projectInFront?.id == project.id
                // An empty thread nobody would see isn't started.
                guard isStillHere || first != nil else { return }
                // (2026-12-18, thread safety) A thread's own scratch folder is made now that it starts (a project with no
                // folder): an agent can't start in a folder that isn't there.
                AereProjects.makeThreadScratch(place)
                // (2026-12-16, review) Out of sight if the person moved on: it never opens its project in another Space.
                if isStillHere { pane.replaceEmptyNewChat() }
                if pane.startChat(choice, workplace: place, project: AgentProjectStart(spaceID: project.id, firstMessage: first),
                                  shows: isStillHere) == nil {
                    AereProjects.removeEmptyThreadScratch(place)  // (Cleanup review) it didn't start after all
                } else if let notice {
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
    /// `messageFollows`: the person wrote what comes next already.
    static func handOffNote(for chat: AgentPaneChat, messageFollows: Bool = false) -> String {
        let title = ProjectSpaces.title(of: chat)
        var parts = [EarlierChats.noteStart + "\(EarlierChats.title(in: title) ?? title)\" (\(chat.choice.displayName))."]
        if let folder = chat.workplace.workingFolder {
            parts.append("Work in \(folder.path)" + (chat.workplace.branch.map { " (branch \($0))" } ?? "") + ".")
        }
        // (Mini, 2026-12-25) It promised the whole chat when there was nothing of it.
        if chat.isUnread {
            parts.append("What was said there can't be read: \(chat.choice.displayName) couldn't open it."
                + (EarlierChats.hasWords(chat.projectKey) ? " " + EarlierChatTool.pointerPastUnread : ""))
            parts.append(messageFollows ? EarlierChats.messageFollows : "Ask what to go on with.")
            return parts.joined(separator: "\n\n")
        }
        func clip(_ text: String, _ limit: Int) -> String {
            text.count > limit ? String(text.prefix(limit)) + "…" : text
        }
        // A chat that itself carried on from another: what that one was asked, not Aere's note about it.
        let notes = [AgentPaneChat.aereNoteSource, AgentPaneChat.aereAnswerSource, AgentPaneChat.codexAnswerSource]
        var note: String?, asked: [String] = []
        for entry in chat.entries {
            guard case .user(let text, _) = entry.kind else { continue }
            if EarlierChats.isNote(from: entry.from) { note = text } else if !notes.contains(entry.from ?? "") { asked.append(text) }
        }
        let start = note.flatMap(Self.askedFirst)
        if let first = start ?? asked.first {
            parts.append(Self.askedHeading + clip(first, 800))
            if let last = asked.last, start != nil || asked.count > 1 { parts.append("What it was asked last:\n" + clip(last, 800)) }
        }
        if let answer = chat.entries.reversed().lazy.compactMap({ entry -> String? in
            if case .agent(let text) = entry.kind, !text.isEmpty { return text } else { return nil }
        }).first {
            parts.append("Where it got to:\n" + clip(answer, 1_500))
        }
        parts.append(EarlierChatTool.pointer + " Look there before you ask again, and don't do again what is done.")
        parts.append(messageFollows ? EarlierChats.messageFollows : "Please carry on from here.")
        return parts.joined(separator: "\n\n")
    }

    private static let askedHeading = "What it was asked:\n"

    /// What a hand-off note says its chat was asked.
    private static func askedFirst(_ note: String) -> String? {
        guard let start = note.range(of: askedHeading)?.upperBound else { return nil }
        let rest = note[start...]
        let ends = ["\n\nWhat it was asked last:\n", "\n\nWhere it got to:\n", "\n\n" + EarlierChatTool.pointer].compactMap { rest.range(of: $0)?.lowerBound }
        return String(rest[..<(ends.min() ?? rest.endIndex)])
    }

    /// Said once: what another agent gets of a chat.
    static func handOffPrivacyLine(_ choice: AgentPaneAgentChoice) -> String {
        "The note goes to \(choice.displayName), and so to its provider. So does whatever it looks up in this chat."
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
                : Self.handOffPrivacyLine(choice)
            Self.lastHandOffPrivacyLine = privacy
            guard let note = await self.askForHandOffNote(Self.handOffNote(for: chat), to: choice, privacy: privacy) else { return }
            ProjectSpaces.noteToldAboutHandOff(spaceID)
            var place: AgentChatWorkplace
            var notice: String?
            var madeScratch = false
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
                AereProjects.makeThreadScratch(place)  // (2026-12-18, thread safety) the new thread's own scratch folder
                madeScratch = true
            } else {
                place = .none
            }
            if source.mode == .ownCopy, place.mode == .sameFolder { place.branch = source.branch }
            // (PR 3) A workbench is shared as it is (the last chat in it to end cleans it up).
            if source.mode == .workbench, source.workbench != nil, sourceLives { place = source }
            let start = AgentProjectStart(spaceID: spaceID, origin: .handOff, firstMessage: (note, title + EarlierChats.handOffSource))
            // (Nightly review) Resolved after the note sheet: the source's window may have closed meanwhile, and a chat
            // must never start in a pane that's gone. This window's pane takes it then.
            guard !self.isClosingWindow else { return }
            let owner = ProjectSpaces.controller(of: chat).flatMap { $0.browser.map { !$0.isClosingWindow } == true ? $0 : nil }
                ?? self.agentPaneController
            let next = owner.startChat(choice, workplace: place, project: start, shows: true)
            if let next { EarlierChats.carry(from: chat, to: next) }
            if next == nil {
                // (Cleanup review) it didn't start after all; (nightly review H1) only a folder made just now, never
                // the source thread's own live folder.
                if madeScratch { AereProjects.removeEmptyThreadScratch(place) }
            } else if let notice {
                owner.browser?.rootView.pageNotice.show(notice, kind: .info)  // in the window the thread starts in
            }
        }
    }

    /// The editable note sheet of Hand to, and (PR 2 review) of the agent chip's "Switch agent" (`switching`).
    func askForHandOffNote(_ note: String, to choice: AgentPaneAgentChoice, privacy: String?, switching: Bool = false,
                            unreadBy: String? = nil) async -> String? {
        if let answer = Self.testHandOffAnswer { return answer(note) }
        if isTesting { return note }
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = switching ? "Continue in a new chat with \(choice.displayName)" : "Hand to \(choice.displayName)"
        var info = switching
            ? "\(choice.displayName) starts a new chat with this short summary as its first message, in the same folder, and can look up the rest of this chat. Edit it as you like. This chat stays."
            : "\(choice.displayName) starts with this note as its first message, in the same folder, and can look up the rest of this chat. Edit it as you like."
        if let unreadBy {
            info = "\(unreadBy) couldn't open this chat, so \(choice.displayName) can't get what was said in it. It starts a new chat in the same folder. This chat stays."
        }
        if let privacy { info += "\n\n" + privacy }
        alert.informativeText = info
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 200))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.isRichText = false
        text.font = AereTheme.nsBodyFont(size: 12)
        text.string = note
        text.setSelectedRange(NSRange(location: 0, length: 0))
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.setAccessibilityIdentifier("aere.handOff.note")
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: switching ? "Start New Chat" : "Hand Off")
        alert.addButton(withTitle: "Cancel")
        // (Mini, 2026-12-25) It opened scrolled down: the text gets its height only in the sheet.
        @MainActor func toTop() {
            text.layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: (text.string as NSString).length))
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            toTop()
            DispatchQueue.main.async { toTop() }
        }
        guard response == .alertFirstButtonReturn else { return nil }
        let edited = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return edited.isEmpty ? nil : edited
    }
}
