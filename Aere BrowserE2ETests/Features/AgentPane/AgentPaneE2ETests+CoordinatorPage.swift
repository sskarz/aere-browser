@testable import Aere_Browser
import AereAgentKit
import AppKit
import XCTest

/// (2026-12-16) A project is one page: its single coordinator chat under the project's header, with the Threads panel
/// beside it. It comes up whatever was on screen before, wherever the person keeps the agent pane, and after a switch of
/// Space; plain chats and the project never show under each other's row.
extension AgentPaneE2ETests {
    private func coordinatorPageProject(_ name: String) throws -> (BrowserWindowController, NSWindow, Space) {
        paneUseProjectChatFolder()
        let defaults = AereSettings.shared.defaults
        let shown = defaults.object(forKey: BrowserWindowController.panelShownKey)
        defaults.removeObject(forKey: BrowserWindowController.panelShownKey)
        defaults.removeObject(forKey: AgentPaneController.placementKey)
        let (controller, window) = try paneWindow()
        let space = controller.currentSpace
        paneMakeProject(controller, space.id, folder: try makePlainFolder(name), name: name)
        addTeardownBlock {
            MainActor.assumeIsolated {
                let defaults = AereSettings.shared.defaults
                defaults.removeObject(forKey: AgentPaneController.placementKey)
                defaults.set(shown, forKey: BrowserWindowController.panelShownKey)
                paneRemoveProject(controller, space.id)
                ProjectSpaces.resetForTests()
            }
        }
        return (controller, window, space)
    }

    /// The header and the Threads panel are on screen for `project`, its row is lit, and the pane's own header isn't there.
    private func assertPage(_ controller: BrowserWindowController, _ window: NSWindow, _ project: UUID, _ what: String,
                            line: UInt = #line) {
        window.layoutIfNeeded()
        XCTAssertEqual(controller.openProjectID, project, what, line: line)
        XCTAssertTrue(controller.isShowingAgentChat, what, line: line)
        XCTAssertTrue(controller.showsProjectPage, what, line: line)
        XCTAssertNotNil(driver.findView(identifier: "aere.project.header.menu", in: window), "\(what): the project's header", line: line)
        XCTAssertNotNil(driver.findView(identifier: "aere.threads.tab.threads", in: window), "\(what): the Threads panel", line: line)
        XCTAssertTrue(controller.agentPaneController.view?.placementButton.isHidden ?? false, "\(what): no pane header", line: line)
    }

    /// The bug Sanskar saw: with the chat once opened as a tab, a project was a plain chat with no header and no panel.
    func testAProjectHasItsPageWhenTheChatIsKeptAsATab() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("tab-placed")
        AereSettings.shared.defaults.set("tab", forKey: AgentPaneController.placementKey)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        assertPage(controller, window, space.id, "opened with the pane closed")
        XCTAssertEqual(AereSettings.shared.defaults.string(forKey: AgentPaneController.placementKey), "tab", "the person's placement is kept")
        await paneSnapshot(window, "coordinator-page-tab-placement-light")

        // Its row again: still the coordinator (it used to go back to the plain chats).
        controller.reloadSidebar()
        window.layoutIfNeeded()
        let row = try XCTUnwrap(controller.rootView.sidebar.projectSection.projectRows.first)
        paneClick(row, in: window)
        assertPage(controller, window, space.id, "its row pressed again")
        XCTAssertTrue(controller.agentPaneController.chat === coordinator)

