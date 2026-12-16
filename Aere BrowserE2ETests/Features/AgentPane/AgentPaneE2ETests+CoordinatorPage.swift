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
        XCTAssertTrue(panes.chats.contains { $0 === plain })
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

        // The strip over a plain chat lists plain chats only, and ending it never brings the coordinator up.
        XCTAssertEqual(panes.stripChats.map(ObjectIdentifier.init), [ObjectIdentifier(plain)])
        XCTAssertEqual(try paneView(controller).chatStrip.chips.count, 1)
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
        _ = await waitUntil(timeout: 8) { ProjectSpaces.coordinator(in: space.id)?.phase == .ready }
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
        XCTAssertTrue(panes.chat === thread)
        assertPage(controller, window, space.id, "a thread")
        panes.closeChat(thread, ask: false)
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
}
