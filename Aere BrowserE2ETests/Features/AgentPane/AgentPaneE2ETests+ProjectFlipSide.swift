@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Project Spaces "Front door" + "Flip side", 2026-12-13) Making a project where people already make things (the +
/// menu, the File menu, the Command Bar, a folder dropped on the sidebar), an empty project that says what to do (no
/// "Needs you" pill or empty headings), and the Tabs | Agents switch: each side remembered per Space, a new project on
/// Agents, agent tabs tucked into one "Agent tabs" folder on the Tabs side, a thread's chat filling the window with its
/// tabs beside it, and a red count plus an answer card while something waits.
extension AgentPaneE2ETests {
    private func frontDoorCleanup(_ controller: BrowserWindowController) {
        let original = controller.currentSpace.id
        let before = Set(controller.workspace.spaces.map(\.id))
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.spaceSlide.finishNow()
                ProjectSpaces.resetForTests()
                paneRemoveProject(controller, original)
                controller.switchToSpace(original)
                for space in controller.workspace.spaces where !before.contains(space.id) {
                    try? controller.workspace.deleteSpace(space.id)
                }
            }
        }
    }

    private func projectAgentTab(_ chat: AgentPaneChat) async throws -> WebKitTab {
        let id = try XCTUnwrap(chat.openSessionID)
        let session = try XCTUnwrap(AgentSessionManager.shared.sessions[id])
        _ = try await session.navigate(fixtureURL("/pane/agent").absoluteString, tab: nil, newTab: true)
        let tab = try XCTUnwrap(session.liveTabs.last)
        _ = await waitUntil(timeout: 10) { tab.state.title == "Agent Work" && tab.state.isLoading == false }
        return tab
    }

    // MARK: Front door

    func testNewProjectFromAFolderOpensOnItsAgentsSide() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("aere-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let spacesBefore = controller.workspace.spaces.count
        var made: [UUID] = []
        addTeardownBlock { MainActor.assumeIsolated { made.forEach { paneRemoveProject(controller, $0) } } }
        // (PR 3) The sheet isn't shown under tests: it answers with the folders it was opened with.
        BrowserWindowController.testNewProjectAnswer = { folders in
            ProjectSheetResult(name: "aere-site", icon: .stamp(.leaf, .moss), folders: folders.map { self.paneFolder($0) }, coordinator: nil)
        }
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testNewProjectAnswer = nil } }

        // The + by the Space dots offers it, where Spaces are made.
        controller.showNewMenu()
        let item = try XCTUnwrap(driver.findView(identifier: "aere.menu.newProject", in: window) as? NSButton)
        item.performClick(nil)
        let project = try XCTUnwrap(controller.openProject)
        made.append(project.id)
        XCTAssertEqual(controller.workspace.spaces.count, spacesBefore, "(PR 3) a project is no longer a Space")
        XCTAssertEqual(project.name, "aere-site")
        XCTAssertEqual(project.folders, [])
        XCTAssertEqual(controller.projectSide, .agents, "a new project opens on Agents")
        window.layoutIfNeeded()

        // (PR 97 review) The sidebar shows only the project's row; the first screen is its coordinator chat.
        let sidebar = controller.rootView.sidebar
        let section = sidebar.projectSection
        XCTAssertFalse(section.isHidden)
        XCTAssertTrue(sidebar.pinnedSection.isHidden, "the Agents side lists no tabs")
        XCTAssertNil(driver.findView(identifier: "aere.project.addLead", in: window), "(PR 4) no Lead: the page is the coordinator chat")
        await paneSnapshot(window, "project-front-door-first-run-light")
        await paneSnapshot(window, "project-front-door-first-run-dark")

        // A folder dropped on the sidebar makes a project that works in it; the same folder again opens that one.
        XCTAssertTrue(controller.dropProjectFolder(folder, on: nil))
        let second = try XCTUnwrap(controller.openProject)
        made.append(second.id)
        XCTAssertEqual(second.folders.map(\.url), [folder])
        controller.openProjectPage(nil)
        XCTAssertTrue(controller.dropProjectFolder(folder, on: nil))
        XCTAssertEqual(controller.openProjectID, second.id, "no second project for the same folder")
        XCTAssertEqual(AereProjects.list(profileID: controller.currentSpace.profileID).filter { $0.name == "aere-site" }.count, 2)
    }

    func testAFolderDroppedOnTheSidebarMakesAProject() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("dropped-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        var made: [UUID] = []
        addTeardownBlock { MainActor.assumeIsolated { made.forEach { paneRemoveProject(controller, $0) } } }
        BrowserWindowController.testNewProjectAnswer = { folders in
            ProjectSheetResult(name: "dropped", icon: .stamp(.star, .ink), folders: folders.map { self.paneFolder($0) }, coordinator: nil)
        }
        addTeardownBlock { MainActor.assumeIsolated { BrowserWindowController.testNewProjectAnswer = nil } }
        // A dropped folder that isn't a folder (an app) or two folders are not offered.
        let board = NSPasteboard(name: .init("aere.test.\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects([folder as NSURL])
        XCTAssertEqual(SidebarView.projectFolder(in: board), folder)
        board.clearContents()
        board.writeObjects([folder as NSURL, folder.deletingLastPathComponent() as NSURL])
        XCTAssertNil(SidebarView.projectFolder(in: board))

        let count = controller.workspace.spaces.count
        XCTAssertTrue(controller.dropProjectFolder(folder, on: space.id))
        let project = try XCTUnwrap(controller.openProject)
        made.append(project.id)
        XCTAssertEqual(project.folders.map(\.url), [folder])
        XCTAssertEqual(controller.workspace.spaces.count, count, "no new Space")
        window.layoutIfNeeded()
        // (Play-test) A folder that already has its project: the hint says so, and the drop goes there (no second one).
        XCTAssertEqual(controller.rootView.sidebar.projectSpaceName(folder, nil), "dropped")
        XCTAssertNil(controller.rootView.sidebar.projectSpaceName(try makePlainFolder("fresh-site"), nil))
        controller.openProjectPage(nil)
        XCTAssertTrue(controller.dropProjectFolder(folder, on: nil))
        XCTAssertEqual(controller.openProjectID, project.id, "the drop went to the folder's project")
    }

    /// (Play-test) A fresh `git init` (no commits) has nothing to copy: its threads work in the folder itself. A project
    /// with a commit still gets its own copy.
    func testAGitFolderWithNoCommitsWorksInTheFolderItself() async throws {
        let fresh = try makePlainFolder("fresh-git")
        try git(["init", "-q", "-b", "main"], in: fresh)
        try "hello\n".write(to: fresh.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let fresh_ = await ProjectSpaces.workplaceSaying(for: fresh)
        XCTAssertEqual(fresh_.place.mode, .sameFolder, "no commits: nothing to copy")
        XCTAssertEqual(fresh_.notice, ProjectSpaces.worksInPlaceNotice, "and the person is told it works right in the folder")
        let asked = await ProjectSpaces.workplaceSaying(for: fresh, ownCopy: false)
        XCTAssertNil(asked.notice, "asked to work in the folder: nothing to say")
        let project = try makeGitProject("committed-git")
        let projectPlace = await ProjectSpaces.workplace(for: project)
        XCTAssertEqual(projectPlace.mode, .ownCopy, "a project with a commit gets its own copy")
    }

    /// (Beta 26 review) A Space that has tabs keeps showing them when it becomes a project; an empty one opens on
    /// Agents. The "Agent tabs" folder's open state belongs to each Space.
    func testMakingASpaceWithTabsAProjectKeepsItsTabsSide() async throws {
        _ = paneRig()
        let (controller, _) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        _ = controller.openTab(url: nil)  // a tab of its own
        paneMakeProject(controller, space.id, folder: try makePlainFolder("tabs-site"))
        XCTAssertEqual(controller.projectSide, .tabs, "its tabs stay in front")
        let empty = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Empty"), theme: .paper,
                                                         profileID: space.profileID)
        paneMakeProject(controller, empty.id, folder: try makePlainFolder("empty-site"))
        XCTAssertEqual(ProjectSides.side(of: empty.id), .agents, "nothing to hide: Agents first")

        controller.agentTabsFolderExpanded = true
        controller.switchToSpace(empty.id)
        XCTAssertFalse(controller.agentTabsFolderExpanded, "each Space has its own folder state")
        controller.switchToSpace(space.id)
        XCTAssertTrue(controller.agentTabsFolderExpanded)
    }

    // MARK: Flip side

    /// Bug class (#2416): with the Tabs | Agents switch above the list, every drop in Pinned landed about a row too low, so
    /// nothing could go into a folder by pointing at it.
    func testADropInPinnedLandsWhereThePointerIsBelowTheSwitch() async throws {
        _ = paneRig()
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        let first = controller.workspace.newFolder(in: space, name: "First")
        let second = controller.workspace.newFolder(in: space, name: "Second")
        paneMakeProject(controller, space.id, folder: try makePlainFolder("drop-site"))
        controller.setProjectSide(.tabs)  // a Space without tabs of its own opens on its Agents side
        let sidebar = controller.rootView.sidebar
        _ = await waitUntil(timeout: 3) { sidebar.pinnedRows.count == 2 && !sidebar.projectSection.isHidden }
        window.layoutIfNeeded()
        XCTAssertGreaterThan(sidebar.pinnedSection.frame.minY, 0, "the switch is above it")
        for (row, folder) in zip(sidebar.pinnedRows, [first, second].sorted { $0.sortOrder < $1.sortOrder }) {
            let middle = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            XCTAssertEqual(sidebar.dropTarget(atWindowPoint: middle)?.0, .intoFolder(folder.id, index: nil), folder.title)
        }
    }

    func testTheSwitchFlipsBetweenTabsAndAgentsAndEachSpaceRemembers() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("flip-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        // A Space with tabs keeps its Tabs side when it becomes a project: the switch brings Agents in front (at once).
        XCTAssertEqual(controller.projectSide, .tabs)
        controller.setProjectSide(.agents)
        window.layoutIfNeeded()
        let sidebar = controller.rootView.sidebar
        XCTAssertEqual(controller.projectSide, .agents)
        XCTAssertEqual(driver.findView(identifier: "aere.project.side", in: window)?.accessibilityValue() as? String, "agents")
        XCTAssertTrue(sidebar.todaySection.isHidden)

        // ⌘J flips to the person's own tabs (as a real key equivalent).
        XCTAssertTrue(driver.sendKeyEquivalent(characters: "j", modifierFlags: [.command], keyCode: 38, in: window))
        window.layoutIfNeeded()
        XCTAssertEqual(controller.projectSide, .tabs)
        XCTAssertFalse(sidebar.todaySection.isHidden)
        XCTAssertTrue(sidebar.rows.contains { $0.tab === mine }, "the person's tab is on the Tabs side")
        XCTAssertNil(driver.findView(identifier: "aere.project.thread.0", in: window), "no threads on the Tabs side")
        await paneSnapshot(window, "project-flip-tabs-side-light")

        // The switch's Agents half flips back; another Space keeps its own side.
        let agentsHalf = try XCTUnwrap(driver.findView(identifier: "aere.project.side.agents", in: window))
        paneClick(agentsHalf, in: window)
        XCTAssertEqual(controller.projectSide, .agents)
        XCTAssertEqual(ProjectSides.side(of: space.id), .agents)
        controller.setProjectSide(.tabs)
        let plain = try controller.workspace.createSpace(name: "Plain flip", theme: .blue)
        controller.switchToSpace(plain.id)
        // (PR 3) Every Space has both sides; each remembers its own.
        XCTAssertEqual(controller.projectSide, .tabs, "an ordinary Space starts on its tabs")
        controller.flipProjectSide()
        XCTAssertEqual(controller.projectSide, .agents)
        controller.switchToSpace(space.id)
        XCTAssertEqual(controller.projectSide, .tabs, "remembered per Space")

        // A new tab of the person's own on the Agents side brings the Tabs side forward.
        controller.setProjectSide(.agents)
        controller.openTab(url: fixtureURL("/pane/page"))
        XCTAssertEqual(controller.projectSide, .tabs)
    }

    func testAThreadFillsTheWindowWithItsTabsAndTheTabsSideFoldsThemAway() async throws {
        let rig = paneRig()
        let folder = try makePlainFolder("desk-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        controller.agentPaneController.threadBoxRequested = true  // (PR 4) the page is the coordinator; + asks for a thread
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.projectSpaceID, space.id)
        try await paneSend("Fix the hero image", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let tab = try await projectAgentTab(chat)
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.model?.threads.count == 1 }

        // Opening the thread (from the threads panel): its chat fills the window; pages start collapsed behind a compact chip.
        panes.putAway(animated: false)
        controller.openProjectThread(ObjectIdentifier(chat))
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(panes.isDesk, "shown as the Agents side's desk")
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPaneController.placementKey), "where the pane opens is unchanged")
        let desk = try XCTUnwrap(controller.rootView.container.hostedEasel as? ProjectDeskView)
        XCTAssertEqual(desk.tabs.map(\.id), [tab.id])
        window.layoutIfNeeded()
        XCTAssertFalse(desk.showsColumn, "a single opened page must not permanently hijack a right-hand column")
        XCTAssertTrue(desk.column.isHidden)
        XCTAssertTrue(desk.showsPagesChip)
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.project.deskTabsToggle", in: window))
        XCTAssertFalse(toggle.isHidden)
        paneClick(toggle, in: window)
        window.layoutIfNeeded()
        XCTAssertTrue(desk.showsColumn)
        let deskTab = try XCTUnwrap(driver.findView(identifier: "aere.project.deskTab.\(tab.id.uuidString)", in: window))
        let closeButton = try XCTUnwrap(driver.findView(identifier: "aere.project.tabClose.\(tab.id.uuidString)", in: window))
        XCTAssertFalse(closeButton.isHidden, "desk rows expose a close button so users can dismiss agent-opened pages")
        await paneSnapshot(window, "project-flip-desk-light")
        await paneSnapshot(window, "project-flip-desk-dark")

        // A click on it shows that page (still the Agents side); the thread's row brings the chat back.
        paneClick(deskTab, in: window)
        _ = await waitUntil(timeout: 2) { controller.selectedItemID == tab.id && !controller.isShowingAgentChat }
        XCTAssertEqual(controller.projectSide, .agents, "an agent's page keeps the Agents side")
        controller.openProjectThread(ObjectIdentifier(chat))
        _ = await waitUntil(timeout: 2) { controller.isShowingAgentChat }

        // The Tabs side: the chat goes away (it keeps working), the agent's tab sits in one "Agent tabs" folder.
        controller.setProjectSide(.tabs)
        XCTAssertFalse(controller.isShowingAgentChat)
        XCTAssertFalse(panes.isOpen)
        XCTAssertTrue(panes.chats.contains { $0 === chat }, "the thread goes on")
        window.layoutIfNeeded()
        let folderRow = try XCTUnwrap(driver.findView(identifier: "aere.project.agentTabsFolder", in: window))
        XCTAssertEqual(folderRow.accessibilityHelp(), "1 tab")
        XCTAssertEqual(controller.selectedItemID, tab.id, "the agent's page that was in front stays in front")
        XCTAssertTrue(controller.rootView.sidebar.rows.contains { $0.tab.id == tab.id }, "so the folder opened to show it")
        await paneSnapshot(window, "project-flip-agent-tabs-folder-light")
        paneClick(folderRow, in: window)
        window.layoutIfNeeded()
        XCTAssertFalse(controller.rootView.sidebar.rows.contains { $0.tab.id == tab.id }, "closed, its tabs are tucked away")
        XCTAssertFalse(driver.findView(identifier: "aere.project.agentTabsFolder", in: window) == nil)
    }

    /// (2026-12-22, owner's screenshot) With "Let agents use my signed-in sessions" on, an agent's tab uses the person's own
    /// data (no `dataProfileID`). It was listed in the open "Agent tabs" folder and again in Today: one row view, drawn at
    /// the second place, with a row's gap under the folder. It is only in the folder; pinned, only in Pinned; and once the
    /// session ends it is the person's, in Today.
    func testASignedInAgentTabSitsOnlyInTheAgentTabsFolder() async throws {
        let rig = paneRig()
        AereSettings.shared.setAgentsUseSignedInSessions(false)
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsUseSignedInSessions(false) }
        let folder = try makePlainFolder("signed-in-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        controller.agentPaneController.threadBoxRequested = true
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)
        try await paneSend("Set up the bot", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let first = try await projectAgentTab(chat)
        let second = try await projectAgentTab(chat)
        addTeardownBlock { @MainActor in
            for id in [first.id, second.id] where controller.workspace.items[id] != nil { controller.workspace.closeItem(id) }
        }
        XCTAssertNil(controller.workspace.items[first.id]?.dataProfileID, "on the person's own data")

        controller.setProjectSide(.tabs)
        controller.selectTab(id: first.id)
        window.layoutIfNeeded()
        let sidebar = controller.rootView.sidebar
        /// Where the lists have `id`: the depth of each row (Pinned, then Today).
        func places(_ id: UUID) -> [Int] { (sidebar.content.pinned + sidebar.content.today).filter { $0.id == id }.map(\.depth) }
        /// Every Today row sits right under the one before it.
        func expectNoGaps(file: StaticString = #filePath, line: UInt = #line) {
            let rows = sidebar.todayRows
            XCTAssertEqual(Set(rows.map(ObjectIdentifier.init)).count, rows.count, "one view per row", file: file, line: line)
            for (above, below) in zip(rows, rows.dropFirst()) {
                XCTAssertEqual(below.frame.minY - above.frame.minY, TabRowView.height + 4, accuracy: 0.5, "no gap", file: file, line: line)
            }
        }
        XCTAssertTrue(controller.agentTabsFolderExpanded)
        XCTAssertEqual(places(first.id), [1], "in the folder, not in Today too")
        XCTAssertEqual(places(second.id), [1])
        expectNoGaps()
        await paneSnapshot(window, "project-flip-agent-tabs-signed-in-light")

        // Closed over the selected tab, the folder stays closed; it opens when the selection comes back to an agent's tab.
        controller.toggleAgentTabsFolder()
        controller.reloadSidebar()
        XCTAssertEqual(places(first.id), [], "the person may close it")
        controller.openTab(url: fixtureURL("/pane/page"))
        let mine = try XCTUnwrap(controller.selectedItemID)
        controller.reloadSidebar()
        XCTAssertFalse(controller.agentTabsFolderExpanded)
        controller.closeTab(id: mine)
        let selected = try XCTUnwrap(controller.selectedItemID)
        XCTAssertTrue([first.id, second.id].contains(selected), "the next tab in Today is an agent's")
        XCTAssertEqual(places(selected), [1], "the tab in front is in sight")
        controller.agentTabsFolderExpanded = true
        controller.reloadSidebar()

        // Not offered loose in Today (it would stay in the folder); in a folder of the person's, it is only there.
        XCTAssertFalse(controller.rootView.sidebar.canDrop?(first.id, .section(.today, index: 0)) ?? true)
        XCTAssertTrue(controller.rootView.sidebar.canDrop?(first.id, .section(.pinned, index: nil)) ?? false)
        let own = controller.workspace.newTodayFolder(in: space, containing: first.id)
        controller.workspace.setFolderExpanded(own.id, true)
        window.layoutIfNeeded()
        XCTAssertEqual(places(first.id), [1])
        XCTAssertFalse(ProjectSpaces.agentTabs(for: space, in: controller).ids.contains(first.id))
        expectNoGaps()

        // Pinned, it has its place there.
        controller.workspace.pin(first.id)
        window.layoutIfNeeded()
        XCTAssertEqual(controller.workspace.items[first.id]?.section, .pinned)
        XCTAssertEqual(places(first.id), [0], "in Pinned, not in the folder too")
        XCTAssertEqual(places(second.id), [1])
        expectNoGaps()

        // Unpinned while selected and the folder is closed, it goes back into the folder, which opens for it.
        controller.selectTab(id: first.id)
        controller.agentTabsFolderExpanded = false
        controller.reloadSidebar()
        XCTAssertFalse(controller.agentTabsFolderExpanded, "a pinned tab in front leaves the folder closed")
        controller.workspace.unpin(first.id)
        controller.reloadSidebar()
        XCTAssertEqual(places(first.id), [1], "the tab in front is in sight")
        expectNoGaps()

        // Unpinned from its menu while the folder is closed and another tab is in front: the folder opens, as after a drag.
        controller.workspace.pin(first.id)
        controller.selectTab(id: second.id)
        controller.agentTabsFolderExpanded = false
        controller.reloadSidebar()
        window.layoutIfNeeded()
        let pinnedRow = try XCTUnwrap(sidebar.row(for: first.id))
        try press("aere.menu.unpin", in: try rightClickMenu(on: pinnedRow))
        XCTAssertTrue(controller.agentTabsFolderExpanded)
        XCTAssertEqual(places(first.id), [1])

        // The session ends: the tab on the person's data stays open, now a tab of Today.
        AgentSessionManager.shared.closeSession(try XCTUnwrap(chat.openSessionID))
        let back = await waitUntil(timeout: 3) { places(second.id) == [0] }
        XCTAssertTrue(back, "out of the folder, in Today")
        XCTAssertFalse(sidebar.content.today.contains { $0.isVirtual }, "no Agent tabs folder without agent tabs")
        window.layoutIfNeeded()
        expectNoGaps()
    }

    func testTheTabsSideCountsWhatWaitsAndAnswersIt() async throws {
        let rig = paneRig()
        let folder = try makePlainFolder("answer-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)
        try await paneSend("[ask] may I", controller: controller, window: window)
        _ = await waitUntil(timeout: 3) { chat.pendingPermission != nil }
        panes.putAway(animated: false)
        controller.setProjectSide(.tabs)
        let section = controller.rootView.sidebar.projectSection
        _ = await waitUntil(timeout: 2) { section.model?.attention != nil }
        window.layoutIfNeeded()
        XCTAssertEqual(section.sideSwitch.attention, 1)
        XCTAssertEqual(driver.findView(identifier: "aere.project.side.agents", in: window)?.accessibilityHelp(), "1 waiting for you")
        XCTAssertFalse(section.answerCard.isHidden)
        section.answerCard.layoutSubtreeIfNeeded()
        let answer = section.answerCard.answerButton
        XCTAssertGreaterThanOrEqual(answer.frame.width, answer.oneLineWidth(), "\u{201C}Answer\u{201D} stays on one line")
        await paneSnapshot(window, "project-flip-answer-card-light")

        paneClick(section.answerCard.answerButton, in: window)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertEqual(controller.projectSide, .agents)
        XCTAssertTrue(panes.chat === chat)
        // (Play-test) The question it waits on is there to answer, in the pane made again for it.
        let pane = try paneView(controller)
        _ = await waitUntil(timeout: 2) { pane.permissionCard != nil }
        XCTAssertNotNil(pane.permissionCard, "the waiting question shows with its buttons")
        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "allow")
        _ = await paneWaitTurn(controller)
    }

    /// (Findings 3 & 4) Expanding "Pages it opened" during a turn auto-collapses back to the compact chip when the turn
    /// completes normally; clicking a row's close button closes through `requestCloseTab` and collapses the desk when empty.
    func testDeskColumnAutoCollapsesOnTurnEndAndCloseRefreshesDesk() async throws {
        let rig = paneRig()
        let folder = try makePlainFolder("pages-collapse-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)
        controller.agentPaneController.threadBoxRequested = true
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)
        try await paneSend("Open docs", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let tab = try await projectAgentTab(chat)
        controller.openProjectThread(ObjectIdentifier(chat))
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }

        // Start a turn on the shown thread that pauses on permission so we can expand the column mid-turn, then finish normally.
        XCTAssertTrue(chat.send("[ask] continue", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 3) { chat.pendingPermission != nil && chat.isBusy }
        let desk = try XCTUnwrap(controller.rootView.container.hostedEasel as? ProjectDeskView)
        window.layoutIfNeeded()
        let toggle = try XCTUnwrap(driver.findView(identifier: "aere.project.deskTabsToggle", in: window))
        paneClick(toggle, in: window)
        window.layoutIfNeeded()
        XCTAssertTrue(desk.showsColumn, "column expands when user clicks the compact chip")

        chat.answerPermission(requestID: chat.pendingPermission?.id, optionID: "allow")
        let finished = await waitUntil(timeout: 5) { !chat.isBusy && chat.phase == .ready }
        XCTAssertTrue(finished)
        let autoCollapsed = await waitUntil(timeout: 3) { !desk.showsColumn && desk.showsPagesChip }
        XCTAssertTrue(autoCollapsed, "normal turn completion must auto-collapse the column back to the compact chip")

        // Expanding and closing the last page via its × button closes the tab and hides both column and chip.
        paneClick(try XCTUnwrap(driver.findView(identifier: "aere.project.deskTabsToggle", in: window)), in: window)
        window.layoutIfNeeded()
        let closeButton = try XCTUnwrap(driver.findView(identifier: "aere.project.tabClose.\(tab.id.uuidString)", in: window))
        paneClick(closeButton, in: window)
        let cleared = await waitUntil(timeout: 3) {
            controller.workspace.items[tab.id] == nil && desk.tabs.isEmpty && desk.column.isHidden && desk.pagesToggle.isHidden
        }
        XCTAssertTrue(cleared, "closing the last desk page must remove the tab and hide column + chip")
    }
}
