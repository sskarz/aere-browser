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
                BrowserWindowController.testProjectFolderPanelResult = nil
                controller.workspace.setProjectFolder(original, folder: nil)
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

        // The + by the Space dots offers it, where Spaces are made.
        controller.showNewMenu()
        let item = try XCTUnwrap(driver.findView(identifier: "aere.menu.newProject", in: window) as? NSButton)
        BrowserWindowController.testProjectFolderPanelResult = folder
        item.performClick(nil)
        _ = await waitUntil(timeout: 2) { controller.currentSpace.projectFolder == folder }
        XCTAssertEqual(controller.workspace.spaces.count, spacesBefore + 1, "a new Space for the folder")
        XCTAssertEqual(controller.currentSpace.name, "aere-site", "named after the folder")
        XCTAssertEqual(controller.currentSpace.projectFolder, folder)
        XCTAssertEqual(controller.projectSide, .agents, "a new project opens on Agents")
        window.layoutIfNeeded()

        // The first screen says what to do: one card, no empty headings, no "Needs you" pill, a quiet Lead link.
        let sidebar = controller.rootView.sidebar
        let section = sidebar.projectSection
        XCTAssertFalse(section.isHidden)
        XCTAssertTrue(sidebar.pinnedSection.isHidden, "the Agents side lists no tabs")
        XCTAssertFalse(section.firstRunCard.isHidden, "the first-run card")
        XCTAssertNotNil(driver.findView(identifier: "aere.project.empty", in: window))
        XCTAssertTrue(section.inboxButton.isHidden, "nothing needs you: no pill")
        XCTAssertFalse(section.addLeadButton.isHidden, "Add a Lead is a quiet link")
        let dot = try XCTUnwrap(sidebar.spaceDots.first { $0.entry.id == controller.currentSpace.id })
        XCTAssertTrue(dot.entry.isProject, "its dot carries the folder mark")
        await paneSnapshot(window, "project-front-door-first-run-light")
        await paneSnapshot(window, "project-front-door-first-run-dark")

        // The same folder again shows the project it already has (no second Space).
        let project = controller.currentSpace.id
        controller.switchToSpace(try XCTUnwrap(controller.workspace.spaces.first { $0.id != project }).id)
        controller.newProjectFromFolder()
        XCTAssertEqual(controller.workspace.spaces.count, spacesBefore + 1)
        _ = await waitUntil(timeout: 3) { controller.currentSpaceID == project }
        XCTAssertEqual(controller.currentSpaceID, project)
    }

    func testTheCommandBarOffersProjectRows() {
        let one = UUID(), two = UUID()
        CommandBarSuggestion.projectSpaceIDs = [two]
        addTeardownBlock { MainActor.assumeIsolated { CommandBarSuggestion.projectSpaceIDs = [] } }
        let rows = CommandBarSuggestion.suggestions(for: "project", entries: [], spaces: [(one, "Work"), (two, "aere-site")], history: [],
                                                    searchTemplate: "https://duckduckgo.com/?q=%s",
                                                    commands: [.newProject, .makeProject])
        XCTAssertEqual(rows.first?.action, .command(.newProject), "a new project from a folder comes first")
        XCTAssertTrue(rows.contains { $0.action == .command(.makeProject) })
        let go = try? XCTUnwrap(rows.first { $0.action == .switchSpace(two) })
        XCTAssertEqual(go?.subtitle, "Go to project")
        XCTAssertFalse(rows.contains { $0.action == .switchSpace(one) }, "only projects for \"project\"")

        // "@claude …" outside a project also offers to start a project for the task.
        let agent = AgentThreadCommand.rows(for: "@claude fix the hero on mobile", inProject: false) ?? []
        XCTAssertEqual(agent.map(\.action), [.startThread(.claude, task: "fix the hero on mobile"),
                                             .startThreadInNewProject(.claude, task: "fix the hero on mobile")])
        XCTAssertEqual(agent.last?.title, "Start a project for this task…")
        XCTAssertEqual(AgentThreadCommand.rows(for: "@claude fix it", inProject: true)?.count, 1, "not inside a project")
    }

    func testAFolderDroppedOnASpaceDotMakesThatSpaceAProject() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("dropped-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        // A dropped folder that isn't a folder (an app) or two folders are not offered.
        let board = NSPasteboard(name: .init("aere.test.\(UUID().uuidString)"))
        board.clearContents()
        board.writeObjects([folder as NSURL])
        XCTAssertEqual(SidebarView.projectFolder(in: board), folder)
        board.clearContents()
        board.writeObjects([folder as NSURL, folder.deletingLastPathComponent() as NSURL])
        XCTAssertNil(SidebarView.projectFolder(in: board))

        XCTAssertTrue(controller.dropProjectFolder(folder, on: space.id))
        XCTAssertEqual(space.projectFolder, folder, "the dot's Space became the project")
        window.layoutIfNeeded()
        // Dropped anywhere else (or on a project's dot): a new project Space.
        let other = try makePlainFolder("other-site")
        let count = controller.workspace.spaces.count
        XCTAssertTrue(controller.dropProjectFolder(other, on: space.id))
        XCTAssertEqual(controller.workspace.spaces.count, count + 1)
        XCTAssertEqual(controller.currentSpace.projectFolder, other)
        // (Play-test) A folder that already has its project: the hint says so, and the drop goes there (no second one).
        XCTAssertEqual(controller.rootView.sidebar.projectSpaceName(folder, nil), space.name)
        XCTAssertNil(controller.rootView.sidebar.projectSpaceName(try makePlainFolder("fresh-site"), nil))
        let spaces = controller.workspace.spaces.count
        XCTAssertTrue(controller.dropProjectFolder(folder, on: nil))
        XCTAssertEqual(controller.workspace.spaces.count, spaces, "no second project for the same folder")
        XCTAssertEqual(controller.currentSpace.id, space.id, "the drop went to the folder's project")
        // Making another Space that folder's project is refused too.
        let plain = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Plain"), theme: .paper,
                                                         profileID: space.profileID)
        controller.makeProject(plain.id, folder: folder)
        ProjectSides.set(.agents, for: plain.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        XCTAssertNil(plain.projectFolder)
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
        controller.makeProject(space.id, folder: try makePlainFolder("tabs-site"))
        XCTAssertEqual(controller.projectSide, .tabs, "its tabs stay in front")
        let empty = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Empty"), theme: .paper,
                                                         profileID: space.profileID)
        controller.makeProject(empty.id, folder: try makePlainFolder("empty-site"))
        XCTAssertEqual(ProjectSides.side(of: empty.id), .agents, "nothing to hide: Agents first")

        controller.agentTabsFolderExpanded = true
        controller.switchToSpace(empty.id)
        XCTAssertFalse(controller.agentTabsFolderExpanded, "each Space has its own folder state")
        controller.switchToSpace(space.id)
        XCTAssertTrue(controller.agentTabsFolderExpanded)
    }

    // MARK: Flip side

    func testTheSwitchFlipsBetweenTabsAndAgentsAndEachSpaceRemembers() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("flip-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        let space = controller.currentSpace
        controller.makeProject(space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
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
        XCTAssertTrue(sidebar.projectSection.threadRows.isEmpty, "no threads on the Tabs side")
        await paneSnapshot(window, "project-flip-tabs-side-light")

        // The switch's Agents half flips back; another Space keeps its own side.
        let agentsHalf = try XCTUnwrap(driver.findView(identifier: "aere.project.side.agents", in: window))
        paneClick(agentsHalf, in: window)
        XCTAssertEqual(controller.projectSide, .agents)
        XCTAssertEqual(ProjectSides.side(of: space.id), .agents)
        controller.setProjectSide(.tabs)
        let plain = try controller.workspace.createSpace(name: "Plain flip", theme: .blue)
        controller.switchToSpace(plain.id)
        XCTAssertNil(controller.projectSide, "an ordinary Space has no sides")
        controller.flipProjectSide()  // says what ⌘J is for; nothing else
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
        controller.makeProject(space.id, folder: folder)
        ProjectSides.set(.agents, for: space.id)  // (a Space with tabs keeps its Tabs side when it becomes a project)
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        let chat = try XCTUnwrap(panes.chat)
        XCTAssertEqual(chat.projectSpaceID, space.id)
        try await paneSend("Fix the hero image", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let tab = try await projectAgentTab(chat)
        _ = await waitUntil(timeout: 2) { controller.rootView.sidebar.projectSection.threadRows.count == 1 }

        // Picking the thread on the Agents side: its chat fills the window, its page sits in the column beside it.
        panes.putAway(animated: false)
        let row = try XCTUnwrap(driver.findView(identifier: "aere.project.thread.0", in: window))
        XCTAssertTrue((row.accessibilityHelp() ?? "").hasSuffix("· 1 tab"), row.accessibilityHelp() ?? "")
        paneClick(row, in: window)
        _ = await waitUntil(timeout: 3) { controller.isShowingAgentChat }
        XCTAssertTrue(panes.isDesk, "shown as the Agents side's desk")
        XCTAssertNil(AereSettings.shared.defaults.string(forKey: AgentPaneController.placementKey), "where the pane opens is unchanged")
        let desk = try XCTUnwrap(controller.rootView.container.hostedEasel as? ProjectDeskView)
        XCTAssertEqual(desk.tabs.map(\.id), [tab.id])
        window.layoutIfNeeded()
        let deskTab = try XCTUnwrap(driver.findView(identifier: "aere.project.deskTab.\(tab.id.uuidString)", in: window))
        await paneSnapshot(window, "project-flip-desk-light")
        await paneSnapshot(window, "project-flip-desk-dark")

        // A click on it shows that page (still the Agents side); the thread's row brings the chat back.
        paneClick(deskTab, in: window)
        _ = await waitUntil(timeout: 2) { controller.selectedItemID == tab.id && !controller.isShowingAgentChat }
        XCTAssertEqual(controller.projectSide, .agents, "an agent's page keeps the Agents side")
        paneClick(try XCTUnwrap(driver.findView(identifier: "aere.project.thread.0", in: window)), in: window)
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

    func testTheTabsSideCountsWhatWaitsAndAnswersIt() async throws {
        let rig = paneRig()
        let folder = try makePlainFolder("answer-site")
        let (controller, window) = try paneWindow()
        frontDoorCleanup(controller)
        let space = controller.currentSpace
        controller.makeProject(space.id, folder: folder)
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
        XCTAssertTrue(section.inboxButton.isHidden, "the switch carries the count on the Tabs side")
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
}
