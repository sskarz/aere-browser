//
//  BrowserWindowController+ProjectSides.swift
//  Aere Browser
//
//  (Project Spaces "Flip side", 2026-12-13) A window's side of the Tabs | Agents switch: flipping (the switch, ⌘J,
//  the answer card), the Tabs side's "Agent tabs" folder, and the desk (a thread's chat filling the page card with the
//  pages its agent opened beside it) on the Agents side. See ProjectSides.swift.
//

import AppKit
import Foundation

extension BrowserWindowController {
    /// The side the current Space shows (nil: a private window, or Agents switched off). (Agents redesign PR 3) Every
    /// Space has both sides now: its tabs, and the profile's projects and chats.
    var projectSide: ProjectSide? {
        guard !isIncognito, AereSettings.shared.agentsEnabled else { return nil }
        return ProjectSides.side(of: currentSpace.id)
    }

    /// (PR 3) The project the current Space's Agents side has open (nil: none, or it was archived or removed).
    var openProject: AereProject? {
        guard !isIncognito, AereSettings.shared.agentsEnabled,
              let project = AereProjects.project(AereProjects.openProject(in: currentSpace.id)),
              !project.isArchived, project.profileID == currentSpace.profileID else { return nil }
        return project
    }

    var openProjectID: UUID? { openProject?.id }

    /// (PR 3) Opens `id`'s page on the Agents side (nil: the plain new chat): the chat box for its next thread, its
    /// threads under its row.
    func openProjectPage(_ id: UUID?) {
        guard projectSide != nil else { return }
        AereProjects.setOpenProject(id, in: currentSpace.id)
        if projectSide == .tabs { ProjectSides.set(.agents, for: currentSpace.id) }
        let pane = agentPaneController
        pane.openAsDesk()
        pane.projectContextChanged()
        // (Agents redesign PR 4) A project's page is its coordinator chat.
        if let project = openProject { pane.showCoordinator(of: project) } else { pane.openForNewChat(animated: false) }
        pane.focusComposer()
        reloadSidebar()
        refreshSelection()
    }

    /// Shows `side` of the current Space. Leaving the Agents side puts its chat away (it keeps working); (PR 3) the
    /// Agents side fills the window with the chat in front, or the open project's page.
    func setProjectSide(_ side: ProjectSide) {
        guard projectSide != nil else { return }
        let space = currentSpace.id
        ProjectSides.set(side, for: space)
        if side == .tabs {
            if hasAgentPaneController { agentPaneController.leaveDesk() }
            // A tab of the thread in front stays in front (it is now in the open "Agent tabs" folder).
            if let selectedItemID, ProjectSpaces.chat(owningTab: selectedItemID) != nil { agentTabsFolderExpanded = true }
        } else {
            let pane = agentPaneController
            pane.openAsDesk()
            if pane.chat == nil { pane.openForNewChat(animated: false) }
        }
        reloadSidebar()
        refreshSelection()
    }

    /// ⌘J (and View ▸ Show Tabs or Agents): the other side of the Space.
    func flipProjectSide() {
        guard let side = projectSide else {
            if !isIncognito {
                rootView.pageNotice.show("Agents are switched off. Turn them on in Settings ▸ AI Agents.", kind: .saved)
            }
            return
        }
        setProjectSide(side == .tabs ? .agents : .tabs)
    }

    /// A tab of the person's own is about to show (a new tab, a link, the Command Bar, ⌘1…9): on a project's Agents
    /// side the Tabs side comes to the front, where that tab is listed. An agent's tab keeps the Agents side.
    func showTabsSide(forOwnTab id: UUID) {
        guard projectSide == .agents, ProjectSpaces.chat(owningTab: id) == nil else { return }
        setProjectSide(.tabs)
    }

    // MARK: The Tabs side's "Agent tabs" folder

    /// The folder row and (when open) the agent tabs under it, for the Tabs side's Today. None when no agent opened a tab.
    func agentTabsFolderRows(for space: Space) -> [SidebarContent.PinnedRow] {
        let (ids, _) = ProjectSpaces.agentTabs(for: space, in: self)
        guard !ids.isEmpty else { return [] }
        // (Review) That Space's own state: the swipe preview builds a neighbouring Space's rows too.
        let expanded = agentTabsFolderOpenIn.contains(space.id)
        var folder = SidebarContent.PinnedRow(id: agentTabsFolderRowID, kind: .folder(name: "Agent tabs", isExpanded: expanded),
                                              depth: 0)
        // (Play-test) Short, so the name never gets cut off in a narrow sidebar.
        folder.detail = ids.count == 1 ? "1 tab" : "\(ids.count) tabs"
        folder.isVirtual = true
        var rows = [folder]
        guard expanded else { return rows }
        for id in ids {
            guard let item = workspace.items[id], let tab = workspace.tab(for: item) else { continue }
            rows.append(.init(id: id, kind: .tab(tab), depth: 1))
        }
        return rows
    }

    func toggleAgentTabsFolder() {
        agentTabsFolderExpanded.toggle()
        reloadSidebar()
    }

    // MARK: The desk (Agents side)

    var projectDesk: ProjectDeskView {
        if let projectDeskStorage { return projectDeskStorage }
        let desk = ProjectDeskView()
        desk.onSelectTab = { [weak self] id in self?.selectTab(id: id) }
        desk.threadsPanel.onOpen = { [weak self] id in self?.openThreadsPanelRow(id) }
        desk.threadsPanel.onBack = { [weak self] in self?.openProjectPage(self?.openProjectID) }
        desk.threadsPanel.onNewThread = { [weak self] in self?.newProjectThread() }
        projectDeskStorage = desk
        return desk
    }

    /// The Agents side shows and the chat fills the window.
    var showsProjectDesk: Bool {
        guard projectSide == .agents, hasAgentPaneController else { return false }
        return agentPaneController.isDesk
    }

    /// The pages the shown chat's agent opened ("Pages it opened").
    func projectDeskTabs() -> [ProjectSectionModel.Tab] {
        guard hasAgentPaneController, let chat = agentPaneController.chat else { return [] }
        return ProjectSpaces.tabsOf(chat, space: currentSpace, in: self)
    }

    /// The project changed (a thread opened a tab, a title changed): the desk's column follows.
    func refreshProjectDesk() {
        guard let desk = projectDeskStorage, desk.superview != nil else { return }
        desk.apply(tabs: projectDeskTabs())
        // (PR 4) The threads panel: beside the open project's coordinator chat and its threads.
        let shown = hasAgentPaneController ? agentPaneController.chat : nil
        if let project = openProject, shown.map({ $0.projectSpaceID == project.id }) ?? true {
            desk.threadsPanel.apply(ProjectThreadsModel.build(for: project.id, shown: shown))
            desk.showsThreads = true
        } else {
            desk.showsThreads = false
        }
    }

    /// Opens the pane where a project wants it: on the Agents side the chat fills the window (the desk); elsewhere the
    /// pane opens as the person placed it.
    func openAgentPaneForProject() {
        let pane = agentPaneController
        if projectSide == .agents {
            pane.openAsDesk()
        } else if !pane.isOpen {
            pane.open(animated: true)
        }
    }
}