        // ⌘J away and back.
        controller.setProjectSide(.tabs)
        XCTAssertFalse(controller.isShowingAgentChat)
        controller.setProjectSide(.agents)
        assertPage(controller, window, space.id, "back from the Tabs side")
        XCTAssertTrue(controller.agentPaneController.chat === coordinator)
    }

    func testAChatTabBecomesTheProjectsPageAndATabAgain() async throws {
        let rig = paneRig()
        let (controller, window, space) = try coordinatorPageProject("tab-taken")
        AereProjects.setOpenProject(nil, in: space.id)
        ProjectSides.set(.tabs, for: space.id)
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        try await paneSend("A plain question", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let plain = try XCTUnwrap(panes.chat)
        panes.openAsTab()
        XCTAssertTrue(panes.isInTab)
        XCTAssertFalse(panes.isDesk)

        _ = try await paneCoordinator(controller, space.id)
        assertPage(controller, window, space.id, "over the chat's tab")
        controller.setProjectSide(.tabs)
        window.layoutIfNeeded()
        XCTAssertFalse(controller.isShowingAgentChat, "the Tabs side shows its own page")
        XCTAssertTrue(panes.isInTab, "the chat is the person's tab again")
        XCTAssertFalse(panes.isDesk)
        XCTAssertNotNil(driver.findView(identifier: "aere.agentChatRow", in: window))
        XCTAssertTrue(panes.chat === plain, "with the chat they had in it, not the coordinator")
        XCTAssertNil(panes.view?.projectPage, "no project header on the Tabs side")
    }

    func testAPlainChatAndTheCoordinatorNeverShowUnderEachOthersRow() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window, space) = try coordinatorPageProject("one-coordinator")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController

        controller.newPlainChat()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready && panes.chat?.projectSpaceID == nil }
        try await paneSend("A plain question", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let plain = try XCTUnwrap(panes.chat)
        XCTAssertNil(controller.openProjectID, "a plain chat: no project is lit")
        XCTAssertFalse(controller.showsProjectPage)

        // (2026-12-16) The header names the plain chat (not the agent), and ending another plain chat never brings the
        // coordinator up.
        XCTAssertEqual(try paneView(controller).titleLabel.stringValue, "A plain question")
        controller.newPlainChat()
        _ = await waitUntil(timeout: 8) { panes.chat !== plain && panes.chat?.phase == .ready }
        panes.endChat()
        XCTAssertTrue(panes.chat === plain)

        // However a chat comes on screen, the sidebar follows it.
        panes.select(coordinator)
        assertPage(controller, window, space.id, "the coordinator picked in the pane")
        panes.select(plain)
        XCTAssertNil(controller.openProjectID)
        XCTAssertFalse(controller.showsProjectPage)

        // The Space still has the project open with a plain chat on screen (an older version left it so): its page wins.
        AereProjects.setOpenProject(space.id, in: space.id)
        controller.setProjectSide(.agents)
        assertPage(controller, window, space.id, "the Agents side with a project open")
        XCTAssertTrue(panes.chat === coordinator)

        // Quit and back: the same coordinator, with its history, not the plain chat.
        panes.close(animated: false)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        controller.openProjectPage(space.id)
        // (2026-12-16) It rests until written to: no agent starts for the page.
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .resting }
        let back = try XCTUnwrap(panes.chat)
        XCTAssertEqual(back.projectKey, coordinator.projectKey)
        XCTAssertTrue(back.entries.contains { if case .user(let text, _) = $0.kind { text == "Remember the plan" } else { false } })
        assertPage(controller, window, space.id, "reopened")
    }

    func testEndingAThreadGoesBackToTheCoordinator() async throws {
        let rig = paneRig()
        let (controller, window, space) = try coordinatorPageProject("ended-thread")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let choice = try XCTUnwrap(panes.readyChoices.first)
        let thread = try XCTUnwrap(panes.startChat(choice, workplace: AgentChatWorkplace.none, project: AgentProjectStart(spaceID: space.id)))
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        // A plain chat next to it in the window's list: it used to be shown next.
        let plain = try XCTUnwrap(panes.startChat(choice, workplace: AgentChatWorkplace.none, firstMessage: ("Hello", nil), shows: false))
        _ = await waitUntil(timeout: 8) { plain.phase == .ready }
        XCTAssertTrue(panes.panelThread === thread)
        assertPage(controller, window, space.id, "a thread")
        panes.closeChat(thread, ask: false)
        XCTAssertNil(panes.panelThread)
        XCTAssertTrue(panes.chat === coordinator)
        assertPage(controller, window, space.id, "after the thread ended")
        _ = rig
    }

    func testSwitchingToASpaceWithAProjectOpenShowsItsPageUnlessATabIsShown() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("space-page")
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let other = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Other"), theme: .blue,
                                                         profileID: controller.currentSpace.profileID)
        controller.switchToSpace(other.id)
        XCTAssertFalse(controller.isShowingAgentChat)
        controller.switchToSpace(space.id)
        _ = await waitUntil(timeout: 3) { controller.showsProjectPage }
        assertPage(controller, window, space.id, "back in the project's Space")
        XCTAssertTrue(controller.agentPaneController.chat === coordinator)

        // A switch made to show a tab shows the tab, on the Tabs side.
        controller.switchToSpace(other.id)
        controller.switchToSpace(space.id)
        controller.showTabsSide(forOwnTab: mine.id)
        controller.selectTab(id: mine.id)
        let cameBack = await waitUntil(timeout: 0.5) { controller.isShowingAgentChat }
        XCTAssertFalse(cameBack)
        XCTAssertEqual(controller.projectSide, .tabs)

        // A window's first look (Aere opened on the Agents side).
        ProjectSides.set(.agents, for: space.id)
        XCTAssertFalse(controller.isShowingAgentChat)
        controller.showedFirstProjectPage = false
        controller.showFirstProjectPageIfKnown()
        _ = await waitUntil(timeout: 3) { controller.showsProjectPage }
        assertPage(controller, window, space.id, "Aere opened on a project")
    }

    func testClosingTheProjectsPageUnlightsIt() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("closed-page")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        // ⇧⌘A puts the page away with its side.
        XCTAssertTrue(panePressShortcut(in: window))
        XCTAssertEqual(controller.projectSide, .tabs)
        XCTAssertFalse(controller.isShowingAgentChat)
        // ⌘W closes the project, as the header's × does; the coordinator goes on.
        controller.openProjectPage(space.id)
        XCTAssertTrue(controller.perform(.closeTab))
        XCTAssertNil(controller.openProjectID)
        XCTAssertFalse(controller.showsProjectPage)
        XCTAssertTrue(controller.agentPaneController.chats.contains { $0 === coordinator })
    }

    // MARK: What the review found

    /// ⌘J there and back with a chat beside the page: the same chat is beside it again.
    func testTheChatBesideThePageComesBackAfterTheProjectsPage() async throws {
        let rig = paneRig()
        let (controller, window, space) = try coordinatorPageProject("side-chat-back")
        AereProjects.setOpenProject(nil, in: space.id)
        ProjectSides.set(.tabs, for: space.id)
        _ = try await paneOpenChat(rig, in: controller, window: window)
        let panes = controller.agentPaneController
        try await paneSend("A plain question", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let plain = try XCTUnwrap(panes.chat)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        for _ in 0..<2 {
            assertPage(controller, window, space.id, "the Agents side")
            XCTAssertTrue(panes.chat === coordinator)
            controller.setProjectSide(.tabs)
            XCTAssertTrue(panes.isOpen)
            XCTAssertFalse(panes.isInTab, "beside the page again")
            XCTAssertTrue(panes.chat === plain)
            XCTAssertEqual(try paneView(controller).titleLabel.stringValue, "A plain question", "the header names it")
            controller.setProjectSide(.agents)
        }
    }

    /// A tab asked for by name in a Space that is on its Agents side (⌃Tab, a notification): that tab, not the project.
    func testATabRevealedFromAnotherSpaceIsNotCoveredByTheProjectsPage() async throws {
        _ = paneRig()
        let (controller, _, space) = try coordinatorPageProject("reveal")
        let mine = try await openTabAndWait(fixtureURL("/pane/page"))
        _ = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let other = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Other"), theme: .blue,
                                                         profileID: controller.currentSpace.profileID)
        controller.switchToSpace(other.id)
        XCTAssertEqual(ProjectSides.side(of: space.id), .agents)
        XCTAssertTrue(controller.reveal(itemID: mine.id))
        let covered = await waitUntil(timeout: 0.5) { controller.isShowingAgentChat }
        XCTAssertFalse(covered)
        XCTAssertEqual(controller.selectedItemID, mine.id)
        XCTAssertEqual(controller.projectSide, .tabs)
    }

    /// The project is closed while its next thread is still being prepared: it stays closed.
    func testAThreadBeingPreparedNeverOpensAClosedProjectAgain() async throws {
        _ = paneRig()
        let (controller, _, space) = try coordinatorPageProject("closed-meanwhile")
        _ = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let choice = try XCTUnwrap(panes.readyChoices.first)
        panes.threadBoxRequested = true
        panes.select(nil)
        panes.startChat(choice, isNewChatBox: true)
        XCTAssertTrue(panes.isStartPending, "the folder is being looked at")
        AereProjects.setOpenProject(nil, in: space.id)
        _ = await waitUntil(timeout: 8) { !panes.isStartPending && panes.chat?.phase == .ready }
        XCTAssertNil(controller.openProjectID)
        XCTAssertNil(panes.chat?.projectSpaceID, "a plain new chat")
    }

    /// A thread deleted on its own page: the coordinator shows, not the deleted thread's last words.
    func testDeletingTheThreadOnScreenGoesBackToTheCoordinator() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("deleted-thread")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let choice = try XCTUnwrap(panes.readyChoices.first)
        let thread = try XCTUnwrap(panes.startChat(choice, workplace: AgentChatWorkplace.none, project: AgentProjectStart(spaceID: space.id)))
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        XCTAssertTrue(thread.send("Look around", context: [], contextNames: nil))
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        XCTAssertTrue(ProjectDeletion.beginThread(thread.projectKey, in: window))
        addTeardownBlock { MainActor.assumeIsolated { ProjectDeletion.finishThread(thread.projectKey) } }
        XCTAssertTrue(panes.chat === coordinator)
        assertPage(controller, window, space.id, "after the thread was deleted")
    }

    /// An archived project nobody wrote in: looking at it starts no agent.
    func testAnArchivedProjectStartsNoCoordinator() async throws {
        _ = paneRig()
        let (controller, _, space) = try coordinatorPageProject("archived")
        AereProjects.edit(space.id) { $0.isArchived = true }
        controller.openProjectPage(space.id)
        let started = await waitUntil(timeout: 1) { ProjectSpaces.coordinator(in: space.id) != nil }
        XCTAssertFalse(started)
        XCTAssertTrue(controller.showsProjectPage)
    }

    /// The same project in a second window: its page shows there too, without starting an agent of its own.
    func testASecondWindowOnTheProjectStartsNoStrayThread() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("two-windows")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let second = try XCTUnwrap(app.openBrowserWindow())
        addTeardownBlock { MainActor.assumeIsolated { second.window?.close() } }
        if second.currentSpaceID != space.id { second.switchToSpace(space.id) }
        second.setProjectSide(.agents)
        let secondWindow = try XCTUnwrap(second.window)
        let strayed = await waitUntil(timeout: 1.5) { !second.agentPaneController.chats.isEmpty }
        XCTAssertFalse(strayed, "no agent starts by itself in the second window")
        XCTAssertTrue(second.showsProjectPage)
        XCTAssertNotNil(try paneView(second).projectPage, "one header, the project's")
        XCTAssertEqual(try paneView(second).empty.title.stringValue,
                       "The coordinator is open in another window. Click the project to go there.")
        await paneSnapshot(secondWindow, "coordinator-page-second-window-light")
        XCTAssertTrue(controller.agentPaneController.chat === coordinator)
        assertPage(controller, window, space.id, "the first window keeps its page")
        // + still starts a thread there.
        second.newProjectThread()
        _ = await waitUntil(timeout: 8) { second.agentPaneController.chat?.phase == .ready }
        XCTAssertEqual(second.agentPaneController.chat?.projectSpaceID, space.id)
        XCTAssertFalse(second.agentPaneController.chat?.isCoordinator ?? true)
    }

    /// An untouched chat box beside the page: the coordinator never takes its place there after ⌘J.
    func testAnEmptyBoxBesideThePageNeverComesBackAsTheCoordinator() async throws {
        let rig = paneRig()
        let (controller, _, space) = try coordinatorPageProject("empty-box")
        AereProjects.setOpenProject(nil, in: space.id)
        ProjectSides.set(.tabs, for: space.id)
        _ = try await paneOpenChat(rig, in: controller, window: try XCTUnwrap(controller.window))
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        controller.setProjectSide(.tabs)
        XCTAssertFalse(controller.agentPaneController.isOpen, "nothing of the person's to show there")
        XCTAssertTrue(controller.agentPaneController.chats.contains { $0 === coordinator })
    }

    /// A second window with an empty chat box opens the project; then the first window, with the coordinator, lets it go.
    func testASecondWindowFollowsTheCoordinator() async throws {
        _ = paneRig()
        let (controller, _, space) = try coordinatorPageProject("follows")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let second = try XCTUnwrap(app.openBrowserWindow())
        addTeardownBlock { MainActor.assumeIsolated { second.window?.close() } }
        if second.currentSpaceID != space.id { second.switchToSpace(space.id) }
        second.newPlainChat()
        let other = second.agentPaneController
        _ = await waitUntil(timeout: 8) { other.chat?.isNewChat == true && other.chat?.phase == .ready }
        second.openProjectPage(space.id)
        let strayed = await waitUntil(timeout: 1.5) { !other.chats.isEmpty }
        XCTAssertFalse(strayed, "the empty box doesn't become a thread")
        XCTAssertTrue(try paneView(second).empty.title.stringValue.hasPrefix("The coordinator is open in another window"))
        panes.close(animated: false)  // (as closing that window does)
        // (Opened to read, it rests until it is written to: waiting for `.ready` alone always ran the whole 8 s.)
        _ = await waitUntil(timeout: 8) {
            other.chat?.isCoordinator == true && (other.chat?.phase == .resting || other.chat?.phase == .ready)
        }
        XCTAssertEqual(other.chat?.projectKey, coordinator.projectKey, "its chat carries on here")
    }

    /// Deleting a thread changes nothing in a window that wasn't showing it.
    func testDeletingAThreadLeavesOtherChatsOnScreen() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("unrelated")
        _ = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let choice = try XCTUnwrap(panes.readyChoices.first)
        let thread = try XCTUnwrap(panes.startChat(choice, workplace: AgentChatWorkplace.none,
                                                   project: AgentProjectStart(spaceID: space.id), shows: false))
        _ = await waitUntil(timeout: 8) { thread.phase == .ready }
        controller.newPlainChat()
        _ = await waitUntil(timeout: 8) { panes.chat?.projectSpaceID == nil && panes.chat?.phase == .ready }
        try await paneSend("A plain question", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        let plain = try XCTUnwrap(panes.chat)
        // Another window on this Space opened the project.
        AereProjects.setOpenProject(space.id, in: space.id)
        XCTAssertTrue(ProjectDeletion.beginThread(thread.projectKey, in: window))
        ProjectDeletion.finishThread(thread.projectKey)
        XCTAssertTrue(panes.chat === plain)
    }

    // MARK: + beside a page

    /// Sanskar's report: with a project open on the Agents side, + in the agent pane beside a web page made a thread of
    /// that project. Beside a page every new chat is a plain one; a thread starts only from the project's own page.
    func testPlusBesideAPageIsAPlainChatWhileAProjectIsOpen() async throws {
        let rig = paneRig()
        let (controller, window, space) = try coordinatorPageProject("plus-plain")
        let folder = try XCTUnwrap(AereProjects.project(space.id)?.folders.first?.url)
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        controller.setProjectSide(.tabs)
        XCTAssertEqual(controller.openProjectID, space.id, "the Space remembers its open project")
        XCTAssertFalse(controller.commandBar.agentThreadsInProjectProvider(), "\"@claude\" offers a new chat here")

        // The pane opens on a new chat of the person's, not on the coordinator the Agents side left in it.
        XCTAssertTrue(panePressShortcut(in: window))
        _ = await waitUntil(timeout: 8) { panes.chat !== coordinator && panes.chat?.phase == .ready }
        let first = try XCTUnwrap(panes.chat)
        XCTAssertFalse(panes.isInTab, "beside the page")
        XCTAssertNil(first.projectSpaceID)
        XCTAssertFalse(try paneView(controller).composer.placeholder.contains("plus-plain"))
        try await paneSend("A plain question", controller: controller, window: window)
        _ = await paneWaitTurn(controller)

        // +
        paneClick(try paneFind("aere.agentPane.newChat", in: window), in: window)
        _ = await waitUntil(timeout: 8) { panes.chat !== first && panes.chat?.phase == .ready }
        let second = try XCTUnwrap(panes.chat)
        XCTAssertFalse(second === first)
        XCTAssertNil(second.projectSpaceID, "a plain chat")
        XCTAssertNotEqual(second.workplace.folder, folder, "not in the project's folder")
        try await paneSend("Another plain question", controller: controller, window: window)
        _ = await paneWaitTurn(controller)
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty, "the project has no thread")

        // "@claude …" from the Command Bar, with the person's tabs in front.
        let clients = rig.launcher.clients.count
        controller.startAgentThread(.claude, task: "And a third")
        let sent = await waitUntil(timeout: 8) {
            rig.launcher.clients.count > clients && rig.launcher.clients.last?.prompts.count == 1 && panes.chat !== second
        }
        XCTAssertTrue(sent)
        XCTAssertNil(panes.chat?.projectSpaceID)
        XCTAssertEqual(controller.projectSide, .tabs)
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty)

        // The project's page is as it was, and its own + still starts a thread.
        controller.setProjectSide(.agents)
        assertPage(controller, window, space.id, "back on the Agents side")
        XCTAssertTrue(panes.chat === coordinator)
        controller.newProjectThread()
        _ = await waitUntil(timeout: 8) { panes.chat !== coordinator && panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.projectSpaceID, space.id)
        XCTAssertFalse(panes.chat?.isCoordinator ?? true, "a thread")
    }

    /// (Review) An empty box beside a page in one Space, then a switch to a Space on its project's page: the box became the
    /// coordinator while still beside the page, and ⌘J left it there.
    func testAnEmptyBoxCarriedToAProjectsSpaceNeverBringsItsCoordinatorBesideAPage() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("carried-box")
        ProjectSides.set(.agents, for: space.id)
        let other = try controller.workspace.createSpace(name: controller.workspace.uniqueSpaceName("Other"), theme: .blue,
                                                         profileID: controller.currentSpace.profileID)
        addTeardownBlock {
            MainActor.assumeIsolated {
                controller.switchToSpace(space.id)
                try? controller.workspace.deleteSpace(other.id)
            }
        }
        controller.switchToSpace(other.id)
        ProjectSides.set(.tabs, for: other.id)
        let panes = controller.agentPaneController
        XCTAssertTrue(panePressShortcut(in: window))
        _ = await waitUntil(timeout: 8) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        XCTAssertFalse(panes.isInTab, "beside the page")

        controller.switchToSpace(space.id)
        _ = await waitUntil(timeout: 8) { panes.isDesk && panes.chat?.isCoordinator == true }
        assertPage(controller, window, space.id, "the project's Space")
        controller.setProjectSide(.tabs)
        XCTAssertFalse(panes.isOpen && panes.chat?.projectSpaceID != nil, "no coordinator beside a page")
        if !panes.isOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready && panes.chat?.projectSpaceID == nil }
        XCTAssertNotNil(panes.chat)
        XCTAssertNil(panes.chat?.projectSpaceID)
    }

    /// (2026-12-25, review) An empty new chat in a picked folder beside a page, then the project's page and back: the line under
    /// its box said "Add folder" (the picker still had the project's), while the chat worked in the folder.
    func testANewChatsFolderIsStillSaidAfterAProjectsPage() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("Picked Folder")
        AgentPaneController.testFolderPanelResult = folder
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.testFolderPanelResult = nil } }
        let (controller, window, space) = try coordinatorPageProject("line-after-page")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        controller.setProjectSide(.tabs)
        let panes = controller.agentPaneController
        if !panes.isOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        _ = await waitUntil(timeout: 8) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        panes.chooseFolder()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready && panes.chat?.workplace.folder?.lastPathComponent == "Picked Folder" }
        let box = try XCTUnwrap(panes.chat)
        XCTAssertEqual(box.workplace.folder?.lastPathComponent, "Picked Folder")

        controller.setProjectSide(.agents)
        _ = await waitUntil(timeout: 8) { panes.isDesk && panes.chat === coordinator }
        panes.projectContextChanged()
        controller.setProjectSide(.tabs)
        _ = await waitUntil(timeout: 8) { panes.chat === box }
        XCTAssertTrue(panes.chat === box)
        XCTAssertEqual(panes.nextWorkplace.folder?.standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(try paneView(controller).workplaceButton.title, "Picked Folder")
    }

    /// A new chat beside the page in `folder`, with the project's page a ⌘J away.
    private func newChat(in folder: URL, project name: String) async throws -> (BrowserWindowController, NSWindow, Space) {
        AgentPaneController.testFolderPanelResult = folder
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.testFolderPanelResult = nil } }
        let (controller, window, space) = try coordinatorPageProject(name)
        _ = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        controller.setProjectSide(.tabs)
        let panes = controller.agentPaneController
        if !panes.isOpen { XCTAssertTrue(panePressShortcut(in: window)) }
        _ = await waitUntil(timeout: 8) { panes.chat?.isNewChat == true && panes.chat?.phase == .ready }
        panes.chooseFolder()
        let works = await waitUntil(timeout: 20) { panes.chat?.phase == .ready && panes.chat?.workplace.folder != nil }
        XCTAssertTrue(works, "\(String(describing: panes.chat?.workplace))")
        return (controller, window, space)
    }

    /// (2026-12-25, review) The folder kept with unsent words came back once more when the person chose "No folder".
    func testNoFolderIsNoFolderAfterAProjectsPage() async throws {
        _ = paneRig()
        let (controller, window, _) = try await newChat(in: try makePlainFolder("Picked Folder"), project: "no-folder-after-page")
        let panes = controller.agentPaneController
        window.makeFirstResponder(try paneView(controller).composer)
        driver.typeKeys("Plan the trip", in: window)
        let box = try XCTUnwrap(panes.chat)
        controller.setProjectSide(.agents)
        _ = await waitUntil(timeout: 8) { panes.isDesk && panes.chat?.isCoordinator == true }
        controller.setProjectSide(.tabs)
        _ = await waitUntil(timeout: 8) { panes.chat === box }
        XCTAssertEqual(try paneView(controller).composer.string, "Plan the trip")
        XCTAssertEqual(try paneView(controller).workplaceButton.title, "Picked Folder")

        panes.setNextFolder(nil)
        _ = await waitUntil(timeout: 8) { panes.chat !== box && panes.chat?.phase == .ready }
        XCTAssertFalse(panes.chat === box)
        XCTAssertNil(panes.chat?.workplace.folder)
        XCTAssertEqual(try paneView(controller).workplaceButton.title, "Add folder")
        XCTAssertEqual(try paneView(controller).composer.string, "Plan the trip")
    }

    /// (2026-12-25, review) After a project's page the new chat still knows the very folder picked in a git project (its own copy
    /// is of the whole project), and "Your files" works in that one.
    func testAFolderInsideAGitProjectIsStillThatOneAfterAProjectsPage() async throws {
        _ = paneRig()
        let copies = FileManager.default.temporaryDirectory.appendingPathComponent("aere-test-copies-\(UUID().uuidString)", isDirectory: true)
        AgentWorktrees.rootOverride = copies
        addTeardownBlock {
            AgentWorktrees.rootOverride = nil
            try? FileManager.default.removeItem(at: copies)
        }
        // (Play-test) Picked through a link: git says the real place.
        let project = try makeGitProject("site"), link = try makePlainFolder("Links").appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("app", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
        let inside = link.appendingPathComponent("app", isDirectory: true)
        let (controller, _, _) = try await newChat(in: inside, project: "inside-after-page")
        let panes = controller.agentPaneController
        let box = try XCTUnwrap(panes.chat)
        XCTAssertEqual(box.workplace.mode, .ownCopy)
        controller.setProjectSide(.agents)
        _ = await waitUntil(timeout: 8) { panes.isDesk && panes.chat?.isCoordinator == true }
        controller.setProjectSide(.tabs)
        _ = await waitUntil(timeout: 8) { panes.chat === box && !panes.workplacePickerIsChecking }

        panes.setNextMode(.sameFolder)
        _ = await waitUntil(timeout: 8) { panes.chat !== box && panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.workplace.mode, .sameFolder)
        XCTAssertEqual(panes.chat?.workplace.folder?.standardizedFileURL.path, inside.standardizedFileURL.path)
    }

    /// (2026-12-25, review) A new chat with a file and no words, left for a project in the sidebar: its folder waits with the file.
    func testAFoldersNewChatWithOnlyAFileKeepsBothPastAProjectsPage() async throws {
        _ = paneRig()
        let folder = try makePlainFolder("Picked Folder")
        AgentPaneController.testFolderPanelResult = folder
        addTeardownBlock { MainActor.assumeIsolated { AgentPaneController.testFolderPanelResult = nil } }
        let (controller, _, space) = try coordinatorPageProject("file-and-folder")
        _ = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        func worksInFolder() -> Bool {
            panes.chat?.phase == .ready && panes.chat?.projectSpaceID == nil && panes.chat?.workplace.folder?.lastPathComponent == "Picked Folder"
        }
        controller.newPlainChat()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready && panes.chat?.projectSpaceID == nil }
        panes.chooseFolder()
        _ = await waitUntil(timeout: 8) { worksInFolder() }
        try XCTUnwrap(panes.chat).attachments.add(data: Data("notes".utf8), name: "notes.txt", mimeType: "text/plain")

        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { panes.chat?.isCoordinator == true }
        controller.newPlainChat()
        let isBack = await waitUntil(timeout: 8) { worksInFolder() }
        XCTAssertTrue(isBack, "\(String(describing: panes.chat?.workplace))")
        XCTAssertEqual(panes.chat?.attachments.pending.map(\.name), ["notes.txt"])
    }

    /// (Review) Two windows on one Space: the other one flips it to Agents with the project open. This one's pane is still
    /// beside its page, so its empty box and its + stay plain.
    func testAPaneBesideAPageStaysPlainWhenAnotherWindowOpensTheProject() async throws {
        _ = paneRig()
        let (controller, _, space) = try coordinatorPageProject("two-windows")
        _ = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        controller.setProjectSide(.tabs)
        let second = try XCTUnwrap(app.openBrowserWindow())
        addTeardownBlock { MainActor.assumeIsolated { second.window?.close() } }
        second.showedFirstProjectPage = true
        if second.currentSpaceID != space.id { second.switchToSpace(space.id) }
        let other = second.agentPaneController
        XCTAssertTrue(other.open(animated: false))
        _ = await waitUntil(timeout: 8) { other.chat?.isNewChat == true && other.chat?.phase == .ready }

        controller.setProjectSide(.agents)
        let joined = await waitUntil(timeout: 1.5) { other.chats.contains { $0.projectSpaceID != nil } }
        XCTAssertFalse(joined, "the empty box stays a plain one")
        XCTAssertFalse(other.isDesk)
        let box = other.chat
        try XCTUnwrap(other.view?.newChatButton).performClick(nil)
        _ = await waitUntil(timeout: 8) { other.chat !== box && other.chat?.phase == .ready }
        XCTAssertNotNil(other.chat)
        XCTAssertNil(other.chat?.projectSpaceID, "+ there is a plain chat too")
        XCTAssertTrue(ProjectSpaces.threads(in: space.id).isEmpty)
    }

    // MARK: After a relaunch

    /// What the pane's transcript draws, row by row.
    private func drawnTexts(_ pane: AgentPaneView) -> String {
        pane.transcript.rows.compactMap {
            switch $0.entry.kind {
            case .user(let text, _), .agent(let text), .notice(let text, _): text
            default: nil
            }
        }.joined(separator: "\n")
    }

    /// Sanskar's report: a project opened after a relaunch flashed "What should we work on?", then the raw note Aere had
    /// sent its agent, before the chat. The saved history is there from the first moment, and the replay never shows.
    func testAReopenedProjectShowsItsHistoryAtOnceAndNeverTheReplay() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window, space) = try coordinatorPageProject("no-flash")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let session = try XCTUnwrap(coordinator.agentSessionID)
        var before = coordinator.entries.map(\.kind)
        let note = "<untrusted nonce=\"0123456789abcdef\">\nA thread's report\n</untrusted nonce=\"0123456789abcdef\">"
        for fails in [false, true] {
            panes.close(animated: false)
            await ProjectChatStore.flush()
            ProjectChatStore.loadNow()
            ProjectSpaces.resetForTests()
            panes.forgetChoicesForTests()
            rig.launcher.replay[session] = [(user: note, agent: "Replayed answer")]
            rig.launcher.loadsFailAfterReplay = fails
            rig.launcher.holdsChoices = true
            rig.launcher.holdsLoads = true
            let clients = rig.launcher.clients.count

            // Aere still looks for the agents: the page has its history, not the general new chat box.
            controller.openProjectPage(space.id)
            window.layoutIfNeeded()
            let pane = try paneView(controller)
            XCTAssertNil(panes.chat)
            assertPage(controller, window, space.id, "while the agents are looked for")
            XCTAssertTrue(pane.empty.isHidden, "no \u{201C}What should we work on?\u{201D}")
            XCTAssertTrue(pane.projectHero.isHidden)
            XCTAssertFalse(pane.transcript.isHidden)
            XCTAssertFalse(pane.composerCard.isHidden, "the composer is where it stays")
            XCTAssertTrue(drawnTexts(pane).contains("Remember the plan"), drawnTexts(pane))

            // (2026-12-16) The chat is there, resting: no agent starts until a message goes to it.
            _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
            rig.launcher.answerChoices()
            _ = await waitUntil(timeout: 8) { panes.chat != nil }
            let back = try XCTUnwrap(panes.chat)
            XCTAssertEqual(back.phase, .resting)
            XCTAssertEqual(rig.launcher.clients.count, clients, "no agent program for opening the page")
            XCTAssertEqual(back.entries.map(\.kind), before)
            let next = fails ? "Go on after the failed load" : "Go on"
            XCTAssertTrue(back.send(next, context: [], contextNames: nil))
            let mine = back.entries.map(\.kind)

            // The agent replays its session: none of it is drawn.
            let reopening = await waitUntil(timeout: 8) {
                rig.launcher.clients.count > clients && rig.launcher.clients.last?.loaded == [session]
            }
            XCTAssertTrue(reopening)
            let drewReplay = await waitUntil(timeout: 0.2) { back.entries.map(\.kind) != mine }
            XCTAssertFalse(drewReplay)
            window.layoutIfNeeded()
            XCTAssertEqual(back.phase, .starting)
            XCTAssertEqual(back.entries.map(\.kind), mine, "its own rows, the replay left out")
            XCTAssertTrue(pane.empty.isHidden)
            XCTAssertFalse(pane.transcript.isHidden)
            XCTAssertTrue(drawnTexts(pane).contains("Remember the plan"), drawnTexts(pane))
            XCTAssertFalse(drawnTexts(pane).contains("untrusted"), drawnTexts(pane))

            rig.launcher.holdsLoads = false
            _ = await waitUntil(timeout: 8) {
                back.phase == .ready && back.entries.contains { if case .agent(let text) = $0.kind { text.contains(next) } else { false } }
            }
            XCTAssertEqual(back.phase, .ready)
            XCTAssertEqual(Array(back.entries.map(\.kind).prefix(before.count)), before)
            XCTAssertFalse(back.entries.contains { if case .user(let text, _) = $0.kind { text == note } else { false } })
            XCTAssertFalse(back.entries.contains { if case .agent(let text) = $0.kind { text == "Replayed answer" } else { false } })
            if fails {
                // Its session couldn't be reopened: said once, after the history, and it carries on from a summary.
                XCTAssertTrue(back.entries.contains { if case .notice(let text, _) = $0.kind { text.contains("starting from a summary") } else { false } })
                XCTAssertTrue(back.entries.contains { $0.from == "Aere · a summary of this chat so far" })
            } else {
                XCTAssertEqual(back.entries.count, before.count + 2, "its history, the message and the answer: no replay")
            }
            before = back.entries.map(\.kind)  // the next round reopens this
        }
    }

    func testANewProjectOpenedWhileAgentsAreLookedForShowsItsOwnEmptyPage() async throws {
        let rig = paneRig()
        let (controller, window, space) = try coordinatorPageProject("no-flash-new")
        ProjectChatStore.loadNow()
        rig.launcher.holdsChoices = true
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices && controller.projectDesk.panelVisible }
        controller.refreshProjectDesk()
        window.layoutIfNeeded()
        let pane = try paneView(controller)
        XCTAssertNil(controller.agentPaneController.chat)
        XCTAssertTrue(pane.empty.isHidden, "not the general box")
        XCTAssertFalse(pane.projectHero.isHidden, "the project's own empty page")
        XCTAssertFalse(pane.composerCard.isHidden)
        let hero = pane.projectHero.frame
        let composer = pane.composerCard.frame
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
        window.layoutIfNeeded()
        XCTAssertFalse(pane.projectHero.isHidden)
        XCTAssertEqual(pane.projectHero.frame, hero, "nothing moves when the coordinator is there")
        XCTAssertEqual(pane.composerCard.frame, composer)

        // No agent is ready: the box with its line to Settings still comes up.
        controller.agentPaneController.close(animated: false)
        ProjectSpaces.resetForTests()
        rig.launcher.choiceList = []
        controller.agentPaneController.forgetChoicesForTests()
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 3) { controller.agentPaneController.choicesLoaded && (try? self.paneView(controller))?.empty.isHidden == false }
        window.layoutIfNeeded()
        let without = try paneView(controller)
        XCTAssertFalse(without.empty.isHidden)
        XCTAssertFalse(without.empty.noAgentLink.isHidden)
    }

    /// Aere quit and opened again, as far as the project's chats go.
    private func relaunchChats(_ panes: AgentPaneController) async {
        panes.close(animated: false)
        await ProjectChatStore.flush()
        ProjectChatStore.loadNow()
        ProjectSpaces.resetForTests()
        panes.forgetChoicesForTests()
    }

    func testPlusOnTheProjectsPageNeverShowsTheCoordinatorsHistoryAgain() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("plus-no-flash")
        ProjectCoordinator.saveNow(try await paneCoordinator(controller, space.id, message: "Remember the plan"))
        let panes = controller.agentPaneController
        XCTAssertNotNil(ProjectChatStore.coordinatorRecord(in: space.id))
        controller.newProjectThread()
        var showedHistory = false
        _ = await waitUntil(timeout: 8, pollIntervalMilliseconds: 1) {
            if panes.chat == nil, (try? self.paneView(controller))?.opening != nil { showedHistory = true }
            return panes.chat != nil
        }
        XCTAssertFalse(showedHistory, "a thread's box is on its way, not the coordinator")
        XCTAssertEqual(panes.chat?.isCoordinator, false)

        // Held there (a git project's copy is looked into first): still not the coordinator's history.
        panes.holdNewChatBox()
        panes.select(nil)
        _ = await waitUntil(timeout: 3) { panes.choicesLoaded && !panes.isCoordinatorOnItsWay }
        let showsCoordinator = await waitUntil(timeout: 0.2) { (try? self.paneView(controller))?.opening != nil }
        XCTAssertFalse(showsCoordinator)
        XCTAssertNil(panes.chat)
        XCTAssertNil(try paneView(controller).opening)
        panes.releaseNewChatBox()
        _ = window
    }

    func testAProjectWhoseCoordinatorCantStartKeepsItsHistoryAndSaysWhy() async throws {
        let rig = paneRig()
        rig.launcher.historyByKind[.claude] = []
        let (controller, window, space) = try coordinatorPageProject("cant-start")
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let key = coordinator.projectKey
        let folder = try XCTUnwrap(AereProjects.project(space.id)?.folders.first?.url)

        // Put away and opened again while the agents are looked for: the history is drawn in the new view too.
        await relaunchChats(panes)
        rig.launcher.holdsChoices = true
        controller.openProjectPage(space.id)
        controller.setProjectSide(.tabs)
        controller.setProjectSide(.agents)
        window.layoutIfNeeded()
        XCTAssertTrue(drawnTexts(try paneView(controller)).contains("Remember the plan"))

        // Its folder is gone: the page says so under the history and stops trying (it used to go round and round).
        let away = folder.deletingLastPathComponent().appendingPathComponent("away-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: folder, to: away)
        addTeardownBlock { try? FileManager.default.removeItem(at: away) }
        _ = await waitUntil(timeout: 3) { rig.launcher.isAskedForChoices }
        rig.launcher.answerChoices()
        _ = await waitUntil(timeout: 5) { (try? self.paneView(controller)).map { self.drawnTexts($0).contains("folder can't be found") } ?? false }
        window.layoutIfNeeded()
        let pane = try paneView(controller)
        XCTAssertNil(panes.chat)
        XCTAssertTrue(drawnTexts(pane).contains("Remember the plan"), drawnTexts(pane))
        XCTAssertTrue(drawnTexts(pane).contains("folder can't be found"), drawnTexts(pane))
        XCTAssertTrue(pane.composerCard.isHidden, "no composer that does nothing")
        XCTAssertTrue(pane.empty.isHidden)
        let starts = panes.autoStarts
        let triedAgain = await waitUntil(timeout: 0.3) { panes.autoStarts != starts }
        XCTAssertFalse(triedAgain, "it isn't tried over and over")

        // Back again, and the project pressed: the coordinator is there.
        try FileManager.default.moveItem(at: away, to: folder)
        controller.openProjectPage(space.id)
        // (2026-12-16) It rests until written to (no agent starts for the page).
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .resting }
        XCTAssertEqual(panes.chat?.projectKey, key)

        // Signed out: opening the page starts nothing, so nothing fails and the saved chat isn't filled with failed
        // starts; writing to it says why under the history.
        await relaunchChats(panes)
        let saved = try XCTUnwrap(ProjectChatStore.record(key)).entries.count
        rig.launcher.signedOut = [.claude]
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .resting }
        let resting = try XCTUnwrap(panes.chat)
        XCTAssertEqual(resting.phase, .resting)
        await relaunchChats(panes)
        XCTAssertEqual(ProjectChatStore.record(key)?.entries.count, saved)
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .resting }
        XCTAssertTrue(panes.chat?.send("Are you there?", context: [], contextNames: nil) ?? false)
        _ = await waitUntil(timeout: 8) { if case .failed? = panes.chat?.phase { true } else { false } }
        let failed = try XCTUnwrap(panes.chat)
        XCTAssertTrue(failed.entries.contains { if case .notice(let text, _) = $0.kind { text.contains("isn't signed in") } else { false } })
        XCTAssertTrue(failed.entries.contains { if case .user(let text, _) = $0.kind { text == "Remember the plan" } else { false } })
        await relaunchChats(panes)

        // Archived, with the agent it ran on gone: its history and why, and Unarchive brings it back without another click.
        let codexOnly = [AgentPaneAgentChoice(kind: .codex, displayName: "Codex", isAvailable: true, unavailableReason: nil, models: [])]
        rig.launcher.signedOut = []
        rig.launcher.choiceList = codexOnly
        AereProjects.edit(space.id) { $0.isArchived = true }
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 5) { panes.coordinatorBlock != nil }
        window.layoutIfNeeded()
        XCTAssertNil(panes.chat)
        let archivedPage = drawnTexts(try paneView(controller))
        XCTAssertTrue(archivedPage.contains("This project is archived"), archivedPage)
        AereProjects.edit(space.id) { $0.isArchived = false }
        controller.refreshProjectDesk()
        _ = await waitUntil(timeout: 8) { panes.chat?.phase == .ready }
        XCTAssertEqual(panes.chat?.choice.kind, .codex, "carried on with the agent that is here")
        XCTAssertTrue(panes.chat?.entries.contains { if case .user(let text, _) = $0.kind { text == "Remember the plan" } else { false } } ?? false)
        if let chat = panes.chat { ProjectCoordinator.saveNow(chat) }
        await relaunchChats(panes)

        // No agent at all: the history stays, with where to set one up.
        rig.launcher.choiceList = []
        controller.openProjectPage(space.id)
        _ = await waitUntil(timeout: 5) { panes.choicesLoaded && !panes.isCoordinatorOnItsWay }
        window.layoutIfNeeded()
        let last = try paneView(controller)
        XCTAssertTrue(drawnTexts(last).contains("Remember the plan"), drawnTexts(last))
        XCTAssertTrue(drawnTexts(last).contains("No agent is ready"), drawnTexts(last))
    }

    // MARK: A thread's row

    /// The whole row opens its thread (its preview took the click); its chips, menu and drag stay.
    func testAThreadOpensFromItsTitlePreviewAndTime() async throws {
        _ = paneRig()
        let (controller, window, space) = try coordinatorPageProject("row-click")
        window.setContentSize(NSSize(width: 1_440, height: 800))
        let coordinator = try await paneCoordinator(controller, space.id, message: "Remember the plan")
        let panes = controller.agentPaneController
        let choice = try XCTUnwrap(panes.readyChoices.first)
        let thread = try XCTUnwrap(panes.startChat(choice, workplace: AgentChatWorkplace.none,
                                                   project: AgentProjectStart(spaceID: space.id, firstMessage: ("Write a long enough line", nil)),
                                                   shows: false))
        _ = await waitUntil(timeout: 8) { thread.phase == .ready && thread.entries.count >= 2 }
        let panel = controller.projectDesk.threadsPanel
        for id in ["title", "preview", "time"] {
            panes.closePanelThread()
            controller.refreshProjectDesk()
            window.layoutIfNeeded()
            let row = try XCTUnwrap(panel.rows.first)
            let target = try XCTUnwrap(["title": row.titleFrame, "preview": row.lineFrame, "time": row.timeFrame][id])
            XCTAssertGreaterThan(target.width, 0, id)
            driver.clickInWindow(at: row.convert(NSPoint(x: target.minX + 4, y: target.midY), to: nil), in: window)
            _ = await waitUntil(timeout: 3) { panes.panelThread === thread }
            XCTAssertTrue(panes.panelThread === thread, "a click on its \(id)")
            XCTAssertTrue(panes.chat === coordinator)
        }

        // The chips take their own clicks, and the row's menu opens over the preview too.
        let row = ProjectThreadsRowView()
        row.frame = NSRect(x: 0, y: 0, width: 320, height: 110)
        let holder = FlippedDrawnView(frame: row.frame)
        holder.addSubview(row)
        row.configure(ProjectThreadsModel.Row(id: .live(UUID()), kind: .claude, threadID: "t1", name: "Docs", agentName: "Claude Code",
                                         line: "Wrote two pages", since: nil, group: .idle, question: nil, isSelected: false,
                                         artifacts: 2), identifier: "aere.threads.row.0", query: "", ring: .none)
        row.layoutSubtreeIfNeeded()
        let chip = try XCTUnwrap(row.chipButtons.first)
        let overChip = chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: holder)
        XCTAssertTrue(row.hitTest(overChip)?.isDescendant(of: chip) ?? false)
        XCTAssertTrue(row.hitTest(NSPoint(x: row.lineFrame.midX, y: row.lineFrame.midY)) === row)
        XCTAssertNil(row.hitTest(NSPoint(x: 500, y: 500)))
    }
}
