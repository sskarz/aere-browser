//
//  BrowserWindowController+ProjectPage.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15) The window's side of a project's page (design.md "The project page"): its
//  52 pt header (the project menu, the Needs you pill, the panel button), the right panel
//  (Threads and Context, its width and shown state kept per window), the New thread card, the Context tab's folders and
//  rules, ⌥⌘P / ⌥⌘F, a thread open in the panel (2026-12-16: beside the coordinator's chat, or filling the page with ⤢), and
//  Esc / ⌘[ back from it to the list.
//

import AereAgentKit
import AppKit
import Foundation

extension BrowserWindowController {
    /// Where a new window's panel width and shown state come from (each window then keeps its own).
    static let panelWidthKey = "aere.projects.panelWidth"
    static let panelShownKey = "aere.projects.panelShown"

    /// (Tests) Folders the Context tab's "+ Add" / Locate… pick (the open panel isn't shown).
    static var testPickedFolders: (() -> [URL])?

    // MARK: Wiring

    func wireProjectPage(_ desk: ProjectDeskView) {
        let defaults = AereSettings.shared.defaults
        if defaults.object(forKey: Self.panelWidthKey) != nil { desk.panelWidth = CGFloat(defaults.double(forKey: Self.panelWidthKey)) }
        if defaults.object(forKey: Self.panelShownKey) != nil { desk.panelShown = defaults.bool(forKey: Self.panelShownKey) }
        let header = desk.header
        header.onMenu = { [weak self] view in
            guard let self, let id = self.openProjectID, let menu = self.projectMenu(id) else { return }
            self.popUpProjectMenu(menu, from: view)
        }
        header.onNeedsYou = { [weak self] in self?.needsYouPressed() }
        header.onUsage = { [weak self] view in
            guard let self, self.hasAgentPaneController else { return }
            self.agentPaneController.toggleUsageMenu(from: view)
        }
        header.onPanel = { [weak self] in self?.toggleProjectPanel() }
        header.onRename = { [weak self] name, target in self?.renameFromHeader(name, target: target) }
        let panel = desk.threadsPanel
        panel.onOpen = { [weak self] id in self?.openThreadsPanelRow(id) }
        panel.onPanel = { [weak self] in self?.toggleProjectPanel() }
        panel.onExpand = { [weak self] in self?.toggleProjectPanelExpanded() }
        // (2026-12-16) The thread open in the panel.
        panel.onLeaveThread = { [weak self] in self?.leavePanelThread() }
        let bar = panel.threadBar
        bar.onBack = { [weak self] in self?.leavePanelThread() }
        bar.onMenu = { [weak self] view in
            guard let self, let chat = self.projectPageThread, let menu = self.threadRowMenu(.live(chat.projectKey), anchor: view) else { return }
            self.popUpProjectMenu(menu, from: view)
        }
        bar.onRename = { [weak self] name in
            self?.projectPageThread?.rename(name)
            self?.refreshProjectDesk()
        }
        bar.onUsage = { [weak self] view in
            guard let self, self.hasAgentPaneController else { return }
            self.agentPaneController.threadPane?.toggleUsageMenu(from: view)
        }
        panel.onStartThread = { [weak self] kind, task in self?.startThreadFromPanel(kind, task: task) }
        panel.availableAgents = {
            let ready = ProjectSpaces.availableKinds
            return AgentThreadCommand.aliases.map(\.kind).filter { ready?.contains($0) ?? true }
        }
        panel.rowMenu = { [weak self] id in self?.threadRowMenu(id) }
        panel.onOpenURL = { [weak self] url in self?.openTab(url: url, inBackground: false) }
        panel.onNotice = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .saved) }
        panel.onEscape = { [weak self] in
            guard let self, self.hasAgentPaneController else { return }
            self.agentPaneController.focusComposer()
        }
        panel.preferredWidth = { [weak desk] in desk?.panelWidth ?? ProjectThreadsPanel.defaultWidth }
        panel.onWidthDragging = { [weak desk] width in
            desk?.panelWidth = width
            desk?.layoutSubtreeIfNeeded()
        }
        panel.onWidthChanged = { [weak self, weak desk] width in
            guard let desk else { return }
            desk.panelWidth = width
            AereSettings.shared.defaults.set(Double(desk.panelWidth), forKey: Self.panelWidthKey)
            self?.refreshProjectDesk()
        }
        panel.onTabChanged = { [weak self] _ in self?.refreshProjectDesk() }
        // (PR C) The Artifacts shelf and grid.
        panel.onOpenArtifact = { [weak self] id in self?.openArtifact(id) }
        panel.artifactMenu = { [weak self] id in self?.artifactCardMenu(id) }
        panel.popUpMenu = { [weak self] menu, view in self?.popUpProjectMenu(menu, from: view) }
        let context = panel.context
        context.onAddFolder = { [weak self] in self?.pickProjectFolders { urls in self?.addProjectFolders(urls) } }
        context.onAddFolders = { [weak self] urls in self?.addProjectFolders(urls) }
        context.onRemoveFolder = { [weak self] index in
            guard let id = self?.openProjectID else { return }
            AereProjects.edit(id) { project in if project.folders.indices.contains(index) { project.folders.remove(at: index) } }
        }
        context.onMode = { [weak self] index, mode in
            guard let id = self?.openProjectID else { return }
            AereProjects.edit(id) { project in
                guard project.folders.indices.contains(index) else { return }
                project.folders[index].mode = project.folders[index].isGit ? mode : .inPlace
            }
        }
        context.onLocate = { [weak self] index in
            self?.pickProjectFolders(multiple: false) { urls in
                guard let url = urls.first, let id = self?.openProjectID else { return }
                AereProjects.edit(id) { project in
                    guard project.folders.indices.contains(index) else { return }
                    project.folders[index].path = url.standardizedFileURL.path
                }
                Task { _ = await ProjectSpaces.kind(of: url) }
            }
        }
        context.onShowInFinder = { [weak self] index in
            guard let folders = self?.openProject?.folders, folders.indices.contains(index) else { return }
            let folder = folders[index]
            if AgentPaneController.testRevealsInFinder { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
        }
        context.onRevoke = { [weak self] kind in
            guard let id = self?.openProjectID else { return }
            ProjectCoordinator.revoke(kind, in: id)
            self?.refreshProjectDesk()
        }
        desk.archivedStrip.onUnarchive = { [weak self] in
            guard let self, let id = self.openProjectID else { return }
            AereProjects.edit(id) { $0.isArchived = false }
            self.rootView.pageNotice.show("\(AereProjects.project(id)?.name ?? "The project") is back.", kind: .saved)
            if self.hasAgentPaneController { self.agentPaneController.projectContextChanged() }
            self.refreshProjectDesk()
        }
    }

    // MARK: State

    /// The window shows a project's page (its header and panel).
    var showsProjectPage: Bool {
        openProjectID != nil && projectDeskStorage?.showsThreads == true && showsProjectDesk && projectDeskStorage?.superview != nil
    }

    /// The open project's thread open in the panel (nil: the panel shows its list, or no project's page).
    var projectPageThread: AgentPaneChat? {
        guard showsProjectPage, hasAgentPaneController, let chat = agentPaneController.panelThread,
              chat.projectSpaceID == openProjectID else { return nil }
        return chat
    }

    /// The header, the panel and the Context tab follow the project and the chat on screen.
    func refreshProjectPage(_ desk: ProjectDeskView) {
        let shown = hasAgentPaneController ? agentPaneController.chat : nil
        // A thread stays in the panel only on its own project's page.
        if hasAgentPaneController, let thread = agentPaneController.panelThread, thread.projectSpaceID != openProjectID {
            agentPaneController.setPanelThread(nil)
            desk.isPanelExpanded = false
        }
        // (PR C) An artifact open beside the chat never stays over another profile's chats.
        if let profile = desk.viewer?.profileID, profile != currentSpace.profileID { desk.closeViewer() }
        guard let project = openProject, shown.map({ $0.projectSpaceID == project.id }) ?? true else {
            desk.showsThreads = false
            if openProjectID == nil, desk.pageProjectID != nil {
                desk.closeViewer()
                // The project page closed: its queries and tabs are forgotten.
                desk.pageProjectID = nil
                desk.savedQueries = [:]
                desk.savedTabs = [:]
                desk.threadsPanel.setQuery("")
                desk.threadsPanel.select(.threads)
            }
            return
        }
        if desk.pageProjectID != project.id {
            // Another project: this one's query and tab are kept, the new one's come back.
            if let old = desk.pageProjectID {
                desk.savedQueries[old] = desk.threadsPanel.query
                desk.savedTabs[old] = desk.threadsPanel.tab
            }
            // (PR C) The artifact open beside the last project's (or a plain chat's) chat closes with it.
            if desk.viewer?.artifact?.projectID != project.id { desk.closeViewer() }
            desk.pageProjectID = project.id
            desk.threadsPanel.closeNewThreadCard()
            desk.threadsPanel.select(desk.savedTabs[project.id] ?? .threads)
            desk.threadsPanel.setQuery(desk.savedQueries[project.id] ?? "")
        }
        let thread = hasAgentPaneController ? agentPaneController.panelThread : nil
        let model = ProjectThreadsModel.build(for: project.id, shown: thread)
        desk.threadsPanel.apply(model)
        desk.showsThreads = true
        desk.threadsPanel.showThread(thread == nil ? nil : agentPaneController.threadPane?.view,
                                     thread.map { .init(kind: $0.choice.kind, title: Self.threadTitle($0)) })
        if let thread {
            desk.threadsPanel.threadBar.showUsage(thread.usage)
            if thread.isOnScreen() { thread.markSeen() }
        }
        desk.isArchived = project.isArchived
        desk.header.apply(.init(projectName: project.name, icon: project.icon, needsYou: model.needsYouCount,
                                panelShown: desk.panelWanted))
        // (Inkwell review) A chat that already reported its usage shows its ring as soon as the page shows it.
        desk.header.usageButton.show(shown?.usage)
        if desk.threadsPanel.tab == .context { desk.threadsPanel.context.apply(contextModel(for: project)) }
    }

    /// "t3 · Fix export".
    static func threadTitle(_ chat: AgentPaneChat) -> String {
        ProjectSpaces.threadID(of: chat).map { "\($0) · " + ProjectSpaces.title(of: chat) } ?? ProjectSpaces.title(of: chat)
    }

    func contextModel(for project: AereProject) -> ProjectContextView.Model {
        let threads = ProjectSpaces.threads(in: project.id).count
            + ProjectDeletion.shownRecords(in: project.id).filter { record in
                record.role == .thread && !ProjectSpaces.allChats.contains { $0.projectKey == record.key && $0.phase != .closed }
            }.count
        let made = project.createdAt.formatted(.dateTime.month(.abbreviated).day())
        // (PR C) "Made Dec 13 · 4 threads · 6 artifacts · 12 MB" (no artifacts: nothing about them).
        let artifacts = AereArtifacts.list(projectID: project.id, profileID: project.profileID).map(\.id)
        let about = "Made \(made) · \(threads) \(threads == 1 ? "thread" : "threads")"
            + (artifacts.isEmpty ? "" : " · " + ArtifactLook.summary(count: artifacts.count, bytes: ArtifactLook.bytes(of: artifacts)))
        let agent = ProjectSpaces.coordinator(in: project.id)?.choice.displayName
            ?? project.coordinator.map { AereAgent(kind: $0).displayName }
        let coordinator = agent.map { "Coordinator: \($0) · change it from the chat's agent chip" }
            ?? "Coordinator: the agent you pick in the chat's agent chip"
        return .init(folders: project.folders, missing: Set(project.folders.map(\.path).filter(ProjectFolderPresence.isMissing)),
                     allowed: ProjectCoordinator.allowedKinds(in: project.id).map { .init(kind: $0, name: ProjectCoordinator.kindName($0)) },
                     about: about, coordinator: coordinator, isArchived: project.isArchived)
    }

    // MARK: The panel

    /// ⌥⌘P and the header's panel button: the panel shows or hides (kept per window).
    func toggleProjectPanel() {
        guard let desk = projectDeskStorage, showsProjectPage else { return }
        if desk.viewer != nil {
            desk.panelOverViewer.toggle()  // (PR C) over the artifact; the window's own setting stays
        } else {
            desk.panelShown.toggle()
            AereSettings.shared.defaults.set(desk.panelShown, forKey: Self.panelShownKey)
        }
        // (Review) Hidden, it no longer fills the page: it comes back beside the chat.
        let uncovers = !desk.panelWanted && desk.isPanelExpanded
        if uncovers { desk.setPanelExpanded(false, animated: false) }
        defer { if uncovers, hasAgentPaneController { agentPaneController.chatCameIntoView() } }
        if !desk.panelWanted, let responder = window?.firstResponder as? NSView, responder.isDescendant(of: desk.threadsPanel) {
            if hasAgentPaneController { agentPaneController.focusComposer() }
        }
        refreshProjectDesk()
    }

    /// ⤢ / ⤡ in the panel's band: the panel (a thread, or the list) fills the page, or goes back beside the chat.
    func toggleProjectPanelExpanded() {
        guard let desk = projectDeskStorage, showsProjectPage, desk.panelVisible else { return }
        setProjectPanelExpanded(!desk.isPanelExpanded)
    }

    func setProjectPanelExpanded(_ expanded: Bool) {
        guard let desk = projectDeskStorage, desk.isPanelExpanded != expanded else { return }
        let focusWasInChat = hasAgentPaneController && agentPaneController.hasFocus
        desk.setPanelExpanded(expanded, animated: true)
        refreshProjectDesk()
        guard hasAgentPaneController else { return }
        let pane = agentPaneController
        if expanded, focusWasInChat {
            // Never typing into a chat that is out of sight.
            if pane.panelThread != nil { pane.threadPane?.focusComposer() } else { window?.makeFirstResponder(nil) }
        }
        if !expanded { pane.chatCameIntoView() }
    }

    /// A thread was put in the panel: the panel shows it (hidden, or behind an artifact, it comes up first).
    func threadOpenedInPanel() {
        guard let desk = projectDeskStorage, openProjectID != nil else { return }
        desk.threadsPanel.select(.threads)
        if desk.viewer != nil {
            desk.panelOverViewer = true
        } else if !desk.panelShown {
            desk.panelShown = true
            AereSettings.shared.defaults.set(true, forKey: Self.panelShownKey)
        }
        refreshProjectDesk()
        desk.layoutSubtreeIfNeeded()
    }

    /// ‹, Esc, ⌘[, or Threads over an open thread: the panel's list, beside the coordinator's chat again.
    func leavePanelThread() {
        guard hasAgentPaneController, agentPaneController.panelThread != nil else { return }
        let hadFocus = agentPaneController.threadPane?.hasFocus ?? false
        setProjectPanelExpanded(false)
        agentPaneController.closePanelThread()
        if hadFocus { agentPaneController.focusComposer() }
    }

    /// Shows the panel (if hidden).
    func showProjectPanel() {
        guard let desk = projectDeskStorage, showsProjectPage, !desk.panelWanted else { return }
        toggleProjectPanel()
    }

    /// ⌥⌘F: the panel (shown first) and its search field.
    func focusThreadSearch() {
        guard let desk = projectDeskStorage, showsProjectPage else { return }
        showProjectPanel()
        desk.layoutSubtreeIfNeeded()
        desk.threadsPanel.focusSearch()
    }

    /// "Folders…", "Change in Context": the panel's Context tab.
    /// (Also while the page is still opening: the tab is chosen now and shows with the page.)
    func showProjectContext() {
        guard let desk = projectDeskStorage, openProjectID != nil else { return }
        if desk.viewer != nil {
            desk.panelOverViewer = true
        } else if !desk.panelShown {
            desk.panelShown = true
            AereSettings.shared.defaults.set(true, forKey: Self.panelShownKey)
        }
        if let id = openProjectID { desk.savedTabs[id] = .context }
        desk.threadsPanel.select(.context)
        refreshProjectDesk()
    }

    /// The Needs you pill: the one waiting thread opens; several: the panel scrolls to them.
    func needsYouPressed() {
        guard let desk = projectDeskStorage else { return }
        let waiting = desk.threadsPanel.model.rows(in: .needsYou)
        if waiting.count == 1 {
            openThreadsPanelRow(waiting[0].id)
        } else {
            showProjectPanel()
            desk.threadsPanel.reveal(.needsYou)
        }
    }

    // MARK: Passing notes

    /// (2026-12-16) Notes between the coordinator and its threads just came into the chat on screen: the line writes
    /// itself, and a paper note flies between it and each thread's row when both can be seen.
    func showNotes(_ threads: [ProjectNoteLine.Thread], on row: ProjectNoteLineRow) {
        guard let line = row.line, window?.occlusionState.contains(.visible) ?? false else { return }
        let outgoing = line.isOutgoing
        guard !AereTheme.reduceMotion, showsProjectPage, let desk = projectDeskStorage, !desk.threadsPanel.isHidden else { return row.reveal() }
        if outgoing {
            row.reveal()
            // A thread that started just now gets its row with the panel's next refresh.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak row] in
                guard let self, let row else { return }
                self.flyNotes(threads, on: row, outgoing: true)
            }
        } else {
            row.reveal(after: flyNotes(threads, on: row, outgoing: false) ? ProjectNoteFlightView.duration - 0.1 : 0)
        }
    }

    /// Whether any note took off.
    @discardableResult
    private func flyNotes(_ threads: [ProjectNoteLine.Thread], on row: ProjectNoteLineRow, outgoing: Bool) -> Bool {
        guard let desk = projectDeskStorage, row.window === desk.window, !row.isHiddenOrHasHiddenAncestor else { return false }
        desk.layoutSubtreeIfNeeded()
        let spot = CGPoint(x: ProjectNoteLineRow.landing, y: row.bounds.midY)
        guard row.visibleRect.contains(spot) else { return false }
        let here = desk.convert(spot, from: row)
        let there = threads.compactMap { $0.card?.noteThread }.compactMap { desk.threadsPanel.glyphCenter(of: $0, in: desk) }
        for (index, place) in there.prefix(6).enumerated() {
            ProjectNoteFlightView.fly(in: desk, from: outgoing ? here : place, to: outgoing ? place : here,
                                      lift: outgoing ? 60 : 70, after: Double(index) * 0.15)
        }
        return !there.isEmpty
    }

    // MARK: Back

    /// Esc on a project's page: a rename, the New thread card or the search field first; then (PR C) an artifact open
    /// beside the chat closes; then a thread open in the panel gives way to the list; then a panel that fills the page goes
    /// back beside the chat.
    func projectPageEscape() -> Bool {
        guard let desk = projectDeskStorage, showsProjectPage else { return artifactViewerEscape() }
        if desk.header.isRenaming {
            desk.header.endRename(commit: false)
            return true
        }
        if desk.threadsPanel.threadBar.isRenaming {
            desk.threadsPanel.threadBar.endRename(commit: false)
            return true
        }
        if !desk.threadsPanel.newThreadCard.isHidden {
            desk.threadsPanel.closeNewThreadCard()
            return true
        }
        if let editor = window?.firstResponder as? NSTextView, editor.delegate as? NSTextField === desk.threadsPanel.search {
            desk.threadsPanel.escapeInSearch()
            return true
        }
        if artifactViewerEscape() { return true }
        if projectPageBack() { return true }
        guard desk.showsOnlyPanel else { return false }
        setProjectPanelExpanded(false)
        return true
    }

    /// Esc / ⌘[ with a thread in the panel: back to the list.
    func projectPageBack() -> Bool {
        guard projectPageThread != nil, let desk = projectDeskStorage, desk.panelVisible, desk.threadsPanel.showsThread else { return false }
        leavePanelThread()
        return true
    }

    // MARK: Starting a thread from +

    /// The New thread card's Start: a thread of the open project, started exactly as `start_thread` starts one, from
    /// the person (it is the person's thread, not the coordinator's).
    func startThreadFromPanel(_ kind: AgentPaneAgentKind, task: String) {
        guard let project = openProject, !project.isArchived else { return }
        let pane = agentPaneController
        Task { [weak self] in
            let result = await ProjectMCPTools.startThread(kind, task: task, in: project.id, byCoordinator: nil, owner: pane)
            guard let self else { return }
            switch result {
            case .success(let started):
                self.rootView.pageNotice.show("Started \(started.id) with \(started.agent).", kind: .saved)
            case .failure(let refusal):
                self.rootView.pageNotice.show(refusal.text, kind: .problem)
            }
            self.refreshProjectDesk()
        }
    }

    // MARK: Renaming

    /// (Review M1) Only the project the field was opened for is renamed.
    func renameFromHeader(_ name: String, target: ProjectPageHeaderView.Model) {
        guard let id = openProjectID, target.projectName == openProject?.name else { return }
        AereProjects.edit(id) { $0.name = name }
        refreshProjectDesk()
    }

    /// "Rename…" in the project menu: the header's name field, in place.
    func renameProjectInPlace(_ id: UUID) {
        if openProjectID != id || !showsProjectPage { openProjectPage(id) }
        setProjectPanelExpanded(false)
        guard let desk = projectDeskStorage, showsProjectPage else { return editProject(id, focus: .name) }
        desk.layoutSubtreeIfNeeded()
        desk.header.beginRename()
    }

    // MARK: A thread's menu

    /// A thread row's right-click menu and the thread bar's ⋯: Open, Open in a tab, Rename, Resolve or Reopen, Delete.
    /// `anchor`: where Delete Thread… asks (nil: at the thread's row).
    func threadRowMenu(_ id: ProjectThreadsModel.RowID, anchor: NSView? = nil) -> NSMenu? {
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch id {
        case .live(let key):
            guard let chat = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) else { return nil }
            let ref = ObjectIdentifier(chat)
            menu.addAction("Open", "aere.menu.thread.open") { [weak self] in self?.openProjectThread(ref) }
            menu.addAction("Open in a Tab", "aere.menu.thread.openInTab") { [weak self] in self?.openThreadInTab(ref) }
            menu.addAction("Rename…", "aere.menu.thread.rename") { [weak self] in self?.renameThread(ref) }
            menu.addItem(.separator())
            if ProjectCoordinator.isResolved(chat) {
                // (2026-12-16) A resolved thread shown to be read: back among the project's threads (no agent starts
                // until it's written to).
                menu.addAction("Reopen", "aere.menu.thread.reopen") { [weak chat] in
                    guard let chat else { return }
                    ProjectCoordinator.reopenIfResolved(chat)
                }
            } else {
                menu.addAction("Resolve", "aere.menu.thread.resolve") { [weak chat] in
                    guard let chat, let owner = ProjectSpaces.controller(of: chat) else { return }
                    owner.closeChat(chat, ask: true)
                }
            }
        case .saved(let key):
            guard let record = ProjectChatStore.record(key) else { return nil }
            menu.addAction("Open", "aere.menu.thread.open") { [weak self] in self?.openThreadsPanelRow(id) }
            menu.addAction("Rename…", "aere.menu.thread.rename") { [weak self] in self?.renameSavedThread(key) }
            menu.addItem(.separator())
            menu.addAction(record.resolved ? "Reopen" : "Resolve", record.resolved ? "aere.menu.thread.reopen" : "aere.menu.thread.resolve") {
                guard var record = ProjectChatStore.record(key) else { return }
                record.resolved.toggle()
                record.resolvedNote = nil
                ProjectChatStore.save(record)
                ProjectSpaces.changed()
            }
        }
        // (Agent experience PR B) An in-place confirm, then 8 s to undo.
        let key: UUID = switch id { case .live(let key), .saved(let key): key }
        menu.addAction("Delete Thread…", "aere.menu.thread.delete") { [weak self, weak anchor] in
            self?.deleteThread(key, anchor: anchor ?? self?.projectDeskStorage?.threadsPanel.rowView(for: id))
        }
        Self.lastProjectMenu = menu
        return menu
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

    /// Rename… on a live thread: opened in the panel, its title in place.
    func renameThread(_ key: ObjectIdentifier) {
        openProjectThread(key)
        guard let desk = projectDeskStorage, projectPageThread.map(ObjectIdentifier.init) == key else { return }
        desk.layoutSubtreeIfNeeded()
        desk.threadsPanel.threadBar.beginRename()
    }

    /// Rename… on a thread asleep since a restart: its saved title.
    func renameSavedThread(_ key: UUID) {
        guard let record = ProjectChatStore.record(key) else { return }
        if let answer = Self.testRenameAnswer {
            if let name = answer(record.title ?? "") { saveRecordTitle(key, name) }
            return
        }
        guard !isTesting, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Rename thread"
        let field = NSTextField(string: record.title ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self.saveRecordTitle(key, field.stringValue) }
        }
    }

    /// (Tests) What the Rename thread sheet answers (nil: Cancel).
    static var testRenameAnswer: ((String) -> String?)?

    private func saveRecordTitle(_ key: UUID, _ name: String) {
        let line = AgentAttentionCaption.singleLine(name, limit: 80)
        guard !line.isEmpty, var record = ProjectChatStore.record(key) else { return }
        record.title = line
        ProjectChatStore.save(record)
        ProjectSpaces.changed()
    }

    // MARK: Folders

    func pickProjectFolders(multiple: Bool = true, _ done: @escaping ([URL]) -> Void) {
        if let pick = Self.testPickedFolders { return done(pick()) }
        guard !isTesting, let window else { return }
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.allowsMultipleSelection = multiple
        open.prompt = multiple ? "Add" : "Use This Folder"
        open.message = multiple ? "Pick the folders agents may work in." : "Where is this folder now?"
        open.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            let urls = open.urls
            MainActor.assumeIsolated { done(urls) }
        }
    }

    /// Adds folders to the open project (a git folder gets each thread its own copy).
    func addProjectFolders(_ urls: [URL]) {
        guard let id = openProjectID else { return }
        let paths = urls.map { $0.standardizedFileURL }.filter { AgentWorkplaceMemory.isFolder($0.path) }
        guard !paths.isEmpty else { return }
        AereProjects.edit(id) { project in
            for url in paths where !project.folders.contains(where: { $0.path == url.path }) {
                project.folders.append(.init(path: url.path, mode: .inPlace, isGit: false))
            }
        }
        // Git folders: their own copy per thread, once known.
        Task { @MainActor in
            for url in paths {
                guard case .project = await AgentWorktrees.kind(of: url) else { continue }
                AereProjects.edit(id) { project in
                    guard let index = project.folders.firstIndex(where: { $0.path == url.path }), !project.folders[index].isGit else { return }
                    project.folders[index].isGit = true
                    project.folders[index].mode = .ownCopy
                }
            }
        }
    }
}
