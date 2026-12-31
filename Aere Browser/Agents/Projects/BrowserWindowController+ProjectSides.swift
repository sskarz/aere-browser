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

    /// (PR 3) The project the current Space's Agents side has open (nil: none, or it was removed). (Agent experience PR A)
    /// An archived one stays open, readable, with "Archived · Unarchive" and its composer off.
    var openProject: AereProject? { openProject(in: currentSpace) }

    /// (2026-12-17) The project `space`'s Agents side has open (the next Space's sidebar preview asks for its own).
    func openProject(in space: Space) -> AereProject? {
        guard !isIncognito, AereSettings.shared.agentsEnabled,
              let project = AereProjects.project(AereProjects.openProject(in: space.id)),
              project.profileID == space.profileID else { return nil }
        return project
    }

    var openProjectID: UUID? { openProject?.id }

    /// (2026-12-22) The open project while the Agents side shows. A Space remembers its open project on the Tabs side too;
    /// there "@agent" starts a plain chat, never a thread of a project that isn't on screen. (The pane has its own, stricter
    /// `AgentPaneController.currentProject`: it can be beside a page while the Space is on its Agents side.)
    var projectInFront: AereProject? { projectSide == .agents ? openProject : nil }

    /// (PR 3) Opens `id`'s page on the Agents side (nil: the plain new chat): the chat box for its next thread, its
    /// threads under its row.
    func openProjectPage(_ id: UUID?) {
        guard projectSide != nil else { return }
        // One project's page fades over the next one's.
        if id == openProjectID { showProjectPage(id) } else { rootView.container.fading { projectDesk.changingPage { showProjectPage(id) } } }
    }

    private func showProjectPage(_ id: UUID?) {
        leaveRemoteProject()
        AereProjects.setOpenProject(id, in: currentSpace.id)
        if id != nil { MachineFolds.unfold(MachineFolds.thisMac) }
        if projectSide == .tabs { ProjectSides.set(.agents, for: currentSpace.id) }
        let pane = agentPaneController
        pane.openAsDesk()
        setProjectPanelExpanded(false)  // its page is the coordinator's chat, with the panel beside it
        pane.projectContextChanged()
        // (Agents redesign PR 4) A project's page is its coordinator chat.
        if let project = openProject { pane.showCoordinator(of: project) } else { pane.openForNewChat(animated: false) }
        pane.focusComposer()
        reloadSidebar()
        // (Opened from the Tabs side, the list can still be far down the chats.)
        if let id, let row = rootView.sidebar.projectSection.row(for: .project(id)) { row.scrollToVisible(row.bounds) }
        refreshSelection()
    }

    /// Shows `side` of the current Space. Leaving the Agents side puts its chat away (it keeps working); (PR 3) the
    /// Agents side fills the window with the chat in front, or the open project's page.
    /// `arriving`: its Space just came on screen, on this side.
    func setProjectSide(_ side: ProjectSide, arriving: Bool = false) {
        guard projectSide != nil else { return }
        let space = currentSpace.id
        // (Your Machines) ⌘J and back shows another Mac's project again.
        let remoteOpen = side == .agents && remote.space == space ? remote.open : nil
        defer { if let remoteOpen { openRemote(remoteOpen) } }
        ProjectSides.set(side, for: space)
        if side == .tabs {
            if hasAgentPaneController { agentPaneController.leaveDesk() }
            // A tab of the thread in front stays in front (it is now in the open "Agent tabs" folder).
            if let selectedItemID, ProjectSpaces.agentTabs(for: currentSpace, in: self).ids.contains(selectedItemID) {
                agentTabsFolderExpanded = true
            }
        } else {
            let pane = agentPaneController
            if openProject == nil, arriving || pane.opensOwnChat(in: currentSpace) {
                pane.openAsDesk(for: currentSpace)
            } else {
                pane.openAsDesk()
                if openProject == nil { pane.chat?.usedInSpace = space }  // it went over: this Space's from now on
            }
            showOpenProjectOnAgentsSide()
        }
        reloadSidebar()
        refreshSelection()
        if arriving, remoteOpen == nil { typeOnInChat() }
    }

    /// The current Space is being left: whether one of its chats has the keyboard.
    func noteChatTypedIn() {
        chatsTypedIn[currentSpaceID] = hasAgentPaneController ? agentPaneController.typedIn : nil
    }

    /// (2026-12-29) The Space is back on screen with its chat: typing goes on in the message box it was in. (The pane made for
    /// it shows its chat only after it took the card's place, too late for the keyboard it was given there.) Not when
    /// something outside the card has the keyboard.
    func typeOnInChat() {
        guard let typedIn = chatsTypedIn.removeValue(forKey: currentSpaceID), hasAgentPaneController, let window,
              rootView.overlay == nil, !privateLock.isLocked else { return }
        // (In the card: a page of the Space just left, or the box of a chat that came up on the way here.)
        let holder = window.firstResponder as? NSView
        if window.firstResponder === window || holder?.isDescendant(of: rootView.container) ?? true {
            agentPaneController.typeOn(in: typedIn)
        }
    }

    /// (2026-12-16, "coordinator like Claude Projects") The Agents side shows what its sidebar has selected: with a project
    /// open, that project's page (its coordinator chat; a thread that was on screen goes to the panel), never the last plain
    /// chat with the project's row lit; with none, the plain chats (the chat on screen, or a new chat box).
    func showOpenProjectOnAgentsSide() {
        guard projectSide == .agents, hasAgentPaneController else { return }
        let pane = agentPaneController
        if let project = openProject {
            // "@agent" is starting a thread here, or + asked for one: that one shows, not the coordinator first.
            if let chat = pane.chat, pane.belongsInPanel(chat), !chat.isNewChat {
                pane.showInPanel(chat)
            } else if pane.chat?.projectSpaceID != project.id {
                if pane.isStartPending || pane.threadBoxRequested { pane.select(nil) } else { pane.returnToCoordinator(of: project) }
            }
        } else if pane.chat == nil, pane.chatOnItsWay == nil {
            pane.openForNewChat(animated: false)
        }
        refreshProjectDesk()
    }

    /// The window an agent works in behind the person's shows its tabs, and never starts a chat of its own.
    var opensOnAgentsPage: Bool { opensOnAgentsPage(currentSpace) }

    func opensOnAgentsPage(_ space: Space) -> Bool {
        showsAgentsPage(space) && !AgentSessionManager.shared.windows.isAgentWindow(self)
    }

    /// (2026-12-16) Aere opened, a new window, or another Space: on the Agents side the open project's page comes up, or
    /// (2026-12-24) with none the chat the Space had last, else a new one (it used to be a web page, or the start page,
    /// beside the list of chats). On the next turn of the run loop: a switch that goes on to show a tab (a link, a search
    /// result) shows that tab instead.
    func showAgentsPageSoon() {
        guard opensOnAgentsPage else { return }
        projectPageRequests += 1
        let request = projectPageRequests, space = currentSpace.id, selected = selectedItemID
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingWindow, self.projectPageRequests == request,
                      self.currentSpace.id == space, self.selectedItemID == selected,
                      self.opensOnAgentsPage, !self.isShowingAgentChat else { return }
                self.setProjectSide(.agents, arriving: true)
            }
        }
    }

    /// (2026-12-17, no pop-in) A Space slide has landed and nothing goes on to show a tab: the agents' page comes up in
    /// the landing frame, not a turn later (one frame of the Space's selected tab in between).
    func showAgentsPageNow() {
        guard opensOnAgentsPage, !isShowingAgentChat else { return }
        projectPageRequests += 1  // what `showAgentsPageSoon` queued is done here
        setProjectSide(.agents, arriving: true)
    }

    /// (2026-12-16) A chat came on screen on the Agents side: the sidebar's selection follows it. A plain chat (or another
    /// project's thread) shown while a project is open closes that project here (or opens the other one), so the lit row
    /// is always the page on screen, and a project's row always opens its page.
    func agentsSideFollows(_ chat: AgentPaneChat) {
        guard !isIncognito, projectSide == .agents, hasAgentPaneController, agentPaneController.isDesk,
              agentPaneController.chat === chat else { return }
        let wanted = chat.projectSpaceID.flatMap { AereProjects.project($0) }
            .flatMap { $0.profileID == currentSpace.profileID ? $0.id : nil }
        guard wanted != openProjectID else { return }
        AereProjects.setOpenProject(wanted, in: currentSpace.id)
        if wanted != nil { MachineFolds.unfold(MachineFolds.thisMac) }
        // At once, so the header and panel never lag the chat by a frame.
        reloadSidebar()
        refreshProjectDesk()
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

    /// The folder row and (when open) the agent tabs under it (`ids`, `ProjectSpaces.agentTabs`), for the Tabs side's Today.
    /// None when no agent opened a tab.
    func agentTabsFolderRows(_ ids: [UUID], in space: Space) -> [SidebarContent.PinnedRow] {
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

    /// The selection moved to an agent's tab by any path (the tab in front closed, a Space came back): the folder opens, so
    /// the selected row is in sight. Also when the selected tab itself goes into the folder (unpinned, out of a folder of
    /// the person's). Only then: the person can close the folder over the selected tab.
    func openAgentTabsFolderForNewSelection() {
        guard projectSide == .tabs, let selected = selectedItemID else { return }
        let inFolder = ProjectSpaces.agentTabs(for: currentSpace, in: self).ids.contains(selected) ? selected : nil
        guard agentTabsFolderLastSelection[currentSpaceID] != inFolder else { return }
        agentTabsFolderLastSelection[currentSpaceID] = inFolder
        if inFolder != nil { agentTabsFolderExpanded = true }
    }

    /// Tab `id` was just moved out of Pinned, Favorites or a folder: when that put it in the closed "Agent tabs" folder, the
    /// folder opens, so the tab doesn't seem to be gone.
    func openAgentTabsFolder(ifHolding id: UUID) {
        guard projectSide == .tabs, !agentTabsFolderExpanded,
              ProjectSpaces.agentTabs(for: currentSpace, in: self).ids.contains(id) else { return }
        agentTabsFolderExpanded = true
        reloadSidebar()
    }

    /// An agent's tab dropped loose in Today would stay in the "Agent tabs" folder, so that drop isn't offered. Pinned,
    /// Favorites, a folder of the person's and another Space take it. So does another window on the same Space (`foreign`):
    /// the tab goes to the front there, in the folder.
    func staysInAgentTabs(_ id: UUID, droppedOn target: SidebarDropTarget, foreign: Bool) -> Bool {
        guard !foreign else { return false }
        let isLoose: Bool = switch target {
        case .section(let section, _): section == .today
        case .before(let anchor), .after(let anchor):
            workspace.items[anchor].map { $0.section == .today && $0.parentID == nil } ?? false
        case .intoFolder, .space: false
        }
        return isLoose && ProjectSpaces.agentTabs(for: currentSpace, in: self).ids.contains(id)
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
        desk.onCloseTab = { [weak self] id in
            guard let self else { return }
            self.closeTab(id: id)
            self.refreshProjectDesk()
        }
        wireProjectPage(desk)
        wireTerminal(desk)
        projectDeskStorage = desk
        return desk
    }

    /// The Agents side shows and the chat fills the window.
    var showsProjectDesk: Bool {
        guard projectSide == .agents, hasAgentPaneController else { return false }
        return agentPaneController.isDesk
    }

    /// The pages the shown chat's agent opened ("Pages it opened"): the thread open in the panel's ("Pages t2 opened"), else
    /// the chat side's.
    func projectDeskTabs() -> [ProjectSectionModel.Tab] {
        guard hasAgentPaneController, let chat = projectPageThread ?? agentPaneController.chat else { return [] }
        return ProjectSpaces.tabsOf(chat, space: currentSpace, in: self)
    }

    /// The project changed (a thread opened a tab, a title changed): the desk's column and compact toggle follow.
    func refreshProjectDesk() {
        guard let desk = projectDeskStorage, desk.superview != nil else { return }
        let activeChat = projectPageThread ?? (hasAgentPaneController ? agentPaneController.chat : nil)
        let owner = projectPageThread.flatMap { ProjectSpaces.threadID(of: $0) }
        let chatKey = activeChat?.projectKey
        let tabs = projectDeskTabs()
        let isWorking = activeChat.map { $0.isBusy || $0.isWorkingInBackground } ?? false
        let cancels = activeChat?.cancelCount
        let ownerChanged = desk.columnChatKey != chatKey || desk.columnOwner != owner || desk.pageProjectID != openProjectID
        let stopPressed = !ownerChanged && (cancels ?? 0) > (desk.lastCancelCount ?? 0)
        let turnJustEnded = !ownerChanged && desk.lastOwnerWasWorking && !isWorking
        let wasShowing = desk.showsColumn
        desk.columnChatKey = chatKey
        desk.columnOwner = owner
        desk.lastOwnerWasWorking = isWorking
        desk.lastCancelCount = cancels
        if ownerChanged {
            desk.apply(tabs: tabs)
            desk.setColumnExpanded(false, animated: false)
        } else if stopPressed && wasShowing {
            desk.settling {
                desk.apply(tabs: tabs)
                desk.setColumnExpanded(false, animated: false)
            }
        } else if (turnJustEnded && wasShowing && !desk.columnUserOpened) || (tabs.isEmpty && wasShowing) {
            desk.settling {
                desk.apply(tabs: tabs)
                if turnJustEnded && !desk.columnUserOpened { desk.setColumnExpanded(false, animated: false) }
            }
        } else {
            desk.apply(tabs: tabs)
        }
        // (PR A) The page's header and panel: beside the open project's coordinator chat and its threads.
        if desk.pageProjectID == openProjectID { refreshProjectPage(desk) } else { desk.changingPage { refreshProjectPage(desk) } }
        if hasAgentPaneController {
            agentPaneController.refreshProjectPage()
            agentPaneController.threadPane?.refreshProjectPage()
        }
        refreshTerminal(desk)
    }
}
