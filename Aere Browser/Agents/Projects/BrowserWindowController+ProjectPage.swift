//
//  BrowserWindowController+ProjectPage.swift
//  Aere Browser
//
//  (Agent experience PR A, 2026-12-15) The window's side of a project's page (design.md "The project page"): its
//  56 pt header (the project menu, the Needs you pill, the panel button), the right panel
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
        desk.relayDrawer.onClose = { [weak desk] in desk?.closeRelayDrawer() }
        desk.relayDrawer.onToggleAttached = { [weak self] entryIDs, open in
            guard let self, self.hasAgentPaneController else { return }
            self.agentPaneController.view?.transcript.toggleRelayAttached(entryIDs, open: open)
        }
        desk.relayDrawer.onOpenCard = { [weak self] card in
            guard let self, self.hasAgentPaneController else { return }
            self.agentPaneController.cardAction(card, "open")
        }
        desk.relayDrawer.onOpenThread = { [weak self] key in
            guard let self else { return }
            if let thread = ProjectSpaces.allChats.first(where: { $0.projectKey == key && $0.phase != .closed }) {
                self.openProjectThread(ObjectIdentifier(thread))
            } else if let project = self.openProjectID,
                      ProjectDeletion.shownRecords(in: project).contains(where: { $0.key == key }) {
                self.openThreadsPanelRow(.saved(key))
            }
        }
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
        panel.availableAgents = { [weak self] in
            let ready = ProjectSpaces.availableKinds
            // (The one picked for threads also when it isn't set up any more: Start says so, instead of another taking its place.)
            let picked = self?.openProject.flatMap { ProjectModels.pickedThreadAgent(in: $0.id) }
            return AgentThreadCommand.aliases.map(\.kind).filter { $0 == picked || ready?.contains($0) ?? true }
        }
        // The one its settings say, as for the coordinator's threads.
        panel.defaultAgent = { [weak self] in self?.openProject.flatMap { ProjectModels.threadAgent(of: $0) } ?? AgentPaneLastAgent.load() }
        panel.rowMenu = { [weak self] id in self?.threadRowMenu(id) }
        panel.keyboard.keys = { [weak self, weak panel] target in
            switch target {
            case .thread(let id): self?.threadRowKeys(id) ?? ItemRowKeys()
            case .artifact(let id): ItemRowKeys(open: { self?.openArtifact(id) }, rename: { self?.beginArtifactRename(id, at: panel?.view(for: target)) },
                                                delete: { self?.deleteArtifact(id) })
            }
        }
        panel.onOpenURL = { [weak self] url in self?.openTab(url: url, inBackground: false) }
        panel.onNotice = { [weak self] text in self?.rootView.pageNotice.show(text, kind: .saved) }
        panel.onEscape = { [weak self] in
            guard let self, self.hasAgentPaneController else { return }
            self.agentPaneController.focusComposer()
        }
        panel.preferredWidth = { [weak desk] in desk?.wantedPanelWidth ?? ProjectThreadsPanel.defaultWidth }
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
        panel.artifactMenu = { [weak self] id, card in self?.artifactCardMenu(id, card: card) }
        panel.popUpMenu = { [weak self] menu, view in self?.popUpProjectMenu(menu, from: view) }
        let context = panel.context.actions
        wireProjectSettings(context)
        wireProjectMemory(context)
        wireProjectPlugins(context)
        wireProjectTools(context)
        wireProjectModels(context)
        wireProjectSignIn(context)
        wireProjectSkills(context)
        wireProjectInstructions(context)
        wireProjectSharedTools(context)
        wireProjectChanges(context)
        wireProjectAgentItems(context)
        context.onAddFolder = { [weak self] in self?.pickProjectFolders { urls in self?.addProjectFolders(urls) } }
        context.onAddFolders = { [weak self] urls in self?.addProjectFolders(urls) }
        context.onRemoveFolder = { [weak self] index in self?.removeProjectFolder(at: index) }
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
            guard let self, let id = self.openProjectID else { return }
            let before = ProjectCoordinator.allowedKinds(in: id)
            guard before.contains(kind) else { return }
            let wasPhoneScoped = ProjectCoordinator.phoneScopedRules(in: id).contains(kind)
            self.removedRules[id, default: .init()].note(kind, in: before)
            ProjectCoordinator.revoke(kind, in: id)
            self.refreshProjectDesk()
            ItemUndoToast.show("Agents ask again: \(ProjectCoordinator.kindName(kind))", in: self.window, failure: "The project is gone") { [weak self] in
                guard AereProjects.project(id) != nil else { return false }
                let now = ProjectCoordinator.allowedKinds(in: id)
                ProjectCoordinator.allow(kind, in: id, at: self?.removedRules[id]?.place(of: kind, in: now), phoneScoped: wasPhoneScoped)
                self?.refreshProjectDesk()
                return true
            }
        }
        desk.archivedStrip.onUnarchive = { [weak self] in self?.unarchiveOpenProject() }
    }

    // MARK: State

    /// The window shows a project's page (its header and panel).
    var showsProjectPage: Bool {
        !isShowingRemoteProject && openProjectID != nil && projectDeskStorage?.showsThreads == true && showsProjectDesk && projectDeskStorage?.superview != nil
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
        // (Not while the page is still opening: they may have been opened with it.)
        if let settings = projectSettingsCard, settings.model.project != openProjectID { closeProjectSettings() }
        guard let project = openProject, shown.map({ $0.projectSpaceID == project.id }) ?? true else {
            desk.showsThreads = false
            if openProjectID == nil, desk.pageProjectID != nil {
                desk.closeViewer()
                desk.closeRelayDrawer()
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
            desk.closeRelayDrawer()
            desk.pageProjectID = project.id
            desk.threadsPanel.closeNewThreadCard()
            desk.threadsPanel.select(desk.savedTabs[project.id] ?? .threads)
            desk.threadsPanel.setQuery(desk.savedQueries[project.id] ?? "")
        }
        let thread = hasAgentPaneController ? agentPaneController.panelThread : nil
        let model = ProjectThreadsModel.build(for: project.id, shown: thread)
        desk.threadsPanel.apply(model)
        model.askForPullStates()
        desk.showsThreads = true
        desk.threadsPanel.showThread(thread == nil ? nil : agentPaneController.threadPane?.view,
                                     thread.map { .init(kind: $0.choice.kind, title: ProjectSpaces.title(of: $0), threadID: ProjectSpaces.threadID(of: $0)) })
        if let thread {
            desk.threadsPanel.threadBar.showUsage(thread.usage)
            desk.threadsPanel.threadBar.machineChip.show(thread.projectKey)
            if thread.isOnScreen() { thread.markSeen(isLook: false) }
        }
        desk.isArchived = project.isArchived
        desk.header.apply(.init(projectName: project.name, icon: project.icon, needsYou: model.needsYouCount,
                                panelShown: desk.panelWanted))
        // (Inkwell review) A chat that already reported its usage shows its ring as soon as the page shows it.
        desk.header.usageButton.show(shown?.usage)
        desk.header.machineChip.show(shown?.projectKey)
        let settings = projectSettingsCard
        guard desk.threadsPanel.tab == .context || settings != nil else { return }
        let context = contextModel(for: project)
        if desk.threadsPanel.tab == .context { desk.threadsPanel.context.apply(context) }
        settings?.apply(context)
    }

    // MARK: Relay Drawer (a19 Option A)

    func openRelayDrawer(
        _ run: CoordinatorRelay.Run,
        chat: ObjectIdentifier?,
        leadEntryID: Int,
        cardsByHandoffID: [Int: AgentPaneCard] = [:],
        attachedEntriesByHandoffID: [Int: [Int]] = [:]
    ) {
        projectDesk.showRelayDrawer(
            run,
            chat: chat,
            leadEntryID: leadEntryID,
            cardsByHandoffID: cardsByHandoffID,
            attachedEntriesByHandoffID: attachedEntriesByHandoffID
        )
    }

    func refreshRelayDrawer(
        chat: ObjectIdentifier?,
        activeRuns: [Int: (run: CoordinatorRelay.Run, cards: [Int: AgentPaneCard], attached: [Int: [Int]])]
    ) {
        projectDesk.refreshRelayDrawer(chat: chat, activeRuns: activeRuns)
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
        let memory = ProjectMemoryTool.items(for: project.id)
        let missing = Set(project.folders.map(\.path).filter(ProjectFolderPresence.isMissing))
        return .init(project: project.id, name: project.name, icon: project.icon, isMuted: ProjectSpaces.isMuted(project.id), instructions: ProjectInstructions.text(in: project.id),
                     plugins: ProjectPlugins.plugins(in: project.id).map { ProjectContextView.PluginItem($0, in: project.id) },
                     // (A plugin's tools are in its row.)
                     tools: ProjectKit.tools(in: project.id).filter { $0.plugin == nil }.map { ProjectContextView.ToolItem($0) },
                     agents: project.isArchived ? .init() : ProjectAgentItems.look(), leftOut: ProjectSharedTools.leftOut(in: project.id),
                     skills: ProjectSkills.skills(in: project.id), folders: project.folders,
                     missing: missing,
                     folderDates: ProjectFolderPresence.dates.filter { date in project.folders.contains { $0.path == date.key } },
                     models: projectModelRows(for: project),
                     modelSummary: ProjectModels.summary(for: project),
                     allowed: ProjectCoordinator.allowedKinds(in: project.id).map { .init(kind: $0, name: ProjectCoordinator.kindName($0)) },
                     agentsMay: ProjectChanges.rule(in: project.id), changes: ProjectChanges.listed(in: project.id),
                     about: about, isArchived: project.isArchived,
                     memory: memory, tidy: tidyLine(project.id, memory: memory))
    }

    /// (Project memory, part 3) The background tidy's line: shown once the project has notes (or was tidied before).
    private func tidyLine(_ project: UUID, memory: [ProjectContextView.MemoryItem]) -> ProjectContextView.TidyLine? {
        let hasNotes = memory.contains { !$0.isIndex }
        let status = ProjectMemoryTidy.status(for: project, hasNotes: hasNotes)
        guard hasNotes || status.canUndo || status.isRunning else { return nil }
        return .init(line: status.line, canUndo: status.canUndo, isRunning: status.isRunning, needsRule: status.needsRule,
                     canTidyNow: status.canTidyNow, isOn: status.isOn)
    }

    // MARK: The panel

    /// ⌥⌘P and the header's panel button: the panel shows or hides (kept per window).
    func toggleProjectPanel() {
        guard let desk = projectDeskStorage, showsProjectPage else { return }
        desk.settling { toggleProjectPanel(desk) }
    }

    private func toggleProjectPanel(_ desk: ProjectDeskView) {
        if desk.viewer != nil {
            desk.panelOverViewer.toggle()  // (PR C) over the artifact; the window's own setting stays
        } else {
            desk.panelShown.toggle()
            AereSettings.shared.defaults.set(desk.panelShown, forKey: Self.panelShownKey)
        }
        // (Review) Hidden, it no longer fills the page: it comes back beside the chat.
        let uncovers = !desk.panelWanted && desk.isPanelExpanded
        if uncovers { desk.isPanelExpanded = false }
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
        desk.settling {
            desk.isPanelExpanded = expanded
            refreshProjectDesk()
        }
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
        desk.settling {
            // (One change in the panel, from what it showed to the thread.)
            desk.threadsPanel.swapping(toward: 1) {
                desk.threadsPanel.select(.threads)
                bringUpPanel(desk)
                refreshProjectDesk()
            }
            desk.layoutSubtreeIfNeeded()
        }
    }

    /// The panel shows, over an artifact or beside the chat.
    private func bringUpPanel(_ desk: ProjectDeskView) {
        if desk.viewer != nil {
            desk.panelOverViewer = true
        } else if !desk.panelShown {
            desk.panelShown = true
            AereSettings.shared.defaults.set(true, forKey: Self.panelShownKey)
        }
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

    /// "+5 more" on the "While you were away" card: the panel's list of threads (an open thread steps aside).
    func showThreadsList() {
        guard let desk = projectDeskStorage, showsProjectPage else { return }
        leavePanelThread()
        desk.threadsPanel.select(.threads)
        showProjectPanel()
    }

    /// ⌥⌘F: the panel (shown first) and its search field.
    func focusThreadSearch() {
        guard let desk = projectDeskStorage, showsProjectPage else { return }
        showProjectPanel()
        desk.layoutSubtreeIfNeeded()
        desk.threadsPanel.focusSearch()
    }

    /// "Change in Context": the panel's Context tab.
    /// (Also while the page is still opening: the tab is chosen now and shows with the page.)
    func showProjectContext() {
        guard let desk = projectDeskStorage, openProjectID != nil else { return }
        desk.settling {
            bringUpPanel(desk)
            if let id = openProjectID { desk.savedTabs[id] = .context }
            desk.threadsPanel.select(.context)
            refreshProjectDesk()
        }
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
        if desk.threadsPanel.tab == .context, desk.threadsPanel.context.escapeInSearch() { return true }
        if artifactViewerEscape() { return true }
        if designTakesEscape { return false }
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
                // (Play-test, #2353) The words aren't lost: they are back in the card.
                if self.openProjectID == project.id { self.projectDeskStorage?.threadsPanel.returnNewThread(kind, task: task) }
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

    // MARK: Folders

    /// The folder leaves the project at once, with Undo. The folder itself is never touched.
    private func removeProjectFolder(at index: Int) {
        guard let id = openProjectID, let folders = AereProjects.project(id)?.folders, folders.indices.contains(index) else { return }
        let folder = folders[index]
        removedFolders[id, default: .init()].note(folder.path, in: folders.map(\.path))
        AereProjects.edit(id) { $0.folders.remove(at: index) }
        ItemUndoToast.show("Removed \(folder.name) from the project", in: window, failure: "The project is gone") { [weak self] in
            guard let now = AereProjects.project(id)?.folders else { return false }
            guard !now.contains(where: { $0.path == folder.path }) else { return true }  // added again meanwhile
            let place = self?.removedFolders[id]?.place(of: folder.path, in: now.map(\.path)) ?? now.count
            AereProjects.edit(id) { $0.folders.insert(folder, at: min(place, $0.folders.count)) }
            return true
        }
    }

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

    /// Builds a project folder entry with synchronous git detection so a thread started right after adding
    /// a git folder gets its own copy instead of working in the real checkout.
    static func initialProjectFolder(for url: URL) -> AereProject.Folder {
        let isGit = AgentWorktrees.projectTopSync(of: url) != nil
        return .init(path: url.path, mode: isGit ? .ownCopy : .inPlace, isGit: isGit)
    }

    /// Adds folders to the open project (a git folder gets each thread its own copy).
    func addProjectFolders(_ urls: [URL]) {
        guard let id = openProjectID else { return }
        let paths = urls.map { $0.standardizedFileURL }.filter { AgentWorkplaceMemory.isFolder($0.path) }
        guard !paths.isEmpty else { return }
        var needsGitCheck: [URL] = []
        AereProjects.edit(id) { project in
            for url in paths where !project.folders.contains(where: { $0.path == url.path }) {
                let entry = Self.initialProjectFolder(for: url)
                project.folders.append(entry)
                if !entry.isGit { needsGitCheck.append(url) }
            }
        }
        guard !needsGitCheck.isEmpty else { return }
        // Fallback confirmation via git for folders without an obvious `.git` ancestor (e.g. GIT_DIR).
        Task { @MainActor in
            for url in needsGitCheck {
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
