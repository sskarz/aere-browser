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
    /// The side the current Space shows (nil: not a project, a private window, or Agents switched off).
    var projectSide: ProjectSide? {
        guard !isIncognito, AereSettings.shared.agentsEnabled, currentSpace.projectFolder != nil else { return nil }
        return ProjectSides.side(of: currentSpace.id)
    }

    /// Shows `side` of the current project Space. Leaving the Agents side puts its thread away (it keeps working).
    func setProjectSide(_ side: ProjectSide) {
        guard projectSide != nil else { return }
        let space = currentSpace.id
        ProjectSides.set(side, for: space)
        if side == .tabs {
            if hasAgentPaneController { agentPaneController.leaveDesk() }
            // A tab of the thread in front stays in front (it is now in the open "Agent tabs" folder).
            if let selectedItemID, ProjectSpaces.chat(owningTab: selectedItemID, in: space) != nil { agentTabsFolderExpanded = true }
        }
        reloadSidebar()
        refreshSelection()
    }

    /// ⌘J (and View ▸ Show Tabs or Agents): the other side of a project Space. Elsewhere the menu item says what
    /// it's for (the key itself goes on to the page: see `perform(_:)`).
    func flipProjectSide() {
        guard let side = projectSide else {
            if !isIncognito {
                rootView.pageNotice.show("This flips a project Space between your tabs and its agents.", kind: .saved)
            }
            return
        }
        setProjectSide(side == .tabs ? .agents : .tabs)
    }

    /// A tab of the person's own is about to show (a new tab, a link, the Command Bar, ⌘1…9): on a project's Agents
    /// side the Tabs side comes to the front, where that tab is listed. An agent's tab keeps the Agents side.
    func showTabsSide(forOwnTab id: UUID) {
        guard projectSide == .agents, ProjectSpaces.chat(owningTab: id, in: currentSpace.id) == nil else { return }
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
        projectDeskStorage = desk
        return desk
    }

    /// The chat in front belongs to the project on screen and its Agents side shows.
    var showsProjectDesk: Bool {
        guard projectSide == .agents, hasAgentPaneController else { return false }
        let pane = agentPaneController
        return pane.isDesk || pane.chat?.projectSpaceID == currentSpace.id
    }

    /// The pages the shown thread's agent opened ("Pages it opened").
    func projectDeskTabs() -> [ProjectSectionModel.Tab] {
        guard hasAgentPaneController, let chat = agentPaneController.chat, chat.projectSpaceID == currentSpace.id else { return [] }
        return ProjectSpaces.tabsOf(chat, space: currentSpace, in: self)
    }

    /// The project changed (a thread opened a tab, a title changed): the desk's column follows.
    func refreshProjectDesk() {
        guard let desk = projectDeskStorage, desk.superview != nil else { return }
        desk.apply(tabs: projectDeskTabs())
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
