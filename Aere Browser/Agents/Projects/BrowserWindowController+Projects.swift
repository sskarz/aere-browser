//
//  BrowserWindowController+Projects.swift
//  Aere Browser
//
//  (Project Spaces, step 2, 2026-12-13) A window's side of Project Spaces: the Space menu's "Make This a Project…",
//  the project section's buttons (a thread opens in the pane, its tabs select, + starts a thread, "Needs you" lists the
//  inbox), the thread menu, and "@agent" from the Command Bar.
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// (Tests) What the folder panel returns (the panel isn't shown).
    static var testProjectFolderPanelResult: URL?
    /// (Tests) The last menu the project section popped up (it isn't shown under tests).
    static var lastProjectMenu: NSMenu?

    // MARK: Wiring

    func installProjectSection() {
        let section = rootView.sidebar.projectSection
        section.onOpenThread = { [weak self] key in self?.openProjectThread(key) }
        section.onSelectTab = { [weak self] id in self?.selectTab(id: id) }
        section.onCloseTab = { [weak self] id in self?.closeTab(id: id) }
        section.onNewThread = { [weak self] _ in self?.newProjectThread() }
        section.onInbox = { [weak self] button in
            guard let self, self.currentSpace.projectFolder != nil else { return }
            self.popUpProjectMenu(self.projectInboxMenu(for: self.currentSpace.id), from: button)
        }
        section.onFolder = { [weak self] in self?.revealProjectFolder() }
        section.threadMenu = { [weak self] key in self?.projectThreadMenu(key) }
        commandBar.agentThreadsInProjectProvider = { [weak self] in self?.currentSpace.projectFolder != nil }
        projectObserver = NotificationCenter.default.addObserver(forName: ProjectSpaces.didChangeNotification, object: nil,
                                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow else { return }
                // Only a project Space (or one that just stopped being one) shows any of it.
                if self.currentSpace.projectFolder != nil || !self.rootView.sidebar.projectSection.isHidden {
                    self.reloadSidebar()
                    // A picker on screen follows a project made, changed or stopped here.
                    if self.hasAgentPaneController { self.agentPaneController.projectContextChanged() }
                }
            }
        }
    }

    private func popUpProjectMenu(_ menu: NSMenu, from view: NSView) {
        Self.lastProjectMenu = menu
        guard !isTesting else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: Making a project

    /// The Space menu's project items.
    func addProjectMenuItems(to menu: NSMenu, space: Space) {
        guard !isIncognito else { return }
        menu.addItem(.separator())
        if space.projectFolder == nil {
            menu.addAction("Make This a Project…", "aere.menu.makeProject") { [weak self] in self?.chooseProjectFolder(for: space.id) }
        } else {
            menu.addAction("Change Project Folder…", "aere.menu.changeProjectFolder") { [weak self] in
                self?.chooseProjectFolder(for: space.id)
            }
            let muted = ProjectSpaces.isMuted(space.id)
            menu.addAction(muted ? "Unmute This Project" : "Mute This Project", "aere.menu.muteProject") {
                ProjectSpaces.setMuted(space.id, !muted)
            }
            menu.addAction("Stop Being a Project", "aere.menu.stopProject") { [weak self] in
                self?.workspace.setProjectFolder(space.id, folder: nil)
            }
        }
    }

    /// Asks for the project's folder (a git project or any folder) and makes the Space a project of it.
    func chooseProjectFolder(for spaceID: UUID) {
        if isTesting || Self.testProjectFolderPanelResult != nil {
            if let folder = Self.testProjectFolderPanelResult { makeProject(spaceID, folder: folder) }
            return
        }
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Make Project"
        panel.message = "Pick the project's folder. Agents you start in this Space work there, or in their own copy of it."
        panel.directoryURL = workspace.space(spaceID)?.projectFolder ?? AgentWorkplaceMemory.folder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.makeProject(spaceID, folder: url) }
        }
    }

    func makeProject(_ spaceID: UUID, folder: URL) {
        guard AgentWorkplaceMemory.isFolder(folder.standardizedFileURL.path) else {
            rootView.pageNotice.show("That folder isn't there any more.", kind: .problem)
            return
        }
        workspace.setProjectFolder(spaceID, folder: folder)
        let name = ProjectSpaces.name(of: folder)
        rootView.pageNotice.show("Agents in this Space now work in \(name).", kind: .saved)
        Task { _ = await ProjectSpaces.kind(of: folder) }
    }

    func revealProjectFolder() {
        guard let folder = currentSpace.projectFolder, AgentWorkplaceMemory.isFolder(folder.path) else {
            chooseProjectFolder(for: currentSpace.id)
            return
        }
        if AgentPaneController.testRevealsInFinder, !isTesting { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    }

    // MARK: Threads

    /// Shows a thread (or the Lead) in the pane of the window that holds it.
    func openProjectThread(_ key: ObjectIdentifier) {
        guard let chat = ProjectSpaces.chat(key), let owner = ProjectSpaces.controller(of: chat) else { return }
        if let space = chat.projectSpaceID { ProjectSpaces.markReportsRead(in: space, of: key) }
        if let other = owner.browser, other !== self, !isTesting {
            other.window?.makeKeyAndOrderFront(nil)
        }
        owner.show(chat)
    }

    /// + in the project's header: the pane's agent picker, for a new thread of this project.
    func newProjectThread() {
        let pane = agentPaneController
        pane.openForNewChat(animated: true)
        pane.focusComposer()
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
        menu.addAction(muted ? "Unmute This Project" : "Mute This Project (no notifications)", "aere.menu.muteProject") {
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
        let space = currentSpace
        Task { [weak self] in
            let list: [AgentPaneAgentChoice]
            if let override = AgentPaneServices.testChoicesOverride {
                list = override
            } else {
                list = await AgentPaneServices.launcher?.choices() ?? []
            }
            guard let self else { return }
            guard let choice = list.first(where: { $0.kind == kind }), choice.isAvailable else {
                let name = AgentThreadCommand.aliases.first { $0.kind == kind }?.name ?? "That agent"
                self.rootView.pageNotice.show("\(name) isn't set up yet. Open the Agent pane to set it up.", kind: .problem)
                if !pane.isOpen { pane.open(animated: true) }
                return
            }
            if !pane.isOpen { pane.open(animated: true) }
            let first: (text: String, from: String?)? = task.isEmpty ? nil : (task, nil)
            if let folder = space.projectFolder, AgentWorkplaceMemory.isFolder(folder.path) {
                let place = await ProjectSpaces.workplace(for: folder)
                pane.startChat(choice, workplace: place, project: AgentProjectStart(spaceID: space.id, firstMessage: first))
            } else {
                // (Review) The picker's folder, once it knows whether it's a git project (else an own copy could
                // start right in the folder).
                pane.leaveProjectFolderOutsideProjects()
                for _ in 0..<100 where pane.workplacePickerIsChecking { try? await Task.sleep(for: .milliseconds(100)) }
                let chat = pane.startChat(choice, workplace: pane.workplacePickerIsChecking ? .none : pane.nextWorkplace)
                if let first { chat?.deliver(first.text, from: nil) }
            }
        }
    }
}
