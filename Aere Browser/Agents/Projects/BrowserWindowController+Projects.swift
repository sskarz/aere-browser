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
    /// (Tests) What the folder panel returns (the panel isn't shown).
    static var testProjectFolderPanelResult: URL?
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
            guard let self, self.currentSpace.projectFolder != nil else { return }
            self.popUpProjectMenu(self.projectInboxMenu(for: self.currentSpace.id), from: button)
        }
        section.onFolder = { [weak self] in self?.revealProjectFolder() }
        section.offersLead = true
        section.onAddLead = { [weak self] button in self?.showLeadMenu(from: button) }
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
                    let none = NSMenuItem(title: "No agent is set up yet. Open the Agent pane to set one up.", action: nil, keyEquivalent: "")
                    none.isEnabled = false
                    none.identifier = NSUserInterfaceItemIdentifier("aere.menu.handTo.none")
                    handTo.addItem(none)
                }
                Self.addNoChatAgents(to: handTo, prefix: "aere.menu.handTo")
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
            let found = await ProjectSpaces.availableChoice(kind)
            guard let self else { return }
            guard let choice = found else {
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

    // MARK: The Lead (step 3)

    /// (2026-12-13, agent lists) Agents on this Mac (as last seen by any list) whose chats Aere can't run (Cursor): a
    /// disabled line saying so, instead of leaving people to wonder where they went.
    static func addNoChatAgents(to menu: NSMenu, prefix: String) {
        for agent in AereAgent.allCases where agent.paneKind == nil && AereAgentRoster.lastSeenState(agent)?.isHere == true {
            let item = NSMenuItem(title: agent.chatLimitation ?? agent.displayName, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.identifier = NSUserInterfaceItemIdentifier("\(prefix).\(agent.rawValue)")
            menu.addItem(item)
        }
    }

    /// "Add a Lead…": the agents set up on this Mac.
    func showLeadMenu(from view: NSView) {
        let space = currentSpace
        guard space.projectFolder != nil, ProjectSpaces.lead(in: space.id) == nil else { return }
        Task { [weak self] in
            var available: [AgentPaneAgentChoice] = []
            for agent in AgentThreadCommand.aliases {
                if let choice = await ProjectSpaces.availableChoice(agent.kind) { available.append(choice) }
            }
            guard let self else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            let heading = NSMenuItem(title: available.isEmpty ? "No agent is set up yet. Open the Agent pane to set one up."
                                                              : "Which agent leads this project?", action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            for choice in available {
                menu.addAction(choice.displayName, "aere.menu.lead.\(choice.kind.rawValue)") { [weak self] in
                    self?.addLead(choice, to: space.id)
                }
            }
            Self.addNoChatAgents(to: menu, prefix: "aere.menu.lead")
            self.popUpProjectMenu(menu, from: view)
        }
    }

    /// Starts `choice` as the Lead of the project in Space `spaceID`: an ordinary chat in the project folder that also
    /// gets the project tools, with the "Aere projects" skill in its skills folder.
    @discardableResult
    func addLead(_ choice: AgentPaneAgentChoice, to spaceID: UUID) -> AgentPaneChat? {
        guard !isIncognito, AereSettings.shared.agentsEnabled else { return nil }
        guard let folder = workspace.space(spaceID)?.projectFolder, AgentWorkplaceMemory.isFolder(folder.path) else {
            rootView.pageNotice.show("The project's folder isn't there any more. Pick it again from the Space's menu.", kind: .problem)
            return nil
        }
        if let lead = ProjectSpaces.lead(in: spaceID) {
            openProjectThread(ObjectIdentifier(lead))
            return lead
        }
        ProjectSkill.install(for: choice.kind)
        let pane = agentPaneController
        if !pane.isOpen { pane.open(animated: true) }
        let lead = pane.startChat(choice, workplace: .sameFolder(folder), project: AgentProjectStart(spaceID: spaceID, isLead: true))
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
                self.rootView.pageNotice.show("\(name) isn't set up yet. Open the Agent pane to set it up.", kind: .problem)
                return
            }
            let privacy = ProjectSpaces.hasToldAboutHandOff(spaceID) ? nil
                : "The note goes to \(choice.displayName), and so to its provider, like anything you send it."
            Self.lastHandOffPrivacyLine = privacy
            guard let note = await self.askForHandOffNote(Self.handOffNote(for: chat), to: choice, privacy: privacy) else { return }
            ProjectSpaces.noteToldAboutHandOff(spaceID)
            var place: AgentChatWorkplace
            // (Review) A thread that ended meanwhile may be having its copy removed: start from the project instead.
            let sourceLives = ProjectSpaces.controller(of: chat) != nil
            if let folder = source.workingFolder, AgentWorkplaceMemory.isFolder(folder.path), sourceLives || source.mode != .ownCopy {
                place = .sameFolder(folder)
            } else if let folder = self.workspace.space(spaceID)?.projectFolder {
                place = await ProjectSpaces.workplace(for: folder)
            } else {
                place = .none
            }
            if source.mode == .ownCopy, place.mode == .sameFolder { place.branch = source.branch }
            let start = AgentProjectStart(spaceID: spaceID, firstMessage: (note, "\(title) (hand-off)"))
            // (Nightly review) Resolved after the note sheet: the source's window may have closed meanwhile, and a chat
            // must never start in a pane that's gone. This window's pane takes it then.
            guard !self.isClosingWindow else { return }
            let owner = ProjectSpaces.controller(of: chat).flatMap { $0.browser.map { !$0.isClosingWindow } == true ? $0 : nil }
                ?? self.agentPaneController
            owner.startChat(choice, workplace: place, project: start, shows: true)
        }
    }

    private func askForHandOffNote(_ note: String, to choice: AgentPaneAgentChoice, privacy: String?) async -> String? {
        if let answer = Self.testHandOffAnswer { return answer(note) }
        if isTesting { return note }
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = "Hand to \(choice.displayName)"
        var info = "\(choice.displayName) starts with this note as its first message, in the same folder. Edit it as you like."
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
        alert.addButton(withTitle: "Hand Off")
        alert.addButton(withTitle: "Cancel")
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        guard response == .alertFirstButtonReturn else { return nil }
        let edited = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        return edited.isEmpty ? nil : edited
    }
}
